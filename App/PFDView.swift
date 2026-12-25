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
    var gfc: GFC500Status = GFC500Status()
    var toggleESP: (() -> Void)? = nil
    let values: [DataRef: Double]
    let isLive: Bool
    var traffic: [Int: Target] = [:]
    let set: (DataRef, Double) -> Void

    // SR22 G1 POH V-speed defaults (editable in PFD Menu and Settings)
    @AppStorage("vr") var vr = 70
    @AppStorage("vx") var vx = 78
    @AppStorage("vy") var vy = 101
    @AppStorage("vg") var vg = 88
    @AppStorage("vref") var vref = 80
    @AppStorage("minimums") var minimums = 0
    @AppStorage("minimumsRA") var minimumsRA = false
    @AppStorage("pfdSkyPointer") var skyPointer = true
    @AppStorage("pfdTwoCueFD") var twoCueFD = false
    @AppStorage("pfdHsiArc") var hsiArc = false
    @AppStorage("pfdHsiMap") var hsiMap = false
    @AppStorage("pfdBaroHpa") var baroHpa = false
    @AppStorage("pfdBaroPreset") var baroPreset = 29.92
    @AppStorage("pfdWindStyle") var windStyle = 1 // 1: arrow+spd+dir, 2: head/xwind, 3: off
    @AppStorage("pfdTempMode") var tempMode = 0   // 0: OAT, 1: ISA, 2: DALT
    @AppStorage("pfdShowUTC") var showUTC = false
    @AppStorage("pfdHsiRange") var hsiRange = 15.0
    @AppStorage("pfdReversionary") var reversionary = false
    @AppStorage("displayBrightness") var brightness = 1.0
    @AppStorage("pfdSvtEnabled") var svtEnabled = true
    @AppStorage("pfdSvtTaws") var svtTaws = true
    @AppStorage("pfdSvtRunways") var svtRunways = true
    @AppStorage("pfdSvtSigns") var svtSigns = true
    @AppStorage("pfdSvtPathways") var svtPathways = true
    @AppStorage("pfdSvtFpm") var svtFpm = true
    @AppStorage("pfdSvtHorizonHdg") var svtHorizonHdg = true
    @AppStorage("pfdSvtTraffic") var svtTraffic = true
    @AppStorage("pfdSvt60Fps") var svt60Fps = false
    @AppStorage("pfdInsetMap") var insetMap = false

    @ObservedObject var terrain = TerrainStore.shared
    @ObservedObject var audio = CockpitAudio.shared
    @ObservedObject var glide = SmartGlide.shared
    @State var runways = RunwayDatabase.empty

    @State private var leftSetsCourse = false
    @State private var rightMode = RightKnob.baro
    @State private var bearing = Bearing.off
    @State private var bearing2 = Bearing.off
    @State private var timerStart: Date?
    @State private var timerElapsed: TimeInterval = 0
    @State private var turned = 0
    @State private var dragOuter = false

    // Direct-touch keypad & PFD Menu overlays
    enum KeypadKind: Equatable { case hdg, crs, alt, baro, min }
    @State var keypad: KeypadKind?
    @State var keypadText = ""
    @State var showMenu = false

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

    static let size = CGSize(width: 1180, height: 820)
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
    private static let tempBoxArea = CGRect(x: 322, y: 358, width: 100, height: 30)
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
        let pos = GeoPoint(lat: lat, lon: lon)
        var altM = values[.elevation] ?? ((values[.altitude] ?? 0) * 0.3048)
        // Enforce realistic seated cockpit eye height (~8 ft / 2.4 m) above ground & nearby runway pavement
        // even when offline without cached DEM tiles, so 3D runways never float above pilot eye level!
        let minEyeOffsetM = 2.4
        if let raFt = values[.radioAltitude], raFt < 20.0 {
            altM += max(0, minEyeOffsetM - raFt * 0.3048)
        }
        if let nearRwy = runways.nearby(pos, radiusNM: 2.0).first {
            let rwyEyeM = nearRwy.elevationFt * 0.3048 + minEyeOffsetM
            if altM < rwyEyeM { altM = rwyEyeM }
        }
        if let groundM = terrain.elevationMeters(lat: lat, lon: lon) {
            let minEyeM = Double(groundM) + 2.6
            if altM < minEyeM { altM = minEyeM }
        }
        return SVTCamera(position: pos,
                         altitudeMeters: altM,
                         trueHeading: trueHdg,
                         pitch: pitch,
                         roll: roll)
    }

    var svtAGLFeet: Double {
        if let ra = values[.radioAltitude] { return ra }
        let altM = values[.elevation] ?? ((values[.altitude] ?? 0) * 0.3048)
        if let lat = values[.latitude], let lon = values[.longitude],
           let groundM = terrain.elevationMeters(lat: lat, lon: lon) {
            return max(0, (altM - Double(groundM)) * 3.28084)
        }
        return 500
    }

    var body: some View {
        ZStack {
            Color.black
            GeometryReader { geometry in
                pfdViewport(size: geometry.size)
            }
            if reversionary { reversionaryStrip }
            if showMenu { pfdMenuOverlay }
            if let activePad = keypad { keypadOverlay(activePad) }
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

    private func pfdViewport(size: CGSize) -> some View {
        let scale = min(size.width / Self.size.width, size.height / Self.size.height)
        let origin = CGPoint(x: (size.width - Self.size.width * scale) / 2,
                             y: (size.height - Self.size.height * scale) / 2)
        return ZStack(alignment: .topLeading) {
            if let cam = svtCamera {
                SVTMetalView(camera: cam, tawsEnabled: svtTaws, aglFeet: svtAGLFeet,
                             terrainRevision: terrain.revision,
                             preferredFPS: svt60Fps ? 60 : 30)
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
        .defersSystemGestures(on: .bottom)
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { drag in
                let start = canvasPoint(drag.startLocation, origin, scale)
                if turned == 0 {
                    let dLeft = hypot(start.x - Self.leftKnob.x, start.y - Self.leftKnob.y)
                    let dRight = hypot(start.x - Self.rightKnob.x, start.y - Self.rightKnob.y)
                    dragOuter = (dLeft > 24 && dLeft < 64) || (dRight > 24 && dRight < 64)
                }
                turn(start: start, travel: drag.translation.height / scale, outer: dragOuter)
            }
            .onEnded { drag in
                if turned == 0 && abs(drag.translation.height / scale) < 8 {
                    tap(canvasPoint(drag.startLocation, origin, scale), scale: scale)
                }
                turned = 0
            })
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

    /// Active minimums adjusted for Cold Temperature Compensation when enabled on BARO minimums.
    var effectiveMinimums: Int {
        guard minimums > 0 else { return 0 }
        if !minimumsRA && navigator.tempCompEnabled && (navigator.destTempC ?? 15) < 0 {
            return Int(navigator.compensatedAltitude(Double(minimums),
                                                     fieldElevation: navigator.destinationElevationFt).rounded())
        }
        return minimums
    }

    var isMinimumsTempComped: Bool {
        minimums > 0 && !minimumsRA && navigator.tempCompEnabled && (navigator.destTempC ?? 15) < 0
    }

    /// G500 TXi Extreme Attitude Declutter threshold (Pilot's Guide §2.4 p. 2-14):
    /// pitch > +30° or < -20°, or bank > 65°.
    private var isExtremeAttitude: Bool {
        guard let pitch = values[.pitch], let roll = values[.roll] else { return false }
        return pitch > 30 || pitch < -20 || abs(roll) > 65
    }

    /// Dynamic Standard-Rate Turn bank angle in degrees: atan(TAS / 364), capped at 30° (Pilot's Guide §2.3 p. 2-11).
    nonisolated static func standardRateBankAngle(tasKt: Double) -> Double? {
        guard tasKt >= 60 else { return nil }
        return min(30.0, atan(tasKt / 364.0) * 180.0 / .pi)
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
        let effMin = effectiveMinimums
        // Pilot's Guide §2.7 (p. 2-27): Minimums arms at > +150 ft above minimums and inhibits on ground.
        if effMin > 0 && gs > 30 {
            let current = minimumsRA ? (values[.radioAltitude] ?? 9999) : alt
            if current > Double(effMin) + 150 {
                minsAnnounced = false
            } else if current <= Double(effMin) && !minsAnnounced && vs < -100 {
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
        hypot(point.x - center.x, point.y - center.y) < 62
    }

    /// Expands small canvas hit zones when scaled down (e.g. 0.75x on 7.6" iPhone Duo)
    /// so every touch target remains comfortable (>= 44 pt) without overlapping neighbors.
    private func hitZone(_ rect: CGRect, scale: Double, maxPadX: CGFloat = 10, maxPadY: CGFloat = 12) -> CGRect {
        guard scale > 0.1, scale < 0.92 else { return rect }
        let targetCanvas = 44.0 / scale
        let padX = min(maxPadX, max(0, (targetCanvas - rect.width) / 2))
        let padY = min(maxPadY, max(0, (targetCanvas - rect.height) / 2))
        return rect.insetBy(dx: -padX, dy: -padY)
    }

    func centerCourseToStation() {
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
            CockpitHaptics.knobDetent(coarse: outer)
        } else if hit(start, Self.rightKnob) {
            stepRight(amount, coarse: outer)
            CockpitHaptics.knobDetent(coarse: outer)
        }
    }

    private func tap(_ point: CGPoint, scale: Double = 1.0) {
        if hitZone(Self.leftHdgLabelArea, scale: scale, maxPadX: 2, maxPadY: 14).contains(point) {
            leftSetsCourse = false
            CockpitHaptics.softkeyTap()
        } else if hitZone(Self.leftCrsLabelArea, scale: scale, maxPadX: 2, maxPadY: 14).contains(point) {
            leftSetsCourse = true
            CockpitHaptics.softkeyTap()
        } else if hitZone(Self.rightBaroLabelArea, scale: scale, maxPadX: 1, maxPadY: 14).contains(point) {
            rightMode = .baro
            CockpitHaptics.softkeyTap()
        } else if hitZone(Self.rightAltLabelArea, scale: scale, maxPadX: 1, maxPadY: 14).contains(point) {
            rightMode = .altitude
            CockpitHaptics.softkeyTap()
        } else if hitZone(Self.rightMinLabelArea, scale: scale, maxPadX: 1, maxPadY: 14).contains(point) {
            rightMode = .minimums
            CockpitHaptics.softkeyTap()
        } else if hit(point, Self.leftKnob) {
            leftSetsCourse.toggle()
            CockpitHaptics.softkeyTap()
        } else if hit(point, Self.rightKnob) {
            rightMode = RightKnob(rawValue: (rightMode.rawValue + 1) % 3) ?? .baro
            CockpitHaptics.softkeyTap()
        } else if hitZone(Self.leftOuterMinus, scale: scale, maxPadX: 3, maxPadY: 4).contains(point) {
            stepLeft(-10); CockpitHaptics.knobDetent(coarse: true)
        } else if hitZone(Self.leftOuterPlus, scale: scale, maxPadX: 3, maxPadY: 4).contains(point) {
            stepLeft(10); CockpitHaptics.knobDetent(coarse: true)
        } else if hitZone(Self.leftInnerMinus, scale: scale, maxPadX: 3, maxPadY: 4).contains(point) {
            stepLeft(-1); CockpitHaptics.knobDetent(coarse: false)
        } else if hitZone(Self.leftInnerPlus, scale: scale, maxPadX: 3, maxPadY: 4).contains(point) {
            stepLeft(1); CockpitHaptics.knobDetent(coarse: false)
        } else if hitZone(Self.leftSyncBtn, scale: scale, maxPadX: 6, maxPadY: 10).contains(point) {
            if leftSetsCourse {
                centerCourseToStation()
            } else if let hdg = values[.heading] {
                set(.headingBug, hdg.rounded())
            }
            CockpitHaptics.modeEngage()
        } else if hitZone(Self.rightOuterMinus, scale: scale, maxPadX: 3, maxPadY: 4).contains(point) {
            stepRight(-1, coarse: true); CockpitHaptics.knobDetent(coarse: true)
        } else if hitZone(Self.rightOuterPlus, scale: scale, maxPadX: 3, maxPadY: 4).contains(point) {
            stepRight(1, coarse: true); CockpitHaptics.knobDetent(coarse: true)
        } else if hitZone(Self.rightInnerMinus, scale: scale, maxPadX: 3, maxPadY: 4).contains(point) {
            stepRight(-1, coarse: false); CockpitHaptics.knobDetent(coarse: false)
        } else if hitZone(Self.rightInnerPlus, scale: scale, maxPadX: 3, maxPadY: 4).contains(point) {
            stepRight(1, coarse: false); CockpitHaptics.knobDetent(coarse: false)
        } else if hitZone(Self.rightSyncBtn, scale: scale, maxPadX: 6, maxPadY: 10).contains(point) {
            switch rightMode {
            case .baro: set(.baro, 29.92)
            case .altitude:
                if let alt = values[.altitude] { set(.selectedAltitude, (alt / 100).rounded() * 100) }
            case .minimums:
                minimums = 0
            }
            CockpitHaptics.modeEngage()
        } else if hitZone(Self.hdgBoxArea, scale: scale).contains(point) {
            openKeypad(.hdg); CockpitHaptics.softkeyTap()
        } else if hitZone(Self.crsBoxArea, scale: scale).contains(point) {
            openKeypad(.crs); CockpitHaptics.softkeyTap()
        } else if hitZone(Self.altSelArea, scale: scale).contains(point) {
            openKeypad(.alt); CockpitHaptics.softkeyTap()
        } else if hitZone(Self.baroBoxArea, scale: scale).contains(point) {
            openKeypad(.baro); CockpitHaptics.softkeyTap()
        } else if hitZone(Self.minBoxArea, scale: scale).contains(point) {
            openKeypad(.min); CockpitHaptics.softkeyTap()
        } else if hitZone(Self.tempBoxArea, scale: scale).contains(point) {
            tempMode = (tempMode + 1) % 3; CockpitHaptics.softkeyTap()
        } else if hitZone(Self.menuArea, scale: scale, maxPadX: 4, maxPadY: 6).contains(point) {
            showMenu.toggle(); CockpitHaptics.softkeyTap()
        } else if hitZone(Self.obsArea, scale: scale, maxPadX: 4, maxPadY: 6).contains(point) {
            if navigator.suspended { navigator.unsuspend() } else { navigator.toggleOBS() }
            CockpitHaptics.softkeyTap()
        } else if hitZone(Self.hsiModeArea, scale: scale, maxPadX: 4, maxPadY: 6).contains(point) {
            if !hsiArc && !hsiMap { hsiArc = true }
            else if hsiArc { hsiArc = false; hsiMap = true }
            else { hsiMap = false }
            CockpitHaptics.softkeyTap()
        } else if hitZone(Self.timerArea, scale: scale, maxPadX: 4, maxPadY: 6).contains(point) {
            if showUTC {
                showUTC = false
            } else if let start = timerStart {
                timerElapsed = Date().timeIntervalSince(start)
                timerStart = nil
            } else if timerElapsed > 0 {
                timerElapsed = 0
            } else {
                timerStart = Date()
            }
            CockpitHaptics.softkeyTap()
        } else if hitZone(Self.bearingArea, scale: scale, maxPadX: 4, maxPadY: 6).contains(point) {
            bearing = Bearing(rawValue: (bearing.rawValue + 1) % 4) ?? .off
            CockpitHaptics.softkeyTap()
        } else if hitZone(Self.bearing2Area, scale: scale, maxPadX: 4, maxPadY: 6).contains(point) {
            bearing2 = Bearing(rawValue: (bearing2.rawValue + 1) % 4) ?? .off
            CockpitHaptics.softkeyTap()
        } else if hitZone(Self.standardArea, scale: scale, maxPadX: 4, maxPadY: 6).contains(point) {
            toggleStdBaro(); CockpitHaptics.softkeyTap()
        } else if hitZone(Self.cdiArea, scale: scale, maxPadX: 4, maxPadY: 6).contains(point)
                    || CGRect(x: 468, y: 308, width: 264, height: 46).contains(point) {
            guard let source = values[.source] else { return }
            set(.source, Double((Int(source) + 1) % 3))
            CockpitHaptics.modeEngage()
        }
    }

    /// Pilot's Guide §2.7 (p. 2-24): STD BARO toggles between 29.92 and saved Baro Preset.
    func toggleStdBaro() {
        let cur = values[.baro] ?? 29.92
        if abs(cur - 29.92) < 0.005 {
            set(.baro, baroPreset)
        } else {
            baroPreset = cur
            set(.baro, 29.92)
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
        let declutter = isExtremeAttitude
        drawAttitude(screen, svt: cam, declutter: declutter)
        drawAnnunciators(screen, now: now)
        if !declutter { drawNextWaypoint(screen) }
        drawAirspeed(screen)
        if !declutter { drawAirData(screen) }
        drawAltitude(screen, now: now, declutter: declutter)
        drawVerticalSpeed(screen)
        drawDeviationBar(screen)
        if !declutter { drawVNAV(screen) }
        drawHSI(screen, declutter: declutter)
        drawSideButtons(screen, now: now)
        if !declutter { drawMinimums(screen) }
        drawMarkers(screen)
        if insetMap && !reversionary && !declutter { drawInsetMap(screen) }
        drawKnobs(context)
    }

    private func drawAttitude(_ context: GraphicsContext, svt cam: SVTCamera?, declutter: Bool) {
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
            if !declutter {
                if svtRunways { drawSVTRunways(context, cam: cam) }
                if svtPathways { drawSVTPathways(context, cam: cam) }
                drawSVTObstacles(context, cam: cam)
                if svtTraffic { drawSVTTraffic(context, cam: cam) }
                if svtSigns { drawSVTAirportSigns(context, cam: cam) }
            }

            // Garmin SVT dashed Zero-Pitch Line
            var zeroLine = Path()
            zeroLine.move(to: CGPoint(x: -1400, y: 0))
            zeroLine.addLine(to: CGPoint(x: 1400, y: 0))
            ladder.stroke(zeroLine, with: .color(.white.opacity(0.85)),
                          style: StrokeStyle(lineWidth: 1.5, dash: [14, 10]))

            if svtHorizonHdg && !declutter { drawSVTHorizonHeading(context, cam: cam) }
        } else {
            fill(ladder, CGRect(x: -2000, y: -2000, width: 4000, height: 2000),
                 Color(red: 0.11, green: 0.27, blue: 0.72))
            fill(ladder, CGRect(x: -2000, y: 0, width: 4000, height: 2000),
                 Color(red: 0.45, green: 0.28, blue: 0.12))
            line(ladder, CGPoint(x: -2000, y: 0), CGPoint(x: 2000, y: 0), width: 2)
        }

        // Pilot's Guide §2.3 (p. 2-13): Sky/Ground Awareness Bands at extreme pitch angles.
        if pitch > 24 {
            fill(context, CGRect(x: 0, y: 344, width: 1180, height: 10), Color(red: 0.45, green: 0.28, blue: 0.12))
        } else if pitch < -22 {
            fill(context, CGRect(x: 0, y: 48, width: 1180, height: 10), Color(red: 0.11, green: 0.27, blue: 0.72))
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
            // Pilot's Guide §2.4 (p. 2-14): Red extreme-attitude recovery chevrons at +50°..+80° and -30°..-80°.
            if degrees >= 50 && degrees.truncatingRemainder(dividingBy: 10) == 0 {
                chevron(marks, at: y, pointingDown: true)
            } else if degrees <= -30 && degrees.truncatingRemainder(dividingBy: 10) == 0 {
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

        // Pilot's Guide §2.3 (p. 2-11): Dynamic Standard-Rate Turn bank indicators on roll scale (atan(TAS/364)).
        if !declutter, (values[.groundSpeed] ?? 0) > 35,
           let tas = values[.trueAirspeed], let stdBank = Self.standardRateBankAngle(tasKt: tas) {
            for sign in [-1.0, 1.0] {
                var stdTick = scaleCtx
                stdTick.rotate(by: .degrees(sign * stdBank))
                var tri = Path()
                tri.addLines([CGPoint(x: 0, y: -132), CGPoint(x: -5, y: -143), CGPoint(x: 5, y: -143)])
                tri.closeSubpath()
                stdTick.stroke(tri, with: .color(.white), lineWidth: 1.5)
            }
        }

        // GFC 500 AFMS Fig. 7-1 & 7-2 (p. 7-3): Green ESP roll limit double-hash marks (||) at ±45°;
        // when exceeded, the crossed side shifts inward to ±30° disengagement limit.
        if gfc.espEnabled && (values[.autopilot] ?? 0) < 1 && !declutter {
            let leftESP: Double = gfc.espActiveRoll == -1 ? -30.0 : -45.0
            let rightESP: Double = gfc.espActiveRoll == 1 ? 30.0 : 45.0
            for angle in [leftESP, rightESP] {
                var espTick = scaleCtx
                espTick.rotate(by: .degrees(angle))
                line(espTick, CGPoint(x: -2.5, y: -132), CGPoint(x: -2.5, y: -146), width: 2.2, color: green)
                line(espTick, CGPoint(x: 2.5, y: -132), CGPoint(x: 2.5, y: -146), width: 2.2, color: green)
            }
            if let reason = gfc.espActiveReason {
                let badge = CGRect(x: 546, y: 54, width: 108, height: 22)
                fill(context, badge, green.opacity(0.92))
                text(context, "ESP \(reason)", at: CGPoint(x: badge.midX, y: badge.midY), size: 12, color: .black)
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

        // Flight director bars (Garmin 1-cue magenta chevron or 2-cue cross-pointer; hidden in extreme attitude).
        if !declutter, (values[.director] ?? 0) >= 1,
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
        if let cam, svtFpm, !declutter {
            drawFlightPathMarker(context, cam: cam)
        }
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
        if gfc.lvlActive { return "LVL" }
        if Int(values[.togaStatus] ?? 0) == 2 {
            return (values[.groundSpeed] ?? 0) < 35 ? "TO" : "GA"
        }
        if gfc.trackMode && Int(values[.headingMode] ?? 0) == 2 { return "TRK" }
        let gps = Int(values[.source] ?? 2) == 2
        let radio = localizerTuned ? "LOC" : "VOR"
        let choices: [(DataRef, String)] = [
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
        if gfc.lvlActive { return "LVL" }
        if Int(values[.togaStatus] ?? 0) == 2 {
            return (values[.groundSpeed] ?? 0) < 35 ? "TO" : "GA"
        }
        if navigator.vnavAltCaptured != nil { return "ALTV" }
        if navigator.vnavCoupled { return "VNAV" }
        let gps = Int(values[.source] ?? 2) == 2
        let choices: [(DataRef, String)] = [
            (.glideslopeMode, gps ? "GP" : "GS"),
            (.altitudeMode, "ALT"),
            (.vsMode, "VS"),
            (.speedMode, "IAS"),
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
            (.togaStatus, (values[.groundSpeed] ?? 0) < 35 ? "TO" : "GA"),
            (.backCourseMode, "BC"),
            (.approachMode, gps ? "GPS" : localizerTuned ? "LOC" : "VAPP"),
            (.gpsMode, "GPS"), (.navMode, gps ? "GPS" : radio),
            (.headingMode, gfc.trackMode ? "TRK" : "HDG"), (.rollMode, "ROL"),
        ]

        // Lateral active: AFMS §4 (p. 4-2) 10s inverse-video green flash on normal capture,
        // or 10s flashing amber on abnormal mode reversion.
        let flashPhase = Int(now.timeIntervalSinceReferenceDate * 4) % 2 == 0
        if let active = currentLateralActive {
            let abnormal = gfc.abnormalLatRevertAt.map { now.timeIntervalSince($0) < 10 } ?? false
            let normalFlash = now.timeIntervalSince(latCaptureAt) < 10 && flashPhase
            if abnormal {
                if flashPhase {
                    fill(context, CGRect(x: 332, y: 4, width: 108, height: 22), amber)
                    text(context, active, at: CGPoint(x: 386, y: 15), size: 19, color: .black)
                } else {
                    text(context, active, at: CGPoint(x: 386, y: 15), size: 19, color: amber)
                }
            } else if normalFlash {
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
            let abnormal = gfc.abnormalVertRevertAt.map { now.timeIntervalSince($0) < 10 } ?? false
            let normalFlash = now.timeIntervalSince(vertCaptureAt) < 10 && flashPhase
            if abnormal {
                if flashPhase {
                    fill(context, CGRect(x: 754, y: 4, width: 144, height: 22), amber)
                    text(context, label, at: CGPoint(x: 826, y: 15), size: 14, color: .black)
                } else {
                    text(context, label, at: CGPoint(x: 826, y: 15), size: 14, color: amber)
                }
            } else if normalFlash {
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
            let climbing = ["VS", "IAS", "TO", "GA", "TO/GA", "PIT", "VNAV"].contains(activeVert ?? "")
            if Int(values[.altitudeMode] ?? 0) == 1 || climbing { armedVert.append("ALTS") }
            if navigator.vnavCoupled, let path = navigator.vertical,
               let sel = values[.selectedAltitude], path.altitude > sel + 50 {
                armedVert.append("ALTV")
            }
            if navigator.vnavArmed && !navigator.vnavCoupled { armedVert.append("VNAV") }
        }
        if Int(values[.glideslopeMode] ?? 0) == 1 { armedVert.append(gps ? "GP" : "GS") }
        text(context, armedVert.joined(separator: " "), at: CGPoint(x: 826, y: 37), size: 12)

        // Center AP / YD / FD / PFT / PTRIM / AFCS scoreboard (GFC 500 AFMS §7 p. 7-7)
        let servoFail = (values[.failServo] ?? 0) >= 6
        if servoFail {
            if (values[.director] ?? 0) >= 1 {
                // AP failed, FD remains operational: Amber AP with Red X
                let apRect = CGRect(x: 535, y: 10, width: 44, height: 28)
                fill(context, apRect, amber)
                text(context, "AP", at: CGPoint(x: apRect.midX, y: apRect.midY), size: 20, color: .black)
                line(context, CGPoint(x: apRect.minX, y: apRect.minY), CGPoint(x: apRect.maxX, y: apRect.maxY), width: 2.5, color: .red)
                line(context, CGPoint(x: apRect.minX, y: apRect.maxY), CGPoint(x: apRect.maxX, y: apRect.minY), width: 2.5, color: .red)
            } else {
                let afcsRect = CGRect(x: 540, y: 10, width: 72, height: 28)
                fill(context, afcsRect, .red)
                text(context, "AFCS", at: CGPoint(x: afcsRect.midX, y: afcsRect.midY), size: 18, color: .white)
            }
        } else if gfc.pftActive {
            // Preflight Test (PFT): white-boxed white text
            let pftRect = CGRect(x: 562, y: 10, width: 64, height: 28)
            fill(context, pftRect, .black)
            context.stroke(Path(pftRect), with: .color(.white), lineWidth: 1.5)
            text(context, "PFT", at: CGPoint(x: pftRect.midX, y: pftRect.midY), size: 18, color: .white)
        } else {
            let apDisc = gfc.apDisconnected ?? apDisconnected
            if let off = apDisc, now.timeIntervalSince(off) < 5 {
                if flashPhase {
                    let r = CGRect(x: 535, y: 10, width: 44, height: 28)
                    fill(context, r, gfc.apAbnormalDisconnect ? .red : .yellow)
                    text(context, "AP", at: CGPoint(x: r.midX, y: r.midY), size: 21,
                         color: gfc.apAbnormalDisconnect ? .white : .black)
                }
            } else if (values[.autopilot] ?? 0) >= 1 {
                text(context, "AP", at: CGPoint(x: 557, y: 24), size: 21, color: green)
            } else if (values[.director] ?? 0) >= 1 {
                text(context, "FD", at: CGPoint(x: 557, y: 24), size: 21, color: green)
            }

            // Yaw Damper status: green active, flashing yellow normal disc, flashing red abnormal disc
            if let ydOff = gfc.ydDisconnected, now.timeIntervalSince(ydOff) < 5 {
                if flashPhase {
                    let r = CGRect(x: 616, y: 10, width: 44, height: 28)
                    fill(context, r, gfc.ydAbnormalDisconnect ? .red : .yellow)
                    text(context, "YD", at: CGPoint(x: r.midX, y: r.midY), size: 20,
                         color: gfc.ydAbnormalDisconnect ? .white : .black)
                }
            } else if (values[.yawDamper] ?? 0) >= 1 {
                text(context, "YD", at: CGPoint(x: 638, y: 24), size: 21, color: green)
            }
        }

        // Red PTRIM failure annunciation on airspeed/pitot loss (AFMS §7 p. 7-7)
        if (values[.failPitot] ?? 0) >= 6 {
            let r = CGRect(x: 676, y: 10, width: 64, height: 28)
            fill(context, r, .red)
            text(context, "PTRIM", at: CGPoint(x: r.midX, y: r.midY), size: 15, color: .white)
        }

        // GFC 500 TRIM UP / TRIM DN & Underspeed/Overspeed Protection (MINSPD / MAXSPD — yellow w/ black text per AFMS §7 p. 7-7)
        if (values[.autopilot] ?? 0) >= 1 {
            let trimDir = values[.elevatorTrimDir] ?? 0
            let trimVal = values[.elevatorTrim] ?? 0
            let trimWarn: String? = trimDir > 0.5 || trimVal > 0.75 ? "TRIM UP"
                : (trimDir < -0.5 || trimVal < -0.75 ? "TRIM DN" : nil)
            if let trimWarn {
                let r = CGRect(x: 906, y: 4, width: 88, height: 22)
                fill(context, r, .yellow)
                text(context, trimWarn, at: CGPoint(x: r.midX, y: r.midY), size: 13, color: .black)
            }
            if gfc.minSpdActive {
                let r = CGRect(x: 906, y: 28, width: 88, height: 20)
                fill(context, r, .yellow)
                text(context, "MINSPD", at: CGPoint(x: r.midX, y: r.midY), size: 13, color: .black)
            } else if gfc.maxSpdActive {
                let r = CGRect(x: 906, y: 28, width: 88, height: 20)
                fill(context, r, .yellow)
                text(context, "MAXSPD", at: CGPoint(x: r.midX, y: r.midY), size: 13, color: .black)
            }
        }
    }

    /// Where the GPS is taking you (or active Smart Glide target + arrival AGL).
    private func drawNextWaypoint(_ context: GraphicsContext) {
        let xOrigin: Double = reversionary ? 130 : 16
        let width: Double = reversionary ? 186 : 292
        if glide.isActive {
            let area = CGRect(x: xOrigin, y: 16, width: width, height: 74)
            fill(context, area, .black.opacity(0.86))
            context.stroke(Path(area), with: .color(.yellow), lineWidth: 2)
            fill(context, CGRect(x: xOrigin, y: 16, width: width, height: 22), .yellow)
            text(context, glide.alertBanner ?? "SMART GLIDE · Vg \(glide.vgKtInt) KT",
                 at: CGPoint(x: area.midX, y: 27), size: 12, color: .black)
            if let target = glide.activeAirport {
                text(context, "GLIDE → \(target.airport.ident)", at: CGPoint(x: area.midX, y: 52), size: 19, color: magenta)
                text(context, String(format: "%.1f NM  %03.0f°  ARR %+.0f FT",
                                     target.distanceNM, target.bearingMag, target.marginFt),
                     at: CGPoint(x: area.midX, y: 76), size: 13, color: target.meetsMinAGL ? cyan : .yellow)
            } else {
                text(context, "NO REACHABLE AIRPORT", at: CGPoint(x: area.midX, y: 62), size: 14, color: .yellow)
            }
            return
        }
        guard let guidance = navigator.guidance else { return }
        let area = CGRect(x: xOrigin, y: 14, width: width, height: 78)
        fill(context, area, .black.opacity(0.78))
        var from = ""
        if navigator.offPlan == nil, let active = navigator.active, active > 0,
           navigator.plan.indices.contains(active - 1) {
            from = navigator.plan[active - 1].ident + " "
        }
        let gs = values[.groundSpeed]
        let eteStr = Navigator.formatETE(navigator.activeETESeconds(gsKt: gs))
        let useUTC = UserDefaults.standard.object(forKey: "navTimeUTC") == nil
            ? true : UserDefaults.standard.bool(forKey: "navTimeUTC")
        let etaStr = Navigator.formatETA(navigator.activeETESeconds(gsKt: gs), useUTC: useUTC)
        text(context, "\(from)→ \(guidance.to.ident)", at: CGPoint(x: area.midX, y: 31), size: 19, color: magenta)
        text(context, "DTK \(degrees(guidance.course))  " + String(format: "%.1f NM", guidance.distance),
             at: CGPoint(x: area.midX, y: 55), size: 15)
        text(context, "ETE \(eteStr)   ETA \(etaStr)",
             at: CGPoint(x: area.midX, y: 76), size: 13, color: cyan)
        if navigator.offsetMiles != 0 {
            text(context, String(format: "OFFSET %@ %.0f NM", navigator.offsetMiles > 0 ? "R" : "L",
                                 abs(navigator.offsetMiles)),
                 at: CGPoint(x: area.midX, y: 104), size: 15, color: .yellow)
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
        // Low-Speed Awareness red/amber bands below Vs1/Vs0 (Pilot's Guide §2.6 p. 2-17).
        if let vso = values[.vso], vso > 0 {
            fill(scale, CGRect(x: 415, y: y(vso), width: 7, height: max(0, box.maxY - y(vso))), .red)
            if let vs1 = values[.vs1], vs1 > vso {
                fill(scale, CGRect(x: 415, y: y(vs1), width: 7, height: max(0, y(vso) - y(vs1))), amber)
            }
        }
        band(.vs1, .vno, .green, x: 415, width: 7)
        band(.vno, .vne, .yellow, x: 415, width: 7)
        band(.vso, .vfe, .white, x: 411, width: 4)
        // Pilot's Guide §2.6 (p. 2-17): Red/white striped barber pole above Vne.
        if let limit = values[.vne], limit > 0 {
            let poleH = max(0, y(limit) - box.minY)
            if poleH > 0 {
                fill(scale, CGRect(x: 415, y: box.minY, width: 7, height: poleH), .red)
                var sy = box.minY
                while sy < y(limit) {
                    fill(scale, CGRect(x: 415, y: sy, width: 7, height: min(7, y(limit) - sy)), .white)
                    sy += 14
                }
            }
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

        // V-speed reference flags (highlight Vg when Smart Glide is active!)
        let activeVg = glide.isActive ? glide.vgKtInt : vg
        for (name, knots) in [("R", vr), ("X", vx), ("Y", vy), ("G", activeVg), ("REF", vref)] where knots > 0 {
            let at = y(Double(knots))
            if at >= box.minY && at <= box.maxY {
                let isGlideBug = name == "G" && glide.isActive
                let w: Double = isGlideBug ? 44 : (name.count > 1 ? 34 : 20)
                fill(context, CGRect(x: 424, y: at - 9, width: w, height: 18), isGlideBug ? .yellow : .black)
                context.stroke(Path(CGRect(x: 424, y: at - 9, width: w, height: 18)),
                               with: .color(isGlideBug ? .yellow : cyan), lineWidth: isGlideBug ? 1.5 : 1)
                text(context, isGlideBug ? "Vg" : name, at: CGPoint(x: 424 + w / 2, y: at),
                     size: 12, color: isGlideBug ? .black : cyan)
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

        // Pilot's Guide §2.6: Dash airspeed below 20 kt.
        let over = (values[.vne] ?? 0) > 0 && speed > (values[.vne] ?? 0)
        let shownSpeed = speed < 20 ? "---" : "\(Int(speed.rounded()))"
        readout(context, shownSpeed, tip: CGPoint(x: 422, y: middle), width: 100,
                pointsRight: true, background: over ? .red : .black)
    }

    private func drawAirData(_ context: GraphicsContext) {
        fill(context, CGRect(x: 322, y: 308, width: 100, height: 48), .black.opacity(0.85))
        for (label, ref, y) in [("TAS", DataRef.trueAirspeed, 320.0), ("GS", .groundSpeed, 343)] {
            text(context, label, at: CGPoint(x: 342, y: y), size: 15, color: .gray)
            text(context, whole(values[ref]), at: CGPoint(x: 398, y: y), size: 17)
        }
        // Pilot's Guide §2.17 (p. 2-53): Tap to toggle OAT / ISA Δ / DALT (Density Altitude).
        fill(context, CGRect(x: 322, y: 360, width: 100, height: 26), .black.opacity(0.85))
        let oat = values[.airTemp]
        let alt = values[.altitude] ?? 0
        if tempMode == 1, let oat {
            let isaDev = oat - (15.0 - 0.00198 * alt)
            text(context, "ISA", at: CGPoint(x: 340, y: 373), size: 14, color: .gray)
            text(context, String(format: "%+.0f°C", isaDev), at: CGPoint(x: 392, y: 373), size: 15)
        } else if tempMode == 2, let oat {
            let dalt = alt + 120.0 * (oat - (15.0 - 0.00198 * alt))
            text(context, "DALT", at: CGPoint(x: 342, y: 373), size: 13, color: .gray)
            text(context, "\(Int(dalt.rounded()))", at: CGPoint(x: 394, y: 373), size: 15)
        } else {
            text(context, "OAT", at: CGPoint(x: 342, y: 373), size: 15, color: .gray)
            text(context, whole(oat) + "°C", at: CGPoint(x: 394, y: 373), size: 17)
        }

        guard windStyle != 3 else { return }
        fill(context, CGRect(x: 322, y: 390, width: 100, height: 58), .black.opacity(0.85))
        // Pilot's Guide §2.16 (p. 2-52): Hide wind ("NO WIND") below 30 kt GS; show "CALM" at <= 2.5 kt.
        guard (values[.groundSpeed] ?? 0) >= 30,
              let from = values[.windFrom], let speed = values[.windSpeed],
              let heading = values[.heading] else {
            text(context, "NO WIND", at: CGPoint(x: 372, y: 419), size: 13, color: .gray)
            return
        }
        if speed <= 2.5 {
            text(context, "CALM", at: CGPoint(x: 372, y: 419), size: 16, color: .white)
            return
        }
        if windStyle == 1 {
            var arrow = context
            arrow.translateBy(x: 345, y: 414)
            arrow.rotate(by: .degrees(from + 180 - heading))
            line(arrow, CGPoint(x: 0, y: 17), CGPoint(x: 0, y: -12), width: 4)
            triangle(arrow, CGPoint(x: 0, y: -19), CGPoint(x: -8, y: -6), CGPoint(x: 8, y: -6), .white)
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

    private func drawAltitude(_ context: GraphicsContext, now: Date, declutter: Bool) {
        let box = CGRect(x: 784, y: 86, width: 96, height: 218)
        fill(context, box, .black.opacity(0.55))
        let middle = 199.0

        // Selected Altitude box with authentic G500 TXi Altitude Alerter colors (Pilot's Guide §2.7 p. 2-25):
        // - Within 1000 ft (state 1): flashing black on WHITE
        // - Within 200 ft (state 2): flashing CYAN on black
        // - Deviation > 200 ft (state 4): flashing YELLOW on BLUE
        if !declutter {
            let selBox = CGRect(x: 784, y: 52, width: 96, height: 32)
            let flashOn = now < altAlertFlashUntil && Int(now.timeIntervalSinceReferenceDate * 4) % 2 == 0
            let bgColor: Color
            let fgColor: Color
            let strokeColor: Color
            switch altAlertState {
            case 1 where flashOn:
                bgColor = .white; fgColor = .black; strokeColor = .white
            case 4 where flashOn:
                bgColor = Color(red: 0.08, green: 0.25, blue: 0.72); fgColor = .yellow; strokeColor = .yellow
            case 4:
                bgColor = .black.opacity(0.85); fgColor = amber; strokeColor = amber
            case 2 where flashOn:
                bgColor = cyan.opacity(0.28); fgColor = cyan; strokeColor = cyan
            default:
                bgColor = .black.opacity(0.85); fgColor = cyan; strokeColor = cyan
            }
            fill(context, selBox, bgColor)
            context.stroke(Path(selBox), with: .color(strokeColor), lineWidth: 1.5)
            if let selected = values[.selectedAltitude] {
                text(context, "\(Int(selected.rounded()))", at: CGPoint(x: selBox.midX, y: selBox.midY),
                     size: 21, color: fgColor)
            }

            // Magenta VNAV target altitude box beside Selected Altitude
            if navigator.vnavOn, let vpath = navigator.vertical {
                let vBox = CGRect(x: 884, y: 52, width: 82, height: 22)
                fill(context, vBox, .black.opacity(0.85))
                context.stroke(Path(vBox), with: .color(magenta), lineWidth: 1)
                text(context, "\(Int(vpath.altitude))", at: CGPoint(x: vBox.midX, y: vBox.midY), size: 15, color: magenta)
            }

            // Barometer box (inHg or hPa, STD BARO + Preset recall per Pilot's Guide §2.7 p. 2-24)
            if let baro = values[.baro] {
                let baroRect = CGRect(x: 784, y: 306, width: 96, height: 32)
                fill(context, baroRect, .black.opacity(0.85))
                context.stroke(Path(baroRect), with: .color(cyan.opacity(0.7)), lineWidth: 1)
                let isStd = abs(baro - 29.92) < 0.005
                let label = baroHpa
                    ? String(format: "%.0f hPa", baro * 33.8639)
                    : (isStd && (values[.altitude] ?? 0) >= 17500 ? "STD BARO" : String(format: "%.2f IN", baro))
                text(context, label, at: CGPoint(x: baroRect.midX, y: baroRect.midY), size: 15, color: cyan)
                if isStd && abs(baroPreset - 29.92) >= 0.005 {
                    let preRect = CGRect(x: 784, y: 339, width: 96, height: 18)
                    fill(context, preRect, .black.opacity(0.8))
                    text(context, String(format: "PRE %.2f", baroPreset),
                         at: CGPoint(x: preRect.midX, y: preRect.midY), size: 11, color: .gray)
                }
            }
        }

        // Glidepath (GPS GP, magenta) or Glideslope (ILS GS, green) with >107° back-course GS suppression!
        let isGPS = Int(values[.source] ?? 2) == 2
        let backCourseGSCutoff: Bool = {
            guard !isGPS, localizerTuned, let hdg = values[.heading], let crs = values[.course] else { return false }
            let diff = abs(normalized(hdg - crs + 180) - 180)
            return diff > 107.0
        }()
        let showPreviewGS = isGPS && (values[.hasVertical] ?? 0) < 1
            && navigator.loadedLocalizer != nil && (values[.nav1HasGs] ?? 0) >= 1
            && values[.nav1Active] == navigator.loadedLocalizer.map({ Double($0.frequency) })
        if !declutter && !backCourseGSCutoff && (values[.hasVertical] ?? 0) >= 1, let dots = values[.verticalDots] {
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
        } else if !declutter && showPreviewGS, let dots = values[.nav1Vdef] {
            // Pilot's Guide §2.13 (p. 2-46): All preview indications are GRAY (not cyan)!
            let previewGray = Color(white: 0.72)
            fill(context, CGRect(x: 760, y: 112, width: 20, height: 174), .black.opacity(0.45))
            fill(context, CGRect(x: 760, y: 90, width: 20, height: 20), .black.opacity(0.85))
            text(context, "G", at: CGPoint(x: 770, y: 100), size: 15, color: previewGray)
            let y = middle + max(-2.5, min(2.5, dots)) * 30
            var diamond = Path()
            diamond.addLines([CGPoint(x: 770, y: y - 10), CGPoint(x: 778, y: y),
                              CGPoint(x: 770, y: y + 10), CGPoint(x: 762, y: y)])
            diamond.closeSubpath()
            context.stroke(diamond, with: .color(previewGray), lineWidth: 2)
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

        // Pilot's Guide §2.7 & §2.20 (p. 2-22, 2-55): Ground Awareness Brown/White Hash Band on Altimeter <= 2500 ft AGL.
        if let agl = values[.radioAltitude], agl <= 2500 {
            let groundY = middle + max(0, agl) * pixelsPerFoot
            if groundY < box.maxY {
                let groundRect = CGRect(x: box.minX, y: max(box.minY, groundY),
                                        width: box.width, height: box.maxY - max(box.minY, groundY))
                fill(scale, groundRect, Color(red: 0.42, green: 0.25, blue: 0.10).opacity(0.85))
                var hx = box.minX - 60
                while hx < box.maxX + 60 {
                    line(scale, CGPoint(x: hx, y: groundRect.minY),
                         CGPoint(x: hx + 48, y: groundRect.maxY + 48), width: 1.2, color: .white.opacity(0.45))
                    hx += 16
                }
                line(scale, CGPoint(x: box.minX, y: groundY), CGPoint(x: box.maxX, y: groundY), width: 2, color: amber)
            }
        }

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

        // Garmin Minimums Bug on the altitude tape (magenta when Temp Comped, cyan normal, white <=100 ft, amber <=0 ft).
        let effMin = effectiveMinimums
        if effMin > 0 && !minimumsRA {
            let minAlt = Double(effMin)
            let my = middle - (minAlt - altitude) * pixelsPerFoot
            if my >= box.minY - 14 && my <= box.maxY + 14 {
                let atOrBelow = altitude <= minAlt + 5
                let approaching = altitude <= minAlt + 100
                let bugColor: Color = atOrBelow ? amber : approaching ? .white : (isMinimumsTempComped ? magenta : cyan)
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

        // Pilot's Guide §2.20 (p. 2-55): Boxed Radar Altitude (RA) readout <= 2500 ft AGL.
        if !declutter, let agl = values[.radioAltitude], agl <= 2500 {
            let step = agl < 200 ? 5.0 : 10.0
            let shownRA = max(0, Int((agl / step).rounded() * step))
            let raRect = CGRect(x: 684, y: 280, width: 72, height: 24)
            fill(context, raRect, .black.opacity(0.88))
            context.stroke(Path(raRect), with: .color(.white.opacity(0.7)), lineWidth: 1)
            text(context, "RA \(shownRA)", at: CGPoint(x: raRect.midX, y: raRect.midY), size: 13, color: .white)
        }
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

    /// Decoded VOR/LOC station ident for active VLOC source (Pilot's Guide §2.9 p. 2-32).
    private var activeNavStationIdent: String? {
        let src = Int(values[.source] ?? 2)
        guard src == 0 || src == 1 else { return nil }
        let freqRef: DataRef = src == 1 ? .nav2Active : .nav1Active
        guard let raw = values[freqRef] else { return nil }
        let freqInt = Int(raw.rounded())
        if src == 0, let loc = navigator.loadedLocalizer, loc.frequency == freqInt, let id = loc.ident {
            return id
        }
        return navigator.database.navaidIdent(frequency: freqInt, near: navigator.position)
    }

    private func drawDeviationBar(_ context: GraphicsContext) {
        fill(context, CGRect(x: 468, y: 318, width: 264, height: 28), .black.opacity(0.75))
        text(context, sourceName, at: CGPoint(x: 500, y: 332), size: 15, color: sourceColor)
        // Pilot's Guide §2.11 (p. 2-43): Right side of LDI shows GPS phase (ENR/TERM/LPV) or VOR/LOC ident.
        let rightLabel: String = {
            if Int(values[.source] ?? 2) == 2 { return navigator.guidance?.phase ?? "" }
            return activeNavStationIdent ?? ([1: "TO", 2: "FR"][Int(values[.fromTo] ?? 0)] ?? "")
        }()
        text(context, rightLabel, at: CGPoint(x: 700, y: 332), size: 14, color: sourceColor)
        for x in [545.0, 572, 628, 655] {
            circle(context, CGPoint(x: x, y: 332), radius: 4)
        }
        if (values[.hasLateral] ?? 0) >= 1, let dots = values[.lateralDots] {
            let x = 600 + max(-2.5, min(2.5, dots)) * 27.5
            triangle(context, CGPoint(x: x, y: 321), CGPoint(x: x + 9, y: 343), CGPoint(x: x - 9, y: 343), sourceColor)
        }
    }

    private func drawHSI(_ context: GraphicsContext, declutter: Bool) {
        let showHsiMap = hsiMap && !declutter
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

        if !declutter {
            let xpHasDist = (values[.hasDistance] ?? 0) >= 1
            let resolvedDist: Double? = xpHasDist ? values[.distance] : navigator.activeDistanceNM
            if let distance = resolvedDist {
                let eteSec: Double?
                if xpHasDist, let mins = values[.minutes], mins > 0 {
                    eteSec = mins * 60.0
                } else {
                    eteSec = navigator.activeETESeconds(gsKt: values[.groundSpeed])
                }
                let time = Navigator.formatETE(eteSec)
                drawStrip(context, String(format: "DIS %.1f NM   ETE ", distance) + time)
            }
        }

        let hdgFailed = (values[.failHeading] ?? 0) >= 6
        guard !hdgFailed, let heading = values[.heading] else {
            flag(context, "HDG FAIL", at: CGPoint(x: 600, y: 536))
            return
        }

        // Optional Garmin HSI Map Overlay (configurable range, airports, flight plan & traffic!)
        if showHsiMap, let ship = navigator.position {
            var mapClip = hsiCtx
            mapClip.clip(to: rose)
            let proj = Projection(middle: ship, anchor: center, scale: (radius * 0.85) / hsiRange,
                                  rotation: values[.trueHeading] ?? heading)
            // Nearby airports on HSI Map
            for apt in navigator.database.nearby(ship, radius: hsiRange * 1.1) where apt.type == "A" && (apt.runway ?? 0) >= 2500 {
                let pt = proj.screen(apt.point)
                mapClip.stroke(Path(ellipseIn: CGRect(x: pt.x - 4, y: pt.y - 4, width: 8, height: 8)), with: .color(cyan), lineWidth: 1.5)
                text(mapClip, apt.ident, at: CGPoint(x: pt.x, y: pt.y + 11), size: 9, color: cyan)
            }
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
            text(mapClip, "\(Int(hsiRange))NM", at: CGPoint(x: center.x - radius * 0.55, y: center.y + radius * 0.55),
                 size: 11, color: cyan)
        }

        // Pilot's Guide §2.9 (p. 2-32): 6-second Rate-of-Turn arc (1.5°/s = 9° tick, 3.0°/s = 18° tick; arrowhead > 4°/s)!
        if let tr = values[.turnRate], !hsiArc {
            let rateR = radius + 9
            for tickDeg in [-18.0, -9, 9, 18] {
                var t = hsiCtx
                t.translateBy(x: center.x, y: center.y)
                t.rotate(by: .degrees(tickDeg))
                line(t, CGPoint(x: 0, y: -radius - 2), CGPoint(x: 0, y: -radius - 13), width: 2, color: .white)
            }
            if abs(tr) > 0.25 {
                let sweep = max(-24.0, min(24.0, tr * 6.0))
                var turnArc = Path()
                turnArc.addArc(center: center, radius: rateR,
                               startAngle: .degrees(-90), endAngle: .degrees(-90 + sweep),
                               clockwise: sweep < 0)
                hsiCtx.stroke(turnArc, with: .color(magenta), lineWidth: 4)
                if abs(tr) > 4.0 {
                    var tip = hsiCtx
                    tip.translateBy(x: center.x, y: center.y)
                    tip.rotate(by: .degrees(sweep))
                    let dir = sweep > 0 ? 1.0 : -1.0
                    triangle(tip, CGPoint(x: dir * 7, y: -rateR),
                             CGPoint(x: -dir * 2, y: -rateR - 6),
                             CGPoint(x: -dir * 2, y: -rateR + 6), magenta)
                }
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

        // Pilot's Guide §2.13 (p. 2-46): Preview (Ghost) Localizer CDI Needle is GRAY!
        if !declutter, Int(values[.source] ?? 2) == 2,
           let loc = navigator.loadedLocalizer,
           values[.nav1Active] == Double(loc.frequency),
           (values[.nav1Received] ?? 0) >= 1,
           let locCourse = loc.course ?? values[.nav1Obs] {
            let previewGray = Color(white: 0.72)
            var ghost = card
            ghost.rotate(by: .degrees(locCourse))
            let tail = radius * 0.74
            let inner = radius * 0.40
            line(ghost, CGPoint(x: 0, y: -tail), CGPoint(x: 0, y: -inner), width: 3, color: previewGray)
            line(ghost, CGPoint(x: 0, y: inner), CGPoint(x: 0, y: tail), width: 3, color: previewGray)
            var head = Path()
            head.addLines([CGPoint(x: 0, y: -tail - 16), CGPoint(x: -10, y: -tail + 4), CGPoint(x: 10, y: -tail + 4)])
            head.closeSubpath()
            ghost.stroke(head, with: .color(previewGray), lineWidth: 2)
            if let navDots = values[.nav1Hdef] {
                let gx = max(-2.5, min(2.5, navDots)) * 28
                line(ghost, CGPoint(x: gx, y: -inner + 6), CGPoint(x: gx, y: inner - 6), width: 3, color: previewGray)
            }
        }

        // Active Primary CDI Course Needle (single-line for #1/GPS, double-line for NAV2 per §2.10 p. 2-38)!
        let isNav2 = Int(values[.source] ?? 2) == 1
        let displayedCourse = (Int(values[.source] ?? 2) == 2 && navigator.obsCourse == nil)
            ? (navigator.guidance?.course ?? values[.course])
            : (Int(values[.source] ?? 2) == 2 ? (navigator.obsCourse ?? values[.course]) : values[.course])
        if let course = displayedCourse {
            var needle = card
            needle.rotate(by: .degrees(course))
            let outerLen = radius * 0.75
            let innerLen = radius * 0.40
            if isNav2 {
                for ox in [-3.5, 3.5] {
                    line(needle, CGPoint(x: ox, y: -outerLen), CGPoint(x: ox, y: -innerLen), width: 2.4, color: sourceColor)
                    line(needle, CGPoint(x: ox, y: innerLen), CGPoint(x: ox, y: outerLen), width: 2.4, color: sourceColor)
                }
            } else {
                line(needle, CGPoint(x: 0, y: -outerLen), CGPoint(x: 0, y: -innerLen), width: 6, color: sourceColor)
                line(needle, CGPoint(x: 0, y: innerLen), CGPoint(x: 0, y: outerLen), width: 6, color: sourceColor)
            }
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
                if isNav2 {
                    line(needle, CGPoint(x: x - 2.5, y: -innerLen + 6), CGPoint(x: x - 2.5, y: innerLen - 6), width: 2.4, color: sourceColor)
                    line(needle, CGPoint(x: x + 2.5, y: -innerLen + 6), CGPoint(x: x + 2.5, y: innerLen - 6), width: 2.4, color: sourceColor)
                } else {
                    line(needle, CGPoint(x: x, y: -innerLen + 6), CGPoint(x: x, y: innerLen - 6), width: 6, color: sourceColor)
                }
            }
        }

        // Pilot's Guide §2.14 (p. 2-49): Bearing pointers are mutually exclusive with HSI Map (and hidden in declutter).
        let pointers: [Bearing: (DataRef, DataRef?)] = [.nav1: (.nav1Bearing, .nav1Received),
                                                        .nav2: (.nav2Bearing, .nav2Received),
                                                        .gps: (.gpsBearing, nil)]
        if !showHsiMap && !declutter {
            if let (ref, received) = pointers[bearing], let toStation = values[ref],
               received.map({ (values[$0] ?? 0) >= 1 }) ?? true {
                var pointer = card
                pointer.rotate(by: .degrees(toStation))
                line(pointer, CGPoint(x: 0, y: -radius * 0.86), CGPoint(x: 0, y: -radius * 0.60), width: 3, color: cyan)
                line(pointer, CGPoint(x: 0, y: radius * 0.60), CGPoint(x: 0, y: radius * 0.86), width: 3, color: cyan)
                triangle(pointer, CGPoint(x: 0, y: -radius * 0.89),
                         CGPoint(x: -9, y: -radius * 0.78), CGPoint(x: 9, y: -radius * 0.78), cyan)
            }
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
        }

        // HSI internal annunciations (phase, OBS/SUSP, XTK when off-scale, VOR/LOC ident, BC)
        if Int(values[.source] ?? 2) == 2 {
            if let g = navigator.guidance {
                text(hsiCtx, g.phase, at: CGPoint(x: 536, y: center.y - 36), size: 16, color: magenta)
                // Pilot's Guide §2.10 (p. 2-38): Display numeric XTK when cross-track exceeds full scale.
                if abs(g.cross) > g.fullScale {
                    text(hsiCtx, String(format: "XTK %.1f", abs(g.cross)),
                         at: CGPoint(x: 600, y: center.y + 42), size: 13, color: magenta)
                }
            }
            if navigator.obsCourse != nil {
                text(hsiCtx, "OBS", at: CGPoint(x: 664, y: center.y - 36), size: 15, color: .white)
            } else if navigator.suspended {
                text(hsiCtx, "SUSP", at: CGPoint(x: 664, y: center.y - 36), size: 15, color: .white)
            }
        } else {
            if let id = activeNavStationIdent {
                text(hsiCtx, id, at: CGPoint(x: 536, y: center.y - 36), size: 15, color: green)
            }
            if Int(values[.backCourseMode] ?? 0) == 2 {
                text(hsiCtx, "BC", at: CGPoint(x: 664, y: center.y - 36), size: 16, color: green)
            }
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
        if !declutter {
            box(context, label: "HDG", value: values[.headingBug].map(degrees) ?? "---",
                in: CGRect(x: 460, y: 352, width: 70, height: 44), color: cyan)
            box(context, label: "CRS", value: displayedCourse.map(degrees) ?? "---",
                in: CGRect(x: 720, y: 352, width: 70, height: 44), color: sourceColor)
        }

        // Bearing Pointer 1 & 2 info boxes (hidden during HSI Map or Extreme Attitude declutter)
        if !showHsiMap && !declutter {
            let brgX: Double = reversionary ? 128 : 16
            let brgW: Double = reversionary ? 76 : 184
            drawBearingInfo(context, pointer: bearing, title: "BRG1", rect: CGRect(x: brgX, y: 556, width: brgW, height: 52))
            drawBearingInfo(context, pointer: bearing2, title: "BRG2", rect: CGRect(x: brgX, y: 616, width: brgW, height: 52))
        }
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

    private func drawSideButtons(_ context: GraphicsContext, now: Date) {
        func button(_ rect: CGRect, _ title: String, _ value: String, highlight: Color = .white,
                    bg: Color = .black.opacity(0.85), border: Color = .gray) {
            fill(context, rect, bg)
            context.stroke(Path(rect), with: .color(border), lineWidth: border == .gray ? 1 : 2)
            text(context, title, at: CGPoint(x: rect.midX, y: rect.minY + 14), size: 12, color: bg == .black.opacity(0.85) ? .gray : .black)
            text(context, value, at: CGPoint(x: rect.midX, y: rect.maxY - 15), size: 15, color: highlight)
        }
        if showUTC {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = .gmt
            let comps = cal.dateComponents([.hour, .minute, .second], from: now)
            let utc = String(format: "%02d:%02d:%02d", comps.hour ?? 0, comps.minute ?? 0, comps.second ?? 0)
            button(Self.timerArea, "UTC", utc, highlight: cyan)
        } else {
            let seconds = Int(timerStart.map { now.timeIntervalSince($0) } ?? timerElapsed)
            button(Self.timerArea, "Timer", String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60))
        }
        button(Self.bearingArea, "BRG 1", hsiMap ? "---" : ["Off", "NAV1", "NAV2", "GPS"][bearing.rawValue],
               highlight: (bearing == .off || hsiMap) ? .gray : cyan)
        button(Self.bearing2Area, "BRG 2", hsiMap ? "---" : ["Off", "NAV1", "NAV2", "GPS"][bearing2.rawValue],
               highlight: (bearing2 == .off || hsiMap) ? .gray : cyan)
        button(Self.hsiModeArea, "HSI", hsiArc ? "ARC" : hsiMap ? "MAP \(Int(hsiRange))" : "360°", highlight: cyan)
        let isStd = abs((values[.baro] ?? 29.92) - 29.92) < 0.005
        button(Self.standardArea, "Baro", isStd ? "PRE" : "STD", highlight: isStd ? cyan : .white)
        // Pilot's Guide §2.10 (p. 2-39): Flash CDI softkey as a source-switch reminder on ILS/LOC approach!
        let cdiReminder = Int(values[.source] ?? 2) == 2 && !navigator.cdiAutoSwitch
            && navigator.loadedLocalizer != nil && (values[.nav1Received] ?? 0) >= 1
            && navigator.target?.leg?.kind == .approach && (navigator.guidance?.distance ?? 99) < 15
        let cdiFlash = cdiReminder && Int(now.timeIntervalSinceReferenceDate * 2) % 2 == 0
        button(Self.cdiArea, "CDI", sourceName,
               highlight: cdiFlash ? .black : sourceColor,
               bg: cdiFlash ? amber : .black.opacity(0.85),
               border: cdiReminder ? amber : .gray)
        button(Self.obsArea, navigator.suspended ? "SUSP" : "OBS",
               navigator.suspended ? "UNSUSP" : (navigator.obsCourse != nil ? "ON" : "OFF"),
               highlight: navigator.obsCourse != nil || navigator.suspended ? green : .white)
        button(Self.menuArea, "PFD", "MENU", highlight: showMenu ? cyan : .white)
    }

    /// Barometric or Radio minimums: cyan (magenta when Temp Comped), white within 100 ft, yellow at/below.
    private func drawMinimums(_ context: GraphicsContext) {
        let effMin = effectiveMinimums
        guard effMin > 0, let altitude = values[.altitude] else {
            let rect = CGRect(x: 920, y: 306, width: 112, height: 32)
            fill(context, rect, .black.opacity(0.65))
            context.stroke(Path(rect), with: .color(Color(white: 0.35)), lineWidth: 1)
            text(context, "MIN OFF", at: CGPoint(x: rect.midX, y: rect.midY), size: 14, color: .gray)
            return
        }
        let refAlt = minimumsRA ? (values[.radioAltitude] ?? altitude) : altitude
        let above = refAlt - Double(effMin)
        let color: Color = above <= 0 ? .yellow : (above <= 100 ? .white : (isMinimumsTempComped ? magenta : cyan))
        let rect = CGRect(x: 916, y: 306, width: 120, height: 32)
        fill(context, rect, .black.opacity(0.85))
        context.stroke(Path(rect), with: .color(color), lineWidth: 1)
        let prefix = isMinimumsTempComped ? "❄BARO" : (minimumsRA ? "RA" : "BARO")
        text(context, "\(prefix) \(effMin)", at: CGPoint(x: rect.midX, y: rect.midY), size: 14, color: color)
        if above <= 0 && (values[.groundSpeed] ?? 0) > 30 {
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

    // MARK: - Helpers

    func wrapped(_ degrees: Double) -> Double {
        (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
    }

    func degrees(_ value: Double) -> String {
        let whole = Int(wrapped(value).rounded()) % 360
        return String(format: "%03d°", whole == 0 ? 360 : whole)
    }

    func whole(_ value: Double?) -> String {
        value.map { "\(Int($0.rounded()))" } ?? "---"
    }

    func box(_ context: GraphicsContext, label: String, value: String,
                     in rect: CGRect, color: Color) {
        fill(context, rect, .black)
        context.stroke(Path(rect), with: .color(color), lineWidth: 1)
        text(context, label, at: CGPoint(x: rect.midX, y: rect.minY + 12), size: 13, color: color)
        text(context, value, at: CGPoint(x: rect.midX, y: rect.maxY - 13), size: 17, color: color)
    }

    func readout(_ context: GraphicsContext, _ string: String, tip: CGPoint, width: Double,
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

    func flag(_ context: GraphicsContext, _ string: String, at point: CGPoint) {
        let resolved = context.resolve(Text(string).font(.system(size: 24, weight: .bold))
            .foregroundColor(.white))
        let measured = resolved.measure(in: Self.size)
        fill(context, CGRect(x: point.x - measured.width / 2 - 8, y: point.y - measured.height / 2 - 4,
                             width: measured.width + 16, height: measured.height + 8), .red)
        context.draw(resolved, at: point)
    }

    func fill(_ context: GraphicsContext, _ rect: CGRect, _ color: Color) {
        context.fill(Path(rect), with: .color(color))
    }

    func circle(_ context: GraphicsContext, _ center: CGPoint, radius: Double) {
        context.stroke(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                              width: radius * 2, height: radius * 2)),
                       with: .color(.white), lineWidth: 2)
    }

    func triangle(_ context: GraphicsContext, _ a: CGPoint, _ b: CGPoint, _ c: CGPoint,
                          _ color: Color) {
        var path = Path()
        path.move(to: a)
        path.addLine(to: b)
        path.addLine(to: c)
        path.closeSubpath()
        context.fill(path, with: .color(color))
    }

    func line(_ context: GraphicsContext, _ from: CGPoint, _ to: CGPoint,
                      width: Double, color: Color = .white) {
        var path = Path()
        path.move(to: from)
        path.addLine(to: to)
        context.stroke(path, with: .color(color), lineWidth: width)
    }

    func text(_ context: GraphicsContext, _ string: String, at point: CGPoint,
                      size: Double, color: Color = .white) {
        context.draw(Text(string).font(.system(size: size, weight: .semibold, design: .monospaced))
            .foregroundColor(color), at: point)
    }
}
