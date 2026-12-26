import SwiftUI

/// Shared GFC 500 autopilot actions used by both `ControlsView` and `CompactGFC500Bar`.
@MainActor
struct GFC500Actions {
    let values: [DataRef: Double]
    let isLive: Bool
    let gfc: GFC500Status
    let set: (DataRef, Double) -> Void
    let press: (XCommand) -> Void
    let levelAction: () -> Void
    let nudgeAction: (Double) -> Void

    func isOn(_ ref: DataRef, _ level: Double = 1) -> Bool {
        isLive && (values[ref] ?? 0) >= level
    }

    func stepHeading(_ delta: Double, haptics: Bool = false) {
        guard let bug = values[.headingBug] else { return }
        set(.headingBug, (bug.rounded() + delta + 360).truncatingRemainder(dividingBy: 360))
        if haptics { CockpitHaptics.knobDetent(coarse: abs(delta) >= 10) }
    }

    func syncHeading(haptics: Bool = false) {
        if gfc.trackMode, let trk = values[.groundTrack], (values[.groundSpeed] ?? 0) > 15 {
            set(.headingBug, trk.rounded())
        } else if let h = values[.heading] {
            set(.headingBug, h.rounded())
        }
        if haptics { CockpitHaptics.modeEngage() }
    }

    func stepAltitude(_ delta: Double, haptics: Bool = false) {
        guard let selected = values[.selectedAltitude] else { return }
        set(.selectedAltitude, max(0, (selected / 100).rounded() * 100 + delta))
        if haptics { CockpitHaptics.knobDetent(coarse: abs(delta) >= 1000) }
    }

    func syncAltitude(haptics: Bool = false) {
        if let a = values[.altitude] {
            set(.selectedAltitude, (a / 100).rounded() * 100)
        }
        if haptics { CockpitHaptics.modeEngage() }
    }

    func engageIAS() {
        if !isOn(.speedMode, 2), let ias = values[.airspeed], ias > 40 {
            let profile = AircraftProfile.current
            let vne = (values[.vne] ?? 0) > 80 ? (values[.vne] ?? profile.vne) : profile.vne
            set(.selectedAirspeed, XPlaneLink.clampIAS(ias.rounded(), vne: vne, minKt: profile.uspMinKt))
        }
        press(.indicatedAirspeed)
    }

    func engageVS() {
        let wasVS = isOn(.vsMode, 2)
        press(.verticalSpeed)
        if !wasVS {
            let curVS = ((values[.verticalSpeed] ?? 0) / 100).rounded() * 100
            let targetVS = XPlaneLink.clampVS(curVS)
            set(.selectedVerticalSpeed, targetVS)
            let setFn = set
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(75))
                setFn(.selectedVerticalSpeed, targetVS)
            }
        }
    }

    func level() {
        levelAction()
    }

    func pitchNudge(_ delta: Double) {
        nudgeAction(delta)
    }
}

/// Reusable draggable GFC 500 vertical pitch wheel (drag UP = NOSE DN, drag DOWN = NOSE UP).
struct GFCPitchWheel: View {
    var compact: Bool = false
    let nudge: (Double) -> Void
    @State private var wheelClicks = 0

    var body: some View {
        let width: CGFloat = compact ? 60 : 68
        let btnHeight: CGFloat = compact ? 24 : 26
        let wheelHeight: CGFloat = compact ? 40 : 48
        let ribCount = compact ? 4 : 5
        let ribWidth: CGFloat = compact ? 38 : 44
        let stepPx: CGFloat = compact ? 13 : 14
        let corner: CGFloat = compact ? 7 : 8

        VStack(spacing: 3) {
            Button { nudge(-1); CockpitHaptics.knobDetent() } label: {
                Text("DN ▲")
                    .font(compact ? .system(size: 10, weight: .bold) : .caption.bold())
                    .frame(width: width, height: btnHeight)
                    .background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)

            VStack(spacing: compact ? 3 : 4) {
                ForEach(0..<ribCount, id: \.self) { _ in
                    Capsule().fill(Color(white: compact ? 0.48 : 0.45)).frame(width: ribWidth, height: 3)
                }
            }
            .frame(width: width, height: wheelHeight)
            .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: corner))
            .overlay {
                RoundedRectangle(cornerRadius: corner).stroke(Color.gray.opacity(0.6), lineWidth: 1)
            }
            .gesture(DragGesture(minimumDistance: compact ? 5 : 6)
                .onChanged { drag in
                    // Dragging DOWN is positive translation.height => NOSE UP (+1).
                    let total = Int(drag.translation.height / stepPx)
                    let clicks = total - wheelClicks
                    if clicks != 0 {
                        wheelClicks = total
                        nudge(Double(clicks))
                        CockpitHaptics.knobDetent()
                    }
                }
                .onEnded { _ in wheelClicks = 0 })

            Button { nudge(1); CockpitHaptics.knobDetent() } label: {
                Text("UP ▼")
                    .font(compact ? .system(size: 10, weight: .bold) : .caption.bold())
                    .frame(width: width, height: btnHeight)
                    .background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
        }
    }
}

/// Autopilot (GFC 500 + Yoke Strip), Audio Panel (PMA1000BT), Radios (COM1/2 & NAV1/2),
/// and Transponder (GTX 345), for one iPad, Mac, or a second iPad beside the PFD.
struct ControlsView: View {
    @ObservedObject var navigator: Navigator
    @EnvironmentObject private var rsg: RealSimGearGFC500
    @EnvironmentObject private var atc: ATCEngine
    @Environment(\.cockpitLink) private var cockpitLink
    let level: () -> Void
    let nudge: (Double) -> Void
    var gfc: GFC500Status = GFC500Status()
    var toggleTrack: () -> Void = {}
    var toggleESP: () -> Void = {}
    var setESPInterrupted: (Bool) -> Void = { _ in }
    var toggleVFR: () -> Void = {}
    var onReconnect: (() -> Void)? = nil
    let values: [DataRef: Double]
    let isLive: Bool
    var identUntil: Date? = nil
    var topPadding: CGFloat = 50
    /// When false, the panel is shown standalone (Mac Controls window, iPad Controls screen).
    var fitted: Bool = true
    let set: (DataRef, Double) -> Void
    let press: (XCommand) -> Void

    /// Unscaled faceplate size that keeps both rotary columns from squeezing.
    /// Each rotary needs four 44 pt keys, HStack spacing, and a value label.
    private static let gmcFaceplateDesignWidth: CGFloat = 928
    private static let gmcFaceplateDesignHeight: CGFloat = 148

    @State private var radioBank = 1  // 1: COM1/NAV1, 2: COM2/NAV2
    @State private var apDiscHoldStart: Date?
    @AppStorage(SettingKey.displayBrightness) private var brightness = 1.0
    @AppStorage(SettingKey.com833) private var com833 = false
    @AppStorage(SettingKey.host) private var host = ""

    private var actions: GFC500Actions {
        GFC500Actions(
            values: values,
            isLive: isLive,
            gfc: gfc,
            set: set,
            press: press,
            levelAction: level,
            nudgeAction: nudge
        )
    }

    var body: some View {
        GeometryReader { geo in
            let narrow = geo.size.width < 700
            ScrollView(geo.size.height < 640 || narrow ? .vertical : []) {
                VStack(spacing: narrow ? 8 : 12) {
                    if !isLive {
                        HStack(spacing: 12) {
                            Text("NO DATA FROM X-PLANE")
                                .font(.headline)
                            Button("Reconnect") {
                                if let onReconnect {
                                    onReconnect()
                                } else {
                                    cockpitLink?.start(host: host)
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.white)
                            .foregroundStyle(.black)
                            .controlSize(.small)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.red, in: RoundedRectangle(cornerRadius: 8))
                    }
                    if rsg.physicalReplacesOnScreen {
                        hardwareAPStandbyStrip
                    } else {
                        autopilot(availableWidth: geo.size.width)
                            .disabled(!isLive)
                    }
                    audio
                        .disabled(!isLive)
                    if narrow {
                        radios.disabled(!isLive)
                        transponder.disabled(!isLive)
                    } else {
                        HStack(alignment: .top, spacing: 12) {
                            radios.disabled(!isLive)
                            transponder.disabled(!isLive)
                        }
                    }
                }
                .padding(.top, topPadding)
                .padding([.horizontal, .bottom], narrow ? 10 : 14)
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(.white)
        .overlay {
            Color.black.opacity(max(0, 1.0 - brightness) * 0.7).allowsHitTesting(false)
        }
    }

    private func on(_ ref: DataRef, _ level: Double = 1) -> Bool {
        actions.isOn(ref, level)
    }

    /// Compact GI 275 Standby + RealSimGear GFC 500 status & Yoke strip when using physical GFC 500 hardware.
    private var hardwareAPStandbyStrip: some View {
        HStack(spacing: 12) {
            GI275View(navigator: navigator, values: values, isLive: isLive, set: set,
                      gfc: gfc, toggleESP: toggleESP)
                .frame(width: 250, height: 250)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12).stroke(Color(white: 0.3), lineWidth: 1)
                }

            panel("REALSIMGEAR GFC 500 · HARDWARE") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Circle().fill(rsg.isConnected ? Color.green : Color.orange).frame(width: 10, height: 10)
                        Text(rsg.statusText).font(.subheadline.bold())
                            .foregroundStyle(rsg.isConnected ? .green : .orange)
                        Spacer()
                        if !rsg.isConnected {
                            Button("Connect") { rsg.scanAndConnect() }
                                .buttonStyle(.borderedProminent).controlSize(.small)
                        }
                    }
                    Text("Physical GFC 500 active — on-screen AP replaced by GI 275 Standby.")
                        .font(.caption).foregroundStyle(.gray)
                    HStack(spacing: 8) {
                        Button { press(.apDisconnect) } label: {
                            Text("AP DISC").font(.headline).frame(maxWidth: .infinity, minHeight: 46)
                                .background(Color.red.opacity(0.85), in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain)
                        Button { press(.goAround) } label: {
                            Text("GA").font(.headline).frame(maxWidth: .infinity, minHeight: 46)
                                .background(Color(white: 0.24), in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain)
                    }
                    .disabled(!isLive)
                }
            }
        }
    }

    // MARK: - GFC 500 / GMC 507 Autopilot (AFMS Fig. 7-3 Exact Faceplate + Yoke Strip)

    private func autopilot(availableWidth: CGFloat) -> some View {
        panel("GARMIN GFC 500 · GMC 507") {
            gmcFaceplateFitting(availableWidth: availableWidth)
            yokeStrip
        }
    }

    /// Standalone narrow Mac windows scale the GMC 507 faceplate instead of squeezing the rotary columns.
    /// Fitted iPad / Mac Quad layouts keep the existing unscaled faceplate.
    @ViewBuilder
    private func gmcFaceplateFitting(availableWidth: CGFloat) -> some View {
        if !fitted && availableWidth < 680 {
            GeometryReader { geo in
                let scale = min(1, geo.size.width / Self.gmcFaceplateDesignWidth)
                gmcFaceplate
                    .frame(width: Self.gmcFaceplateDesignWidth, height: Self.gmcFaceplateDesignHeight)
                    .scaleEffect(scale, anchor: .top)
                    .frame(width: geo.size.width, height: Self.gmcFaceplateDesignHeight * scale, alignment: .top)
            }
            .frame(height: Self.gmcFaceplateDesignHeight * min(1, availableWidth / Self.gmcFaceplateDesignWidth))
        } else {
            gmcFaceplate
        }
    }

    private var gmcFaceplate: some View {
        HStack(alignment: .center, spacing: 8) {
            // Col 1: HDG / TRK rotary knob (PUSH SYNC) + HDG key beneath
            VStack(spacing: 6) {
                rotaryControl(
                    title: gfc.trackMode ? "TRK" : "HDG / TRK",
                    value: values[.headingBug].map { String(format: "%03.0f°", $0 == 0 ? 360 : $0) } ?? "---",
                    syncLabel: "PUSH SYNC",
                    sync: { actions.syncHeading() },
                    coarseStep: { delta in actions.stepHeading(delta * 10) },
                    fineStep: { delta in actions.stepHeading(delta) }
                )
                gmcKey("HDG", lit: on(.headingMode, 2) && !gfc.trackMode && !gfc.lvlActive) { press(.heading) }
            }
            .frame(maxWidth: .infinity)

            // Col 2: Vertical lateral stack — APR / NAV / TRK (GMC 507 Fig. 7-3)
            VStack(spacing: 6) {
                gmcKey("APR", lit: on(.approachMode, 2) || on(.glideslopeMode, 2),
                       armed: values[.approachMode] == 1 || values[.glideslopeMode] == 1) { press(.approach) }
                gmcKey("NAV", lit: on(.navMode, 2) || on(.gpsMode, 2) || on(.backCourseMode, 2),
                       armed: values[.navMode] == 1 || values[.gpsMode] == 1 || values[.backCourseMode] == 1) { press(.nav) }
                gmcKey("TRK", lit: gfc.trackMode && on(.headingMode, 2)) { toggleTrack() }
            }
            .frame(width: 82)

            // Col 3: 2x2 Center block — AP + Blue white-bordered LVL (top), FD + YD (bottom)
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    gmcKey("AP", lit: on(.autopilot)) { press(.autopilot) }
                    Button(action: { actions.level() }) {
                        VStack(spacing: 2) {
                            gmcTriangle(lit: gfc.lvlActive, armed: false)
                            Text("LVL").font(.headline.bold()).foregroundStyle(.white)
                        }
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .background(Color(red: 0.06, green: 0.36, blue: 0.86), in: RoundedRectangle(cornerRadius: 7))
                        .overlay {
                            RoundedRectangle(cornerRadius: 7).stroke(Color.white, lineWidth: 1.8)
                        }
                    }
                    .buttonStyle(.plain)
                }
                HStack(spacing: 6) {
                    // Real GFC 500 ignores FD press while AP servos are engaged.
                    gmcKey("FD", lit: on(.director)) { if !on(.autopilot) { press(.flightDirector) } }
                    gmcKey("YD", lit: on(.yawDamper)) { press(.yawDamper) }
                }
            }
            .frame(width: 158)

            // Vertical white bezel divider + Trim-Style Pitch Wheel (DN ▲ / UP ▼)
            Rectangle().fill(Color.white.opacity(0.35)).frame(width: 1.5, height: 140)
            GFCPitchWheel(compact: false, nudge: { actions.pitchNudge($0) })

            // Col 5: Vertical pitch stack — IAS / VNAV / VS (GMC 507 Fig. 7-3)
            VStack(spacing: 6) {
                gmcKey("IAS", lit: on(.speedMode, 2)) { actions.engageIAS() }
                gmcKey("VNAV", lit: navigator.vnavCoupled || navigator.vnavAltCaptured != nil,
                       armed: navigator.vnavArmed && !navigator.vnavCoupled && navigator.vnavAltCaptured == nil) {
                    navigator.toggleVNAV()
                }
                gmcKey("VS", lit: on(.vsMode, 2)) { actions.engageVS() }
            }
            .frame(width: 82)

            // Col 6: ALT SEL rotary knob (PUSH SYNC) + ALT key beneath
            VStack(spacing: 6) {
                rotaryControl(
                    title: "ALT SEL",
                    value: values[.selectedAltitude].map { String(format: "%.0f ft", $0) } ?? "---",
                    syncLabel: "PUSH SYNC",
                    sync: { actions.syncAltitude() },
                    coarseStep: { delta in actions.stepAltitude(delta * 1000) },
                    fineStep: { delta in actions.stepAltitude(delta * 100) }
                )
                gmcKey("ALT", lit: on(.altitudeMode, 2) && !gfc.lvlActive, armed: values[.altitudeMode] == 1) { press(.altitude) }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var yokeStrip: some View {
        HStack(spacing: 8) {
            Text(apDiscHoldStart != nil ? "HOLD 5s · ESP" : "AP DISC (Yoke)")
                .font(.subheadline.bold())
                .foregroundStyle(.white)
                .frame(width: 148, height: 44)
                .background(apDiscHoldStart != nil ? Color.orange : Color(red: 0.72, green: 0.12, blue: 0.12),
                            in: RoundedRectangle(cornerRadius: 8))
                .contentShape(RoundedRectangle(cornerRadius: 8))
                .accessibilityAddTraits(.isButton)
                .onLongPressGesture(minimumDuration: 5.0, perform: {
                    apDiscHoldStart = nil
                    setESPInterrupted(false)
                    if gfc.espEnabled {
                        toggleESP()
                        CockpitAudio.shared.playChime()
                    }
                }, onPressingChanged: { pressing in
                    if pressing {
                        apDiscHoldStart = Date()
                        CockpitHaptics.modeEngage()
                        press(.apDisconnect)
                        setESPInterrupted(true)
                    } else {
                        apDiscHoldStart = nil
                        setESPInterrupted(false)
                    }
                })

            key("GA", lit: on(.togaStatus)) { press(.goAround) }
                .frame(width: 78, height: 44)

            // Yoke Push-to-Talk (Tap to Talk / Tap to Send — never conflicts with ScrollView)
            Button {
                CockpitHaptics.softkeyTap()
                atc.handlePTTPress()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: atc.isListeningMic ? "mic.fill" : "mic")
                        .font(.caption.bold())
                    Text(atc.isListeningMic ? "TX" : "PTT")
                        .font(.subheadline.bold())
                }
                .foregroundStyle(.white)
                .frame(width: 74, height: 44)
                .background(atc.isListeningMic ? Color.red : Color.blue.opacity(0.85), in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)

            Button(action: toggleESP) {
                let espText = gfc.espActiveReason.map { "ESP \($0)" } ?? (gfc.espEnabled ? "ESP ON" : "ESP OFF")
                let bg: Color = gfc.espActiveReason != nil ? .green
                    : (gfc.espEnabled ? Color(white: 0.22) : Color.orange.opacity(0.85))
                let fg: Color = gfc.espActiveReason != nil || !gfc.espEnabled ? .black : .green
                Text(espText)
                    .font(.caption.bold())
                    .foregroundStyle(fg)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
                    .background(bg, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)

            Spacer()

            Text(target).font(.title3.monospacedDigit()).foregroundStyle(.cyan)
        }
    }

    private func gmcTriangle(lit: Bool, armed: Bool) -> some View {
        let color: Color = lit ? .green : (armed ? .white : Color(white: 0.32))
        return Text("▼")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(color)
    }

    private func gmcKey(_ title: String, lit: Bool, armed: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                gmcTriangle(lit: lit, armed: armed)
                Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.6)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Color(white: 0.19), in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7).stroke(Color.white.opacity(0.18), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
    }

    private var target: String {
        if gfc.lvlActive { return "LVL · 0° / 0 FPM" }
        if on(.togaStatus) { return (values[.groundSpeed] ?? 0) < 35 ? "TO +7°" : "GA +7°" }
        if navigator.vnavAltCaptured != nil {
            return String(format: "ALTV %.0f ft", navigator.vnavAltCaptured ?? 0)
        }
        if navigator.vnavCoupled {
            return String(format: "VNAV %+.0f fpm", values[.selectedVerticalSpeed] ?? 0)
        }
        if on(.vsMode, 2) { return String(format: "VS %+.0f fpm", values[.selectedVerticalSpeed] ?? 0) }
        if on(.speedMode, 2) { return String(format: "IAS %.0f kt", values[.selectedAirspeed] ?? 0) }
        if on(.altitudeMode, 2) {
            let held = values[.altitudeHoldFt] ?? values[.altitude] ?? 0
            let altSel = values[.selectedAltitude] ?? held
            if abs(altSel - held) > 150 {
                return String(format: "ALT %.0f · %.0f ARMED (VS/IAS)", (held / 10).rounded() * 10, altSel)
            }
            return String(format: "ALT %.0f ft", (held / 10).rounded() * 10)
        }
        if gfc.trackMode, let bug = values[.headingBug] {
            return String(format: "TRK %03.0f°", bug == 0 ? 360 : bug)
        }
        return ""
    }

    // MARK: - PMA1000BT Audio Panel (with live O / M / I Marker Lights)

    private var audio: some View {
        panel("PMA1000BT AUDIO") {
            HStack(spacing: 8) {
                key("MIC 1", lit: isLive && values[.micSelect] == 6) {
                    set(.micSelect, 6)
                    set(.listenCom1, 1)
                }
                key("MIC 2", lit: isLive && values[.micSelect] == 7) {
                    set(.micSelect, 7)
                    set(.listenCom2, 1)
                }
                Divider().frame(height: 40)
                ForEach(Self.sources, id: \.0) { name, ref in
                    key(name, lit: on(ref)) { set(ref, on(ref) ? 0 : 1) }
                }
                Divider().frame(height: 40)
                // Live Marker Beacon annunciators + HI/LO sens
                HStack(spacing: 4) {
                    markerLamp("O", lit: on(.outerMarker), color: .cyan)
                    markerLamp("M", lit: on(.middleMarker), color: .yellow)
                    markerLamp("I", lit: on(.innerMarker), color: .white)
                }
                key(on(.markerSens) ? "HI" : "LO", lit: on(.markerSens)) {
                    set(.markerSens, on(.markerSens) ? 0 : 1)
                }
                .frame(width: 54)
            }
        }
    }

    private func markerLamp(_ letter: String, lit: Bool, color: Color) -> some View {
        Text(letter).font(.headline.bold())
            .foregroundStyle(lit ? .black : .gray)
            .frame(width: 30, height: 36)
            .background(lit ? color : Color(white: 0.16), in: Circle())
            .overlay {
                Circle().stroke(Color.gray.opacity(0.6), lineWidth: 1)
            }
    }

    private static let sources: [(String, DataRef)] = [
        ("COM 1", .listenCom1), ("COM 2", .listenCom2), ("NAV 1", .listenNav1),
        ("NAV 2", .listenNav2), ("DME", .listenDME), ("MKR", .listenMarker)]

    // MARK: - Radios (COM1/NAV1 & COM2/NAV2)

    private var radios: some View {
        panel(radioBank == 1 ? "COM 1 / NAV 1" : "COM 2 / NAV 2") {
            HStack(spacing: 6) {
                key("COM 1 / NAV 1", lit: radioBank == 1) { radioBank = 1 }
                key("COM 2 / NAV 2", lit: radioBank == 2) { radioBank = 2 }
            }
            if radioBank == 1 {
                radio("COM1", active: .com1Active, standby: .com1Standby, divisor: 1000, digits: 3,
                      swap: .swapCom1, coarse: 1000, fine: 1, range: 118000...136990, isCom: true)
                Divider()
                radio("NAV1", active: .nav1Active, standby: .nav1Standby, divisor: 100, digits: 2,
                      swap: .swapNav1, coarse: 100, fine: 5, range: 10800...11795, isCom: false)
            } else {
                radio("COM2", active: .com2Active, standby: .com2Standby, divisor: 1000, digits: 3,
                      swap: .swapCom2, coarse: 1000, fine: 1, range: 118000...136990, isCom: true)
                Divider()
                radio("NAV2", active: .nav2Active, standby: .nav2Standby, divisor: 100, digits: 2,
                      swap: .swapNav2, coarse: 100, fine: 5, range: 10800...11795, isCom: false)
            }
        }
    }

    private func radio(_ name: String, active: DataRef, standby: DataRef, divisor: Double, digits: Int,
                       swap: XCommand, coarse: Int, fine: Int, range: ClosedRange<Int>, isCom: Bool) -> some View {
        func shown(_ ref: DataRef) -> String {
            values[ref].map { String(format: "%.\(digits)f", $0 / divisor) } ?? "---"
        }
        func tune(_ megahertz: Int, _ kilohertzStep: Int) {
            guard let value = values[standby] else { return }
            let current = Int(value.rounded())
            if isCom {
                if megahertz != 0 {
                    var whole = current / 1000 + megahertz
                    if whole > 136 { whole = 118 }
                    if whole < 118 { whole = 136 }
                    let candidate = whole * 1000 + (current % 1000)
                    let snapped = ComChannel.step(khz: candidate, by: 0, is833: com833)
                    set(standby, Double(snapped))
                } else if kilohertzStep != 0 {
                    let next = ComChannel.step(khz: current, by: kilohertzStep, is833: com833)
                    set(standby, Double(next))
                }
            } else {
                var whole = current / coarse + megahertz
                let low = range.lowerBound / coarse, high = range.upperBound / coarse
                if whole > high { whole = low }
                if whole < low { whole = high }
                let part = ((current % coarse + kilohertzStep) % coarse + coarse) % coarse
                set(standby, Double(whole * coarse + part))
            }
        }
        return VStack(spacing: 8) {
            HStack {
                Text(name).font(.headline).foregroundStyle(.gray)
                Text(shown(active)).foregroundStyle(.green)
                Spacer()
                key("⇄", lit: false) { press(swap) }.frame(width: 64)
                Spacer()
                Text(shown(standby)).foregroundStyle(.cyan)
            }
            .font(.title2.monospacedDigit())
            HStack(spacing: 8) {
                key("MHz −", lit: false) { tune(-1, 0) }
                key("MHz +", lit: false) { tune(1, 0) }
                key("kHz −", lit: false) { tune(0, -fine) }
                key("kHz +", lit: false) { tune(0, fine) }
            }
        }
    }

    // MARK: - GTX 345 Transponder

    private var transponder: some View {
        panel("GARMIN GTX 345") {
            GTX345Panel(values: values, isLive: isLive, identUntil: identUntil,
                        compact: true, set: set, press: press, toggleVFR: toggleVFR)
                .frame(minHeight: 300)
        }
    }

    // MARK: - Pieces

    private func panel(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.caption.bold()).foregroundStyle(.gray)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 12))
    }

    private func key(_ title: String, lit: Bool, armed: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            CockpitHaptics.softkeyTap()
            action()
        } label: {
            VStack(spacing: 4) {
                // Captured (green) takes priority over armed (white) — e.g. LOC captured while GS still armed!
                Capsule().fill(lit ? .green : (armed ? .white : Color(white: 0.3))).frame(width: 24, height: 4)
                Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.55)
            }
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    private func rotaryControl(title: String, value: String, syncLabel: String,
                               sync: @escaping () -> Void,
                               coarseStep: @escaping (Double) -> Void,
                               fineStep: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 4) {
            key("≪", lit: false) { coarseStep(-1) }.frame(width: 44)
            key("−", lit: false) { fineStep(-1) }.frame(width: 44)
            VStack(spacing: 1) {
                Text(title).font(.caption2).foregroundStyle(.gray)
                Text(value).font(.headline.monospacedDigit()).foregroundStyle(.cyan)
                Text(syncLabel).font(.system(size: 9)).foregroundStyle(.gray)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture(perform: sync)
            .cockpitTip(DualKnobSwitchTip(), arrowEdge: .top)
            key("+", lit: false) { fineStep(1) }.frame(width: 44)
            key("≫", lit: false) { coarseStep(1) }.frame(width: 44)
        }
    }
}
