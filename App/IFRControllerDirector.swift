import Foundation

/// Filed IFR flight plan metadata for Free-Flight AI IFR sessions.
struct FiledIFRFlight: Codable, Equatable {
    var departure: String
    var destination: String
    var alternate: String
    var route: String
    var cruiseAltitudeFt: Int
    var equipmentSuffix: String = "/G"
    var practiceApproachLoop: Bool = false
    var filedAt: Date = Date()

    var routeBadge: String {
        departure == destination ? "\(departure) LOCAL IFR" : "\(departure) → \(destination)"
    }
}

/// Deterministic FAA Order JO 7110.65 IFR Flight Director.
/// Acts as the authoritative ground truth for frequencies, active runways, PTAC Vectors-to-Final
/// geometry, compliance monitoring, aviation STT vocabulary, and seamless offline fallback.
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

        var c = ActiveIFRClearance()
        c.clearanceLimit = flight.destination
        c.route = flight.route.isEmpty ? "Direct" : flight.route
        c.expectAltFt = flight.cruiseAltitudeFt
        c.assignedSquawk = Self.randomIFRBeaconCode()

        let depFacilities = Self.facilities(for: flight.departure, book: book)
        let dstFacilities = Self.facilities(for: flight.destination, book: book)

        if onGround {
            // Start on Clearance Delivery (or Ground / Center at non-towered fields)
            if let clnc = depFacilities.first(where: { $0.role == "clearance" }) {
                c.activeFacilityName = "\(flight.departure) Clearance"
                c.activeFacilityRole = "clearance"
                c.activeFacilityFreqKhz = clnc.frequencyKhz
            } else if let gnd = depFacilities.first(where: { $0.role == "ground" }) {
                c.activeFacilityName = "\(flight.departure) Ground"
                c.activeFacilityRole = "ground"
                c.activeFacilityFreqKhz = gnd.frequencyKhz
            } else if let app = depFacilities.first(where: { $0.role == "approach" || $0.role == "departure" }) {
                c.activeFacilityName = app.name
                c.activeFacilityRole = "clearance"
                c.activeFacilityFreqKhz = app.frequencyKhz
            } else {
                c.activeFacilityName = "\(flight.departure) Clearance / FSS"
                c.activeFacilityRole = "clearance"
                c.activeFacilityFreqKhz = 121900
            }
            if let dep = depFacilities.first(where: { $0.role == "departure" || $0.role == "approach" }) {
                c.expectNextFreqKhz = dep.frequencyKhz
                c.expectNextFacilityName = dep.name
            }
        } else {
            // Airborne start (e.g. practice approaches or en-route) -> start on Approach or Center
            c.assignedAltFt = Int(((link?.values[.altitude] ?? Double(flight.cruiseAltitudeFt)) / 500.0).rounded() * 500.0)
            c.isReleasedForTakeoff = true
            if let app = dstFacilities.first(where: { $0.role == "approach" }) {
                c.activeFacilityName = app.name
                c.activeFacilityRole = "approach"
                c.activeFacilityFreqKhz = app.frequencyKhz
            } else {
                let pos = GeoPoint(lat: link?.values[.latitude] ?? 34.9878, lon: link?.values[.longitude] ?? -81.0572)
                let artcc = ARTCCDatabase.lookup(at: pos, altitudeFt: link?.values[.altitude] ?? Double(flight.cruiseAltitudeFt))
                c.activeFacilityName = artcc.sector.name
                c.activeFacilityRole = "center"
                c.activeFacilityFreqKhz = artcc.frequencyKhz
                lastARTCCSectorKey = "\(artcc.sector.id):\(artcc.frequencyKhz)"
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

    func runway(at ident: String, weather: StationWeather, book: AirportBook) -> String {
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

        let com1 = Int((v[.com1Active] ?? 121900).rounded())
        let com2 = Int((v[.com2Active] ?? 122800).rounded())
        let mic = Int((v[.micSelect] ?? 6).rounded())
        let activeTx = (mic == 7) ? com2 : com1
        let squawk = Int((v[.squawk] ?? 1200).rounded())
        let xpdrMode = Int((v[.transponderMode] ?? 2).rounded())
        let identActive = (link?.identUntil.map { Date() < $0 } ?? false) || (v[.transponderIdent] ?? 0) >= 1

        let depIdent = filedFlight?.departure ?? navigator?.plan.first?.ident ?? "KUZA"
        let dstIdent = filedFlight?.destination ?? navigator?.plan.last?.ident ?? depIdent

        let variation = navigator?.variation ?? 0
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

        let artccLookup = ARTCCDatabase.lookup(at: GeoPoint(lat: lat, lon: lon), altitudeFt: Double(altFt))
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
        // Always ensure active assigned facility is present
        if !nearby.contains(where: { abs($0.frequencyKhz - clearance.activeFacilityFreqKhz) < 6 }) {
            nearby.append(IFRWorldSnapshot.FacilityFreq(
                airport: dstIdent,
                role: clearance.activeFacilityRole,
                name: clearance.activeFacilityName,
                frequencyKhz: clearance.activeFacilityFreqKhz
            ))
        }

        let depTaxiways = book.entries[depIdent]?.taxiways ?? []
        let dstTaxiways = book.entries[dstIdent]?.taxiways ?? []

        let tunedStation = Self.matchTunedStation(freqKhz: activeTx, facilities: nearby) ?? "Unmonitored / Unknown (\(String(format: "%.3f", Double(activeTx) / 1000.0)))"

        let loadedApproach = navigator?.plan.first(where: { $0.leg?.kind == .approach })?.leg?.name
        let activeFix = navigator?.guidance?.to.ident
        let distActive = navigator?.guidance?.distance
        let distDest: Double? = {
            guard let last = navigator?.plan.last else { return nil }
            return GeoPoint(lat: lat, lon: lon).distance(to: last.point)
        }()

        let availableApproaches = Self.availableApproaches(
            for: dstIdent,
            activeRunway: dstRwy,
            near: position,
            navigator: navigator
        )

        let tactical = computeApproachVectorHint(
            aircraft: position,
            altFt: altFt,
            navigator: navigator,
            dstIdent: dstIdent,
            dstRwy: dstRwy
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
            position: .init(lat: lat, lon: lon, altFt: altFt, iasKt: iasKt, gsKt: gsKt, hdgMag: hdgMag, vsFpm: vsFpm, onGround: onGround),
            radios: .init(com1Khz: com1, com2Khz: com2, micSelect: mic, activeTxKhz: activeTx, tunedStationName: tunedStation, squawk: squawk, xpdrMode: xpdrMode, identActive: identActive),
            filedPlan: .init(
                departure: depIdent,
                destination: dstIdent,
                alternate: filedFlight?.alternate.isEmpty == false ? filedFlight?.alternate : nil,
                routeString: filedFlight?.route ?? navigator?.plan.map(\.ident).joined(separator: " ") ?? "Direct",
                cruiseAltFt: filedFlight?.cruiseAltitudeFt ?? 6000,
                loadedApproach: loadedApproach,
                activeFix: activeFix,
                distToActiveNm: distActive.map { ($0 * 10).rounded() / 10 },
                distToDestNm: distDest.map { ($0 * 10).rounded() / 10 }
            ),
            weather: .init(
                depMetar: depMetarRaw,
                dstMetar: dstMetarRaw,
                depAtisLetter: depAtisLetter,
                dstAtisLetter: dstAtisLetter,
                activeDepRunway: depRwy,
                activeDstRunway: dstRwy,
                windDirMag: current.windDirMag ?? 0,
                windSpeedKt: current.windSpeedKt,
                altimeterInHg: current.altimeterInHg
            ),
            activeClearance: clearance,
            tacticalGeometry: tactical,
            availableApproaches: availableApproaches,
            nearbyFacilities: nearby,
            depTaxiways: depTaxiways,
            dstTaxiways: dstTaxiways,
            currentARTCC: artccInfo,
            activeFailures: failures,
            triggerReason: triggerReason
        )
    }

    // MARK: - Apply Gemini Response & Audit

    func apply(_ response: GeminiATCResponse) {
        if let delta = response.updatedClearance {
            applyClearanceDelta(delta)
        }
        if let handoff = response.handoff {
            clearance.activeFacilityName = handoff.stationName
            clearance.activeFacilityFreqKhz = handoff.frequencyKhz
            clearance.activeFacilityRole = handoff.facilityRole
            handoffIssuedAt = Date()
        }
        if let audit = response.readbackAudit, !audit.expectedItems.isEmpty {
            readbacksEvaluated += 1
            if !audit.requiresCorrection && audit.missedItems.isEmpty {
                readbacksAccurate += 1
            }
        }
    }

    func applyClearanceDelta(_ delta: ActiveClearanceDelta) {
        if let v = delta.clearanceLimit { clearance.clearanceLimit = v }
        if let v = delta.route { clearance.route = v }
        if let v = delta.assignedAltFt { clearance.assignedAltFt = v; altDeviationStart = nil }
        if let v = delta.expectAltFt { clearance.expectAltFt = v }
        if let v = delta.assignedHdgMag { clearance.assignedHdgMag = v; hdgDeviationStart = nil }
        if let v = delta.assignedSquawk { clearance.assignedSquawk = v; squawkMismatchStart = nil }
        if let v = delta.clearedDirectFix { clearance.clearedDirectFix = v; clearance.assignedHdgMag = nil }
        if let v = delta.clearedApproach { clearance.clearedApproach = v }
        if let v = delta.clearedRunway { clearance.clearedRunway = v }
        if let v = delta.holdInstruction { clearance.holdInstruction = v }
        if let v = delta.isReleasedForTakeoff { clearance.isReleasedForTakeoff = v }
        if let v = delta.isClearedToLand { clearance.isClearedToLand = v }
        if let v = delta.voidTimeUTC { clearance.voidTimeUTC = v }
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
        let tunedActive = abs(com1 - clearance.activeFacilityFreqKhz) < 6 || abs(com2 - clearance.activeFacilityFreqKhz) < 6

        // 1. Climbout handoff (Tower -> Departure passing 600 ft AGL)
        if !onGround { wasAirborne = true }
        if wasAirborne && agl > 650 && !firedMilestones.contains("climbout_handoff") && clearance.activeFacilityRole == "tower" {
            firedMilestones.insert("climbout_handoff")
            return "climbout_handoff"
        }

        // 1.5. Arrival Approach Handoff & Approach Assignment (14-32 NM from destination)
        if !onGround && agl > 1200 && tunedActive &&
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

        // 2. FAF Handoff (Approach -> Tower within 2 NM of FAF when cleared for approach)
        if let lat = v[.latitude], let lon = v[.longitude],
           let hint = computeApproachVectorHint(aircraft: GeoPoint(lat: lat, lon: lon), altFt: Int(altFt), navigator: navigator, dstIdent: flight.destination, dstRwy: runway(at: flight.destination, weather: weather(at: flight.destination, values: v, variation: navigator?.variation ?? 0), book: book)) {
            if clearance.clearedApproach != nil && hint.distToFafNm <= 2.2 && !firedMilestones.contains("faf_tower_handoff") && clearance.activeFacilityRole == "approach" {
                firedMilestones.insert("faf_tower_handoff")
                return "faf_tower_handoff"
            }
            // Proactive PTAC Vectors-to-Final when within 12 NM of FAF and not yet cleared for approach
            if clearance.clearedApproach == nil && hint.distToFafNm <= 12.0 && hint.distToFafNm >= 4.0 &&
               now.timeIntervalSince(lastVectorCalloutAt) > 65 && tunedActive &&
               (clearance.activeFacilityRole == "approach" || clearance.activeFacilityRole == "center") {
                lastVectorCalloutAt = now
                return "ptac_approach_clearance"
            }
        }

        // Landed: the next takeoff is not a go-around.
        if onGround && wasAirborne {
            clearance.clearedApproach = nil
            clearance.isClearedToLand = false
        }

        // 3. Missed approach. TO/GA also lights on every takeoff, and `missedArmed` only means that the
        // pilot plans to go missed, so neither is enough. Reported once per approach.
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

        // 4. Missed Frequency Handoff (> 35s after handoff without tuning new freq)
        if let issued = handoffIssuedAt {
            if tunedActive {
                handoffIssuedAt = nil
            } else if now.timeIntervalSince(issued) > 35 {
                missedHandoffWarnings += 1
                handoffIssuedAt = now
                lastComplianceCalloutAt = now
                return "missed_frequency_handoff"
            }
        }

        guard !onGround, tunedActive else { return nil }

        // 5. Altitude deviation (> ±260 ft while level / VS small)
        if let targetAlt = clearance.assignedAltFt, clearance.clearedApproach == nil {
            let err = abs(altFt - Double(targetAlt))
            let vs = abs(v[.verticalSpeed] ?? 0)
            if err > 260 && vs < 250 {
                if altDeviationStart == nil { altDeviationStart = now }
                if let start = altDeviationStart, now.timeIntervalSince(start) > 15 {
                    altitudeDeviations += 1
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
            let diff = abs(Self.headingDelta(from: Double(hdg), to: Double(targetHdg)))
            if diff > 16 {
                if hdgDeviationStart == nil { hdgDeviationStart = now }
                if let start = hdgDeviationStart, now.timeIntervalSince(start) > 20 {
                    headingDeviations += 1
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
        let tuned = abs(com1 - clearance.activeFacilityFreqKhz) < 6 || abs(com2 - clearance.activeFacilityFreqKhz) < 6
        checks.append(CockpitCheck(
            id: "ai_com",
            label: "COM · \(clearance.activeFacilityName)",
            detail: String(format: "%.3f MHz", Double(clearance.activeFacilityFreqKhz) / 1000.0),
            satisfied: tuned
        ))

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
            "holding", "HILPT", "procedure turn", "full stop", "touch and go", "the option"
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

    // MARK: - Seamless Offline Deterministic IFR Fallback (Zero Internet / No API Key)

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
        let station = clearance.activeFacilityName
        let low = (pilotText ?? "").lowercased()

        // Proactive triggers
        switch snapshot.triggerReason {
        case "altitude_deviation":
            let alt = clearance.assignedAltFt ?? snapshot.filedPlan.cruiseAltFt
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), say altitude. Verify level at \(alt), altimeter \(String(format: "%.2f", snapshot.weather.altimeterInHg)).",
                clearanceSegments: ["\(cs), say altitude, verify level at \(alt)."],
                numbersSummary: "Altitude \(alt), altimeter \(String(format: "%.2f", snapshot.weather.altimeterInHg)).",
                maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "\(station), \(cs), returning to \(alt)."
            )
        case "heading_deviation":
            let hdg = clearance.assignedHdgMag ?? snapshot.position.hdgMag
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), check heading, fly heading \(String(format: "%03d", hdg)).",
                clearanceSegments: ["\(cs), fly heading \(String(format: "%03d", hdg))."],
                numbersSummary: "Heading \(String(format: "%03d", hdg)).",
                maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Heading \(String(format: "%03d", hdg)), \(cs)."
            )
        case "transponder_squawk_check":
            let sqk = clearance.assignedSquawk ?? 4512
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), check transponder, squawk \(String(format: "%04d", sqk)) and ident.",
                clearanceSegments: ["\(cs), squawk \(String(format: "%04d", sqk)) and ident."],
                numbersSummary: "Squawk \(String(format: "%04d", sqk)).",
                maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Squawking \(String(format: "%04d", sqk)) and ident, \(cs)."
            )
        case "arrival_approach_handoff":
            let appFacility = snapshot.nearbyFacilities.first(where: { $0.airport == dst && $0.role == "approach" })
            let expectedApp = snapshot.tacticalGeometry?.approachName
                ?? snapshot.availableApproaches.first?.name
                ?? "ILS runway \(snapshot.weather.activeDstRunway)"
            let descentAlt = snapshot.tacticalGeometry?.minSafeAltFt
                ?? snapshot.availableApproaches.first?.minSafeAltFt
                ?? 3000
            let altimeter = String(format: "%.2f", snapshot.weather.altimeterInHg)
            if let appFacility, abs(appFacility.frequencyKhz - clearance.activeFacilityFreqKhz) >= 6 {
                let handoff = FacilityHandoff(stationName: appFacility.name, frequencyKhz: appFacility.frequencyKhz, facilityRole: "approach")
                let freqStr = String(format: "%.3f", Double(appFacility.frequencyKhz) / 1000.0)
                return GeminiATCResponse(
                    shouldRespond: true, stationName: station, facilityRole: role,
                    spokenText: "\(shortCS), descend and maintain \(descentAlt), expect vectors \(expectedApp) approach. Contact \(appFacility.name) on \(freqStr).",
                    clearanceSegments: [
                        "\(shortCS), descend and maintain \(descentAlt),",
                        "expect vectors \(expectedApp) approach,",
                        "contact \(appFacility.name) on \(freqStr)."
                    ],
                    numbersSummary: "Descend \(descentAlt), expect \(expectedApp), \(appFacility.name) \(freqStr).",
                    maskInTranscript: true,
                    updatedClearance: ActiveClearanceDelta(assignedAltFt: descentAlt),
                    handoff: handoff, readbackAudit: nil,
                    pilotSuggestion: coachMode == .checkride ? nil : "Descend and maintain \(descentAlt), expect \(expectedApp), over to \(appFacility.name) \(freqStr), \(shortCS)."
                )
            } else {
                return GeminiATCResponse(
                    shouldRespond: true, stationName: station, facilityRole: role,
                    spokenText: "\(shortCS), descend and maintain \(descentAlt), \(dst) altimeter \(altimeter), expect vectors \(expectedApp) approach.",
                    clearanceSegments: [
                        "\(shortCS), descend and maintain \(descentAlt),",
                        "\(dst) altimeter \(altimeter),",
                        "expect vectors \(expectedApp) approach."
                    ],
                    numbersSummary: "Descend \(descentAlt), altimeter \(altimeter), expect \(expectedApp).",
                    maskInTranscript: false,
                    updatedClearance: ActiveClearanceDelta(assignedAltFt: descentAlt),
                    handoff: nil, readbackAudit: nil,
                    pilotSuggestion: coachMode == .checkride ? nil : "Descend and maintain \(descentAlt), expect \(expectedApp), \(shortCS)."
                )
            }
        case "ptac_approach_clearance":
            if let hint = snapshot.tacticalGeometry {
                let delta = ActiveClearanceDelta(
                    assignedAltFt: hint.minSafeAltFt,
                    assignedHdgMag: hint.interceptHeadingMag,
                    clearedApproach: hint.approachName,
                    clearedRunway: hint.runway
                )
                return GeminiATCResponse(
                    shouldRespond: true, stationName: station, facilityRole: "approach",
                    spokenText: "\(cs), \(hint.suggestedPTAC)",
                    clearanceSegments: [
                        "\(cs), \(Int(hint.distToFafNm.rounded())) miles from \(hint.fafIdent),",
                        "turn heading \(String(format: "%03d", hint.interceptHeadingMag)),",
                        "maintain \(hint.minSafeAltFt) until established,",
                        "cleared \(hint.approachName) runway \(hint.runway) approach."
                    ],
                    numbersSummary: "Heading \(String(format: "%03d", hint.interceptHeadingMag)), \(hint.minSafeAltFt) until established, \(hint.approachName) runway \(hint.runway).",
                    maskInTranscript: true, updatedClearance: delta, handoff: nil, readbackAudit: nil,
                    pilotSuggestion: coachMode == .checkride ? nil : "Heading \(String(format: "%03d", hint.interceptHeadingMag)), maintain \(hint.minSafeAltFt) until established, cleared \(hint.approachName) runway \(hint.runway), \(cs)."
                )
            }
        case "climbout_handoff":
            let depFreq = snapshot.nearbyFacilities.first(where: { $0.role == "departure" || $0.role == "approach" })
            let nextKhz = depFreq?.frequencyKhz ?? 120050
            let nextName = depFreq?.name ?? "\(dep) Departure"
            let handoff = FacilityHandoff(stationName: nextName, frequencyKhz: nextKhz, facilityRole: "departure")
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: "tower",
                spokenText: "\(cs), contact \(nextName) on \(String(format: "%.3f", Double(nextKhz) / 1000.0)).",
                clearanceSegments: ["\(cs), contact \(nextName) on \(String(format: "%.3f", Double(nextKhz) / 1000.0))."],
                numbersSummary: String(format: "%.3f", Double(nextKhz) / 1000.0),
                maskInTranscript: false, updatedClearance: nil, handoff: handoff, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Over to \(nextName) \(String(format: "%.3f", Double(nextKhz) / 1000.0)), \(cs)."
            )
        case "faf_tower_handoff":
            let twr = snapshot.nearbyFacilities.first(where: { $0.airport == dst && $0.role == "tower" })
            let nextKhz = twr?.frequencyKhz ?? 118300
            let nextName = twr?.name ?? "\(dst) Tower"
            let handoff = FacilityHandoff(stationName: nextName, frequencyKhz: nextKhz, facilityRole: "tower")
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: "approach",
                spokenText: "\(cs), contact \(nextName) on \(String(format: "%.3f", Double(nextKhz) / 1000.0)).",
                clearanceSegments: ["\(cs), contact \(nextName) on \(String(format: "%.3f", Double(nextKhz) / 1000.0))."],
                numbersSummary: String(format: "%.3f", Double(nextKhz) / 1000.0),
                maskInTranscript: false, updatedClearance: nil, handoff: handoff, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Tower \(String(format: "%.3f", Double(nextKhz) / 1000.0)), \(cs)."
            )
        case "artcc_sector_handoff":
            let nextKhz = snapshot.currentARTCC.frequencyKhz
            let nextName = snapshot.currentARTCC.name
            let handoff = FacilityHandoff(stationName: nextName, frequencyKhz: nextKhz, facilityRole: "center")
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), contact \(nextName) on \(String(format: "%.3f", Double(nextKhz) / 1000.0)).",
                clearanceSegments: ["\(cs), contact \(nextName) on \(String(format: "%.3f", Double(nextKhz) / 1000.0))."],
                numbersSummary: String(format: "%.3f", Double(nextKhz) / 1000.0),
                maskInTranscript: false, updatedClearance: nil, handoff: handoff, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Over to \(nextName) \(String(format: "%.3f", Double(nextKhz) / 1000.0)), \(cs)."
            )
        default:
            break
        }

        // Pilot-initiated deterministic responses (supports VFR flight following, radio checks, ATIS confirmation, & IFR)
        if low.contains("radio check") || low.contains("how do you read") {
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), \(station), loud and clear.",
                clearanceSegments: ["\(cs), \(station), loud and clear."],
                numbersSummary: nil, maskInTranscript: false, updatedClearance: nil,
                handoff: nil, readbackAudit: nil, pilotSuggestion: nil
            )
        }

        if low.contains("flight following") || low.contains("vfr") || low.contains("advisories") {
            let sqk = clearance.assignedSquawk ?? Self.randomIFRBeaconCode()
            let delta = ActiveClearanceDelta(assignedSquawk: sqk)
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: "approach",
                spokenText: "\(cs), \(station), squawk \(String(format: "%04d", sqk)) and ident, altimeter \(String(format: "%.2f", snapshot.weather.altimeterInHg)). Advise altitude and destination.",
                clearanceSegments: ["\(cs), squawk \(String(format: "%04d", sqk)) and ident, altimeter \(String(format: "%.2f", snapshot.weather.altimeterInHg))."],
                numbersSummary: "Squawk \(String(format: "%04d", sqk)), altimeter \(String(format: "%.2f", snapshot.weather.altimeterInHg)).",
                maskInTranscript: false, updatedClearance: delta, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Squawking \(String(format: "%04d", sqk)) and ident, VFR to \(dst), \(cs)."
            )
        }

        if (low.contains("information") || low.contains("atis") || low.contains("quebec") || low.contains("alpha") || low.contains("bravo")) &&
           !low.contains("clearance") && !low.contains("taxi") && !low.contains("takeoff") {
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: role,
                spokenText: "\(cs), \(station), roger, altimeter \(String(format: "%.2f", snapshot.weather.altimeterInHg)), say request.",
                clearanceSegments: ["\(cs), roger, altimeter \(String(format: "%.2f", snapshot.weather.altimeterInHg)), say request."],
                numbersSummary: "Altimeter \(String(format: "%.2f", snapshot.weather.altimeterInHg)).",
                maskInTranscript: false, updatedClearance: nil, handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "\(station), \(cs), ready to copy IFR clearance to \(dst) (or request VFR flight following)."
            )
        }

        if role == "clearance" || low.contains("clearance") || low.contains("ifr to") {
            let initAlt = min(snapshot.filedPlan.cruiseAltFt, max(3000, ((snapshot.position.altFt + 2200) / 1000) * 1000))
            let sqk = clearance.assignedSquawk ?? Self.randomIFRBeaconCode()
            let depFreq = snapshot.nearbyFacilities.first(where: { $0.role == "departure" || $0.role == "approach" })?.frequencyKhz ?? 120050
            let gnd = snapshot.nearbyFacilities.first(where: { $0.airport == dep && $0.role == "ground" })
            let delta = ActiveClearanceDelta(
                clearanceLimit: dst,
                route: snapshot.filedPlan.routeString,
                assignedAltFt: initAlt,
                expectAltFt: snapshot.filedPlan.cruiseAltFt,
                assignedSquawk: sqk
            )
            let handoff = gnd.map { FacilityHandoff(stationName: $0.name, frequencyKhz: $0.frequencyKhz, facilityRole: "ground") }
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: "clearance",
                spokenText: "\(cs), cleared to \(dst) airport via \(snapshot.filedPlan.routeString). Climb and maintain \(initAlt), expect \(snapshot.filedPlan.cruiseAltFt) one zero minutes after departure. Departure frequency \(String(format: "%.3f", Double(depFreq) / 1000.0)), squawk \(String(format: "%04d", sqk)).",
                clearanceSegments: [
                    "\(cs), cleared to \(dst) airport,",
                    "via \(snapshot.filedPlan.routeString),",
                    "climb and maintain \(initAlt), expect \(snapshot.filedPlan.cruiseAltFt) ten minutes after departure,",
                    "departure frequency \(String(format: "%.3f", Double(depFreq) / 1000.0)),",
                    "squawk \(String(format: "%04d", sqk))."
                ],
                numbersSummary: "Maintain \(initAlt), expect \(snapshot.filedPlan.cruiseAltFt), departure \(String(format: "%.3f", Double(depFreq) / 1000.0)), squawk \(String(format: "%04d", sqk)).",
                maskInTranscript: true, updatedClearance: delta, handoff: handoff, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Cleared to \(dst) as filed, maintain \(initAlt), expect \(snapshot.filedPlan.cruiseAltFt), departure \(String(format: "%.3f", Double(depFreq) / 1000.0)), squawk \(String(format: "%04d", sqk)), \(cs)."
            )
        }

        if role == "ground" || low.contains("taxi") {
            let twr = snapshot.nearbyFacilities.first(where: { $0.airport == dep && $0.role == "tower" })
            let handoff = twr.map { FacilityHandoff(stationName: $0.name, frequencyKhz: $0.frequencyKhz, facilityRole: "tower") }
            let routeTwys = Self.spokenTaxiRoute(from: snapshot.depTaxiways)
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: "ground",
                spokenText: "\(cs), runway \(snapshot.weather.activeDepRunway), taxi via \(routeTwys), hold short of runway \(snapshot.weather.activeDepRunway), altimeter \(String(format: "%.2f", snapshot.weather.altimeterInHg)).",
                clearanceSegments: ["\(cs), runway \(snapshot.weather.activeDepRunway), taxi via \(routeTwys), hold short runway \(snapshot.weather.activeDepRunway)."],
                numbersSummary: "Runway \(snapshot.weather.activeDepRunway), taxi via \(routeTwys), altimeter \(String(format: "%.2f", snapshot.weather.altimeterInHg)).",
                maskInTranscript: false, updatedClearance: ActiveClearanceDelta(clearedRunway: snapshot.weather.activeDepRunway),
                handoff: handoff, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Runway \(snapshot.weather.activeDepRunway), taxi via \(routeTwys), hold short runway \(snapshot.weather.activeDepRunway), \(cs)."
            )
        }

        if role == "tower" && snapshot.position.onGround {
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: "tower",
                spokenText: "\(cs), \(snapshot.weather.windText), runway \(snapshot.weather.activeDepRunway), cleared for takeoff.",
                clearanceSegments: ["\(cs), runway \(snapshot.weather.activeDepRunway), cleared for takeoff."],
                numbersSummary: "Runway \(snapshot.weather.activeDepRunway), cleared for takeoff.",
                maskInTranscript: false, updatedClearance: ActiveClearanceDelta(isReleasedForTakeoff: true),
                handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Cleared for takeoff runway \(snapshot.weather.activeDepRunway), \(cs)."
            )
        }

        if role == "tower" && !snapshot.position.onGround {
            return GeminiATCResponse(
                shouldRespond: true, stationName: station, facilityRole: "tower",
                spokenText: "\(cs), \(snapshot.weather.windText), runway \(snapshot.weather.activeDstRunway), cleared to land.",
                clearanceSegments: ["\(cs), runway \(snapshot.weather.activeDstRunway), cleared to land."],
                numbersSummary: "Runway \(snapshot.weather.activeDstRunway), cleared to land.",
                maskInTranscript: false, updatedClearance: ActiveClearanceDelta(isClearedToLand: true),
                handoff: nil, readbackAudit: nil,
                pilotSuggestion: coachMode == .checkride ? nil : "Cleared to land runway \(snapshot.weather.activeDstRunway), \(cs)."
            )
        }

        if !snapshot.position.onGround &&
           (low.contains("approach") || low.contains("ils") || low.contains("rnav") || low.contains("vectors") || low.contains("localizer")) {
            if let hint = snapshot.tacticalGeometry {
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
                        "\(cs), \(Int(hint.distToFafNm.rounded())) miles from \(hint.fafIdent),",
                        "turn heading \(String(format: "%03d", hint.interceptHeadingMag)),",
                        "maintain \(hint.minSafeAltFt) until established,",
                        "cleared \(hint.approachName) runway \(hint.runway) approach."
                    ],
                    numbersSummary: "Heading \(String(format: "%03d", hint.interceptHeadingMag)), \(hint.minSafeAltFt) until established, \(hint.approachName) runway \(hint.runway).",
                    maskInTranscript: true, updatedClearance: delta, handoff: nil, readbackAudit: nil,
                    pilotSuggestion: coachMode == .checkride ? nil : "Heading \(String(format: "%03d", hint.interceptHeadingMag)), maintain \(hint.minSafeAltFt) until established, cleared \(hint.approachName) runway \(hint.runway), \(shortCS)."
                )
            } else if let app = snapshot.availableApproaches.first {
                let msa = app.minSafeAltFt ?? 3000
                let delta = ActiveClearanceDelta(assignedAltFt: msa, clearedApproach: app.name, clearedRunway: app.runway)
                return GeminiATCResponse(
                    shouldRespond: true, stationName: station, facilityRole: role,
                    spokenText: "\(cs), expect vectors \(app.name) runway \(app.runway) approach, descend and maintain \(msa), altimeter \(String(format: "%.2f", snapshot.weather.altimeterInHg)).",
                    clearanceSegments: ["\(cs), expect vectors \(app.name) runway \(app.runway) approach, descend and maintain \(msa)."],
                    numbersSummary: "Expect \(app.name) runway \(app.runway), maintain \(msa).",
                    maskInTranscript: false, updatedClearance: delta, handoff: nil, readbackAudit: nil,
                    pilotSuggestion: coachMode == .checkride ? nil : "Expect \(app.name) runway \(app.runway), descend and maintain \(msa), \(shortCS)."
                )
            }
        }

        // Default airborne en-route / approach acknowledgement
        let alt = clearance.assignedAltFt ?? snapshot.filedPlan.cruiseAltFt
        return GeminiATCResponse(
            shouldRespond: true, stationName: station, facilityRole: role,
            spokenText: "\(cs), radar contact, maintain \(alt), altimeter \(String(format: "%.2f", snapshot.weather.altimeterInHg)).",
            clearanceSegments: ["\(cs), radar contact, maintain \(alt), altimeter \(String(format: "%.2f", snapshot.weather.altimeterInHg))."],
            numbersSummary: "Maintain \(alt), altimeter \(String(format: "%.2f", snapshot.weather.altimeterInHg)).",
            maskInTranscript: false, updatedClearance: ActiveClearanceDelta(assignedAltFt: alt),
            handoff: nil, readbackAudit: nil,
            pilotSuggestion: coachMode == .checkride ? nil : "Maintain \(alt), \(cs)."
        )
    }

    // MARK: - Geometric PTAC Vectors-to-Final Calculator & Published Approach Lookup

    private static func approachRunway(from cifpName: String) -> String {
        if cifpName.hasPrefix("VIS-RW") { return String(cifpName.dropFirst(6)) }
        let rest = cifpName.dropFirst()
        let digits = rest.prefix(2)
        guard digits.count == 2, digits.allSatisfy(\.isNumber) else { return "" }
        let after = rest.dropFirst(2)
        if let side = after.first, "LCR".contains(side) {
            return String(digits) + String(side)
        }
        return String(digits)
    }

    private static func normalizedRunwayKey(_ rwy: String) -> String {
        let trimmed = rwy.trimmingCharacters(in: .whitespaces).uppercased()
        if trimmed.hasPrefix("RW") { return String(trimmed.dropFirst(2)) }
        return trimmed
    }

    private static func approachPriority(_ cifpName: String, activeRunway: String) -> Int {
        let rwy = normalizedRunwayKey(approachRunway(from: cifpName))
        let target = normalizedRunwayKey(activeRunway)
        let rwyMatch = !rwy.isEmpty && (rwy == target || Int(rwy.prefix(2)) == Int(target.prefix(2)))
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
        activeRunway: String,
        near: GeoPoint,
        navigator: Navigator?
    ) -> [IFRWorldSnapshot.AvailableApproach] {
        guard let db = navigator?.database,
              let apt = db.find(airportIdent, near: near).first(where: { $0.type == "A" }),
              let procs = db.procedures(for: apt) else { return [] }

        let variation = navigator?.variation ?? 0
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
            let msa = faf?.leg?.altitude.map { Int($0.rounded()) }
            let locFreq = legs.first(where: { $0.leg?.localizer != nil })?.leg?.localizer
                .map { String(format: "%.2f", Double($0) / 100.0) }
            return IFRWorldSnapshot.AvailableApproach(
                name: title,
                runway: rwy.isEmpty ? activeRunway : rwy,
                transitions: transitions,
                fafIdent: faf?.ident,
                finalCourseMag: course,
                minSafeAltFt: msa,
                localizerFreqMHz: locFreq
            )
        }
    }

    private func computeApproachVectorHint(
        aircraft: GeoPoint,
        altFt: Int,
        navigator: Navigator?,
        dstIdent: String,
        dstRwy: String
    ) -> IFRWorldSnapshot.ApproachVectorHint? {
        // 1. Prefer the pilot's currently loaded approach in the GTN flight plan
        var fafWaypoint: Waypoint? = navigator?.plan.first(where: { $0.leg?.role == .faf })

        // 2. If no approach is loaded yet, look up the best published approach for the active runway
        //    so ATC can proactively assign & vector the pilot onto a real approach instead of "direct airport"!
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
                    let p1 = Self.approachPriority($0, activeRunway: dstRwy)
                    let p2 = Self.approachPriority($1, activeRunway: dstRwy)
                    return p1 != p2 ? p1 < p2 : $0 < $1
                }
            }()
            if let chosenRaw {
                let legs = procs.legs(.approach, chosenRaw, transition: nil, runway: nil,
                                      database: db, variation: navigator?.variation ?? 0)
                fafWaypoint = legs.first(where: { $0.leg?.role == .faf })
            }
        }

        guard let faf = fafWaypoint, let leg = faf.leg else { return nil }

        let dist = aircraft.distance(to: faf.point)
        let brgToFaf = Self.normalizeHeading(aircraft.bearing(to: faf.point))
        let fac = Self.normalizeHeading(leg.course ?? Double(brgToFaf))
        let isLoc = leg.localizer != nil

        // Compute a clean 30° intercept heading toward the final approach course
        let angleDiff = Self.headingDelta(from: Double(fac), to: Double(brgToFaf))
        let interceptOffset: Double = abs(angleDiff) < 12 ? 0 : (angleDiff > 0 ? -30 : 30)
        let interceptHdg = Self.normalizeHeading(Double(fac) + interceptOffset)

        let msa = Int(leg.altitude ?? Double(max(2500, ((altFt / 500) * 500))))
        let turnWord = Self.headingDelta(from: Double(brgToFaf), to: Double(interceptHdg)) >= 0 ? "right" : "left"
        let courseLabel = isLoc ? "localizer" : "final approach course"
        let ptac = "\(max(3, Int(dist.rounded()))) miles from \(faf.ident), turn \(turnWord) heading \(String(format: "%03d", interceptHdg)), maintain \(msa) until established on the \(courseLabel), cleared \(leg.name) runway \(dstRwy) approach."

        return IFRWorldSnapshot.ApproachVectorHint(
            approachName: leg.name,
            runway: dstRwy,
            fafIdent: faf.ident,
            distToFafNm: (dist * 10).rounded() / 10,
            bearingToFafMag: brgToFaf,
            finalApproachCourseMag: fac,
            interceptHeadingMag: interceptHdg,
            minSafeAltFt: msa,
            isLocalizer: isLoc,
            suggestedPTAC: ptac
        )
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
                name: "\(ident) \(r.displayName)",
                frequencyKhz: r.khz
            )
        }
    }

    private static func matchTunedStation(freqKhz: Int, facilities: [IFRWorldSnapshot.FacilityFreq]) -> String? {
        facilities.first(where: { abs($0.frequencyKhz - freqKhz) < 6 })?.name
    }

    private static func bestRunway(for ident: String, windMag: Int, book: AirportBook) -> String {
        guard let runways = book.entries[ident]?.runways, !runways.isEmpty else { return "20" }
        var bestEnd = "20"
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

    static func normalizeHeading(_ deg: Double) -> Int {
        var h = Int(deg.rounded()) % 360
        if h <= 0 { h += 360 }
        return h
    }

    static func headingDelta(from: Double, to: Double) -> Double {
        var d = (to - from).truncatingRemainder(dividingBy: 360.0)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        return d
    }

    private static func spokenTaxiRoute(from taxiways: [String]) -> String {
        let phonetic: [Character: String] = [
            "A": "Alpha", "B": "Bravo", "C": "Charlie", "D": "Delta", "E": "Echo",
            "F": "Foxtrot", "G": "Golf", "H": "Hotel", "I": "India", "J": "Juliet",
            "K": "Kilo", "L": "Lima", "M": "Mike", "N": "November", "O": "Oscar",
            "P": "Papa", "Q": "Quebec", "R": "Romeo", "S": "Sierra", "T": "Tango",
            "U": "Uniform", "V": "Victor", "W": "Whiskey", "X": "X-Ray", "Y": "Yankee", "Z": "Zulu"
        ]
        let picked = Array(taxiways.prefix(2))
        guard !picked.isEmpty else { return "Alpha" }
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
