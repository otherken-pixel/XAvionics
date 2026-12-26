import XCTest
@testable import XAvionics

final class GarminComplianceTests: XCTestCase {
    func testGTX345VFRToggleRestoresPreviousCode() {
        let first = GTX345Logic.toggleVFR(current: 4521, previous: 1200, showingVFR: false)
        XCTAssertEqual(first.code, 1200)
        XCTAssertEqual(first.previous, 4521)
        XCTAssertTrue(first.showingVFR)

        let second = GTX345Logic.toggleVFR(current: first.code, previous: first.previous, showingVFR: first.showingVFR)
        XCTAssertEqual(second.code, 4521)
        XCTAssertFalse(second.showingVFR)
    }

    func testGTX345CLRShortAndHold() {
        XCTAssertEqual(GTX345Logic.clearShort("452").entry, "45")
        XCTAssertFalse(GTX345Logic.clearShort("452").cancelled)
        XCTAssertTrue(GTX345Logic.clearShort("4").cancelled)
        XCTAssertTrue(GTX345Logic.clearShort("").cancelled)
        XCTAssertEqual(GTX345Logic.clearHold(), "")
    }

    func testGTX345ModeLabelsAndNoPilotGNDKey() {
        XCTAssertEqual(GTX345Logic.modeLabel(1), "SBY")
        XCTAssertEqual(GTX345Logic.selectableModes.map(\.1), ["OFF", "SBY", "ON", "ALT"])
        XCTAssertFalse(GTX345Logic.selectableModes.contains { $0.1 == "GND" })
    }

    func testGTX345TrafficAuralInhibitBelow500AGL() {
        XCTAssertFalse(GTX345Logic.trafficAuralAllowed(radioAltitudeFt: 499))
        XCTAssertFalse(GTX345Logic.trafficAuralAllowed(radioAltitudeFt: nil))
        XCTAssertTrue(GTX345Logic.trafficAuralAllowed(radioAltitudeFt: 500))
    }

    func testGTX345AutoStandbyToAltOnAirborne() {
        XCTAssertTrue(GTX345Logic.shouldAutoSwitchStandbyToAlt(previousOnGround: true, nowOnGround: false, mode: 1))
        XCTAssertFalse(GTX345Logic.shouldAutoSwitchStandbyToAlt(previousOnGround: true, nowOnGround: false, mode: 3))
        XCTAssertFalse(GTX345Logic.shouldAutoSwitchStandbyToAlt(previousOnGround: false, nowOnGround: false, mode: 1))
    }

    func testGFC500IASClampFloorIs77() {
        XCTAssertEqual(XPlaneLink.clampIAS(70, vne: 204), 77)
        XCTAssertEqual(XPlaneLink.clampVS(40), 0)
    }

    @MainActor
    func testLVLCommandsZeroVerticalSpeed() {
        let d = UserDefaults.standard
        let prevBench = d.object(forKey: "bench")
        let prevBenchFly = d.object(forKey: "benchFly")
        defer {
            if let prevBench { d.set(prevBench, forKey: "bench") } else { d.removeObject(forKey: "bench") }
            if let prevBenchFly { d.set(prevBenchFly, forKey: "benchFly") } else { d.removeObject(forKey: "benchFly") }
        }
        d.set(true, forKey: "bench")
        d.set(false, forKey: "benchFly")

        let link = XPlaneLink()
        defer { link.stop() }
        link.start(host: "")
        link.seedOfflineValues([
            .altitude: 3000, .verticalSpeed: 400, .selectedVerticalSpeed: 400,
            .autopilot: 0, .yawDamper: 0, .director: 0, .rollMode: 0
        ])
        link.levelFlight()
        XCTAssertTrue(link.lvlActive)
        XCTAssertEqual(link.values[.selectedVerticalSpeed], 0)
        XCTAssertEqual(link.values[.vsMode], 2)
        XCTAssertNotEqual(link.values[.altitudeMode], 2)
    }

    @MainActor
    func testVSEngageUsesCurrentVerticalSpeed() {
        let d = UserDefaults.standard
        let prevBench = d.object(forKey: "bench")
        defer { if let prevBench { d.set(prevBench, forKey: "bench") } else { d.removeObject(forKey: "bench") } }
        d.set(true, forKey: "bench")

        let link = XPlaneLink()
        defer { link.stop() }
        link.start(host: "")
        link.seedOfflineValues([
            .altitude: 3000, .selectedAltitude: 5000, .verticalSpeed: 0,
            .selectedVerticalSpeed: 0, .vsMode: 0, .director: 1
        ])
        link.engageVSAtCurrentRate()
        XCTAssertEqual(link.values[.selectedVerticalSpeed], 0)
    }
}
