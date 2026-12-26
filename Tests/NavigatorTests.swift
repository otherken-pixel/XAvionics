import XCTest
@testable import XAvionics

/// Flight plan sequencing, Direct-To, VNAV and plan protection.
@MainActor
final class NavigatorTests: XCTestCase {

    // A straight route running east, 20 NM between waypoints.
    private static let start = GeoPoint(lat: 35, lon: -81)
    nonisolated static func waypoint(_ ident: String, _ miles: Double, type: String = "F",
                                     altitude: Double? = nil) -> Waypoint {
        let p = GeoPoint(lat: 35, lon: -81).moved(miles, course: 90)
        return Waypoint(ident: ident, type: type, lat: p.lat, lon: p.lon, region: "K7", target: altitude)
    }

    /// `Navigator` holds its link weakly.
    private var links: [XPlaneLink] = []

    /// A navigator on an offline link, `miles` along the route at 120 kt.
    private func makeFlying(_ plan: [Waypoint], miles: Double, altitude: Double = 6000) -> (Navigator, XPlaneLink) {
        let link = XPlaneLink()
        links.append(link)
        UserDefaults.standard.set(true, forKey: "bench")
        link.onBenchStateChange = { _ in }
        link.start(host: "")
        UserDefaults.standard.set(false, forKey: "bench")
        let navigator = Navigator()
        navigator.link = link
        navigator.plan = plan
        place(link, miles: miles, altitude: altitude)
        return (navigator, link)
    }

    private func place(_ link: XPlaneLink, miles: Double, altitude: Double = 6000) {
        let p = Self.start.moved(miles, course: 90)
        link.seedOfflineValues([.latitude: p.lat, .longitude: p.lon, .altitude: altitude, .groundSpeed: 120,
                                .trueHeading: 90, .magHeading: 90, .heading: 90, .source: 2])
    }

    func testRouteSequencesToTheNextWaypoint() {
        let (nav, link) = makeFlying([Self.waypoint("A", 0), Self.waypoint("B", 20), Self.waypoint("C", 40)], miles: 10)
        nav.activateLeg(1)
        XCTAssertEqual(nav.guidance?.to.ident, "B")
        place(link, miles: 19.97)
        nav.update()
        XCTAssertEqual(nav.active, 2)
        XCTAssertEqual(nav.guidance?.to.ident, "C")
    }

    func testVNAVDirectToTheActiveWaypoint() {
        let (nav, _) = makeFlying([Self.waypoint("A", 0), Self.waypoint("B", 20, altitude: 3000)], miles: 10)
        nav.activateLeg(1)
        nav.vnavDirect(to: 1)
        XCTAssertEqual(nav.vnavDirectTargetIndex, 1)
        XCTAssertEqual(nav.vnavDirectAngle ?? 0, 2.8, accuracy: 0.1)
    }

    func testVNAVDirectPastTheActiveWaypointCountsEveryLeg() {
        let (nav, _) = makeFlying([Self.waypoint("A", 0), Self.waypoint("B", 20),
                                   Self.waypoint("C", 40, altitude: 1000)], miles: 10, altitude: 9000)
        nav.activateLeg(1)
        nav.vnavDirect(to: 2)
        XCTAssertEqual(nav.vnavDirectAngle ?? 0, 2.5, accuracy: 0.1)
    }
}
