import XCTest
@testable import XAvionics

@MainActor
final class ReliabilityTests: XCTestCase {
    private func makeBench() -> (XPlaneLink, Navigator) {
        let link = XPlaneLink(), nav = Navigator()
        link.onBenchStateChange = { _ in }
        UserDefaults.standard.set(true, forKey: "bench")
        link.start(host: "")
        UserDefaults.standard.removeObject(forKey: "bench")
        nav.plan = []
        nav.link = link
        return (link, nav)
    }

    func testAltitudeAlerterStates() {
        func next(_ state: AuralAlerts.AltitudeState, _ difference: Double) -> AuralAlerts.AltitudeState {
            AuralAlerts.nextAltitudeState(state, difference: difference).0
        }
        XCTAssertEqual(next(.far, 1500), .far)
        XCTAssertEqual(next(.far, 900), .within1000)
        XCTAssertEqual(next(.within1000, 150), .within200)
        XCTAssertEqual(next(.within200, 50), .captured)
        XCTAssertEqual(next(.captured, 150), .captured)
        XCTAssertEqual(next(.captured, 250), .deviated)
        XCTAssertNil(AuralAlerts.nextAltitudeState(.within1000, difference: 800).flash, "Alerts once")
    }

    func testAlerterFollowsTheAircraft() {
        let (link, nav) = makeBench()
        let alerts = AuralAlerts()
        alerts.start(link: link, navigator: nav)
        func fly(_ altitude: Double, selected: Double = 5000) {
            link.seedOfflineValues([.altitude: altitude, .selectedAltitude: selected, .groundSpeed: 120])
            alerts.update()
        }
        fly(3000)
        XCTAssertEqual(alerts.altitudeState, .far)
        fly(4200)
        XCTAssertEqual(alerts.altitudeState, .within1000)
        fly(5000)
        XCTAssertEqual(alerts.altitudeState, .captured)
        fly(5000, selected: 8000)
        XCTAssertEqual(alerts.altitudeState, .far, "A new altitude starts over")
        link.stop()
    }

    func testPrefixSearchFindsEveryMatch() {
        let idents = ["KA", "KAA", "KAB", "KB", "J", "KAAZ", "L"]
        let points = idents.enumerated().map { NavigatorTests.waypoint($1, Double($0)) }
        let database = NavDatabase(byIdent: Dictionary(grouping: points, by: \.ident),
                                   squares: [:], fixSquares: [:], localizersByFreq: [:])
        XCTAssertEqual(database.findPrefix("ka", near: nil).map(\.ident), ["KA", "KAA", "KAAZ", "KAB"])
        XCTAssertEqual(database.findPrefix("Z", near: nil), [])
        XCTAssertEqual(database.findPrefix("KA", near: nil, limit: 2).count, 2)
    }

    func testLostSignalFlagsTheModeReversion() {
        let (link, _) = makeBench()
        func autopilot(nav: Double, roll: Double, signal: Double) {
            link.seedOfflineValues([.autopilot: 1, .director: 2, .airspeed: 120, .navMode: nav, .rollMode: roll, .hasLateral: signal])
            link.evaluateOfflineProtections()
        }
        autopilot(nav: 2, roll: 0, signal: 1)
        autopilot(nav: 0, roll: 2, signal: 1)
        XCTAssertNil(link.abnormalLatRevertAt, "The pilot chose ROL")
        autopilot(nav: 2, roll: 0, signal: 1)
        autopilot(nav: 0, roll: 2, signal: 0)
        XCTAssertNotNil(link.abnormalLatRevertAt)
        link.stop()
    }

    func testTimesAreFormattedInUTC() {
        let text = Navigator.formatETA(0, useUTC: true)
        XCTAssertEqual(text.count, 6)
        XCTAssertTrue(text.hasSuffix("Z"))
        XCTAssertEqual(Navigator.formatETA(nil, useUTC: true), "--:--")
    }

    func testVoiceOverDescribesTheFlight() {
        XCTAssertEqual(PanelDescription.flight([:], isLive: false), "No data")
        let text = PanelDescription.flight([.airspeed: 120.4, .altitude: 3010, .heading: 359.8, .verticalSpeed: -480,
                                            .roll: -20, .autopilot: 1], isLive: true)
        XCTAssertEqual(text, "airspeed 120 knots, altitude 3010 feet, heading 360, descending 500 feet per minute, "
                       + "bank 20 degrees left, autopilot on")
    }

    func testNextTakeoffIsFromWhereTheFlightEnded() {
        func runway(_ minutes: Double) -> FlightSimulator.Runway {
            .init(threshold: GeoPoint(lat: 35 + minutes / 60, lon: -81), headingTrue: 20, elevationFt: 600)
        }
        let departure = runway(0), destination = runway(60)
        func next(_ here: FlightSimulator.Runway) -> FlightSimulator.Runway {
            FlightSimulator.runway(afterLandingAt: here, departure: departure, destination: destination)
        }
        XCTAssertEqual(next(runway(59)), destination)
        XCTAssertEqual(next(runway(1)), departure)
        XCTAssertEqual(next(runway(40)), runway(40), "Diverted: neither planned airport")
    }

    func testNewAIFlightForgetsTheOldTurns() {
        let atc = ATCEngine()
        atc.aiPendingTurns = 2
        XCTAssertTrue(atc.aiIsThinking)
        atc.beginAISession()
        XCTAssertFalse(atc.aiIsThinking)
        let start = atc.beginMicStart()
        atc.endFreeFlightIFR()
        XCTAssertFalse(atc.isCurrentMicStart(start ?? 0), "The microphone must not open after the flight")
    }
}
