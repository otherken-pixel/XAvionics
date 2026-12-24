import XCTest
import SwiftUI
@testable import XAvionics

final class XAvionicsTests: XCTestCase {

    // MARK: - NavMath

    func testGeoPointDistanceAndBearingRoundTrip() {
        let kuza = GeoPoint(lat: 34.9878, lon: -81.0572)
        let dest = kuza.moved(10.0, course: 90.0)
        XCTAssertEqual(kuza.distance(to: dest), 10.0, accuracy: 0.02)
        XCTAssertEqual(kuza.bearing(to: dest), 90.0, accuracy: 0.2)
    }

    func testGeoPointTrackCrossTrackAndRemaining() {
        let to = GeoPoint(lat: 35.10, lon: -81.00)
        // Position 5 NM south of `to` and 1 NM east (right of north-bound 360° course)
        let abeam = to.moved(5.0, course: 180.0)
        let ship = abeam.moved(1.0, course: 90.0)
        let t = ship.track(to: to, inbound: 0.0)
        XCTAssertEqual(t.remaining, 5.0, accuracy: 0.05)
        XCTAssertEqual(t.cross, 1.0, accuracy: 0.05)
    }

    func testNormalizedAngleWrapping() {
        XCTAssertEqual(normalized(-10), 350, accuracy: 1e-9)
        XCTAssertEqual(normalized(370), 10, accuracy: 1e-9)
        XCTAssertEqual(normalized(0), 0, accuracy: 1e-9)
    }

    // MARK: - Procedures & RF/AF Arcs

    func testProcedureTitles() {
        XCTAssertEqual(AirportProcedures.title("I18L"), "ILS 18L")
        XCTAssertEqual(AirportProcedures.title("R18CY"), "RNAV Y 18C")
        XCTAssertEqual(AirportProcedures.title("VIS-RW02"), "VISUAL RW02")
    }

    func testArcPointsRightAndLeftTurn() {
        let center = GeoPoint(lat: 35.0, lon: -81.0)
        let from = center.moved(5.0, course: 0.0)
        let toRight = center.moved(5.0, course: 90.0)
        let ptsRight = AirportProcedures.arcPoints(from: from, to: toRight, center: center, right: true, stepDeg: 5.0)
        XCTAssertGreaterThanOrEqual(ptsRight.count, 16)
        for p in ptsRight {
            XCTAssertEqual(center.distance(to: p), 5.0, accuracy: 0.05)
        }

        let toLeft = center.moved(5.0, course: 270.0)
        let ptsLeft = AirportProcedures.arcPoints(from: from, to: toLeft, center: center, right: false, stepDeg: 5.0)
        XCTAssertGreaterThanOrEqual(ptsLeft.count, 16)
        for p in ptsLeft {
            XCTAssertEqual(center.distance(to: p), 5.0, accuracy: 0.05)
        }
    }

    // MARK: - VNAV & Cold Temp Compensation

    @MainActor
    func testColdTemperatureCompensation() {
        let nav = Navigator()
        nav.tempCompEnabled = true
        nav.destTempC = -20
        // At -20°C (35°C below ISA), 2000 ft above field elev should add ~280 ft
        let comp = nav.compensatedAltitude(2666, fieldElevation: 666)
        XCTAssertGreaterThan(comp, 2900)
        XCTAssertLessThan(comp, 3000)

        // Disabled or positive OAT should return published altitude unchanged
        nav.destTempC = 10
        XCTAssertEqual(nav.compensatedAltitude(2666, fieldElevation: 666), 2666)
    }

    func testConstraintLabels() {
        XCTAssertEqual(Constraint(kind: .at, altitude: 3000, floor: nil).label, "3000 ft")
        XCTAssertEqual(Constraint(kind: .above, altitude: 3000, floor: nil).label, "≥3000 ft")
        XCTAssertEqual(Constraint(kind: .below, altitude: 5000, floor: nil).label, "≤5000 ft")
        XCTAssertEqual(Constraint(kind: .between, altitude: 5000, floor: 3000).label, "3000–5000 ft")
    }

    // MARK: - X-Plane UDP Protocol

    func testRREFParseRoundTrip() {
        var packet = Data("RREF,".utf8)
        let pairs: [(DataRef, Float)] = [(.altitude, 4500.5), (.airspeed, 142.0), (.heading, 270.0)]
        for (ref, val) in pairs {
            var idx = ref.rawValue.littleEndian
            var bits = val.bitPattern.littleEndian
            withUnsafeBytes(of: &idx) { packet.append(contentsOf: $0) }
            withUnsafeBytes(of: &bits) { packet.append(contentsOf: $0) }
        }
        let parsed = RREF.parse(packet)
        XCTAssertEqual(parsed[.altitude] ?? 0, 4500.5, accuracy: 0.01)
        XCTAssertEqual(parsed[.airspeed] ?? 0, 142.0, accuracy: 0.01)
        XCTAssertEqual(parsed[.heading] ?? 0, 270.0, accuracy: 0.01)
    }

    func testDREFWritePacketLength() {
        let packet = RREF.write(.headingBug, value: 180.0)
        XCTAssertEqual(packet.count, 509) // 5 ("DREF\0") + 4 (float) + 500 (path)
        XCTAssertTrue(packet.starts(with: Data("DREF\0".utf8)))
    }

    // MARK: - GeoPDF Chart Georeferencing

    func testChartGeoReferenceAffineMapping() throws {
        let bbox = CGRect(x: 50, y: 100, width: 400, height: 600)
        let gpts: [(lat: Double, lon: Double)] = [
            (35.0, -81.2), // bottom-left
            (35.2, -81.2), // top-left
            (35.2, -81.0), // top-right
            (35.0, -81.0), // bottom-right
        ]
        let lpts: [(Double, Double)] = [(0, 0), (0, 1), (1, 1), (1, 0)]
        let geo = try XCTUnwrap(ChartGeoReference(bbox: bbox, gpts: gpts, lpts: lpts))

        // Center of box
        let mid = try XCTUnwrap(geo.pdfPoint(lat: 35.1, lon: -81.1))
        XCTAssertEqual(mid.x, 250, accuracy: 0.1)
        XCTAssertEqual(mid.y, 400, accuracy: 0.1)

        // Point outside chart bounds returns nil
        XCTAssertNil(geo.pdfPoint(lat: 36.0, lon: -81.1))

        // True north heading should point straight up (rotation ~0 rad)
        let rotN = geo.pdfRotation(at: GeoPoint(lat: 35.1, lon: -81.1), trueHeading: 0)
        XCTAssertEqual(Double(rotN), 0.0, accuracy: 0.02)
        // True east heading should point right (+pi/2 rad)
        let rotE = geo.pdfRotation(at: GeoPoint(lat: 35.1, lon: -81.1), trueHeading: 90)
        XCTAssertEqual(Double(rotE), .pi / 2, accuracy: 0.02)
    }

    // MARK: - Aircraft Profiles

    func testAircraftProfilesAreValid() {
        XCTAssertEqual(AircraftProfile.all.count, 5)
        for profile in AircraftProfile.all {
            XCTAssertGreaterThan(profile.fuelFullGal, profile.fuelTabsGal)
            XCTAssertGreaterThan(profile.vy, profile.vx)
            XCTAssertGreaterThan(profile.vx, profile.vr)
            XCTAssertGreaterThan(profile.glideRatio, 5.0)
            XCTAssertGreaterThan(profile.cruiseIAS, Double(profile.vy))
        }
    }

    // MARK: - Smart Glide & GTN 650Xi Parity

    func testSmartGlideDistanceMath() {
        // 6,076.12 ft AGL at 10:1 glide ratio in zero wind = 10.0 NM
        let stillAir = SmartGlide.glideDistanceNM(aglFt: 6076.12, glideRatio: 10.0, vgKt: 100.0,
                                                  courseTrue: 360.0, windFromTrue: 360.0, windKt: 0.0)
        XCTAssertEqual(stillAir, 10.0, accuracy: 0.05)

        // 20 kt direct headwind reduces groundspeed to 80 kt -> 8.0 NM
        let headwind = SmartGlide.glideDistanceNM(aglFt: 6076.12, glideRatio: 10.0, vgKt: 100.0,
                                                  courseTrue: 360.0, windFromTrue: 360.0, windKt: 20.0)
        XCTAssertEqual(headwind, 8.0, accuracy: 0.05)

        // 20 kt direct tailwind increases groundspeed to 120 kt -> 12.0 NM
        let tailwind = SmartGlide.glideDistanceNM(aglFt: 6076.12, glideRatio: 10.0, vgKt: 100.0,
                                                  courseTrue: 360.0, windFromTrue: 180.0, windKt: 20.0)
        XCTAssertEqual(tailwind, 12.0, accuracy: 0.05)
    }

    func testSmartGlideBestRunwayWindFavorsHeadwindEnd() throws {
        // Wind 210° at 15 kt on Runway 02/20 should pick RWY 20 with strong headwind & small right crosswind
        let wind = try XCTUnwrap(SmartGlide.bestRunwayWind(ends: "02/20", windFromMag: 210, windKt: 15))
        XCTAssertEqual(wind.favoredEnd, "20")
        XCTAssertGreaterThan(wind.headwindKt, 13)
        XCTAssertEqual(wind.crosswindKt, 3)
        XCTAssertTrue(wind.crosswindFromRight)
    }

    func testGTNDegreesMinutesCoordinateFormat() {
        let formatted = GTNView.formatDegreesMinutes(lat: 34.9878, lon: -81.0572)
        XCTAssertTrue(formatted.contains("N 34°59.27'"))
        XCTAssertTrue(formatted.contains("W 081°03.43'"))
    }

    @MainActor
    func testApproachLoadPreservesDestinationAirportUntilActivated() {
        let nav = Navigator()
        let dep = Waypoint(ident: "KCLT", type: "A", lat: 35.214, lon: -80.943, region: "K7")
        let dest = Waypoint(ident: "KUZA", type: "A", lat: 34.988, lon: -81.057, region: "K7")
        nav.plan = [dep, dest]

        var iafLeg = LegInfo(kind: .approach, name: "RNAV 02")
        iafLeg.role = .iaf
        let iaf = Waypoint(ident: "ZORRO", type: "F", lat: 34.85, lon: -81.10, region: "K7", leg: iafLeg)
        var mapLeg = LegInfo(kind: .approach, name: "RNAV 02")
        mapLeg.role = .map
        let rwy = Waypoint(ident: "RW02", type: "F", lat: 34.98, lon: -81.06, region: "K7", leg: mapLeg)

        nav.load([iaf, rwy], kind: .approach, airport: dest)
        // Pilot's Guide p. 3-144: Loading without activating must NOT remove destination airport KUZA!
        XCTAssertTrue(nav.plan.contains(where: { $0.ident == "KUZA" && $0.leg == nil }))
        XCTAssertEqual(nav.plan.count, 4)
    }

    // MARK: - G500 TXi PFD & EIS Parity

    func testStandardRateBankAngleFormula() throws {
        // Pilot's Guide §2.3 (p. 2-11): hidden below 60 kt, atan(TAS / 364), capped at 30° >= 210 kt
        XCTAssertNil(PFDView.standardRateBankAngle(tasKt: 55))
        let at140 = try XCTUnwrap(PFDView.standardRateBankAngle(tasKt: 140))
        XCTAssertEqual(at140, atan(140.0 / 364.0) * 180.0 / .pi, accuracy: 0.05)
        let at250 = try XCTUnwrap(PFDView.standardRateBankAngle(tasKt: 250))
        XCTAssertEqual(at250, 30.0, accuracy: 0.001)
    }

    @MainActor
    func testEISLeanAssistUpdatesRisingPeak() {
        let computer = EngineComputer()
        computer.lean(.rop)
        // Initial peak on cyl 1 at 1450°F, then drops 8°F -> peaked
        computer.updateLeanPeaks(egt: [1450, 1400, 1400, 1400, 1400, 1400], mode: .rop)
        computer.updateLeanPeaks(egt: [1442, 1400, 1400, 1400, 1400, 1400], mode: .rop)
        XCTAssertEqual(computer.peaked, [0])
        XCTAssertEqual(computer.peaks[0], 1450)
        // Pilot's Guide §8.5.2 (p. 8-16): If EGT later climbs higher, saddle/peak must adjust upward!
        computer.updateLeanPeaks(egt: [1475, 1400, 1400, 1400, 1400, 1400], mode: .rop)
        XCTAssertEqual(computer.peaks[0], 1475)
    }

    // MARK: - GFC 500 (Cirrus SR22 AFMS) Autopilot & Protections Parity

    func testGFC500PitchWheelClamping() {
        // AFMS §7 (p. 7-4–7-5): VS -2000..+2000 FPM (100 FPM steps), IAS 77..Vne-10 KIAS, ALT ±200 ft (10 ft steps)
        XCTAssertEqual(XPlaneLink.clampVS(-2500), -2000)
        XCTAssertEqual(XPlaneLink.clampVS(2600), 2000)
        XCTAssertEqual(XPlaneLink.clampVS(760), 800)

        XCTAssertEqual(XPlaneLink.clampIAS(65, vne: 204), 77)
        XCTAssertEqual(XPlaneLink.clampIAS(202, vne: 204), 194)
        XCTAssertEqual(XPlaneLink.clampIAS(115, vne: 204), 115)

        XCTAssertEqual(XPlaneLink.clampAltHoldNudge(current: 3000, base: 3000, delta: 10), 3010)
        XCTAssertEqual(XPlaneLink.clampAltHoldNudge(current: 3190, base: 3000, delta: 50), 3200)
        XCTAssertEqual(XPlaneLink.clampAltHoldNudge(current: 2810, base: 3000, delta: -50), 2800)
    }

    func testGFC500ESPThresholdsAndRollHysteresis() {
        // Nominal cruise: ESP inactive
        let nominal = XPlaneLink.evaluateESP(pitch: 4, roll: 20, ias: 140, agl: 2000, prevRollSide: 0)
        XCTAssertFalse(nominal.active)

        // Roll engages > 45° and holds until back inside 30° on that side (AFMS Fig. 7-1 & 7-2)
        let rightEngage = XPlaneLink.evaluateESP(pitch: 2, roll: 46, ias: 140, agl: 2000, prevRollSide: 0)
        XCTAssertTrue(rightEngage.active)
        XCTAssertEqual(rightEngage.rollSide, 1)
        XCTAssertEqual(rightEngage.reason, "ROLL")

        let rightHold = XPlaneLink.evaluateESP(pitch: 2, roll: 34, ias: 140, agl: 2000, prevRollSide: 1)
        XCTAssertTrue(rightHold.active)
        XCTAssertEqual(rightHold.rollSide, 1)

        let rightClear = XPlaneLink.evaluateESP(pitch: 2, roll: 29, ias: 140, agl: 2000, prevRollSide: 1)
        XCTAssertFalse(rightClear.active)
        XCTAssertEqual(rightClear.rollSide, 0)

        // Pitch +23° / -15°, High speed > 201 kt, Low speed < 72 kt only > 200 ft AGL
        XCTAssertEqual(XPlaneLink.evaluateESP(pitch: 24, roll: 0, ias: 110, agl: 2000, prevRollSide: 0).reason, "PITCH")
        XCTAssertEqual(XPlaneLink.evaluateESP(pitch: -16, roll: 0, ias: 140, agl: 2000, prevRollSide: 0).reason, "PITCH")
        XCTAssertEqual(XPlaneLink.evaluateESP(pitch: 0, roll: 0, ias: 202, agl: 2000, prevRollSide: 0).reason, "HIGH SPD")
        XCTAssertEqual(XPlaneLink.evaluateESP(pitch: 0, roll: 0, ias: 70, agl: 500, prevRollSide: 0).reason, "LOW SPD")
        XCTAssertFalse(XPlaneLink.evaluateESP(pitch: 0, roll: 0, ias: 70, agl: 150, prevRollSide: 0).active)

        // Outside ±50° pitch or ±75° roll engagement envelope: ESP inactive
        XCTAssertFalse(XPlaneLink.evaluateESP(pitch: 55, roll: 0, ias: 110, agl: 2000, prevRollSide: 0).active)
        XCTAssertFalse(XPlaneLink.evaluateESP(pitch: 0, roll: 80, ias: 140, agl: 2000, prevRollSide: 0).active)
    }

    func testGFC500SpeedProtectionHysteresis() {
        // AFMS §7 (p. 7-1–7-2): MINSPD <=77 / >82 kt; MAXSPD >=Vne-10 (194) / <186 kt
        XCTAssertTrue(XPlaneLink.evaluateSpeedProtection(ias: 77, vne: 204, apOn: true, prevMin: false, prevMax: false).minSpd)
        XCTAssertTrue(XPlaneLink.evaluateSpeedProtection(ias: 80, vne: 204, apOn: true, prevMin: true, prevMax: false).minSpd)
        XCTAssertFalse(XPlaneLink.evaluateSpeedProtection(ias: 83, vne: 204, apOn: true, prevMin: true, prevMax: false).minSpd)

        XCTAssertTrue(XPlaneLink.evaluateSpeedProtection(ias: 194, vne: 204, apOn: true, prevMin: false, prevMax: false).maxSpd)
        XCTAssertTrue(XPlaneLink.evaluateSpeedProtection(ias: 190, vne: 204, apOn: true, prevMin: false, prevMax: true).maxSpd)
        XCTAssertFalse(XPlaneLink.evaluateSpeedProtection(ias: 185, vne: 204, apOn: true, prevMin: false, prevMax: true).maxSpd)

        let apOff = XPlaneLink.evaluateSpeedProtection(ias: 70, vne: 204, apOn: false, prevMin: true, prevMax: false)
        XCTAssertFalse(apOff.minSpd)
        XCTAssertFalse(apOff.maxSpd)
    }

    @MainActor
    func testGFC500APAutoEngagesYDAndAPDiscClearsBoth() {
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

        // Engaging AP automatically engages Yaw Damper (AFMS §4 p. 4-2)
        link.press(.autopilot)
        XCTAssertTrue(link.isOn(.autopilot))
        XCTAssertTrue(link.isOn(.yawDamper))

        // Pressing GMC AP key disengages AP but leaves YD engaged
        link.press(.autopilot)
        XCTAssertFalse(link.isOn(.autopilot))
        XCTAssertTrue(link.isOn(.yawDamper))

        // Re-engage AP, then press Yoke AP DISC -> disconnects BOTH AP and YD
        link.press(.autopilot)
        link.press(.apDisconnect)
        XCTAssertFalse(link.isOn(.autopilot))
        XCTAssertFalse(link.isOn(.yawDamper))
        XCTAssertNotNil(link.apDisconnected)
        XCTAssertNotNil(link.ydDisconnected)

        // Second press of Yoke AP DISC silences & clears disconnect alerts (AFMS §3 p. 3-3)
        link.press(.apDisconnect)
        XCTAssertNil(link.apDisconnected)
        XCTAssertNil(link.ydDisconnected)

        // Blue LVL engages AP+YD in wings-level / zero-VS; TRK cancels LVL
        link.levelFlight()
        XCTAssertTrue(link.lvlActive)
        XCTAssertTrue(link.isOn(.autopilot))
        XCTAssertTrue(link.isOn(.yawDamper))
        link.toggleTrackMode()
        XCTAssertFalse(link.lvlActive)
        XCTAssertTrue(link.trackMode)
    }

    // MARK: - Menu Shortcut Uniqueness (prevents macOS UIMenuBuilder launch crash)

    @MainActor
    func testCockpitCommandShortcutsAreUnique() {
        let commands = CockpitCommands(link: XPlaneLink(), navigator: Navigator())
        var seen: [String: String] = [:]
        for s in commands.shortcuts {
            let sig = "\(s.keyLabel)|shift:\(s.shift)"
            XCTAssertNil(seen[sig], "Duplicate CockpitCommands shortcut \(sig): '\(s.title)' collides with '\(seen[sig] ?? "")'")
            seen[sig] = s.title
        }
        XCTAssertGreaterThan(seen.count, 35, "Expected to audit all CockpitCommands shortcuts")
    }
}
