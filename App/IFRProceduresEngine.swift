import Foundation

// MARK: - 4.x IFR Release / Hold-for-Release / Void Time (JO 7110.65BB 4-3-4)

enum IFRReleaseStatus: String, Codable, Equatable, Sendable {
    case none
    case holdForRelease
    case released
}

// MARK: - 4.x Holding Clearance & Entry Monitor (JO 7110.65BB 4-6-1..4-6-4, AIM 5-3-8)

enum HoldEntryType: String, Codable, Equatable, Sendable {
    case direct
    case teardrop
    case parallel
}

struct HoldingClearance: Codable, Equatable, Sendable {
    let fix: String
    let radialDeg: Int           // Radial/course FROM the fix (001...360)
    let rightTurns: Bool
    let legMinutes: Int?         // Nil when DME/RNAV miles specified
    let legNm: Int?
    let altitudeFt: Int
    let efcUTC: String           // Clock time e.g. "1830"
    let isPublished: Bool

    /// Inbound holding course TO the fix (reciprocal of radial).
    var inboundCourseMag: Int {
        IFRControllerDirector.normalizeHeading(Double(radialDeg) + 180.0)
    }

    var cardinalDirection: String {
        ATCEngine.cardinalDirection(forRadial: radialDeg)
    }

    /// FAA JO 7110.65BB 4-6-4 standard holding clearance phraseology.
    func spokenPhraseology(callsign: String) -> String {
        if isPublished {
            return "\(callsign), cleared to \(fix), hold \(cardinalDirection) as published, maintain \(altitudeFt), expect further clearance at \(efcUTC) Zulu."
        }
        let radialStr = String(format: "%03d", radialDeg)
        let turnClause = rightTurns ? "" : ", left turns"
        let legClause: String = {
            if let nm = legNm { return ", \(nm) mile legs" }
            if let mins = legMinutes { return ", \(mins) minute legs" }
            return ""
        }()
        return "\(callsign), cleared to \(fix), hold \(cardinalDirection) of \(fix) on the \(radialStr) radial\(legClause)\(turnClause), maintain \(altitudeFt), expect further clearance at \(efcUTC) Zulu."
    }

    /// Computes recommended FAA AIM 5-3-8 holding pattern entry (Direct / Teardrop / Parallel)
    /// from the aircraft's magnetic heading arriving at the fix.
    func recommendedEntry(aircraftHeadingMag: Int) -> HoldEntryType {
        // Angle between aircraft heading and inbound course: delta in (-180, 180]
        let delta = IFRControllerDirector.headingDelta(from: Double(inboundCourseMag), to: Double(aircraftHeadingMag))
        if rightTurns {
            // Standard right turns:
            // Direct:   delta in [-70, +110]
            // Teardrop: delta in (-180, -70) ... wait: outbound is inbound+180.
            // Using standard FAA sectors relative to inbound course:
            // Parallel:  inbound - 110° .. inbound (heading from holding-side? No: right turns -> holding side is RIGHT of inbound -> radial = inbound+180)
            // Let's check exact FAA AIM 5-3-8 sectors for RIGHT turns:
            //   Inbound = 360° (hold south, right turns; holding side is EAST of 360°).
            //   Heading 360° (delta = 0°): Direct!
            //   Heading 090° (delta = +90°): Direct (sector [-70°, +110°] -> 290°..110°)!
            //   Heading 145° (delta = +145°): Teardrop (sector (+110°, +180°] -> 110°..180°)!
            //   Heading 220° (delta = -140°): Parallel (sector (-180°, -70°) -> 180°..290°)!
            if delta >= -70 && delta <= 110 { return .direct }
            if delta > 110 { return .teardrop }
            return .parallel
        } else {
            // Non-standard LEFT turns (mirror image):
            // Direct:   delta in [-110, +70]
            // Teardrop: delta in [-180, -110)
            // Parallel: delta in (+70, +180]
            if delta >= -110 && delta <= 70 { return .direct }
            if delta < -110 { return .teardrop }
            return .parallel
        }
    }
}

// MARK: - 4.x Approach Selector (Weather, Equipment, Pilot Request — Not Always ILS)

enum ApproachSelectionKind: String, Codable, Equatable, Sendable {
    case vectorsPTAC
    case ownNavTransition
    case visual
    case contact
    case circling
}

struct SelectedApproachPlan: Equatable, Sendable {
    let kind: ApproachSelectionKind
    let approach: IFRWorldSnapshot.AvailableApproach?
    let transitionFix: String?
    let circlingRunway: String?
    let denialReason: String?
}

enum IFRApproachSelector {
    /// Chooses a legal IFR approach based on weather, active equipment failures, and pilot request (Spec Phase 4).
    static func selectApproach(
        available: [IFRWorldSnapshot.AvailableApproach],
        activeRunway: String?,
        ceilingFtAGL: Int?,
        visibilitySM: Double?,
        mvaAboveFieldFt: Int = 2000,
        activeFailures: [String],
        pilotRequest: String?
    ) -> SelectedApproachPlan {
        let req = (pilotRequest ?? "").lowercased()
        let gpsFailed = activeFailures.contains("GPS_FAILURE")
        let nav1Failed = activeFailures.contains("NAV1_FAILURE")
        let vis = visibilitySM ?? 10.0
        let ceil = ceilingFtAGL ?? 10_000

        // 1. Contact Approach (JO 7110.65BB 7-4-6): ONLY on pilot request, vis >= 1 SM, standard IAP exists
        if req.contains("contact approach") || req.contains("request contact") {
            guard vis >= 1.0, !available.isEmpty else {
                return SelectedApproachPlan(
                    kind: .contact, approach: nil, transitionFix: nil, circlingRunway: nil,
                    denialReason: "Unable contact approach — reported visibility must be at least 1 statute mile with a standard instrument approach."
                )
            }
            return SelectedApproachPlan(kind: .contact, approach: available.first, transitionFix: nil, circlingRunway: nil, denialReason: nil)
        }

        // 2. Visual Approach (JO 7110.65BB 7-4-1 / 7-4-2): IFR only, ceiling >= MVA + 500 & vis >= 3 SM
        if req.contains("visual") || req.contains("airport in sight") || req.contains("field in sight") {
            guard ceil >= mvaAboveFieldFt + 500 && vis >= 3.0 else {
                return SelectedApproachPlan(
                    kind: .visual, approach: nil, transitionFix: nil, circlingRunway: nil,
                    denialReason: "Unable visual approach — weather is below visual approach minimums."
                )
            }
            return SelectedApproachPlan(kind: .visual, approach: nil, transitionFix: nil, circlingRunway: activeRunway, denialReason: nil)
        }

        // Filter approaches by working avionics equipment
        let usable = available.filter { app in
            let u = app.name.uppercased()
            if gpsFailed && (u.contains("RNAV") || u.contains("GPS")) { return false }
            if nav1Failed && (u.contains("ILS") || u.contains("LOC") || u.contains("VOR")) { return false }
            return true
        }
        let pool = usable.isEmpty ? available : usable

        // 3. Explicit pilot request for RNAV / VOR / LOC / ILS
        let requestedApproach: IFRWorldSnapshot.AvailableApproach? = {
            if req.contains("rnav") || req.contains("gps") || req.contains("lpv") {
                return pool.first { $0.name.uppercased().contains("RNAV") || $0.name.uppercased().contains("GPS") }
            }
            if req.contains("vor") {
                return pool.first { $0.name.uppercased().contains("VOR") }
            }
            if req.contains("localizer") || req.contains("loc ") {
                return pool.first { $0.name.uppercased().contains("LOC") }
            }
            if req.contains("ils") {
                return pool.first { $0.name.uppercased().contains("ILS") }
            }
            return nil
        }()

        // 4. Equipment/weather-based automatic choice (not always ILS!)
        let chosen: IFRWorldSnapshot.AvailableApproach? = requestedApproach ?? {
            if nav1Failed {
                return pool.first { $0.name.uppercased().contains("RNAV") || $0.name.uppercased().contains("GPS") } ?? pool.first
            }
            if gpsFailed {
                return pool.first { $0.name.uppercased().contains("ILS") || $0.name.uppercased().contains("LOC") || $0.name.uppercased().contains("VOR") } ?? pool.first
            }
            // In good VFR/MVFR (ceiling >= 1500, vis >= 5), prefer RNAV if aligned with active runway, else ILS in low IMC
            if ceil >= 1500 && vis >= 5.0 {
                if let rwy = activeRunway,
                   let rnavMatch = pool.first(where: { ($0.name.uppercased().contains("RNAV")) && ReadbackItem.canonicalRunway($0.runway) == ReadbackItem.canonicalRunway(rwy) }) {
                    return rnavMatch
                }
            }
            return pool.first
        }()

        // 5. Circling approach (JO 7110.65BB 4-8-6)
        if req.contains("circle") || req.contains("circling") {
            return SelectedApproachPlan(kind: .circling, approach: chosen, transitionFix: nil, circlingRunway: activeRunway, denialReason: nil)
        }

        // 6. Own navigation via published IAF/transition (JO 7110.65BB 4-8-1)
        if let chosen, !chosen.transitions.isEmpty,
           (req.contains("full procedure") || req.contains("own nav") || req.contains("via ") || chosen.transitions.contains(where: { req.contains($0.lowercased()) })) {
            let trans = chosen.transitions.first(where: { req.contains($0.lowercased()) }) ?? chosen.transitions.first
            return SelectedApproachPlan(kind: .ownNavTransition, approach: chosen, transitionFix: trans, circlingRunway: nil, denialReason: nil)
        }

        return SelectedApproachPlan(kind: .vectorsPTAC, approach: chosen, transitionFix: nil, circlingRunway: nil, denialReason: nil)
    }
}

// MARK: - 4.x Lost Comms (14 CFR § 91.185 AVEF / MEA)

struct LostCommsExpectation: Codable, Equatable, Sendable {
    let expectedRoute: String
    let routeBasis: String       // "Assigned", "Vectored", "Expected", or "Filed"
    let expectedAltitudeFt: Int
    let altitudeBasis: String    // "Minimum", "Expected", or "Assigned"

    /// Computes legal 14 CFR § 91.185 route (AVEF) and altitude (highest of MEA / Expected / Assigned).
    static func compute(
        clearance: ClearanceState,
        filedRoute: String,
        meaFt: Int?
    ) -> LostCommsExpectation {
        let route: String
        let routeBasis: String
        if let direct = clearance.clearedDirectFix, !direct.isEmpty {
            route = "Direct \(direct), then \(clearance.route ?? filedRoute)"
            routeBasis = "Assigned"
        } else if let assignedRoute = clearance.route, !assignedRoute.isEmpty {
            route = assignedRoute
            routeBasis = "Assigned"
        } else if let hdg = clearance.assignedHdgMag {
            route = "Direct from vector heading \(String(format: "%03d", hdg)) to \(clearance.clearanceLimit ?? filedRoute)"
            routeBasis = "Vectored"
        } else {
            route = filedRoute
            routeBasis = "Filed"
        }

        let candidates: [(alt: Int, basis: String)] = [
            meaFt.map { ($0, "Minimum (MEA)") },
            clearance.expectAltFt.map { ($0, "Expected") },
            clearance.assignedAltFt.map { ($0, "Assigned") }
        ].compactMap { $0 }

        let winner = candidates.max(by: { $0.alt < $1.alt }) ?? (3000, "Minimum (MEA)")
        return LostCommsExpectation(
            expectedRoute: route,
            routeBasis: routeBasis,
            expectedAltitudeFt: winner.alt,
            altitudeBasis: winner.basis
        )
    }
}

// MARK: - 4.x No-Gyro Vectors (JO 7110.65BB 5-6-2 / 5-10-3)

enum NoGyroVectorEngine {
    /// Produces exact FAA JO 7110.65BB 5-6-2 no-gyro turn / stop-turn instruction.
    static func instruction(
        callsign: String,
        currentTrackMag: Int,
        desiredHeadingMag: Int,
        initialCall: Bool
    ) -> String {
        let delta = IFRControllerDirector.headingDelta(from: Double(currentTrackMag), to: Double(desiredHeadingMag))
        let prefix = initialCall ? "\(callsign), this will be a no-gyro vector, " : "\(callsign), "
        if abs(delta) <= 5 {
            return "\(prefix)stop turn."
        }
        return delta > 0 ? "\(prefix)turn right." : "\(prefix)turn left."
    }
}
