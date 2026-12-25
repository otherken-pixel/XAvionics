import XCTest
import SwiftUI
import simd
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

    // MARK: - iPhone Duo Posture, Hinge & Occlusion Geometry

    func testDuoPostureClassification() {
        // Unfolded landscape iPhone Duo (890 x 626 pt, regular x regular)
        let unfoldedLandscape = CockpitLayoutMetrics(
            size: CGSize(width: 890, height: 626),
            safeAreaInsets: EdgeInsets(),
            horizontalCompact: false,
            verticalCompact: false,
            division: HingeDivision(axis: .vertical, frame: CGRect(x: 445, y: 0, width: 0, height: 626), isActive: false),
            occlusions: [],
            isMac: false
        )
        XCTAssertEqual(unfoldedLandscape.posture, .duoLandscape)
        XCTAssertTrue(unfoldedLandscape.isDuoUnfolded)
        XCTAssertEqual(unfoldedLandscape.verticalSplitDivision.leadingExtent(in: unfoldedLandscape.size), 443, accuracy: 1.0)
        XCTAssertEqual(unfoldedLandscape.verticalSplitDivision.trailingExtent(in: unfoldedLandscape.size), 443, accuracy: 1.0)

        // Folded outer cover display (466 x 678 pt, compact x regular)
        let coverPortrait = CockpitLayoutMetrics(
            size: CGSize(width: 466, height: 678),
            safeAreaInsets: EdgeInsets(),
            horizontalCompact: true,
            verticalCompact: false,
            division: nil,
            occlusions: [],
            isMac: false
        )
        XCTAssertEqual(coverPortrait.posture, .compactCover)
        XCTAssertFalse(coverPortrait.isDuoUnfolded)

        // Desk-stand / Laptop flex pose (active horizontal hinge across 626 x 890 pt)
        let flexPose = CockpitLayoutMetrics(
            size: CGSize(width: 626, height: 890),
            safeAreaInsets: EdgeInsets(),
            horizontalCompact: false,
            verticalCompact: false,
            division: HingeDivision(axis: .horizontal, frame: CGRect(x: 0, y: 440, width: 626, height: 10), isActive: true),
            occlusions: [],
            isMac: false
        )
        XCTAssertEqual(flexPose.posture, .flexTabletop)
        XCTAssertEqual(flexPose.horizontalSplitDivision.leadingExtent(in: flexPose.size), 440, accuracy: 1.0)
        XCTAssertEqual(flexPose.horizontalSplitDivision.trailingExtent(in: flexPose.size), 440, accuracy: 1.0)

        // Full-size iPad Pro 13" (1366 x 1024 pt) stays tabletOrDesktop
        let ipad = CockpitLayoutMetrics(
            size: CGSize(width: 1366, height: 1024),
            safeAreaInsets: EdgeInsets(),
            horizontalCompact: false,
            verticalCompact: false,
            division: nil,
            occlusions: [],
            isMac: false
        )
        XCTAssertEqual(ipad.posture, .tabletOrDesktop)
        XCTAssertFalse(ipad.isDuoUnfolded)
    }

    func testDuoOcclusionShiftsTopTrailingToolbar() {
        let withCameraCutout = CockpitLayoutMetrics(
            size: CGSize(width: 890, height: 626),
            safeAreaInsets: EdgeInsets(),
            horizontalCompact: false,
            verticalCompact: false,
            division: nil,
            occlusions: [CGRect(x: 846, y: 8, width: 32, height: 32)],
            isMac: false
        )
        XCTAssertGreaterThanOrEqual(withCameraCutout.topTrailingOcclusionPadding.trailing, 48)
    }

    func testCoverSwitcherStartsWithGI275AndIncludesDuoLayouts() {
        XCTAssertEqual(CoverTab.allCases.first, .gi275)
        XCTAssertTrue(Screen.layouts.contains(.duoStack))
        XCTAssertTrue(Screen.layouts.contains(.duoSplit))
    }

    // MARK: - Standalone Offline Flight Trainer, 22 Scenarios & Virtual ATC

    func testAll22PracticeScenariosAreValidAndCoverAllCategories() {
        let all = FlightScenario.all
        XCTAssertEqual(all.count, 22)
        XCTAssertEqual(Set(all.map(\.id)).count, 22, "Scenario IDs must be unique")
        XCTAssertEqual(Set(all.map(\.category)), Set(ScenarioCategory.allCases), "All 6 categories should be represented")

        let db = NavDatabase.load()
        let book = AirportBook.load()
        let runways = RunwayDatabase.load()

        // When NavData bundle is available in the host app, validate every scenario against real FAA data.
        if !db.isEmpty {
            for s in all {
                XCTAssertNotNil(db.find(s.departure, near: nil).first(where: { $0.type == "A" }),
                                "Missing departure airport \(s.departure) for scenario \(s.id)")
                XCTAssertNotNil(db.find(s.destination, near: nil).first(where: { $0.type == "A" }),
                                "Missing destination airport \(s.destination) for scenario \(s.id)")
                XCTAssertNotNil(book.entries[s.departure], "Missing AirportBook entry for \(s.departure)")
                XCTAssertNotNil(book.entries[s.destination], "Missing AirportBook entry for \(s.destination)")
                XCTAssertNotNil(runways.elevations[s.departure], "Missing runway elevation for \(s.departure)")
                let built = s.buildWaypoints(database: db, includeApproach: true)
                XCTAssertFalse(built.waypoints.isEmpty, "Scenario \(s.id) resolved zero waypoints")
            }
        }
    }

    @MainActor
    func testFlightSimulatorLifecycleAndMagneticVariation() {
        // West coast (Seattle) is easterly (+), East coast (Boston) is westerly (-)
        XCTAssertGreaterThan(FlightSimulator.magneticVariation(lat: 47.4, lon: -122.3), 8.0)
        XCTAssertLessThan(FlightSimulator.magneticVariation(lat: 42.4, lon: -71.0), -6.0)

        let d = UserDefaults.standard
        let prevBench = d.object(forKey: "bench")
        defer { if let prevBench { d.set(prevBench, forKey: "bench") } else { d.removeObject(forKey: "bench") } }
        d.set(true, forKey: "bench")

        let link = XPlaneLink()
        let nav = Navigator()
        let sim = FlightSimulator()
        defer { sim.stopLoop(); link.stop() }
        nav.attach(link)
        sim.attach(link: link, navigator: nav)
        link.start(host: "")

        sim.configureFlight(departure: "KUZA", destination: "KGSP", depRunway: "02", destRunway: "04",
                            cruiseAltFt: 6000, weather: SimWeather(), startPoint: .ramp)
        XCTAssertEqual(sim.phase, .ramp)
        XCTAssertEqual(link.values[.airspeed] ?? -1, 0, accuracy: 0.1)

        // Takeoff roll accelerates and rotates into climb
        sim.beginTakeoffRoll()
        XCTAssertEqual(sim.phase, .takeoffRoll)
        for _ in 0..<240 { sim.step(dt: 0.1) } // 24 seconds
        XCTAssertEqual(sim.phase, .climb)
        XCTAssertGreaterThan(link.values[.airspeed] ?? 0, 75)
        XCTAssertGreaterThan(link.values[.radioAltitude] ?? 0, 50)

        // Reposition to enroute cruise & verify pause freezes movement
        sim.reposition(to: .enroute)
        XCTAssertEqual(sim.phase, .cruise)
        let latBefore = link.values[.latitude] ?? 0
        sim.isPaused = true
        sim.step(dt: 1.0)
        XCTAssertEqual(link.values[.latitude] ?? 0, latBefore, accuracy: 1e-9)

        // Engine failure initiates power-off glide descent
        sim.isPaused = false
        sim.setEngineFailure(true)
        for _ in 0..<40 { sim.step(dt: 0.1) }
        XCTAssertLessThan(link.values[.verticalSpeed] ?? 0, -200)
        XCTAssertEqual(link.values[.fuelFlow] ?? -1, 0, accuracy: 0.0001)
    }

    @MainActor
    func testFlightSimulatorLeanAssistPeaksSequentially() {
        let d = UserDefaults.standard
        let prevBench = d.object(forKey: "bench")
        defer { if let prevBench { d.set(prevBench, forKey: "bench") } else { d.removeObject(forKey: "bench") } }
        d.set(true, forKey: "bench")

        let link = XPlaneLink()
        let nav = Navigator()
        let sim = FlightSimulator()
        let computer = EngineComputer()
        defer { sim.stopLoop(); link.stop() }
        nav.attach(link)
        sim.attach(link: link, navigator: nav)
        link.start(host: "")

        sim.configureFlight(departure: "KSDL", destination: "KSEZ", depRunway: "03", destRunway: "03",
                            cruiseAltFt: 9500, weather: SimWeather(), startPoint: .enroute)
        computer.lean(.lop)

        // Slowly lean mixture from 1.00 down to 0.56; all 6 IO-550 cylinders should peak!
        var mix = 1.0
        while mix >= 0.56 {
            sim.mixture = mix
            for _ in 0..<6 { sim.step(dt: 0.1) }
            computer.updateLeanPeaks(egt: EngineComputer.egt(link.values), mode: .lop)
            mix -= 0.02
        }
        XCTAssertEqual(computer.peaked.count, 6, "All 6 cylinders should detect EGT peak during offline mixture leaning")
    }

    @MainActor
    func testATCEngineReadbackNormalizationAndFrequencyGating() {
        let eval = ATCEngine.evaluateReadback(
            spoken: "Climb and maintain three thousand, expect six thousand, squawk four five one two, Cirrus two two four sierra romeo",
            requiredKeywords: ["3000", "6000", "4512"]
        )
        XCTAssertEqual(eval.matched.count, 3)
        XCTAssertTrue(eval.missed.isEmpty)

        let partial = ATCEngine.evaluateReadback(
            spoken: "Runway zero four cleared to land",
            requiredKeywords: ["04", "land", "hold short"]
        )
        XCTAssertEqual(partial.matched, ["04", "land"])
        XCTAssertEqual(partial.missed, ["hold short"])

        // Test live frequency gating on PTT
        let d = UserDefaults.standard
        let prevBench = d.object(forKey: "bench")
        defer { if let prevBench { d.set(prevBench, forKey: "bench") } else { d.removeObject(forKey: "bench") } }
        d.set(true, forKey: "bench")

        let link = XPlaneLink()
        let nav = Navigator()
        let sim = FlightSimulator()
        let atc = ATCEngine()
        defer { sim.stopLoop(); atc.stopAll(); link.stop() }
        nav.attach(link)
        sim.attach(link: link, navigator: nav)
        atc.attach(link: link, navigator: nav, simulator: sim)
        link.start(host: "")

        atc.voiceRecognitionEnabled = false
        let scenario = FlightScenario.all.first(where: { $0.id == "ifr-05-kuza-kgsp" })!
        atc.loadScenario(scenario, startPoint: .holdShort, preloadPlan: false)

        // Tune an intentionally wrong frequency -> must warn and not advance
        let stepBefore = atc.currentStepIndex
        link.set(.com1Active, to: 118000)
        atc.handlePTTPress()
        XCTAssertNotNil(atc.frequencyWarning)
        XCTAssertEqual(atc.currentStepIndex, stepBefore)

        // Tune the exact required frequency -> transmits cleanly without warning
        if let requiredKhz = atc.currentStep?.frequencyKhz {
            link.set(.com1Active, to: Double(requiredKhz))
            atc.handlePTTPress()
            XCTAssertNil(atc.frequencyWarning)
        }
    }

    // MARK: - Metal SVT Reversed-Z Projection & Terrain Mesh

    func testSVTReversedZProjectionMatchesCPUCameraAndOrdersDepth() throws {
        let kuza = GeoPoint(lat: 34.9878, lon: -81.0572)
        let cam = SVTCamera(position: kuza, altitudeMeters: 300.0, trueHeading: 196.0, pitch: 0.0, roll: 0.0)
        let (vp, _) = cam.metalViewProjection(meshAnchor: kuza)

        let sinH = sin(196.0 * .pi / 180.0), cosH = cos(196.0 * .pi / 180.0)
        let nearPt = SIMD4<Float>(Float(sinH * 500.0), 200.0, Float(cosH * 500.0), 1.0)
        let farPt  = SIMD4<Float>(Float(sinH * 20_000.0), 200.0, Float(cosH * 20_000.0), 1.0)

        let clipNear = vp * nearPt
        let clipFar  = vp * farPt
        let zNear = clipNear.z / clipNear.w
        let zFar  = clipFar.z / clipFar.w

        // Reversed-Z: closer fragments have strictly larger NDC z in (0, 1]
        XCTAssertGreaterThan(zNear, zFar)
        XCTAssertGreaterThan(zFar, 0.0)
        XCTAssertLessThan(zNear, 1.0)

        // Metal NDC (x, y) must lock pixel-for-pixel to SVTCamera.projectENU
        let enu = SIMD3<Double>(Double(nearPt.x), Double(nearPt.y) - cam.altitudeMeters, Double(nearPt.z))
        let cpu = try XCTUnwrap(cam.projectENU(enu)).screen
        let gpuX = (Double(clipNear.x / clipNear.w) + 1.0) * 0.5 * cam.viewportWidth
        let gpuY = (1.0 - Double(clipNear.y / clipNear.w)) * 0.5 * cam.viewportHeight
        XCTAssertEqual(gpuX, Double(cpu.x), accuracy: 0.5)
        XCTAssertEqual(gpuY, Double(cpu.y), accuracy: 0.5)
    }

    func testSVTMeshHasFiniteVerticesAndTightNearFieldSpacing() {
        let kuza = GeoPoint(lat: 34.9878, lon: -81.0572)
        let mesh = TerrainStore.shared.buildSVTMesh(anchor: kuza, gridCount: 100, radiusNM: 28.0)
        XCTAssertEqual(mesh.vertices.count, 10_000)
        XCTAssertEqual(mesh.indices.count, 99 * 99 * 6)
        for v in mesh.vertices {
            XCTAssertTrue(v.position.x.isFinite && v.position.y.isFinite && v.position.z.isFinite)
            XCTAssertTrue(v.normal.x.isFinite && v.normal.y.isFinite && v.normal.z.isFinite)
        }
        // Center cell spacing near aircraft/runway should be tighter than 200 m
        let c0 = mesh.vertices[50 * 100 + 49].position.x
        let c1 = mesh.vertices[50 * 100 + 50].position.x
        XCTAssertLessThan(abs(c1 - c0), 200.0)
    }

    // MARK: - Offline UX, Baro Altimeter, VNAV ALTS Capture & EFB Copy-by-Ear

    @MainActor
    func testBaroAltimeterMovesIndicatedAltitudeAndVNAVAltsCapture() {
        // +0.20 inHg baro change raises indicated altitude by +200 ft
        XCTAssertEqual(FlightSimulator.indicatedAltitude(trueAltFt: 666, baroInHg: 29.92, localAltimeterInHg: 30.12), 466, accuracy: 0.5)
        XCTAssertEqual(FlightSimulator.indicatedAltitude(trueAltFt: 666, baroInHg: 30.12, localAltimeterInHg: 30.12), 666, accuracy: 0.5)

        let d = UserDefaults.standard
        let prevBench = d.object(forKey: "bench")
        defer { if let prevBench { d.set(prevBench, forKey: "bench") } else { d.removeObject(forKey: "bench") } }
        d.set(true, forKey: "bench")

        let link = XPlaneLink()
        let nav = Navigator()
        let sim = FlightSimulator()
        defer { sim.stopLoop(); link.stop() }
        nav.attach(link)
        sim.attach(link: link, navigator: nav)
        link.start(host: "")

        let wx = SimWeather(altimeterInHg: 30.12)
        sim.configureFlight(departure: "KUZA", destination: "KGSP", depRunway: "02", destRunway: "04",
                            cruiseAltFt: 6000, weather: wx, startPoint: .ramp)

        // Turning PFD Baro while paused immediately moves the altimeter tape!
        sim.isPaused = true
        let altBefore = link.values[.altitude] ?? 0
        link.set(.baro, to: 30.12)
        sim.step(dt: 0.05)
        let altAfter = link.values[.altitude] ?? 0
        XCTAssertEqual(altAfter - altBefore, 200.0, accuracy: 5.0)

        // VNAV ALTS capture: VS mode with selectedVS == 0 within 60 ft of ALT SEL must capture ALT (altitudeMode = 2)
        sim.reposition(to: .enroute)
        sim.isPaused = false
        let curAlt = link.values[.altitude] ?? 6000
        link.set(.selectedAltitude, to: curAlt - 40)
        link.set(.altitudeMode, to: 0)
        link.set(.vsMode, to: 2)
        link.set(.selectedVerticalSpeed, to: 0)
        sim.step(dt: 0.05)
        XCTAssertEqual(link.values[.altitudeMode] ?? 0, 2, "VNAV zero-VS near ALT SEL must capture ALT hold")
        XCTAssertEqual(link.values[.vsMode] ?? 2, 0)
    }

    func testStandaloneLocalizerLookupWorksWithoutGTNApproach() {
        let db = NavDatabase.load()
        guard !db.isEmpty else { return }
        // KCLT / KUZA area has multiple real ILS localizers in navpoints.txt (e.g. KCLT ILS 18C 111.30 / 11130 or KGSP 110.50)
        let kclt = GeoPoint(lat: 35.214, lon: -80.943)
        let candidateFreqs = [11130, 11090, 11170, 10890, 11050, 10950]
        let found = candidateFreqs.compactMap { db.nearestLocalizer(frequency: $0, near: kclt, radius: 28.0) }.first
        XCTAssertNotNil(found, "NavDatabase should resolve localizers by frequency without requiring a loaded GTN approach")
    }

    @MainActor
    func testEFBCopyByEarMaskingReadbackFrequencyAndRepositionSync() {
        // Frequency readback matches even when trailing zero is omitted in speech ("120.05" matches "120.050")
        let eval = ATCEngine.evaluateReadback(
            spoken: "Climb and maintain three thousand, expect six thousand, departure one two zero point zero five, squawk four five one two",
            requiredKeywords: ["3000", "6000", "120.050", "4512"]
        )
        XCTAssertEqual(eval.matched.count, 4)
        XCTAssertTrue(eval.missed.isEmpty)

        let d = UserDefaults.standard
        let prevBench = d.object(forKey: "bench")
        defer { if let prevBench { d.set(prevBench, forKey: "bench") } else { d.removeObject(forKey: "bench") } }
        d.set(true, forKey: "bench")

        let link = XPlaneLink()
        let nav = Navigator()
        let sim = FlightSimulator()
        let atc = ATCEngine()
        defer { sim.stopLoop(); atc.stopAll(); link.stop() }
        nav.attach(link)
        sim.attach(link: link, navigator: nav)
        atc.attach(link: link, navigator: nav, simulator: sim)
        link.start(host: "")

        atc.copyByEarEnabled = true
        atc.voiceRecognitionEnabled = false
        let scenario = FlightScenario.all.first(where: { $0.id == "ifr-05-kuza-kgsp" })!
        atc.loadScenario(scenario, startPoint: .ramp, preloadPlan: false)

        // Reposition to 7 NM Final must sync ATC step & active COM1 frequency automatically!
        atc.repositionAndSync(to: .finalApproach)
        XCTAssertGreaterThan(atc.currentStepIndex, 0)
        if let step = atc.currentStep {
            XCTAssertEqual(Int((link.values[.com1Active] ?? 0).rounded()), step.frequencyKhz)
        }
    }

    // MARK: - SVT 3D Runway Near-Plane Clipping (Ramp, Hold Short, Takeoff Roll, Flare)

    func testSVTRunwayPolygonAndSegmentClipCleanlyOnThresholdAndTakeoffRoll() throws {
        // KUZA RWY 02/20 thresholds (666 ft elevation = 203.0 m)
        let end2  = GeoPoint(lat: 34.980422, lon: -81.058967)
        let end20 = GeoPoint(lat: 34.995238, lon: -81.055395)
        let elevFt = 666.0
        let eyeAltM = elevFt * 0.3048 + 2.4 // ~8 ft cockpit eye height above pavement
        let hdgTrue = end20.bearing(to: end2) // ~191.2° true

        // 1. Standing AT RW20 threshold (Hold Short / Line Up): near corners are at forward=0
        let camHold = SVTCamera(position: end20, altitudeMeters: eyeAltM, trueHeading: hdgTrue, pitch: 0, roll: 0)
        let p1 = camHold.enu(of: end2, altitudeFt: elevFt)
        let p2 = camHold.enu(of: end20, altitudeFt: elevFt)
        let axis = p2 - p1
        let len = hypot(axis.x, axis.z)
        let perp = SIMD3<Double>(-axis.z / len, 0, axis.x / len) * 15.24

        let holdPoly = camHold.clipPolygonENU([p1 - perp, p1 + perp, p2 + perp, p2 - perp], nearZ: 2.0)
        XCTAssertGreaterThanOrEqual(holdPoly.count, 4, "Runway must remain visible when lined up on the threshold")
        // Clipped pavement must appear BELOW the horizon (screen y > center y = 204)
        XCTAssertTrue(holdPoly.allSatisfy { $0.y >= SVTCamera.center.y - 1.0 },
                      "Runway surface must render below horizon when eye height is above pavement")

        let holdCL = try XCTUnwrap(camHold.clipSegmentENU(p1, p2, nearZ: 2.0))
        XCTAssertGreaterThan(holdCL.1.y, holdCL.0.y)

        // 2. Halfway down the runway during Takeoff Roll (near threshold is behind camera!)
        let mid = GeoPoint(lat: (end2.lat + end20.lat) * 0.5, lon: (end2.lon + end20.lon) * 0.5)
        let camRoll = SVTCamera(position: mid, altitudeMeters: eyeAltM, trueHeading: hdgTrue, pitch: 0, roll: 0)
        let rp1 = camRoll.enu(of: end2, altitudeFt: elevFt)
        let rp2 = camRoll.enu(of: end20, altitudeFt: elevFt)
        let rollPoly = camRoll.clipPolygonENU([rp1 - perp, rp1 + perp, rp2 + perp, rp2 - perp], nearZ: 2.0)
        XCTAssertGreaterThanOrEqual(rollPoly.count, 4, "Runway must remain visible mid-takeoff roll with near end behind nose")

        // 3. Parked at the new angled FBO Ramp vantage: runway must project visibly inside the windshield
        let rampPos = end20
            .moved(0.05, course: normalized(hdgTrue + 180))
            .moved(0.09, course: normalized(hdgTrue + 90))
        let camRamp = SVTCamera(position: rampPos, altitudeMeters: eyeAltM, trueHeading: normalized(hdgTrue - 10.0), pitch: 0, roll: 0)
        let fp1 = camRamp.enu(of: end2, altitudeFt: elevFt)
        let fp2 = camRamp.enu(of: end20, altitudeFt: elevFt)
        let rampPoly = camRamp.clipPolygonENU([fp1 - perp, fp1 + perp, fp2 + perp, fp2 - perp], nearZ: 2.0)
        XCTAssertGreaterThanOrEqual(rampPoly.count, 4, "Runway must be visible in SVT from the Ramp spawn")
    }

    // MARK: - X-Plane UDP CMND, BECN, Oil Temp, PanelSync & 2-Way FMS Bridge

    func testCMNDPacketIsNullTerminated() {
        for cmd in XCommand.allCases {
            let pkt = cmd.packet
            XCTAssertTrue(pkt.starts(with: Data("CMND\0".utf8)), "\(cmd) must start with CMND\\0")
            XCTAssertEqual(pkt.last, 0, "\(cmd) must end with trailing null byte")
            let body = Data(pkt.dropFirst(5).dropLast(1))
            XCTAssertEqual(String(data: body, encoding: .utf8), cmd.rawValue)
        }
    }

    func testBECNPortParsingAndHostPortSplit() throws {
        var packet = Data("BECN\0".utf8)
        packet.append(contentsOf: [1, 2]) // major/minor
        packet.append(contentsOf: [UInt8](repeating: 0, count: 12)) // host_id, version, role
        let port: UInt16 = 49010
        packet.append(UInt8(port & 0xFF))
        packet.append(UInt8(port >> 8))
        packet.append(contentsOf: "Kens-Mac\0".utf8)

        let info = try XCTUnwrap(BECN.parse(packet))
        XCTAssertEqual(info.port, 49010)
        XCTAssertEqual(info.hostName, "Kens-Mac")

        let parsed = XPlaneLink.parseHostPort("192.168.1.25:49010")
        XCTAssertEqual(parsed.host, "192.168.1.25")
        XCTAssertEqual(parsed.port, 49010)
        XCTAssertEqual(XPlaneLink.parseHostPort("127.0.0.1").port, nil)
    }

    @MainActor
    func testOilTempUnitHandlingForSR22AndBench() {
        let d = UserDefaults.standard
        let prevUnit = d.object(forKey: "oilTempSourceUnit")
        let prevProfile = d.object(forKey: "aircraftProfile")
        defer {
            if let prevUnit { d.set(prevUnit, forKey: "oilTempSourceUnit") } else { d.removeObject(forKey: "oilTempSourceUnit") }
            if let prevProfile { d.set(prevProfile, forKey: "aircraftProfile") } else { d.removeObject(forKey: "aircraftProfile") }
        }
        d.set(EngineComputer.OilTempSourceUnit.auto.rawValue, forKey: "oilTempSourceUnit")
        d.set(AircraftProfile.sr22G1.id, forKey: "aircraftProfile")

        // Live X-Plane SR22 sends 119°F on oil_temperature_deg_C[0] -> must NOT double-convert to 246°F
        XCTAssertEqual(EngineComputer.oilTempF([.oilTemp: 119.0], isBench: false) ?? 0, 119.0, accuracy: 0.1)
        // Offline Bench Mode sends 82°C -> converts to 179.6°F
        XCTAssertEqual(EngineComputer.oilTempF([.oilTemp: 82.0], isBench: true) ?? 0, 179.6, accuracy: 0.1)
    }

    func testPanelSyncMessageRoundTrip() throws {
        let cmdMsg = PanelSyncMessage.command(.heading)
        let encodedCmd = try XCTUnwrap(PanelSync.encodeMessage(cmdMsg))
        XCTAssertEqual(encodedCmd.last, 0x0A)
        XCTAssertEqual(PanelSync.decodeMessage(Data(encodedCmd.dropLast())), cmdMsg)

        let tel = TelemetrySyncSnapshot(
            isLive: true,
            values: [.altitude: 4500, .airspeed: 120, .autopilot: 1],
            traffic: [:],
            gfc: GFC500Status(lvlActive: false, trackMode: true),
            endpoint: "127.0.0.1:49000"
        )
        let telMsg = PanelSyncMessage.telemetry(tel)
        let encodedTel = try XCTUnwrap(PanelSync.encodeMessage(telMsg))
        XCTAssertEqual(PanelSync.decodeMessage(Data(encodedTel.dropLast())), telMsg)
    }

    func testXPlaneFMSExportAndImportRoundTrip() throws {
        let kuza = Waypoint(ident: "KUZA", type: "A", lat: 34.9878, lon: -81.0572, region: "K7")
        let clt = Waypoint(ident: "CLT", type: "V", lat: 35.1903, lon: -80.9518, region: "K7", target: 4500)
        let krdu = Waypoint(ident: "KRDU", type: "A", lat: 35.8776, lon: -78.7875, region: "K7")

        let fmsText = FlightPlanImport.xplaneFMSString(from: [kuza, clt, krdu])
        XCTAssertTrue(fmsText.contains("1100 Version"))
        XCTAssertTrue(fmsText.contains("ADEP KUZA"))
        XCTAssertTrue(fmsText.contains("ADES KRDU"))
        XCTAssertTrue(fmsText.contains("NUMENR 3"))

        let parsed = try XCTUnwrap(FlightPlanImport.parseXPlaneFMS(fmsText, source: "Test", database: .none, near: nil))
        XCTAssertEqual(parsed.waypoints.map(\.ident), ["KUZA", "CLT", "KRDU"])
        XCTAssertEqual(parsed.waypoints[1].target ?? 0, 4500, accuracy: 0.1)

        let bridgePkt = XPlaneFMSBridge.makeOutboundPacket(plan: [kuza, clt, krdu], active: 1)
        XCTAssertEqual(bridgePkt.op, "set_plan")
        XCTAssertEqual(bridgePkt.active, 1)
        XCTAssertEqual(bridgePkt.waypoints.count, 3)
        XCTAssertEqual(bridgePkt.waypoints[0].type, 1)
        XCTAssertEqual(bridgePkt.waypoints[1].type, 3)
    }
}
