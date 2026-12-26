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

        // A newly entered code while the VFR latch is stale must become the saved code.
        let afterNew = GTX345Logic.toggleVFR(current: 3344, previous: 4521, showingVFR: false)
        XCTAssertEqual(afterNew.code, 1200)
        XCTAssertEqual(afterNew.previous, 3344)
    }

    func testGTX345OctalSquawkRejectsEightAndNine() {
        XCTAssertEqual(GTX345Logic.appendDigit("", 0), "0")
        XCTAssertEqual(GTX345Logic.appendDigit("12", 7), "127")
        XCTAssertEqual(GTX345Logic.appendDigit("12", 8), "12")
        XCTAssertEqual(GTX345Logic.appendDigit("12", 9), "12")
        XCTAssertEqual(GTX345Logic.appendDigit("4521", 3), "4521")

        XCTAssertEqual(GTX345Logic.eightNinePress(up: true, squawkEntryActive: true), .ignoredDuringSquawkEntry)
        XCTAssertEqual(GTX345Logic.eightNinePress(up: false, squawkEntryActive: true), .ignoredDuringSquawkEntry)
        XCTAssertEqual(GTX345Logic.eightNinePress(up: true, squawkEntryActive: false), .stepMenu(-1))
        XCTAssertEqual(GTX345Logic.eightNinePress(up: false, squawkEntryActive: false), .stepMenu(1))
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
        XCTAssertNil(GTX345Logic.onGroundState(radioAltitudeFt: nil, groundSpeedKt: nil))
        XCTAssertEqual(GTX345Logic.onGroundState(radioAltitudeFt: 0, groundSpeedKt: 0), true)
        XCTAssertEqual(GTX345Logic.onGroundState(radioAltitudeFt: 800, groundSpeedKt: 120), false)
    }

    func testHoldPressLatchDoesNotSwallowNextPressAfterCancelledRelease() {
        var latch = HoldPressLatch()
        latch.touchBegan()
        latch.holdCompleted()
        latch.touchEnded() // touch lifted outside the control; button action never ran
        XCTAssertTrue(latch.consumed)

        latch.touchBegan()
        XCTAssertFalse(latch.consumeHoldRelease())
    }

    func testHoldPressLatchIgnoresReleaseAfterHold() {
        var latch = HoldPressLatch()
        latch.touchBegan()
        latch.holdCompleted()
        XCTAssertTrue(latch.consumeHoldRelease())
        latch.touchBegan()
        XCTAssertFalse(latch.consumeHoldRelease())
    }

    func testEnvelopeDisconnectRetriesWhileAutopilotStaysOn() {
        let first = XPlaneLink.envelopeDisconnect(apOn: true, pitch: 55, roll: 0, toneLatched: false)
        XCTAssertTrue(first.commandDisconnect)
        XCTAssertTrue(first.startTone)
        XCTAssertTrue(first.toneLatched)

        // Dropped disconnect: AP still on and still outside the envelope.
        let retry = XPlaneLink.envelopeDisconnect(apOn: true, pitch: 55, roll: 0, toneLatched: first.toneLatched)
        XCTAssertTrue(retry.commandDisconnect)
        XCTAssertFalse(retry.startTone)

        // Attitude recovers while AP is still on; a later excursion must disconnect again.
        let recovered = XPlaneLink.envelopeDisconnect(apOn: true, pitch: 10, roll: 0, toneLatched: retry.toneLatched)
        XCTAssertFalse(recovered.commandDisconnect)
        XCTAssertFalse(recovered.toneLatched)

        let again = XPlaneLink.envelopeDisconnect(apOn: true, pitch: 0, roll: 80, toneLatched: recovered.toneLatched)
        XCTAssertTrue(again.commandDisconnect)
        XCTAssertTrue(again.startTone)
    }

    func testPFTFailureLatchesForTheRestOfTheWindow() {
        XCTAssertTrue(XPlaneLink.latchedPFTFailure(previouslyFailed: false, inWindow: true,
                                                   servoFailed: true, ahrsFailed: false))
        XCTAssertTrue(XPlaneLink.latchedPFTFailure(previouslyFailed: true, inWindow: true,
                                                   servoFailed: false, ahrsFailed: false))
        XCTAssertFalse(XPlaneLink.latchedPFTFailure(previouslyFailed: false, inWindow: true,
                                                    servoFailed: false, ahrsFailed: false))
        XCTAssertFalse(XPlaneLink.latchedPFTFailure(previouslyFailed: false, inWindow: false,
                                                    servoFailed: true, ahrsFailed: true))
    }

    func testWrapIndexNeverGoesNegative() {
        XCTAssertEqual(GTX345Logic.wrapIndex(-1, count: 5), 4)
        XCTAssertEqual(GTX345Logic.wrapIndex(-7, count: 5), 3)
        XCTAssertEqual(GTX345Logic.wrapIndex(6, count: 5), 1)
    }

    func testGFC500IASClampFloorIs77() {
        XCTAssertEqual(XPlaneLink.clampIAS(70, vne: 204), 77)
        XCTAssertEqual(XPlaneLink.clampVS(40), 0)
    }

    @MainActor
    func testPFTFailureStaysLatchedIfFlagsRecoverInWindow() {
        let d = UserDefaults.standard
        let prevBench = d.object(forKey: "bench")
        defer { if let prevBench { d.set(prevBench, forKey: "bench") } else { d.removeObject(forKey: "bench") } }
        d.set(true, forKey: "bench")

        let link = XPlaneLink()
        defer { link.stop() }
        link.start(host: "")
        link.seedOfflineValues([.failServo: 6, .failAhars: 0, .autopilot: 0])
        link.evaluateOfflineProtections()
        XCTAssertTrue(link.pftFailed)

        link.setOfflineValue(.failServo, 0)
        link.evaluateOfflineProtections()
        XCTAssertTrue(link.pftFailed)
    }

    @MainActor
    func testEnvelopeDisconnectsAgainAfterAttitudeRecoversWithAPStillOn() {
        let d = UserDefaults.standard
        let prevBench = d.object(forKey: "bench")
        defer { if let prevBench { d.set(prevBench, forKey: "bench") } else { d.removeObject(forKey: "bench") } }
        d.set(true, forKey: "bench")

        let link = XPlaneLink()
        defer { link.stop() }
        link.start(host: "")
        link.seedOfflineValues([.autopilot: 1, .yawDamper: 1, .pitch: 55, .roll: 0])
        link.evaluateOfflineProtections()
        XCTAssertEqual(link.values[.autopilot], 0)

        // Simulate a dropped live disconnect: AP still engaged after attitude recovers, then exceeds again.
        link.setOfflineValue(.autopilot, 1)
        link.setOfflineValue(.pitch, 10)
        link.evaluateOfflineProtections()
        XCTAssertEqual(link.values[.autopilot], 1)

        link.setOfflineValue(.pitch, 60)
        link.evaluateOfflineProtections()
        XCTAssertEqual(link.values[.autopilot], 0)
        XCTAssertTrue(link.apAbnormalDisconnect)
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
        XCTAssertTrue(link.gfcStatus.lvlAnnunciatorLit)
        XCTAssertEqual(link.values[.selectedVerticalSpeed], 0)
        XCTAssertEqual(link.values[.vsMode], 2)
        XCTAssertNotEqual(link.values[.altitudeMode], 2)
        // Duo previously required ALT hold, which LVL never engages, so the lamp stayed dark.
        XCTAssertFalse((link.values[.altitudeMode] ?? 0) >= 2)

        // LVL while VS is already active must keep VS on and command 0 FPM.
        link.seedOfflineValues([
            .altitude: 3000, .verticalSpeed: 0, .selectedVerticalSpeed: 500,
            .autopilot: 1, .yawDamper: 1, .director: 1, .rollMode: 2, .vsMode: 2
        ])
        link.levelFlight()
        XCTAssertTrue(link.lvlActive)
        XCTAssertTrue(link.gfcStatus.lvlAnnunciatorLit)
        XCTAssertEqual(link.values[.vsMode], 2)
        XCTAssertEqual(link.values[.selectedVerticalSpeed], 0)
        XCTAssertNotEqual(link.values[.altitudeMode], 2)
    }

    func testGI275BatteryCountdownUsesElapsedMinutes() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        XCTAssertEqual(GI275Battery.minutesLeft(onBattery: false, started: start, now: start), 60)
        XCTAssertEqual(GI275Battery.minutesLeft(onBattery: true, started: nil, now: start), 60)
        XCTAssertEqual(GI275Battery.minutesLeft(onBattery: true, started: start, now: start), 60)
        XCTAssertEqual(GI275Battery.minutesLeft(onBattery: true, started: start,
                                                now: start.addingTimeInterval(15 * 60)), 45)
        XCTAssertEqual(GI275Battery.minutesLeft(onBattery: true, started: start,
                                                now: start.addingTimeInterval(61 * 60)), 0)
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
