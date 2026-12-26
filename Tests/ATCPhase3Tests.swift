import XCTest
@testable import XAvionics

@MainActor
final class ATCPhase3Tests: XCTestCase {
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
        book.entries["KCLT"] = AirportBook.Entry(
            name: "Charlotte Douglas Intl",
            radios: [
                .init(code: "ATIS", khz: 121150, label: "ATIS"),
                .init(code: "CLNC", khz: 127150, label: "Charlotte Clearance"),
                .init(code: "GND", khz: 121900, label: "Charlotte Ground"),
                .init(code: "TWR", khz: 118100, label: "Charlotte Tower"),
                .init(code: "APP", khz: 120050, label: "Charlotte Approach")
            ],
            runways: [.init(ends: "18L/36R", lengthFt: 10000, widthFt: 150, surface: "Concrete", lighted: true)],
            taxiways: ["A", "E", "W"]
        )
        return book
    }

    private func makeBoxAirspace(kind: String, name: String, floor: String, ceiling: String, center: GeoPoint, halfDeg: Double = 0.1) -> MapData.Airspace {
        let corners = [
            GeoPoint(lat: center.lat - halfDeg, lon: center.lon - halfDeg),
            GeoPoint(lat: center.lat - halfDeg, lon: center.lon + halfDeg),
            GeoPoint(lat: center.lat + halfDeg, lon: center.lon + halfDeg),
            GeoPoint(lat: center.lat + halfDeg, lon: center.lon - halfDeg)
        ]
        return MapData.Airspace(
            kind: kind, name: name, floor: floor, ceiling: ceiling, corners: corners,
            south: center.lat - halfDeg, north: center.lat + halfDeg,
            west: center.lon - halfDeg, east: center.lon + halfDeg
        )
    }

    // MARK: - 3.1 Filing & No Unassigned IFR Monitoring on VFR

    func testVFRFilingHasNoIFRSquawkOrAltitudeMonitoring() {
        let director = IFRControllerDirector()
        let link = makeBenchLink()
        let book = makeBook()
        link.seedOfflineValues([.latitude: 34.85, .longitude: -82.35, .altitude: 4500, .groundSpeed: 105, .radioAltitude: 3500, .squawk: 1200, .transponderMode: 2])

        let vfr = FiledIFRFlight(departure: "KGMU", destination: "KGMU", alternate: "", route: "", cruiseAltitudeFt: 4500, flightRules: .vfr)
        director.startSession(flight: vfr, book: book, link: link, navigator: nil)
        XCTAssertEqual(director.clearance.flightRules, .vfr)
        XCTAssertNil(director.clearance.assignedSquawk, "VFR must not auto-assign an IFR squawk")
        XCTAssertNil(director.clearance.assignedAltFt, "VFR must not auto-assign an IFR altitude")
        XCTAssertNil(director.evaluateProactiveTrigger(link: link, navigator: nil, book: book))
    }

    // MARK: - 3.2 Airspace Class B / C / D Enforcement

    func testAirspacePermissionsAndUnauthorizedEntryRecording() {
        let center = GeoPoint(lat: 35.214, lon: -80.943)
        let bravo = makeBoxAirspace(kind: "B", name: "CHARLOTTE CLASS B", floor: "SFC", ceiling: "10000 MSL", center: center)
        let charlie = makeBoxAirspace(kind: "C", name: "GREER CLASS C", floor: "1800 MSL", ceiling: "5000 MSL", center: GeoPoint(lat: 34.90, lon: -82.22))
        let delta = makeBoxAirspace(kind: "D", name: "KGMU CLASS D", floor: "SFC", ceiling: "2500 AGL", center: GeoPoint(lat: 34.85, lon: -82.35))

        // Class B: two-way comms is NOT enough — must have explicit .clearedClassBravo
        XCTAssertEqual(AirspaceMonitor.unauthorizedEntries(at: center, altitudeFt: 4500, permission: .twoWayEstablished, activeFacilityRole: "approach", in: [bravo]).count, 1)
        XCTAssertTrue(AirspaceMonitor.unauthorizedEntries(at: center, altitudeFt: 4500, permission: .clearedClassBravo, activeFacilityRole: "approach", in: [bravo]).isEmpty)

        // Class C: two-way comms OK, .remainOutside violates, below floor (1200 < 1800) does not violate
        let cPt = GeoPoint(lat: 34.90, lon: -82.22)
        XCTAssertTrue(AirspaceMonitor.unauthorizedEntries(at: cPt, altitudeFt: 1200, permission: .none, activeFacilityRole: "approach", in: [charlie]).isEmpty)
        XCTAssertEqual(AirspaceMonitor.unauthorizedEntries(at: cPt, altitudeFt: 3000, permission: .remainOutside, activeFacilityRole: "approach", in: [charlie]).count, 1)
        XCTAssertTrue(AirspaceMonitor.unauthorizedEntries(at: cPt, altitudeFt: 3000, permission: .twoWayEstablished, activeFacilityRole: "approach", in: [charlie]).isEmpty)

        // Class D: requires two-way with tower/approach
        let dPt = GeoPoint(lat: 34.85, lon: -82.35)
        XCTAssertEqual(AirspaceMonitor.unauthorizedEntries(at: dPt, altitudeFt: 2000, fieldElevationFt: 1000, permission: .none, activeFacilityRole: "tower", in: [delta]).count, 1)
        XCTAssertTrue(AirspaceMonitor.unauthorizedEntries(at: dPt, altitudeFt: 2000, fieldElevationFt: 1000, permission: .twoWayEstablished, activeFacilityRole: "tower", in: [delta]).isEmpty)
    }

    // MARK: - Phase 3 Acceptance: 5 Complete Scripted VFR Flights

    func testAcceptanceFlight1_UntoweredPatternAndCTAFGrading() async {
        let link = makeBenchLink()
        let nav = Navigator()
        let sim = FlightSimulator()
        let atc = ATCEngine()
        defer { sim.stopLoop(); atc.stopAll() }
        atc.attach(link: link, navigator: nav, simulator: sim)
        atc.book = makeBook()
        atc.hasGeminiAPIKey = false

        let flight = FiledIFRFlight(departure: "KUZA", destination: "KUZA", alternate: "", route: "", cruiseAltitudeFt: 1700, flightRules: .vfr)
        atc.filedIFRFlight = flight
        link.seedOfflineValues([.latitude: 34.9878, .longitude: -81.0572, .altitude: 700, .groundSpeed: 5, .radioAltitude: 0, .com1Active: 123050, .micSelect: 6])
        atc.ifrDirector.startSession(flight: flight, book: atc.book, link: link, navigator: nav)
        atc.activeIFRClearance = atc.ifrDirector.clearance

        // Good CTAF calls (airport at start & end, position, runway, intentions) -> 100%, ZERO ATC replies!
        let calls = [
            "Rock Hill traffic, Skyhawk 224 Sierra Romeo, taxiing to runway 20, Rock Hill",
            "Rock Hill traffic, Skyhawk 224 Sierra Romeo, departing runway 20, remaining in the pattern, Rock Hill",
            "Rock Hill traffic, Skyhawk 224 Sierra Romeo, left downwind runway 20, full stop, Rock Hill",
            "Rock Hill traffic, Skyhawk 224 Sierra Romeo, final runway 20, full stop, Rock Hill"
        ]
        for call in calls {
            await atc.sendFreeFlightTurn(pilotText: call, triggerReason: "pilot_transmission")
        }
        XCTAssertEqual(atc.ifrDirector.ctafCallGrades.count, 4)
        XCTAssertTrue(atc.ifrDirector.ctafCallGrades.allSatisfy(\.passed))
        XCTAssertTrue(atc.transcript.filter { $0.speaker == .atc }.isEmpty, "CTAF must never produce ATC controller replies")

        // Poor CTAF call missing airport at end & runway -> flagged
        let bad = CTAFCallGrader.grade(spoken: "Rock Hill traffic, turning base", airportName: "Rock Hill York Co Bryant Field", airportIdent: "KUZA")
        XCTAssertFalse(bad.passed)
        XCTAssertFalse(bad.hasAirportAtEnd)
        XCTAssertFalse(bad.hasRunway)
    }

    func testAcceptanceFlight2_ToweredPatternAndOptions() {
        let director = IFRControllerDirector()
        let link = makeBenchLink()
        let book = makeBook()
        let flight = FiledIFRFlight(departure: "KGMU", destination: "KGMU", alternate: "", route: "", cruiseAltitudeFt: 2000, flightRules: .vfr)
        link.seedOfflineValues([.latitude: 34.85, .longitude: -82.35, .altitude: 1048, .groundSpeed: 0, .radioAltitude: 0, .com1Active: 121700, .micSelect: 6, .windFrom: 190, .windSpeed: 8])
        director.startSession(flight: flight, book: book, link: link, navigator: nil)

        // 1. Ground taxi
        var snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")
        var res = director.offlineFallbackResponse(snapshot: snap, pilotText: "Greenville Ground, ready to taxi for closed traffic", coachMode: .guided)
        director.apply(res)
        XCTAssertTrue(res.spokenText.lowercased().contains("hold short"))

        // 2. Tower LUAW then closed traffic takeoff
        _ = director.completeHandoffIfTuned(activeTxKhz: 119900)
        link.seedOfflineValues([.latitude: 34.85, .longitude: -82.35, .altitude: 1048, .groundSpeed: 0, .radioAltitude: 0, .com1Active: 119900, .micSelect: 6, .windFrom: 190, .windSpeed: 8])
        snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")
        res = director.offlineFallbackResponse(snapshot: snap, pilotText: "Greenville Tower, holding short runway 19, request closed traffic", coachMode: .guided)
        director.apply(res)
        XCTAssertTrue(res.spokenText.lowercased().contains("closed traffic"))
        XCTAssertTrue(director.clearance.isReleasedForTakeoff)

        // 3. Airborne downwind -> wind check -> touch-and-go -> low approach -> full stop
        link.seedOfflineValues([.latitude: 34.85, .longitude: -82.35, .altitude: 2000, .groundSpeed: 95, .radioAltitude: 1000, .com1Active: 119900, .micSelect: 6, .windFrom: 190, .windSpeed: 8])
        snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")
        let wind = director.offlineFallbackResponse(snapshot: snap, pilotText: "Wind check", coachMode: .guided)
        XCTAssertTrue(wind.spokenText.lowercased().contains("wind"))

        let lowApp = director.offlineFallbackResponse(snapshot: snap, pilotText: "Left downwind, request low approach", coachMode: .guided)
        XCTAssertTrue(lowApp.spokenText.lowercased().contains("low approach"))

        let fullStop = director.offlineFallbackResponse(snapshot: snap, pilotText: "Left downwind runway 19, full stop", coachMode: .guided)
        director.apply(fullStop)
        XCTAssertTrue(fullStop.spokenText.lowercased().contains("cleared to land"))
    }

    func testAcceptanceFlight3_ClassCArrival() {
        let director = IFRControllerDirector()
        let link = makeBenchLink()
        let book = makeBook()
        let flight = FiledIFRFlight(departure: "KGMU", destination: "KGSP", alternate: "", route: "Direct", cruiseAltitudeFt: 3500, flightRules: .vfr)
        link.seedOfflineValues([.latitude: 34.87, .longitude: -82.30, .altitude: 3500, .groundSpeed: 105, .radioAltitude: 2500, .com1Active: 118800, .micSelect: 6, .windFrom: 40, .windSpeed: 10])
        director.startSession(flight: flight, book: book, link: link, navigator: nil)
        director.clearance.activeFacilityName = "KGSP Greer Approach"
        director.clearance.activeFacilityRole = "approach"
        director.clearance.activeFacilityFreqKhz = 118800

        // Contact Class C Approach -> establishes two-way comms & hands off to Tower
        var snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")
        var res = director.offlineFallbackResponse(snapshot: snap, pilotText: "Greer Approach, Skyhawk 224 Sierra Romeo, 15 miles southwest at 3500 landing KGSP", coachMode: .guided)
        director.apply(res)
        XCTAssertEqual(director.clearance.airspacePermission, .twoWayEstablished)
        XCTAssertEqual(director.clearance.pendingHandoff?.frequencyKhz, 120100)

        // Check in with Tower -> cleared to land
        XCTAssertTrue(director.completeHandoffIfTuned(activeTxKhz: 120100))
        link.seedOfflineValues([.latitude: 34.89, .longitude: -82.22, .altitude: 2200, .groundSpeed: 90, .radioAltitude: 1200, .com1Active: 120100, .micSelect: 6, .windFrom: 40, .windSpeed: 10])
        snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")
        res = director.offlineFallbackResponse(snapshot: snap, pilotText: "Greer Tower, 5 mile final runway 4, full stop", coachMode: .guided)
        director.apply(res)
        XCTAssertTrue(res.spokenText.lowercased().contains("cleared to land"))
    }

    func testAcceptanceFlight4_ClassBTransition() {
        let director = IFRControllerDirector()
        let link = makeBenchLink()
        let book = makeBook()
        let flight = FiledIFRFlight(departure: "KUZA", destination: "KCLT", alternate: "", route: "Direct", cruiseAltitudeFt: 4500, flightRules: .vfrFlightFollowing)
        link.seedOfflineValues([.latitude: 35.05, .longitude: -81.00, .altitude: 4500, .groundSpeed: 110, .radioAltitude: 3800, .com1Active: 120050, .micSelect: 6])
        director.startSession(flight: flight, book: book, link: link, navigator: nil)
        director.clearance.activeFacilityName = "KCLT Charlotte Approach"
        director.clearance.activeFacilityRole = "approach"
        director.clearance.activeFacilityFreqKhz = 120050

        let snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")
        let res = director.offlineFallbackResponse(snapshot: snap, pilotText: "Charlotte Approach, Skyhawk 224 Sierra Romeo, request Class Bravo transition at 4500", coachMode: .guided)
        director.apply(res)
        XCTAssertEqual(director.clearance.airspacePermission, .clearedClassBravo)
        XCTAssertTrue(res.spokenText.lowercased().contains("cleared into the"))
        XCTAssertTrue(res.spokenText.lowercased().contains("class bravo"))
    }

    func testAcceptanceFlight5_CrossCountryFlightFollowingLifecycle() {
        let director = IFRControllerDirector()
        let link = makeBenchLink()
        let book = makeBook()
        let flight = FiledIFRFlight(departure: "KUZA", destination: "KGMU", alternate: "", route: "Direct", cruiseAltitudeFt: 4500, flightRules: .vfrFlightFollowing)
        link.seedOfflineValues([.latitude: 34.99, .longitude: -81.20, .altitude: 4500, .groundSpeed: 110, .radioAltitude: 3800, .com1Active: 120050, .micSelect: 6])
        director.startSession(flight: flight, book: book, link: link, navigator: nil)
        director.clearance.activeFacilityName = "KUZA Charlotte Approach"
        director.clearance.activeFacilityRole = "approach"
        director.clearance.activeFacilityFreqKhz = 120050

        // 1. Request flight following -> squawk assigned (NOT radar contact yet)
        var snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")
        var res = director.offlineFallbackResponse(snapshot: snap, pilotText: "Charlotte Approach, Skyhawk 224 Sierra Romeo, request VFR flight following to KGMU at 4500", coachMode: .guided)
        director.apply(res)
        XCTAssertEqual(director.flightFollowingState, .squawkAssigned)
        XCTAssertNotNil(director.clearance.assignedSquawk)
        XCTAssertFalse(res.spokenText.lowercased().contains("radar contact"))

        // 2. Pilot squawks & idents -> radar contact with position
        let sqk = director.clearance.assignedSquawk!
        snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")
        res = director.offlineFallbackResponse(snapshot: snap, pilotText: "Squawking \(String(format: "%04d", sqk)) and ident, 4500 VFR to KGMU", coachMode: .guided)
        director.apply(res)
        XCTAssertEqual(director.flightFollowingState, .radarContact)
        XCTAssertTrue(director.clearance.radarContact)
        XCTAssertTrue(res.spokenText.lowercased().contains("radar contact"))

        // 3. Terminate flight following -> "radar service terminated, squawk VFR"
        snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")
        res = director.offlineFallbackResponse(snapshot: snap, pilotText: "Cancel flight following, airport in sight", coachMode: .guided)
        director.apply(res)
        XCTAssertEqual(director.flightFollowingState, .terminated)
        XCTAssertEqual(director.clearance.assignedSquawk, 1200)
        XCTAssertTrue(res.spokenText.lowercased().contains("radar service terminated"))
        XCTAssertTrue(res.spokenText.lowercased().contains("squawk vfr"))
    }

    // MARK: - 3.6 Special Situations

    func testSpecialSituationsLostVFRIntoIMCSpecialVFRAndLightGun() {
        let director = IFRControllerDirector()
        let link = makeBenchLink()
        let book = makeBook()
        let flight = FiledIFRFlight(departure: "KUZA", destination: "KGMU", alternate: "", route: "Direct", cruiseAltitudeFt: 3500, flightRules: .vfr)
        link.seedOfflineValues([.latitude: 34.90, .longitude: -81.80, .altitude: 3000, .groundSpeed: 100, .radioAltitude: 2200, .com1Active: 118800, .micSelect: 6])
        director.startSession(flight: flight, book: book, link: link, navigator: nil)
        director.clearance.activeFacilityName = "Greer Approach"
        director.clearance.activeFacilityRole = "approach"
        director.clearance.activeFacilityFreqKhz = 118800
        let snap = director.buildSnapshot(callsign: "N224SR", link: link, navigator: nil, book: book, triggerReason: "pilot_transmission")

        let lost = director.offlineFallbackResponse(snapshot: snap, pilotText: "I'm lost, unsure of position", coachMode: .guided)
        XCTAssertTrue(lost.spokenText.lowercased().contains("squawk"))

        let imc = director.offlineFallbackResponse(snapshot: snap, pilotText: "I'm in the clouds, inadvertent IMC", coachMode: .guided)
        XCTAssertTrue(imc.spokenText.lowercased().contains("wings level"))

        let svfr = director.offlineFallbackResponse(snapshot: snap, pilotText: "Request Special VFR into KGMU", coachMode: .guided)
        XCTAssertTrue(svfr.spokenText.lowercased().contains("special vfr"))
        XCTAssertTrue(svfr.spokenText.lowercased().contains("clear of clouds"))

        let lg = director.offlineFallbackResponse(snapshot: snap, pilotText: "Radio failure, watching for light gun", coachMode: .guided)
        XCTAssertNotNil(director.activeLightGunSignal)
        XCTAssertTrue(lg.spokenText.lowercased().contains("light gun"))
        XCTAssertEqual(LightGunSignal.steadyGreen.meaning(onGround: false), "Cleared to land")
        XCTAssertEqual(LightGunSignal.flashingRed.meaning(onGround: false), "Airport unsafe — do not land")
    }
}
