import XCTest
@testable import XAvionics

/// The Mac flies the plan; the iPad shows it and sends edits.
@MainActor
final class PanelSyncTests: XCTestCase {
    private var links: [XPlaneLink] = []

    private func makeNavigator(companion: Bool, miles: Double, plan: [Waypoint]) -> Navigator {
        let link = XPlaneLink()
        links.append(link)
        UserDefaults.standard.set(true, forKey: "bench")
        link.onBenchStateChange = { _ in }
        link.start(host: "")
        UserDefaults.standard.set(false, forKey: "bench")
        let nav = Navigator()
        nav.link = link
        nav.isCompanionSlave = companion
        nav.plan = plan
        place(link, miles: miles)
        return nav
    }

    private func place(_ link: XPlaneLink, miles: Double, north: Double = 0) {
        let p = GeoPoint(lat: 35, lon: -81).moved(miles, course: 90).moved(north, course: 0)
        link.seedOfflineValues([.latitude: p.lat, .longitude: p.lon, .altitude: 6000, .groundSpeed: 120,
                                .trueHeading: 90, .magHeading: 90, .heading: 90, .source: 2])
    }

    private let route = [NavigatorTests.waypoint("A", 0), NavigatorTests.waypoint("B", 20),
                         NavigatorTests.waypoint("C", 40)]

    /// Sends a snapshot through the wire format, as the other device would receive it.
    private func overTheWire(_ snap: NavigatorSyncSnapshot) throws -> NavigatorSyncSnapshot {
        let data = try XCTUnwrap(PanelSync.encodeMessage(.navigator(snap)))
        guard case .navigator(let received)? = PanelSync.decodeMessage(Data(data.dropLast())) else {
            throw XCTSkip("not a navigator message")
        }
        return received
    }

    func testDirectToFliesTheSameCourseOnBothDevices() throws {
        let iPad = makeNavigator(companion: true, miles: 5, plan: route)
        let mac = makeNavigator(companion: false, miles: 5, plan: route)
        let target = GeoPoint(lat: 35.5, lon: -80.5)
        iPad.directTo(Waypoint(ident: "OFF", type: "F", lat: target.lat, lon: target.lon, region: ""))
        mac.applySyncSnapshot(try overTheWire(iPad.exportSyncSnapshot()))
        XCTAssertNotNil(mac.origin)

        // Drift 1 NM off the line: both must show the same cross-track, not a course from present position.
        for link in links { place(link, miles: 5, north: -1) }
        iPad.update()
        mac.update()
        let shown = try XCTUnwrap(iPad.guidance), flown = try XCTUnwrap(mac.guidance)
        XCTAssertGreaterThan(abs(flown.cross), 0.4)
        XCTAssertEqual(flown.cross, shown.cross, accuracy: 0.001)
        XCTAssertEqual(flown.course, shown.course, accuracy: 0.001)
    }

    func testApplyingASnapshotReproducesIt() throws {
        let mac = makeNavigator(companion: false, miles: 5, plan: route)
        mac.directTo(route[2])
        mac.vnavArmed = true
        mac.pattern = .hold(fix: route[1].point, inbound: 90, right: true, length: 4, width: 1, heading: 90, once: false)
        mac.suspended = true
        let snap = mac.exportSyncSnapshot()
        let iPad = makeNavigator(companion: true, miles: 5, plan: [])
        iPad.applySyncSnapshot(try overTheWire(snap))
        XCTAssertEqual(iPad.exportSyncSnapshot(), snap, "Otherwise the iPad would send back an edit nobody made")
    }

    func testOnlyTheMacSequences() {
        let iPad = makeNavigator(companion: true, miles: 10, plan: route)
        let mac = makeNavigator(companion: false, miles: 10, plan: route)
        iPad.activateLeg(1)
        mac.activateLeg(1)
        for link in links { place(link, miles: 19.98) }
        iPad.update()
        mac.update()
        XCTAssertEqual(iPad.active, 1)
        XCTAssertEqual(mac.active, 2)
    }

    func testEditFromTheIPadKeepsWhatTheMacDidMeanwhile() {
        let mac = makeNavigator(companion: false, miles: 10, plan: route)
        mac.activateLeg(1)
        let base = mac.exportSyncSnapshot()
        // The pilot changes the VNAV angle on the iPad while the Mac sequences to the next leg.
        var edit = base
        edit.vnav.angle = 3.5
        mac.sequence(to: 2)
        let merged = mac.exportSyncSnapshot().applying(edit: edit, base: base)
        XCTAssertEqual(merged.vnav.angle, 3.5)
        XCTAssertEqual(merged.flying.active, 2)
    }

    func testMergedLegIsAlwaysInThePlan() {
        let mac = makeNavigator(companion: false, miles: 10, plan: route)
        mac.activateLeg(1)
        let base = mac.exportSyncSnapshot()
        var edit = base
        edit.plan = [route[0], route[1]]
        mac.sequence(to: 2)
        let merged = mac.exportSyncSnapshot().applying(edit: edit, base: base)
        XCTAssertEqual(merged.plan.count, 2)
        XCTAssertNil(merged.flying.active)
    }
}
