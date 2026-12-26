import Foundation

/// Filed flight plan metadata for Free-Flight AI (IFR, VFR, or VFR with Flight Following, Spec 3.1).
struct FiledIFRFlight: Codable, Equatable {
    var departure: String
    var destination: String
    var alternate: String
    var route: String
    var cruiseAltitudeFt: Int
    var equipmentSuffix: String = "/G"
    var practiceApproachLoop: Bool = false
    var flightRules: FlightRules = .ifr
    var filedAt: Date = Date()

    var routeBadge: String {
        let base = departure == destination ? "\(departure) LOCAL" : "\(departure) → \(destination)"
        switch flightRules {
        case .ifr:                return "\(base) IFR"
        case .vfr:                return "\(base) VFR"
        case .vfrFlightFollowing: return "\(base) VFR FF"
        }
    }
}

/// Pure geometric inputs for FAA JO 7110.65BB 5-9-1 / 5-9-2 / 5-9-4 Vectors to Final calculation.
struct VectorGeometryInput {
    let aircraft: GeoPoint
    let aircraftHeadingMag: Int
    let altFt: Int
    let fafPoint: GeoPoint
    let fafIdent: String
    let mapPoint: GeoPoint?
    let finalApproachCourseMag: Double
    let variationDegEast: Double
    let approachTitle: String
    let approachRunway: String
    let activeRunway: String?
    let isLocalizer: Bool
    let segmentMinAltFt: Int?
    let assignedAltFt: Int?
    /// True when weather meets 7110.65BB 5-9-1 (ceiling >= 500 ft above MVA & vis >= 3 SM) or pilot requested.
    let allowCloseGateIntercept: Bool
}

/// Deterministic FAA Order JO 7110.65BB IFR Flight Director.
/// Acts as the authoritative ground truth for frequencies, active runways, PTAC Vectors-to-Final
/// geometry, compliance monitoring, readback grading, aviation STT vocabulary, and offline fallback.
@MainActor
final class IFRControllerDirector {
    var filedFlight: FiledIFRFlight?
    var clearance = ActiveIFRClearance()
    var depAtisLetter: String = "Alpha"
    var dstAtisLetter: String = "Bravo"
    var depMetarRaw: String? = nil
    var dstMetarRaw: String? = nil
    var previousInteractionId: String? = nil
    /// Set in the Offline Trainer, where the scenario decides the weather.
    var trainerWeather: SimWeather?

    // Compliance & Debrief Metrics
    private(set) var altitudeDeviations = 0
    private(set) var headingDeviations = 0
    private(set) var squawkWarnings = 0
    private(set) var missedHandoffWarnings = 0
    private(set) var readbacksEvaluated = 0
    private(set) var readbacksAccurate = 0
    private(set) var frequencyChecksEvaluated = 0
    private(set) var frequencyErrorsCount = 0
    private(set) var altitudeHeadingChecksEvaluated = 0
    private(set) var airspaceChecksEvaluated = 0
    private(set) var phraseologyChecksEvaluated = 0
    private(set) var phraseologyAccurate = 0
    private(set) var debriefDeductions: [DebriefDeduction] = []
    private(set) var rejectedReplyLog: [RejectedReplyRecord] = []
    private(set) var airspaceViolations: [AirspaceViolation] = []
    private(set) var ctafCallGrades: [CTAFCallGrade] = []
    private(set) var flightFollowingState: FlightFollowingState = .none
    private(set) var activeLightGunSignal: LightGunSignal? = nil
    private(set) var releaseStatus: IFRReleaseStatus = .none
    private(set) var activeHold: HoldingClearance? = nil
    private(set) var lostCommsExpectation: LostCommsExpectation? = nil
    private(set) var noGyroActive: Bool = false

    /// Optional overrides for deterministic terrain/obstacle/airspace testing.
    var terrainElevationFtProvider: ((GeoPoint) -> Double?)? = nil
    var obstacleDatabaseOverride: ObstacleDatabase? = nil
    var airspacesOverride: [MapData.Airspace]? = nil

    func recordRejection(_ record: RejectedReplyRecord) {
        rejectedReplyLog.append(record)
    }

    func recordCTAFGrade(_ grade: CTAFCallGrade, spoken: String = "", airportName: String = "CTAF", expectedRunway: String? = nil) {
        ctafCallGrades.append(grade)
        phraseologyChecksEvaluated += 1
        if grade.passed {
            phraseologyAccurate += 1
        } else {
            let rwyNote = expectedRunway.map { " runway \(ReadbackItem.displayRunway($0))" } ?? ""
            debriefDeductions.append(DebriefDeduction(
                category: .phraseology,
                atcSaid: "\(airportName) CTAF self-announce",
                pilotDid: spoken.isEmpty ? "(incomplete CTAF call)" : spoken,
                correctResponse: "Include \(grade.missedElements.joined(separator: ", ")) (e.g., \"\(airportName) traffic, <callsign>, <position>\(rwyNote), <intentions>, \(airportName)\")"
            ))
        }
    }

    func recordFrequencyCheck(
        passed: Bool,
        atcSaid: String? = nil,
        pilotDid: String? = nil,
        correctResponse: String? = nil
    ) {
        frequencyChecksEvaluated += 1
        if !passed {
            frequencyErrorsCount += 1
            debriefDeductions.append(DebriefDeduction(
                category: .frequencyUse,
                atcSaid: atcSaid ?? "\(clearance.activeFacilityName)",
                pilotDid: pilotDid ?? "Wrong or unmonitored frequency",
                correctResponse: correctResponse ?? "Tune \(clearance.activeFacilityName)"
            ))
        }
    }

    func recordPhraseologyCheck(
        passed: Bool,
        atcSaid: String,
        pilotDid: String,
        correctResponse: String
    ) {
        phraseologyChecksEvaluated += 1
        if passed {
            phraseologyAccurate += 1
        } else {
            debriefDeductions.append(DebriefDeduction(
                category: .phraseology,
                atcSaid: atcSaid,
                pilotDid: pilotDid,
                correctResponse: correctResponse
            ))
        }
    }

    func recordDeduction(_ deduction: DebriefDeduction) {
        debriefDeductions.append(deduction)
    }

    /// Computes separate scores for all 5 debrief categories; any untested category returns `nil` ("Not graded", Spec 6.2).
    func buildDebriefCategoryScores() -> DebriefCategoryScores {
        let rbPct: Int? = readbacksEvaluated == 0
            ? nil
            : Int((Double(readbacksAccurate) / Double(readbacksEvaluated) * 100.0).rounded())
        let freqPct: Int? = frequencyChecksEvaluated == 0
            ? nil
            : max(0, Int((Double(max(0, frequencyChecksEvaluated - frequencyErrorsCount)) / Double(frequencyChecksEvaluated) * 100.0).rounded()))
        let altHdgPct: Int? = altitudeHeadingChecksEvaluated == 0
            ? nil
            : max(0, 100 - (altitudeDeviations + headingDeviations) * 20)
        let airspacePct: Int? = airspaceChecksEvaluated == 0
            ? nil
            : max(0, 100 - airspaceViolations.count * 25)
        let phrasePct: Int? = phraseologyChecksEvaluated == 0
            ? nil
            : Int((Double(phraseologyAccurate) / Double(phraseologyChecksEvaluated) * 100.0).rounded())
        return DebriefCategoryScores(
            readbacksPct: rbPct,
            frequencyUsePct: freqPct,
            altitudeHeadingPct: altHdgPct,
            airspacePct: airspacePct,
            phraseologyPct: phrasePct
        )
    }

    func setLightGunSignal(_ signal: LightGunSignal?) {
        activeLightGunSignal = signal
    }

    func clearExpectedReadbacks() {
        expectedReadbackItems = []
    }

    /// Returns true if a raw METAR string reports IMC (ceiling < 1,000 ft AGL or visibility < 3 SM).
    nonisolated static func metarIndicatesIMC(_ rawMetar: String) -> Bool {
        let body = rawMetar.components(separatedBy: " RMK").first ?? rawMetar
        let tokens = body.uppercased().split(whereSeparator: \.isWhitespace).map(String.init)
        for tok in tokens {
            // Ceiling layers: BKN004, OVC008, VV002 -> hundreds of feet AGL (< 10 means < 1000 ft)
            if tok.hasPrefix("BKN") || tok.hasPrefix("OVC") || tok.hasPrefix("VV") {
                let prefixLen = tok.hasPrefix("VV") ? 2 : 3
                let digits = String(tok.dropFirst(prefixLen).prefix(3))
                if digits.count == 3, let hundreds = Int(digits), hundreds < 10 {
                    return true
                }
            }
            // Visibility: 1SM, 2SM, 1/2SM, 3/4SM, M1/4SM
            if tok.hasSuffix("SM") {
                let core = String(tok.dropLast(2)).replacingOccurrences(of: "M", with: "")
                if let slash = core.firstIndex(of: "/") {
                    let num = Double(core[..<slash]) ?? 1
                    let den = Double(core[core.index(after: slash)...]) ?? 1
                    if den > 0, (num / den) < 3.0 { return true }
                } else if let vis = Double(core), vis < 3.0 {
                    return true
                }
            }
        }
        return false
    }

    /// Mandatory readback items expected from the pilot on their next transmission (online & offline).
    private(set) var expectedReadbackItems: [ReadbackItem] = []
    private var lastATCSpokenText: String? = nil
    private var lastATCNumbersSummary: String? = nil
    private var radarContactEstablished = false

    // Debounce timers for proactive triggers
    private var altDeviationStart: Date? = nil
    private var hdgDeviationStart: Date? = nil
    private var squawkMismatchStart: Date? = nil
    private var handoffIssuedAt: Date? = nil
    private var lastComplianceCalloutAt: Date = .distantPast
    private var lastVectorCalloutAt: Date = .distantPast
    private var lastARTCCSectorKey: String = ""
    private var firedMilestones: Set<String> = []
    private var wasAirborne = false
    /// The go-around in progress has been reported to the controller.
    private var missedReported = false

    private static let atisLetters = [
        "Alpha", "Bravo", "Charlie", "Delta", "Echo", "Foxtrot", "Golf", "Hotel",
        "India", "Juliet", "Kilo", "Lima", "Mike", "November", "Oscar", "Papa",
        "Quebec", "Romeo", "Sierra", "Tango", "Uniform", "Victor", "Whiskey", "X-Ray", "Yankee", "Zulu"
    ]

    // MARK: - Session Setup & Flight Filing

    func startSession(
        flight: FiledIFRFlight,
        book: AirportBook,
        link: XPlaneLink?,
        navigator: Navigator?
    ) {
        filedFlight = flight
        previousInteractionId = nil
        altitudeDeviations = 0
        headingDeviations = 0
        squawkWarnings = 0
        missedHandoffWarnings = 0
        readbacksEvaluated = 0
        readbacksAccurate = 0
        frequencyChecksEvaluated = 0
        frequencyErrorsCount = 0
        altitudeHeadingChecksEvaluated = 0
        airspaceChecksEvaluated = 0
        phraseologyChecksEvaluated = 0
        phraseologyAccurate = 0
        debriefDeductions = []
        rejectedReplyLog = []
        airspaceViolations = []
        ctafCallGrades = []
        flightFollowingState = .none
        activeLightGunSignal = nil
        releaseStatus = .none
        activeHold = nil
        lostCommsExpectation = nil
        noGyroActive = false
        expectedReadbackItems = []
        lastATCSpokenText = nil
        lastATCNumbersSummary = nil
        altDeviationStart = nil
        hdgDeviationStart = nil
        squawkMismatchStart = nil
        handoffIssuedAt = nil
        lastComplianceCalloutAt = .distantPast
        lastVectorCalloutAt = .distantPast
        lastARTCCSectorKey = ""
        firedMilestones.removeAll()
        missedReported = false
        // Weather of an earlier flight must not be read out for this one.
        depMetarRaw = nil
        dstMetarRaw = nil

        let hourIdx = Calendar.current.component(.hour, from: Date()) % Self.atisLetters.count
        depAtisLetter = Self.atisLetters[hourIdx]
        dstAtisLetter = Self.atisLetters[(hourIdx + 3) % Self.atisLetters.count]

        let onGround = (link?.values[.groundSpeed] ?? 0) < 35 && (link?.values[.radioAltitude] ?? 0) < 120
        wasAirborne = !onGround
        radarContactEstablished = !onGround

        var c = ActiveIFRClearance()
        c.flightRules = flight.flightRules
        if flight.flightRules == .ifr {
            c.clearanceLimit = flight.destination
            c.route = flight.route.isEmpty ? "Direct" : flight.route
            c.expectAltFt = flight.cruiseAltitudeFt
            c.assignedSquawk = Self.randomIFRBeaconCode()
        } else {
            // VFR / VFR Flight Following (Spec 3.1): NO IFR squawk, altitude, or clearance limit until ATC assigns one!
            c.clearanceLimit = nil
            c.route = nil
            c.expectAltFt = nil
            c.assignedSquawk = nil
        }

        let depFacilities = Self.facilities(for: flight.departure, book: book)
        let dstFacilities = Self.facilities(for: flight.destination, book: book)
        let depPoint = link?.values[.latitude].flatMap { lat in
            link?.values[.longitude].map { GeoPoint(lat: lat, lon: $0) }
        } ?? navigator?.plan.first?.point
          ?? navigator?.database.find(flight.departure, near: nil).first(where: { $0.type == "A" })?.point

        if onGround {
            if flight.flightRules == .vfr {
                // Pure VFR on the ground: Ground -> Tower -> CTAF (never Clearance Delivery)
                if let gnd = depFacilities.first(where: { $0.role == "ground" }) {
                    c.activeFacilityName = gnd.name
                    c.activeFacilityRole = "ground"
                    c.activeFacilityFreqKhz = gnd.frequencyKhz
                } else if let twr = depFacilities.first(where: { $0.role == "tower" }) {
                    c.activeFacilityName = twr.name
                    c.activeFacilityRole = "tower"
                    c.activeFacilityFreqKhz = twr.frequencyKhz
                } else if let ctaf = depFacilities.first(where: { $0.role == "ctaf" }) {
                    c.activeFacilityName = ctaf.name
                    c.activeFacilityRole = "ctaf"
                    c.activeFacilityFreqKhz = ctaf.frequencyKhz
                }
            } else if flight.flightRules == .vfrFlightFollowing {
                // VFR Flight Following on the ground: Clearance/Ground at towered fields, CTAF at untowered fields
                let hasTower = depFacilities.contains(where: { $0.role == "tower" })
                if hasTower, let clnc = depFacilities.first(where: { $0.role == "clearance" }) {
                    c.activeFacilityName = clnc.name
                    c.activeFacilityRole = "clearance"
                    c.activeFacilityFreqKhz = clnc.frequencyKhz
                } else if hasTower, let gnd = depFacilities.first(where: { $0.role == "ground" }) {
                    c.activeFacilityName = gnd.name
                    c.activeFacilityRole = "ground"
                    c.activeFacilityFreqKhz = gnd.frequencyKhz
                } else if let ctaf = depFacilities.first(where: { $0.role == "ctaf" }) {
                    c.activeFacilityName = ctaf.name
                    c.activeFacilityRole = "ctaf"
                    c.activeFacilityFreqKhz = ctaf.frequencyKhz
                } else if let app = depFacilities.first(where: { $0.role == "approach" || $0.role == "departure" }) {
                    c.activeFacilityName = app.name
                    c.activeFacilityRole = "approach"
                    c.activeFacilityFreqKhz = app.frequencyKhz
                }
            } else {
                // IFR on the ground: real Clearance Delivery -> Ground -> local Approach/Departure -> ARTCC Center.
                // Never fabricate a 121.900 fallback frequency (Spec 1.3).
                if let clnc = depFacilities.first(where: { $0.role == "clearance" }) {
                    c.activeFacilityName = clnc.name
                    c.activeFacilityRole = "clearance"
                    c.activeFacilityFreqKhz = clnc.frequencyKhz
                } else if let gnd = depFacilities.first(where: { $0.role == "ground" }) {
                    c.activeFacilityName = gnd.name
                    c.activeFacilityRole = "ground"
                    c.activeFacilityFreqKhz = gnd.frequencyKhz
                } else if let app = depFacilities.first(where: { $0.role == "approach" || $0.role == "departure" }) {
                    c.activeFacilityName = app.name
                    c.activeFacilityRole = "clearance"
                    c.activeFacilityFreqKhz = app.frequencyKhz
                } else if let pos = depPoint {
                    let artcc = ARTCCDatabase.lookup(at: pos, altitudeFt: Double(flight.cruiseAltitudeFt))
                    c.activeFacilityName = artcc.sector.name
                    c.activeFacilityRole = "clearance"
                    c.activeFacilityFreqKhz = artcc.frequencyKhz
                    lastARTCCSectorKey = "\(artcc.sector.id):\(artcc.frequencyKhz)"
                } else {
                    c.activeFacilityName = ""
                    c.activeFacilityRole = "clearance"
                    c.activeFacilityFreqKhz = 0
                }
            }
            if let dep = depFacilities.first(where: { $0.role == "departure" || $0.role == "approach" }) {
                c.expectNextFreqKhz = dep.frequencyKhz
                c.expectNextFacilityName = dep.name
            }
        } else {
            // Airborne start
            if flight.flightRules == .ifr {
                c.assignedAltFt = Int(((link?.values[.altitude] ?? Double(flight.cruiseAltitudeFt)) / 500.0).rounded() * 500.0)
                c.isReleasedForTakeoff = true
                c.radarContact = true
            }
            if flight.flightRules == .vfr {
                if let twr = dstFacilities.first(where: { $0.role == "tower" }) {
                    c.activeFacilityName = twr.name
                    c.activeFacilityRole = "tower"
                    c.activeFacilityFreqKhz = twr.frequencyKhz
                } else if let ctaf = dstFacilities.first(where: { $0.role == "ctaf" }) {
                    c.activeFacilityName = ctaf.name
                    c.activeFacilityRole = "ctaf"
                    c.activeFacilityFreqKhz = ctaf.frequencyKhz
                }
            } else if let app = dstFacilities.first(where: { $0.role == "approach" }) {
                c.activeFacilityName = app.name
                c.activeFacilityRole = "approach"
                c.activeFacilityFreqKhz = app.frequencyKhz
            } else if let pos = depPoint {
                let artcc = ARTCCDatabase.lookup(at: pos, altitudeFt: link?.values[.altitude] ?? Double(flight.cruiseAltitudeFt))
                c.activeFacilityName = artcc.sector.name
                c.activeFacilityRole = "center"
                c.activeFacilityFreqKhz = artcc.frequencyKhz
                lastARTCCSectorKey = "\(artcc.sector.id):\(artcc.frequencyKhz)"
            } else {
                c.activeFacilityName = ""
                c.activeFacilityRole = "center"
                c.activeFacilityFreqKhz = 0
            }
        }
        clearance = c
    }

    // MARK: - Weather

    /// The weather at a station: the scenario's, its METAR, or what X-Plane has at the aircraft.
    func weather(at ident: String, values v: [DataRef: Double], variation: Double) -> StationWeather {
        if let trainerWeather { return StationWeather(trainerWeather) }
        let pascals = v[.seaLevelPressurePa] ?? 0
        let simAltimeter = pascals > 80_000 ? (pascals * 0.0002953 * 100).rounded() / 100 : nil
        let here = StationWeather(windDirMag: Self.normalizeHeading(v[.windFrom] ?? 0),
                                  windSpeedKt: Int((v[.windSpeed] ?? 0).rounded()),
                                  altimeterInHg: simAltimeter ?? 29.92)
        let raw = ident == filedFlight?.departure ? depMetarRaw : dstMetarRaw
        guard let raw, let metar = StationWeather(metar: raw, variation: variation) else { return here }
        // X-Plane set to weather of its own: the real altimeter setting would put the aircraft at the wrong height.
        if let simAltimeter, abs(simAltimeter - metar.altimeterInHg) > 0.15 { return here }
        return metar
    }

    func runway(at ident: String, weather: StationWeather, book: AirportBook) -> String? {
        Self.bestRunway(for: ident, windMag: weather.windDirMag ?? 220, book: book)
    }

    // MARK: - Build Authoritative World Snapshot

    func buildSnapshot(
        callsign: String,
        link: XPlaneLink?,
        navigator: Navigator?,
        book: AirportBook,
        triggerReason: String
    ) -> IFRWorldSnapshot {
        let v = link?.values ?? [:]
        let lat = v[.latitude] ?? 34.9878
        let lon = v[.longitude] ?? -81.0572
        let altFt = Int((v[.altitude] ?? 0).rounded())
        let iasKt = Int((v[.airspeed] ?? 0).rounded())
        let gsKt = Int((v[.groundSpeed] ?? 0).rounded())
        let hdgMag = Self.normalizeHeading(v[.heading] ?? 0)
        let vsFpm = Int((v[.verticalSpeed] ?? 0).rounded())
        let agl = v[.radioAltitude] ?? Double(max(0, altFt - 700))
        let onGround = gsKt < 38 && agl < 90

        let com1 = Int((v[.com1Active] ?? 0).rounded())
        let com2 = Int((v[.com2Active] ?? 0).rounded())
        let mic = Int((v[.micSelect] ?? 6).rounded())
        let activeTx = (mic == 7) ? com2 : com1
        let squawk = Int((v[.squawk] ?? 1200).rounded())
        let xpdrMode = Int((v[.transponderMode] ?? 2).rounded())
        let identActive = (link?.identUntil.map { Date() < $0 } ?? false) || (v[.transponderIdent] ?? 0) >= 1

        let depIdent = filedFlight?.departure ?? navigator?.plan.first?.ident ?? ""
        let dstIdent = filedFlight?.destination ?? navigator?.plan.last?.ident ?? depIdent

        let variation = navigator?.variation ?? FlightSimulator.magneticVariation(lat: lat, lon: lon)
        let depWeather = weather(at: depIdent, values: v, variation: variation)
        let dstWeather = weather(at: dstIdent, values: v, variation: variation)
        let depRwy = runway(at: depIdent, weather: depWeather, book: book)
        let dstRwy = runway(at: dstIdent, weather: dstWeather, book: book)
        // The controller gives the weather of the airport the flight is nearest to.
        let position = GeoPoint(lat: lat, lon: lon)
        let nearDestination = navigator.map { nav in
            guard let first = nav.plan.first, let last = nav.plan.last else { return false }
            return position.distance(to: last.point) < position.distance(to: first.point)
        } ?? false
        let current = nearDestination ? dstWeather : depWeather

        let artccLookup = ARTCCDatabase.lookup(at: position, altitudeFt: Double(altFt))
        let artccInfo = IFRWorldSnapshot.ARTCCInfo(
            id: artccLookup.sector.id,
            name: artccLookup.sector.name,
            frequencyKhz: artccLookup.frequencyKhz
        )

        var nearby = Self.facilities(for: depIdent, book: book)
        if dstIdent != depIdent {
            nearby.append(contentsOf: Self.facilities(for: dstIdent, book: book))
        }
        // Include live FAA ARTCC Center sector for current position
        if !nearby.contains(where: { abs($0.frequencyKhz - artccLookup.frequencyKhz) < 6 }) {
            nearby.append(IFRWorldSnapshot.FacilityFreq(
                airport: artccLookup.sector.id,
                role: "center",
                name: artccLookup.sector.name,
                frequencyKhz: artccLookup.frequencyKhz
            ))
        }
        // Ensure active assigned facility is present (only when real frequency > 0)
        if clearance.activeFacilityFreqKhz > 0,
           !nearby.contains(where: { abs($0.frequencyKhz - clearance.activeFacilityFreqKhz) < 6 }) {
            nearby.append(IFRWorldSnapshot.FacilityFreq(
                airport: dstIdent,
                role: clearance.activeFacilityRole,
                name: clearance.activeFacilityName,
                frequencyKhz: clearance.activeFacilityFreqKhz
            ))
        }
        // Ensure pending handoff facility is present when issued
        if let pending = clearance.pendingHandoff, pending.frequencyKhz > 0,
           !nearby.contains(where: { abs($0.frequencyKhz - pending.frequencyKhz) < 6 }) {
            nearby.append(IFRWorldSnapshot.FacilityFreq(
                airport: dstIdent,
                role: pending.facilityRole,
                name: pending.stationName,
                frequencyKhz: pending.frequencyKhz
            ))
        }

        let depRunways = Self.runwayEnds(for: depIdent, book: book)
        let dstRunways = Self.runwayEnds(for: dstIdent, book: book)
        let depTaxiways = book.entries[depIdent]?.taxiways ?? []
        let dstTaxiways = book.entries[dstIdent]?.taxiways ?? []

        let tunedStation = Self.matchTunedStation(freqKhz: activeTx, facilities: nearby)
            ?? "Unmonitored / Unknown (\(String(format: "%.3f", Double(activeTx) / 1000.0)))"

        let loadedApproach = navigator?.plan.first(where: { $0.leg?.kind == .approach })?.leg?.name
        let activeFix = navigator?.guidance?.to.ident
        let distActive = navigator?.guidance?.distance
        let distDest: Double? = {
            guard let last = navigator?.plan.last else { return nil }
            return position.distance(to: last.point)
        }()

        let availableApproaches = Self.availableApproaches(
            for: dstIdent,
            activeRunway: dstRwy,
            near: position,
            navigator: navigator
        )

        let tactical = computeApproachVectorHint(
            aircraft: position,
            aircraftHeadingMag: hdgMag,
            altFt: altFt,
            variation: variation,
            navigator: navigator,
            dstIdent: dstIdent,
            activeDstRunway: dstRwy
        )

        let phase = inferFlightPhase(
            onGround: onGround,
            gsKt: gsKt,
            aglFt: agl,
            vsFpm: vsFpm,
            distDestNm: distDest,
            tactical: tactical,
            navigator: navigator
        )

        let hdgTrue = normalized(Double(hdgMag) + variation)
        let mvaEstimate: SafeAltitudeEstimate? = onGround ? nil : SafeAltitudeEstimator.estimate(
            at: position,
            headingTrue: hdgTrue,
            obstacles: obstacleDatabaseOverride ?? ObstacleDatabase.Store.shared.database,
            elevationFtProvider: terrainElevationFtProvider
        )
        let nearbyTraffic = TrafficAdvisoryEngine.nearbyAdvisories(
            ownPosition: position,
            ownHeadingTrue: hdgTrue,
            ownAltFt: Double(altFt),
            traffic: Array((link?.traffic ?? [:]).values)
        )

        let positionState = IFRWorldSnapshot.PositionState(
            lat: lat, lon: lon, altFt: altFt, iasKt: iasKt, gsKt: gsKt,
            hdgMag: hdgMag, vsFpm: vsFpm, onGround: onGround
        )
        let filedPlanState = IFRWorldSnapshot.FiledIFRPlan(
            departure: depIdent,
            destination: dstIdent,
            alternate: filedFlight?.alternate.isEmpty == false ? filedFlight?.alternate : nil,
            routeString: filedFlight?.route ?? navigator?.plan.map(\.ident).joined(separator: " ") ?? "Direct",
            cruiseAltFt: filedFlight?.cruiseAltitudeFt ?? 6000,
            loadedApproach: loadedApproach,
            activeFix: activeFix,
            distToActiveNm: distActive.map { ($0 * 10).rounded() / 10 },
            distToDestNm: distDest.map { ($0 * 10).rounded() / 10 }
        )
        let weatherState = IFRWorldSnapshot.WeatherContext(
            depMetar: depMetarRaw,
            dstMetar: dstMetarRaw,
            depAtisLetter: depAtisLetter,
            dstAtisLetter: dstAtisLetter,
            activeDepRunway: depRwy,
            activeDstRunway: dstRwy,
            windDirMag: current.windDirMag ?? 0,
            windSpeedKt: current.windSpeedKt,
            altimeterInHg: current.altimeterInHg
        )
        let allowed = ATCRulesEngine.allowedActions(
            position: positionState,
            clearance: clearance,
            filedPlan: filedPlanState,
            weather: weatherState,
            tactical: tactical,
            availableApproaches: availableApproaches,
            nearbyFacilities: nearby,
            currentARTCC: artccInfo,
            mva: mvaEstimate,
            triggerReason: triggerReason
        )

        let failures = Self.activeFailureNames(values: v)
        let profile = AircraftProfile.current
        let telephony = AircraftProfile.effectiveATCTelephony
        let spokenCS = ATCEngine.phoneticCallsign(callsign, aircraftType: telephony)
        let shortCS = ATCEngine.abbreviatedCallsign(callsign, aircraftType: telephony)

        return IFRWorldSnapshot(
            callsign: callsign,
            spokenCallsign: spokenCS,
            shortCallsign: shortCS,
            aircraftTelephony: telephony,
            aircraftType: "\(profile.icaoType)\(filedFlight?.equipmentSuffix ?? "/G")",
            flightPhase: phase,
            position: positionState,
            radios: .init(com1Khz: com1, com2Khz: com2, micSelect: mic, activeTxKhz: activeTx, tunedStationName: tunedStation, squawk: squawk, xpdrMode: xpdrMode, identActive: identActive),
            filedPlan: filedPlanState,
            weather: weatherState,
            activeClearance: clearance,
            tacticalGeometry: tactical,
            availableApproaches: availableApproaches,
            nearbyFacilities: nearby,
            depRunways: depRunways,
            dstRunways: dstRunways,
            depTaxiways: depTaxiways,
            dstTaxiways: dstTaxiways,
            currentARTCC: artccInfo,
            estimatedMVA: mvaEstimate,
            nearbyTraffic: nearbyTraffic,
            allowedActions: allowed,
            activeFailures: failures,
            triggerReason: triggerReason
        )
    }

    // MARK: - Two-State Handoffs & Apply Response

    /// Completes an issued handoff only when the pilot tunes and checks in on the new frequency (Spec 1.5).
    @discardableResult
    func completeHandoffIfTuned(activeTxKhz: Int) -> Bool {
        guard clearance.handoffState == .issued,
              let pending = clearance.pendingHandoff,
              pending.frequencyKhz > 0,
              abs(activeTxKhz - pending.frequencyKhz) < 6 else {
            return false
        }
        clearance.activeFacilityName = pending.stationName
        clearance.activeFacilityFreqKhz = pending.frequencyKhz
        clearance.activeFacilityRole = pending.facilityRole
        clearance.pendingHandoff = nil
        clearance.handoffState = .complete
        handoffIssuedAt = nil
        // Checking in with a new facility starts a fresh exchange (old facility's readback expectations no longer apply)
        expectedReadbackItems = []
        return true
    }

    func apply(_ response: GeminiATCResponse, pilotText: String? = nil) {
        let priorATCSpoken = lastATCSpokenText
        if !response.spokenText.isEmpty {
            lastATCSpokenText = response.spokenText
            lastATCNumbersSummary = response.numbersSummary
        }
        if let delta = response.updatedClearance {
            applyClearanceDelta(delta)
        }
        // Two-state handoff (Spec 1.5): issuing a handoff records pendingHandoff (.issued)
        // and keeps activeFacility* on the OLD frequency until the pilot checks in on the new one.
        if let handoff = response.handoff, handoff.frequencyKhz > 0 {
            clearance.pendingHandoff = handoff
            clearance.handoffState = .issued
            handoffIssuedAt = Date()
        }
        if let audit = response.readbackAudit, !audit.expectedItems.isEmpty {
            readbacksEvaluated += 1
            if !audit.requiresCorrection && audit.missedItems.isEmpty {
                readbacksAccurate += 1
            } else {
                debriefDeductions.append(DebriefDeduction(
                    category: .readbacks,
                    atcSaid: priorATCSpoken ?? response.stationName,
                    pilotDid: pilotText ?? "(incomplete readback)",
                    correctResponse: "Read back: \(audit.missedItems.isEmpty ? audit.expectedItems.joined(separator: ", ") : audit.missedItems.joined(separator: ", "))"
                ))
            }
        }
        // Phraseology grading when ATC had to ask "say again" / "say request" on a garbled pilot transmission
        if let spoken = pilotText, !spoken.isEmpty {
            let lowReply = response.spokenText.lowercased()
            if lowReply.contains("say request") || (lowReply.contains("say again") && !spoken.lowercased().contains("say again")) {
                recordPhraseologyCheck(
                    passed: false,
                    atcSaid: response.spokenText,
                    pilotDid: spoken,
                    correctResponse: response.pilotSuggestion ?? "State callsign, position/altitude, and clear request"
                )
            }
        }

        // Track mandatory readback items for the pilot's next call (online & offline grading, Spec 1.6)
        if response.readbackAudit?.requiresCorrection == true {
            // Keep existing expected items pending until the pilot corrects the readback
        } else {
            expectedReadbackItems = Self.requiredReadbackItems(from: response)
        }
    }

    func applyClearanceDelta(_ delta: ActiveClearanceDelta) {
        if let v = delta.flightRules { clearance.flightRules = v }
        if let v = delta.clearanceLimit { clearance.clearanceLimit = v }
        if let v = delta.route { clearance.route = v }
        if let v = delta.assignedAltFt { clearance.assignedAltFt = v; altDeviationStart = nil }
        if let v = delta.altitudeRestriction { clearance.altitudeRestriction = v }
        if let v = delta.expectAltFt { clearance.expectAltFt = v }
        if let v = delta.lateralMode { clearance.lateralMode = v }
        if let v = delta.assignedHdgMag {
            clearance.assignedHdgMag = v
            clearance.lateralMode = .heading
            hdgDeviationStart = nil
        }
        if let v = delta.assignedSpeedKt { clearance.assignedSpeedKt = v }
        if let v = delta.assignedSquawk { clearance.assignedSquawk = v; squawkMismatchStart = nil }
        if let v = delta.clearedDirectFix {
            clearance.clearedDirectFix = v
            clearance.assignedHdgMag = nil
            clearance.lateralMode = .directFix
            hdgDeviationStart = nil
        }
        if let v = delta.clearedApproach { clearance.clearedApproach = v }
        if let v = delta.clearedRunway { clearance.clearedRunway = v }
        if let v = delta.holdInstruction { clearance.holdInstruction = v }
        if let v = delta.radarContact { clearance.radarContact = v; radarContactEstablished = v }
        if let v = delta.airspacePermission { clearance.airspacePermission = v }
        if let v = delta.isReleasedForTakeoff { clearance.isReleasedForTakeoff = v }
        if let v = delta.isLineUpAndWait { clearance.isLineUpAndWait = v }
        if let v = delta.isClearedToLand { clearance.isClearedToLand = v }
        if let v = delta.landingClearanceKind { clearance.landingClearanceKind = v }
        if let v = delta.voidTimeUTC { clearance.voidTimeUTC = v }

        // Explicit clearing semantics so new instructions can clear old ones (Spec 2.1)
        if delta.resumeOwnNavigation == true || delta.clearHeading == true {
            clearance.assignedHdgMag = nil
            clearance.lateralMode = .ownNavigation
            hdgDeviationStart = nil
        }
        if delta.clearSpeed == true {
            clearance.assignedSpeedKt = nil
        }
        if delta.clearApproach == true {
            clearance.clearedApproach = nil
            clearance.isClearedToLand = false
            clearance.landingClearanceKind = nil
        }
        if delta.clearHold == true {
            clearance.holdInstruction = nil
        }
        if delta.clearAltitudeRestriction == true {
            clearance.altitudeRestriction = nil
        }
    }

    /// Evaluates a pilot's spoken readback against pending `expectedReadbackItems` (used offline & online).
    func gradePendingReadback(pilotText: String) -> ReadbackAudit? {
        guard !expectedReadbackItems.isEmpty else { return nil }
        let eval = ATCEngine.evaluateTypedReadback(spoken: pilotText, expected: expectedReadbackItems)
        return ReadbackAudit(
            expectedItems: expectedReadbackItems.map(\.displayLabel),
            matchedItems: eval.matched.map(\.displayLabel),
            missedItems: eval.missed.map(\.displayLabel),
            requiresCorrection: !eval.missed.isEmpty,
            coachingNote: eval.missed.isEmpty ? nil : "Verify \(eval.missed.map(\.displayLabel).joined(separator: ", "))."
        )
    }

    private static func requiredReadbackItems(from response: GeminiATCResponse) -> [ReadbackItem] {
        var items: [ReadbackItem] = []
        if let d = response.updatedClearance {
            if let alt = d.assignedAltFt { items.append(.altitude(alt)) }
            if let exp = d.expectAltFt, exp != d.assignedAltFt { items.append(.expectAltitude(exp)) }
            if let hdg = d.assignedHdgMag { items.append(.heading(hdg)) }
            if let sqk = d.assignedSquawk { items.append(.squawk(sqk)) }
            if let rwy = d.clearedRunway, !rwy.isEmpty {
                let low = response.spokenText.lowercased()
                if low.contains("hold short") {
                    items.append(.holdShort(ReadbackItem.canonicalRunway(rwy)))
                } else {
                    items.append(.runway(ReadbackItem.canonicalRunway(rwy)))
                }
            }
        }
        if let h = response.handoff, h.frequencyKhz > 0, h.facilityRole != "ctaf" {
            items.append(.frequency(h.frequencyKhz))
        }
        return items
    }

    /// Issues an explicit holding clearance per FAA JO 7110.65BB 4-6-1..4-6-4 (Spec Phase 4).
    func issueHoldingClearance(
        _ hold: HoldingClearance,
        snapshot: IFRWorldSnapshot,
        coachMode: RadioCoachMode
    ) -> GeminiATCResponse {
        activeHold = hold
        let station = clearance.activeFacilityName.isEmpty ? snapshot.currentARTCC.name : clearance.activeFacilityName
        let role = clearance.activeFacilityRole
        let text = hold.spokenPhraseology(callsign: snapshot.shortCallsign)
        let delta = ActiveClearanceDelta(
            assignedAltFt: hold.altitudeFt,
            holdInstruction: text
        )
        return GeminiATCResponse(
            shouldRespond: true, stationName: station, facilityRole: role,
            spokenText: text,
            clearanceSegments: [text],
            numbersSummary: "Hold \(hold.cardinalDirection) of \(hold.fix), \(String(format: "%03d", hold.radialDeg)) radial, \(hold.altitudeFt), EFC \(hold.efcUTC)Z.",
            maskInTranscript: true, updatedClearance: delta, handoff: nil, readbackAudit: nil,
            pilotSuggestion: coachMode == .checkride ? nil : "Hold \(hold.cardinalDirection) of \(hold.fix) on the \(String(format: "%03d", hold.radialDeg)) radial, maintain \(hold.altitudeFt), EFC \(hold.efcUTC) Zulu, \(snapshot.shortCallsign)."
        )
    }

    /// Evaluates 14 CFR § 91.185 lost comms expectations whenever squawk 7600 or COM1 failure occurs.
    @discardableResult
    func evaluateLostCommsState(snapshot: IFRWorldSnapshot, meaFt: Int? = nil) -> LostCommsExpectation? {
        let is7600 = snapshot.radios.squawk == 7600
        let comFailed = snapshot.activeFailures.contains("COM1_FAILURE")
        guard is7600 || comFailed else { return nil }
        let exp = LostCommsExpectation.compute(
            clearance: clearance,
            filedRoute: snapshot.filedPlan.routeString,
            meaFt: meaFt ?? snapshot.estimatedMVA?.estimatedMvaFt
        )
        lostCommsExpectation = exp
        return exp
    }

    // MARK: - Closed-Loop 1 Hz Compliance & Milestone Monitor

    /// Evaluates live aircraft state every second and returns a proactive trigger reason if ATC should call the pilot.
    func evaluateProactiveTrigger(link: XPlaneLink?, navigator: Navigator?, book: AirportBook) -> String? {
        guard let link, link.isLive, let flight = filedFlight else { return nil }
        let now = Date()
        let v = link.values
        let altFt = v[.altitude] ?? 0
        let agl = v[.radioAltitude] ?? max(0, altFt - 700)
        let gsKt = v[.groundSpeed] ?? 0
        let hdg = Self.normalizeHeading(v[.heading] ?? 0)
        let onGround = gsKt < 38 && agl < 90

        let com1 = Int((v[.com1Active] ?? 0).rounded())
        let com2 = Int((v[.com2Active] ?? 0).rounded())
        let tunedActive = clearance.activeFacilityFreqKhz > 0
            && (abs(com1 - clearance.activeFacilityFreqKhz) < 6 || abs(com2 - clearance.activeFacilityFreqKhz) < 6)

        // 0. Airspace entry monitor (Spec 3.2 — Class B/C/D permission check)
        if !onGround, let lat = v[.latitude], let lon = v[.longitude],
           let spaces = airspacesOverride, !spaces.isEmpty {
            airspaceChecksEvaluated = max(1, airspaceChecksEvaluated)
            let pos = GeoPoint(lat: lat, lon: lon)
            let fieldElev = max(0, altFt - agl)
            let unauthorized = AirspaceMonitor.unauthorizedEntries(
                at: pos, altitudeFt: altFt, fieldElevationFt: fieldElev,
                permission: clearance.airspacePermission,
                activeFacilityRole: clearance.activeFacilityRole,
                in: spaces
            )
            for vEntry in unauthorized {
                let key = "airspace_\(vEntry.airspaceClass)_\(vEntry.airspaceName)"
                if !firedMilestones.contains(key) {
                    firedMilestones.insert(key)
                    airspaceViolations.append(vEntry)
                    let requiredAction = vEntry.airspaceClass == "B"
                        ? "Obtain explicit 'cleared into the Class Bravo' before entry"
                        : "Establish two-way radio communication with \(vEntry.airspaceName) before entry"
                    debriefDeductions.append(DebriefDeduction(
                        category: .airspace,
                        atcSaid: "Class \(vEntry.airspaceClass) \(vEntry.airspaceName) (\(vEntry.requiredPermission))",
                        pilotDid: "Entered Class \(vEntry.airspaceClass) at \(Int(altFt.rounded())) ft without authorization",
                        correctResponse: requiredAction
                    ))
                    return "airspace_violation"
                }
            }
        }

        // 1. Climbout handoff (Tower -> Departure passing 650 ft AGL; IFR or VFR FF only)
        if !onGround { wasAirborne = true }
        if wasAirborne && agl > 650 && !firedMilestones.contains("climbout_handoff") && clearance.activeFacilityRole == "tower"
            && clearance.flightRules != .vfr {
            firedMilestones.insert("climbout_handoff")
            return "climbout_handoff"
        }

        // 1.5. Arrival Approach Handoff & Approach Assignment (IFR only, 14-32 NM from destination)
        if clearance.flightRules == .ifr && !onGround && agl > 1200 && tunedActive &&
           clearance.clearedApproach == nil &&
           !firedMilestones.contains("arrival_approach_handoff") &&
           (clearance.activeFacilityRole == "center" || clearance.activeFacilityRole == "departure"),
           let lat = v[.latitude], let lon = v[.longitude] {
            let pos = GeoPoint(lat: lat, lon: lon)
            let destPoint = navigator?.plan.last?.point
                ?? navigator?.database.find(flight.destination, near: pos).first(where: { $0.type == "A" })?.point
            if let destPoint {
                let distDst = pos.distance(to: destPoint)
                if distDst <= 32.0 && distDst >= 14.0 {
                    firedMilestones.insert("arrival_approach_handoff")
                    return "arrival_approach_handoff"
                }
            }
        }

        // 2. FAF Handoff & Proactive PTAC Vectors-to-Final (IFR only)
        if clearance.flightRules == .ifr, let lat = v[.latitude], let lon = v[.longitude] {
            let variation = navigator?.variation ?? FlightSimulator.magneticVariation(lat: lat, lon: lon)
            let dstWx = weather(at: flight.destination, values: v, variation: variation)
            let activeDstRwy = runway(at: flight.destination, weather: dstWx, book: book)
            if let hint = computeApproachVectorHint(
                aircraft: GeoPoint(lat: lat, lon: lon),
                aircraftHeadingMag: hdg,
                altFt: Int(altFt),
                variation: variation,
                navigator: navigator,
                dstIdent: flight.destination,
                activeDstRunway: activeDstRwy
            ) {
                if clearance.clearedApproach != nil && hint.distToFafNm <= 2.2 && !firedMilestones.contains("faf_tower_handoff") && clearance.activeFacilityRole == "approach" {
                    firedMilestones.insert("faf_tower_handoff")
                    return "faf_tower_handoff"
                }
                // Proactive PTAC Vectors-to-Final only when legal to join outside gate (Spec 1.1)
                if clearance.clearedApproach == nil &&
                   hint.canIssueApproachClearance && !hint.needsResequence &&
                   hint.runwayMismatchWarning == nil &&
                   hint.distToFafNm <= 12.0 && hint.distToFafNm >= 3.0 &&
                   now.timeIntervalSince(lastVectorCalloutAt) > 65 && tunedActive &&
                   (clearance.activeFacilityRole == "approach" || clearance.activeFacilityRole == "center") {
                    lastVectorCalloutAt = now
                    return "ptac_approach_clearance"
                }
            }
        }

        // Landed: the next takeoff is not a go-around.
        if onGround && wasAirborne {
            clearance.clearedApproach = nil
            clearance.isClearedToLand = false
        }

        // 3. Missed approach
        let leg = navigator?.target?.leg
        let flyingMissed = leg?.missed == true
        let onApproach = clearance.clearedApproach != nil || clearance.isClearedToLand || leg?.kind == .approach
        let goingAround = wasAirborne && (v[.togaStatus] ?? 0) >= 1 && !onGround && onApproach
        if flyingMissed || goingAround {
            if !missedReported {
                missedReported = true
                clearance.clearedApproach = nil
                clearance.isClearedToLand = false
                firedMilestones.remove("faf_tower_handoff")
                return "missed_approach_initiated"
            }
        } else if clearance.clearedApproach != nil || clearance.isClearedToLand || onGround {
            missedReported = false
        }

        // 3.5. En-route ARTCC Center sector boundary handoff
        if !onGround && agl > 2200 && tunedActive &&
           (clearance.activeFacilityRole == "departure" || clearance.activeFacilityRole == "center"),
           let lat = v[.latitude], let lon = v[.longitude] {
            let pos = GeoPoint(lat: lat, lon: lon)
            let distDep = navigator?.plan.first.map { pos.distance(to: $0.point) } ?? 99
            let distDst = navigator?.plan.last.map { pos.distance(to: $0.point) } ?? 99
            if distDep > 18 && distDst > 22 {
                let artcc = ARTCCDatabase.lookup(at: pos, altitudeFt: altFt)
                let key = "\(artcc.sector.id):\(artcc.frequencyKhz)"
                if key != lastARTCCSectorKey && abs(artcc.frequencyKhz - clearance.activeFacilityFreqKhz) >= 6 {
                    lastARTCCSectorKey = key
                    return "artcc_sector_handoff"
                }
            }
        }

        // Compliance checks require minimum 45s cooldown between controller nags
        guard now.timeIntervalSince(lastComplianceCalloutAt) > 45 else { return nil }

        // 4. Missed Frequency Handoff (> 35s after handoff issued without tuning the pending new freq)
        if clearance.handoffState == .issued, let pending = clearance.pendingHandoff, let issued = handoffIssuedAt {
            let tunedNew = abs(com1 - pending.frequencyKhz) < 6 || abs(com2 - pending.frequencyKhz) < 6
            if !tunedNew && now.timeIntervalSince(issued) > 35 {
                missedHandoffWarnings += 1
                let freqStr = String(format: "%.3f", Double(pending.frequencyKhz) / 1000.0)
                let curStr = String(format: "%.3f", Double(com1) / 1000.0)
                recordFrequencyCheck(
                    passed: false,
                    atcSaid: "Contact \(pending.stationName) on \(freqStr)",
                    pilotDid: "Stayed on \(curStr) more than 35 seconds after handoff",
                    correctResponse: "Tune \(pending.stationName) \(freqStr) MHz and check in"
                )
                handoffIssuedAt = now
                lastComplianceCalloutAt = now
                return "missed_frequency_handoff"
            }
        }

        guard !onGround, tunedActive else { return nil }

        // 5. Altitude deviation (> ±260 ft while level / VS small)
        if let targetAlt = clearance.assignedAltFt, clearance.clearedApproach == nil {
            altitudeHeadingChecksEvaluated = max(1, altitudeHeadingChecksEvaluated)
            let err = abs(altFt - Double(targetAlt))
            let vs = abs(v[.verticalSpeed] ?? 0)
            if err > 260 && vs < 250 {
                if altDeviationStart == nil { altDeviationStart = now }
                if let start = altDeviationStart, now.timeIntervalSince(start) > 15 {
                    altitudeDeviations += 1
                    debriefDeductions.append(DebriefDeduction(
                        category: .altitudeHeading,
                        atcSaid: "Maintain \(targetAlt) ft",
                        pilotDid: "Flew at \(Int(altFt.rounded())) ft (deviation \(Int(err.rounded())) ft)",
                        correctResponse: "Maintain assigned altitude \(targetAlt) ft (±100 ft)"
                    ))
                    altDeviationStart = nil
                    lastComplianceCalloutAt = now
                    return "altitude_deviation"
                }
            } else {
                altDeviationStart = nil
            }
        }

        // 6. Heading deviation (> 16° off assigned vector for > 20s)
        if let targetHdg = clearance.assignedHdgMag, clearance.clearedApproach == nil {
            altitudeHeadingChecksEvaluated = max(1, altitudeHeadingChecksEvaluated)
            let diff = abs(Self.headingDelta(from: Double(hdg), to: Double(targetHdg)))
            if diff > 16 {
                if hdgDeviationStart == nil { hdgDeviationStart = now }
                if let start = hdgDeviationStart, now.timeIntervalSince(start) > 20 {
                    headingDeviations += 1
                    debriefDeductions.append(DebriefDeduction(
                        category: .altitudeHeading,
                        atcSaid: String(format: "Fly heading %03d", targetHdg),
                        pilotDid: String(format: "Flew heading %03d (off by %d°)", hdg, Int(diff.rounded())),
                        correctResponse: String(format: "Turn to assigned heading %03d", targetHdg)
                    ))
                    hdgDeviationStart = nil
                    lastComplianceCalloutAt = now
                    return "heading_deviation"
                }
            } else {
                hdgDeviationStart = nil
            }
        }

        // 7. Wrong Squawk or Transponder STBY airborne
        if let targetSqk = clearance.assignedSquawk {
            let sqk = Int((v[.squawk] ?? 1200).rounded())
            let xpdr = Int((v[.transponderMode] ?? 2).rounded())
            if sqk != targetSqk || xpdr < 2 {
                if squawkMismatchStart == nil { squawkMismatchStart = now }
                if let start = squawkMismatchStart, now.timeIntervalSince(start) > 30 {
                    squawkWarnings += 1
                    squawkMismatchStart = nil
                    lastComplianceCalloutAt = now
                    return "transponder_squawk_check"
                }
            } else {
                squawkMismatchStart = nil
            }
        }

        return nil
    }

    // MARK: - Live Cockpit Checks from ActiveClearance

    func buildLiveChecks(link: XPlaneLink?, navigator: Navigator?) -> [CockpitCheck] {
        guard let v = link?.values else { return [] }
        var checks: [CockpitCheck] = []

        let com1 = Int((v[.com1Active] ?? 0).rounded())
        let com2 = Int((v[.com2Active] ?? 0).rounded())
        let targetFreq = (clearance.handoffState == .issued ? clearance.pendingHandoff?.frequencyKhz : nil)
            ?? clearance.activeFacilityFreqKhz
        let targetName = (clearance.handoffState == .issued ? clearance.pendingHandoff?.stationName : nil)
            ?? clearance.activeFacilityName
        if targetFreq > 0 {
            let tuned = abs(com1 - targetFreq) < 6 || abs(com2 - targetFreq) < 6
            checks.append(CockpitCheck(
                id: "ai_com",
                label: "COM · \(targetName)",
                detail: String(format: "%.3f MHz", Double(targetFreq) / 1000.0),
                satisfied: tuned
            ))
        }

        if let sqk = clearance.assignedSquawk {
            let cur = Int((v[.squawk] ?? 1200).rounded())
            let mode = Int((v[.transponderMode] ?? 0).rounded())
            checks.append(CockpitCheck(
                id: "ai_sqk",
                label: "XPDR Squawk \(String(format: "%04d", sqk))",
                detail: mode >= 2 ? "ALT" : "Set ALT mode",
                satisfied: cur == sqk && mode >= 2
            ))
        }

        if let alt = clearance.assignedAltFt {
            let sel = Int((v[.selectedAltitude] ?? 0).rounded())
            checks.append(CockpitCheck(
                id: "ai_alt",
                label: "ALT SEL \(alt) ft",
                detail: "Bug \(sel) ft",
                satisfied: abs(sel - alt) <= 100
            ))
        }

        if let hdg = clearance.assignedHdgMag {
            let bug = Self.normalizeHeading(v[.headingBug] ?? 0)
            let ok = abs(Self.headingDelta(from: Double(bug), to: Double(hdg))) <= 5
            checks.append(CockpitCheck(
                id: "ai_hdg",
                label: String(format: "HDG Bug %03d°", hdg),
                detail: String(format: "Set %03d°", bug),
                satisfied: ok
            ))
        }

        if let app = clearance.clearedApproach {
            let loaded = navigator?.plan.contains(where: { $0.leg?.kind == .approach }) ?? false
            checks.append(CockpitCheck(
                id: "ai_app",
                label: "Approach Loaded",
                detail: app,
                satisfied: loaded
            ))
        }

        return checks
    }

    // MARK: - Dynamic Aviation Custom Vocabulary for `gemini-transcribe-1`

    func buildCustomVocabulary(callsign: String, navigator: Navigator?, book: AirportBook, link: XPlaneLink? = nil) -> [String] {
        var terms: [String] = [
            callsign,
            AircraftProfile.effectiveATCTelephony,
            AircraftProfile.current.icaoType,
            "IFR", "VFR", "ATIS", "CRAFT", "CTAF", "UNICOM",
            "RNAV", "LPV", "LNAV", "ILS", "LOC", "VOR", "DME", "GPS", "VLOC",
            "squawk", "ident", "altimeter", "maintain", "climb", "descend",
            "cleared direct", "cleared for takeoff", "line up and wait", "hold short",
            "vectors to final", "established", "missed approach", "go around",
            "unable", "wilco", "roger", "say again", "Pan-Pan", "Mayday",
            "holding", "HILPT", "procedure turn", "full stop", "touch and go", "stop and go", "the option"
        ]
        if let f = filedFlight {
            terms.append(f.departure)
            terms.append(f.destination)
            if !f.alternate.isEmpty { terms.append(f.alternate) }
            if let depName = book.entries[f.departure]?.name { terms.append(depName) }
            if let dstName = book.entries[f.destination]?.name { terms.append(dstName) }
            if let depTwys = book.entries[f.departure]?.taxiways { terms.append(contentsOf: depTwys.prefix(8)) }
            if let dstTwys = book.entries[f.destination]?.taxiways { terms.append(contentsOf: dstTwys.prefix(8)) }
        }
        if let lat = link?.values[.latitude], let lon = link?.values[.longitude] {
            let artcc = ARTCCDatabase.lookup(at: GeoPoint(lat: lat, lon: lon), altitudeFt: link?.values[.altitude] ?? 6000)
            terms.append(artcc.sector.name)
        }
        if let plan = navigator?.plan {
            for wp in plan {
                terms.append(wp.ident)
                if let proc = wp.leg?.name, !proc.isEmpty { terms.append(proc) }
            }
        }
        return terms
    }

    // MARK: - Seamless Offline Deterministic Controller (Zero Internet / No API Key)

    func offlineFallbackResponse(
        snapshot: IFRWorldSnapshot,
        pilotText: String?,
        coachMode: RadioCoachMode
    ) -> GeminiATCResponse {
        let cs = snapshot.spokenCallsign
        let shortCS = snapshot.shortCallsign
        let dep = snapshot.filedPlan.departure
        let dst = snapshot.filedPlan.destination
        let role = clearance.activeFacilityRole
        let station = clearance.activeFacilityName.isEmpty ? snapshot.currentARTCC.name : clearance.activeFacilityName
        let altimeter = String(format: "%.2f", snapshot.weather.altimeterInHg)
        let rawPilot = (pilotText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let low = rawPilot.lowercased()

        // 1. Proactive triggers (ATC-initiated)
        switch snapshot.triggerReason {
        case "altitude_deviation":
            let alt = clearance.assignedAltFt ?? snapshot.filedPlan.cruiseAltFt
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), say altitude. Verify level at \(alt), altimeter \(altimeter).",
                clearanceSegments: ["\(cs), say altitude, verify level at \(alt)."],
                numbersSummary: "Altitude \(alt), altimeter \(altimeter).",
                maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "\(station), \(cs), returning to \(alt)."
            )

        case "heading_deviation":
            let hdg = clearance.assignedHdgMag ?? snapshot.position.hdgMag
            let hdgStr = String(format: "%03d", hdg)
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), check heading, fly heading \(hdgStr).",
                clearanceSegments: ["\(cs), fly heading \(hdgStr)."],
                numbersSummary: "Heading \(hdgStr).",
                maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Heading \(hdgStr), \(cs)."
            )

        case "transponder_squawk_check":
            let sqk = clearance.assignedSquawk ?? Self.randomIFRBeaconCode()
            let sqkStr = String(format: "%04d", sqk)
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), check transponder, squawk \(sqkStr) and ident.",
                clearanceSegments: ["\(cs), squawk \(sqkStr) and ident."],
                numbersSummary: "Squawk \(sqkStr).",
                maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Squawking \(sqkStr) and ident, \(cs)."
            )

        case "missed_frequency_handoff":
            if let pending = clearance.pendingHandoff, pending.frequencyKhz > 0 {
                let freqStr = String(format: "%.3f", Double(pending.frequencyKhz) / 1000.0)
                return GeminiATCResponse(
                    shouldRespond: true, stationName: station, facilityRole: role,
                    spokenText: "\(shortCS), contact \(pending.stationName) on \(freqStr).",
                    clearanceSegments: ["\(shortCS), contact \(pending.stationName) on \(freqStr)."],
                    numbersSummary: "\(pending.stationName) \(freqStr).",
                    maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil,
                    pilotSuggestion: coachMode == .checkride ? nil : "Over to \(pending.stationName) \(freqStr), \(shortCS)."
                )
            }

        case "missed_approach_initiated":
            let climbAlt = max(clearance.assignedAltFt ?? snapshot.filedPlan.cruiseAltFt, snapshot.position.altFt + 1500)
            let roundedClimb = ((climbAlt + 499) / 500) * 500
            let delta = ActiveClearanceDelta(assignedAltFt: roundedClimb, isClearedToLand: false)
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(shortCS), roger going missed, climb and maintain \(roundedClimb), fly published missed approach, say intentions.",
                clearanceSegments: ["\(shortCS), roger going missed, climb and maintain \(roundedClimb), fly published missed approach, say intentions."],
                numbersSummary: "Climb and maintain \(roundedClimb).",
                maskInTranscript: false, updatedClearance: delta, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Climbing to \(roundedClimb), published missed, \(shortCS)."
            )

        case "arrival_approach_handoff":
            let appFacility = snapshot.nearbyFacilities.first(where: { $0.airport == dst && $0.role == "approach" })
            let spokenApp: String = {
                if let hint = snapshot.tacticalGeometry {
                    return Self.spokenApproachName(approachTitle: hint.approachName, runway: hint.runway)
                }
                if let app = snapshot.availableApproaches.first {
                    return Self.spokenApproachName(approachTitle: app.name, runway: app.runway)
                }
                if let rwy = snapshot.weather.activeDstRunway {
                    return "vectors runway \(ReadbackItem.displayRunway(rwy))"
                }
                return "approach instructions"
            }()
            // Safe altitude (Spec 1.4): never descend to FAF altitude or an invented 3,000 ft.
            // Use published initial/segment altitude only if known and <= current assigned altitude; otherwise keep current assignment.
            let currentAlt = clearance.assignedAltFt ?? snapshot.filedPlan.cruiseAltFt
            let publishedSegmentAlt = snapshot.availableApproaches.first?.minSafeAltFt
            let safeDescentAlt: Int? = {
                guard let pub = publishedSegmentAlt, pub < currentAlt else { return nil }
                return pub
            }()
            let altClause = safeDescentAlt.map { "descend and maintain \($0), " } ?? "maintain \(currentAlt), "
            let delta = safeDescentAlt.map { ActiveClearanceDelta(assignedAltFt: $0) }

            if let appFacility, abs(appFacility.frequencyKhz - clearance.activeFacilityFreqKhz) >= 6 {
                let handoff = FacilityHandoff(stationName: appFacility.name, frequencyKhz: appFacility.frequencyKhz, facilityRole: "approach")
                let freqStr = String(format: "%.3f", Double(appFacility.frequencyKhz) / 1000.0)
                return GeminiATCResponse(
                    shouldRespond: true, stationName: station, facilityRole: role,
                    spokenText: "\(shortCS), \(altClause)expect \(spokenApp). Contact \(appFacility.name) on \(freqStr).",
                    clearanceSegments: [
                        "\(shortCS), \(altClause)",
                        "expect \(spokenApp),",
                        "contact \(appFacility.name) on \(freqStr)."
                    ],
                    numbersSummary: "\(safeDescentAlt.map { "Descend \($0)" } ?? "Maintain \(currentAlt)"), \(appFacility.name) \(freqStr).",
                    maskInTranscript: true,
                    updatedClearance: delta,
                    handoff: handoff, readbackAudit: nil,
                    pilotSuggestion: coachMode == .checkride ? nil : "\(safeDescentAlt.map { "Descend and maintain \($0)" } ?? "Maintain \(currentAlt)"), over to \(appFacility.name) \(freqStr), \(shortCS)."
                )
            } else {
                return GeminiATCResponse(
                    shouldRespond: true, stationName: station, facilityRole: role,
                    spokenText: "\(shortCS), \(altClause)\(dst) altimeter \(altimeter), expect \(spokenApp).",
                    clearanceSegments: [
                        "\(shortCS), \(altClause)",
                        "\(dst) altimeter \(altimeter),",
                        "expect \(spokenApp)."
                    ],
                    numbersSummary: "\(safeDescentAlt.map { "Descend \($0)" } ?? "Maintain \(currentAlt)"), altimeter \(altimeter).",
                    maskInTranscript: false,
                    updatedClearance: delta,
                    handoff: nil, readbackAudit: nil,
                    pilotSuggestion: coachMode == .checkride ? nil : "\(safeDescentAlt.map { "Descend and maintain \($0)" } ?? "Maintain \(currentAlt)"), expect \(spokenApp), \(shortCS)."
                )
            }

        case "ptac_approach_clearance":
            if let hint = snapshot.tacticalGeometry {
                return makeApproachVectorResponse(hint: hint, cs: cs, shortCS: shortCS, station: station, role: "approach", coachMode: coachMode)
            }

        case "climbout_handoff":
            let depFreq = snapshot.nearbyFacilities.first(where: { $0.airport == dep && ($0.role == "departure" || $0.role == "approach") })
                ?? snapshot.nearbyFacilities.first(where: { $0.role == "departure" || $0.role == "approach" })
            let nextKhz = depFreq?.frequencyKhz ?? snapshot.currentARTCC.frequencyKhz
            let nextName = depFreq?.name ?? snapshot.currentARTCC.name
            let nextRole = depFreq != nil ? "departure" : "center"
            let handoff = FacilityHandoff(stationName: nextName, frequencyKhz: nextKhz, facilityRole: nextRole)
            let freqStr = String(format: "%.3f", Double(nextKhz) / 1000.0)
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: "tower",
                spokenText: "\(cs), contact \(nextName) on \(freqStr).",
                clearanceSegments: ["\(cs), contact \(nextName) on \(freqStr)."],
                numbersSummary: freqStr,
                maskInTranscript: false, updatedClearance: nil, handoff: handoff, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Over to \(nextName) \(freqStr), \(cs)."
            )

        case "faf_tower_handoff":
            if let twr = snapshot.nearbyFacilities.first(where: { $0.airport == dst && $0.role == "tower" }) {
                let handoff = FacilityHandoff(stationName: twr.name, frequencyKhz: twr.frequencyKhz, facilityRole: "tower")
                let freqStr = String(format: "%.3f", Double(twr.frequencyKhz) / 1000.0)
                return GeminiATCResponse(
                    shouldRespond: true, stationName: station, facilityRole: "approach",
                    spokenText: "\(cs), contact \(twr.name) on \(freqStr).",
                    clearanceSegments: ["\(cs), contact \(twr.name) on \(freqStr)."],
                    numbersSummary: freqStr,
                    maskInTranscript: false, updatedClearance: nil, handoff: handoff, readbackAudit: nil,
                    pilotSuggestion: coachMode == .checkride ? nil : "Tower \(freqStr), \(cs)."
                )
            } else {
                // Untowered destination (FAA JO 7110.65BB 4-2-10 & 4-8-8, Spec 1.3):
                // Never invent a tower frequency. Issue IFR cancellation instructions + advisory frequency release.
                let ctaf = snapshot.nearbyFacilities.first(where: { $0.airport == dst && $0.role == "ctaf" })
                let handoff = ctaf.map { FacilityHandoff(stationName: $0.name, frequencyKhz: $0.frequencyKhz, facilityRole: "ctaf") }
                let text = "\(cs), report cancellation of IFR this frequency or with \(station), change to advisory frequency approved."
                return GeminiATCResponse(
                    shouldRespond: true, stationName: station, facilityRole: role,
                    spokenText: text,
                    clearanceSegments: [
                        "\(cs), report cancellation of IFR this frequency or with \(station),",
                        "change to advisory frequency approved."
                    ],
                    numbersSummary: ctaf.map { "CTAF " + String(format: "%.3f", Double($0.frequencyKhz) / 1000.0) },
                    maskInTranscript: false, updatedClearance: nil, handoff: handoff, readbackAudit: nil,
                    pilotSuggestion: coachMode == .checkride ? nil : "Change to advisory frequency approved, will cancel IFR on the ground, \(shortCS)."
                )
            }

        case "artcc_sector_handoff":
            let nextKhz = snapshot.currentARTCC.frequencyKhz
            let nextName = snapshot.currentARTCC.name
            let handoff = FacilityHandoff(stationName: nextName, frequencyKhz: nextKhz, facilityRole: "center")
            let freqStr = String(format: "%.3f", Double(nextKhz) / 1000.0)
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), contact \(nextName) on \(freqStr).",
                clearanceSegments: ["\(cs), contact \(nextName) on \(freqStr)."],
                numbersSummary: freqStr,
                maskInTranscript: false, updatedClearance: nil, handoff: handoff, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Over to \(nextName) \(freqStr), \(cs)."
            )

        default:
            break
        }

        // 2. Pilot-initiated deterministic replies (Spec 1.7 & 1.6)
        // Priority 1: Emergencies, Urgency & Special Situations (JO 7110.65BB 10-2-1, 10-2-7, 10-2-8, 3-2-1, 7-5-1)
        if low.contains("mayday") || low.contains("engine fail") || low.contains("engine out") || low.contains("engine trouble")
            || low.contains("rough engine") || low.contains("losing power") || low.contains("declaring emergency") || low.contains("emergency") {
            let sqkClause = snapshot.radios.squawk == 7700 ? "" : " squawk 7700,"
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), roger Mayday,\(sqkClause) altimeter \(altimeter), say intentions, souls on board, and fuel remaining when able.",
                clearanceSegments: [
                    "\(cs), roger Mayday,\(sqkClause) altimeter \(altimeter),",
                    "say intentions, souls on board, and fuel remaining when able."
                ],
                numbersSummary: "Altimeter \(altimeter).",
                maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "\(shortCS), requesting vectors to nearest airport, two souls on board."
            )
        }

        // VFR into IMC (JO 7110.65BB 10-2-7, Spec 3.6)
        if low.contains("in the clouds") || low.contains("inadvertent imc") || low.contains("vfr into imc")
            || low.contains("lost visual") || low.contains("cannot maintain vfr") || low.contains("stuck in imc") {
            let safeAlt = max(snapshot.estimatedMVA?.estimatedMvaFt ?? 0, ((snapshot.position.altFt + 1000) / 500) * 500)
            let delta = ActiveClearanceDelta(assignedAltFt: safeAlt)
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), roger, keep your wings level, climb and maintain \(safeAlt), altimeter \(altimeter). Advise if you are instrument rated and say heading.",
                clearanceSegments: [
                    "\(cs), keep your wings level, climb and maintain \(safeAlt),",
                    "altimeter \(altimeter), advise if instrument rated."
                ],
                numbersSummary: "Maintain \(safeAlt), altimeter \(altimeter).",
                maskInTranscript: false, updatedClearance: delta, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Maintaining \(safeAlt), wings level, requesting vectors to VMC, \(shortCS)."
            )
        }

        // Lost pilot (JO 7110.65BB 10-2-8, Spec 3.6)
        if low.contains("i am lost") || low.contains("i'm lost") || low.contains("unsure of position") || low.contains("lost position") {
            let sqk = clearance.assignedSquawk ?? Self.randomIFRBeaconCode()
            let sqkStr = String(format: "%04d", sqk)
            let delta = ActiveClearanceDelta(assignedSquawk: sqk)
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), \(station), squawk \(sqkStr) and ident, maintain current heading and altitude, altimeter \(altimeter), stand by for radar vectors.",
                clearanceSegments: ["\(cs), squawk \(sqkStr) and ident, maintain heading and altitude."],
                numbersSummary: "Squawk \(sqkStr), altimeter \(altimeter).",
                maskInTranscript: false, updatedClearance: delta, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Squawking \(sqkStr) and ident, \(shortCS)."
            )
        }

        // Special VFR (JO 7110.65BB 7-5-1 — pilot-requested ONLY, Spec 3.6)
        if low.contains("special vfr") {
            let svfrAlt = min(3000, max(1500, ((snapshot.position.altFt + 500) / 500) * 500))
            let delta = ActiveClearanceDelta(assignedAltFt: svfrAlt, airspacePermission: .twoWayEstablished)
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), cleared into the \(dst) surface area, maintain Special VFR conditions at or below \(svfrAlt), remain clear of clouds, altimeter \(altimeter).",
                clearanceSegments: [
                    "\(cs), cleared into the \(dst) surface area,",
                    "maintain Special VFR conditions at or below \(svfrAlt), remain clear of clouds."
                ],
                numbersSummary: "Special VFR at or below \(svfrAlt).",
                maskInTranscript: false, updatedClearance: delta, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Cleared Special VFR at or below \(svfrAlt), clear of clouds, \(shortCS)."
            )
        }

        // Light gun signals after radio failure (JO 7110.65BB 3-2-1, Spec 3.6)
        if low.contains("light gun") || low.contains("radio failure") {
            let signal: LightGunSignal = snapshot.position.onGround ? .steadyGreen : .steadyGreen
            activeLightGunSignal = signal
            let meaning = signal.meaning(onGround: snapshot.position.onGround)
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: "tower",
                spokenText: "\(cs), Tower light gun signal: \(signal.rawValue) (\(meaning)).",
                clearanceSegments: ["\(cs), light gun: \(signal.rawValue) — \(meaning)."],
                numbersSummary: "\(signal.rawValue): \(meaning).",
                maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil, pilotSuggestion: nil
            )
        }

        if low.contains("pan-pan") || low.contains("pan pan") {
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), roger Pan-Pan, say nature of urgency and intentions.",
                clearanceSegments: ["\(cs), roger Pan-Pan, say nature of urgency and intentions."],
                numbersSummary: nil, maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "\(shortCS), requesting priority vectors to \(dst)."
            )
        }

        // Priority 2: Say again / Unable / Go-around / Cancel IFR / Weather deviation (Spec 1.7)
        if low.contains("say again") || low.contains("repeat") {
            let repeated = lastATCSpokenText ?? "\(shortCS), \(station), say request."
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: repeated,
                clearanceSegments: [repeated],
                numbersSummary: lastATCNumbersSummary,
                maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil,
                pilotSuggestion: nil
            )
        }

        if low.contains("unable") {
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(shortCS), roger unable, maintain \(clearance.assignedAltFt ?? snapshot.position.altFt), say intentions.",
                clearanceSegments: ["\(shortCS), roger unable, say intentions."],
                numbersSummary: nil, maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "\(shortCS), requesting alternate clearance."
            )
        }

        if low.contains("going around") || low.contains("go around") || low.contains("missed approach") || low.contains("going missed") {
            let safeClimb = max(clearance.assignedAltFt ?? snapshot.filedPlan.cruiseAltFt, ((snapshot.position.altFt + 1500) / 500) * 500)
            let delta = ActiveClearanceDelta(assignedAltFt: safeClimb, isClearedToLand: false)
            clearance.clearedApproach = nil
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(shortCS), roger going around, climb and maintain \(safeClimb), fly runway heading, say intentions.",
                clearanceSegments: ["\(shortCS), roger going around, climb and maintain \(safeClimb), fly runway heading, say intentions."],
                numbersSummary: "Climb and maintain \(safeClimb).",
                maskInTranscript: false, updatedClearance: delta, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Climb and maintain \(safeClimb), runway heading, \(shortCS)."
            )
        }

        if low.contains("cancel ifr") || low.contains("canceling ifr") || low.contains("cancelling ifr") {
            // FAA JO 7110.65BB 4-2-10: Airborne IFR cancellation only when in VMC; always allowed on the ground!
            let inIMC: Bool = {
                if snapshot.position.onGround { return false }
                if let tw = trainerWeather {
                    if let ceil = tw.ceilingFtAGL, ceil < 1000 { return true }
                    if tw.visibilitySM < 3.0 { return true }
                }
                if let rawMetar = dstMetarRaw ?? depMetarRaw, Self.metarIndicatesIMC(rawMetar) {
                    return true
                }
                return false
            }()
            if inIMC {
                return GeminiATCResponse(
                    shouldRespond: true, stationName: station, facilityRole: role,
                    spokenText: "\(shortCS), unable to cancel IFR in IMC — advise when VFR and clear of clouds.",
                    clearanceSegments: ["\(shortCS), unable, advise when in VMC."],
                    numbersSummary: nil, maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil, pilotSuggestion: nil
                )
            }
            let delta = ActiveClearanceDelta(
                flightRules: .vfr,
                assignedSquawk: 1200,
                radarContact: false,
                clearApproach: true,
                clearHold: true
            )
            activeHold = nil
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(shortCS), IFR cancellation received, radar service terminated, squawk VFR, frequency change approved.",
                clearanceSegments: ["\(shortCS), IFR cancellation received, radar service terminated, squawk VFR, frequency change approved."],
                numbersSummary: "Squawk 1200.",
                maskInTranscript: false, updatedClearance: delta, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Squawk VFR, frequency change approved, \(shortCS)."
            )
        }

        // Equipment failure / No-gyro vectors (JO 7110.65BB 5-6-2 / 5-10-3, Spec Phase 4)
        if low.contains("no gyro") || low.contains("no-gyro") || low.contains("lost heading") || low.contains("ahrs fail")
            || snapshot.activeFailures.contains("HEADING_FAILURE") || snapshot.activeFailures.contains("AHARS_FAILURE") {
            if low.contains("no gyro") || low.contains("no-gyro") || low.contains("lost heading") || low.contains("ahrs fail") || low.contains("vectors") {
                let firstTime = !noGyroActive
                noGyroActive = true
                let desired = snapshot.tacticalGeometry?.interceptHeadingMag ?? clearance.assignedHdgMag ?? snapshot.position.hdgMag
                let text = NoGyroVectorEngine.instruction(
                    callsign: shortCS,
                    currentTrackMag: snapshot.position.hdgMag,
                    desiredHeadingMag: desired,
                    initialCall: firstTime
                )
                return GeminiATCResponse(
                    shouldRespond: true, stationName: station, facilityRole: role,
                    spokenText: text,
                    clearanceSegments: [text],
                    numbersSummary: "No-gyro vector.",
                    maskInTranscript: false, updatedClearance: ActiveClearanceDelta(assignedHdgMag: desired),
                    handoff: nil, readbackAudit: nil, pilotSuggestion: nil
                )
            }
        }

        // Amended route / Diversion clearance (JO 7110.65BB 4-2-5, Spec Phase 4)
        if low.contains("divert") || low.contains("diversion") || low.contains("amend route") || low.contains("amended route") || low.contains("reroute") || low.contains("new destination") {
            let words = rawPilot.uppercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            let isAmend = low.contains("amend") || low.contains("reroute")
            let newDest = words.last(where: { $0.count == 4 && ($0.hasPrefix("K") || $0.hasPrefix("P")) && $0 != dep && (isAmend || $0 != dst) })
                ?? (isAmend ? dst : (snapshot.filedPlan.alternate ?? dep))
            let alt = max(clearance.assignedAltFt ?? snapshot.filedPlan.cruiseAltFt, snapshot.estimatedMVA?.estimatedMvaFt ?? 3000)
            let delta = ActiveClearanceDelta(
                clearanceLimit: newDest,
                route: "Direct \(newDest)",
                assignedAltFt: alt,
                clearedDirectFix: newDest,
                clearApproach: true,
                clearHold: true
            )
            activeHold = nil
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), cleared to \(newDest) airport via direct \(newDest), maintain \(alt), altimeter \(altimeter). Read back full clearance.",
                clearanceSegments: [
                    "\(cs), cleared to \(newDest) airport via direct \(newDest),",
                    "maintain \(alt), altimeter \(altimeter)."
                ],
                numbersSummary: "Cleared to \(newDest), maintain \(alt).",
                maskInTranscript: true, updatedClearance: delta, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Cleared to \(newDest) direct, maintain \(alt), \(shortCS)."
            )
        }

        // Hold request or holding release ("request hold" / "holding instructions" / "established in the hold" / "ready to leave hold")
        if low.contains("request hold") || low.contains("requesting hold") || low.contains("holding instruction") || low.contains("expect holding") {
            let fix = snapshot.filedPlan.activeFix ?? snapshot.tacticalGeometry?.fafIdent ?? dst
            let alt = clearance.assignedAltFt ?? snapshot.filedPlan.cruiseAltFt
            let hold = HoldingClearance(
                fix: fix, radialDeg: 240, rightTurns: true, legMinutes: 1, legNm: nil,
                altitudeFt: alt, efcUTC: ATCEngine.utcClockTime(minutesFromNow: 15), isPublished: false
            )
            return issueHoldingClearance(hold, snapshot: snapshot, coachMode: coachMode)
        }

        // Circling approach request (JO 7110.65BB 4-8-6)
        if !snapshot.position.onGround && (low.contains("circle") || low.contains("circling")),
           let circleRwy = snapshot.weather.activeDstRunway ?? snapshot.dstRunways.first {
            let rwyDisp = ReadbackItem.displayRunway(circleRwy)
            let delta = ActiveClearanceDelta(clearedApproach: "Circling runway \(rwyDisp)", clearedRunway: circleRwy)
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), cleared RNAV approach, circle to land runway \(rwyDisp) at \(dst), altimeter \(altimeter).",
                clearanceSegments: ["\(cs), cleared RNAV approach, circle to land runway \(rwyDisp), altimeter \(altimeter)."],
                numbersSummary: "Circle to land runway \(rwyDisp), altimeter \(altimeter).",
                maskInTranscript: false, updatedClearance: delta, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Cleared to circle to land runway \(rwyDisp), \(shortCS)."
            )
        }
        if activeHold != nil && (low.contains("established in the hold") || low.contains("leave the hold") || low.contains("depart the hold")) {
            let fix = activeHold!.fix
            activeHold = nil
            let delta = ActiveClearanceDelta(clearedDirectFix: dst, clearHold: true)
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(shortCS), roger established at \(fix), cleared out of the hold, proceed direct \(dst), expect approach.",
                clearanceSegments: ["\(shortCS), cleared out of the hold, direct \(dst)."],
                numbersSummary: "Cleared out of hold, direct \(dst).",
                maskInTranscript: false, updatedClearance: delta, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Cleared out of the hold direct \(dst), \(shortCS)."
            )
        }

        // Release request when holding for release at an untowered airport (JO 7110.65BB 4-3-4)
        if releaseStatus == .holdForRelease && (low.contains("number one") || low.contains("ready for release") || low.contains("request release")) {
            releaseStatus = .released
            let voidStr = ATCEngine.utcClockTime(minutesFromNow: 10)
            let nowStr = ATCEngine.utcClockTime(minutesFromNow: 0)
            let delta = ActiveClearanceDelta(isReleasedForTakeoff: true, voidTimeUTC: "\(voidStr)Z")
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), released for departure, clearance void if not off by \(voidStr) Zulu, if not off by \(voidStr) Zulu advise \(station) not later than \(voidStr) Zulu of intentions, time \(nowStr) Zulu.",
                clearanceSegments: ["\(cs), released for departure, clearance void if not off by \(voidStr) Zulu, time \(nowStr) Zulu."],
                numbersSummary: "Released, void \(voidStr)Z.",
                maskInTranscript: true, updatedClearance: delta, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Released for departure, void \(voidStr) Zulu, \(shortCS)."
            )
        }

        // Climb via / Descend via / Resume own navigation (JO 7110.65BB 4-5-7)
        if low.contains("climb via") || low.contains("descend via") {
            let isClimb = low.contains("climb via")
            let rest: AltitudeRestriction = isClimb ? .climbVia : .descendVia
            let delta = ActiveClearanceDelta(altitudeRestriction: rest, resumeOwnNavigation: true)
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(shortCS), \(isClimb ? "climb via" : "descend via") the published procedure, altimeter \(altimeter).",
                clearanceSegments: ["\(shortCS), \(isClimb ? "climb via" : "descend via") published procedure."],
                numbersSummary: "Altimeter \(altimeter).",
                maskInTranscript: false, updatedClearance: delta, handoff: nil, readbackAudit: nil, pilotSuggestion: nil
            )
        }
        if low.contains("resume own navigation") || low.contains("direct ") {
            let fix = snapshot.filedPlan.activeFix ?? dst
            let delta = ActiveClearanceDelta(clearedDirectFix: fix, resumeOwnNavigation: true)
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(shortCS), cleared direct \(fix), resume own navigation.",
                clearanceSegments: ["\(shortCS), cleared direct \(fix), resume own navigation."],
                numbersSummary: "Direct \(fix).",
                maskInTranscript: false, updatedClearance: delta, handoff: nil, readbackAudit: nil, pilotSuggestion: nil
            )
        }

        if low.contains("weather") || low.contains("deviat") || low.contains("buildup") || low.contains("thunderstorm") {
            let side = low.contains("left") ? "left" : (low.contains("right") ? "right" : "left or right")
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(shortCS), deviations \(side) of course approved as requested, advise when able direct \(dst).",
                clearanceSegments: ["\(shortCS), deviations \(side) of course approved, advise when able direct \(dst)."],
                numbersSummary: nil, maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Deviations \(side) approved, will advise when able direct, \(shortCS)."
            )
        }

        // Priority 3: Tower pattern, sequencing, wind check, LUAW, crossings & option requests (JO 7110.65BB 3-7-2, 3-8-1, 3-9-4, Spec 3.4)
        if low.contains("wind check") || low.contains("say wind") {
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(shortCS), \(snapshot.weather.windText).",
                clearanceSegments: ["\(shortCS), \(snapshot.weather.windText)."],
                numbersSummary: snapshot.weather.windText,
                maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil, pilotSuggestion: nil
            )
        }
        if low.contains("line up and wait") {
            guard role == "tower" && snapshot.position.onGround, let depRwy = snapshot.weather.activeDepRunway else {
                return GeminiATCResponse(
                    shouldRespond: true, stationName: station, facilityRole: role,
                    spokenText: "\(shortCS), unable.",
                    clearanceSegments: ["\(shortCS), unable."],
                    numbersSummary: nil, maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil, pilotSuggestion: nil
                )
            }
            let rwyDisplay = ReadbackItem.displayRunway(depRwy)
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: "tower",
                spokenText: "\(cs), runway \(rwyDisplay), line up and wait.",
                clearanceSegments: ["\(cs), runway \(rwyDisplay), line up and wait."],
                numbersSummary: "Runway \(rwyDisplay), line up and wait.",
                maskInTranscript: false, updatedClearance: ActiveClearanceDelta(clearedRunway: depRwy, isLineUpAndWait: true),
                handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Runway \(rwyDisplay), line up and wait, \(shortCS)."
            )
        }
        if low.contains("cross runway") || low.contains("request crossing") {
            let rwy = snapshot.weather.activeDepRunway ?? snapshot.weather.activeDstRunway
            let rwyDisplay = rwy.map(ReadbackItem.displayRunway) ?? ""
            if snapshot.position.onGround && (role == "ground" || role == "tower") && !rwyDisplay.isEmpty {
                return GeminiATCResponse(
                    shouldRespond: true, stationName: station, facilityRole: role,
                    spokenText: "\(shortCS), hold short of runway \(rwyDisplay), traffic on final.",
                    clearanceSegments: ["\(shortCS), hold short of runway \(rwyDisplay)."],
                    numbersSummary: "Hold short runway \(rwyDisplay).",
                    maskInTranscript: false, updatedClearance: ActiveClearanceDelta(clearedRunway: rwy),
                    handoff: nil, readbackAudit: nil,
                    pilotSuggestion: coachMode == .checkride ? nil : "Hold short of runway \(rwyDisplay), \(shortCS)."
                )
            }
        }
        if low.contains("low approach") {
            return makeTowerArrivalClearance(
                kind: "low approach", snapshot: snapshot, cs: cs, shortCS: shortCS,
                station: station, role: role, coachMode: coachMode
            )
        }
        if low.contains("touch and go") || low.contains("touch-and-go") {
            return makeTowerArrivalClearance(
                kind: "touch-and-go", snapshot: snapshot, cs: cs, shortCS: shortCS,
                station: station, role: role, coachMode: coachMode
            )
        }
        if low.contains("stop and go") || low.contains("stop-and-go") {
            return makeTowerArrivalClearance(
                kind: "stop-and-go", snapshot: snapshot, cs: cs, shortCS: shortCS,
                station: station, role: role, coachMode: coachMode
            )
        }
        if low.contains("the option") || low.contains("for the option") || low.contains("request option") {
            return makeTowerArrivalClearance(
                kind: "for the option", snapshot: snapshot, cs: cs, shortCS: shortCS,
                station: station, role: role, coachMode: coachMode
            )
        }
        if low.contains("short approach") && role == "tower" && !snapshot.position.onGround {
            let rwy = clearance.clearedRunway ?? snapshot.weather.activeDstRunway
            let rwyDisplay = rwy.map(ReadbackItem.displayRunway) ?? ""
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: "tower",
                spokenText: "\(shortCS), make short approach approved, \(snapshot.weather.windText), runway \(rwyDisplay), cleared to land.",
                clearanceSegments: ["\(shortCS), make short approach, runway \(rwyDisplay), cleared to land."],
                numbersSummary: "Runway \(rwyDisplay), cleared to land.",
                maskInTranscript: false, updatedClearance: ActiveClearanceDelta(clearedRunway: rwy, isClearedToLand: true, landingClearanceKind: "full stop"),
                handoff: nil, readbackAudit: nil, pilotSuggestion: nil
            )
        }
        if low.contains("closed traffic") && role == "tower" {
            let rwy = snapshot.weather.activeDepRunway ?? snapshot.weather.activeDstRunway
            let rwyDisplay = rwy.map(ReadbackItem.displayRunway) ?? ""
            if snapshot.position.onGround, let rwy {
                return GeminiATCResponse(
                    shouldRespond: true, stationName: station, facilityRole: "tower",
                    spokenText: "\(cs), make left closed traffic, \(snapshot.weather.windText), runway \(rwyDisplay), cleared for takeoff.",
                    clearanceSegments: ["\(cs), make left closed traffic, runway \(rwyDisplay), cleared for takeoff."],
                    numbersSummary: "Left closed traffic, runway \(rwyDisplay), cleared for takeoff.",
                    maskInTranscript: false, updatedClearance: ActiveClearanceDelta(clearedRunway: rwy, airspacePermission: .twoWayEstablished, isReleasedForTakeoff: true),
                    handoff: nil, readbackAudit: nil, pilotSuggestion: nil
                )
            }
        }

        // Priority 4: Request taxi back / taxi to ramp / taxi to runway (on ground only)
        if low.contains("taxi back") || low.contains("back to the ramp") || low.contains("back to parking") || low.contains("clear of") {
            guard snapshot.position.onGround else {
                return GeminiATCResponse(
                    shouldRespond: true, stationName: station, facilityRole: role,
                    spokenText: "\(shortCS), unable, confirm you are clear of the runway on the ground.",
                    clearanceSegments: ["\(shortCS), unable, confirm on the ground."],
                    numbersSummary: nil, maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil, pilotSuggestion: nil
                )
            }
            // Post-landing runway exit on Tower -> hand off to Destination Ground (Spec Phase 4)
            if role == "tower" && low.contains("clear of") {
                if let gnd = snapshot.nearbyFacilities.first(where: { $0.airport == dst && $0.role == "ground" })
                    ?? snapshot.nearbyFacilities.first(where: { $0.airport == dep && $0.role == "ground" }) {
                    let freqStr = String(format: "%.3f", Double(gnd.frequencyKhz) / 1000.0)
                    let handoff = FacilityHandoff(stationName: gnd.name, frequencyKhz: gnd.frequencyKhz, facilityRole: "ground")
                    return GeminiATCResponse(
                        shouldRespond: true, stationName: station, facilityRole: "tower",
                        spokenText: "\(shortCS), contact \(gnd.name) on \(freqStr).",
                        clearanceSegments: ["\(shortCS), contact \(gnd.name) on \(freqStr)."],
                        numbersSummary: "\(gnd.name) \(freqStr).",
                        maskInTranscript: false, updatedClearance: nil, handoff: handoff, readbackAudit: nil,
                        pilotSuggestion: coachMode == .checkride ? nil : "Ground \(freqStr), \(shortCS)."
                    )
                }
            }
            let rwy = snapshot.weather.activeDepRunway ?? snapshot.weather.activeDstRunway
            let twy = Self.spokenTaxiRoute(from: snapshot.dstTaxiways.isEmpty ? snapshot.depTaxiways : snapshot.dstTaxiways)
            let viaClause = twy.map { " via \($0)" } ?? ""
            let target = low.contains("taxi back") && rwy != nil ? "to runway \(ReadbackItem.displayRunway(rwy!))" : "to parking"
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role == "tower" ? "ground" : role,
                spokenText: "\(shortCS), taxi \(target)\(viaClause).",
                clearanceSegments: ["\(shortCS), taxi \(target)\(viaClause)."],
                numbersSummary: "Taxi \(target)\(viaClause).",
                maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Taxi \(target)\(viaClause), \(shortCS)."
            )
        }

        // Priority 5: Radio check
        if low.contains("radio check") || low.contains("how do you read") {
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(shortCS), \(station), loud and clear.",
                clearanceSegments: ["\(shortCS), \(station), loud and clear."],
                numbersSummary: nil, maskInTranscript: false, updatedClearance: nil,
                handoff: nil, readbackAudit: nil, pilotSuggestion: nil
            )
        }

        // Priority 6: VFR Class B/C/D Airspace & Flight Following State Machine (Spec 3.2 & 3.3)
        if low.contains("cancel flight following") || low.contains("terminate flight following") || low.contains("terminate radar") {
            flightFollowingState = .terminated
            let delta = ActiveClearanceDelta(assignedSquawk: 1200, radarContact: false)
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(shortCS), radar service terminated, squawk VFR, frequency change approved.",
                clearanceSegments: ["\(shortCS), radar service terminated, squawk VFR, frequency change approved."],
                numbersSummary: "Squawk 1200.",
                maskInTranscript: false, updatedClearance: delta, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Squawk VFR, frequency change approved, \(shortCS)."
            )
        }

        // Class B transition / entry request (7110.65BB 7-9-2 — explicit Bravo clearance)
        if low.contains("class bravo") || low.contains("bravo transition") || low.contains("bravo clearance") || low.contains("into bravo") {
            let alt = clearance.assignedAltFt ?? max(snapshot.estimatedMVA?.estimatedMvaFt ?? 3000, ((snapshot.position.altFt + 250) / 500) * 500)
            let sqk = clearance.assignedSquawk ?? Self.randomIFRBeaconCode()
            let sqkStr = String(format: "%04d", sqk)
            let delta = ActiveClearanceDelta(
                assignedAltFt: alt,
                assignedSquawk: sqk,
                radarContact: true,
                airspacePermission: .clearedClassBravo
            )
            flightFollowingState = .radarContact
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), cleared into the \(dst) Class Bravo airspace, maintain VFR at \(alt), squawk \(sqkStr), altimeter \(altimeter).",
                clearanceSegments: [
                    "\(cs), cleared into the \(dst) Class Bravo airspace,",
                    "maintain VFR at \(alt), squawk \(sqkStr), altimeter \(altimeter)."
                ],
                numbersSummary: "Cleared Class Bravo, maintain \(alt), squawk \(sqkStr).",
                maskInTranscript: true, updatedClearance: delta, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Cleared into the Class Bravo, maintain VFR at \(alt), squawk \(sqkStr), \(shortCS)."
            )
        }

        // Flight following step 2: pilot squawks/idents -> establish radar contact with position (JO 7110.65BB 5-3-7)
        if flightFollowingState == .squawkAssigned && (low.contains("squawk") || low.contains("ident") || low.contains("vfr to") || low.contains("level") || low.contains("climbing")) {
            flightFollowingState = .radarContact
            let distStr = snapshot.filedPlan.distToDestNm.map { "\(max(1, Int($0.rounded()))) miles from \(dst)" } ?? "in radar coverage"
            let delta = ActiveClearanceDelta(radarContact: true, airspacePermission: .twoWayEstablished)
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(shortCS), radar contact, \(distStr), altimeter \(altimeter), maintain VFR, traffic advisories as workload permits.",
                clearanceSegments: ["\(shortCS), radar contact, \(distStr), altimeter \(altimeter)."],
                numbersSummary: "Radar contact, altimeter \(altimeter).",
                maskInTranscript: false, updatedClearance: delta, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Roger, \(shortCS)."
            )
        }

        // Flight following step 1: request -> assign discrete squawk + altimeter (NEVER "radar contact" before ident!)
        if low.contains("flight following") || low.contains("advisories") || (low.contains("vfr") && low.contains("request")) {
            let sqk = clearance.assignedSquawk ?? Self.randomIFRBeaconCode()
            let sqkStr = String(format: "%04d", sqk)
            let delta = ActiveClearanceDelta(flightRules: .vfrFlightFollowing, assignedSquawk: sqk, airspacePermission: .twoWayEstablished)
            if snapshot.position.onGround {
                // On the ground: assign departure frequency + discrete squawk (NEVER "ident" on the ground!)
                let depFac = snapshot.nearbyFacilities.first(where: { $0.airport == dep && ($0.role == "departure" || $0.role == "approach") })
                if let depFac {
                    flightFollowingState = .squawkAssigned
                    let freqStr = String(format: "%.3f", Double(depFac.frequencyKhz) / 1000.0)
                    return GeminiATCResponse(
                        shouldRespond: true, stationName: station, facilityRole: role,
                        spokenText: "\(cs), \(station), departure frequency \(freqStr), squawk \(sqkStr), altimeter \(altimeter).",
                        clearanceSegments: ["\(cs), departure frequency \(freqStr), squawk \(sqkStr)."],
                        numbersSummary: "Departure \(freqStr), squawk \(sqkStr).",
                        maskInTranscript: false, updatedClearance: delta, handoff: nil, readbackAudit: nil,
                        pilotSuggestion: coachMode == .checkride ? nil : "Departure \(freqStr), squawk \(sqkStr), \(shortCS)."
                    )
                } else {
                    return GeminiATCResponse(
                        shouldRespond: true, stationName: station, facilityRole: role,
                        spokenText: "\(cs), \(station), request VFR flight following with \(snapshot.currentARTCC.name) once airborne.",
                        clearanceSegments: ["\(cs), request flight following once airborne."],
                        numbersSummary: nil, maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil,
                        pilotSuggestion: nil
                    )
                }
            }
            flightFollowingState = .squawkAssigned
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), \(station), squawk \(sqkStr) and ident, altimeter \(altimeter). Advise altitude and destination.",
                clearanceSegments: ["\(cs), squawk \(sqkStr) and ident, altimeter \(altimeter)."],
                numbersSummary: "Squawk \(sqkStr), altimeter \(altimeter).",
                maskInTranscript: false, updatedClearance: delta, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Squawking \(sqkStr) and ident, VFR to \(dst), \(cs)."
            )
        }

        // Class C arrival / initial approach contact (two-way comms with callsign, Spec 3.2)
        if !snapshot.position.onGround && (role == "approach" || role == "center")
            && (low.contains("class charlie") || (clearance.flightRules != .ifr && (low.contains("landing") || low.contains("inbound")))) {
            let sqk = clearance.assignedSquawk ?? Self.randomIFRBeaconCode()
            let sqkStr = String(format: "%04d", sqk)
            let twr = snapshot.nearbyFacilities.first(where: { $0.airport == dst && $0.role == "tower" })
            let rwy = snapshot.weather.activeDstRunway
            let rwyClause = rwy.map { " expect runway \(ReadbackItem.displayRunway($0))," } ?? ""
            let handoff = twr.map { FacilityHandoff(stationName: $0.name, frequencyKhz: $0.frequencyKhz, facilityRole: "tower") }
            let twrClause = twr.map { " Contact \($0.name) on \(String(format: "%.3f", Double($0.frequencyKhz) / 1000.0))." } ?? ""
            let delta = ActiveClearanceDelta(assignedSquawk: sqk, clearedRunway: rwy, radarContact: true, airspacePermission: .twoWayEstablished)
            flightFollowingState = .radarContact
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), \(station), squawk \(sqkStr), altimeter \(altimeter),\(rwyClause) proceed direct \(dst).\(twrClause)",
                clearanceSegments: ["\(cs), squawk \(sqkStr), altimeter \(altimeter),\(rwyClause) proceed direct \(dst).\(twrClause)"],
                numbersSummary: "Squawk \(sqkStr), altimeter \(altimeter).",
                maskInTranscript: false, updatedClearance: delta, handoff: handoff, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Squawk \(sqkStr), direct \(dst), \(shortCS)."
            )
        }

        // Priority 7: Readback grading on pending clearance/handoff (Spec 1.6)
        if !expectedReadbackItems.isEmpty && isLikelyReadback(low) {
            if let audit = gradePendingReadback(pilotText: rawPilot) {
                if audit.requiresCorrection {
                    let missedText = audit.missedItems.joined(separator: ", ")
                    return GeminiATCResponse(
                        shouldRespond: true, stationName: station, facilityRole: role,
                        spokenText: "\(shortCS), negative, verify \(missedText). Read back.",
                        clearanceSegments: ["\(shortCS), verify \(missedText)."],
                        numbersSummary: missedText,
                        maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: audit,
                        pilotSuggestion: nil
                    )
                } else {
                    let nextCue: String = {
                        if clearance.handoffState == .issued, let pending = clearance.pendingHandoff {
                            return " Contact \(pending.stationName) on \(String(format: "%.3f", Double(pending.frequencyKhz) / 1000.0))."
                        }
                        return ""
                    }()
                    return GeminiATCResponse(
                        shouldRespond: true, stationName: station, facilityRole: role,
                        spokenText: "\(shortCS), readback correct.\(nextCue)",
                        clearanceSegments: ["\(shortCS), readback correct.\(nextCue)"],
                        numbersSummary: nil, maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: audit,
                        pilotSuggestion: nil
                    )
                }
            }
        }

        // Priority 8: Explicit IFR clearance request
        if low.contains("clearance") || low.contains("ifr to") || low.contains("ready to copy") {
            let initAlt = min(snapshot.filedPlan.cruiseAltFt, max(3000, ((snapshot.position.altFt + 2200) / 1000) * 1000))
            let sqk = clearance.assignedSquawk ?? Self.randomIFRBeaconCode()
            let sqkStr = String(format: "%04d", sqk)
            let depFac = snapshot.nearbyFacilities.first(where: { $0.airport == dep && ($0.role == "departure" || $0.role == "approach") })
            let depFreqKhz = depFac?.frequencyKhz ?? snapshot.currentARTCC.frequencyKhz
            let depFreqStr = String(format: "%.3f", Double(depFreqKhz) / 1000.0)
            let gnd = snapshot.nearbyFacilities.first(where: { $0.airport == dep && $0.role == "ground" })
            let hasTower = snapshot.nearbyFacilities.contains(where: { $0.airport == dep && $0.role == "tower" })

            // Untowered airport: support hold-for-release or immediate release with UTC void time (JO 7110.65BB 4-3-4)
            let voidClause: String
            let voidUTC: String?
            if !hasTower {
                if low.contains("at the ramp") || low.contains("hold for release") {
                    releaseStatus = .holdForRelease
                    voidUTC = nil
                    voidClause = " Hold for release, advise number one for departure."
                } else {
                    releaseStatus = .released
                    let voidStr = ATCEngine.utcClockTime(minutesFromNow: 10)
                    let nowStr = ATCEngine.utcClockTime(minutesFromNow: 0)
                    voidUTC = "\(voidStr)Z"
                    voidClause = " Released for departure, clearance void if not off by \(voidStr) Zulu, if not off by \(voidStr) Zulu advise \(station) not later than \(voidStr) Zulu of intentions, time \(nowStr) Zulu."
                }
            } else {
                releaseStatus = .none
                voidUTC = nil
                voidClause = ""
            }

            let delta = ActiveClearanceDelta(
                clearanceLimit: dst,
                route: snapshot.filedPlan.routeString,
                assignedAltFt: initAlt,
                expectAltFt: snapshot.filedPlan.cruiseAltFt,
                assignedSquawk: sqk,
                isReleasedForTakeoff: !hasTower ? true : nil,
                voidTimeUTC: voidUTC
            )
            // Only attach a Ground handoff if we are NOT already talking to Ground (e.g. separate Clearance Delivery)
            let handoff: FacilityHandoff? = {
                guard let gnd, abs(gnd.frequencyKhz - clearance.activeFacilityFreqKhz) >= 6 else { return nil }
                return FacilityHandoff(stationName: gnd.name, frequencyKhz: gnd.frequencyKhz, facilityRole: "ground")
            }()
            let gndClause = handoff.map { " Contact \($0.stationName) on \(String(format: "%.3f", Double($0.frequencyKhz) / 1000.0)) when ready to taxi." } ?? ""
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), cleared to \(dst) airport via \(snapshot.filedPlan.routeString). Climb and maintain \(initAlt), expect \(snapshot.filedPlan.cruiseAltFt) one zero minutes after departure. Departure frequency \(depFreqStr), squawk \(sqkStr).\(voidClause)\(gndClause)",
                clearanceSegments: [
                    "\(cs), cleared to \(dst) airport,",
                    "via \(snapshot.filedPlan.routeString),",
                    "climb and maintain \(initAlt), expect \(snapshot.filedPlan.cruiseAltFt) ten minutes after departure,",
                    "departure frequency \(depFreqStr),",
                    "squawk \(sqkStr)."
                ] + (voidClause.isEmpty ? [] : [voidClause.trimmingCharacters(in: .whitespaces)]),
                numbersSummary: "Maintain \(initAlt), expect \(snapshot.filedPlan.cruiseAltFt), departure \(depFreqStr), squawk \(sqkStr).",
                maskInTranscript: true, updatedClearance: delta, handoff: handoff, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Cleared to \(dst) as filed, maintain \(initAlt), expect \(snapshot.filedPlan.cruiseAltFt), departure \(depFreqStr), squawk \(sqkStr), \(cs)."
            )
        }

        // Priority 9: Ground taxi request (only when on ground and requesting taxi)
        if snapshot.position.onGround && low.contains("taxi") {
            let twr = snapshot.nearbyFacilities.first(where: { $0.airport == dep && $0.role == "tower" })
            let handoff = twr.map { FacilityHandoff(stationName: $0.name, frequencyKhz: $0.frequencyKhz, facilityRole: "tower") }
            guard let depRwy = snapshot.weather.activeDepRunway else {
                return GeminiATCResponse(
                    shouldRespond: true, stationName: station, facilityRole: "ground",
                    spokenText: "\(cs), taxi to the active runway, altimeter \(altimeter).",
                    clearanceSegments: ["\(cs), taxi to the active runway, altimeter \(altimeter)."],
                    numbersSummary: "Altimeter \(altimeter).",
                    maskInTranscript: false, updatedClearance: nil, handoff: handoff, readbackAudit: nil, pilotSuggestion: nil
                )
            }
            let rwyDisplay = ReadbackItem.displayRunway(depRwy)
            let viaClause = Self.spokenTaxiRoute(from: snapshot.depTaxiways).map { ", taxi via \($0)" } ?? ", taxi to runway \(rwyDisplay)"
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: "ground",
                spokenText: "\(cs), runway \(rwyDisplay)\(viaClause), hold short of runway \(rwyDisplay), altimeter \(altimeter).",
                clearanceSegments: ["\(cs), runway \(rwyDisplay)\(viaClause), hold short runway \(rwyDisplay)."],
                numbersSummary: "Runway \(rwyDisplay), hold short runway \(rwyDisplay), altimeter \(altimeter).",
                maskInTranscript: false, updatedClearance: ActiveClearanceDelta(clearedRunway: depRwy),
                handoff: handoff, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Runway \(rwyDisplay)\(viaClause), hold short runway \(rwyDisplay), \(cs)."
            )
        }

        // Priority 10: Takeoff clearance — ONLY in reply to a matching departure request, on ground, with Tower (Spec 1.7)
        if low.contains("ready for departure") || low.contains("ready for takeoff") || low.contains("holding short") || low.contains("request takeoff") {
            guard role == "tower" && snapshot.position.onGround, let depRwy = snapshot.weather.activeDepRunway else {
                return GeminiATCResponse(
                    shouldRespond: true, stationName: station, facilityRole: role,
                    spokenText: "\(shortCS), unable takeoff clearance on this frequency.",
                    clearanceSegments: ["\(shortCS), unable takeoff clearance on this frequency."],
                    numbersSummary: nil, maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil, pilotSuggestion: nil
                )
            }
            let rwyDisplay = ReadbackItem.displayRunway(depRwy)
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: "tower",
                spokenText: "\(cs), \(snapshot.weather.windText), runway \(rwyDisplay), cleared for takeoff.",
                clearanceSegments: ["\(cs), runway \(rwyDisplay), cleared for takeoff."],
                numbersSummary: "Runway \(rwyDisplay), cleared for takeoff.",
                maskInTranscript: false, updatedClearance: ActiveClearanceDelta(clearedRunway: depRwy, isReleasedForTakeoff: true),
                handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Cleared for takeoff runway \(rwyDisplay), \(cs)."
            )
        }

        // Priority 11: Tower pattern entry & landing clearance — ONLY in reply to matching request, airborne, with Tower (Spec 1.7 & 3.4)
        if role == "tower" && !snapshot.position.onGround {
            // Initial inbound VFR callout (e.g., "10 miles north inbound for landing") -> pattern entry + two-way Class D comms
            let isInstrumentInbound = low.contains("ils") || low.contains("rnav") || low.contains("localizer") || low.contains("vor") || low.contains("full stop")
            if (low.contains("miles") || low.contains("inbound")) && !isInstrumentInbound && !low.contains("final") && !low.contains("base") && !low.contains("downwind") && clearance.clearedApproach == nil {
                if let rwy = clearance.clearedRunway ?? snapshot.weather.activeDstRunway {
                    let rwyDisplay = ReadbackItem.displayRunway(rwy)
                    let delta = ActiveClearanceDelta(clearedRunway: rwy, airspacePermission: .twoWayEstablished)
                    return GeminiATCResponse(
                        shouldRespond: true, stationName: station, facilityRole: "tower",
                        spokenText: "\(cs), \(station), enter left downwind runway \(rwyDisplay), report midfield downwind, altimeter \(altimeter).",
                        clearanceSegments: ["\(cs), enter left downwind runway \(rwyDisplay), report midfield downwind."],
                        numbersSummary: "Left downwind runway \(rwyDisplay), altimeter \(altimeter).",
                        maskInTranscript: false, updatedClearance: delta, handoff: nil, readbackAudit: nil,
                        pilotSuggestion: coachMode == .checkride ? nil : "Enter left downwind runway \(rwyDisplay), will report midfield, \(shortCS)."
                    )
                }
            }
            if low.contains("full stop") || low.contains("inbound") || low.contains("final") || low.contains("downwind") || low.contains("base") || low.contains("to land") || low.contains("landing") {
                return makeTowerArrivalClearance(
                    kind: "to land", snapshot: snapshot, cs: cs, shortCS: shortCS,
                    station: station, role: role, coachMode: coachMode
                )
            }
        }

        // Priority 12: Approach request (vectors, own nav via transition, visual, contact, circling, equipment-aware — Spec Phase 4)
        if !snapshot.position.onGround &&
           (low.contains("approach") || low.contains("ils") || low.contains("rnav") || low.contains("vor") || low.contains("vectors") || low.contains("localizer") || low.contains("visual") || low.contains("contact") || low.contains("circle") || low.contains("airport in sight")) {
            let selection = IFRApproachSelector.selectApproach(
                available: snapshot.availableApproaches,
                activeRunway: snapshot.weather.activeDstRunway,
                ceilingFtAGL: trainerWeather?.ceilingFtAGL,
                visibilitySM: trainerWeather?.visibilitySM,
                activeFailures: snapshot.activeFailures,
                pilotRequest: rawPilot
            )
            if let denial = selection.denialReason {
                return GeminiATCResponse(
                    shouldRespond: true, stationName: station, facilityRole: role,
                    spokenText: "\(shortCS), \(denial)",
                    clearanceSegments: ["\(shortCS), \(denial)"],
                    numbersSummary: nil, maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil, pilotSuggestion: nil
                )
            }
            switch selection.kind {
            case .contact:
                let delta = ActiveClearanceDelta(clearedApproach: "Contact Approach", clearedRunway: snapshot.weather.activeDstRunway)
                return GeminiATCResponse(
                    shouldRespond: true, stationName: station, facilityRole: role,
                    spokenText: "\(cs), cleared contact approach to \(dst) airport, altimeter \(altimeter).",
                    clearanceSegments: ["\(cs), cleared contact approach to \(dst) airport."],
                    numbersSummary: "Cleared contact approach.",
                    maskInTranscript: false, updatedClearance: delta, handoff: nil, readbackAudit: nil, pilotSuggestion: nil
                )
            case .visual:
                guard clearance.flightRules == .ifr else { break } // Visual approach is IFR-only (7110.65BB 7-4-1)
                let rwy = selection.circlingRunway ?? snapshot.weather.activeDstRunway
                let rwyStr = rwy.map { " runway \(ReadbackItem.displayRunway($0))" } ?? ""
                let delta = ActiveClearanceDelta(clearedApproach: "Visual\(rwyStr)", clearedRunway: rwy)
                return GeminiATCResponse(
                    shouldRespond: true, stationName: station, facilityRole: role,
                    spokenText: "\(cs), cleared visual approach\(rwyStr) to \(dst), altimeter \(altimeter).",
                    clearanceSegments: ["\(cs), cleared visual approach\(rwyStr)."],
                    numbersSummary: "Cleared visual approach\(rwyStr).",
                    maskInTranscript: false, updatedClearance: delta, handoff: nil, readbackAudit: nil, pilotSuggestion: nil
                )
            case .circling:
                if let app = selection.approach {
                    let spokenApp = Self.spokenApproachName(approachTitle: app.name, runway: app.runway)
                    let circleRwy = selection.circlingRunway ?? app.runway
                    let delta = ActiveClearanceDelta(clearedApproach: app.name, clearedRunway: circleRwy)
                    return GeminiATCResponse(
                        shouldRespond: true, stationName: station, facilityRole: role,
                        spokenText: "\(cs), cleared \(spokenApp), circle to land runway \(ReadbackItem.displayRunway(circleRwy)), altimeter \(altimeter).",
                        clearanceSegments: ["\(cs), cleared \(spokenApp), circle to land runway \(ReadbackItem.displayRunway(circleRwy))."],
                        numbersSummary: "Cleared \(spokenApp), circle runway \(ReadbackItem.displayRunway(circleRwy)).",
                        maskInTranscript: false, updatedClearance: delta, handoff: nil, readbackAudit: nil, pilotSuggestion: nil
                    )
                }
            case .ownNavTransition:
                if let app = selection.approach, let trans = selection.transitionFix {
                    let spokenApp = Self.spokenApproachName(approachTitle: app.name, runway: app.runway)
                    let currentAlt = clearance.assignedAltFt ?? snapshot.filedPlan.cruiseAltFt
                    let crossAlt = app.minSafeAltFt.map { min($0, currentAlt) } ?? currentAlt
                    let delta = ActiveClearanceDelta(
                        assignedAltFt: crossAlt,
                        altitudeRestriction: .atOrAbove,
                        clearedDirectFix: trans,
                        clearedApproach: app.name,
                        clearedRunway: app.runway
                    )
                    return GeminiATCResponse(
                        shouldRespond: true, stationName: station, facilityRole: role,
                        spokenText: "\(cs), cleared direct \(trans), cross \(trans) at or above \(crossAlt), cleared \(spokenApp).",
                        clearanceSegments: ["\(cs), cleared direct \(trans), cross \(trans) at or above \(crossAlt), cleared \(spokenApp)."],
                        numbersSummary: "Direct \(trans), at or above \(crossAlt), cleared \(spokenApp).",
                        maskInTranscript: true, updatedClearance: delta, handoff: nil, readbackAudit: nil, pilotSuggestion: nil
                    )
                }
            case .vectorsPTAC:
                if let hint = snapshot.tacticalGeometry {
                    return makeApproachVectorResponse(hint: hint, cs: cs, shortCS: shortCS, station: station, role: role, coachMode: coachMode)
                } else if let app = selection.approach {
                    let spokenApp = Self.spokenApproachName(approachTitle: app.name, runway: app.runway)
                    let currentAlt = clearance.assignedAltFt ?? snapshot.filedPlan.cruiseAltFt
                    let safeAlt = app.minSafeAltFt.map { min($0, currentAlt) } ?? currentAlt
                    let delta = ActiveClearanceDelta(assignedAltFt: safeAlt, clearedRunway: app.runway)
                    return GeminiATCResponse(
                        shouldRespond: true, stationName: station, facilityRole: role,
                        spokenText: "\(cs), expect vectors \(spokenApp), maintain \(safeAlt), altimeter \(altimeter).",
                        clearanceSegments: ["\(cs), expect vectors \(spokenApp), maintain \(safeAlt)."],
                        numbersSummary: "Expect \(spokenApp), maintain \(safeAlt).",
                        maskInTranscript: false, updatedClearance: delta, handoff: nil, readbackAudit: nil,
                        pilotSuggestion: coachMode == .checkride ? nil : "Expect \(spokenApp), maintain \(safeAlt), \(shortCS)."
                    )
                }
            }
        }

        // Priority 13: ATIS check-in without specific request
        if (low.contains("information") || low.contains("atis")) && !low.contains("clearance") && !low.contains("taxi") && !low.contains("takeoff") {
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), \(station), roger, altimeter \(altimeter), say request.",
                clearanceSegments: ["\(cs), roger, altimeter \(altimeter), say request."],
                numbersSummary: "Altimeter \(altimeter).",
                maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "\(station), \(cs), ready to copy IFR clearance to \(dst)."
            )
        }

        // Priority 14: Altitude / position check-in report (Spec 1.7)
        let parsed = ATCEngine.parseAviationReadback(rawPilot)
        let isAltitudeReport = !snapshot.position.onGround && (
            low.contains("with you") || low.contains("level") || low.contains("climbing") || low.contains("descending") || low.contains("checking in") ||
            !parsed.assignedAltitudes.isEmpty || !parsed.genericAltitudes.isEmpty
        )
        if isAltitudeReport {
            let alt = clearance.assignedAltFt ?? snapshot.filedPlan.cruiseAltFt
            let rcPhrase = radarContactEstablished ? "roger" : "radar contact"
            radarContactEstablished = true
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), \(station), \(rcPhrase), altimeter \(altimeter), maintain \(alt).",
                clearanceSegments: ["\(cs), \(rcPhrase), altimeter \(altimeter), maintain \(alt)."],
                numbersSummary: "Altimeter \(altimeter), maintain \(alt).",
                maskInTranscript: false, updatedClearance: ActiveClearanceDelta(assignedAltFt: alt),
                handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Maintain \(alt), \(shortCS)."
            )
        }

        // Priority 15: Unknown / unrecognized request (Spec 1.7) — NEVER fall back to "radar contact, maintain"!
        return GeminiATCResponse(
            shouldRespond: true, stationName: station, facilityRole: role,
            spokenText: "\(shortCS), \(station), say again.",
            clearanceSegments: ["\(shortCS), \(station), say again."],
            numbersSummary: nil, maskInTranscript: false, updatedClearance: nil,
            handoff: nil, readbackAudit: nil, pilotSuggestion: nil
        )
    }

    private func makeTowerArrivalClearance(
        kind: String,
        snapshot: IFRWorldSnapshot,
        cs: String,
        shortCS: String,
        station: String,
        role: String,
        coachMode: RadioCoachMode
    ) -> GeminiATCResponse {
        guard role == "tower", !snapshot.position.onGround else {
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(shortCS), unable clearance on this frequency.",
                clearanceSegments: ["\(shortCS), unable clearance on this frequency."],
                numbersSummary: nil, maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil, pilotSuggestion: nil
            )
        }
        guard let rwy = clearance.clearedRunway ?? snapshot.weather.activeDstRunway else {
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: "tower",
                spokenText: "\(shortCS), \(station), say runway requested.",
                clearanceSegments: ["\(shortCS), say runway requested."],
                numbersSummary: nil, maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil, pilotSuggestion: nil
            )
        }
        let rwyDisplay = ReadbackItem.displayRunway(rwy)
        let delta = ActiveClearanceDelta(clearedRunway: rwy, isClearedToLand: true)
        return GeminiATCResponse(
            shouldRespond: true, stationName: station, facilityRole: "tower",
            spokenText: "\(cs), \(snapshot.weather.windText), runway \(rwyDisplay), cleared \(kind).",
            clearanceSegments: ["\(cs), runway \(rwyDisplay), cleared \(kind)."],
            numbersSummary: "Runway \(rwyDisplay), cleared \(kind).",
            maskInTranscript: false, updatedClearance: delta, handoff: nil, readbackAudit: nil,
            pilotSuggestion: coachMode == .checkride ? nil : "Runway \(rwyDisplay), cleared \(kind), \(shortCS)."
        )
    }

    private func makeApproachVectorResponse(
        hint: IFRWorldSnapshot.ApproachVectorHint,
        cs: String,
        shortCS: String,
        station: String,
        role: String,
        coachMode: RadioCoachMode
    ) -> GeminiATCResponse {
        if let mismatch = hint.runwayMismatchWarning {
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), \(mismatch)",
                clearanceSegments: ["\(cs), \(mismatch)"],
                numbersSummary: nil, maskInTranscript: false, updatedClearance: nil,
                handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "\(shortCS), requesting approach for the active runway."
            )
        }
        if !hint.canIssueApproachClearance || hint.needsResequence {
            let delta = ActiveClearanceDelta(
                assignedAltFt: hint.minSafeAltFt,
                assignedHdgMag: hint.interceptHeadingMag
            )
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), \(hint.suggestedPTAC)",
                clearanceSegments: ["\(cs), \(hint.suggestedPTAC)"],
                numbersSummary: "Heading \(String(format: "%03d", hint.interceptHeadingMag)), maintain \(hint.minSafeAltFt).",
                maskInTranscript: false, updatedClearance: delta, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Heading \(String(format: "%03d", hint.interceptHeadingMag)), maintain \(hint.minSafeAltFt), \(shortCS)."
            )
        }
        let spokenApp = Self.spokenApproachName(approachTitle: hint.approachName, runway: hint.runway)
        let hdgStr = String(format: "%03d", hint.interceptHeadingMag)
        let delta = ActiveClearanceDelta(
            assignedAltFt: hint.minSafeAltFt,
            assignedHdgMag: hint.interceptHeadingMag,
            clearedApproach: hint.approachName,
            clearedRunway: hint.runway
        )
        return GeminiATCResponse(
            shouldRespond: true, stationName: station, facilityRole: role,
            spokenText: "\(cs), \(hint.suggestedPTAC)",
            clearanceSegments: [
                "\(cs), \(max(1, Int(hint.distToFafNm.rounded()))) miles from \(hint.fafIdent),",
                "heading \(hdgStr),",
                "maintain \(hint.minSafeAltFt) until established,",
                "cleared \(spokenApp)."
            ],
            numbersSummary: "Heading \(hdgStr), \(hint.minSafeAltFt) until established, \(spokenApp).",
            maskInTranscript: true, updatedClearance: delta, handoff: nil, readbackAudit: nil,
            pilotSuggestion: coachMode == .checkride ? nil : "Heading \(hdgStr), maintain \(hint.minSafeAltFt) until established, cleared \(spokenApp), \(shortCS)."
        )
    }

    private func isLikelyReadback(_ low: String) -> Bool {
        let nonReadbackCues = [
            "request", "ready to copy", "ready for departure", "ready for takeoff",
            "ready to taxi", "radio check", "downwind", "base", "final", "full stop",
            "inbound", "miles", "closed traffic", "low approach", "short approach"
        ]
        if nonReadbackCues.contains(where: { low.contains($0) }) {
            return false
        }
        let parsed = ATCEngine.parseAviationReadback(low)
        return !parsed.assignedAltitudes.isEmpty || !parsed.expectedAltitudes.isEmpty || !parsed.genericAltitudes.isEmpty
            || !parsed.headings.isEmpty || !parsed.squawks.isEmpty || !parsed.frequenciesKhz.isEmpty
            || !parsed.runways.isEmpty || !parsed.holdShortRunways.isEmpty
            || low.contains("cleared") || low.contains("over to") || low.contains("switching")
            || low.contains("roger") || low.contains("wilco")
    }

    // MARK: - Geometric PTAC Vectors-to-Final Calculator & Published Approach Lookup

    nonisolated static func approachRunway(from cifpName: String) -> String {
        let trimmed = cifpName.trimmingCharacters(in: .whitespaces).uppercased()
        if trimmed.hasPrefix("VIS-RW") { return String(trimmed.dropFirst(6)) }
        if trimmed.hasPrefix("VISUAL RW") { return String(trimmed.dropFirst(9)).trimmingCharacters(in: .whitespaces) }
        // CIFP code like "I04", "R18CY", "I36C"
        if trimmed.count >= 3, let first = trimmed.first, first.isLetter {
            let rest = trimmed.dropFirst()
            let digits = rest.prefix(2)
            if digits.count == 2, digits.allSatisfy(\.isNumber) {
                let after = rest.dropFirst(2)
                if let side = after.first, "LCR".contains(side) {
                    return String(digits) + String(side)
                }
                return String(digits)
            }
        }
        // Human title like "ILS 04", "RNAV Y 18C", "ILS RWY 04"
        let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        for tok in tokens.reversed() {
            let candidate = tok.hasPrefix("RW") ? String(tok.dropFirst(2)) : tok
            let digits = String(candidate.prefix(while: \.isNumber))
            let side = String(candidate.dropFirst(digits.count))
            if (1...2).contains(digits.count), let num = Int(digits), (1...36).contains(num),
               side.isEmpty || (side.count == 1 && "LCR".contains(side)) {
                return String(format: "%02d%@", num, side)
            }
        }
        return ""
    }

    /// Formats a clean single-mention approach name per FAA JO 7110.65BB 2-4-17j (Spec 1.2):
    /// "ILS 04" -> "ILS runway 4 approach" (never "ILS RWY 04 runway 04 approach").
    nonisolated static func spokenApproachName(approachTitle: String, runway: String) -> String {
        let canonicalRwy = ReadbackItem.canonicalRunway(runway.isEmpty ? approachRunway(from: approachTitle) : runway)
        let displayRwy = ReadbackItem.displayRunway(canonicalRwy)

        // Strip trailing/embedded runway & "RWY"/"approach" tokens from approachTitle
        var words = approachTitle.split(whereSeparator: \.isWhitespace).map(String.init)
        words.removeAll { w in
            let u = w.uppercased()
            if u == "RWY" || u == "RUNWAY" || u == "APPROACH" { return true }
            if !canonicalRwy.isEmpty {
                let cand = ReadbackItem.canonicalRunway(u)
                if cand == canonicalRwy { return true }
            }
            return false
        }
        let prefix = words.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        if canonicalRwy.isEmpty {
            return prefix.isEmpty ? "instrument approach" : "\(prefix) approach"
        }
        let typePart = prefix.isEmpty ? "instrument" : prefix
        return "\(typePart) runway \(displayRwy) approach"
    }

    private static func normalizedRunwayKey(_ rwy: String) -> String {
        ReadbackItem.canonicalRunway(rwy)
    }

    private static func approachPriority(_ cifpName: String, activeRunway: String?) -> Int {
        let rwy = normalizedRunwayKey(approachRunway(from: cifpName))
        let target = activeRunway.map(normalizedRunwayKey) ?? ""
        let rwyMatch = !rwy.isEmpty && !target.isEmpty && (rwy == target || Int(rwy.prefix(2)) == Int(target.prefix(2)))
        let kindRank: Int
        if cifpName.hasPrefix("I") { kindRank = 0 }          // ILS preferred
        else if cifpName.hasPrefix("R") || cifpName.hasPrefix("H") { kindRank = 1 } // RNAV
        else if cifpName.hasPrefix("L") { kindRank = 2 }     // LOC
        else if cifpName.hasPrefix("VIS-") { kindRank = 5 }  // Visual last
        else { kindRank = 3 }                                // VOR / NDB / LDA
        return (rwyMatch ? 0 : 10) + kindRank
    }

    private static func availableApproaches(
        for airportIdent: String,
        activeRunway: String?,
        near: GeoPoint,
        navigator: Navigator?
    ) -> [IFRWorldSnapshot.AvailableApproach] {
        guard let db = navigator?.database,
              let apt = db.find(airportIdent, near: near).first(where: { $0.type == "A" }),
              let procs = db.procedures(for: apt) else { return [] }

        let variation = navigator?.variation ?? FlightSimulator.magneticVariation(lat: apt.lat, lon: apt.lon)
        let allNames = procs.names(.approach)
        let instrumentNames = allNames.filter { !$0.hasPrefix("VIS-") }
        let candidates = instrumentNames.isEmpty ? allNames : instrumentNames
        let sorted = candidates.sorted {
            let p1 = approachPriority($0, activeRunway: activeRunway)
            let p2 = approachPriority($1, activeRunway: activeRunway)
            return p1 != p2 ? p1 < p2 : $0 < $1
        }

        return sorted.prefix(6).map { rawName in
            let title = AirportProcedures.title(rawName)
            let rwy = approachRunway(from: rawName)
            let transitions = Array(procs.transitions(.approach, rawName).prefix(4))
            let legs = procs.legs(.approach, rawName, transition: nil, runway: nil, database: db, variation: variation)
            let faf = legs.first(where: { $0.leg?.role == .faf })
            let map = legs.first(where: { $0.leg?.role == .map })
            let course = (map?.leg?.course ?? faf?.leg?.course).map { normalizeHeading($0) }
            // Safe altitude (Spec 1.4): use the highest published non-missed pre-FAF (IAF/intermediate) altitude,
            // NEVER the FAF crossing altitude as an en-route/arrival descent altitude.
            let preFafAlts = legs.filter { $0.leg?.missed != true && $0.leg?.role != .faf && $0.leg?.role != .map }
                .compactMap { $0.leg?.altitude }
            let initialSafeAlt = preFafAlts.max().map { Int($0.rounded()) }
            let locFreq = legs.first(where: { $0.leg?.localizer != nil })?.leg?.localizer
                .map { String(format: "%.2f", Double($0) / 100.0) }
            return IFRWorldSnapshot.AvailableApproach(
                name: title,
                runway: rwy,
                transitions: transitions,
                fafIdent: faf?.ident,
                finalCourseMag: course,
                minSafeAltFt: initialSafeAlt,
                localizerFreqMHz: locFreq
            )
        }
    }

    /// Pure deterministic FAA JO 7110.65BB 5-9-1 / 5-9-2 / 5-9-4 Vectors to Final geometry solver.
    nonisolated static func computeVectorGeometry(_ input: VectorGeometryInput) -> IFRWorldSnapshot.ApproachVectorHint {
        let facMag = normalizeHeading(input.finalApproachCourseMag)
        let facTrue = normalized(input.finalApproachCourseMag + input.variationDegEast)
        let dist = input.aircraft.distance(to: input.fafPoint)
        let brgToFafTrue = input.aircraft.bearing(to: input.fafPoint)
        let brgToFafMag = normalizeHeading(brgToFafTrue - input.variationDegEast)

        // GeoPoint.track(to:inbound:): cross > 0 is RIGHT of course; cross < 0 is LEFT of course.
        // remaining > 0 is OUTSIDE (before) FAF; remaining <= 0 is AT/PAST FAF.
        let trk = input.aircraft.track(to: input.fafPoint, inbound: facTrue)
        let cross = trk.cross
        let remaining = trk.remaining
        let absCross = abs(cross)

        // Approach gate (7110.65BB 5-9-1 / PCG): 1 NM outside FAF, and no closer than 5 NM from landing threshold.
        let gateFromFaf: Double = {
            if let mapPt = input.mapPoint {
                let fafToThreshold = input.fafPoint.distance(to: mapPt)
                return max(1.0, 5.0 - fafToThreshold)
            }
            return 1.0
        }()

        // Safe altitude (Spec 1.4): do not descend below published segment altitude; if unknown, keep current assignment.
        let safeAlt: Int = {
            if let segAlt = input.segmentMinAltFt {
                return segAlt
            }
            if let assigned = input.assignedAltFt {
                return assigned
            }
            return max(1000, Int((Double(input.altFt) / 500.0).rounded() * 500.0))
        }()

        let approachRwy = input.approachRunway.isEmpty ? approachRunway(from: input.approachTitle) : ReadbackItem.canonicalRunway(input.approachRunway)
        let spokenApp = spokenApproachName(approachTitle: input.approachTitle, runway: approachRwy)
        let courseLabel = input.isLocalizer ? "localizer" : "final approach course"

        // Check whether the approach runway conflicts with active wind runway (Spec 1.2)
        let mismatchWarning: String? = {
            guard let activeRwy = input.activeRunway, !activeRwy.isEmpty, !approachRwy.isEmpty else { return nil }
            let appNum = Double(approachRwy.prefix(2)) ?? 0
            let actNum = Double(activeRwy.prefix(2)) ?? 0
            guard appNum > 0, actNum > 0 else { return nil }
            let diff = abs(headingDelta(from: appNum * 10.0, to: actNum * 10.0))
            if diff > 90 {
                return "Active runway is runway \(ReadbackItem.displayRunway(activeRwy)), your loaded approach is \(spokenApp), say intentions."
            }
            return nil
        }()

        // Guard 1: Aircraft is inside/at approach gate, past FAF, or beyond airport -> NO approach clearance, vector downwind/re-sequence!
        if remaining <= gateFromFaf {
            let downwindHdg = normalizeHeading(Double(facMag) + 180.0)
            let turnPhrase = turnDirectionPhrase(fromHeadingMag: input.aircraftHeadingMag, toHeadingMag: downwindHdg)
            return IFRWorldSnapshot.ApproachVectorHint(
                approachName: input.approachTitle,
                runway: approachRwy,
                fafIdent: input.fafIdent,
                distToFafNm: (dist * 10).rounded() / 10,
                bearingToFafMag: brgToFafMag,
                finalApproachCourseMag: facMag,
                interceptHeadingMag: downwindHdg,
                minSafeAltFt: safeAlt,
                isLocalizer: input.isLocalizer,
                suggestedPTAC: "\(turnPhrase), maintain \(safeAlt), vectors for downwind to re-sequence for the \(spokenApp).",
                canIssueApproachClearance: false,
                needsResequence: true,
                crossTrackNm: (cross * 100).rounded() / 100,
                alongTrackToFafNm: (remaining * 10).rounded() / 10,
                approachGateFromFafNm: (gateFromFaf * 10).rounded() / 10,
                interceptAngleDeg: 0,
                runwayMismatchWarning: mismatchWarning
            )
        }

        // Compute converging intercept angle (Spec 1.1 & JO 7110.65BB 5-9-1 / 5-9-2 TBL 5-9-1):
        // Left of course (cross < 0) needs heading GREATER than FAC (+angle).
        // Right of course (cross > 0) needs heading SMALLER than FAC (-angle).
        let sign: Double = cross < 0 ? 1.0 : -1.0
        let roomBeforeGate = remaining - gateFromFaf

        func distBeforeGateFor(angleDeg: Int) -> Double {
            guard angleDeg > 0 else { return roomBeforeGate }
            let tanA = tan(Double(angleDeg).radians)
            return roomBeforeGate - (absCross / max(tanA, 1e-6))
        }

        let chosenAngle: Int
        let canJoinOutsideGate: Bool
        if absCross <= 0.1 {
            // Already on centerline (<= 0.1 NM): fly FAC
            chosenAngle = 0
            canJoinOutsideGate = true
        } else if distBeforeGateFor(angleDeg: 30) >= 2.0 {
            // Can join >= 2 NM outside approach gate: up to 30° legal (TBL 5-9-1).
            // Always give a strictly converging angle (never parallel when off centerline).
            var candidate = absCross <= 0.4 ? 10 : (absCross <= 1.2 ? 20 : 30)
            while candidate < 30 && distBeforeGateFor(angleDeg: candidate) < 2.0 {
                candidate = min(30, candidate + 5)
            }
            chosenAngle = candidate
            canJoinOutsideGate = true
        } else if input.allowCloseGateIntercept && distBeforeGateFor(angleDeg: 20) >= 0.0 {
            // Joining < 2 NM from approach gate: max legal intercept angle is 20° (TBL 5-9-1).
            var candidate = absCross <= 0.3 ? 10 : 20
            if distBeforeGateFor(angleDeg: candidate) < 0.0 {
                candidate = 20
            }
            chosenAngle = candidate
            canJoinOutsideGate = true
        } else {
            // Cannot legally join outside approach gate within 7110.65BB intercept limits -> re-sequence!
            chosenAngle = 0
            canJoinOutsideGate = false
        }

        if !canJoinOutsideGate {
            let downwindHdg = normalizeHeading(Double(facMag) + 180.0)
            let turnPhrase = turnDirectionPhrase(fromHeadingMag: input.aircraftHeadingMag, toHeadingMag: downwindHdg)
            return IFRWorldSnapshot.ApproachVectorHint(
                approachName: input.approachTitle,
                runway: approachRwy,
                fafIdent: input.fafIdent,
                distToFafNm: (dist * 10).rounded() / 10,
                bearingToFafMag: brgToFafMag,
                finalApproachCourseMag: facMag,
                interceptHeadingMag: downwindHdg,
                minSafeAltFt: safeAlt,
                isLocalizer: input.isLocalizer,
                suggestedPTAC: "\(turnPhrase), maintain \(safeAlt), vectors for downwind to re-sequence for the \(spokenApp).",
                canIssueApproachClearance: false,
                needsResequence: true,
                crossTrackNm: (cross * 100).rounded() / 100,
                alongTrackToFafNm: (remaining * 10).rounded() / 10,
                approachGateFromFafNm: (gateFromFaf * 10).rounded() / 10,
                interceptAngleDeg: 0,
                runwayMismatchWarning: mismatchWarning
            )
        }

        let interceptHdg = normalizeHeading(Double(facMag) + sign * Double(chosenAngle))
        let turnPhrase = turnDirectionPhrase(fromHeadingMag: input.aircraftHeadingMag, toHeadingMag: interceptHdg)
        let distRounded = max(1, Int(dist.rounded()))
        let ptac = "\(distRounded) miles from \(input.fafIdent), \(turnPhrase), maintain \(safeAlt) until established on the \(courseLabel), cleared \(spokenApp)."

        return IFRWorldSnapshot.ApproachVectorHint(
            approachName: input.approachTitle,
            runway: approachRwy,
            fafIdent: input.fafIdent,
            distToFafNm: (dist * 10).rounded() / 10,
            bearingToFafMag: brgToFafMag,
            finalApproachCourseMag: facMag,
            interceptHeadingMag: interceptHdg,
            minSafeAltFt: safeAlt,
            isLocalizer: input.isLocalizer,
            suggestedPTAC: ptac,
            canIssueApproachClearance: true,
            needsResequence: false,
            crossTrackNm: (cross * 100).rounded() / 100,
            alongTrackToFafNm: (remaining * 10).rounded() / 10,
            approachGateFromFafNm: (gateFromFaf * 10).rounded() / 10,
            interceptAngleDeg: chosenAngle,
            runwayMismatchWarning: mismatchWarning
        )
    }

    private nonisolated static func turnDirectionPhrase(fromHeadingMag: Int, toHeadingMag: Int) -> String {
        let delta = headingDelta(from: Double(fromHeadingMag), to: Double(toHeadingMag))
        let hdgStr = String(format: "%03d", toHeadingMag)
        if abs(delta) <= 3 {
            return "fly heading \(hdgStr)"
        }
        return delta > 0 ? "turn right heading \(hdgStr)" : "turn left heading \(hdgStr)"
    }

    func computeApproachVectorHint(
        aircraft: GeoPoint,
        aircraftHeadingMag: Int,
        altFt: Int,
        variation: Double,
        navigator: Navigator?,
        dstIdent: String,
        activeDstRunway: String?
    ) -> IFRWorldSnapshot.ApproachVectorHint? {
        // 1. Prefer the pilot's currently loaded approach in the GTN flight plan
        var approachLegs: [Waypoint] = navigator?.plan.filter { $0.leg?.kind == .approach } ?? []
        var fafWaypoint: Waypoint? = approachLegs.first(where: { $0.leg?.role == .faf })
        var mapWaypoint: Waypoint? = approachLegs.first(where: { $0.leg?.role == .map })
        var chosenRawCode: String? = nil

        // 2. If no approach is loaded yet, look up the best published approach for the active runway
        if fafWaypoint == nil,
           let db = navigator?.database,
           let apt = db.find(dstIdent, near: aircraft).first(where: { $0.type == "A" }),
           let procs = db.procedures(for: apt) {
            let instrumentNames = procs.names(.approach).filter { !$0.hasPrefix("VIS-") }
            let chosenRaw: String? = {
                if let cleared = clearance.clearedApproach?.uppercased(),
                   let match = instrumentNames.first(where: { AirportProcedures.title($0).uppercased() == cleared }) {
                    return match
                }
                return instrumentNames.min {
                    let p1 = Self.approachPriority($0, activeRunway: activeDstRunway)
                    let p2 = Self.approachPriority($1, activeRunway: activeDstRunway)
                    return p1 != p2 ? p1 < p2 : $0 < $1
                }
            }()
            if let chosenRaw {
                chosenRawCode = chosenRaw
                let legs = procs.legs(.approach, chosenRaw, transition: nil, runway: nil,
                                      database: db, variation: variation)
                approachLegs = legs
                fafWaypoint = legs.first(where: { $0.leg?.role == .faf })
                mapWaypoint = legs.first(where: { $0.leg?.role == .map })
            }
        }

        guard let faf = fafWaypoint, let leg = faf.leg else { return nil }

        let facMag: Double = {
            if let c = mapWaypoint?.leg?.course ?? leg.course { return c }
            return normalized(aircraft.bearing(to: faf.point) - variation)
        }()
        let approachRwy = chosenRawCode.map(Self.approachRunway(from:))
            ?? Self.approachRunway(from: leg.name)
        let isLoc = leg.localizer != nil

        // Published altitude for the segment being flown (Spec 1.4)
        let preFafAlts = approachLegs.filter { $0.leg?.missed != true && $0.leg?.role != .map }.compactMap { $0.leg?.altitude }
        let distToFaf = aircraft.distance(to: faf.point)
        let segAlt: Int? = {
            if distToFaf <= 12.0, let fafAlt = leg.altitude {
                return Int(fafAlt.rounded())
            }
            return preFafAlts.max().map { Int($0.rounded()) }
        }()

        return Self.computeVectorGeometry(VectorGeometryInput(
            aircraft: aircraft,
            aircraftHeadingMag: aircraftHeadingMag,
            altFt: altFt,
            fafPoint: faf.point,
            fafIdent: faf.ident,
            mapPoint: mapWaypoint?.point,
            finalApproachCourseMag: facMag,
            variationDegEast: variation,
            approachTitle: leg.name,
            approachRunway: approachRwy,
            activeRunway: activeDstRunway,
            isLocalizer: isLoc,
            segmentMinAltFt: segAlt,
            assignedAltFt: clearance.assignedAltFt,
            allowCloseGateIntercept: true
        ))
    }

    // MARK: - Helpers

    private func inferFlightPhase(
        onGround: Bool,
        gsKt: Int,
        aglFt: Double,
        vsFpm: Int,
        distDestNm: Double?,
        tactical: IFRWorldSnapshot.ApproachVectorHint?,
        navigator: Navigator?
    ) -> String {
        if onGround {
            if wasAirborne { return "landed" }
            return gsKt > 4 ? "taxi" : "ramp"
        }
        if navigator?.target?.leg?.missed == true { return "missed" }
        if clearance.clearedApproach != nil { return "approach" }
        if let t = tactical, t.distToFafNm < 18 { return "vectors" }
        if aglFt < 1500 && vsFpm > 200 { return "takeoff" }
        if vsFpm > 350 { return "climb" }
        if vsFpm < -350 || (distDestNm ?? 999) < 30 { return "descent" }
        return "cruise"
    }

    static func facilities(for ident: String, book: AirportBook) -> [IFRWorldSnapshot.FacilityFreq] {
        guard let entry = book.entries[ident] else { return [] }
        return entry.radios.filter(\.isVhfCom).map { r in
            let role: String
            switch r.code.uppercased() {
            case "ATIS", "AWOS", "ASOS": role = "atis"
            case "CLNC", "CD":           role = "clearance"
            case "GND":                  role = "ground"
            case "TWR":                  role = "tower"
            case "DEP":                  role = "departure"
            case "APP":                  role = "approach"
            case "UNICOM", "CTAF":       role = "ctaf"
            default:                     role = "center"
            }
            return IFRWorldSnapshot.FacilityFreq(
                airport: ident,
                role: role,
                name: ATCSpeechFormatter.spokenFacilityName(
                    airportIdent: ident,
                    airportName: entry.name,
                    role: role,
                    radioLabel: r.label
                ),
                frequencyKhz: r.khz
            )
        }
    }

    private static func matchTunedStation(freqKhz: Int, facilities: [IFRWorldSnapshot.FacilityFreq]) -> String? {
        facilities.first(where: { abs($0.frequencyKhz - freqKhz) < 6 })?.name
    }

    static func runwayEnds(for ident: String, book: AirportBook) -> [String] {
        guard let runways = book.entries[ident]?.runways else { return [] }
        var ends: [String] = []
        for rwy in runways {
            for part in rwy.ends.split(separator: "/") {
                let end = String(part).trimmingCharacters(in: .whitespaces)
                if !end.isEmpty { ends.append(ReadbackItem.canonicalRunway(end)) }
            }
        }
        return ends
    }

    /// Best wind-favored runway from real AirportBook data; returns `nil` if no runways are in the data (Spec 1.3).
    static func bestRunway(for ident: String, windMag: Int, book: AirportBook) -> String? {
        guard let runways = book.entries[ident]?.runways, !runways.isEmpty else { return nil }
        var bestEnd: String? = nil
        var bestDiff = 360.0
        for rwy in runways {
            for part in rwy.ends.split(separator: "/") {
                let end = String(part).trimmingCharacters(in: .whitespaces)
                let digits = end.prefix(while: \.isNumber)
                guard let num = Double(digits) else { continue }
                let hdg = num * 10.0
                let diff = abs(headingDelta(from: hdg, to: Double(windMag)))
                if diff < bestDiff {
                    bestDiff = diff
                    bestEnd = end
                }
            }
        }
        return bestEnd
    }

    private static func activeFailureNames(values: [DataRef: Double]) -> [String] {
        var list: [String] = []
        if (values[.failAhars] ?? 0) >= 6 { list.append("AHARS_FAILURE") }
        if (values[.failPitot] ?? 0) >= 6 { list.append("PITOT_FAILURE") }
        if (values[.failStatic] ?? 0) >= 6 { list.append("STATIC_FAILURE") }
        if (values[.failHeading] ?? 0) >= 6 { list.append("HEADING_FAILURE") }
        if (values[.gpsFailure] ?? 0) >= 6 { list.append("GPS_FAILURE") }
        if (values[.failNav1] ?? 0) >= 6 { list.append("NAV1_FAILURE") }
        if (values[.failCom1] ?? 0) >= 6 { list.append("COM1_FAILURE") }
        if (values[.failXpndr] ?? 0) >= 6 { list.append("XPDR_FAILURE") }
        if (values[.failBus1] ?? 0) >= 6 { list.append("BUS1_FAILURE") }
        if (values[.failServo] ?? 0) >= 6 { list.append("AP_SERVO_FAILURE") }
        return list
    }

    nonisolated static func normalizeHeading(_ deg: Double) -> Int {
        var h = Int(deg.rounded()) % 360
        if h <= 0 { h += 360 }
        return h
    }

    nonisolated static func headingDelta(from: Double, to: Double) -> Double {
        var d = (to - from).truncatingRemainder(dividingBy: 360.0)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        return d
    }

    /// Returns spoken phonetic taxiway names ONLY from real data; `nil` if empty (never fabricates "Alpha").
    nonisolated static func spokenTaxiRoute(from taxiways: [String]) -> String? {
        let phonetic: [Character: String] = [
            "A": "Alpha", "B": "Bravo", "C": "Charlie", "D": "Delta", "E": "Echo",
            "F": "Foxtrot", "G": "Golf", "H": "Hotel", "I": "India", "J": "Juliet",
            "K": "Kilo", "L": "Lima", "M": "Mike", "N": "November", "O": "Oscar",
            "P": "Papa", "Q": "Quebec", "R": "Romeo", "S": "Sierra", "T": "Tango",
            "U": "Uniform", "V": "Victor", "W": "Whiskey", "X": "X-Ray", "Y": "Yankee", "Z": "Zulu"
        ]
        let picked = Array(taxiways.prefix(2))
        guard !picked.isEmpty else { return nil }
        return picked.map { code in
            code.uppercased().map { ch in phonetic[ch] ?? String(ch) }.joined(separator: " ")
        }.joined(separator: ", ")
    }

    private static func randomIFRBeaconCode() -> Int {
        // Valid octal IFR squawk code (avoid 1200, 7500, 7600, 7700)
        let d1 = Int.random(in: 1...6)
        let d2 = Int.random(in: 0...7)
        let d3 = Int.random(in: 0...7)
        let d4 = Int.random(in: 1...7)
        let code = d1 * 1000 + d2 * 100 + d3 * 10 + d4
        return code == 1200 ? 4512 : code
    }
}
