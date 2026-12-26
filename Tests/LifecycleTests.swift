import XCTest
@testable import XAvionics

/// Push-to-talk, returning to the app, and keeping the trainer away from the real flight plan.
@MainActor
final class LifecycleTests: XCTestCase {
    private func startBench(_ link: XPlaneLink) {
        UserDefaults.standard.set(true, forKey: "bench")
        link.start(host: "")
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: "bench")
        UserDefaults.standard.removeObject(forKey: "livePlan")
        super.tearDown()
    }

    func testLettingGoBeforeTheMicrophoneOpensCancelsIt() {
        let atc = ATCEngine()
        let first = atc.beginMicStart()
        XCTAssertNotNil(first)
        XCTAssertNil(atc.beginMicStart(), "A second press must not open a second microphone")
        atc.cancelMicStart()
        XCTAssertFalse(atc.isCurrentMicStart(first ?? 0))

        let second = atc.beginMicStart() ?? 0
        atc.finishMicStart(first ?? 0)
        XCTAssertTrue(atc.isCurrentMicStart(second), "An abandoned start must not end the new one")
        atc.finishMicStart(second)
        XCTAssertFalse(atc.isStartingMic)
    }

    func testReturningToTheAppKeepsTheTrainerRunning() {
        let link = XPlaneLink()
        var changes: [Bool] = []
        link.onBenchStateChange = { changes.append($0) }
        startBench(link)
        link.seedOfflineValues([.altitude: 4321])
        link.resume(host: "")
        XCTAssertEqual(changes, [true])
        XCTAssertEqual(link.values[.altitude], 4321)

        link.stop()
        link.resume(host: "")
        XCTAssertEqual(changes, [true, false, true], "After a real stop it has to start again")
        link.stop()
    }

    func testTrainingLeavesTheRealPlanAlone() {
        let route = [NavigatorTests.waypoint("A", 0, type: "A"), NavigatorTests.waypoint("B", 20)]
        let link = XPlaneLink(), nav = Navigator(), sim = FlightSimulator(), atc = ATCEngine()
        nav.link = link
        nav.plan = route
        nav.active = 1
        nav.save()
        atc.attach(link: link, navigator: nav, simulator: sim)

        // Picked while connected to X-Plane.
        atc.loadScenario(FlightScenario.all[0])
        XCTAssertEqual(nav.plan, route)
        XCTAssertTrue(atc.needsLoadInTrainer)

        link.onBenchStateChange = { _ in }
        startBench(link)
        atc.restartCurrentScenario()
        nav.loadScenarioPlan([NavigatorTests.waypoint("TRN1", 0), NavigatorTests.waypoint("TRN2", 9)], destination: "KGSP")
        atc.loadScenario(FlightScenario.all[1])   // A second scenario must not put the first one's route aside.
        nav.restoreLivePlan()
        XCTAssertEqual(nav.plan, route)
        XCTAssertEqual(nav.active, 1, "The leg being flown comes back too")
        XCTAssertFalse(atc.needsLoadInTrainer)
        atc.trainerEnded()
        XCTAssertTrue(atc.needsLoadInTrainer, "Training again has to load the route again")

        nav.plan = []
        nav.restoreLivePlan()
        XCTAssertEqual(nav.plan, [], "Restored once only")
        link.stop()
        sim.stopLoop()
    }
}
