import SwiftUI

// MARK: - Compact GFC 500 + Quick Radio / Transponder Dock
// Built specifically for the 890 x 214 pt lower deck of iPhone Duo Stack (GTN 650Xi + GFC 500),
// Flex Tabletop Pose, and the folded Cover Screen's GFC 500 tab.

struct CompactGFC500Bar: View {
    @ObservedObject var navigator: Navigator
    @EnvironmentObject private var atc: ATCEngine
    let level: () -> Void
    let nudge: (Double) -> Void
    let values: [DataRef: Double]
    let isLive: Bool
    var identUntil: Date? = nil
    let set: (DataRef, Double) -> Void
    let press: (XCommand) -> Void

    @State private var wheelClicks = 0
    @State private var showRadioDrawer = false
    @State private var squawkEntry = ""
    @AppStorage(SettingKey.displayBrightness) private var brightness = 1.0

    private func on(_ ref: DataRef, _ level: Double = 1) -> Bool {
        isLive && (values[ref] ?? 0) >= level
    }

    private func turnHeading(_ delta: Double) {
        guard let bug = values[.headingBug] else { return }
        set(.headingBug, (bug.rounded() + delta + 360).truncatingRemainder(dividingBy: 360))
        CockpitHaptics.knobDetent(coarse: abs(delta) >= 10)
    }

    private func turnAlt(_ delta: Double) {
        guard let sel = values[.selectedAltitude] else { return }
        set(.selectedAltitude, max(0, (sel / 100).rounded() * 100 + delta))
        CockpitHaptics.knobDetent(coarse: abs(delta) >= 1000)
    }

    private var targetText: String {
        if navigator.vnavAltCaptured != nil {
            return String(format: "ALTV %.0f", navigator.vnavAltCaptured ?? 0)
        }
        if navigator.vnavCoupled {
            return String(format: "VNAV %+.0f", values[.selectedVerticalSpeed] ?? 0)
        }
        if on(.vsMode, 2) { return String(format: "VS %+.0f", values[.selectedVerticalSpeed] ?? 0) }
        if on(.speedMode, 2) { return String(format: "IAS %.0f", values[.selectedAirspeed] ?? 0) }
        if on(.altitudeMode, 2) {
            let held = values[.altitudeHoldFt] ?? values[.altitude] ?? 0
            let altSel = values[.selectedAltitude] ?? held
            if abs(altSel - held) > 150 {
                return String(format: "ALT %.0f · %.0f ARMED", (held / 10).rounded() * 10, altSel)
            }
            return String(format: "ALT %.0f", (held / 10).rounded() * 10)
        }
        return isLive ? "STBY" : "NO X-PLANE"
    }

    private var identLit: Bool {
        on(.transponderIdent) || (identUntil.map { Date() < $0 } ?? false)
    }

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.width < 660
            VStack(spacing: 6) {
                if compact {
                    compactStackedBody
                } else {
                    wideHorizontalBody
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(white: 0.10), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(white: 0.24), lineWidth: 1))
        }
        .foregroundStyle(.white)
        .disabled(!isLive)
        .overlay(Color.black.opacity(max(0, 1.0 - brightness) * 0.7).allowsHitTesting(false))
        .sheet(isPresented: $showRadioDrawer) {
            radioTransponderSheet
        }
    }

    // MARK: - Wide Unfolded Deck (890 x ~214 pt)

    private var wideHorizontalBody: some View {
        VStack(spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                // Left block: HDG rotary + HDG/NAV/APR
                VStack(spacing: 5) {
                    miniRotary(
                        title: "HDG",
                        value: values[.headingBug].map { String(format: "%03.0f°", $0 == 0 ? 360 : $0) } ?? "---",
                        sync: { if let h = values[.heading] { set(.headingBug, h.rounded()); CockpitHaptics.modeEngage() } },
                        coarse: { turnHeading($0 * 10) },
                        fine: { turnHeading($0) }
                    )
                    HStack(spacing: 5) {
                        apKey("HDG", lit: on(.headingMode, 2)) { press(.heading) }
                        apKey("NAV", lit: on(.navMode, 2) || on(.gpsMode, 2),
                              armed: values[.navMode] == 1 || values[.gpsMode] == 1) { press(.nav) }
                        apKey("APR", lit: on(.approachMode, 2) || on(.glideslopeMode, 2),
                              armed: values[.approachMode] == 1 || values[.glideslopeMode] == 1) { press(.approach) }
                    }
                }
                .frame(maxWidth: .infinity)

                // Center-left: AP / FD / YD / Blue LVL
                VStack(spacing: 5) {
                    HStack(spacing: 5) {
                        apKey("AP", lit: on(.autopilot), engage: true) { press(.autopilot) }
                        apKey("FD", lit: on(.director)) { if !on(.autopilot) { press(.flightDirector) } }
                    }
                    HStack(spacing: 5) {
                        apKey("YD", lit: on(.yawDamper)) { press(.yawDamper) }
                        Button {
                            CockpitHaptics.modeEngage()
                            level()
                        } label: {
                            VStack(spacing: 3) {
                                Capsule().fill(on(.autopilot) && on(.rollMode, 2) && on(.altitudeMode, 2) ? .green : .white.opacity(0.65))
                                    .frame(width: 22, height: 3)
                                Text("LVL").font(.subheadline.bold())
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Color(red: 0.08, green: 0.36, blue: 0.82), in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(width: 146)

                // Center: Draggable vertical pitch wheel
                compactPitchWheel

                // Right block: ALT SEL rotary + ALT/VS/VNAV/IAS
                VStack(spacing: 5) {
                    miniRotary(
                        title: "ALT SEL",
                        value: values[.selectedAltitude].map { String(format: "%.0f ft", $0) } ?? "---",
                        sync: { if let a = values[.altitude] { set(.selectedAltitude, (a / 100).rounded() * 100); CockpitHaptics.modeEngage() } },
                        coarse: { turnAlt($0 * 1000) },
                        fine: { turnAlt($0 * 100) }
                    )
                    HStack(spacing: 5) {
                        apKey("ALT", lit: on(.altitudeMode, 2), armed: values[.altitudeMode] == 1) { press(.altitude) }
                        apKey("VS", lit: on(.vsMode, 2)) {
                            let wasVS = on(.vsMode, 2)
                            press(.verticalSpeed)
                            if !wasVS {
                                let curVS = ((values[.verticalSpeed] ?? 0) / 100).rounded() * 100
                                let alt = values[.altitude] ?? 0
                                let altSel = values[.selectedAltitude] ?? alt
                                let targetVS = (abs(curVS) < 120 && abs(altSel - alt) > 150)
                                    ? (altSel > alt ? 500.0 : -500.0)
                                    : XPlaneLink.clampVS(curVS)
                                set(.selectedVerticalSpeed, targetVS)
                                Task { @MainActor in
                                    try? await Task.sleep(nanoseconds: 75_000_000)
                                    set(.selectedVerticalSpeed, targetVS)
                                }
                            }
                        }
                        apKey("VNAV", lit: navigator.vnavCoupled || navigator.vnavAltCaptured != nil,
                              armed: navigator.vnavArmed && !navigator.vnavCoupled && navigator.vnavAltCaptured == nil) {
                            navigator.toggleVNAV()
                        }
                        apKey("IAS", lit: on(.speedMode, 2)) {
                            if !on(.speedMode, 2), let ias = values[.airspeed], ias > 40 {
                                set(.selectedAirspeed, ias.rounded())
                            }
                            press(.indicatedAirspeed)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }

            // Bottom Yoke + Transponder + Audio Quick Strip
            HStack(spacing: 8) {
                Button {
                    CockpitHaptics.modeEngage()
                    press(.apDisconnect)
                } label: {
                    Text("AP DISC")
                        .font(.caption.bold())
                        .frame(width: 84, height: 34)
                        .background(Color(red: 0.72, green: 0.12, blue: 0.12), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)

                smallPill("TO/GA", lit: on(.togaStatus)) { press(.goAround) }
                smallPill("CWS", lit: false) { press(.cws) }
                smallPill(atc.isListeningMic ? "TX" : "PTT", lit: atc.isListeningMic, accent: .red) {
                    atc.handlePTTPress()
                }

                Text("GFC 500")
                    .font(.caption2.bold()).foregroundStyle(.gray)
                Text(targetText)
                    .font(.subheadline.bold().monospacedDigit()).foregroundStyle(.cyan)
                    .lineLimit(1).minimumScaleFactor(0.75)

                Spacer()

                // Live Squawk + IDENT + Audio/XPDR drawer trigger
                let sq = values[.squawk].map { String(format: "%04.0f", $0) } ?? "----"
                Button {
                    CockpitHaptics.softkeyTap()
                    showRadioDrawer = true
                } label: {
                    HStack(spacing: 6) {
                        Text("XPDR").font(.caption2.bold()).foregroundStyle(.gray)
                        Text(sq).font(.subheadline.bold().monospacedDigit()).foregroundStyle(.green)
                        Text("· AUDIO").font(.caption2.bold()).foregroundStyle(.cyan)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(Color(white: 0.18), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color(white: 0.32), lineWidth: 1))
                }
                .buttonStyle(.plain)

                smallPill("IDENT", lit: identLit, accent: .yellow) { press(.ident) }
            }
        }
    }

    // MARK: - Compact Stacked Body (Cover Screen / Split View)

    private var compactStackedBody: some View {
        ScrollView {
            VStack(spacing: 8) {
                HStack {
                    Text("GARMIN GFC 500").font(.caption.bold()).foregroundStyle(.gray)
                    Spacer()
                    Text(targetText).font(.subheadline.bold().monospacedDigit()).foregroundStyle(.cyan)
                }
                HStack(spacing: 6) {
                    apKey("AP", lit: on(.autopilot), engage: true) { press(.autopilot) }
                    apKey("FD", lit: on(.director)) { if !on(.autopilot) { press(.flightDirector) } }
                    apKey("YD", lit: on(.yawDamper)) { press(.yawDamper) }
                    Button {
                        CockpitHaptics.modeEngage()
                        level()
                    } label: {
                        Text("LVL").font(.headline.bold())
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .background(Color(red: 0.08, green: 0.36, blue: 0.82), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
                HStack(spacing: 6) {
                    apKey("HDG", lit: on(.headingMode, 2)) { press(.heading) }
                    apKey("NAV", lit: on(.navMode, 2) || on(.gpsMode, 2),
                          armed: values[.navMode] == 1 || values[.gpsMode] == 1) { press(.nav) }
                    apKey("APR", lit: on(.approachMode, 2) || on(.glideslopeMode, 2),
                          armed: values[.approachMode] == 1 || values[.glideslopeMode] == 1) { press(.approach) }
                }
                HStack(spacing: 6) {
                    apKey("ALT", lit: on(.altitudeMode, 2), armed: values[.altitudeMode] == 1) { press(.altitude) }
                    apKey("VS", lit: on(.vsMode, 2)) {
                        if !on(.vsMode, 2), let vs = values[.verticalSpeed] {
                            set(.selectedVerticalSpeed, (vs / 100).rounded() * 100)
                        }
                        press(.verticalSpeed)
                    }
                    apKey("VNAV", lit: navigator.vnavCoupled || navigator.vnavAltCaptured != nil,
                          armed: navigator.vnavArmed && !navigator.vnavCoupled && navigator.vnavAltCaptured == nil) {
                        navigator.toggleVNAV()
                    }
                    apKey("IAS", lit: on(.speedMode, 2)) {
                        if !on(.speedMode, 2), let ias = values[.airspeed], ias > 40 {
                            set(.selectedAirspeed, ias.rounded())
                        }
                        press(.indicatedAirspeed)
                    }
                }
                HStack(spacing: 8) {
                    VStack(spacing: 6) {
                        miniRotary(
                            title: "HDG",
                            value: values[.headingBug].map { String(format: "%03.0f°", $0 == 0 ? 360 : $0) } ?? "---",
                            sync: { if let h = values[.heading] { set(.headingBug, h.rounded()); CockpitHaptics.modeEngage() } },
                            coarse: { turnHeading($0 * 10) },
                            fine: { turnHeading($0) }
                        )
                        miniRotary(
                            title: "ALT SEL",
                            value: values[.selectedAltitude].map { String(format: "%.0f", $0) } ?? "---",
                            sync: { if let a = values[.altitude] { set(.selectedAltitude, (a / 100).rounded() * 100); CockpitHaptics.modeEngage() } },
                            coarse: { turnAlt($0 * 1000) },
                            fine: { turnAlt($0 * 100) }
                        )
                    }
                    compactPitchWheel
                }
                HStack(spacing: 6) {
                    Button {
                        CockpitHaptics.modeEngage()
                        press(.apDisconnect)
                    } label: {
                        Text("AP DISC").font(.subheadline.bold())
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Color(red: 0.72, green: 0.12, blue: 0.12), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    smallPill("TO/GA", lit: on(.togaStatus)) { press(.goAround) }
                    smallPill("IDENT", lit: identLit, accent: .yellow) { press(.ident) }
                    smallPill("XPDR/AUD", lit: false, accent: .cyan) { showRadioDrawer = true }
                }
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Subcomponents

    private var compactPitchWheel: some View {
        VStack(spacing: 3) {
            Button { nudge(-1); CockpitHaptics.knobDetent() } label: {
                Text("DN ▲").font(.system(size: 10, weight: .bold))
                    .frame(width: 60, height: 24)
                    .background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)

            VStack(spacing: 3) {
                ForEach(0..<4, id: \.self) { _ in
                    Capsule().fill(Color(white: 0.48)).frame(width: 38, height: 3)
                }
            }
            .frame(width: 60, height: 40)
            .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.gray.opacity(0.6), lineWidth: 1))
            .gesture(DragGesture(minimumDistance: 5)
                .onChanged { drag in
                    let total = Int(drag.translation.height / 13)
                    let clicks = total - wheelClicks
                    if clicks != 0 {
                        wheelClicks = total
                        nudge(Double(clicks))
                        CockpitHaptics.knobDetent()
                    }
                }
                .onEnded { _ in wheelClicks = 0 })

            Button { nudge(1); CockpitHaptics.knobDetent() } label: {
                Text("UP ▼").font(.system(size: 10, weight: .bold))
                    .frame(width: 60, height: 24)
                    .background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
        }
    }

    private func miniRotary(title: String, value: String,
                            sync: @escaping () -> Void,
                            coarse: @escaping (Double) -> Void,
                            fine: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 3) {
            stepBtn("≪") { coarse(-1) }
            stepBtn("−") { fine(-1) }
            VStack(spacing: 0) {
                Text(title).font(.system(size: 9, weight: .bold)).foregroundStyle(.gray)
                Text(value).font(.subheadline.bold().monospacedDigit()).foregroundStyle(.cyan)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity, minHeight: 42)
            .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .onTapGesture(perform: sync)
            stepBtn("+") { fine(1) }
            stepBtn("≫") { coarse(1) }
        }
    }

    private func stepBtn(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.subheadline.bold())
                .frame(width: 36, height: 42)
                .background(Color(white: 0.21), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    private func apKey(_ title: String, lit: Bool, armed: Bool = false, engage: Bool = false,
                       action: @escaping () -> Void) -> some View {
        Button {
            if engage { CockpitHaptics.modeEngage() } else { CockpitHaptics.softkeyTap() }
            action()
        } label: {
            VStack(spacing: 3) {
                Capsule().fill(lit ? .green : (armed ? .white : Color(white: 0.3)))
                    .frame(width: 22, height: 3)
                Text(title).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.6)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Color(white: 0.20), in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
    }

    private func smallPill(_ title: String, lit: Bool, accent: Color = .green, action: @escaping () -> Void) -> some View {
        Button {
            CockpitHaptics.softkeyTap()
            action()
        } label: {
            Text(title).font(.caption.bold())
                .foregroundStyle(lit ? .black : .white)
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(lit ? accent : Color(white: 0.22), in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Audio & GTX 345 Quick Drawer

    private var radioTransponderSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    // GTX 345 Quick Squawk
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("GARMIN GTX 345").font(.caption.bold()).foregroundStyle(.gray)
                            Spacer()
                            Text(squawkEntry.isEmpty
                                 ? (values[.squawk].map { String(format: "%04.0f", $0) } ?? "----")
                                 : squawkEntry + String(repeating: "_", count: 4 - squawkEntry.count))
                                .font(.title.bold().monospacedDigit())
                                .foregroundStyle(squawkEntry.isEmpty ? .green : .cyan)
                        }
                        ForEach([[0, 1, 2, 3], [4, 5, 6, 7]], id: \.self) { row in
                            HStack(spacing: 8) {
                                ForEach(row, id: \.self) { d in
                                    Button {
                                        CockpitHaptics.softkeyTap()
                                        squawkEntry += "\(d)"
                                        if squawkEntry.count == 4 {
                                            set(.squawk, Double(squawkEntry) ?? 1200)
                                            squawkEntry = ""
                                            CockpitHaptics.modeEngage()
                                        }
                                    } label: {
                                        Text("\(d)").font(.title3.bold())
                                            .frame(maxWidth: .infinity, minHeight: 46)
                                            .background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 8))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        HStack(spacing: 6) {
                            ForEach([(0, "OFF"), (1, "STBY"), (5, "GND"), (2, "ON"), (3, "ALT")], id: \.0) { mode, name in
                                apKey(name, lit: isLive && values[.transponderMode].map { Int($0) } == mode) {
                                    set(.transponderMode, Double(mode))
                                }
                            }
                            apKey("VFR", lit: false) { squawkEntry = ""; set(.squawk, 1200) }
                            apKey("IDENT", lit: identLit) { press(.ident) }
                        }
                    }
                    .padding(12)
                    .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 12))

                    // PMA1000BT Audio Panel Quick Keys
                    VStack(alignment: .leading, spacing: 10) {
                        Text("PMA1000BT AUDIO").font(.caption.bold()).foregroundStyle(.gray)
                        HStack(spacing: 8) {
                            apKey("MIC 1", lit: isLive && values[.micSelect] == 6) {
                                set(.micSelect, 6); set(.listenCom1, 1)
                            }
                            apKey("MIC 2", lit: isLive && values[.micSelect] == 7) {
                                set(.micSelect, 7); set(.listenCom2, 1)
                            }
                            apKey("COM 1", lit: on(.listenCom1)) { set(.listenCom1, on(.listenCom1) ? 0 : 1) }
                            apKey("COM 2", lit: on(.listenCom2)) { set(.listenCom2, on(.listenCom2) ? 0 : 1) }
                        }
                        HStack(spacing: 8) {
                            apKey("NAV 1", lit: on(.listenNav1)) { set(.listenNav1, on(.listenNav1) ? 0 : 1) }
                            apKey("NAV 2", lit: on(.listenNav2)) { set(.listenNav2, on(.listenNav2) ? 0 : 1) }
                            apKey("DME", lit: on(.listenDME)) { set(.listenDME, on(.listenDME) ? 0 : 1) }
                            apKey("MKR", lit: on(.listenMarker)) { set(.listenMarker, on(.listenMarker) ? 0 : 1) }
                        }
                    }
                    .padding(12)
                    .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 12))
                }
                .padding()
            }
            .background(Color.black.ignoresSafeArea())
            .foregroundStyle(.white)
            .navigationTitle("Audio & Transponder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("Done") { showRadioDrawer = false }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Duo Stack: Native 1:1 GTN 650Xi Top + Compact GFC 500 Bottom

struct DuoStackView<GTN: View>: View {
    let link: XPlaneLink
    @ObservedObject var telemetry: PanelTelemetry
    let navigator: Navigator
    @ViewBuilder let gtn: () -> GTN

    var body: some View {
        GeometryReader { geo in
            let insetW = max(200, geo.size.width - 12)
            let availH = max(360, geo.size.height - 6)
            let gtnHeight = max(210, min(availH * 0.64, insetW * (403.0 / 875.0) + 6))
            let apHeight = max(164, availH - gtnHeight - 6)
            VStack(spacing: 6) {
                gtn()
                    .frame(maxWidth: .infinity)
                    .frame(height: gtnHeight)

                CompactGFC500Bar(
                    navigator: navigator,
                    level: { link.levelFlight() },
                    nudge: { link.nudge($0) },
                    values: telemetry.values,
                    isLive: telemetry.isLive,
                    identUntil: telemetry.identUntil,
                    set: { link.set($0, to: $1) },
                    press: { link.press($0) }
                )
                .frame(maxWidth: .infinity)
                .frame(height: apHeight)
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 6)
        }
    }
}

// MARK: - Hinge-Aligned Duo Split: Portrait PFD Left | Portrait MFD / GTN / AP / ATC Right

struct DuoSplitView<PFD: View, MFD: View, GTN: View, AP: View, ATC: View>: View {
    let division: HingeDivision
    var showATCTab: Bool = false
    @AppStorage(SettingKey.duoSplitRightPane) private var rightPaneRaw = RightPane.mfd.rawValue
    @ViewBuilder let leftPFD: () -> PFD
    @ViewBuilder let rightMFD: () -> MFD
    @ViewBuilder let rightGTN: () -> GTN
    @ViewBuilder let rightAP: () -> AP
    @ViewBuilder let rightATC: () -> ATC

    enum RightPane: String, CaseIterable {
        case mfd = "MFD"
        case gtn = "GTN"
        case ap = "GFC 500"
        case atc = "ATC"
    }

    private var availablePanes: [RightPane] {
        showATCTab ? RightPane.allCases : [.mfd, .gtn, .ap]
    }

    private var rightPane: RightPane {
        let parsed = RightPane(rawValue: rightPaneRaw) ?? .mfd
        return (parsed == .atc && !showATCTab) ? .mfd : parsed
    }

    var body: some View {
        GeometryReader { geo in
            let leftW = division.leadingExtent(in: geo.size)
            let seamW = division.seamThickness
            let rightW = division.trailingExtent(in: geo.size)

            HStack(spacing: 0) {
                leftPFD()
                    .frame(width: leftW, height: geo.size.height)
                    .clipped()

                // Physical hinge seam (aligned directly with iPhone Duo crease)
                Rectangle()
                    .fill(Color(white: division.isActive ? 0.06 : 0.16))
                    .frame(width: seamW, height: geo.size.height)

                VStack(spacing: 0) {
                    // Slim right-pane mode bar (clears top-trailing chrome when floating)
                    HStack(spacing: 4) {
                        ForEach(availablePanes, id: \.self) { pane in
                            Button {
                                rightPaneRaw = pane.rawValue
                                CockpitHaptics.softkeyTap()
                            } label: {
                                Text(pane.rawValue)
                                    .font(.caption.bold())
                                    .foregroundStyle(rightPane == pane ? .black : .white)
                                    .padding(.horizontal, 10)
                                    .frame(height: 28)
                                    .background(rightPane == pane ? (pane == .atc ? Color.green : Color.cyan) : Color(white: 0.2),
                                                in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(white: 0.08))

                    Group {
                        switch rightPane {
                        case .mfd: rightMFD()
                        case .gtn: rightGTN()
                        case .ap: rightAP()
                        case .atc: rightATC()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(width: rightW, height: geo.size.height)
                .clipped()
            }
        }
    }
}

// MARK: - Flex / Tabletop Desk-Stand Pose (Active Horizontal Hinge)

struct FlexTabletopView<PFD: View, MFD: View, GTN: View, AP: View>: View {
    let division: HingeDivision
    @AppStorage("flexTopPane") private var topChoice = "PFD"
    @AppStorage("flexBottomPane") private var bottomChoice = "GFC 500"
    @ViewBuilder let pfd: () -> PFD
    @ViewBuilder let mfd: () -> MFD
    @ViewBuilder let gtn: () -> GTN
    @ViewBuilder let ap: () -> AP

    var body: some View {
        GeometryReader { geo in
            let topH = division.leadingExtent(in: geo.size)
            let seamH = division.seamThickness
            let bottomH = division.trailingExtent(in: geo.size)

            VStack(spacing: 0) {
                // Upper angled glass screen
                ZStack(alignment: .topLeading) {
                    if topChoice == "MFD" {
                        mfd()
                    } else {
                        pfd()
                    }
                    HStack(spacing: 4) {
                        flexChip("PFD", active: topChoice == "PFD") { topChoice = "PFD" }
                        flexChip("MFD", active: topChoice == "MFD") { topChoice = "MFD" }
                    }
                    .padding(6)
                }
                .frame(width: geo.size.width, height: topH)
                .clipped()

                // Horizontal fold seam
                Rectangle()
                    .fill(Color(white: 0.08))
                    .frame(width: geo.size.width, height: seamH)

                // Lower flat desk console
                VStack(spacing: 4) {
                    HStack(spacing: 6) {
                        Text("DESK PEDESTAL").font(.caption2.bold()).foregroundStyle(.gray)
                        Spacer()
                        flexChip("GFC 500", active: bottomChoice == "GFC 500") { bottomChoice = "GFC 500" }
                        flexChip("GTN 650Xi", active: bottomChoice == "GTN") { bottomChoice = "GTN" }
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 4)

                    if bottomChoice == "GTN" {
                        gtn().frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ap().frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(width: geo.size.width, height: bottomH)
                .background(Color.black)
                .clipped()
            }
        }
    }

    private func flexChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            CockpitHaptics.softkeyTap()
            action()
        } label: {
            Text(title).font(.caption2.bold())
                .foregroundStyle(active ? .black : .white)
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(active ? Color.cyan : Color(white: 0.22).opacity(0.85), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Folded Cover Screen & Compact Quick Switcher (Defaults to GI 275)

enum CoverTab: String, CaseIterable, Codable {
    case gi275 = "GI 275"
    case gfc = "GFC 500"
    case fpl = "FPL"
    case pfd = "PFD"
    case mfd = "MFD"

    var icon: String {
        switch self {
        case .gi275: return "gauge.with.needle"
        case .gfc: return "slider.horizontal.3"
        case .fpl: return "point.topleft.down.to.point.bottomright.curvepath"
        case .pfd: return "airplane"
        case .mfd: return "map"
        }
    }
}

struct CoverQuickSwitcherView<GI275: View, GFC: View, PFD: View, MFD: View>: View {
    @Binding var selectedTab: CoverTab
    @ObservedObject var link: XPlaneLink
    @ObservedObject var navigator: Navigator
    @ObservedObject var panelSync: PanelSync
    @ObservedObject var connext: ConnextBridge
    @ViewBuilder let gi275: () -> GI275
    @ViewBuilder let gfc: () -> GFC
    @ViewBuilder let pfd: () -> PFD
    @ViewBuilder let mfd: () -> MFD

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch selectedTab {
                case .gi275: gi275()
                case .gfc: gfc().padding(6)
                case .fpl: coverFlightPlanCard
                case .pfd: pfd()
                case .mfd: mfd()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Bottom one-thumb tab bar (safe-area friendly, >= 46 pt tall)
            HStack(spacing: 4) {
                ForEach(CoverTab.allCases, id: \.self) { tab in
                    Button {
                        selectedTab = tab
                        CockpitHaptics.softkeyTap()
                    } label: {
                        VStack(spacing: 2) {
                            Image(systemName: tab.icon).font(.system(size: 14, weight: .semibold))
                            Text(tab.rawValue).font(.system(size: 10, weight: .bold))
                                .lineLimit(1).minimumScaleFactor(0.75)
                        }
                        .foregroundStyle(selectedTab == tab ? .cyan : .gray)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(selectedTab == tab ? Color.cyan.opacity(0.16) : Color(white: 0.13),
                                    in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8)
                            .stroke(selectedTab == tab ? Color.cyan.opacity(0.7) : Color.clear, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .background(Color(white: 0.07))
        }
        .background(Color.black)
    }

    private let coverMagenta = Color(red: 1, green: 0.24, blue: 0.94)

    private var coverFlightPlanCard: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                activeLegCard
                flightPlanListCard
                syncStatusCard
            }
            .padding(12)
            .padding(.top, 36)
        }
        .foregroundStyle(.white)
    }

    private var activeLegCard: some View {
        let src = Int(link.values[.source] ?? 2)
        let cdiLabel = src == 2 ? "GPS" : (src == 1 ? "NAV2" : "NAV1")
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("ACTIVE LEG").font(.caption.bold()).foregroundStyle(.gray)
                Spacer()
                Text(link.isLive ? "X-PLANE LIVE" : "OFFLINE")
                    .font(.caption2.bold())
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(link.isLive ? Color.green.opacity(0.25) : Color.red.opacity(0.35), in: Capsule())
                    .foregroundStyle(link.isLive ? .green : .red)
            }
            if let g = navigator.guidance {
                HStack(alignment: .firstTextBaseline) {
                    Text(g.to.ident)
                        .font(.system(size: 30, weight: .heavy, design: .monospaced))
                        .foregroundStyle(coverMagenta)
                    Spacer()
                    Text(String(format: "%.1f NM", g.distance))
                        .font(.title2.bold().monospacedDigit()).foregroundStyle(.white)
                }
                HStack(spacing: 14) {
                    Label(String(format: "DTK %03.0f°", g.course), systemImage: "safari")
                    if let gs = link.values[.groundSpeed], gs > 30 {
                        let mins = Int((g.distance / gs * 60).rounded())
                        Label("\(mins / 60):\(String(format: "%02d", mins % 60)) ETE", systemImage: "clock")
                    }
                }
                .font(.subheadline.monospacedDigit()).foregroundStyle(.cyan)
            } else {
                Text("No active route loaded").font(.headline).foregroundStyle(.gray)
            }
            HStack(spacing: 8) {
                Button {
                    if navigator.suspended { navigator.unsuspend() } else { navigator.toggleOBS() }
                    CockpitHaptics.softkeyTap()
                } label: {
                    Text(navigator.suspended ? "UNSUSPEND" : (navigator.obsCourse != nil ? "OBS ON" : "OBS"))
                        .font(.caption.bold())
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)

                Button {
                    link.set(.source, to: Double((src + 1) % 3))
                    CockpitHaptics.modeEngage()
                } label: {
                    Text("CDI: \(cdiLabel)")
                        .font(.caption.bold())
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 12))
    }

    private var flightPlanListCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("FLIGHT PLAN (\(navigator.plan.count) WPT)").font(.caption.bold()).foregroundStyle(.gray)
            if navigator.plan.isEmpty {
                Text("Unfold for GTN 650Xi or send a route from ForeFlight via Connext.")
                    .font(.footnote).foregroundStyle(.gray)
            } else {
                ForEach(Array(navigator.plan.enumerated()), id: \.offset) { idx, wpt in
                    coverWaypointRow(idx: idx, wpt: wpt)
                }
            }
        }
        .padding(12)
        .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 12))
    }

    private func coverWaypointRow(idx: Int, wpt: Waypoint) -> some View {
        let isActive = navigator.active == idx && navigator.offPlan == nil
        let iconColor: Color = isActive ? coverMagenta : .gray
        let textColor: Color = isActive ? coverMagenta : .white
        return HStack {
            Image(systemName: isActive ? "arrow.right.circle.fill" : "circle")
                .foregroundStyle(iconColor)
            Text(wpt.ident)
                .font(.headline.monospaced())
                .foregroundStyle(textColor)
            Spacer()
            if let c = navigator.shownConstraint(wpt) {
                Text(c.label).font(.caption.monospacedDigit()).foregroundStyle(.cyan)
            }
        }
        .padding(.vertical, 4)
    }

    private var syncStatusCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("PANEL SYNC & CONNEXT").font(.caption.bold()).foregroundStyle(.gray)
            HStack {
                Text("Panel Sync").font(.subheadline)
                Spacer()
                Text(panelSync.status).font(.caption).foregroundStyle(.cyan)
            }
            HStack {
                Text("Flight Stream Bridge").font(.subheadline)
                Spacer()
                Text(connext.lastStatus).font(.caption).foregroundStyle(.green)
            }
        }
        .padding(12)
        .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 12))
    }
}
