import SwiftUI
import AudioToolbox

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
    @AppStorage(SettingKey.vr) var vr = 70
    @AppStorage(SettingKey.vx) var vx = 78
    @AppStorage(SettingKey.vy) var vy = 101
    @AppStorage(SettingKey.vg) var vg = 88
    @AppStorage(SettingKey.vref) var vref = 80
    @AppStorage(SettingKey.minimums) var minimums = 0
    @AppStorage(SettingKey.minimumsRA) var minimumsRA = false
    @AppStorage(SettingKey.pfdSkyPointer) var skyPointer = true
    @AppStorage(SettingKey.pfdTwoCueFD) var twoCueFD = false
    @AppStorage(SettingKey.pfdHsiArc) var hsiArc = false
    @AppStorage("pfdHsiMap") var hsiMap = false
    @AppStorage(SettingKey.pfdBaroHpa) var baroHpa = false
    @AppStorage(SettingKey.pfdBaroPreset) var baroPreset = 29.92
    @AppStorage("pfdWindStyle") var windStyle = 1 // 1: arrow+spd+dir, 2: head/xwind, 3: off
    @AppStorage("pfdTempMode") var tempMode = 0   // 0: OAT, 1: ISA, 2: DALT
    @AppStorage("pfdShowUTC") var showUTC = false
    @AppStorage("pfdHsiRange") var hsiRange = 15.0
    @AppStorage("pfdReversionary") var reversionary = false
    @AppStorage(SettingKey.displayBrightness) var brightness = 1.0
    @AppStorage(SettingKey.pfdSvtEnabled) var svtEnabled = true
    @AppStorage(SettingKey.pfdSvtTaws) var svtTaws = true
    @AppStorage(SettingKey.pfdSvtRunways) var svtRunways = true
    @AppStorage("pfdSvtSigns") var svtSigns = true
    @AppStorage("pfdSvtPathways") var svtPathways = true
    @AppStorage(SettingKey.pfdSvtFpm) var svtFpm = true
    @AppStorage("pfdSvtHorizonHdg") var svtHorizonHdg = true
    @AppStorage("pfdSvtTraffic") var svtTraffic = true
    @AppStorage(SettingKey.pfdSvt60Fps) var svt60Fps = false
    @AppStorage("pfdInsetMap") var insetMap = false

    @ObservedObject var terrain = TerrainStore.shared
    @ObservedObject var audio = CockpitAudio.shared
    @ObservedObject var glide = SmartGlide.shared
    @State var runways = RunwayDatabase.empty

    @State var leftSetsCourse = false
    @State var rightMode = RightKnob.baro
    @State var bearing = Bearing.off
    @State var bearing2 = Bearing.off
    @State var timerStart: Date?
    @State var timerElapsed: TimeInterval = 0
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
    @State var speedTrend: Double = 0
    @State private var lastLatActive: String?
    @State private var lastVertActive: String?
    @State var latCaptureAt: Date = .distantPast
    @State var vertCaptureAt: Date = .distantPast
    @EnvironmentObject var alerts: AuralAlerts

    static let size = CGSize(width: 1180, height: 820)
    static let leftKnob = CGPoint(x: 96, y: 760)
    static let rightKnob = CGPoint(x: 1084, y: 760)

    enum RightKnob: Int { case baro, altitude, minimums }
    enum Bearing: Int { case off, nav1, nav2, gps }

    // Hit zones on the 1180x820 canvas
    private static let hdgBoxArea = CGRect(x: 454, y: 350, width: 78, height: 48)
    private static let crsBoxArea = CGRect(x: 716, y: 350, width: 78, height: 48)
    private static let altSelArea = CGRect(x: 780, y: 48, width: 104, height: 38)
    private static let baroBoxArea = CGRect(x: 780, y: 304, width: 104, height: 36)
    private static let minBoxArea = CGRect(x: 912, y: 304, width: 124, height: 36)
    private static let tempBoxArea = CGRect(x: 322, y: 358, width: 100, height: 30)
    static let cdiArea = CGRect(x: 782, y: 620, width: 100, height: 50)
    static let standardArea = CGRect(x: 782, y: 556, width: 100, height: 50)
    static let obsArea = CGRect(x: 890, y: 620, width: 100, height: 50)
    static let menuArea = CGRect(x: 890, y: 556, width: 100, height: 50)
    static let timerArea = CGRect(x: 318, y: 556, width: 100, height: 50)
    static let bearingArea = CGRect(x: 318, y: 620, width: 100, height: 50)
    static let bearing2Area = CGRect(x: 210, y: 620, width: 100, height: 50)
    static let hsiModeArea = CGRect(x: 210, y: 556, width: 100, height: 50)
    // Direct tap zones on knob mode labels under each knob
    private static let leftHdgLabelArea = CGRect(x: 42, y: 794, width: 52, height: 26)
    private static let leftCrsLabelArea = CGRect(x: 98, y: 794, width: 52, height: 26)
    private static let rightBaroLabelArea = CGRect(x: 1012, y: 794, width: 48, height: 26)
    private static let rightAltLabelArea = CGRect(x: 1060, y: 794, width: 48, height: 26)
    private static let rightMinLabelArea = CGRect(x: 1108, y: 794, width: 48, height: 26)

    // Bezel step buttons beside knobs (great for Mac mouse clicks & iPad taps)
    static let leftOuterMinus = CGRect(x: 160, y: 722, width: 46, height: 34)
    static let leftOuterPlus = CGRect(x: 212, y: 722, width: 46, height: 34)
    static let leftInnerMinus = CGRect(x: 160, y: 764, width: 46, height: 34)
    static let leftInnerPlus = CGRect(x: 212, y: 764, width: 46, height: 34)
    static let leftSyncBtn = CGRect(x: 266, y: 742, width: 72, height: 38)

    static let rightOuterMinus = CGRect(x: 922, y: 722, width: 46, height: 34)
    static let rightOuterPlus = CGRect(x: 974, y: 722, width: 46, height: 34)
    static let rightInnerMinus = CGRect(x: 922, y: 764, width: 46, height: 34)
    static let rightInnerPlus = CGRect(x: 974, y: 764, width: 46, height: 34)
    static let rightSyncBtn = CGRect(x: 842, y: 742, width: 72, height: 38)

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
            runways = await NavLibrary.runways()
        }
        .onChange(of: values[.airspeed]) { _, newSpeed in updateSpeedTrend(newSpeed) }
        .onAppear { alerts.visiblePFDs += 1 }
        .onDisappear { alerts.visiblePFDs -= 1 }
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
                .accessibilityElement()
                .accessibilityLabel("Primary flight display")
                .accessibilityValue(PanelDescription.flight(values, isLive: isLive))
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
    var effectiveMinimums: Int { AuralAlerts.effectiveMinimums(navigator) }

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

    func tap(_ point: CGPoint, scale: Double = 1.0) {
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

    func draw(_ context: GraphicsContext, now: Date) {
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

    func chevron(_ context: GraphicsContext, at y: Double, pointingDown: Bool) {
        let dir = pointingDown ? 1.0 : -1.0
        var path = Path()
        path.move(to: CGPoint(x: -44, y: y - dir * 18))
        path.addLine(to: CGPoint(x: 0, y: y))
        path.addLine(to: CGPoint(x: 44, y: y - dir * 18))
        context.stroke(path, with: .color(.red), lineWidth: 5)
    }
}
