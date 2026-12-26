import XCTest
@testable import XAvionics

@MainActor
final class ATCPhase4Tests: XCTestCase {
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
                .init(code: "GND", khz: 121900, label: "Greer Ground"),
                .init(code: "TWR", khz: 120100, label: "Greer Tower"),
                .init(code: "APP", khz: 118800, label: "Greer Approach")
            ],
            runways: [.init(ends: "04/22", lengthFt: 11009, widthFt: 150, surface: "Asphalt", lighted: true)],
            taxiways: ["A", "B", "D"]
        )
        book.entries["KGMU"] = AirportBook.Entry(
            name: "Greenville Downtown",
            radios: [
                .init(code: "ATIS", khz: 127075, label: "ATIS"),
                .init(code: "GND", khz: 121700, label: "Greenville Ground"),
                .init(code: "TWR", khz: 119900, label: "Greenville Tower"),
                .init(code: "APP", khz: 118800, label: "Greer Approach")
            ],
            runways: [.init(ends: "01/19", lengthFt: 5393, widthFt: 100, surface: "Asphalt", lighted: true)],
            taxiways: ["A", "C"]
        )
        book.entries["KUZA"] = AirportBook.Entry(
            name: "Rock Hill York Co Bryant Field",
            radios: [
                .init(code: "ATIS", khz: 120775, label: "ASOS"),
                .init(code: "UNICOM", khz: 123050, label: "CTAF"),
                .init(code: "APP", khz: 120050, label: "Charlotte Approach")
            ],
            runways: [.init(ends: "02/20", lengthFt: 5510, widthFt: 100, surface: "Asphalt", lighted: true)],
            taxiways: ["A", "E"]
        )
        book.entries["KEQY"] = AirportBook.Entry(
            name: "Charlotte-Monroe Executive",
            radios: [
                .init(code: "ATIS", khz: 120025, label: "ASOS"),
                .init(code: "UNICOM", khz: 122800, label: "CTAF"),
                .init(code: "APP", khz: 120050, label: "Charlotte Approach")
            ],
            runways: [.init(ends: "05/23", lengthFt: 7001, widthFt: 100, surface: "Asphalt", lighted: true)],
            taxiways: ["A", "B"]
        )
        return book
    }

    // MARK: - Phase 4 Acceptance Flight 1: Towered to Towered (Full Lifecycle + Post-Landing Taxi)

    func testAcceptanceIFR1_ToweredToToweredWithPostLandingTaxi() {
        let director = IFRControllerDirector()
        let link = makeBenchLink()
        let book = makeBook()
        let flight = FiledIFRFlight(departure: "KGSP", destination: "KGMU", alternate: "KCLT", route: "Direct", cruiseAltitudeFt: 5000, flightRules: .ifr)
        link.seedOfflineValues([.latitude: 34.895, .longitude: -82.219, .altitude: 964, .groundSpeed: 0, .radioAltitude: 0, .com1Active: 121900, .micSelect: 6, .windFrom: 40, .windSpeed: 8])
        director.startSession(flight: flight, book: book, link: link, navigator: nil)

        // 1. Clearance -> Taxi -> Takeoff
        var snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")
        var res = director.offlineFallbackResponse(snapshot: snap, pilotText: "Greer Ground, ready to copy IFR clearance to KGMU", coachMode: .guided)
        director.apply(res)
        XCTAssertTrue(res.spokenText.contains("cleared to KGMU"))

        res = director.offlineFallbackResponse(snapshot: snap, pilotText: "Ready to taxi", coachMode: .guided)
        director.apply(res)
        XCTAssertEqual(director.clearance.pendingHandoff?.frequencyKhz, 120100)

        XCTAssertTrue(director.completeHandoffIfTuned(activeTxKhz: 120100))
        snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")
        res = director.offlineFallbackResponse(snapshot: snap, pilotText: "Holding short runway 4, ready for departure", coachMode: .guided)
        director.apply(res)
        XCTAssertTrue(director.clearance.isReleasedForTakeoff)

        // 2. Climbout handoff -> Approach -> Tower landing -> Runway exit -> Ground taxi to parking
        link.seedOfflineValues([.latitude: 34.85, .longitude: -82.35, .altitude: 2500, .groundSpeed: 95, .radioAltitude: 1400, .com1Active: 119900, .micSelect: 6])
        director.clearance.activeFacilityName = "KGMU Greenville Tower"
        director.clearance.activeFacilityRole = "tower"
        director.clearance.activeFacilityFreqKhz = 119900
        snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")
        res = director.offlineFallbackResponse(snapshot: snap, pilotText: "Greenville Tower, inbound on the ILS runway 19, full stop", coachMode: .guided)
        director.apply(res)
        XCTAssertTrue(director.clearance.isClearedToLand)

        // After landing: clear of runway -> Tower hands off to Ground -> Ground taxis to parking
        link.seedOfflineValues([.latitude: 34.85, .longitude: -82.35, .altitude: 1048, .groundSpeed: 5, .radioAltitude: 0, .com1Active: 119900, .micSelect: 6])
        snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")
        res = director.offlineFallbackResponse(snapshot: snap, pilotText: "Clear of runway 19", coachMode: .guided)
        director.apply(res)
        XCTAssertEqual(director.clearance.pendingHandoff?.frequencyKhz, 121700)

        XCTAssertTrue(director.completeHandoffIfTuned(activeTxKhz: 121700))
        snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")
        res = director.offlineFallbackResponse(snapshot: snap, pilotText: "Greenville Ground, clear of runway 19, taxi to parking", coachMode: .guided)
        XCTAssertTrue(res.spokenText.lowercased().contains("taxi to parking"))
    }

    // MARK: - Phase 4 Acceptance Flight 2: Untowered to Untowered (Hold for Release -> Void Time -> Cancel IFR)

    func testAcceptanceIFR2_UntoweredToUntoweredReleaseVoidAndCancel() {
        let director = IFRControllerDirector()
        let link = makeBenchLink()
        let book = makeBook()
        let flight = FiledIFRFlight(departure: "KEQY", destination: "KUZA", alternate: "", route: "Direct", cruiseAltitudeFt: 4000, flightRules: .ifr)
        link.seedOfflineValues([.latitude: 35.02, .longitude: -80.62, .altitude: 680, .groundSpeed: 0, .radioAltitude: 0, .com1Active: 120050, .micSelect: 6])
        director.startSession(flight: flight, book: book, link: link, navigator: nil)

        // 1. Request clearance at the ramp -> Hold for Release (4-3-4)
        var snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")
        var res = director.offlineFallbackResponse(snapshot: snap, pilotText: "Charlotte Approach, at the ramp, ready to copy IFR clearance to KUZA", coachMode: .guided)
        director.apply(res)
        XCTAssertEqual(director.releaseStatus, .holdForRelease)
        XCTAssertTrue(res.spokenText.lowercased().contains("hold for release"))

        // 2. Number one for departure -> Released with UTC void time
        res = director.offlineFallbackResponse(snapshot: snap, pilotText: "Number one for departure, request release", coachMode: .guided)
        director.apply(res)
        XCTAssertEqual(director.releaseStatus, .released)
        XCTAssertNotNil(director.clearance.voidTimeUTC)
        XCTAssertTrue(res.spokenText.lowercased().contains("clearance void if not off by"))

        // 3. Airborne IMC cannot cancel IFR; on ground at untowered KUZA cancels IFR cleanly!
        director.trainerWeather = SimWeather(atisLetter: "Alpha", windDirectionMag: 200, windSpeedKt: 8, visibilitySM: 1.0, ceilingFtAGL: 500, skyCondition: "overcast at 500", tempC: 12, dewpointC: 11, altimeterInHg: 29.92)
        link.seedOfflineValues([.latitude: 34.99, .longitude: -81.06, .altitude: 2500, .groundSpeed: 95, .radioAltitude: 1800, .com1Active: 120050, .micSelect: 6])
        snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")
        let deniedCancel = director.offlineFallbackResponse(snapshot: snap, pilotText: "Cancel IFR", coachMode: .guided)
        XCTAssertTrue(deniedCancel.spokenText.lowercased().contains("unable"))

        // On ground at KUZA -> Cancel IFR approved
        link.seedOfflineValues([.latitude: 34.99, .longitude: -81.06, .altitude: 667, .groundSpeed: 0, .radioAltitude: 0, .com1Active: 120050, .micSelect: 6])
        snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")
        let groundCancel = director.offlineFallbackResponse(snapshot: snap, pilotText: "On the ground at KUZA, cancel IFR", coachMode: .guided)
        director.apply(groundCancel)
        XCTAssertTrue(groundCancel.spokenText.lowercased().contains("ifr cancellation received"))
        XCTAssertEqual(director.clearance.assignedSquawk, 1200)
    }

    // MARK: - Phase 4 Acceptance Flight 3: Hold (Full Instructions + Entry Math) Then Approach

    func testAcceptanceIFR3_HoldEntryMathAndExitToApproach() {
        let hold = HoldingClearance(
            fix: "SPA", radialDeg: 240, rightTurns: true,
            legMinutes: 1, legNm: nil, altitudeFt: 7000, efcUTC: "1845", isPublished: false
        )
        XCTAssertEqual(hold.cardinalDirection, "southwest")
        XCTAssertEqual(hold.inboundCourseMag, 60)
        // Inbound 060, right turns: heading 060 -> direct; heading 200 -> teardrop (+140); heading 280 -> parallel (-140)
        XCTAssertEqual(hold.recommendedEntry(aircraftHeadingMag: 60), .direct)
        XCTAssertEqual(hold.recommendedEntry(aircraftHeadingMag: 200), .teardrop)
        XCTAssertEqual(hold.recommendedEntry(aircraftHeadingMag: 280), .parallel)

        let phrase = hold.spokenPhraseology(callsign: "Skyhawk 4 Sierra Romeo")
        XCTAssertTrue(phrase.contains("hold southwest of SPA on the 240 radial"))
        XCTAssertTrue(phrase.contains("expect further clearance at 1845 Zulu"))

        let director = IFRControllerDirector()
        let link = makeBenchLink()
        let book = makeBook()
        let flight = FiledIFRFlight(departure: "KGMU", destination: "KGSP", alternate: "", route: "SPA", cruiseAltitudeFt: 7000, flightRules: .ifr)
        link.seedOfflineValues([.latitude: 34.95, .longitude: -82.00, .altitude: 7000, .groundSpeed: 110, .radioAltitude: 6000, .com1Active: 118800, .micSelect: 6])
        director.startSession(flight: flight, book: book, link: link, navigator: nil)
        var snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")

        let holdReply = director.issueHoldingClearance(hold, snapshot: snap, coachMode: .guided)
        director.apply(holdReply)
        XCTAssertNotNil(director.activeHold)
        XCTAssertNotNil(director.clearance.holdInstruction)

        // Report established -> cleared out of hold
        snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")
        let exitReply = director.offlineFallbackResponse(snapshot: snap, pilotText: "Established in the hold at SPA", coachMode: .guided)
        director.apply(exitReply)
        XCTAssertNil(director.activeHold)
        XCTAssertNil(director.clearance.holdInstruction)
        XCTAssertTrue(exitReply.spokenText.lowercased().contains("cleared out of the hold"))
    }

    // MARK: - Phase 4 Acceptance Flight 4: Missed Approach Then Diversion + Approach Selection

    func testAcceptanceIFR4_MissedApproachDiversionAndApproachSelection() {
        let director = IFRControllerDirector()
        let link = makeBenchLink()
        let book = makeBook()
        let flight = FiledIFRFlight(departure: "KGSP", destination: "KGMU", alternate: "KUZA", route: "Direct", cruiseAltitudeFt: 5000, flightRules: .ifr)
        link.seedOfflineValues([.latitude: 34.85, .longitude: -82.35, .altitude: 1500, .groundSpeed: 90, .radioAltitude: 450, .com1Active: 118800, .micSelect: 6])
        director.startSession(flight: flight, book: book, link: link, navigator: nil)
        director.clearance.clearedApproach = "ILS 19"

        // 1. Go missed -> clears approach & asks intentions
        var snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "missed_approach_initiated")
        let missed = director.offlineFallbackResponse(snapshot: snap, pilotText: nil, coachMode: .guided)
        director.apply(missed)
        XCTAssertTrue(missed.spokenText.lowercased().contains("say intentions"))

        // 2. Request diversion to alternate KUZA -> amended full-route clearance
        snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")
        let divert = director.offlineFallbackResponse(snapshot: snap, pilotText: "Request diversion to KUZA", coachMode: .guided)
        director.apply(divert)
        XCTAssertEqual(director.clearance.clearanceLimit, "KUZA")
        XCTAssertTrue(divert.spokenText.contains("cleared to KUZA"))

        // 3. Approach selector: respects equipment failures, weather, contact/visual rules (not always ILS)
        let approaches: [IFRWorldSnapshot.AvailableApproach] = [
            .init(name: "ILS 04", runway: "04", transitions: ["WAVES"], fafIdent: "WAVES", finalCourseMag: 40, minSafeAltFt: 3000, localizerFreqMHz: "110.50"),
            .init(name: "RNAV 04", runway: "04", transitions: ["BARMY"], fafIdent: "BARMY", finalCourseMag: 40, minSafeAltFt: 3000, localizerFreqMHz: nil)
        ]
        // NAV1 failure -> selects RNAV, not ILS
        let navFailPick = IFRApproachSelector.selectApproach(available: approaches, activeRunway: "04", ceilingFtAGL: 800, visibilitySM: 2.0, activeFailures: ["NAV1_FAILURE"], pilotRequest: nil)
        XCTAssertEqual(navFailPick.approach?.name, "RNAV 04")
        // Contact approach requires pilot request & vis >= 1 SM
        let contactDenied = IFRApproachSelector.selectApproach(available: approaches, activeRunway: "04", ceilingFtAGL: 400, visibilitySM: 0.5, activeFailures: [], pilotRequest: "Request contact approach")
        XCTAssertNotNil(contactDenied.denialReason)
        let contactOK = IFRApproachSelector.selectApproach(available: approaches, activeRunway: "04", ceilingFtAGL: 1200, visibilitySM: 2.0, activeFailures: [], pilotRequest: "Request contact approach")
        XCTAssertNil(contactOK.denialReason)
        XCTAssertEqual(contactOK.kind, .contact)
    }

    // MARK: - Phase 4 Acceptance Flight 5: Lost Comms (7600, 14 CFR 91.185) & No-Gyro Vectors

    func testAcceptanceIFR5_LostCommsAVEFMEAAndNoGyroVectors() {
        let director = IFRControllerDirector()
        let link = makeBenchLink()
        let book = makeBook()
        let flight = FiledIFRFlight(departure: "KGSP", destination: "KGMU", alternate: "", route: "SPA KGMU", cruiseAltitudeFt: 6000, flightRules: .ifr)
        link.seedOfflineValues([.latitude: 34.90, .longitude: -82.10, .altitude: 4000, .groundSpeed: 110, .radioAltitude: 3000, .squawk: 7600, .failCom1: 6, .com1Active: 118800, .micSelect: 6])
        director.startSession(flight: flight, book: book, link: link, navigator: nil)
        director.clearance.assignedAltFt = 4000
        director.clearance.expectAltFt = 6000
        director.clearance.route = "SPA KGMU"

        let snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")
        let lost = director.evaluateLostCommsState(snapshot: snap, meaFt: 5000)
        XCTAssertEqual(lost?.expectedAltitudeFt, 6000, "Highest of MEA(5000), Expected(6000), Assigned(4000) is 6000")
        XCTAssertEqual(lost?.routeBasis, "Assigned")

        // No-gyro vectoring (JO 7110.65BB 5-6-2)
        let ng1 = NoGyroVectorEngine.instruction(callsign: "Skyhawk 4 Sierra Romeo", currentTrackMag: 90, desiredHeadingMag: 150, initialCall: true)
        XCTAssertTrue(ng1.lowercased().contains("no-gyro vector"))
        XCTAssertTrue(ng1.lowercased().contains("turn right"))
        let ngStop = NoGyroVectorEngine.instruction(callsign: "Skyhawk 4 Sierra Romeo", currentTrackMag: 148, desiredHeadingMag: 150, initialCall: false)
        XCTAssertTrue(ngStop.lowercased().contains("stop turn"))
    }
}
