import SwiftUI
import AudioToolbox

private let cyan = Color(red: 0, green: 0.90, blue: 1)
private let magenta = Color(red: 1, green: 0.24, blue: 0.94)
private let green = Color(red: 0.18, green: 0.90, blue: 0.42)
private let amber = Color(red: 1.0, green: 0.78, blue: 0.0)

/// G500 TXi Primary Flight Display, drawn on a 1180 x 820 canvas and scaled to fit.
/// Supports direct touchscreen keypads (HDG/CRS/ALT/BARO/MIN), dual-concentric knobs,
/// Sky/Ground pointer, 6s trend vectors, altitude alerter, preview ghost CDI, HSI Map/Arc,
/// VNAV/ALTV/VSR cues, X-Plane Red-X failure flags, and optional Reversionary EIS strip.
struct PFDView: View {
    @ObservedObject var navigator: Navigator
    var computer: EngineComputer? = nil
    let apDisconnected: Date?
    let values: [DataRef: Double]
    let isLive: Bool
    var traffic: [Int: Target] = [:]
    let set: (DataRef, Double) -> Void

    // SR22 G1 POH V-speed defaults (editable in PFD Menu and Settings)
    @AppStorage("vr") private var vr = 70
    @AppStorage("vx") private var vx = 78
    @AppStorage("vy") private var vy = 101
    @AppStorage("vg") private var vg = 88
    @AppStorage("vref") private var vref = 80
    @AppStorage("minimums") private var minimums = 0
    @AppStorage("minimumsRA") private var minimumsRA = false
    @AppStorage("pfdSkyPointer") private var skyPointer = true
    @AppStorage("pfdTwoCueFD") private var twoCueFD = false
    @AppStorage("pfdHsiArc") private var hsiArc = false
    @AppStorage("pfdHsiMap") private var hsiMap = false
    @AppStorage("pfdBaroHpa") private var baroHpa = false
    @AppStorage("pfdWindStyle") private var windStyle = 1 // 1: arrow+spd+dir, 2: head/xwind, 3: off
    @AppStorage("pfdReversionary") private var reversionary = false
    @AppStorage("displayBrightness") private var brightness = 1.0
    @AppStorage("pfdSvtEnabled") private var svtEnabled = true
    @AppStorage("pfdSvtTaws") private var svtTaws = true
    @AppStorage("pfdSvtRunways") private var svtRunways = true
    @AppStorage("pfdSvtSigns") private var svtSigns = true
    @AppStorage("pfdSvtPathways") private var svtPathways = true
    @AppStorage("pfdSvtFpm") private var svtFpm = true
    @AppStorage("pfdSvtHorizonHdg") private var svtHorizonHdg = true
    @AppStorage("pfdSvtTraffic") private var svtTraffic = true
    @AppStorage("pfdInsetMap") private var insetMap = false

    @ObservedObject private var terrain = TerrainStore.shared
    @ObservedObject private var audio = CockpitAudio.shared
    @State private var runways = RunwayDatabase.empty

    @State private var leftSetsCourse = false
    @State private var rightMode = RightKnob.baro
    @State private var bearing = Bearing.off
    @State private var bearing2 = Bearing.off
    @State private var timerStart: Date?
    @State private var timerElapsed: TimeInterval = 0
    @State private var turned = 0
    @State private var dragOuter = false

    // Direct-touch keypad & PFD Menu overlays
    private enum KeypadKind: Equatable { case hdg, crs, alt, baro, min }
    @State private var keypad: KeypadKind?
    @State private var keypadText = ""
    @State private var showMenu = false

    // Smoothed airspeed trend & alert/capture tracking
    @State private var prevSpeed: Double?
    @State private var prevSpeedTime: Date?
    @State private var speedTrend: Double = 0
    @State private var lastLatActive: String?
    @State private var lastVertActive: String?
    @State private var latCaptureAt: Date = .distantPast
    @State private var vertCaptureAt: Date = .distantPast
    @State private var altAlertState = 0  // 0: far, 1: within 1000, 2: within 200, 3: captured, 4: deviated
    @State private var altAlertFlashUntil: Date = .distantPast
    @State private var minsAnnounced = false
    @State private var fiveHundredAnnounced = false
    @State private var vtrackAnnounced = false

    private static let size = CGSize(width: 1180, height: 820)
    private static let leftKnob = CGPoint(x: 96, y: 760)
    private static let rightKnob = CGPoint(x: 1084, y: 760)

    private enum RightKnob: Int { case baro, altitude, minimums }
    private enum Bearing: Int { case off, nav1, nav2, gps }

    // Hit zones on the 1180x820 canvas
    private static let hdgBoxArea = CGRect(x: 454, y: 350, width: 78, height: 48)
    private static let crsBoxArea = CGRect(x: 716, y: 350, width: 78, height: 48)
    private static let altSelArea = CGRect(x: 780, y: 48, width: 104, height: 38)
    private static let baroBoxArea = CGRect(x: 780, y: 304, width: 104, height: 36)
    private static let minBoxArea = CGRect(x: 912, y: 304, width: 124, height: 36)
    private static let cdiArea = CGRect(x: 782, y: 620, width: 100, height: 50)
    private static let standardArea = CGRect(x: 782, y: 556, width: 100, height: 50)
    private static let obsArea = CGRect(x: 890, y: 620, width: 100, height: 50)
    private static let menuArea = CGRect(x: 890, y: 556, width: 100, height: 50)
    private static let timerArea = CGRect(x: 318, y: 556, width: 100, height: 50)
    private static let bearingArea = CGRect(x: 318, y: 620, width: 100, height: 50)
    private static let bearing2Area = CGRect(x: 210, y: 620, width: 100, height: 50)
    private static let hsiModeArea = CGRect(x: 210, y: 556, width: 100, height: 50)
    // Direct tap zones on knob mode labels under each knob
    private static let leftHdgLabelArea = CGRect(x: 42, y: 794, width: 52, height: 26)
    private static let leftCrsLabelArea = CGRect(x: 98, y: 794, width: 52, height: 26)
    private static let rightBaroLabelArea = CGRect(x: 1012, y: 794, width: 48, height: 26)
    private static let rightAltLabelArea = CGRect(x: 1060, y: 794, width: 48, height: 26)
    private static let rightMinLabelArea = CGRect(x: 1108, y: 794, width: 48, height: 26)

    // Bezel step buttons beside knobs (great for Mac mouse clicks & iPad taps)
    private static let leftOuterMinus = CGRect(x: 160, y: 722, width: 46, height: 34)
    private static let leftOuterPlus = CGRect(x: 212, y: 722, width: 46, height: 34)
    private static let leftInnerMinus = CGRect(x: 160, y: 764, width: 46, height: 34)
    private static let leftInnerPlus = CGRect(x: 212, y: 764, width: 46, height: 34)
    private static let leftSyncBtn = CGRect(x: 266, y: 742, width: 72, height: 38)

    private static let rightOuterMinus = CGRect(x: 922, y: 722, width: 46, height: 34)
    private static let rightOuterPlus = CGRect(x: 974, y: 722, width: 46, height: 34)
    private static let rightInnerMinus = CGRect(x: 922, y: 764, width: 46, height: 34)
    private static let rightInnerPlus = CGRect(x: 974, y: 764, width: 46, height: 34)
    private static let rightSyncBtn = CGRect(x: 842, y: 742, width: 72, height: 38)

    private var svtCamera: SVTCamera? {
        guard svtEnabled, isLive, (values[.failAhars] ?? 0) < 6,
              let lat = values[.latitude], let lon = values[.longitude],
              let pitch = values[.pitch], let roll = values[.roll] else { return nil }
        let trueHdg = values[.trueHeading]
            ?? (values[.heading].map { normalized($0 + navigator.variation) })
            ?? 0
        var altM = values[.elevation] ?? ((values[.altitude] ?? 0) * 0.3048)
        if let groundM = terrain.elevationMeters(lat: lat, lon: lon) {
            // Keep pilot eye height cleanly above ground mesh when parked or rolling on runway.
            let minEyeM = Double(groundM) + 2.5
            if altM < minEyeM { altM = minEyeM }
        }
        return SVTCamera(position: GeoPoint(lat: lat, lon: lon),
                         altitudeMeters: altM,
                         trueHeading: trueHdg,
                         pitch: pitch,
                         roll: roll)
    }

    var body: some View {
        ZStack {
            Color.black
            GeometryReader { geometry in
                let scale = min(geometry.size.width / Self.size.width, geometry.size.height / Self.size.height)
                let origin = CGPoint(x: (geometry.size.width - Self.size.width * scale) / 2,
                                     y: (geometry.size.height - Self.size.height * scale) / 2)
                ZStack(alignment: .topLeading) {
                    if let cam = svtCamera {
                        SVTMetalView(camera: cam, tawsEnabled: svtTaws, terrainRevision: terrain.revision)
                            .frame(width: 1180 * scale, height: 708 * scale)
                            .offset(x: origin.x, y: origin.y)
                            .allowsHitTesting(false)
                    }
                    TimelineView(.periodic(from: .now, by: 0.2)) { timeline in
                        Canvas { context, _ in
                            context.translateBy(x: origin.x, y: origin.y)
                            context.scaleBy(x: scale, y: scale)
                            context.clip(to: Path(CGRect(origin: .zero, size: Self.size)))
                            draw(context, now: timeline.date)
                        }
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let start = canvasPoint(drag.startLocation, origin, scale)
                        if turned == 0 {
                            let dLeft = hypot(start.x - Self.leftKnob.x, start.y - Self.leftKnob.y)
                            let dRight = hypot(start.x - Self.rightKnob.x, start.y - Self.rightKnob.y)
                            dragOuter = (dLeft > 24 && dLeft < 60) || (dRight > 24 && dRight < 60)
                        }
                        turn(start: start, travel: drag.translation.height / scale, outer: dragOuter)
                    }
                    .onEnded { drag in
                        if turned == 0 && abs(drag.translation.height / scale) < 8 {
                            tap(canvasPoint(drag.startLocation, origin, scale))
                        }
                        turned = 0
                    })
            }

            if reversionary {
                reversionaryStrip
            }

            if showMenu {
                pfdMenuOverlay
            }

            if let activePad = keypad {
                keypadOverlay(activePad)
            }
        }
        .overlay(Color.black.opacity(max(0, 1.0 - brightness) * 0.7).allowsHitTesting(false))
        .task {
            runways = await Task.detached { RunwayDatabase.load() }.value
        }
        .onChange(of: values[.airspeed]) { _, newSpeed in updateSpeedTrend(newSpeed) }
        .onChange(of: values[.altitude]) { _, _ in updateAlerts() }
        .onChange(of: values[.selectedAltitude]) { _, _ in altAlertState = 0 }
        .onChange(of: currentLateralActive) { old, new in
            if new != nil && new != old { latCaptureAt = Date() }
        }
        .onChange(of: currentVerticalActive) { old, new in
            if new != nil && new != old { vertCaptureAt = Date() }
        }
    }

    // MARK: - Live trend & alert state

    private func updateSpeedTrend(_ speed: Double?) {
        guard let speed else { return }
        let now = Date()
        if let prev = prevSpeed, let prevT = prevSpeedTime {
            let dt = now.timeIntervalSince(prevT)
            if dt > 0.05 && dt < 2.0 {
                let raw = (speed - prev) / dt * 6.0  // 6-second projection
                speedTrend = speedTrend * 0.75 + raw * 0.25
            }
        }
        prevSpeed = speed
        prevSpeedTime = now
    }

    private func updateAlerts() {
        guard isLive, let alt = values[.altitude] else { return }
        if let selected = values[.selectedAltitude], (values[.groundSpeed] ?? 0) > 40 {
            let diff = abs(selected - alt)
            if diff <= 100 {
                altAlertState = 3
            } else if diff <= 200 {
                if altAlertState < 2 {
                    altAlertState = 2
                    altAlertFlashUntil = Date().addingTimeInterval(5)
                    CockpitAudio.shared.playAltitudeAlert()
                }
            } else if diff <= 1000 {
                if altAlertState == 0 {
                    altAlertState = 1
                    altAlertFlashUntil = Date().addingTimeInterval(5)
                    CockpitAudio.shared.playAltitudeAlert()
                } else if altAlertState == 3 {
                    // Deviated > 200 ft from captured altitude!
                    altAlertState = 4
                    altAlertFlashUntil = Date().addingTimeInterval(6)
                    CockpitAudio.shared.playAltitudeAlert()
                }
            } else {
                altAlertState = 0
            }
        }
        let vs = values[.verticalSpeed] ?? 0
        let gs = values[.groundSpeed] ?? 0
        if minimums > 0 {
            let current = minimumsRA ? (values[.radioAltitude] ?? 9999) : alt
            if current > Double(minimums) + 50 {
                minsAnnounced = false
            } else if current <= Double(minimums) && !minsAnnounced && vs < -100 {
                minsAnnounced = true
                CockpitAudio.shared.callMinimums()
            }
        }
        // Garmin "Five hundred" AGL callout on descending approach
        if let agl = values[.radioAltitude], gs > 40 {
            if agl > 600 { fiveHundredAnnounced = false }
            else if agl <= 505 && agl >= 420 && vs < -150 && !fiveHundredAnnounced {
                fiveHundredAnnounced = true
                CockpitAudio.shared.callFiveHundred()
            }
        }
        // Garmin "Vertical track" 1-minute TOD callout
        if let top = navigator.vertical?.toTop, gs > 40 {
            if top > 75 { vtrackAnnounced = false }
            else if top <= 60 && !vtrackAnnounced {
                vtrackAnnounced = true
                CockpitAudio.shared.callVerticalTrack()
            }
        }
        // GTX 345 Traffic Advisory voice callout (< 2.5 NM and ±1000 ft)
        if gs > 40, let ship = navigator.position {
            let myAltFt = values[.elevation].map { $0 * 3.28084 } ?? alt
            let myHdgTrue = values[.trueHeading] ?? 0
            for (slot, target) in traffic where target.isThere {
                let dist = ship.distance(to: target.point)
                let relFt = Int((target.elevation * 3.28084 - myAltFt).rounded())
                if dist <= 2.5 && abs(relFt) <= 1000 {
                    let brgTrue = ship.bearing(to: target.point)
                    let relBrg = normalized(brgTrue - myHdgTrue)
                    var clock = Int(((relBrg + 15.0) / 30.0).rounded(.down)) % 12
                    if clock == 0 { clock = 12 }
                    CockpitAudio.shared.callTraffic(slot: slot, clock: clock, relAltFt: relFt, distanceNM: dist)
                }
            }
        }
    }

    // MARK: - Touch & Knobs

    private func canvasPoint(_ point: CGPoint, _ origin: CGPoint, _ scale: Double) -> CGPoint {
        CGPoint(x: (point.x - origin.x) / scale, y: (point.y - origin.y) / scale)
    }

    private func hit(_ point: CGPoint, _ center: CGPoint) -> Bool {
        hypot(point.x - center.x, point.y - center.y) < 58
    }

    private func centerCourseToStation() {
        let src = Int(values[.source] ?? 2)
        if src == 2 {
            // In GPS mode, centering CRS requires OBS; enable/sync OBS to bearing to active waypoint.
            let targetBearing = (navigator.guidance?.bearing ?? values[.gpsBearing] ?? values[.heading] ?? 0).rounded()
            if navigator.obsCourse == nil { navigator.toggleOBS() }
            navigator.setOBSCourse(targetBearing)
            set(.course, targetBearing)
        } else {
            let brgRef: DataRef = src == 1 ? .nav2Bearing : .nav1Bearing
            let rcvRef: DataRef = src == 1 ? .nav2Received : .nav1Received
            if (values[rcvRef] ?? 0) >= 1, let brg = values[brgRef] {
                set(.course, wrapped(brg.rounded()))
            } else if let hdg = values[.heading] {
                set(.course, wrapped(hdg.rounded()))
            }
        }
    }

    private func stepLeft(_ amount: Double) {
        if leftSetsCourse {
            if Int(values[.source] ?? 2) == 2 {
                if navigator.obsCourse != nil {
                    navigator.turnOBS(amount)
                }
                // In GPS non-OBS mode, real G500 TXi auto-slews DTK and ignores CRS turns.
            } else if let val = values[.course] {
                set(.course, wrapped(val.rounded() + amount))
            }
        } else if let val = values[.headingBug] {
            set(.headingBug, wrapped(val.rounded() + amount))
        }
    }

    private func stepRight(_ clicks: Double, coarse: Bool) {
        switch rightMode {
        case .minimums:
            let step = coarse ? 100 : 10
            let base = minimums == 0 ? Int((values[.altitude] ?? 0) / 10) * 10 : minimums
            minimums = max(0, base + Int(clicks) * step)
        case .altitude:
            guard let val = values[.selectedAltitude] else { return }
            let step = coarse ? 1000.0 : 100.0
            set(.selectedAltitude, max(0, (val / 100).rounded() * 100 + clicks * step))
        case .baro:
            guard let val = values[.baro] else { return }
            let step = coarse ? 10.0 : 1.0
            set(.baro, max(28.00, min(31.00, ((val * 100).rounded() + clicks * step) / 100)))
        }
    }

    /// Dragging up on a knob raises its value; outer ring steps coarse (10° / 1000 ft / 0.10 inHg).
    private func turn(start: CGPoint, travel: Double, outer: Bool) {
        let total = Int(-travel / 12)
        let clicks = total - turned
        guard clicks != 0 else { return }
        turned = total
        let amount = Double(clicks)

        if hit(start, Self.leftKnob) {
            stepLeft(amount * (outer ? 10 : 1))
        } else if hit(start, Self.rightKnob) {
            stepRight(amount, coarse: outer)
        }
    }

    private func tap(_ point: CGPoint) {
        if Self.leftHdgLabelArea.contains(point) {
            leftSetsCourse = false
        } else if Self.leftCrsLabelArea.contains(point) {
            leftSetsCourse = true
        } else if Self.rightBaroLabelArea.contains(point) {
            rightMode = .baro
        } else if Self.rightAltLabelArea.contains(point) {
            rightMode = .altitude
        } else if Self.rightMinLabelArea.contains(point) {
            rightMode = .minimums
        } else if hit(point, Self.leftKnob) {
            leftSetsCourse.toggle()
        } else if hit(point, Self.rightKnob) {
            rightMode = RightKnob(rawValue: (rightMode.rawValue + 1) % 3) ?? .baro
        } else if Self.leftOuterMinus.contains(point) { stepLeft(-10) }
        else if Self.leftOuterPlus.contains(point) { stepLeft(10) }
        else if Self.leftInnerMinus.contains(point) { stepLeft(-1) }
        else if Self.leftInnerPlus.contains(point) { stepLeft(1) }
        else if Self.leftSyncBtn.contains(point) {
            if leftSetsCourse {
                centerCourseToStation()
            } else if let hdg = values[.heading] {
                set(.headingBug, hdg.rounded())
            }
        } else if Self.rightOuterMinus.contains(point) { stepRight(-1, coarse: true) }
        else if Self.rightOuterPlus.contains(point) { stepRight(1, coarse: true) }
        else if Self.rightInnerMinus.contains(point) { stepRight(-1, coarse: false) }
        else if Self.rightInnerPlus.contains(point) { stepRight(1, coarse: false) }
        else if Self.rightSyncBtn.contains(point) {
            switch rightMode {
            case .baro: set(.baro, 29.92)
            case .altitude:
                if let alt = values[.altitude] { set(.selectedAltitude, (alt / 100).rounded() * 100) }
            case .minimums:
                minimums = 0
            }
        } else if Self.hdgBoxArea.contains(point) {
            openKeypad(.hdg)
        } else if Self.crsBoxArea.contains(point) {
            openKeypad(.crs)
        } else if Self.altSelArea.contains(point) {
            openKeypad(.alt)
        } else if Self.baroBoxArea.contains(point) {
            openKeypad(.baro)
        } else if Self.minBoxArea.contains(point) {
            openKeypad(.min)
        } else if Self.menuArea.contains(point) {
            showMenu.toggle()
        } else if Self.obsArea.contains(point) {
            if navigator.suspended { navigator.unsuspend() } else { navigator.toggleOBS() }
        } else if Self.hsiModeArea.contains(point) {
            if !hsiArc && !hsiMap { hsiArc = true }
            else if hsiArc { hsiArc = false; hsiMap = true }
            else { hsiMap = false }
        } else if Self.timerArea.contains(point) {
            if let start = timerStart {
                timerElapsed = Date().timeIntervalSince(start)
                timerStart = nil
            } else if timerElapsed > 0 {
                timerElapsed = 0
            } else {
                timerStart = Date()
            }
        } else if Self.bearingArea.contains(point) {
            bearing = Bearing(rawValue: (bearing.rawValue + 1) % 4) ?? .off
        } else if Self.bearing2Area.contains(point) {
            bearing2 = Bearing(rawValue: (bearing2.rawValue + 1) % 4) ?? .off
        } else if Self.standardArea.contains(point) {
            set(.baro, 29.92)
        } else if Self.cdiArea.contains(point)
                    || CGRect(x: 468, y: 308, width: 264, height: 46).contains(point) {
            guard let source = values[.source] else { return }
            set(.source, Double((Int(source) + 1) % 3))
        }
    }

    private func openKeypad(_ kind: KeypadKind) {
        keypad = kind
        keypadText = ""
    }

    // MARK: - Drawing

    private func draw(_ context: GraphicsContext, now: Date) {
        let cam = svtCamera
        if cam == nil {
            fill(context, CGRect(origin: .zero, size: Self.size), .black)
        } else {
            // Keep upper 1180x708 transparent so the Metal SVT terrain layer shines through.
            fill(context, CGRect(x: 0, y: 708, width: 1180, height: 112), .black)
        }
        guard isLive else {
            fill(context, CGRect(origin: .zero, size: Self.size), .black)
            line(context, CGPoint(x: 60, y: 60), CGPoint(x: 1120, y: 648), width: 6, color: .red)
            line(context, CGPoint(x: 60, y: 648), CGPoint(x: 1120, y: 60), width: 6, color: .red)
            flag(context, "NO DATA FROM X-PLANE", at: CGPoint(x: 590, y: 354))
            return
        }
        var screen = context
        screen.clip(to: Path(CGRect(x: 0, y: 0, width: 1180, height: 708)))
        drawAttitude(screen, svt: cam)
        drawAnnunciators(screen, now: now)
        drawNextWaypoint(screen)
        drawAirspeed(screen)
        drawAirData(screen)
        drawAltitude(screen, now: now)
        drawVerticalSpeed(screen)
        drawDeviationBar(screen)
        drawVNAV(screen)
        drawHSI(screen)
        drawSideButtons(screen)
        drawMinimums(screen)
        drawMarkers(screen)
        drawSpeedAlerts(screen)
        if insetMap && !reversionary { drawInsetMap(screen) }
        drawKnobs(context)
    }

    private func drawAttitude(_ context: GraphicsContext, svt cam: SVTCamera?) {
        let center = CGPoint(x: 600, y: 204)
        let aharsFailed = (values[.failAhars] ?? 0) >= 6
        guard !aharsFailed, let pitch = values[.pitch], let roll = values[.roll] else {
            fill(context, CGRect(x: 0, y: 0, width: 1180, height: 708), Color(white: 0.1))
            line(context, CGPoint(x: 340, y: 60), CGPoint(x: 860, y: 340), width: 4, color: .red)
            line(context, CGPoint(x: 340, y: 340), CGPoint(x: 860, y: 60), width: 4, color: .red)
            flag(context, "ATTITUDE FAIL", at: center)
            return
        }
        let pixelsPerDegree = 10.0

        var world = context
        world.translateBy(x: center.x, y: center.y)
        world.rotate(by: .degrees(-roll))

        var ladder = world
        ladder.translateBy(x: 0, y: pitch * pixelsPerDegree)
        if let cam {
            // Synthetic Vision active: Metal draws the 3D sky/terrain behind us.
            // Draw conformal 3D runways, Pathways, airport signposts, dashed zero-pitch line & horizon ticks.
            if svtRunways { drawSVTRunways(context, cam: cam) }
            if svtPathways { drawSVTPathways(context, cam: cam) }
            drawSVTObstacles(context, cam: cam)
            if svtTraffic { drawSVTTraffic(context, cam: cam) }
            if svtSigns { drawSVTAirportSigns(context, cam: cam) }

            // Garmin SVT dashed Zero-Pitch Line
            var zeroLine = Path()
            zeroLine.move(to: CGPoint(x: -1400, y: 0))
            zeroLine.addLine(to: CGPoint(x: 1400, y: 0))
            ladder.stroke(zeroLine, with: .color(.white.opacity(0.85)),
                          style: StrokeStyle(lineWidth: 1.5, dash: [14, 10]))

            if svtHorizonHdg { drawSVTHorizonHeading(context, cam: cam) }
        } else {
            fill(ladder, CGRect(x: -2000, y: -2000, width: 4000, height: 2000),
                 Color(red: 0.11, green: 0.27, blue: 0.72))
            fill(ladder, CGRect(x: -2000, y: 0, width: 4000, height: 2000),
                 Color(red: 0.45, green: 0.28, blue: 0.12))
            line(ladder, CGPoint(x: -2000, y: 0), CGPoint(x: 2000, y: 0), width: 2)
        }

        var marks = ladder
        marks.clip(to: Path(CGRect(x: -150, y: -pitch * pixelsPerDegree - 112,
                                   width: 300, height: 225)))
        for tenth in -36...36 where tenth != 0 {
            let degrees = Double(tenth) * 2.5
            let y = -degrees * pixelsPerDegree
            let half: Double = tenth % 4 == 0 ? 60 : (tenth % 2 == 0 ? 34 : 17)
            line(marks, CGPoint(x: -half, y: y), CGPoint(x: half, y: y), width: 2)
            if tenth % 2 == 0 {
                let number = "\(Int(abs(degrees)))"
                text(marks, number, at: CGPoint(x: -half - 17, y: y), size: 16)
                text(marks, number, at: CGPoint(x: half + 17, y: y), size: 16)
            }
            // Garmin excessive attitude red chevrons at +30° and -20°.
            if degrees == 30 || degrees == 40 {
                chevron(marks, at: y, pointingDown: true)
            } else if degrees == -20 || degrees == -30 {
                chevron(marks, at: y, pointingDown: false)
            }
        }

        // Bank scale: Garmin G500 TXi default is Sky Pointer (fixed scale, rotating pointer).
        var fixed = context
        fixed.translateBy(x: center.x, y: center.y)
        let scaleCtx = skyPointer ? fixed : world
        let ptrCtx = skyPointer ? world : fixed

        // Outer bank arc + ticks
        var arc = Path()
        arc.addArc(center: .zero, radius: 132, startAngle: .degrees(-150), endAngle: .degrees(-30), clockwise: false)
        scaleCtx.stroke(arc, with: .color(.white), lineWidth: 1.5)
        for angle in [-60.0, -45, -30, -20, -10, 0, 10, 20, 30, 45, 60] {
            var tick = scaleCtx
            tick.rotate(by: .degrees(angle))
            if angle == 0 {
                triangle(tick, CGPoint(x: 0, y: -132), CGPoint(x: -8, y: -146), CGPoint(x: 8, y: -146), .white)
            } else if abs(angle) == 45 {
                triangle(tick, CGPoint(x: 0, y: -132), CGPoint(x: -5, y: -141), CGPoint(x: 5, y: -141), .white)
            } else {
                let length: Double = angle.truncatingRemainder(dividingBy: 30) == 0 ? 18 : 10
                line(tick, CGPoint(x: 0, y: -132), CGPoint(x: 0, y: -132 - length), width: 2)
            }
        }

        // Roll pointer + slip/skid trapezoid
        triangle(ptrCtx, CGPoint(x: 0, y: -131), CGPoint(x: -10, y: -114), CGPoint(x: 10, y: -114), .white)
        if let slip = values[.slip] {
            let offset = max(-34, min(34, slip * 4))
            var trap = Path()
            trap.addLines([
                CGPoint(x: offset - 11, y: -111), CGPoint(x: offset + 11, y: -111),
                CGPoint(x: offset + 14, y: -104), CGPoint(x: offset - 14, y: -104),
            ])
            trap.closeSubpath()
            ptrCtx.fill(trap, with: .color(.white))
        }

        // Flight director bars (Garmin 1-cue magenta chevron or 2-cue cross-pointer).
        if (values[.director] ?? 0) >= 1,
           let commandPitch = values[.directorPitch], let commandRoll = values[.directorRoll] {
            if twoCueFD {
                let py = max(-90, min(90, -(commandPitch - pitch) * pixelsPerDegree))
                let rx = max(-90, min(90, (commandRoll - roll) * 3.0))
                line(fixed, CGPoint(x: -75, y: py), CGPoint(x: 75, y: py), width: 5, color: magenta)
                line(fixed, CGPoint(x: rx, y: -70), CGPoint(x: rx, y: 70), width: 5, color: magenta)
            } else {
                var bars = fixed
                bars.translateBy(x: 0, y: max(-90, min(90, -(commandPitch - pitch) * pixelsPerDegree)))
                bars.rotate(by: .degrees(max(-35, min(35, commandRoll - roll))))
                var leftWing = Path()
                leftWing.addLines([CGPoint(x: 0, y: 0), CGPoint(x: -94, y: 26), CGPoint(x: -82, y: 32), CGPoint(x: 0, y: 6)])
                leftWing.closeSubpath()
                var rightWing = Path()
                rightWing.addLines([CGPoint(x: 0, y: 0), CGPoint(x: 94, y: 26), CGPoint(x: 82, y: 32), CGPoint(x: 0, y: 6)])
                rightWing.closeSubpath()
                bars.fill(leftWing, with: .color(magenta))
                bars.fill(rightWing, with: .color(magenta))
                bars.stroke(leftWing, with: .color(.black), lineWidth: 1)
                bars.stroke(rightWing, with: .color(.black), lineWidth: 1)
            }
        }

        // Aircraft symbol (Garmin yellow delta wings + side bars).
        var symbol = Path()
        symbol.move(to: CGPoint(x: 0, y: 3))
        symbol.addLine(to: CGPoint(x: -95, y: 37))
        symbol.addLine(to: CGPoint(x: -61, y: 37))
        symbol.addLine(to: CGPoint(x: 0, y: 17))
        symbol.addLine(to: CGPoint(x: 61, y: 37))
        symbol.addLine(to: CGPoint(x: 95, y: 37))
        symbol.closeSubpath()
        fixed.fill(symbol, with: .color(.yellow))
        fixed.stroke(symbol, with: .color(.black), lineWidth: 1)
        for sign in [-1.0, 1.0] {
            let refBar = CGRect(x: sign > 0 ? 115 : -149, y: -3, width: 34, height: 6)
            fill(fixed, refBar, .yellow)
            fixed.stroke(Path(refBar), with: .color(.black), lineWidth: 1)
        }

        // Conformal Flight Path Marker (FPM / Velocity Vector) when SVT & GS > 30 kt.
        if let cam, svtFpm {
            drawFlightPathMarker(context, cam: cam)
        }
    }

    // MARK: - Garmin G500 TXi SVT Conformal Overlays

    private func drawSVTRunways(_ context: GraphicsContext, cam: SVTCamera) {
        let nearby = runways.nearby(cam.position, radiusNM: 14)
        guard !nearby.isEmpty else { return }
        let destApt = UserDefaults.standard.string(forKey: "destination") ?? navigator.planAirports.last ?? ""

        for rwy in nearby {
            let isDest = rwy.airport == destApt
            let elevFt = rwy.elevationFt + 3.0 // slight lift so crisp above DEM triangles
            let p1 = cam.enu(of: rwy.p1, altitudeFt: elevFt)
            let p2 = cam.enu(of: rwy.p2, altitudeFt: elevFt)
            let axis = p2 - p1
            let horizLen = hypot(axis.x, axis.z)
            guard horizLen > 50 else { continue }
            // Perpendicular right unit vector in horizontal plane
            let halfWidM = max(12.0, rwy.widthFt * 0.3048 * 0.5)
            let perp = SIMD3<Double>(-axis.z / horizLen, 0, axis.x / horizLen) * halfWidM

            guard let c1 = cam.projectENU(p1 - perp),
                  let c2 = cam.projectENU(p1 + perp),
                  let c3 = cam.projectENU(p2 + perp),
                  let c4 = cam.projectENU(p2 - perp) else { continue }

            var poly = Path()
            poly.move(to: c1.screen)
            poly.addLine(to: c2.screen)
            poly.addLine(to: c3.screen)
            poly.addLine(to: c4.screen)
            poly.closeSubpath()

            context.fill(poly, with: .color(Color(white: 0.14).opacity(0.88)))
            context.stroke(poly, with: .color(isDest ? cyan : .white), lineWidth: isDest ? 2.2 : 1.5)

            // Centerline & extended final approach centerline for destination airport runways
            if let mid1 = cam.projectENU(p1), let mid2 = cam.projectENU(p2) {
                var cl = Path()
                cl.move(to: mid1.screen)
                cl.addLine(to: mid2.screen)
                context.stroke(cl, with: .color(.white.opacity(0.8)),
                               style: StrokeStyle(lineWidth: 1, dash: [6, 5]))
            }
            if isDest {
                let unitAxis = SIMD3<Double>(axis.x / horizLen, 0, axis.z / horizLen)
                let ext1 = p1 - unitAxis * 5500.0 // ~3 NM extended centerline from end 1
                let ext2 = p2 + unitAxis * 5500.0 // ~3 NM extended centerline from end 2
                if let a = cam.projectENU(ext1), let b = cam.projectENU(p1) {
                    var ext = Path()
                    ext.move(to: a.screen); ext.addLine(to: b.screen)
                    context.stroke(ext, with: .color(cyan.opacity(0.65)),
                                   style: StrokeStyle(lineWidth: 1.5, dash: [10, 8]))
                }
                if let a = cam.projectENU(ext2), let b = cam.projectENU(p2) {
                    var ext = Path()
                    ext.move(to: a.screen); ext.addLine(to: b.screen)
                    context.stroke(ext, with: .color(cyan.opacity(0.65)),
                                   style: StrokeStyle(lineWidth: 1.5, dash: [10, 8]))
                }
            }
        }
    }

    private func drawSVTAirportSigns(_ context: GraphicsContext, cam: SVTCamera) {
        let airports = navigator.database.nearby(cam.position, radius: 15)
            .filter { $0.type == "A" }
            .sorted { cam.position.distance(to: $0.point) < cam.position.distance(to: $1.point) }
            .prefix(10)

        var placed: [CGPoint] = []
        let activeDest = UserDefaults.standard.string(forKey: "destination") ?? navigator.planAirports.last ?? ""

        for apt in airports {
            let elevFt = runways.elevations[apt.ident]
                ?? terrain.elevationMeters(lat: apt.lat, lon: apt.lon).map { Double($0) * 3.28084 }
                ?? 0
            guard let base = cam.project(apt.point, altitudeFt: elevFt + 5),
                  let top = cam.project(apt.point, altitudeFt: elevFt + 650) else { continue }
            let pt = top.screen
            // Keep signposts inside the attitude viewport and clear of airspeed/altitude tapes
            guard pt.x > 290, pt.x < 860, pt.y > 46, pt.y < 340 else { continue }
            if placed.contains(where: { abs($0.x - pt.x) < 62 && abs($0.y - pt.y) < 24 }) { continue }
            placed.append(pt)

            let highlight = apt.ident == activeDest
            line(context, CGPoint(x: pt.x, y: pt.y + 10), base.screen,
                 width: 1.2, color: (highlight ? magenta : cyan).opacity(0.75))

            let tagRect = CGRect(x: pt.x - 28, y: pt.y - 10, width: 56, height: 20)
            fill(context, tagRect, Color.black.opacity(0.72))
            context.stroke(Path(tagRect), with: .color(highlight ? magenta : cyan), lineWidth: 1.2)
            text(context, apt.ident, at: pt, size: 12, color: highlight ? magenta : cyan)
        }
    }

    private func drawSVTPathways(_ context: GraphicsContext, cam: SVTCamera) {
        guard let g = navigator.guidance, !navigator.suspended else { return }
        let trueCourse = normalized(g.course + navigator.variation)
        let isApproach = g.to.leg?.kind == .approach && g.to.leg?.missed != true
        let courseRad = trueCourse.radians
        let dirHoriz = SIMD3<Double>(sin(courseRad), 0, cos(courseRad))
        let rightVec = SIMD3<Double>(cos(courseRad), 0, -sin(courseRad))

        // Target altitude along the pathway: glidepath/VNAV target or selected altitude
        let targetAltFt: Double = {
            if let legAlt = g.to.leg?.altitude { return legAlt }
            if let v = navigator.vertical { return v.altitude }
            return values[.selectedAltitude] ?? (cam.altitudeMeters * 3.28084)
        }()
        let glideDeg = g.to.leg?.glidepath ?? (navigator.vertical != nil ? navigator.vnavAngle : 0.0)

        // Anchor pathway laterally to the active leg track passing through g.to
        let toENU = cam.enu(of: g.to.point, altitudeFt: targetAltFt)
        let alongDistM = toENU.x * dirHoriz.x + toENU.z * dirHoriz.z
        let crossM = toENU.x * rightVec.x + toENU.z * rightVec.z
        guard alongDistM > 180 else { return }

        let halfW: Double = isApproach ? 42.0 : 95.0
        let halfH: Double = isApproach ? 24.0 : 52.0
        let distancesNM: [Double] = isApproach ? [0.4, 0.8, 1.3, 1.9, 2.6] : [0.6, 1.3, 2.1, 3.0, 4.0]

        for (i, dNM) in distancesNM.enumerated() {
            let aheadM = dNM * 1852.0
            guard aheadM < alongDistM else { continue }
            let remainingM = alongDistM - aheadM
            let boxAltFt: Double = {
                if glideDeg > 0.2 {
                    let climbFt = remainingM * tan(glideDeg.radians) * 3.28084
                    let selAlt = values[.selectedAltitude] ?? 99_999
                    return min(targetAltFt + climbFt, isApproach ? targetAltFt + climbFt : max(targetAltFt, selAlt))
                }
                return values[.selectedAltitude] ?? (cam.altitudeMeters * 3.28084)
            }()

            let centerENU = dirHoriz * aheadM + rightVec * crossM
                + SIMD3<Double>(0, boxAltFt * 0.3048 - cam.altitudeMeters, 0)

            guard let tl = cam.projectENU(centerENU - rightVec * halfW + SIMD3<Double>(0, halfH, 0)),
                  let tr = cam.projectENU(centerENU + rightVec * halfW + SIMD3<Double>(0, halfH, 0)),
                  let br = cam.projectENU(centerENU + rightVec * halfW - SIMD3<Double>(0, halfH, 0)),
                  let bl = cam.projectENU(centerENU - rightVec * halfW - SIMD3<Double>(0, halfH, 0)) else { continue }

            let alpha = max(0.28, 0.90 - Double(i) * 0.14)
            let boxColor = magenta.opacity(alpha)
            // Garmin SVT Pathways: open corner brackets for a clean, uncluttered Highway-in-the-Sky
            drawPathwayBracket(context, corner: tl.screen, a: tr.screen, b: bl.screen, color: boxColor)
            drawPathwayBracket(context, corner: tr.screen, a: tl.screen, b: br.screen, color: boxColor)
            drawPathwayBracket(context, corner: br.screen, a: bl.screen, b: tr.screen, color: boxColor)
            drawPathwayBracket(context, corner: bl.screen, a: br.screen, b: tl.screen, color: boxColor)
        }
    }

    private func drawPathwayBracket(_ context: GraphicsContext, corner: CGPoint,
                                    a: CGPoint, b: CGPoint, color: Color) {
        let p1 = CGPoint(x: corner.x + (a.x - corner.x) * 0.26, y: corner.y + (a.y - corner.y) * 0.26)
        let p2 = CGPoint(x: corner.x + (b.x - corner.x) * 0.26, y: corner.y + (b.y - corner.y) * 0.26)
        var path = Path()
        path.move(to: p1)
        path.addLine(to: corner)
        path.addLine(to: p2)
        context.stroke(path, with: .color(color), lineWidth: 2.2)
    }

    private func drawSVTHorizonHeading(_ context: GraphicsContext, cam: SVTCamera) {
        let variation = navigator.variation
        for magDeg in stride(from: 0, to: 360, by: 10) {
            let trueBrg = normalized(Double(magDeg) + variation)
            guard let pt = cam.projectDirection(trueBearing: trueBrg, elevationDeg: 0),
                  pt.x > 260, pt.x < 890, pt.y > 52, pt.y < 365 else { continue }
            let major = magDeg % 30 == 0
            line(context, CGPoint(x: pt.x, y: pt.y - (major ? 7 : 4)),
                 CGPoint(x: pt.x, y: pt.y + 2), width: major ? 1.8 : 1.1, color: .white.opacity(0.9))
            if major {
                let label = String(format: "%03d", magDeg == 0 ? 360 : magDeg)
                text(context, label, at: CGPoint(x: pt.x, y: pt.y - 16), size: 12, color: .white.opacity(0.92))
            }
        }
    }

    private func drawFlightPathMarker(_ context: GraphicsContext, cam: SVTCamera) {
        guard let gs = values[.groundSpeed], gs > 30 else { return }
        let vsFpm = values[.verticalSpeed] ?? 0
        let gsFpm = gs * 101.2686 // 1 kt = 101.2686 ft/min
        let fpaDeg = atan2(vsFpm, gsFpm) * 180.0 / .pi
        let trackMag = values[.groundTrack] ?? values[.heading] ?? 0
        let trackTrue = normalized(trackMag + navigator.variation)
        guard let rawPt = cam.projectDirection(trueBearing: trackTrue, elevationDeg: fpaDeg) else { return }
        let pt = CGPoint(x: max(300, min(860, rawPt.x)), y: max(68, min(338, rawPt.y)))

        // Draw crisp black backing then Garmin green FPM symbol (circle + wings + vertical tail)
        for (color, width) in [(Color.black.opacity(0.75), 5.0), (green, 2.6)] {
            context.stroke(Path(ellipseIn: CGRect(x: pt.x - 10, y: pt.y - 10, width: 20, height: 20)),
                           with: .color(color), lineWidth: width)
            line(context, CGPoint(x: pt.x - 24, y: pt.y), CGPoint(x: pt.x - 10, y: pt.y), width: width, color: color)
            line(context, CGPoint(x: pt.x + 10, y: pt.y), CGPoint(x: pt.x + 24, y: pt.y), width: width, color: color)
            line(context, CGPoint(x: pt.x, y: pt.y - 10), CGPoint(x: pt.x, y: pt.y - 21), width: width, color: color)
        }
    }

    /// Conformal 3D TCAS traffic targets in Synthetic Vision (amber TA, cyan proximate, white other).
    private func drawSVTTraffic(_ context: GraphicsContext, cam: SVTCamera) {
        let myAltFt = cam.altitudeMeters * 3.28084
        for target in traffic.values where target.isThere {
            let distNM = cam.position.distance(to: target.point)
            guard distNM > 0.05, distNM <= 15.0 else { continue }
            let tAltFt = target.elevation * 3.28084
            guard let proj = cam.project(target.point, altitudeFt: tAltFt) else { continue }
            let pt = proj.screen
            guard pt.x > 260, pt.x < 890, pt.y > 50, pt.y < 360 else { continue }

            let relFt = tAltFt - myAltFt
            let isTA = distNM < 3.0 && abs(relFt) < 1000
            let isProx = distNM < 6.0 && abs(relFt) < 1200
            let sz: Double = max(6, min(14, 16 - distNM * 0.7))

            if isTA {
                let circle = Path(ellipseIn: CGRect(x: pt.x - sz, y: pt.y - sz, width: sz * 2, height: sz * 2))
                context.fill(circle, with: .color(amber))
                context.stroke(circle, with: .color(.black), lineWidth: 1.5)
            } else {
                var diamond = Path()
                diamond.addLines([
                    CGPoint(x: pt.x, y: pt.y - sz), CGPoint(x: pt.x + sz, y: pt.y),
                    CGPoint(x: pt.x, y: pt.y + sz), CGPoint(x: pt.x - sz, y: pt.y)
                ])
                diamond.closeSubpath()
                if isProx {
                    context.fill(diamond, with: .color(cyan))
                    context.stroke(diamond, with: .color(.black), lineWidth: 1.2)
                } else {
                    context.fill(diamond, with: .color(.black.opacity(0.55)))
                    context.stroke(diamond, with: .color(.white), lineWidth: 1.8)
                }
            }
            let hundreds = Int((relFt / 100.0).rounded())
            let arrow = target.verticalSpeed > 500 ? "↑" : (target.verticalSpeed < -500 ? "↓" : "")
            let tag = String(format: "%+03d%@", hundreds, arrow)
            text(context, tag, at: CGPoint(x: pt.x, y: pt.y - sz - 9), size: 11,
                 color: isTA ? amber : isProx ? cyan : .white)
        }
    }

    /// 3D FAA Obstacle Towers in Synthetic Vision (amber within 1000 ft, red within 100 ft / above).
    private func drawSVTObstacles(_ context: GraphicsContext, cam: SVTCamera) {
        let obs = ObstacleDatabase.Store.shared.database.nearby(cam.position, radiusNM: 10, minAGL: 300)
        guard !obs.isEmpty else { return }
        let myAltFt = cam.altitudeMeters * 3.28084
        for o in obs.prefix(25) {
            let baseFt = o.mslFt - o.aglFt
            guard let base = cam.project(o.point, altitudeFt: baseFt),
                  let top = cam.project(o.point, altitudeFt: o.mslFt) else { continue }
            let relFt = o.mslFt - myAltFt
            let col: Color = relFt >= -100 ? .red : relFt >= -1000 ? amber : Color(white: 0.78)
            line(context, base.screen, top.screen, width: 2.0, color: col)
            let cap = Path(ellipseIn: CGRect(x: top.screen.x - 3, y: top.screen.y - 3, width: 6, height: 6))
            context.fill(cap, with: .color(col))
        }
    }

    /// Authentic Garmin G500 TXi lower-left PFD Inset Mini-Map (active route, airports, traffic).
    private func drawInsetMap(_ context: GraphicsContext) {
        guard let ship = navigator.position else { return }
        let rect = CGRect(x: 16, y: 534, width: 186, height: 158)
        fill(context, rect, Color.black.opacity(0.84))
        context.stroke(Path(rect), with: .color(Color(white: 0.45)), lineWidth: 1.5)

        var clipped = context
        clipped.clip(to: Path(rect))
        let rangeNM = 15.0
        let anchor = CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.68)
        let hdgTrue = values[.trueHeading] ?? 0
        let proj = Projection(middle: ship, anchor: anchor, scale: (rect.height * 0.55) / rangeNM, rotation: hdgTrue)

        // Range ring
        let ringR = rect.height * 0.36
        clipped.stroke(Path(ellipseIn: CGRect(x: anchor.x - ringR, y: anchor.y - ringR, width: ringR * 2, height: ringR * 2)),
                       with: .color(.white.opacity(0.28)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

        // Nearby airports
        for apt in navigator.database.nearby(ship, radius: 18) where apt.type == "A" {
            let p = proj.screen(apt.point)
            guard rect.contains(p) else { continue }
            clipped.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(cyan))
            text(clipped, apt.ident, at: CGPoint(x: p.x + 18, y: p.y), size: 9, color: cyan)
        }

        // Active flight plan
        if navigator.plan.count >= 2 {
            for i in 1..<navigator.plan.count {
                let isAct = navigator.active == i && navigator.offPlan == nil
                line(clipped, proj.screen(navigator.plan[i - 1].point), proj.screen(navigator.plan[i].point),
                     width: isAct ? 2.4 : 1.4, color: isAct ? magenta : .white.opacity(0.7))
            }
        }
        if let off = navigator.offPlan {
            line(clipped, anchor, proj.screen(off.point), width: 2.2, color: magenta)
        }

        // Traffic dots
        let myAltFt = values[.elevation].map { $0 * 3.28084 } ?? (values[.altitude] ?? 0)
        for t in traffic.values where t.isThere {
            let p = proj.screen(t.point)
            guard rect.contains(p) else { continue }
            let rel = abs(t.elevation * 3.28084 - myAltFt)
            let c: Color = ship.distance(to: t.point) < 3 && rel < 1000 ? amber : .white
            clipped.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(c))
        }

        // Ownship chevron
        triangle(clipped, CGPoint(x: anchor.x, y: anchor.y - 7),
                 CGPoint(x: anchor.x - 5, y: anchor.y + 5),
                 CGPoint(x: anchor.x + 5, y: anchor.y + 5), .white)
        text(clipped, "INSET 15NM", at: CGPoint(x: rect.minX + 42, y: rect.minY + 11), size: 10, color: cyan)
    }

    private func chevron(_ context: GraphicsContext, at y: Double, pointingDown: Bool) {
        let dir = pointingDown ? 1.0 : -1.0
        var path = Path()
        path.move(to: CGPoint(x: -44, y: y - dir * 18))
        path.addLine(to: CGPoint(x: 0, y: y))
        path.addLine(to: CGPoint(x: 44, y: y - dir * 18))
        context.stroke(path, with: .color(.red), lineWidth: 5)
    }

    // MARK: - FMA (Autopilot Scoreboard)

    private var localizerTuned: Bool {
        guard let source = values[.source], Int(source) != 2,
              let khz = values[Int(source) == 1 ? .nav2Active : .nav1Active] else { return false }
        return khz < 11200 && (Int(khz) / 10) % 2 == 1
    }

    private var currentLateralActive: String? {
        let gps = Int(values[.source] ?? 2) == 2
        let radio = localizerTuned ? "LOC" : "VOR"
        let choices: [(DataRef, String)] = [
            (.togaStatus, "TO/GA"),
            (.backCourseMode, "BC"),
            (.approachMode, gps ? "GPS" : localizerTuned ? "LOC" : "VAPP"),
            (.gpsMode, "GPS"),
            (.navMode, gps ? "GPS" : radio),
            (.headingMode, "HDG"),
            (.rollMode, "ROL"),
        ]
        return choices.first { Int(values[$0.0] ?? 0) == 2 }?.1
    }

    private var currentVerticalActive: String? {
        if navigator.vnavAltCaptured != nil { return "ALTV" }
        if navigator.vnavCoupled { return "VNAV" }
        let gps = Int(values[.source] ?? 2) == 2
        let choices: [(DataRef, String)] = [
            (.glideslopeMode, gps ? "GP" : "GS"),
            (.altitudeMode, "ALT"),
            (.vsMode, "VS"),
            (.speedMode, "IAS"),
            (.togaStatus, "TO/GA"),
            (.pitchMode, "PIT"),
        ]
        return choices.first { Int(values[$0.0] ?? 0) == 2 }?.1
    }

    private func drawAnnunciators(_ context: GraphicsContext, now: Date) {
        for (x, width) in [(322.0, 128.0), (454, 292), (750, 152)] {
            fill(context, CGRect(x: x, y: 0, width: width, height: 48), .black.opacity(0.68))
        }
        let gps = Int(values[.source] ?? 2) == 2
        let radio = localizerTuned ? "LOC" : "VOR"
        let latChoices: [(DataRef, String)] = [
            (.togaStatus, "TO/GA"), (.backCourseMode, "BC"),
            (.approachMode, gps ? "GPS" : localizerTuned ? "LOC" : "VAPP"),
            (.gpsMode, "GPS"), (.navMode, gps ? "GPS" : radio),
            (.headingMode, "HDG"), (.rollMode, "ROL"),
        ]

        // Lateral active (green, reverse-video flash for 5s on capture) + armed (white below).
        if let active = currentLateralActive {
            let flash = now.timeIntervalSince(latCaptureAt) < 5 && Int(now.timeIntervalSince(latCaptureAt) * 4) % 2 == 0
            if flash {
                fill(context, CGRect(x: 332, y: 4, width: 108, height: 22), green)
                text(context, active, at: CGPoint(x: 386, y: 15), size: 19, color: .black)
            } else {
                text(context, active, at: CGPoint(x: 386, y: 15), size: 19, color: green)
            }
        }
        if let armed = latChoices.first(where: { Int(values[$0.0] ?? 0) == 1 })?.1 {
            text(context, armed, at: CGPoint(x: 386, y: 37), size: 13)
        }

        // Vertical active: ALT uses captured `altitudeHoldFt`, NOT dialed `selectedAltitude`!
        let activeVert = currentVerticalActive
        var label = activeVert ?? ""
        switch activeVert {
        case "ALT":
            let held = values[.altitudeHoldFt] ?? values[.altitude] ?? values[.selectedAltitude] ?? 0
            label = "ALT \(Int((held / 10).rounded() * 10))"
        case "ALTV":
            let cap = navigator.vnavAltCaptured ?? 0
            label = "ALTV \(Int(cap))"
        case "VS":
            label = String(format: "VS %+.0f", values[.selectedVerticalSpeed] ?? 0)
        case "IAS":
            label = "IAS \(Int(values[.selectedAirspeed] ?? 0))KT"
        case "VNAV":
            label = String(format: "VNAV %+.0f", values[.selectedVerticalSpeed] ?? 0)
        default: break
        }
        if activeVert != nil {
            let flash = now.timeIntervalSince(vertCaptureAt) < 5 && Int(now.timeIntervalSince(vertCaptureAt) * 4) % 2 == 0
            if flash {
                fill(context, CGRect(x: 754, y: 4, width: 144, height: 22), green)
                text(context, label, at: CGPoint(x: 826, y: 15), size: 14, color: .black)
            } else {
                text(context, label, at: CGPoint(x: 826, y: 15), size: 14, color: green)
            }
        }

        // Vertical armed modes (ALTS, ALTV, VNAV, GS/GP).
        var armedVert: [String] = []
        let onGlide = activeVert == "GP" || activeVert == "GS"
        if !onGlide {
            let climbing = ["VS", "IAS", "TO/GA", "PIT", "VNAV"].contains(activeVert ?? "")
            if Int(values[.altitudeMode] ?? 0) == 1 || climbing { armedVert.append("ALTS") }
            if navigator.vnavCoupled, let path = navigator.vertical,
               let sel = values[.selectedAltitude], path.altitude > sel + 50 {
                armedVert.append("ALTV")
            }
            if navigator.vnavArmed && !navigator.vnavCoupled { armedVert.append("VNAV") }
        }
        if Int(values[.glideslopeMode] ?? 0) == 1 { armedVert.append(gps ? "GP" : "GS") }
        text(context, armedVert.joined(separator: " "), at: CGPoint(x: 826, y: 37), size: 12)

        // Center AP / YD / FD / Disconnected scoreboard
        if (values[.failServo] ?? 0) >= 6 {
            fill(context, CGRect(x: 520, y: 10, width: 110, height: 28), .red)
            text(context, "AFCS FAIL", at: CGPoint(x: 575, y: 24), size: 16, color: .white)
        } else if let off = apDisconnected, now.timeIntervalSince(off) < 5 {
            if Int(now.timeIntervalSince(off) * 4) % 2 == 0 {
                fill(context, CGRect(x: 535, y: 10, width: 44, height: 28), .yellow)
                text(context, "AP", at: CGPoint(x: 557, y: 24), size: 21, color: .black)
            }
        } else if (values[.autopilot] ?? 0) >= 1 {
            text(context, "AP", at: CGPoint(x: 557, y: 24), size: 21, color: green)
        } else if (values[.director] ?? 0) >= 1 {
            text(context, "FD", at: CGPoint(x: 557, y: 24), size: 21, color: green)
        }
        if (values[.yawDamper] ?? 0) >= 1 {
            text(context, "YD", at: CGPoint(x: 645, y: 24), size: 21, color: green)
        }

        // GFC 500 TRIM UP / TRIM DN & Underspeed/Overspeed Protection (MINSPD / MAXSPD)
        if (values[.autopilot] ?? 0) >= 1 {
            let trimDir = values[.elevatorTrimDir] ?? 0
            let trimVal = values[.elevatorTrim] ?? 0
            let trimWarn: String? = trimDir > 0.5 || trimVal > 0.75 ? "TRIM UP"
                : (trimDir < -0.5 || trimVal < -0.75 ? "TRIM DN" : nil)
            if let trimWarn {
                let r = CGRect(x: 906, y: 4, width: 88, height: 22)
                fill(context, r, amber)
                text(context, trimWarn, at: CGPoint(x: r.midX, y: r.midY), size: 13, color: .black)
            }
            if let ias = values[.airspeed], ias > 35 {
                let vs1 = values[.vs1] ?? 70
                let vno = values[.vno] ?? 178
                if ias < vs1 + 7 {
                    let r = CGRect(x: 906, y: 28, width: 88, height: 20)
                    fill(context, r, amber)
                    text(context, "MINSPD", at: CGPoint(x: r.midX, y: r.midY), size: 13, color: .black)
                } else if ias > vno + 2 {
                    let r = CGRect(x: 906, y: 28, width: 88, height: 20)
                    fill(context, r, .red)
                    text(context, "MAXSPD", at: CGPoint(x: r.midX, y: r.midY), size: 13, color: .white)
                }
            }
        }
    }

    /// Where the GPS is taking you: from, to, course and distance.
    private func drawNextWaypoint(_ context: GraphicsContext) {
        guard let guidance = navigator.guidance else { return }
        let xOrigin: Double = reversionary ? 130 : 16
        let width: Double = reversionary ? 186 : 292
        let area = CGRect(x: xOrigin, y: 16, width: width, height: 64)
        fill(context, area, .black.opacity(0.75))
        var from = ""
        if navigator.offPlan == nil, let active = navigator.active, active > 0,
           navigator.plan.indices.contains(active - 1) {
            from = navigator.plan[active - 1].ident + " "
        }
        text(context, "\(from)→ \(guidance.to.ident)", at: CGPoint(x: area.midX, y: 34), size: 20, color: magenta)
        text(context, "DTK \(degrees(guidance.course))  " + String(format: "%.1f NM", guidance.distance),
             at: CGPoint(x: area.midX, y: 62), size: 16)
        if navigator.offsetMiles != 0 {
            text(context, String(format: "OFFSET %@ %.0f NM", navigator.offsetMiles > 0 ? "R" : "L",
                                 abs(navigator.offsetMiles)),
                 at: CGPoint(x: area.midX, y: 94), size: 15, color: .yellow)
        }
    }

    /// The VNAV path, where a glidepath would sit when there is none.
    private func drawVNAV(_ context: GraphicsContext) {
        guard navigator.vnavOn, (values[.hasVertical] ?? 0) < 1, let path = navigator.vertical else { return }
        if let top = path.toTop, top <= 60 {
            text(context, "TOD \(Int(top))s", at: CGPoint(x: 735, y: 100), size: 14, color: magenta)
        }
        guard let deviation = path.deviation else { return }
        fill(context, CGRect(x: 760, y: 112, width: 20, height: 174), .black.opacity(0.55))
        for offset in [-60.0, -30, 30, 60] {
            circle(context, CGPoint(x: 770, y: 199 + offset), radius: 4)
        }
        line(context, CGPoint(x: 762, y: 199), CGPoint(x: 778, y: 199), width: 2)
        // Full scale is 500 feet. Above the path puts the pointer below.
        let y = 199 + max(-75, min(75, deviation * 0.15))
        line(context, CGPoint(x: 762, y: y - 9), CGPoint(x: 776, y: y), width: 4, color: magenta)
        line(context, CGPoint(x: 776, y: y), CGPoint(x: 762, y: y + 9), width: 4, color: magenta)
        fill(context, CGRect(x: 760, y: 90, width: 20, height: 20), .black.opacity(0.8))
        text(context, "V", at: CGPoint(x: 770, y: 100), size: 15, color: magenta)
    }

    /// Practice cues for MINSPD / MAXSPD (GFC 500 ESP/USP protection alerts).
    private func drawSpeedAlerts(_ context: GraphicsContext) {
        guard (values[.autopilot] ?? 0) >= 1, (values[.groundSpeed] ?? 0) > 40,
              let speed = values[.airspeed] else { return }
        var alert: String?
        if let stall = values[.vs1], stall > 0, speed < stall * 1.18 { alert = "MINSPD" }
        if let never = values[.vne], never > 0, speed > never - 5 { alert = "MAXSPD" }
        guard let alert else { return }
        fill(context, CGRect(x: 545, y: 54, width: 110, height: 28), amber)
        text(context, alert, at: CGPoint(x: 600, y: 68), size: 18, color: .black)
    }

    private func drawAirspeed(_ context: GraphicsContext) {
        let box = CGRect(x: 322, y: 84, width: 100, height: 220)
        fill(context, box, .black.opacity(0.55))
        let middle = 199.0

        // Cyan Selected Airspeed box above airspeed tape when IAS mode is active.
        if Int(values[.speedMode] ?? 0) == 2, let selected = values[.selectedAirspeed] {
            let iasBox = CGRect(x: 322, y: 52, width: 100, height: 30)
            fill(context, iasBox, .black.opacity(0.85))
            context.stroke(Path(iasBox), with: .color(cyan), lineWidth: 1)
            text(context, "\(Int(selected.rounded())) KT", at: CGPoint(x: iasBox.midX, y: iasBox.midY), size: 17, color: cyan)
        }

        let pitotFailed = (values[.failPitot] ?? 0) >= 6
        guard !pitotFailed, let speed = values[.airspeed] else {
            line(context, CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY), width: 3, color: .red)
            line(context, CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.maxX, y: box.minY), width: 3, color: .red)
            flag(context, "IAS", at: CGPoint(x: box.midX, y: middle))
            return
        }
        let pixelsPerKnot = 3.9
        func y(_ knots: Double) -> Double { middle - (knots - speed) * pixelsPerKnot }

        var scale = context
        scale.clip(to: Path(box))

        func band(_ from: DataRef, _ to: DataRef, _ color: Color, x: Double, width: Double) {
            guard let low = values[from], let high = values[to], high > low, low > 0 else { return }
            fill(scale, CGRect(x: x, y: y(high), width: width, height: y(low) - y(high)), color)
        }
        band(.vs1, .vno, .green, x: 415, width: 7)
        band(.vno, .vne, .yellow, x: 415, width: 7)
        band(.vso, .vfe, .white, x: 411, width: 4)
        if let limit = values[.vne], limit > 0 {
            fill(scale, CGRect(x: 415, y: box.minY, width: 7, height: max(0, y(limit) - box.minY)), .red)
        }

        let first = Int((speed / 10).rounded()) * 10
        for mark in stride(from: first - 40, through: first + 40, by: 5) where mark >= 0 {
            let major = mark % 10 == 0
            line(scale, CGPoint(x: major ? 401 : 406, y: y(Double(mark))),
                 CGPoint(x: 411, y: y(Double(mark))), width: 2)
            if major {
                text(scale, "\(mark)", at: CGPoint(x: 374, y: y(Double(mark))), size: 20)
            }
        }

        // 6-second Airspeed Trend Vector (magenta bar on right edge of tape).
        if abs(speedTrend) > 1.0 && speed > 25 {
            let targetY = max(box.minY, min(box.maxY, middle - speedTrend * pixelsPerKnot))
            line(scale, CGPoint(x: 419, y: middle), CGPoint(x: 419, y: targetY), width: 4, color: magenta)
        }

        // V-speed reference flags (SR22 G1: Vr, Vx, Vy, Vg, Vref)
        for (name, knots) in [("R", vr), ("X", vx), ("Y", vy), ("G", vg), ("REF", vref)] where knots > 0 {
            let at = y(Double(knots))
            if at >= box.minY && at <= box.maxY {
                let w: Double = name.count > 1 ? 34 : 20
                fill(context, CGRect(x: 424, y: at - 9, width: w, height: 18), .black)
                context.stroke(Path(CGRect(x: 424, y: at - 9, width: w, height: 18)), with: .color(cyan), lineWidth: 1)
                text(context, name, at: CGPoint(x: 424 + w / 2, y: at), size: 12, color: cyan)
            }
        }

        // Cyan IAS bug on tape
        if Int(values[.speedMode] ?? 0) == 2, let selected = values[.selectedAirspeed] {
            let by = max(box.minY + 10, min(box.maxY - 10, y(selected)))
            var bug = Path()
            bug.addLines([CGPoint(x: 422, y: by - 11), CGPoint(x: 413, y: by - 11),
                          CGPoint(x: 413, y: by - 4), CGPoint(x: 419, y: by),
                          CGPoint(x: 413, y: by + 4), CGPoint(x: 413, y: by + 11),
                          CGPoint(x: 422, y: by + 11)])
            bug.closeSubpath()
            scale.fill(bug, with: .color(cyan))
        }

        let over = (values[.vne] ?? 0) > 0 && speed > (values[.vne] ?? 0)
        readout(context, "\(Int(speed.rounded()))", tip: CGPoint(x: 422, y: middle), width: 100,
                pointsRight: true, background: over ? .red : .black)
    }

    private func drawAirData(_ context: GraphicsContext) {
        fill(context, CGRect(x: 322, y: 308, width: 100, height: 48), .black.opacity(0.85))
        for (label, ref, y) in [("TAS", DataRef.trueAirspeed, 320.0), ("GS", .groundSpeed, 343)] {
            text(context, label, at: CGPoint(x: 342, y: y), size: 15, color: .gray)
            text(context, whole(values[ref]), at: CGPoint(x: 398, y: y), size: 17)
        }
        fill(context, CGRect(x: 322, y: 360, width: 100, height: 26), .black.opacity(0.85))
        text(context, "OAT", at: CGPoint(x: 342, y: 373), size: 15, color: .gray)
        text(context, whole(values[.airTemp]) + "°C", at: CGPoint(x: 394, y: 373), size: 17)

        guard windStyle != 3, let from = values[.windFrom], let speed = values[.windSpeed],
              let heading = values[.heading] else { return }
        fill(context, CGRect(x: 322, y: 390, width: 100, height: 58), .black.opacity(0.85))
        if windStyle == 1 {
            if speed >= 1 {
                var arrow = context
                arrow.translateBy(x: 345, y: 414)
                arrow.rotate(by: .degrees(from + 180 - heading))
                line(arrow, CGPoint(x: 0, y: 17), CGPoint(x: 0, y: -12), width: 4)
                triangle(arrow, CGPoint(x: 0, y: -19), CGPoint(x: -8, y: -6), CGPoint(x: 8, y: -6), .white)
            }
            text(context, "\(Int(speed.rounded())) KT", at: CGPoint(x: 392, y: 405), size: 15)
            text(context, degrees(from), at: CGPoint(x: 388, y: 434), size: 14)
        } else {
            // Garmin Option 2: Headwind/Tailwind + Crosswind components
            let rel = (from - heading).radians
            let hw = speed * cos(rel)
            let xw = speed * sin(rel)
            text(context, "\(hw >= 0 ? "↓" : "↑") \(Int(abs(hw).rounded())) KT", at: CGPoint(x: 372, y: 406), size: 15)
            text(context, "\(xw >= 0 ? "←" : "→") \(Int(abs(xw).rounded())) KT", at: CGPoint(x: 372, y: 432), size: 15)
        }
    }

    private func drawAltitude(_ context: GraphicsContext, now: Date) {
        let box = CGRect(x: 784, y: 86, width: 96, height: 218)
        fill(context, box, .black.opacity(0.55))
        let middle = 199.0

        // Selected Altitude box with Garmin Altitude Alerter flashing
        let selBox = CGRect(x: 784, y: 52, width: 96, height: 32)
        let flashing = now < altAlertFlashUntil && Int(now.timeIntervalSinceReferenceDate * 4) % 2 == 0
        let alertColor: Color = altAlertState == 4 ? amber : cyan
        fill(context, selBox, flashing ? alertColor : .black.opacity(0.85))
        context.stroke(Path(selBox), with: .color(alertColor), lineWidth: 1.5)
        if let selected = values[.selectedAltitude] {
            text(context, "\(Int(selected.rounded()))", at: CGPoint(x: selBox.midX, y: selBox.midY),
                 size: 21, color: flashing ? .black : alertColor)
        }

        // Magenta VNAV target altitude box beside Selected Altitude (sits cleanly above vsBox!)
        if navigator.vnavOn, let vpath = navigator.vertical {
            let vBox = CGRect(x: 884, y: 52, width: 82, height: 22)
            fill(context, vBox, .black.opacity(0.85))
            context.stroke(Path(vBox), with: .color(magenta), lineWidth: 1)
            text(context, "\(Int(vpath.altitude))", at: CGPoint(x: vBox.midX, y: vBox.midY), size: 15, color: magenta)
        }

        // Barometer box (inHg or hPa, STD indicator at 29.92)
        if let baro = values[.baro] {
            let baroRect = CGRect(x: 784, y: 306, width: 96, height: 32)
            fill(context, baroRect, .black.opacity(0.85))
            context.stroke(Path(baroRect), with: .color(cyan.opacity(0.7)), lineWidth: 1)
            let isStd = abs(baro - 29.92) < 0.005
            let label = baroHpa
                ? String(format: "%.0f hPa", baro * 33.8639)
                : (isStd && (values[.altitude] ?? 0) >= 17500 ? "STD BARO" : String(format: "%.2f IN", baro))
            text(context, label, at: CGPoint(x: baroRect.midX, y: baroRect.midY), size: 16, color: cyan)
        }

        // Glidepath (GPS GP, magenta) or Glideslope (ILS GS, green) with Garmin "G" badge.
        let showPreviewGS = Int(values[.source] ?? 2) == 2 && (values[.hasVertical] ?? 0) < 1
            && navigator.loadedLocalizer != nil && (values[.nav1HasGs] ?? 0) >= 1
            && values[.nav1Active] == navigator.loadedLocalizer.map({ Double($0.frequency) })
        if (values[.hasVertical] ?? 0) >= 1, let dots = values[.verticalDots] {
            fill(context, CGRect(x: 760, y: 112, width: 20, height: 174), .black.opacity(0.55))
            fill(context, CGRect(x: 760, y: 90, width: 20, height: 20), .black.opacity(0.85))
            text(context, "G", at: CGPoint(x: 770, y: 100), size: 15, color: sourceColor)
            for offset in [-60.0, -30, 30, 60] {
                circle(context, CGPoint(x: 770, y: middle + offset), radius: 4)
            }
            line(context, CGPoint(x: 762, y: middle), CGPoint(x: 778, y: middle), width: 2)
            let y = middle + max(-2.5, min(2.5, dots)) * 30
            triangle(context, CGPoint(x: 770, y: y - 11), CGPoint(x: 778, y: y), CGPoint(x: 762, y: y), sourceColor)
            triangle(context, CGPoint(x: 770, y: y + 11), CGPoint(x: 778, y: y), CGPoint(x: 762, y: y), sourceColor)
        } else if showPreviewGS, let dots = values[.nav1Vdef] {
            // Cyan preview glideslope diamond while in GPS mode before auto-switch
            fill(context, CGRect(x: 760, y: 112, width: 20, height: 174), .black.opacity(0.45))
            fill(context, CGRect(x: 760, y: 90, width: 20, height: 20), .black.opacity(0.85))
            text(context, "G", at: CGPoint(x: 770, y: 100), size: 15, color: cyan)
            let y = middle + max(-2.5, min(2.5, dots)) * 30
            var diamond = Path()
            diamond.addLines([CGPoint(x: 770, y: y - 10), CGPoint(x: 778, y: y),
                              CGPoint(x: 770, y: y + 10), CGPoint(x: 762, y: y)])
            diamond.closeSubpath()
            context.stroke(diamond, with: .color(cyan), lineWidth: 2)
        }

        let staticFailed = (values[.failStatic] ?? 0) >= 6
        guard !staticFailed, let altitude = values[.altitude] else {
            line(context, CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY), width: 3, color: .red)
            line(context, CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.maxX, y: box.minY), width: 3, color: .red)
            flag(context, "ALT", at: CGPoint(x: box.midX, y: middle))
            return
        }
        var scale = context
        scale.clip(to: Path(box))
        let pixelsPerFoot = 0.39

        // 6-second Altitude Trend Vector (magenta bar on left edge of altitude tape).
        if let vs = values[.verticalSpeed], abs(vs) > 50 {
            let deltaFt = vs / 10.0  // 6 seconds = 1/10th of a minute
            let targetY = max(box.minY, min(box.maxY, middle - deltaFt * pixelsPerFoot))
            line(scale, CGPoint(x: 786, y: middle), CGPoint(x: 786, y: targetY), width: 4, color: magenta)
        }

        // Selected altitude notched cyan bug
        if let selected = values[.selectedAltitude] {
            let y = max(box.minY + 12, min(box.maxY - 12, middle - (selected - altitude) * pixelsPerFoot))
            var bug = Path()
            bug.addLines([CGPoint(x: 784, y: y - 13), CGPoint(x: 794, y: y - 13),
                          CGPoint(x: 794, y: y - 5), CGPoint(x: 787, y: y),
                          CGPoint(x: 794, y: y + 5), CGPoint(x: 794, y: y + 13),
                          CGPoint(x: 784, y: y + 13)])
            bug.closeSubpath()
            scale.fill(bug, with: .color(cyan))
        }

        // Garmin Minimums Bug on the altitude tape (cyan -> amber below/within 100 ft of DA/MDA)
        if minimums > 0 && !minimumsRA {
            let minAlt = Double(minimums)
            let my = middle - (minAlt - altitude) * pixelsPerFoot
            if my >= box.minY - 14 && my <= box.maxY + 14 {
                let atOrBelow = altitude <= minAlt + 5
                let approaching = altitude <= minAlt + 100
                let bugColor: Color = atOrBelow ? amber : approaching ? .white : cyan
                var mBug = Path()
                mBug.addLines([
                    CGPoint(x: 784, y: my),
                    CGPoint(x: 796, y: my - 6),
                    CGPoint(x: 806, y: my - 6),
                    CGPoint(x: 806, y: my - 2),
                    CGPoint(x: 798, y: my),
                    CGPoint(x: 806, y: my + 2),
                    CGPoint(x: 806, y: my + 6),
                    CGPoint(x: 796, y: my + 6),
                ])
                mBug.closeSubpath()
                scale.fill(mBug, with: .color(bugColor))
                line(scale, CGPoint(x: 784, y: my), CGPoint(x: 808, y: my), width: 2, color: bugColor)
            }
        }

        let first = Int((altitude / 100).rounded()) * 100
        for mark in stride(from: first - 400, through: first + 400, by: 20) {
            let y = middle - (Double(mark) - altitude) * pixelsPerFoot
            let major = mark % 100 == 0
            line(scale, CGPoint(x: 784, y: y), CGPoint(x: major ? 796 : 791, y: y), width: major ? 2 : 1)
            if major {
                text(scale, "\(mark)", at: CGPoint(x: 840, y: y), size: 19)
            }
        }
        readout(context, "\(Int(altitude.rounded()))", tip: CGPoint(x: 784, y: middle), width: 98,
                pointsRight: false, background: .black)
    }

    private func drawVerticalSpeed(_ context: GraphicsContext) {
        let tape = CGRect(x: 884, y: 100, width: 34, height: 198)
        fill(context, tape, .black.opacity(0.45))

        // Cyan Selected VS box directly above the VSI tape (cleanly below vBox, zero overlap!)
        if Int(values[.vsMode] ?? 0) == 2 || navigator.vnavCoupled, let selected = values[.selectedVerticalSpeed] {
            let vsBox = CGRect(x: 884, y: 77, width: 72, height: 21)
            fill(context, vsBox, .black.opacity(0.85))
            context.stroke(Path(vsBox), with: .color(cyan), lineWidth: 1)
            text(context, String(format: "%+.0f", selected), at: CGPoint(x: vsBox.midX, y: vsBox.midY), size: 13, color: cyan)
        }

        guard (values[.failStatic] ?? 0) < 6, let rate = values[.verticalSpeed] else {
            if (values[.failStatic] ?? 0) >= 6 {
                flag(context, "VS", at: CGPoint(x: tape.midX, y: tape.midY))
            }
            return
        }
        for thousand in [-2, -1, 1, 2] {
            let y = 199 - Double(thousand) * 45
            line(context, CGPoint(x: 884, y: y), CGPoint(x: 892, y: y), width: 1.5)
            text(context, "\(abs(thousand))", at: CGPoint(x: 904, y: y), size: 14)
        }
        for half in [-1.5, -0.5, 0.5, 1.5] {
            let y = 199 - half * 45
            line(context, CGPoint(x: 884, y: y), CGPoint(x: 889, y: y), width: 1)
        }

        // Magenta VSR (Required Vertical Speed) chevron during VNAV descent!
        if navigator.vnavOn, let vpath = navigator.vertical, vpath.required < -50 {
            let vsrY = 199 - max(-2000, min(2000, vpath.required)) * 0.045
            line(context, CGPoint(x: 885, y: vsrY - 6), CGPoint(x: 896, y: vsrY), width: 3, color: magenta)
            line(context, CGPoint(x: 896, y: vsrY), CGPoint(x: 885, y: vsrY + 6), width: 3, color: magenta)
        }

        // Cyan Selected VS bug
        if Int(values[.vsMode] ?? 0) == 2 || navigator.vnavCoupled, let selected = values[.selectedVerticalSpeed] {
            let bug = 199 - max(-2000, min(2000, selected)) * 0.045
            fill(context, CGRect(x: 884, y: bug - 5, width: 8, height: 10), cyan)
        }

        // Moving white VS pointer with live digits inside (authentic G500 TXi!)
        let y = 199 - max(-2000, min(2000, rate)) * 0.045
        let rounded = Int((rate / 50).rounded()) * 50
        var ptr = Path()
        ptr.move(to: CGPoint(x: 884, y: y))
        ptr.addLine(to: CGPoint(x: 896, y: y - 11))
        ptr.addLine(to: CGPoint(x: 944, y: y - 11))
        ptr.addLine(to: CGPoint(x: 944, y: y + 11))
        ptr.addLine(to: CGPoint(x: 896, y: y + 11))
        ptr.closeSubpath()
        context.fill(ptr, with: .color(.black))
        context.stroke(ptr, with: .color(.white), lineWidth: 1.5)
        if abs(rounded) >= 100 {
            text(context, "\(rounded)", at: CGPoint(x: 920, y: y), size: 12, color: .white)
        }
    }

    // MARK: - Navigation & HSI

    private var sourceColor: Color {
        Int(values[.source] ?? 2) == 2 ? magenta : green
    }

    private var sourceName: String {
        switch Int(values[.source] ?? -1) {
        case 0: return localizerTuned ? "LOC1" : "VOR1"
        case 1: return localizerTuned ? "LOC2" : "VOR2"
        case 2: return "GPS"
        default: return "---"
        }
    }

    private func drawDeviationBar(_ context: GraphicsContext) {
        fill(context, CGRect(x: 468, y: 318, width: 264, height: 28), .black.opacity(0.75))
        text(context, sourceName, at: CGPoint(x: 500, y: 332), size: 15, color: sourceColor)
        let flags = [1: "TO", 2: "FROM"]
        text(context, flags[Int(values[.fromTo] ?? 0)] ?? "", at: CGPoint(x: 700, y: 332),
             size: 15, color: sourceColor)
        for x in [545.0, 572, 628, 655] {
            circle(context, CGPoint(x: x, y: 332), radius: 4)
        }
        if (values[.hasLateral] ?? 0) >= 1, let dots = values[.lateralDots] {
            let x = 600 + max(-2.5, min(2.5, dots)) * 27.5
            triangle(context, CGPoint(x: x, y: 321), CGPoint(x: x + 9, y: 343), CGPoint(x: x - 9, y: 343), sourceColor)
        }
    }

    private func drawHSI(_ context: GraphicsContext) {
        let center = hsiArc ? CGPoint(x: 600, y: 618) : CGPoint(x: 600, y: 536)
        let radius = hsiArc ? 216.0 : 166.0

        // Clip Arc mode cleanly between the left and right softkey columns (zero button overlap!)
        var hsiCtx = context
        if hsiArc {
            hsiCtx.clip(to: Path(CGRect(x: 424, y: 392, width: 352, height: 312)))
        }

        let rose = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                          width: radius * 2, height: radius * 2))
        hsiCtx.fill(rose, with: .color(.black.opacity(0.72)))
        hsiCtx.stroke(rose, with: .color(.white), lineWidth: 2)

        if (values[.hasDistance] ?? 0) >= 1, let distance = values[.distance] {
            let time = values[.minutes].map { minutes -> String in
                let seconds = Int(max(0, min(minutes, 5999)) * 60)
                return String(format: "%02d:%02d", seconds / 60, seconds % 60)
            } ?? "--:--"
            drawStrip(context, String(format: "DIS %.1f NM   ETE ", distance) + time)
        }

        let hdgFailed = (values[.failHeading] ?? 0) >= 6
        guard !hdgFailed, let heading = values[.heading] else {
            flag(context, "HDG FAIL", at: CGPoint(x: 600, y: 536))
            return
        }

        // Optional Garmin HSI Map Overlay (flight plan & traffic inside compass rose!)
        if hsiMap, let ship = navigator.position {
            var mapClip = hsiCtx
            mapClip.clip(to: rose)
            let hsiRange = 15.0
            let proj = Projection(middle: ship, anchor: center, scale: (radius * 0.85) / hsiRange,
                                  rotation: values[.trueHeading] ?? heading)
            let plan = navigator.plan
            if plan.count > 1 {
                for i in 1..<plan.count {
                    var p = Path()
                    p.move(to: proj.screen(plan[i - 1].point))
                    p.addLine(to: proj.screen(plan[i].point))
                    mapClip.stroke(p, with: .color(.white.opacity(0.65)), lineWidth: 1.5)
                }
            }
            if let s = navigator.legStart, let t = navigator.target?.point {
                var p = Path()
                p.move(to: proj.screen(s))
                p.addLine(to: proj.screen(t))
                mapClip.stroke(p, with: .color(magenta), lineWidth: 3)
            }
            for wp in plan {
                let pt = proj.screen(wp.point)
                mapClip.fill(Path(ellipseIn: CGRect(x: pt.x - 3, y: pt.y - 3, width: 6, height: 6)), with: .color(.cyan))
                text(mapClip, wp.ident, at: CGPoint(x: pt.x, y: pt.y - 10), size: 11, color: .cyan)
            }
            for t in traffic.values where ship.distance(to: t.point) <= hsiRange {
                let pt = proj.screen(t.point)
                var d = Path()
                d.addLines([CGPoint(x: pt.x, y: pt.y - 5), CGPoint(x: pt.x + 5, y: pt.y),
                            CGPoint(x: pt.x, y: pt.y + 5), CGPoint(x: pt.x - 5, y: pt.y)])
                d.closeSubpath()
                mapClip.stroke(d, with: .color(.white), lineWidth: 1.5)
            }
        }

        // Rate-of-Turn indicator arc above the compass rose (3°/sec standard rate at ±9° on ring!)
        if let tr = values[.turnRate], !hsiArc {
            let rateR = radius + 9
            // Standard rate ticks at ±9° and ±18°
            for tickDeg in [-18.0, -9, 9, 18] {
                var t = hsiCtx
                t.translateBy(x: center.x, y: center.y)
                t.rotate(by: .degrees(tickDeg))
                line(t, CGPoint(x: 0, y: -radius - 2), CGPoint(x: 0, y: -radius - 13), width: 2, color: .white)
            }
            if abs(tr) > 0.25 {
                let sweep = max(-24.0, min(24.0, tr * 3.0))
                var turnArc = Path()
                turnArc.addArc(center: center, radius: rateR,
                               startAngle: .degrees(-90), endAngle: .degrees(-90 + sweep),
                               clockwise: sweep < 0)
                hsiCtx.stroke(turnArc, with: .color(magenta), lineWidth: 4)
            }
        }

        var card = hsiCtx
        card.translateBy(x: center.x, y: center.y)
        card.rotate(by: .degrees(-heading))
        for mark in stride(from: 0, to: 360, by: 5) {
            var tick = card
            tick.rotate(by: .degrees(Double(mark)))
            line(tick, CGPoint(x: 0, y: -radius), CGPoint(x: 0, y: -radius + (mark % 10 == 0 ? 14 : 7)), width: 2)
            if mark % 30 == 0 {
                let cardinal = [0: "N", 90: "E", 180: "S", 270: "W"][mark]
                text(tick, cardinal ?? "\(mark / 10)", at: CGPoint(x: 0, y: -radius + 29), size: 19)
            }
        }

        // Ground Track Bug (magenta diamond on compass ring — key Garmin WCA cue!)
        if (values[.groundSpeed] ?? 0) > 5, let track = values[.groundTrack] {
            var trk = card
            trk.rotate(by: .degrees(track))
            var diamond = Path()
            diamond.addLines([CGPoint(x: 0, y: -radius + 2), CGPoint(x: 6, y: -radius + 9),
                              CGPoint(x: 0, y: -radius + 16), CGPoint(x: -6, y: -radius + 9)])
            diamond.closeSubpath()
            trk.fill(diamond, with: .color(magenta))
        }

        // Heading Bug (cyan notched block)
        if let bug = values[.headingBug] {
            var marker = card
            marker.rotate(by: .degrees(bug))
            fill(marker, CGRect(x: -15, y: -radius - 3, width: 11, height: 12), cyan)
            fill(marker, CGRect(x: 4, y: -radius - 3, width: 11, height: 12), cyan)
        }

        // Cyan Preview (Ghost) Localizer CDI Needle while in GPS mode on an ILS/LOC approach!
        if Int(values[.source] ?? 2) == 2,
           let loc = navigator.loadedLocalizer,
           values[.nav1Active] == Double(loc.frequency),
           (values[.nav1Received] ?? 0) >= 1,
           let locCourse = loc.course ?? values[.nav1Obs] {
            var ghost = card
            ghost.rotate(by: .degrees(locCourse))
            let tail = radius * 0.74
            let inner = radius * 0.40
            line(ghost, CGPoint(x: 0, y: -tail), CGPoint(x: 0, y: -inner), width: 3, color: cyan.opacity(0.85))
            line(ghost, CGPoint(x: 0, y: inner), CGPoint(x: 0, y: tail), width: 3, color: cyan.opacity(0.85))
            var head = Path()
            head.addLines([CGPoint(x: 0, y: -tail - 16), CGPoint(x: -10, y: -tail + 4), CGPoint(x: 10, y: -tail + 4)])
            head.closeSubpath()
            ghost.stroke(head, with: .color(cyan), lineWidth: 2)
            if let navDots = values[.nav1Hdef] {
                let gx = max(-2.5, min(2.5, navDots)) * 28
                line(ghost, CGPoint(x: gx, y: -inner + 6), CGPoint(x: gx, y: inner - 6), width: 3, color: cyan)
            }
        }

        // Active Primary CDI Course Needle + TO/FROM triangle inside HSI rose!
        let displayedCourse = (Int(values[.source] ?? 2) == 2 && navigator.obsCourse == nil)
            ? (navigator.guidance?.course ?? values[.course])
            : (Int(values[.source] ?? 2) == 2 ? (navigator.obsCourse ?? values[.course]) : values[.course])
        if let course = displayedCourse {
            var needle = card
            needle.rotate(by: .degrees(course))
            let outerLen = radius * 0.75
            let innerLen = radius * 0.40
            line(needle, CGPoint(x: 0, y: -outerLen), CGPoint(x: 0, y: -innerLen), width: 6, color: sourceColor)
            line(needle, CGPoint(x: 0, y: innerLen), CGPoint(x: 0, y: outerLen), width: 6, color: sourceColor)
            triangle(needle, CGPoint(x: 0, y: -outerLen - 22),
                     CGPoint(x: -14, y: -outerLen + 6), CGPoint(x: 14, y: -outerLen + 6), sourceColor)
            for x in [-56.0, -28, 28, 56] {
                circle(needle, CGPoint(x: x, y: 0), radius: 4)
            }
            // Authentic Garmin TO/FROM pointer triangle inside the compass rose!
            let fromToVal = Int(values[.fromTo] ?? 0)
            if fromToVal == 1 {
                triangle(needle, CGPoint(x: 0, y: -innerLen + 10),
                         CGPoint(x: -11, y: -innerLen + 28), CGPoint(x: 11, y: -innerLen + 28), sourceColor)
            } else if fromToVal == 2 {
                triangle(needle, CGPoint(x: 0, y: innerLen - 10),
                         CGPoint(x: -11, y: innerLen - 28), CGPoint(x: 11, y: innerLen - 28), sourceColor)
            }
            if (values[.hasLateral] ?? 0) >= 1, let dots = values[.lateralDots] {
                let x = max(-2.5, min(2.5, dots)) * 28
                line(needle, CGPoint(x: x, y: -innerLen + 6), CGPoint(x: x, y: innerLen - 6), width: 6, color: sourceColor)
            }
        }

        // Bearing Pointer 1 (single-line cyan)
        let pointers: [Bearing: (DataRef, DataRef?)] = [.nav1: (.nav1Bearing, .nav1Received),
                                                        .nav2: (.nav2Bearing, .nav2Received),
                                                        .gps: (.gpsBearing, nil)]
        if let (ref, received) = pointers[bearing], let toStation = values[ref],
           received.map({ (values[$0] ?? 0) >= 1 }) ?? true {
            var pointer = card
            pointer.rotate(by: .degrees(toStation))
            line(pointer, CGPoint(x: 0, y: -radius * 0.86), CGPoint(x: 0, y: -radius * 0.60), width: 3, color: cyan)
            line(pointer, CGPoint(x: 0, y: radius * 0.60), CGPoint(x: 0, y: radius * 0.86), width: 3, color: cyan)
            triangle(pointer, CGPoint(x: 0, y: -radius * 0.89),
                     CGPoint(x: -9, y: -radius * 0.78), CGPoint(x: 9, y: -radius * 0.78), cyan)
        }

        // Bearing Pointer 2 (hollow double-line cyan)
        if let (ref, received) = pointers[bearing2], let toStation = values[ref],
           received.map({ (values[$0] ?? 0) >= 1 }) ?? true {
            var pointer = card
            pointer.rotate(by: .degrees(toStation))
            for x in [-4.0, 4] {
                line(pointer, CGPoint(x: x, y: -radius * 0.82), CGPoint(x: x, y: -radius * 0.60), width: 2, color: cyan)
                line(pointer, CGPoint(x: x, y: radius * 0.60), CGPoint(x: x, y: radius * 0.86), width: 2, color: cyan)
            }
            triangle(pointer, CGPoint(x: 0, y: -radius * 0.89),
                     CGPoint(x: -10, y: -radius * 0.79), CGPoint(x: 10, y: -radius * 0.79), cyan)
        }

        // HSI internal annunciations (phase, OBS/SUSP, BC)
        if Int(values[.source] ?? 2) == 2 {
            if let phase = navigator.guidance?.phase {
                text(hsiCtx, phase, at: CGPoint(x: 536, y: center.y - 36), size: 16, color: magenta)
            }
            if navigator.obsCourse != nil {
                text(hsiCtx, "OBS", at: CGPoint(x: 664, y: center.y - 36), size: 15, color: .white)
            } else if navigator.suspended {
                text(hsiCtx, "SUSP", at: CGPoint(x: 664, y: center.y - 36), size: 15, color: .white)
            }
        } else if Int(values[.backCourseMode] ?? 0) == 2 {
            text(hsiCtx, "BC", at: CGPoint(x: 664, y: center.y - 36), size: 16, color: green)
        }

        // Own aircraft symbol
        line(hsiCtx, CGPoint(x: center.x, y: center.y - 22), CGPoint(x: center.x, y: center.y + 24), width: 4)
        line(hsiCtx, CGPoint(x: center.x - 20, y: center.y - 6), CGPoint(x: center.x + 20, y: center.y - 6), width: 4)
        line(hsiCtx, CGPoint(x: center.x - 10, y: center.y + 20), CGPoint(x: center.x + 10, y: center.y + 20), width: 4)

        // Top heading box, HDG bug box, CRS box
        let headingBox = CGRect(x: 558, y: 350, width: 84, height: 30)
        fill(context, headingBox, .black)
        context.stroke(Path(headingBox), with: .color(.white), lineWidth: 1)
        text(context, degrees(heading), at: CGPoint(x: 600, y: 365), size: 22)
        box(context, label: "HDG", value: values[.headingBug].map(degrees) ?? "---",
            in: CGRect(x: 460, y: 352, width: 70, height: 44), color: cyan)
        box(context, label: "CRS", value: displayedCourse.map(degrees) ?? "---",
            in: CGRect(x: 720, y: 352, width: 70, height: 44), color: sourceColor)

        // Bearing Pointer 1 & 2 info boxes (shift cleanly if Reversionary EIS strip is visible)
        let brgX: Double = reversionary ? 128 : 16
        let brgW: Double = reversionary ? 76 : 184
        drawBearingInfo(context, pointer: bearing, title: "BRG1", rect: CGRect(x: brgX, y: 556, width: brgW, height: 52))
        drawBearingInfo(context, pointer: bearing2, title: "BRG2", rect: CGRect(x: brgX, y: 616, width: brgW, height: 52))
    }

    private func drawBearingInfo(_ context: GraphicsContext, pointer: Bearing, title: String, rect: CGRect) {
        guard pointer != .off else { return }
        fill(context, rect, .black.opacity(0.85))
        context.stroke(Path(rect), with: .color(cyan.opacity(0.75)), lineWidth: 1)
        let src: String
        let detail: String
        switch pointer {
        case .off: return
        case .nav1:
            src = "NAV1"
            let dme = (values[.nav1HasDme] ?? 0) >= 1 ? values[.nav1DmeDist].map { String(format: "%.1f NM", $0) } : nil
            let freqInt = values[.nav1Active].map { Int($0.rounded()) }
            let ident = freqInt.flatMap { navigator.database.navaidIdent(frequency: $0, near: navigator.position) }
            let freqStr = values[.nav1Active].map { String(format: "%.2f", $0 / 100) } ?? "---"
            detail = [ident, dme ?? freqStr].compactMap { $0 }.joined(separator: " ")
        case .nav2:
            src = "NAV2"
            let dme = (values[.nav2HasDme] ?? 0) >= 1 ? values[.nav2DmeDist].map { String(format: "%.1f NM", $0) } : nil
            let freqInt = values[.nav2Active].map { Int($0.rounded()) }
            let ident = freqInt.flatMap { navigator.database.navaidIdent(frequency: $0, near: navigator.position) }
            let freqStr = values[.nav2Active].map { String(format: "%.2f", $0 / 100) } ?? "---"
            detail = [ident, dme ?? freqStr].compactMap { $0 }.joined(separator: " ")
        case .gps:
            src = "GPS"
            if let g = navigator.guidance {
                detail = "\(g.to.ident)  " + String(format: "%.1f NM", g.distance)
            } else {
                detail = "---"
            }
        }
        text(context, "\(title) \(src)", at: CGPoint(x: rect.midX, y: rect.minY + 15), size: 12, color: cyan)
        text(context, detail, at: CGPoint(x: rect.midX, y: rect.maxY - 15), size: rect.width < 100 ? 11 : 14, color: .white)
    }

    private func drawStrip(_ context: GraphicsContext, _ string: String) {
        fill(context, CGRect(x: 760, y: 676, width: 270, height: 26), .black.opacity(0.9))
        text(context, string, at: CGPoint(x: 895, y: 689), size: 14, color: sourceColor)
    }

    private func drawKnobs(_ context: GraphicsContext) {
        fill(context, CGRect(x: 0, y: 708, width: 1180, height: 112), Color(white: 0.09))
        let knobs = [(Self.leftKnob, ["HDG", "CRS"], leftSetsCourse ? 1 : 0),
                     (Self.rightKnob, ["BARO", "ALT", "MIN"], rightMode.rawValue)]
        for (center, names, active) in knobs {
            for (radius, color) in [(42.0, Color(white: 0.18)), (22, Color(white: 0.07))] {
                let shape = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                   width: radius * 2, height: radius * 2))
                context.fill(shape, with: .color(color))
                context.stroke(shape, with: .color(.gray), lineWidth: 2)
            }
            for (index, name) in names.enumerated() {
                text(context, name, at: CGPoint(x: center.x + (Double(index) - Double(names.count - 1) / 2) * 46, y: 810),
                     size: 13, color: index == active ? cyan : .gray)
            }
        }

        // Clickable Outer/Inner & Sync step buttons beside knobs (makes Mac mouse & iPad tap effortless)
        func bezelBtn(_ rect: CGRect, _ label: String, color: Color = .white) {
            fill(context, rect, Color(white: 0.17))
            context.stroke(Path(rect), with: .color(Color(white: 0.35)), lineWidth: 1)
            text(context, label, at: CGPoint(x: rect.midX, y: rect.midY), size: 13, color: color)
        }
        bezelBtn(Self.leftOuterMinus, "−10")
        bezelBtn(Self.leftOuterPlus, "+10")
        bezelBtn(Self.leftInnerMinus, "−1")
        bezelBtn(Self.leftInnerPlus, "+1")
        bezelBtn(Self.leftSyncBtn, leftSetsCourse ? "CTR CRS" : "SYNC", color: cyan)

        let rCoarse = rightMode == .altitude ? "1K" : rightMode == .baro ? ".10" : "100"
        let rFine = rightMode == .altitude ? "100" : rightMode == .baro ? ".01" : "10"
        bezelBtn(Self.rightOuterMinus, "−\(rCoarse)")
        bezelBtn(Self.rightOuterPlus, "+\(rCoarse)")
        bezelBtn(Self.rightInnerMinus, "−\(rFine)")
        bezelBtn(Self.rightInnerPlus, "+\(rFine)")
        let rSyncLabel = rightMode == .baro ? "STD" : rightMode == .altitude ? "SYNC" : "CLR"
        bezelBtn(Self.rightSyncBtn, rSyncLabel, color: cyan)

        // Center G500 TXi logo on bezel
        text(context, "GARMIN  G500 TXi", at: CGPoint(x: 590, y: 760), size: 16, color: Color(white: 0.55))
    }

    private func drawSideButtons(_ context: GraphicsContext) {
        func button(_ rect: CGRect, _ title: String, _ value: String, highlight: Color = .white) {
            fill(context, rect, .black.opacity(0.85))
            context.stroke(Path(rect), with: .color(.gray), lineWidth: 1)
            text(context, title, at: CGPoint(x: rect.midX, y: rect.minY + 14), size: 12, color: .gray)
            text(context, value, at: CGPoint(x: rect.midX, y: rect.maxY - 15), size: 15, color: highlight)
        }
        let seconds = Int(timerStart.map { Date().timeIntervalSince($0) } ?? timerElapsed)
        button(Self.timerArea, "Timer", String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60))
        button(Self.bearingArea, "BRG 1", ["Off", "NAV1", "NAV2", "GPS"][bearing.rawValue],
               highlight: bearing == .off ? .white : cyan)
        button(Self.bearing2Area, "BRG 2", ["Off", "NAV1", "NAV2", "GPS"][bearing2.rawValue],
               highlight: bearing2 == .off ? .white : cyan)
        button(Self.hsiModeArea, "HSI", hsiArc ? "ARC" : hsiMap ? "MAP" : "360°", highlight: cyan)
        button(Self.standardArea, "Baro", "STD")
        button(Self.cdiArea, "CDI", sourceName, highlight: sourceColor)
        button(Self.obsArea, navigator.suspended ? "SUSP" : "OBS",
               navigator.suspended ? "UNSUSP" : (navigator.obsCourse != nil ? "ON" : "OFF"),
               highlight: navigator.obsCourse != nil || navigator.suspended ? green : .white)
        button(Self.menuArea, "PFD", "MENU", highlight: showMenu ? cyan : .white)
    }

    /// Barometric or Radio minimums: cyan, then white within 100 ft, then yellow at or below.
    private func drawMinimums(_ context: GraphicsContext) {
        guard minimums > 0, let altitude = values[.altitude] else {
            let rect = CGRect(x: 920, y: 306, width: 112, height: 32)
            fill(context, rect, .black.opacity(0.65))
            context.stroke(Path(rect), with: .color(Color(white: 0.35)), lineWidth: 1)
            text(context, "MIN OFF", at: CGPoint(x: rect.midX, y: rect.midY), size: 14, color: .gray)
            return
        }
        let refAlt = minimumsRA ? (values[.radioAltitude] ?? altitude) : altitude
        let above = refAlt - Double(minimums)
        let color: Color = above <= 0 ? .yellow : (above <= 100 ? .white : cyan)
        if !minimumsRA {
            let y = max(86, min(304, 199 + above * 0.39))
            fill(context, CGRect(x: 776, y: y - 3, width: 16, height: 6), color)
        }
        let rect = CGRect(x: 916, y: 306, width: 120, height: 32)
        fill(context, rect, .black.opacity(0.85))
        context.stroke(Path(rect), with: .color(color), lineWidth: 1)
        text(context, "\(minimumsRA ? "RA" : "BARO") \(minimums)", at: CGPoint(x: rect.midX, y: rect.midY), size: 15, color: color)
        if above <= 0 {
            fill(context, CGRect(x: 525, y: 86, width: 150, height: 30), .yellow)
            text(context, "MINIMUMS", at: CGPoint(x: 600, y: 101), size: 22, color: .black)
        }
    }

    private func drawMarkers(_ context: GraphicsContext) {
        let markers: [(DataRef, String, Color)] = [(.outerMarker, "O", cyan), (.middleMarker, "M", .yellow),
                                                   (.innerMarker, "I", .white)]
        for (ref, letter, color) in markers where (values[ref] ?? 0) >= 1 {
            fill(context, CGRect(x: 726, y: 58, width: 34, height: 32), color)
            text(context, letter, at: CGPoint(x: 743, y: 74), size: 22, color: .black)
        }
    }

    // MARK: - Reversionary EIS Strip (G500 TXi single-screen emergency backup)

    private var reversionaryStrip: some View {
        HStack {
            VStack(spacing: 6) {
                Text("EIS REV").font(.caption2.bold()).foregroundStyle(.yellow)
                GaugeBar(name: "RPM", value: isLive ? values[.rpm] : nil, range: 0...2700, limit: 2710)
                GaugeBar(name: "MAN", value: isLive ? values[.manifold] : nil, format: "%.1f", range: 10...31)
                GaugeBar(name: "GPH", value: isLive ? EngineComputer.gph(values) : nil, format: "%.1f", range: 0...30)
                GaugeBar(name: "OIL °F", value: isLive ? EngineComputer.oilTempF(values) : nil, range: 0...250, limit: 240)
                GaugeBar(name: "OIL PSI", value: isLive ? values[.oilPressure] : nil, range: 0...100)
                GaugeBar(name: "CHT", value: isLive ? EngineComputer.cht(values).compactMap { $0 }.max() : nil,
                         range: 0...500, caution: 420, limit: 460)
                GaugeBar(name: "FUEL L", value: isLive ? values[.fuelLeft].map { $0 / 2.72 } : nil, format: "%.1f", range: 0...40.5)
                GaugeBar(name: "FUEL R", value: isLive ? values[.fuelRight].map { $0 / 2.72 } : nil, format: "%.1f", range: 0...40.5)
                GaugeBar(name: "VOLTS", value: isLive ? values[.volts] : nil, format: "%.1f", range: 0...32, limit: 30)
            }
            .padding(8)
            .frame(width: 120)
            .background(Color.black.opacity(0.9))
            .overlay(Rectangle().stroke(Color.gray, lineWidth: 1))
            Spacer()
        }
        .padding(.vertical, 60)
    }

    // MARK: - G500 TXi Direct-Touch Keypad & PFD Menu

    private func keypadOverlay(_ kind: KeypadKind) -> some View {
        let title: String
        switch kind {
        case .hdg: title = "Selected Heading"
        case .crs: title = "Selected Course / OBS"
        case .alt: title = "Selected Altitude (ft)"
        case .baro: title = baroHpa ? "Baro Setting (hPa)" : "Baro Setting (inHg)"
        case .min: title = minimumsRA ? "RA Minimums (ft)" : "BARO Minimums (ft)"
        }
        return ZStack {
            Color.black.opacity(0.55).ignoresSafeArea().onTapGesture { keypad = nil }
            ScrollView {
                VStack(spacing: 8) {
                    Text(title).font(.headline).foregroundStyle(.white)
                    if kind == .crs && Int(values[.source] ?? 2) == 2 && navigator.obsCourse == nil {
                        Text("GPS auto-slews DTK · Enable OBS to set manual course")
                            .font(.caption).foregroundStyle(.yellow).multilineTextAlignment(.center)
                    }
                    Text(keypadText.isEmpty ? "____" : keypadText)
                        .font(.title.bold().monospacedDigit()).foregroundStyle(cyan)
                    ForEach(["123", "456", "789", ".0⌫"], id: \.self) { row in
                        HStack(spacing: 6) {
                            ForEach(row.map { String($0) }, id: \.self) { ch in
                                Button {
                                    if ch == "⌫" {
                                        if !keypadText.isEmpty { keypadText.removeLast() }
                                    } else if ch == "." {
                                        if kind == .baro && !baroHpa && !keypadText.contains(".") { keypadText += "." }
                                    } else if keypadText.count < 6 {
                                        keypadText += ch
                                    }
                                } label: {
                                    Text(ch).font(.title3.bold())
                                        .frame(maxWidth: .infinity, minHeight: 38)
                                        .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    HStack(spacing: 6) {
                        if kind == .hdg {
                            padAction("Sync HDG") {
                                if let h = values[.heading] { set(.headingBug, h.rounded()) }
                                keypad = nil
                            }
                        } else if kind == .crs {
                            padAction("Center CDI") {
                                centerCourseToStation()
                                keypad = nil
                            }
                        } else if kind == .alt {
                            padAction("Sync ALT") {
                                if let a = values[.altitude] { set(.selectedAltitude, (a / 100).rounded() * 100) }
                                keypad = nil
                            }
                        } else if kind == .baro {
                            padAction("STD 29.92") {
                                set(.baro, 29.92)
                                keypad = nil
                            }
                        } else if kind == .min {
                            padAction(minimumsRA ? "Switch BARO" : "Switch RA") { minimumsRA.toggle() }
                            padAction("MIN Off") { minimums = 0; keypad = nil }
                        }
                    }
                    HStack(spacing: 6) {
                        padAction("Cancel") { keypad = nil }
                        padAction("Enter", accent: cyan) { commitKeypad(kind) }
                    }
                }
                .padding(14)
            }
            .frame(maxWidth: 310, maxHeight: 380)
            .foregroundStyle(.white)
            .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(cyan.opacity(0.6), lineWidth: 1.5))
        }
    }

    private func padAction(_ title: String, accent: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.headline).foregroundStyle(accent)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    private func commitKeypad(_ kind: KeypadKind) {
        defer { keypad = nil }
        guard let val = Double(keypadText) else { return }
        switch kind {
        case .hdg: set(.headingBug, wrapped(val))
        case .crs:
            let w = wrapped(val)
            if Int(values[.source] ?? 2) == 2 {
                if navigator.obsCourse == nil { navigator.toggleOBS() }
                navigator.setOBSCourse(w)
            }
            set(.course, w)
        case .alt: set(.selectedAltitude, max(0, min(50000, val)))
        case .baro:
            if baroHpa {
                let inHg = val / 33.8639
                if inHg >= 27.5 && inHg <= 31.5 { set(.baro, inHg) }
            } else {
                let normalizedBaro = val > 100 ? val / 100.0 : val
                if normalizedBaro >= 27.5 && normalizedBaro <= 31.5 { set(.baro, normalizedBaro) }
            }
        case .min: minimums = max(0, Int(val))
        }
    }

    private var pfdMenuOverlay: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea().onTapGesture { showMenu = false }
            HStack {
                Spacer()
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("G500 TXi PFD Menu").font(.headline).foregroundStyle(cyan)
                            Spacer()
                            Button("Done") { showMenu = false }.foregroundStyle(.white)
                        }
                        menuToggle("HSI Mode: \(hsiArc ? "120° Arc" : "360° Rose")", lit: hsiArc) { hsiArc.toggle() }
                        menuToggle("HSI Map Overlay", lit: hsiMap) { hsiMap.toggle() }
                        menuToggle("PFD Inset Mini-Map", lit: insetMap) { insetMap.toggle() }
                        menuToggle("Cockpit Audio & Voice", lit: audio.enabled) { audio.enabled.toggle() }
                        menuToggle("Bank Pointer: \(skyPointer ? "Sky (Garmin)" : "Ground")", lit: skyPointer) { skyPointer.toggle() }
                        menuToggle("Flight Director: \(twoCueFD ? "2-Cue Cross" : "1-Cue V-Bar")", lit: twoCueFD) { twoCueFD.toggle() }
                        menuToggle("Baro Units: \(baroHpa ? "hPa" : "inHg")", lit: baroHpa) { baroHpa.toggle() }
                        menuToggle("Wind: \(windStyle == 1 ? "Arrow/Spd" : windStyle == 2 ? "Head/Xwind" : "Off")", lit: windStyle != 3) {
                            windStyle = windStyle % 3 + 1
                        }
                        menuToggle("Reversionary EIS Strip", lit: reversionary) { reversionary.toggle() }
                        Divider()
                        Text("Synthetic Vision (SVT)").font(.subheadline).foregroundStyle(cyan)
                        menuToggle("SVT Terrain", lit: svtEnabled) { svtEnabled.toggle() }
                        if svtEnabled {
                            menuToggle("Pathways (HITS)", lit: svtPathways) { svtPathways.toggle() }
                            menuToggle("3D Runways & Ext CL", lit: svtRunways) { svtRunways.toggle() }
                            menuToggle("Airport Signposts", lit: svtSigns) { svtSigns.toggle() }
                            menuToggle("3D Traffic Targets", lit: svtTraffic) { svtTraffic.toggle() }
                            menuToggle("TAWS Terrain Shading", lit: svtTaws) { svtTaws.toggle() }
                            menuToggle("Flight Path Marker", lit: svtFpm) { svtFpm.toggle() }
                            menuToggle("Horizon Heading", lit: svtHorizonHdg) { svtHorizonHdg.toggle() }
                        }
                        Divider()
                        Text("SR22 G1 V-Speed Bugs (kt)").font(.subheadline).foregroundStyle(.gray)
                        vspeedRow("Vr", $vr)
                        vspeedRow("Vx", $vx)
                        vspeedRow("Vy", $vy)
                        vspeedRow("Vg", $vg)
                        vspeedRow("Vref", $vref)
                        Divider()
                        Text("Display Backlight: \(Int(brightness * 100))%").font(.subheadline).foregroundStyle(.gray)
                        Slider(value: $brightness, in: 0.25...1.0)
                    }
                    .padding(14)
                }
                .frame(width: 300)
                .background(Color(white: 0.11))
                .overlay(Rectangle().stroke(Color.gray.opacity(0.5), lineWidth: 1))
            }
        }
        .foregroundStyle(.white)
    }

    private func menuToggle(_ title: String, lit: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).font(.subheadline.bold())
                Spacer()
                Capsule().fill(lit ? green : Color(white: 0.3)).frame(width: 24, height: 6)
            }
            .padding(10)
            .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    private func vspeedRow(_ name: String, _ binding: Binding<Int>) -> some View {
        HStack {
            Text(name).font(.subheadline).frame(width: 46, alignment: .leading)
            Button("−") { binding.wrappedValue = max(0, binding.wrappedValue - 1) }
                .frame(width: 36, height: 30).background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 6))
            Text("\(binding.wrappedValue)").monospacedDigit().foregroundStyle(cyan).frame(maxWidth: .infinity)
            Button("+") { binding.wrappedValue = min(220, binding.wrappedValue + 1) }
                .frame(width: 36, height: 30).background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Helpers

    private func wrapped(_ degrees: Double) -> Double {
        (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
    }

    private func degrees(_ value: Double) -> String {
        let whole = Int(wrapped(value).rounded()) % 360
        return String(format: "%03d°", whole == 0 ? 360 : whole)
    }

    private func whole(_ value: Double?) -> String {
        value.map { "\(Int($0.rounded()))" } ?? "---"
    }

    private func box(_ context: GraphicsContext, label: String, value: String,
                     in rect: CGRect, color: Color) {
        fill(context, rect, .black)
        context.stroke(Path(rect), with: .color(color), lineWidth: 1)
        text(context, label, at: CGPoint(x: rect.midX, y: rect.minY + 12), size: 13, color: color)
        text(context, value, at: CGPoint(x: rect.midX, y: rect.maxY - 13), size: 17, color: color)
    }

    private func readout(_ context: GraphicsContext, _ string: String, tip: CGPoint, width: Double,
                         pointsRight: Bool, background: Color) {
        let step: Double = pointsRight ? -1 : 1
        var path = Path()
        path.move(to: tip)
        path.addLine(to: CGPoint(x: tip.x + step * 16, y: tip.y - 20))
        path.addLine(to: CGPoint(x: tip.x + step * width, y: tip.y - 20))
        path.addLine(to: CGPoint(x: tip.x + step * width, y: tip.y + 20))
        path.addLine(to: CGPoint(x: tip.x + step * 16, y: tip.y + 20))
        path.closeSubpath()
        context.fill(path, with: .color(background))
        context.stroke(path, with: .color(.white), lineWidth: 2)
        text(context, string, at: CGPoint(x: tip.x + step * (width + 16) / 2, y: tip.y), size: 26)
    }

    private func flag(_ context: GraphicsContext, _ string: String, at point: CGPoint) {
        let resolved = context.resolve(Text(string).font(.system(size: 24, weight: .bold))
            .foregroundColor(.white))
        let measured = resolved.measure(in: Self.size)
        fill(context, CGRect(x: point.x - measured.width / 2 - 8, y: point.y - measured.height / 2 - 4,
                             width: measured.width + 16, height: measured.height + 8), .red)
        context.draw(resolved, at: point)
    }

    private func fill(_ context: GraphicsContext, _ rect: CGRect, _ color: Color) {
        context.fill(Path(rect), with: .color(color))
    }

    private func circle(_ context: GraphicsContext, _ center: CGPoint, radius: Double) {
        context.stroke(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                              width: radius * 2, height: radius * 2)),
                       with: .color(.white), lineWidth: 2)
    }

    private func triangle(_ context: GraphicsContext, _ a: CGPoint, _ b: CGPoint, _ c: CGPoint,
                          _ color: Color) {
        var path = Path()
        path.move(to: a)
        path.addLine(to: b)
        path.addLine(to: c)
        path.closeSubpath()
        context.fill(path, with: .color(color))
    }

    private func line(_ context: GraphicsContext, _ from: CGPoint, _ to: CGPoint,
                      width: Double, color: Color = .white) {
        var path = Path()
        path.move(to: from)
        path.addLine(to: to)
        context.stroke(path, with: .color(color), lineWidth: width)
    }

    private func text(_ context: GraphicsContext, _ string: String, at point: CGPoint,
                      size: Double, color: Color = .white) {
        context.draw(Text(string).font(.system(size: size, weight: .semibold, design: .monospaced))
            .foregroundColor(color), at: point)
    }
}
