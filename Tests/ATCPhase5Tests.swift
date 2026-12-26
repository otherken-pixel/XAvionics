import XCTest
@testable import XAvionics

@MainActor
final class ATCPhase5Tests: XCTestCase {
    // MARK: - 5.1 ARTCC Boundaries & Omaha -> Minneapolis Center

    func testOmahaResolvesToMinneapolisCenterAndBoundarySpotChecks() {
        // Phase 5 acceptance: Omaha (KOMA 41.3032, -95.8941) MUST resolve to Minneapolis Center (ZMP)
        let omaha = GeoPoint(lat: 41.3032, lon: -95.8941)
        let omahaLookup = ARTCCDatabase.lookup(at: omaha, altitudeFt: 8000)
        XCTAssertEqual(omahaLookup.sector.id, "ZMP", "Omaha must resolve to Minneapolis Center (ZMP)")
        XCTAssertEqual(omahaLookup.sector.name, "Minneapolis Center")
        XCTAssertGreaterThan(omahaLookup.frequencyKhz, 0)

        // Spot checks across FAA CONUS ARTCC boundaries
        XCTAssertEqual(ARTCCDatabase.lookup(at: GeoPoint(lat: 39.2976, lon: -94.7139), altitudeFt: 8000).sector.id, "ZKC") // Kansas City (KMCI)
        XCTAssertEqual(ARTCCDatabase.lookup(at: GeoPoint(lat: 39.8561, lon: -104.6737), altitudeFt: 12000).sector.id, "ZDV") // Denver (KDEN)
        XCTAssertEqual(ARTCCDatabase.lookup(at: GeoPoint(lat: 35.2140, lon: -80.9431), altitudeFt: 7000).sector.id, "ZTL") // Charlotte (KCLT)
        XCTAssertEqual(ARTCCDatabase.lookup(at: GeoPoint(lat: 38.9445, lon: -77.4558), altitudeFt: 7000).sector.id, "ZDC") // Dulles (KIAD)
        XCTAssertEqual(ARTCCDatabase.lookup(at: GeoPoint(lat: 47.4502, lon: -122.3088), altitudeFt: 8000).sector.id, "ZSE") // Seattle (KSEA)
        XCTAssertEqual(ARTCCDatabase.lookup(at: GeoPoint(lat: 41.9742, lon: -87.9073), altitudeFt: 8000).sector.id, "ZAU") // Chicago (KORD)

        // Unknown frequency sector must return 0 (never fabricate 132.450)
        let emptySector = ARTCCSector(id: "ZXX", name: "Empty", centerLat: 0, centerLon: 0, lowSectorFreqKhz: [], highSectorFreqKhz: [], polygon: [])
        XCTAssertEqual(emptySector.frequencyKhz(at: omaha, altitudeFt: 8000), 0)
    }

    // MARK: - 5.2 Taxi Routing Across 5 Airports of Different Sizes

    func testTaxiRoutesAtFiveAirportsFollowConnectedTaxiwaysAndDetectCrossings() {
        var router = TaxiRouter()

        // 1. Small GA untowered (KUZA): single parallel taxiway A
        router.networks["KUZA"] = AirportTaxiNetwork(
            airport: "KUZA",
            nodes: [
                1: .init(id: 1, point: GeoPoint(lat: 34.985, lon: -81.057)),
                2: .init(id: 2, point: GeoPoint(lat: 34.988, lon: -81.057)),
                3: .init(id: 3, point: GeoPoint(lat: 34.991, lon: -81.057))
            ],
            edges: [
                .init(from: 1, to: 2, isRunway: false, name: "A", oneWay: false),
                .init(from: 2, to: 3, isRunway: false, name: "A", oneWay: false)
            ]
        )

        // 2. Class D towered (KGMU): ramp -> C -> A -> RWY 19
        router.networks["KGMU"] = AirportTaxiNetwork(
            airport: "KGMU",
            nodes: [
                1: .init(id: 1, point: GeoPoint(lat: 34.846, lon: -82.348)),
                2: .init(id: 2, point: GeoPoint(lat: 34.847, lon: -82.350)),
                3: .init(id: 3, point: GeoPoint(lat: 34.850, lon: -82.350))
            ],
            edges: [
                .init(from: 1, to: 2, isRunway: false, name: "C", oneWay: false),
                .init(from: 2, to: 3, isRunway: false, name: "A", oneWay: false)
            ]
        )

        // 3. Class C regional (KGSP): FBO -> D -> A -> B -> RWY 04
        router.networks["KGSP"] = AirportTaxiNetwork(
            airport: "KGSP",
            nodes: [
                1: .init(id: 1, point: GeoPoint(lat: 34.892, lon: -82.215)),
                2: .init(id: 2, point: GeoPoint(lat: 34.894, lon: -82.217)),
                3: .init(id: 3, point: GeoPoint(lat: 34.896, lon: -82.219)),
                4: .init(id: 4, point: GeoPoint(lat: 34.899, lon: -82.221))
            ],
            edges: [
                .init(from: 1, to: 2, isRunway: false, name: "D", oneWay: false),
                .init(from: 2, to: 3, isRunway: false, name: "A", oneWay: false),
                .init(from: 3, to: 4, isRunway: false, name: "B", oneWay: false)
            ]
        )

        // 4. Busy GA executive with intersecting runway crossing (KPDK): FBO -> B -> cross 03L/21R -> A -> RWY 03R
        router.networks["KPDK"] = AirportTaxiNetwork(
            airport: "KPDK",
            nodes: [
                1: .init(id: 1, point: GeoPoint(lat: 33.872, lon: -84.300)),
                2: .init(id: 2, point: GeoPoint(lat: 33.874, lon: -84.301)),
                3: .init(id: 3, point: GeoPoint(lat: 33.875, lon: -84.302)),
                4: .init(id: 4, point: GeoPoint(lat: 33.878, lon: -84.303))
            ],
            edges: [
                .init(from: 1, to: 2, isRunway: false, name: "B", oneWay: false),
                .init(from: 2, to: 3, isRunway: true, name: "03L/21R", oneWay: false),
                .init(from: 3, to: 4, isRunway: false, name: "A", oneWay: false)
            ]
        )

        // 5. Major Class B hub (KCLT): ramp -> E -> cross 18C/36C -> W -> RWY 18R
        router.networks["KCLT"] = AirportTaxiNetwork(
            airport: "KCLT",
            nodes: [
                1: .init(id: 1, point: GeoPoint(lat: 35.210, lon: -80.940)),
                2: .init(id: 2, point: GeoPoint(lat: 35.212, lon: -80.942)),
                3: .init(id: 3, point: GeoPoint(lat: 35.214, lon: -80.944)),
                4: .init(id: 4, point: GeoPoint(lat: 35.216, lon: -80.946))
            ],
            edges: [
                .init(from: 1, to: 2, isRunway: false, name: "E", oneWay: false),
                .init(from: 2, to: 3, isRunway: true, name: "18C/36C", oneWay: false),
                .init(from: 3, to: 4, isRunway: false, name: "W", oneWay: false)
            ]
        )

        let r1 = router.route(airport: "KUZA", from: GeoPoint(lat: 34.985, lon: -81.057), to: GeoPoint(lat: 34.991, lon: -81.057), targetRunway: "20")
        XCTAssertEqual(r1?.taxiways, ["A"])

        let r2 = router.route(airport: "KGMU", from: GeoPoint(lat: 34.846, lon: -82.348), to: GeoPoint(lat: 34.850, lon: -82.350), targetRunway: "19")
        XCTAssertEqual(r2?.taxiways, ["C", "A"])

        let r3 = router.route(airport: "KGSP", from: GeoPoint(lat: 34.892, lon: -82.215), to: GeoPoint(lat: 34.899, lon: -82.221), targetRunway: "04")
        XCTAssertEqual(r3?.taxiways, ["D", "A", "B"])

        let r4 = router.route(airport: "KPDK", from: GeoPoint(lat: 33.872, lon: -84.300), to: GeoPoint(lat: 33.878, lon: -84.303), targetRunway: "03R")
        XCTAssertEqual(r4?.taxiways, ["B", "A"])
        XCTAssertEqual(r4?.crossedRunways, ["03L"])
        XCTAssertTrue(r4!.spokenInstruction(callsign: "Skyhawk 4 Sierra Romeo").contains("hold short of runway three left"))

        let r5 = router.route(airport: "KCLT", from: GeoPoint(lat: 35.210, lon: -80.940), to: GeoPoint(lat: 35.216, lon: -80.946), targetRunway: "18R")
        XCTAssertEqual(r5?.taxiways, ["E", "W"])
        XCTAssertEqual(r5?.crossedRunways, ["18C"])

        // Airport with no taxi graph returns nil (never invents taxiways)
        XCTAssertNil(router.route(airport: "KZZZ", from: GeoPoint(lat: 35, lon: -81), to: GeoPoint(lat: 35.01, lon: -81), targetRunway: "04"))
    }

    // MARK: - 5.3 Speech Number Formatting (JO 7110.65BB 2-4-17) & 5.4 Spoken Facility Names

    func testSpeechNumberFormattingAndFacilityNames() {
        XCTAssertEqual(ATCSpeechFormatter.spokenHeading(10), "zero one zero")
        XCTAssertEqual(ATCSpeechFormatter.spokenFrequency(khz: 120050), "one two zero point zero five")
        XCTAssertEqual(ATCSpeechFormatter.spokenFrequency(khz: 118300), "one one eight point three")
        XCTAssertEqual(ATCSpeechFormatter.spokenRunway("04"), "four")
        XCTAssertEqual(ATCSpeechFormatter.spokenRunway("18L"), "one eight left")
        XCTAssertEqual(ATCSpeechFormatter.spokenAltimeter(29.92), "two niner niner two")
        XCTAssertEqual(ATCSpeechFormatter.spokenAltitude(10000), "one zero thousand")
        XCTAssertEqual(ATCSpeechFormatter.spokenAltitude(5500), "five thousand five hundred")

        let formatted = ATCSpeechFormatter.formatForSpeech("Turn right heading 010, contact Approach on 120.050, runway 04, altimeter 29.92.")
        XCTAssertTrue(formatted.contains("heading zero one zero"), formatted)
        XCTAssertTrue(formatted.contains("one two zero point zero five"), formatted)
        XCTAssertTrue(formatted.contains("runway four"), formatted)
        XCTAssertTrue(formatted.contains("altimeter two niner niner two"), formatted)

        // Spoken facility names: "Greenville-Spartanburg Tower", never "KGSP TWR"
        let towerName = ATCSpeechFormatter.spokenFacilityName(
            airportIdent: "KGSP",
            airportName: "Greenville Spartanburg Intl",
            role: "tower",
            radioLabel: "GREER TWR"
        )
        XCTAssertEqual(towerName, "Greenville-Spartanburg Tower")
        XCTAssertFalse(towerName.contains("KGSP"))
        XCTAssertFalse(towerName.contains("TWR"))
    }

    // MARK: - 5.5 Traffic Advisories (2-1-21) & 5.6 Grounded Party-Line Chatter

    func testTrafficAdvisoriesAndNonContradictoryPartyLine() {
        let ownPos = GeoPoint(lat: 35.0, lon: -81.0)
        // Target 4 NM directly ahead (north, 12 o'clock) at 5,500 ft heading west
        let targetPt = ownPos.moved(4.0, course: 0.0)
        let traffic = [Target(lat: targetPt.lat, lon: targetPt.lon, elevation: 5500.0 / 3.28084, verticalSpeed: 0, track: 270.0, lastTime: 0)]
        let advisories = TrafficAdvisoryEngine.nearbyAdvisories(ownPosition: ownPos, ownHeadingTrue: 0.0, ownAltFt: 5000.0, traffic: traffic)
        XCTAssertEqual(advisories.count, 1)
        XCTAssertEqual(advisories[0].clockPosition, 12)
        XCTAssertEqual(advisories[0].altitudeFt, 5500)
        let spoken = TrafficAdvisoryEngine.spokenAdvisory(callsign: "Skyhawk 4 Sierra Romeo", target: advisories[0])
        XCTAssertTrue(spoken.contains("12 o'clock"))
        XCTAssertTrue(spoken.contains("4 miles"))
        XCTAssertTrue(spoken.contains("westbound"))

        // Party-line validator rejects pilot's own callsign and opposing runway contradictions
        var ownClearance = ClearanceState()
        ownClearance.clearedRunway = "04"
        XCTAssertNil(ATCEngine.validatePartyLine("Skyhawk 224 Sierra Romeo, descend 3000", ownCallsign: "N224SR", ownClearance: ownClearance))
        XCTAssertNil(ATCEngine.validatePartyLine("Delta 123, cleared to land runway 22", ownCallsign: "N224SR", ownClearance: ownClearance))
        XCTAssertNotNil(ATCEngine.validatePartyLine("Delta 123, expect runway 4", ownCallsign: "N224SR", ownClearance: ownClearance))
    }
}
