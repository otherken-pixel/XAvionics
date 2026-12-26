import XCTest
@testable import XAvionics

@MainActor
final class ATCPhase1Tests: XCTestCase {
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

    private func makeAirportBook() -> AirportBook {
        var book = AirportBook()
        // Towered airport KGSP (runways 04/22)
        book.entries["KGSP"] = AirportBook.Entry(
            name: "Greenville Spartanburg Intl",
            radios: [
                .init(code: "ATIS", khz: 134250, label: "ATIS"),
                .init(code: "GND", khz: 121900, label: "GREER GND"),
                .init(code: "TWR", khz: 120100, label: "GREER TWR"),
                .init(code: "APP", khz: 118800, label: "GREER APP/DEP"),
                .init(code: "UNICOM", khz: 122950, label: "UNICOM")
            ],
            runways: [
                .init(ends: "04/22", lengthFt: 11009, widthFt: 150, surface: "Asphalt", lighted: true)
            ],
            taxiways: ["A", "B", "D"]
        )
        // Untowered airport KUZA (runways 02/20, NO tower, NO ground)
        book.entries["KUZA"] = AirportBook.Entry(
            name: "Rock Hill York Co Bryant Field",
            radios: [
                .init(code: "ATIS", khz: 120775, label: "ASOS"),
                .init(code: "UNICOM", khz: 123050, label: "CTAF/UNICOM"),
                .init(code: "APP", khz: 120050, label: "CHARLOTTE APP/DEP")
            ],
            runways: [
                .init(ends: "02/20", lengthFt: 5510, widthFt: 100, surface: "Asphalt", lighted: true)
            ],
            taxiways: ["A", "E"]
        )
        // Untowered airport KORS
        book.entries["KORS"] = AirportBook.Entry(
            name: "Orcas Island",
            radios: [
                .init(code: "ATIS", khz: 135425, label: "AWOS"),
                .init(code: "UNICOM", khz: 128250, label: "CTAF"),
                .init(code: "APP", khz: 118200, label: "APP")
            ],
            runways: [
                .init(ends: "16/34", lengthFt: 2902, widthFt: 60, surface: "Paved", lighted: true)
            ],
            taxiways: []
        )
        // Towered KGMU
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

    // MARK: - 1.1 Vectors to Final (FAA JO 7110.65BB 5-9-1, 5-9-2, 5-9-4)

    func testVectorsFromBothSidesAt6_10_15NMConvergeAtLegalAngle() {
        let faf = GeoPoint(lat: 35.0, lon: -81.0)
        let facMag = 360.0 // Due north magnetic
        let variation = -8.0 // 8° West -> facTrue = 352°
        let facTrue = normalized(facMag + variation)
        let map = faf.moved(5.0, course: facTrue)

        for alongNm in [6.0, 10.0, 15.0] {
            for side in [-1.0, 1.0] { // -1 = left of course, +1 = right of course
                let offsetNm = min(2.0, alongNm * 0.2)
                let backPt = faf.moved(alongNm, course: normalized(facTrue + 180))
                let perpCourse = normalized(facTrue + (side > 0 ? 90 : -90))
                let aircraft = backPt.moved(offsetNm, course: perpCourse)

                let hint = IFRControllerDirector.computeVectorGeometry(VectorGeometryInput(
                    aircraft: aircraft,
                    aircraftHeadingMag: 360,
                    altFt: 4000,
                    fafPoint: faf,
                    fafIdent: "BARMY",
                    mapPoint: map,
                    finalApproachCourseMag: facMag,
                    variationDegEast: variation,
                    approachTitle: "ILS 36",
                    approachRunway: "36",
                    activeRunway: "36",
                    isLocalizer: true,
                    segmentMinAltFt: 3000,
                    assignedAltFt: 4000,
                    allowCloseGateIntercept: true
                ))

                XCTAssertTrue(hint.canIssueApproachClearance, "Should issue approach clearance at \(alongNm) NM")
                XCTAssertFalse(hint.needsResequence)
                XCTAssertGreaterThan(hint.interceptAngleDeg, 0, "Must converge, never parallel at \(alongNm) NM")
                XCTAssertLessThanOrEqual(hint.interceptAngleDeg, 30, "Must not exceed 30° intercept")

                let deltaFromFAC = IFRControllerDirector.headingDelta(from: facMag, to: Double(hint.interceptHeadingMag))
                if side < 0 {
                    // Left of course needs heading GREATER than FAC (positive delta)
                    XCTAssertGreaterThan(deltaFromFAC, 0, "Left of course at \(alongNm) NM must turn right of FAC (got \(hint.interceptHeadingMag))")
                } else {
                    // Right of course needs heading SMALLER than FAC (negative delta)
                    XCTAssertLessThan(deltaFromFAC, 0, "Right of course at \(alongNm) NM must turn left of FAC (got \(hint.interceptHeadingMag))")
                }
            }
        }
    }

    func testNearCenterlineDoesNotParallel() {
        let faf = GeoPoint(lat: 35.0, lon: -81.0)
        let facMag = 40.0
        let facTrue = facMag
        let map = faf.moved(5.0, course: facTrue)
        // 10 NM out, 0.8 NM left of centerline (~4.6° off — old < 12° deadband paralleled this!)
        let back = faf.moved(10.0, course: normalized(facTrue + 180))
        let aircraft = back.moved(0.8, course: normalized(facTrue - 90))

        let hint = IFRControllerDirector.computeVectorGeometry(VectorGeometryInput(
            aircraft: aircraft,
            aircraftHeadingMag: 40,
            altFt: 3000,
            fafPoint: faf,
            fafIdent: "WAVES",
            mapPoint: map,
            finalApproachCourseMag: facMag,
            variationDegEast: 0,
            approachTitle: "ILS 04",
            approachRunway: "04",
            activeRunway: "04",
            isLocalizer: true,
            segmentMinAltFt: 3000,
            assignedAltFt: 3000,
            allowCloseGateIntercept: true
        ))

        XCTAssertTrue(hint.canIssueApproachClearance)
        XCTAssertGreaterThan(hint.interceptAngleDeg, 0, "Must not parallel when 0.8 NM off course")
        XCTAssertGreaterThan(hint.interceptHeadingMag, 40, "Left of course 040 must get heading > 040")
    }

    func testCloseGateInterceptCappedAt20Degrees() {
        let faf = GeoPoint(lat: 35.0, lon: -81.0)
        let facTrue = 90.0
        let map = faf.moved(5.0, course: facTrue)
        // Gate is 1 NM outside FAF; place aircraft 2.5 NM outside FAF (1.5 NM before gate), 0.4 NM left of course.
        // Any intercept occurs < 2 NM from approach gate -> max angle MUST be <= 20° (TBL 5-9-1).
        let back = faf.moved(2.5, course: 270.0)
        let aircraft = back.moved(0.4, course: 0.0)

        let hint = IFRControllerDirector.computeVectorGeometry(VectorGeometryInput(
            aircraft: aircraft,
            aircraftHeadingMag: 90,
            altFt: 3000,
            fafPoint: faf,
            fafIdent: "FIX01",
            mapPoint: map,
            finalApproachCourseMag: 90.0,
            variationDegEast: 0,
            approachTitle: "ILS 09",
            approachRunway: "09",
            activeRunway: "09",
            isLocalizer: true,
            segmentMinAltFt: 3000,
            assignedAltFt: 3000,
            allowCloseGateIntercept: true
        ))

        XCTAssertTrue(hint.canIssueApproachClearance)
        XCTAssertLessThanOrEqual(hint.interceptAngleDeg, 20, "Joining < 2 NM from approach gate must cap intercept at 20°")
        XCTAssertGreaterThan(hint.interceptHeadingMag, 90)
    }

    func testPastFAFOrImpossibleGateJoinResequencesWithNoApproachClearance() {
        let faf = GeoPoint(lat: 35.0, lon: -81.0)
        let facTrue = 180.0
        let map = faf.moved(5.0, course: facTrue)

        // Case 1: Aircraft 2 NM PAST the FAF (between FAF and airport)
        let pastFaf = faf.moved(2.0, course: 180.0)
        let hintPast = IFRControllerDirector.computeVectorGeometry(VectorGeometryInput(
            aircraft: pastFaf,
            aircraftHeadingMag: 180,
            altFt: 3000,
            fafPoint: faf,
            fafIdent: "FIX02",
            mapPoint: map,
            finalApproachCourseMag: 180.0,
            variationDegEast: 0,
            approachTitle: "ILS 18",
            approachRunway: "18",
            activeRunway: "18",
            isLocalizer: true,
            segmentMinAltFt: 3000,
            assignedAltFt: 3000,
            allowCloseGateIntercept: true
        ))
        XCTAssertFalse(hintPast.canIssueApproachClearance)
        XCTAssertTrue(hintPast.needsResequence)
        XCTAssertFalse(hintPast.suggestedPTAC.lowercased().contains("cleared"))

        // Case 2: 2 NM before FAF but 3 NM off course -> impossible to join outside approach gate at <= 20°
        let tooWide = faf.moved(2.0, course: 0.0).moved(3.0, course: 90.0)
        let hintWide = IFRControllerDirector.computeVectorGeometry(VectorGeometryInput(
            aircraft: tooWide,
            aircraftHeadingMag: 180,
            altFt: 3000,
            fafPoint: faf,
            fafIdent: "FIX02",
            mapPoint: map,
            finalApproachCourseMag: 180.0,
            variationDegEast: 0,
            approachTitle: "ILS 18",
            approachRunway: "18",
            activeRunway: "18",
            isLocalizer: true,
            segmentMinAltFt: 3000,
            assignedAltFt: 3000,
            allowCloseGateIntercept: true
        ))
        XCTAssertFalse(hintWide.canIssueApproachClearance)
        XCTAssertTrue(hintWide.needsResequence)
    }

    func testTurnDirectionUsesAircraftHeadingNotBearingToFix() {
        let faf = GeoPoint(lat: 35.0, lon: -81.0)
        let facTrue = 360.0
        let map = faf.moved(5.0, course: 360.0)
        // Aircraft 10 NM south, 2 NM west (left of course -> needs heading ~030).
        let aircraft = faf.moved(10.0, course: 180.0).moved(2.0, course: 270.0)

        // If aircraft is currently heading 090 (eastbound), turning to 030 is a LEFT turn!
        // (Bearing to FAF is ~011, which would falsely say "right turn" to 030!)
        let hint = IFRControllerDirector.computeVectorGeometry(VectorGeometryInput(
            aircraft: aircraft,
            aircraftHeadingMag: 90,
            altFt: 4000,
            fafPoint: faf,
            fafIdent: "BARMY",
            mapPoint: map,
            finalApproachCourseMag: 360.0,
            variationDegEast: 0,
            approachTitle: "ILS 36",
            approachRunway: "36",
            activeRunway: "36",
            isLocalizer: true,
            segmentMinAltFt: 3000,
            assignedAltFt: 4000,
            allowCloseGateIntercept: true
        ))
        XCTAssertEqual(hint.interceptHeadingMag, 30)
        XCTAssertTrue(hint.suggestedPTAC.contains("turn left heading 030"), "From heading 090 to 030 must be a LEFT turn: \(hint.suggestedPTAC)")
    }

    func testMagneticVariationAppliedConsistently() {
        let faf = GeoPoint(lat: 47.5, lon: -122.3) // Seattle area, +15° East variation
        let variation = 15.0
        let facMag = 340.0
        let facTrue = normalized(facMag + variation) // 355° True
        let map = faf.moved(5.0, course: facTrue)
        // Place aircraft directly on the true FAC 8 NM south of FAF
        let onCourse = faf.moved(8.0, course: normalized(facTrue + 180.0))

        let hint = IFRControllerDirector.computeVectorGeometry(VectorGeometryInput(
            aircraft: onCourse,
            aircraftHeadingMag: 340,
            altFt: 4000,
            fafPoint: faf,
            fafIdent: "SEA01",
            mapPoint: map,
            finalApproachCourseMag: facMag,
            variationDegEast: variation,
            approachTitle: "ILS 34",
            approachRunway: "34",
            activeRunway: "34",
            isLocalizer: true,
            segmentMinAltFt: 3000,
            assignedAltFt: 4000,
            allowCloseGateIntercept: true
        ))

        XCTAssertLessThan(abs(hint.crossTrackNm), 0.1, "On-course aircraft with +15°E variation must have ~0 cross-track")
        XCTAssertEqual(hint.bearingToFafMag, 340, accuracy: 1)
    }

    // MARK: - 1.2 Approach & Runway Matching

    func testApproachRunwayAndSingleSpokenName() {
        XCTAssertEqual(
            IFRControllerDirector.spokenApproachName(approachTitle: "ILS 04", runway: "04"),
            "ILS runway 4 approach"
        )
        XCTAssertEqual(
            IFRControllerDirector.spokenApproachName(approachTitle: "ILS RWY 04", runway: "04"),
            "ILS runway 4 approach"
        )
        XCTAssertFalse(
            IFRControllerDirector.spokenApproachName(approachTitle: "ILS RWY 04", runway: "04").contains("runway 04 runway")
        )

        // Wind favors runway 22 while loaded approach is ILS 04 -> runway MUST stay 04 & emit mismatch warning
        let faf = GeoPoint(lat: 35.0, lon: -81.0)
        let aircraft = faf.moved(8.0, course: 220.0)
        let hint = IFRControllerDirector.computeVectorGeometry(VectorGeometryInput(
            aircraft: aircraft,
            aircraftHeadingMag: 40,
            altFt: 3000,
            fafPoint: faf,
            fafIdent: "WAVES",
            mapPoint: faf.moved(5.0, course: 40.0),
            finalApproachCourseMag: 40.0,
            variationDegEast: 0,
            approachTitle: "ILS 04",
            approachRunway: "04",
            activeRunway: "22",
            isLocalizer: true,
            segmentMinAltFt: 3000,
            assignedAltFt: 3000,
            allowCloseGateIntercept: true
        ))
        XCTAssertEqual(hint.runway, "04", "Runway must come from approach, not wind")
        XCTAssertNotNil(hint.runwayMismatchWarning, "Opposing wind runway must trigger mismatch intentions prompt")
    }

    // MARK: - 1.3 Real Facilities Only & CTAF Silence

    func testNoFabricatedFacilitiesRunwaysOrTaxiways() {
        let director = IFRControllerDirector()
        let link = makeBenchLink()
        link.seedOfflineValues([.latitude: 34.9878, .longitude: -81.0572, .altitude: 700, .groundSpeed: 0, .radioAltitude: 0])
        let flight = FiledIFRFlight(departure: "KZZZ", destination: "KYYY", alternate: "", route: "Direct", cruiseAltitudeFt: 5000)

        director.startSession(flight: flight, book: AirportBook(), link: link, navigator: nil)
        XCTAssertNotEqual(director.clearance.activeFacilityFreqKhz, 121900, "Must never invent 121.900")
        XCTAssertNil(IFRControllerDirector.bestRunway(for: "KZZZ", windMag: 200, book: AirportBook()))
        XCTAssertNil(IFRControllerDirector.spokenTaxiRoute(from: []))

        // Untowered destination FAF handoff must issue 4-2-10 & 4-8-8, NEVER invent 118.300 Tower!
        let book = makeAirportBook()
        let untoweredFlight = FiledIFRFlight(departure: "KGSP", destination: "KUZA", alternate: "", route: "Direct", cruiseAltitudeFt: 5000)
        director.startSession(flight: untoweredFlight, book: book, link: link, navigator: nil)
        let snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "faf_tower_handoff")
        let reply = director.offlineFallbackResponse(snapshot: snap, pilotText: nil, coachMode: .guided)
        XCTAssertFalse(reply.spokenText.contains("118.300"))
        XCTAssertFalse(reply.spokenText.lowercased().contains("tower"))
        XCTAssertTrue(reply.spokenText.lowercased().contains("change to advisory frequency approved"))
        XCTAssertTrue(reply.spokenText.lowercased().contains("cancellation of ifr"))
    }

    func testNoControllerAnswersOnCTAF() async {
        let link = makeBenchLink()
        let nav = Navigator()
        let sim = FlightSimulator()
        let atc = ATCEngine()
        defer { sim.stopLoop(); atc.stopAll() }
        atc.attach(link: link, navigator: nav, simulator: sim)
        atc.book = makeAirportBook()
        atc.hasGeminiAPIKey = false

        let flight = FiledIFRFlight(departure: "KUZA", destination: "KUZA", alternate: "", route: "Direct", cruiseAltitudeFt: 3000)
        atc.filedIFRFlight = flight
        atc.ifrDirector.startSession(flight: flight, book: atc.book, link: link, navigator: nav)
        atc.activeIFRClearance = atc.ifrDirector.clearance

        // Tune KUZA CTAF 123.050 and transmit a self-announce
        link.seedOfflineValues([.latitude: 34.9878, .longitude: -81.0572, .altitude: 700, .groundSpeed: 5, .radioAltitude: 0, .com1Active: 123050, .micSelect: 6])
        await atc.sendFreeFlightTurn(pilotText: "Rock Hill traffic, Skyhawk 224 Sierra Romeo, taxiing runway 20, Rock Hill", triggerReason: "pilot_transmission")

        let atcReplies = atc.transcript.filter { $0.speaker == .atc }
        XCTAssertTrue(atcReplies.isEmpty, "No ATC controller should ever reply on CTAF/UNICOM")
    }

    // MARK: - 1.4 Safe Altitudes

    func testArrivalDoesNotDescendToUnknownOrFafAltitude() {
        let director = IFRControllerDirector()
        let link = makeBenchLink()
        let book = makeAirportBook()
        link.seedOfflineValues([.latitude: 35.1, .longitude: -81.5, .altitude: 7000, .groundSpeed: 120, .radioAltitude: 6000])
        let flight = FiledIFRFlight(departure: "KUZA", destination: "KGSP", alternate: "", route: "Direct", cruiseAltitudeFt: 7000)
        director.startSession(flight: flight, book: book, link: link, navigator: nil)
        director.clearance.assignedAltFt = 7000

        let snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "arrival_approach_handoff")
        let reply = director.offlineFallbackResponse(snapshot: snap, pilotText: nil, coachMode: .guided)
        // With no published segment altitude known, must keep 7000 (never drop to invented 3000)
        XCTAssertFalse(reply.spokenText.contains("3000"), "Must not descend to invented 3000 ft: \(reply.spokenText)")
        XCTAssertTrue(reply.spokenText.contains("7000"), "Must keep current assignment 7000 ft: \(reply.spokenText)")
    }

    // MARK: - 1.5 Two-State Handoffs

    func testHandoffTwoStatesAndReadbackOnOldFreqDoesNotCancelHandoff() async {
        let link = makeBenchLink()
        let nav = Navigator()
        let sim = FlightSimulator()
        let atc = ATCEngine()
        defer { sim.stopLoop(); atc.stopAll() }
        atc.attach(link: link, navigator: nav, simulator: sim)
        atc.book = makeAirportBook()
        atc.hasGeminiAPIKey = false

        let flight = FiledIFRFlight(departure: "KGSP", destination: "KGMU", alternate: "", route: "Direct", cruiseAltitudeFt: 4000)
        atc.filedIFRFlight = flight
        atc.ifrDirector.startSession(flight: flight, book: atc.book, link: link, navigator: nav)
        // Start on Tower 120.100 airborne -> handoff to Greer Departure 118.800
        atc.ifrDirector.clearance.activeFacilityName = "KGSP GREER TWR"
        atc.ifrDirector.clearance.activeFacilityRole = "tower"
        atc.ifrDirector.clearance.activeFacilityFreqKhz = 120100
        atc.activeIFRClearance = atc.ifrDirector.clearance

        link.seedOfflineValues([.latitude: 34.89, .longitude: -82.22, .altitude: 2000, .groundSpeed: 100, .radioAltitude: 1000, .com1Active: 120100, .micSelect: 6])
        await atc.sendFreeFlightTurn(pilotText: nil, triggerReason: "climbout_handoff")

        // State 1: Handoff issued, active freq is STILL old Tower 120.100, pending is Departure 118.800
        XCTAssertEqual(atc.ifrDirector.clearance.handoffState, .issued)
        XCTAssertEqual(atc.ifrDirector.clearance.activeFacilityFreqKhz, 120100)
        XCTAssertEqual(atc.ifrDirector.clearance.pendingHandoff?.frequencyKhz, 118800)

        // Pilot reads back handoff on OLD frequency 120.100 -> must NOT cancel pending handoff!
        await atc.sendFreeFlightTurn(pilotText: "Over to Greer Departure one one eight point eight, 4 Sierra Romeo", triggerReason: "pilot_transmission")
        XCTAssertEqual(atc.ifrDirector.clearance.handoffState, .issued, "Readback on old frequency must not cancel handoff")
        XCTAssertEqual(atc.ifrDirector.clearance.pendingHandoff?.frequencyKhz, 118800)

        // State 2: Pilot tunes NEW frequency 118.800 and checks in -> handoff completes!
        link.seedOfflineValues([.latitude: 34.89, .longitude: -82.22, .altitude: 2500, .groundSpeed: 100, .radioAltitude: 1500, .com1Active: 118800, .micSelect: 6])
        await atc.sendFreeFlightTurn(pilotText: "Greer Departure, Skyhawk 224 Sierra Romeo, climbing through 2500 for 4000", triggerReason: "pilot_transmission")
        XCTAssertEqual(atc.ifrDirector.clearance.handoffState, .complete)
        XCTAssertNil(atc.ifrDirector.clearance.pendingHandoff)
        XCTAssertEqual(atc.ifrDirector.clearance.activeFacilityFreqKhz, 118800)
    }

    // MARK: - 1.6 Readback Grading

    func testReadbackNumberParsingTypesSidesSwapsAndPrepositions() {
        // Compound spoken numbers: "one thousand five hundred" = 1500, "one zero thousand" = 10000
        let altEval = ATCEngine.evaluateTypedReadback(
            spoken: "Climb and maintain one thousand five hundred, expect one zero thousand",
            expected: [.altitude(1500), .expectAltitude(10000)]
        )
        XCTAssertTrue(altEval.missed.isEmpty, "Missed: \(altEval.missed)")

        // Type isolation: "heading 120" must NOT satisfy runway 20
        let hdgVsRwy = ATCEngine.evaluateReadback(
            spoken: "Turn right heading one two zero",
            requiredKeywords: ["20"]
        )
        XCTAssertEqual(hdgVsRwy.missed, ["20"], "Heading 120 must never satisfy runway 20")

        // Runway side: 18L is NOT 18R; "runway four" satisfies "04"
        let sideMismatch = ATCEngine.evaluateTypedReadback(
            spoken: "Cleared to land runway one eight left",
            expected: [.runway("18R")]
        )
        XCTAssertEqual(sideMismatch.missed, [.runway("18R")])

        let rwyFour = ATCEngine.evaluateTypedReadback(
            spoken: "Cleared to land runway four",
            expected: [.runway("04")]
        )
        XCTAssertTrue(rwyFour.missed.isEmpty)

        // Swapped assigned & expected altitudes MUST fail
        let swapped = ATCEngine.evaluateTypedReadback(
            spoken: "Climb and maintain six thousand, expect three thousand",
            expected: [.altitude(3000), .expectAltitude(6000)]
        )
        XCTAssertEqual(swapped.missed.count, 2, "Swapped assigned/expected altitudes must be caught")

        // "to" and "for" outside numbers must NOT become digits 2 or 4
        let parsed = ATCEngine.parseAviationReadback("Cleared to land for runway four, climbing to five thousand")
        XCTAssertEqual(parsed.runways, ["04"])
        XCTAssertEqual(parsed.assignedAltitudes, [5000])
        XCTAssertTrue(parsed.headings.isEmpty)
        XCTAssertTrue(parsed.squawks.isEmpty)
    }

    func testOfflineReadbackGradingAndNotGradedWhenEmpty() async {
        let link = makeBenchLink()
        let nav = Navigator()
        let sim = FlightSimulator()
        let atc = ATCEngine()
        defer { sim.stopLoop(); atc.stopAll() }
        atc.attach(link: link, navigator: nav, simulator: sim)
        atc.book = makeAirportBook()
        atc.hasGeminiAPIKey = false

        let flight = FiledIFRFlight(departure: "KGSP", destination: "KGMU", alternate: "", route: "Direct", cruiseAltitudeFt: 5000)
        atc.filedIFRFlight = flight
        atc.ifrDirector.startSession(flight: flight, book: atc.book, link: link, navigator: nav)
        atc.activeIFRClearance = atc.ifrDirector.clearance

        // End flight with ZERO readbacks evaluated -> must be nil ("Not graded"), NEVER 100%!
        atc.endFreeFlightIFR()
        let emptyReport = try! XCTUnwrap(atc.debriefReports.first)
        XCTAssertNil(emptyReport.readbackScorePct, "Ungraded flight must never award 100%")
        XCTAssertTrue(emptyReport.highlights.contains { $0.contains("Not graded") })

        // Now run an offline clearance + readback and confirm offline grading works!
        atc.filedIFRFlight = flight
        atc.ifrDirector.startSession(flight: flight, book: atc.book, link: link, navigator: nav)
        atc.activeIFRClearance = atc.ifrDirector.clearance
        link.seedOfflineValues([.latitude: 34.89, .longitude: -82.22, .altitude: 960, .groundSpeed: 0, .radioAltitude: 0, .com1Active: 121900, .micSelect: 6])

        await atc.sendFreeFlightTurn(pilotText: "Greer Ground, Skyhawk 224 Sierra Romeo, ready to copy IFR clearance to KGMU", triggerReason: "pilot_transmission")
        let sqk = atc.ifrDirector.clearance.assignedSquawk ?? 4512
        let initAlt = atc.ifrDirector.clearance.assignedAltFt ?? 3000
        await atc.sendFreeFlightTurn(pilotText: "Cleared to KGMU, climb and maintain \(initAlt), expect 5000, squawk \(String(format: "%04d", sqk))", triggerReason: "pilot_transmission")
        XCTAssertGreaterThan(atc.ifrDirector.readbacksEvaluated, 0, "Offline AI flight must grade pilot readbacks")
    }

    // MARK: - 1.7 Offline Controller Replies

    func testOfflineControllerHandlesAllRequiredRequestsAndSafetyGuards() {
        let director = IFRControllerDirector()
        let link = makeBenchLink()
        let book = makeAirportBook()
        let flight = FiledIFRFlight(departure: "KGSP", destination: "KGMU", alternate: "", route: "Direct", cruiseAltitudeFt: 5000)
        link.seedOfflineValues([.latitude: 34.85, .longitude: -82.35, .altitude: 3000, .groundSpeed: 100, .radioAltitude: 2000, .com1Active: 119900, .micSelect: 6])
        director.startSession(flight: flight, book: book, link: link, navigator: nil)
        director.clearance.activeFacilityName = "KGMU TWR"
        director.clearance.activeFacilityRole = "tower"
        director.clearance.activeFacilityFreqKhz = 119900
        let snapAir = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")

        // Every required 1.7 phrase
        let mayday = director.offlineFallbackResponse(snapshot: snapAir, pilotText: "Mayday mayday mayday engine failure", coachMode: .guided)
        XCTAssertTrue(mayday.spokenText.lowercased().contains("mayday"))
        XCTAssertFalse(mayday.spokenText.lowercased().contains("all runways clear"))

        let pan = director.offlineFallbackResponse(snapshot: snapAir, pilotText: "Pan-Pan Pan-Pan low oil pressure", coachMode: .guided)
        XCTAssertTrue(pan.spokenText.lowercased().contains("pan-pan"))

        let unable = director.offlineFallbackResponse(snapshot: snapAir, pilotText: "Unable", coachMode: .guided)
        XCTAssertTrue(unable.spokenText.lowercased().contains("unable"))
        XCTAssertFalse(unable.spokenText.lowercased().contains("cleared to land"))

        let sayAgain = director.offlineFallbackResponse(snapshot: snapAir, pilotText: "Say again", coachMode: .guided)
        XCTAssertFalse(sayAgain.spokenText.lowercased().contains("radar contact"))

        let goAround = director.offlineFallbackResponse(snapshot: snapAir, pilotText: "Going around", coachMode: .guided)
        XCTAssertTrue(goAround.spokenText.lowercased().contains("going around"))
        XCTAssertNotEqual(goAround.updatedClearance?.isClearedToLand, true)

        let cancelIFR = director.offlineFallbackResponse(snapshot: snapAir, pilotText: "Cancel IFR", coachMode: .guided)
        XCTAssertTrue(cancelIFR.spokenText.lowercased().contains("cancel"))

        let wxDev = director.offlineFallbackResponse(snapshot: snapAir, pilotText: "Request 15 degrees right for weather deviation", coachMode: .guided)
        XCTAssertTrue(wxDev.spokenText.lowercased().contains("deviation"))

        let altReport = director.offlineFallbackResponse(snapshot: snapAir, pilotText: "Level five thousand", coachMode: .guided)
        XCTAssertTrue(altReport.spokenText.lowercased().contains("altimeter"))

        let touchGo = director.offlineFallbackResponse(snapshot: snapAir, pilotText: "Request touch and go", coachMode: .guided)
        XCTAssertTrue(touchGo.spokenText.lowercased().contains("touch-and-go"))

        let stopGo = director.offlineFallbackResponse(snapshot: snapAir, pilotText: "Request stop and go", coachMode: .guided)
        XCTAssertTrue(stopGo.spokenText.lowercased().contains("stop-and-go"))

        let option = director.offlineFallbackResponse(snapshot: snapAir, pilotText: "Request the option", coachMode: .guided)
        XCTAssertTrue(option.spokenText.lowercased().contains("for the option"))

        // Unknown request on Tower airborne MUST NOT clear to land or say "radar contact, maintain"!
        let unknown = director.offlineFallbackResponse(snapshot: snapAir, pilotText: "blah blah garbled static", coachMode: .guided)
        XCTAssertTrue(unknown.spokenText.lowercased().contains("say again") || unknown.spokenText.lowercased().contains("say request"))
        XCTAssertFalse(unknown.spokenText.lowercased().contains("cleared to land"))
        XCTAssertFalse(unknown.spokenText.lowercased().contains("radar contact"))

        // On ground at Tower: unknown request MUST NOT clear for takeoff; request taxi back gives taxi!
        link.seedOfflineValues([.latitude: 34.85, .longitude: -82.35, .altitude: 1000, .groundSpeed: 0, .radioAltitude: 0, .com1Active: 119900, .micSelect: 6])
        let snapGnd = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")

        let gndUnknown = director.offlineFallbackResponse(snapshot: snapGnd, pilotText: "checking something", coachMode: .guided)
        XCTAssertFalse(gndUnknown.spokenText.lowercased().contains("cleared for takeoff"))

        let taxiBack = director.offlineFallbackResponse(snapshot: snapGnd, pilotText: "Request taxi back to the runway", coachMode: .guided)
        XCTAssertTrue(taxiBack.spokenText.lowercased().contains("taxi"))

        // Ground VFR flight following must NEVER say "ident" while on the ground
        let gndFF = director.offlineFallbackResponse(snapshot: snapGnd, pilotText: "Request VFR flight following to KCLT", coachMode: .guided)
        XCTAssertFalse(gndFF.spokenText.lowercased().contains("ident"))
    }

    // MARK: - 1.8 Scenario Corrections & 1.9 Live 1 Experimental Label

    func testScenariosFollowFAA711065BBAndLive1IsExperimental() {
        // 1.9 Live 1 Experimental label
        XCTAssertTrue(GeminiATCPipelineMode.liveRealtime.rawValue.contains("Experimental"))
        XCTAssertTrue(GeminiATCPipelineMode.liveRealtime.shortLabel.contains("Experimental"))

        let atc = ATCEngine()
        atc.book = makeAirportBook()

        // 1.8 VFR cruising altitudes (14 CFR 91.159) + IFR #15 (14 CFR 91.179)
        let s15 = FlightScenario.all.first { $0.number == 15 }!
        XCTAssertEqual(Int(s15.cruiseAltitudeFt) % 2000, 1000, "Scenario 15 eastbound IFR KSQL->KMRY must be odd thousand")
        let s19 = FlightScenario.all.first { $0.number == 19 }!
        XCTAssertEqual(Int(s19.cruiseAltitudeFt) % 2000, 500, "Scenario 19 westbound VFR KSDL->KSEZ must be even+500 (8500)")
        let s22 = FlightScenario.all.first { $0.number == 22 }!
        XCTAssertEqual(Int(s22.cruiseAltitudeFt) % 2000, 1500, "Scenario 22 eastbound VFR KUZA->KJQF must be odd+500 (5500)")

        // VFR arrivals: NEVER "cleared visual approach", and "Contact Tower" includes frequency
        for s in FlightScenario.all where !s.isIFR {
            let steps = atc.buildSteps(for: s)
            for step in steps {
                XCTAssertFalse(step.atcResponse.lowercased().contains("cleared visual approach"), "VFR scenario #\(s.number) must not issue visual approach")
                if step.atcResponse.lowercased().contains("contact") && step.atcResponse.lowercased().contains("tower") {
                    XCTAssertTrue(step.atcResponse.contains("."), "Contact Tower in #\(s.number) must include frequency: \(step.atcResponse)")
                }
            }
        }

        // Hold scenario (#10): includes cardinal direction from fix & UTC EFC time
        let s10 = FlightScenario.all.first { $0.number == 10 }!
        let holdStep = atc.buildSteps(for: s10).first { $0.id == "enroute-hold" }!
        XCTAssertTrue(holdStep.atcResponse.lowercased().contains("southwest of spa"), "Hold must include direction from fix: \(holdStep.atcResponse)")
        XCTAssertTrue(holdStep.atcResponse.contains("Zulu"), "Hold EFC must be a clock time: \(holdStep.atcResponse)")
        XCTAssertFalse(holdStep.atcResponse.lowercased().contains("in 10 minutes"))

        // Engine failure (#22): no "all runways clear"
        let maydayStep = atc.buildSteps(for: s22).first { $0.id == "enroute-mayday" }!
        XCTAssertFalse(maydayStep.atcResponse.lowercased().contains("all runways clear"))

        // Untowered IFR arrivals (#9 KUZA, #12 KORS): include IFR cancellation & advisory frequency, NO "Contact Tower"
        for num in [9, 12] {
            let s = FlightScenario.all.first { $0.number == num }!
            let steps = atc.buildSteps(for: s)
            let appStep = steps.first { $0.id == "approach" }!
            XCTAssertFalse(appStep.atcResponse.lowercased().contains("contact tower"), "Untowered IFR #\(num) must not say Contact Tower")
            XCTAssertTrue(appStep.atcResponse.lowercased().contains("change to advisory frequency approved"))
            XCTAssertTrue(appStep.atcResponse.lowercased().contains("cancellation of ifr"))
            XCTAssertTrue(steps.contains { $0.id == "cancel-ifr" }, "Untowered IFR #\(num) must include IFR cancellation step")
        }
    }
}
