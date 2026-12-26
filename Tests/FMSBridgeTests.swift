import XCTest
@testable import XAvionics

/// The X-Plane FMS bridge must never lose the pilot's plan.
@MainActor
final class FMSBridgeTests: XCTestCase {
    private let a = NavigatorTests.waypoint("A", 0, type: "A")
    private let b = NavigatorTests.waypoint("B", 20)
    private let c = NavigatorTests.waypoint("C", 40)

    private func packet(_ plan: [Waypoint], active: Int? = nil) -> XPlaneFMSPacket {
        XPlaneFMSBridge.makeOutboundPacket(plan: plan, active: active)
    }

    /// An approach with its missed approach after the en route part.
    private var approachPlan: [Waypoint] {
        var faf = NavigatorTests.waypoint("FAF", 60)
        faf.leg = LegInfo(kind: .approach, name: "RNAV 02")
        faf.leg?.role = .faf
        faf.leg?.altitude = 2000
        var map = NavigatorTests.waypoint("RW02", 65)
        map.leg = LegInfo(kind: .approach, name: "RNAV 02")
        map.leg?.role = .map
        var missed = NavigatorTests.waypoint("MISSD", 75)
        missed.leg = LegInfo(kind: .approach, name: "RNAV 02")
        missed.leg?.missed = true
        return [a, b, faf, map, missed]
    }

    func testEmptyXPlanePlanNeverClearsOurs() {
        let ours = packet([a, b, c], active: 1)
        XCTAssertEqual(FMSInboundAction.decide(packet([]), ours: ours, inSync: false), .keepOurs(push: true))
        XCTAssertEqual(FMSInboundAction.decide(packet([]), ours: ours, inSync: true), .keepOurs(push: false))
        XCTAssertEqual(FMSInboundAction.decide(packet([]), ours: packet([]), inSync: false), .keepOurs(push: false))
    }

    func testConflictingPlansGoToReview() {
        let theirs = packet([a, c])
        XCTAssertEqual(FMSInboundAction.decide(theirs, ours: packet([a, b, c]), inSync: false), .queueForReview)
        XCTAssertEqual(FMSInboundAction.decide(theirs, ours: packet([]), inSync: false), .adopt)
        XCTAssertEqual(FMSInboundAction.decide(theirs, ours: packet([a, b, c]), inSync: true), .adopt)
    }

    func testSequencingInXPlaneIsNotARouteChange() {
        let action = FMSInboundAction.decide(packet([a, b, c], active: 2), ours: packet([a, b, c], active: 1),
                                             inSync: true)
        XCTAssertEqual(action, .followLeg(2))
    }

    func testActiveIndexStaysInsideTheWaypointsSent() {
        let plan = approachPlan
        let flyingMissed = packet(plan, active: 4)
        XCTAssertEqual(flyingMissed.waypoints.count, 4)
        XCTAssertEqual(flyingMissed.active, 3)
        XCTAssertEqual(packet(plan, active: 2).active, 2)
        XCTAssertNil(packet([], active: nil).active)
    }

    func testEditInXPlaneKeepsTheApproach() {
        let nav = Navigator()
        nav.plan = approachPlan
        nav.active = 1
        // X-Plane adds a waypoint before the approach, and its own names for the rest.
        var items = packet(approachPlan).waypoints
        let extra = NavigatorTests.waypoint("NEW", 40)
        items.insert(XPlaneFMSWaypoint(ident: "NEW", type: 11, lat: extra.lat, lon: extra.lon, alt: 0), at: 2)
        nav.applySyncedXPlanePlan(items, activeIndex: 1)

        XCTAssertEqual(nav.plan.map(\.ident), ["A", "B", "NEW", "FAF", "RW02", "MISSD"])
        XCTAssertEqual(nav.plan[3].leg?.role, .faf)
        XCTAssertNil(nav.plan[3].target, "A published altitude is not a pilot-entered one")
        XCTAssertEqual(nav.plan[5].leg?.missed, true)
        XCTAssertEqual(nav.active, 1)
    }

    func testDeletingTheApproachInXPlaneRemovesItsMissedApproach() {
        let nav = Navigator()
        nav.plan = approachPlan
        nav.applySyncedXPlanePlan(Array(packet(approachPlan).waypoints.prefix(2)), activeIndex: 1)
        XCTAssertEqual(nav.plan.map(\.ident), ["A", "B"])
    }

    func testConflictingPlanIsQueuedOnceAndOursStays() {
        let nav = Navigator()
        nav.plan = [a, b, c]
        let before = nav.pendingImports.count
        nav.queueXPlanePlanForReview(packet([a, c]).waypoints)
        nav.queueXPlanePlanForReview(packet([c, a]).waypoints)
        XCTAssertEqual(nav.plan.map(\.ident), ["A", "B", "C"])
        XCTAssertEqual(nav.pendingImports.count, before + 1)
        XCTAssertEqual(nav.pendingImports.first?.waypoints.map(\.ident), ["C", "A"])
        if let id = nav.pendingImports.first?.id { nav.discardImport(id) }
    }
}
