import XCTest
@testable import XAvionics

@MainActor
final class ATCPhase2Tests: XCTestCase {
    private var links: [XPlaneLink] = []

    override func tearDown() {
        for l in links { l.stop() }
        links.removeAll()
        super.tearDown()
    }

    private func makeBenchLink() -> XPlaneLink {
        let link = XPlaneLink()
        links.append(link)
        link.onBenchStateChange = { _ in }
        UserDefaults.standard.set(true, forKey: "bench")
        link.start(host: "")
        UserDefaults.standard.removeObject(forKey: "bench")
        return link
    }

    private func makeBook() -> AirportBook {
        var book = AirportBook()
        book.entries["KGSP"] = AirportBook.Entry(
            name: "Greenville Spartanburg Intl",
            radios: [
                .init(code: "ATIS", khz: 134250, label: "ATIS"),
                .init(code: "GND", khz: 121900, label: "GREER GND"),
                .init(code: "TWR", khz: 120100, label: "GREER TWR"),
                .init(code: "APP", khz: 118800, label: "GREER APP/DEP")
            ],
            runways: [
                .init(ends: "04/22", lengthFt: 11009, widthFt: 150, surface: "Asphalt", lighted: true)
            ],
            taxiways: ["A", "B", "D"]
        )
        book.entries["KGMU"] = AirportBook.Entry(
            name: "Greenville Downtown",
            radios: [
                .init(code: "ATIS", khz: 127075, label: "ATIS"),
                .init(code: "GND", khz: 121700, label: "GND"),
                .init(code: "TWR", khz: 119900, label: "TWR"),
                .init(code: "APP", khz: 118800, label: "GREER APP")
            ],
            runways: [
                .init(ends: "01/19", lengthFt: 5393, widthFt: 100, surface: "Asphalt", lighted: true)
            ],
            taxiways: ["A", "C"]
        )
        return book
    }

    // MARK: - 2.1 Unified ClearanceState & Clearing Semantics

    func testClearanceStateCanClearOldInstructions() {
        let director = IFRControllerDirector()
        director.applyClearanceDelta(ActiveClearanceDelta(
            flightRules: .ifr,
            assignedAltFt: 6000,
            altitudeRestriction: .atOrAbove,
            assignedHdgMag: 270,
            assignedSpeedKt: 180,
            clearedApproach: "ILS 04",
            clearedRunway: "04",
            holdInstruction: "Hold southwest of SPA",
            radarContact: true,
            airspacePermission: .clearedClassBravo,
            isClearedToLand: true
        ))
        XCTAssertEqual(director.clearance.assignedHdgMag, 270)
        XCTAssertEqual(director.clearance.lateralMode, .heading)
        XCTAssertEqual(director.clearance.assignedSpeedKt, 180)
        XCTAssertEqual(director.clearance.clearedApproach, "ILS 04")
        XCTAssertEqual(director.clearance.holdInstruction, "Hold southwest of SPA")

        // "Resume own navigation" clears heading; explicit clear flags clear speed, approach, hold, altitude restriction
        director.applyClearanceDelta(ActiveClearanceDelta(
            resumeOwnNavigation: true,
            clearSpeed: true,
            clearApproach: true,
            clearHold: true,
            clearAltitudeRestriction: true
        ))
        XCTAssertNil(director.clearance.assignedHdgMag, "Resume own navigation must clear assigned heading")
        XCTAssertEqual(director.clearance.lateralMode, .ownNavigation)
        XCTAssertNil(director.clearance.assignedSpeedKt)
        XCTAssertNil(director.clearance.clearedApproach)
        XCTAssertFalse(director.clearance.isClearedToLand)
        XCTAssertNil(director.clearance.holdInstruction)
        XCTAssertNil(director.clearance.altitudeRestriction)
    }

    // MARK: - 2.4 Safe Altitude / MVA Estimator (14 CFR Part 95)

    func testSafeAltitudeEstimatorNonMountainousMountainousAndMissingTerrain() {
        // 1. Non-mountainous (central SC / Piedmont, 650 ft flat terrain) -> +1,000 ft = 1,700 ft
        let flatPt = GeoPoint(lat: 34.0, lon: -81.0)
        let flatEst = SafeAltitudeEstimator.estimate(
            at: flatPt, headingTrue: 90, obstacles: .empty,
            elevationFtProvider: { _ in 650.0 }
        )
        XCTAssertTrue(flatEst.terrainDataAvailable)
        XCTAssertFalse(flatEst.isMountainous)
        XCTAssertEqual(flatEst.requiredClearanceFt, 1000)
        XCTAssertEqual(flatEst.estimatedMvaFt, 1700)
        XCTAssertTrue(flatEst.label.contains("Estimated"))

        // 2. Designated Mountainous Area (Colorado Rockies near KEGE, 9,200 ft terrain) -> +2,000 ft = 11,200 ft
        let rockiesPt = GeoPoint(lat: 39.64, lon: -106.92)
        let mtnEst = SafeAltitudeEstimator.estimate(
            at: rockiesPt, headingTrue: 250, obstacles: .empty,
            elevationFtProvider: { _ in 9200.0 }
        )
        XCTAssertTrue(mtnEst.terrainDataAvailable)
        XCTAssertTrue(mtnEst.isMountainous)
        XCTAssertEqual(mtnEst.requiredClearanceFt, 2000)
        XCTAssertEqual(mtnEst.estimatedMvaFt, 11200)

        // 3. Eastern US Appalachian designated mountainous area (Asheville, NC)
        XCTAssertTrue(SafeAltitudeEstimator.isDesignatedMountainous(GeoPoint(lat: 35.43, lon: -82.54)))

        // 4. Partial / missing terrain tile -> estimatedMvaFt MUST be nil (never under-report!)
        var calls = 0
        let missingEst = SafeAltitudeEstimator.estimate(
            at: flatPt, headingTrue: 90, obstacles: .empty,
            elevationFtProvider: { _ in
                calls += 1
                return calls == 3 ? nil : 650.0
            }
        )
        XCTAssertFalse(missingEst.terrainDataAvailable)
        XCTAssertNil(missingEst.estimatedMvaFt)
    }

    // MARK: - 2.2 Allowed Actions & 2.3 Reply Checker

    func testReplyValidatorRejectsBadFrequencyBelowTerrainWrongRunwayAndBadCallsign() {
        let director = IFRControllerDirector()
        let link = makeBenchLink()
        let book = makeBook()
        director.terrainElevationFtProvider = { _ in 3500.0 } // Non-mtn -> MVA 4,500 ft
        director.obstacleDatabaseOverride = .empty
        link.seedOfflineValues([.latitude: 34.89, .longitude: -82.22, .altitude: 5500, .groundSpeed: 110, .radioAltitude: 2000, .com1Active: 118800, .micSelect: 6])

        let flight = FiledIFRFlight(departure: "KGSP", destination: "KGMU", alternate: "", route: "Direct", cruiseAltitudeFt: 6000)
        director.startSession(flight: flight, book: book, link: link, navigator: nil)
        director.clearance.activeFacilityName = "KGSP GREER APP/DEP"
        director.clearance.activeFacilityRole = "approach"
        director.clearance.activeFacilityFreqKhz = 118800
        director.clearance.assignedAltFt = 6000

        let snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")
        XCTAssertFalse(snap.allowedActions.isEmpty)
        let cs = snap.shortCallsign

        // 1. Deliberately bad: wrong/invented frequency 129.950
        let badFreq = GeminiATCResponse(
            shouldRespond: true, stationName: "Greer Approach", facilityRole: "approach",
            spokenText: "\(cs), contact Center on 129.950.",
            clearanceSegments: ["\(cs), contact Center on 129.950."],
            numbersSummary: nil, maskInTranscript: false, updatedClearance: nil,
            handoff: FacilityHandoff(stationName: "Fake Center", frequencyKhz: 129950, facilityRole: "center"),
            readbackAudit: nil, pilotSuggestion: nil
        )
        let freqRes = ATCReplyValidator.validate(response: badFreq, snapshot: snap)
        XCTAssertFalse(freqRes.isValid, "Invented frequency 129.950 must be rejected")

        // 2. Deliberately bad: altitude below terrain MVA (2500 ft < MVA 4500 ft)
        let badAlt = GeminiATCResponse(
            shouldRespond: true, stationName: "Greer Approach", facilityRole: "approach",
            spokenText: "\(cs), descend and maintain 2500.",
            clearanceSegments: ["\(cs), descend and maintain 2500."],
            numbersSummary: nil, maskInTranscript: false,
            updatedClearance: ActiveClearanceDelta(assignedAltFt: 2500),
            handoff: nil, readbackAudit: nil, pilotSuggestion: nil
        )
        let altRes = ATCReplyValidator.validate(response: badAlt, snapshot: snap)
        XCTAssertFalse(altRes.isValid, "Altitude below terrain MVA must be rejected")

        // 3. Deliberately bad: wrong/invented runway 27 (KGSP is 04/22, KGMU is 01/19)
        let badRwy = GeminiATCResponse(
            shouldRespond: true, stationName: "Greer Approach", facilityRole: "approach",
            spokenText: "\(cs), expect runway 27.",
            clearanceSegments: ["\(cs), expect runway 27."],
            numbersSummary: nil, maskInTranscript: false,
            updatedClearance: ActiveClearanceDelta(clearedRunway: "27"),
            handoff: nil, readbackAudit: nil, pilotSuggestion: nil
        )
        let rwyRes = ATCReplyValidator.validate(response: badRwy, snapshot: snap)
        XCTAssertFalse(rwyRes.isValid, "Non-existent runway 27 must be rejected")

        // 4. Deliberately bad: Approach issuing landing clearance (only Tower may clear to land!)
        let badLanding = GeminiATCResponse(
            shouldRespond: true, stationName: "Greer Approach", facilityRole: "approach",
            spokenText: "\(cs), runway 19, cleared to land.",
            clearanceSegments: ["\(cs), runway 19, cleared to land."],
            numbersSummary: nil, maskInTranscript: false,
            updatedClearance: ActiveClearanceDelta(clearedRunway: "19", isClearedToLand: true),
            handoff: nil, readbackAudit: nil, pilotSuggestion: nil
        )
        let landRes = ATCReplyValidator.validate(response: badLanding, snapshot: snap)
        XCTAssertFalse(landRes.isValid, "Approach must never issue a landing clearance")

        // 5. Deliberately bad: spoken text contradicts structured clearance
        let mismatch = GeminiATCResponse(
            shouldRespond: true, stationName: "Greer Approach", facilityRole: "approach",
            spokenText: "\(cs), descend and maintain 5000.",
            clearanceSegments: ["\(cs), descend and maintain 5000."],
            numbersSummary: nil, maskInTranscript: false,
            updatedClearance: ActiveClearanceDelta(assignedAltFt: 6000),
            handoff: nil, readbackAudit: nil, pilotSuggestion: nil
        )
        XCTAssertFalse(ATCReplyValidator.validate(response: mismatch, snapshot: snap).isValid)

        // 6. Deliberately bad: wrong callsign
        let badCS = GeminiATCResponse(
            shouldRespond: true, stationName: "Greer Approach", facilityRole: "approach",
            spokenText: "Delta 1234, maintain 6000.",
            clearanceSegments: ["Delta 1234, maintain 6000."],
            numbersSummary: nil, maskInTranscript: false,
            updatedClearance: ActiveClearanceDelta(assignedAltFt: 6000),
            handoff: nil, readbackAudit: nil, pilotSuggestion: nil
        )
        XCTAssertFalse(ATCReplyValidator.validate(response: badCS, snapshot: snap).isValid)

        // 7. Valid reply passes cleanly
        let good = GeminiATCResponse(
            shouldRespond: true, stationName: "Greer Approach", facilityRole: "approach",
            spokenText: "\(cs), maintain 5000, contact KGMU TWR on 119.900.",
            clearanceSegments: ["\(cs), maintain 5000, contact KGMU TWR on 119.900."],
            numbersSummary: nil, maskInTranscript: false,
            updatedClearance: ActiveClearanceDelta(assignedAltFt: 5000),
            handoff: FacilityHandoff(stationName: "KGMU TWR", frequencyKhz: 119900, facilityRole: "tower"),
            readbackAudit: nil, pilotSuggestion: nil
        )
        let goodRes = ATCReplyValidator.validate(response: good, snapshot: snap)
        XCTAssertTrue(goodRes.isValid, "Valid reply should pass, got: \(goodRes.reasons)")
    }

    func testBadRepliesRetryOnceLogRejectionsAndFallBackToOffline() async {
        let link = makeBenchLink()
        let nav = Navigator()
        let sim = FlightSimulator()
        let atc = ATCEngine()
        defer { sim.stopLoop(); atc.stopAll() }
        atc.attach(link: link, navigator: nav, simulator: sim)
        atc.book = makeBook()
        atc.ifrDirector.terrainElevationFtProvider = { _ in 3500.0 } // MVA 4,500
        atc.ifrDirector.obstacleDatabaseOverride = .empty

        let flight = FiledIFRFlight(departure: "KGSP", destination: "KGMU", alternate: "", route: "Direct", cruiseAltitudeFt: 6000)
        atc.filedIFRFlight = flight
        link.seedOfflineValues([.latitude: 34.89, .longitude: -82.22, .altitude: 5500, .groundSpeed: 110, .radioAltitude: 2000, .com1Active: 118800, .micSelect: 6])
        atc.ifrDirector.startSession(flight: flight, book: atc.book, link: link, navigator: nav)
        atc.ifrDirector.clearance.assignedAltFt = 6000
        atc.activeIFRClearance = atc.ifrDirector.clearance

        let snap = atc.ifrDirector.buildSnapshot(callsign: atc.tailNumber, link: link, navigator: nav, book: atc.book, triggerReason: "pilot_transmission")
        var attempts = 0
        var receivedRejectionFeedback: String? = nil

        let finalReply = await atc.resolveValidatedControllerTurn(
            snapshot: snap,
            pilotText: "Level six thousand",
            session: atc.aiSession
        ) { _, _, rejectionReason in
            attempts += 1
            if attempts == 2 { receivedRejectionFeedback = rejectionReason }
            // Both attempts deliberately return unsafe / invalid replies!
            let bad = GeminiATCResponse(
                shouldRespond: true, stationName: "Greer Approach", facilityRole: "approach",
                spokenText: "\(snap.shortCallsign), descend and maintain 2000, contact 129.950.",
                clearanceSegments: ["\(snap.shortCallsign), descend and maintain 2000."],
                numbersSummary: nil, maskInTranscript: false,
                updatedClearance: ActiveClearanceDelta(assignedAltFt: 2000),
                handoff: FacilityHandoff(stationName: "Fake", frequencyKhz: 129950, facilityRole: "center"),
                readbackAudit: nil, pilotSuggestion: nil
            )
            return (bad, "mock-id-\(attempts)")
        }

        XCTAssertEqual(attempts, 2, "Validator must retry exactly once before falling back")
        XCTAssertNotNil(receivedRejectionFeedback, "Retry must include the rejection reason")
        XCTAssertEqual(atc.ifrDirector.rejectedReplyLog.count, 2, "Every rejection must be logged")
        XCTAssertTrue(atc.aiUsingOfflineFallback, "Double failure must fall back to offline wording")
        XCTAssertFalse(finalReply.spokenText.contains("2000"), "Unsafe altitude must never reach pilot")
        XCTAssertFalse(finalReply.spokenText.contains("129.950"), "Invented frequency must never reach pilot")
    }

    // MARK: - Phase 2 Acceptance: Online vs Offline Clearance State Parity

    func testScriptedFlightProducesIdenticalClearanceStateOnlineAndOffline() async {
        func runScriptedFlight(online: Bool) async -> ClearanceState {
            let link = makeBenchLink()
            let nav = Navigator()
            let sim = FlightSimulator()
            let atc = ATCEngine()
            defer { sim.stopLoop(); atc.stopAll() }
            atc.attach(link: link, navigator: nav, simulator: sim)
            atc.book = makeBook()
            atc.ifrDirector.terrainElevationFtProvider = { _ in 900.0 }
            atc.ifrDirector.obstacleDatabaseOverride = .empty

            let flight = FiledIFRFlight(departure: "KGSP", destination: "KGMU", alternate: "", route: "Direct", cruiseAltitudeFt: 5000)
            atc.filedIFRFlight = flight
            link.seedOfflineValues([.latitude: 34.895, .longitude: -82.219, .altitude: 964, .groundSpeed: 0, .radioAltitude: 0, .com1Active: 121900, .micSelect: 6])
            atc.ifrDirector.startSession(flight: flight, book: atc.book, link: link, navigator: nav)
            atc.ifrDirector.clearance.assignedSquawk = 4512
            atc.activeIFRClearance = atc.ifrDirector.clearance

            let turns: [(freq: Int, gs: Double, agl: Double, alt: Double, text: String)] = [
                (121900, 0, 0, 964, "Greer Ground, ready to copy IFR clearance to KGMU"),
                (121900, 0, 0, 964, "Cleared to KGMU, maintain 3000, expect 5000, squawk 4512"),
                (121900, 5, 0, 964, "Greer Ground, ready to taxi"),
                (120100, 0, 0, 964, "Greer Tower, holding short runway 4, ready for departure")
            ]

            for step in turns {
                link.seedOfflineValues([
                    .latitude: 34.895, .longitude: -82.219, .altitude: step.alt,
                    .groundSpeed: step.gs, .radioAltitude: step.agl,
                    .com1Active: Double(step.freq), .micSelect: 6, .windFrom: 40, .windSpeed: 8
                ])
                let snap = atc.ifrDirector.buildSnapshot(callsign: atc.tailNumber, link: link, navigator: nav, book: atc.book, triggerReason: "pilot_transmission")
                _ = atc.gateFrequencyForPilotTransmission(snapshot: snap, pilotText: step.text)
                let res: GeminiATCResponse
                if online {
                    // Simulated online Gemini picking from the app's allowedActions / deterministic values
                    res = await atc.resolveValidatedControllerTurn(snapshot: snap, pilotText: step.text, session: atc.aiSession) { s, t, _ in
                        (atc.ifrDirector.offlineFallbackResponse(snapshot: s, pilotText: t, coachMode: .guided), "id")
                    }
                } else {
                    res = atc.ifrDirector.offlineFallbackResponse(snapshot: snap, pilotText: step.text, coachMode: .guided)
                }
                atc.ifrDirector.apply(res)
                atc.activeIFRClearance = atc.ifrDirector.clearance
            }
            return atc.ifrDirector.clearance
        }

        let offlineState = await runScriptedFlight(online: false)
        let onlineState = await runScriptedFlight(online: true)
        XCTAssertEqual(onlineState, offlineState, "Same scripted flight must produce identical ClearanceState online and offline")
        XCTAssertEqual(offlineState.assignedAltFt, 3000)
        XCTAssertEqual(offlineState.expectAltFt, 5000)
        XCTAssertEqual(offlineState.assignedSquawk, 4512)
        XCTAssertTrue(offlineState.isReleasedForTakeoff)
        XCTAssertEqual(offlineState.activeFacilityRole, "tower")
    }
}
