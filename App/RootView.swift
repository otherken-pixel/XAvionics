import SwiftUI

enum Screen: String, CaseIterable, Codable, Hashable {
    case pfd = "PFD"
    case mfd = "MFD"
    case gi275 = "GI 275"
    case controls = "Controls"
    case gtn = "GTN"
    case dual = "2 GTN"
    case atcCoach = "ATC Coach"
    case duoStack = "Duo Stack (GTN + AP)"
    case duoSplit = "Duo Split (PFD | MFD)"
    case pfdMfd = "PFD + MFD"
    case pfdGtn = "PFD + GTN"
    case quad = "Quad cockpit"
    case panel = "Full panel"

    static let instruments: [Screen] = [.pfd, .mfd, .gi275, .gtn, .dual, .controls, .atcCoach]
    static let layouts: [Screen] = [.duoStack, .duoSplit, .quad, .pfdMfd, .pfdGtn, .panel]
}

/// Lays a view out at iPad size and shrinks it to fit a smaller space.
struct Fitted<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { space in
            let scale = min(1, space.size.width / 1180, space.size.height / 820)
            content
                .frame(width: space.size.width / scale, height: space.size.height / scale)
                .scaleEffect(scale, anchor: .topLeading)
                .frame(width: space.size.width, height: space.size.height, alignment: .topLeading)
        }
    }
}

struct RootView: View {
    @AppStorage(SettingKey.host) private var host = ""
    @AppStorage(SettingKey.bench) private var bench = false
    @AppStorage("coverTab") private var coverTabRaw = CoverTab.gi275.rawValue
    @AppStorage("autoFlexPose") private var autoFlexPose = true
    @AppStorage(SettingKey.duoSplitRightPane) private var duoSplitRightPane = "MFD"
    @AppStorage("floatingPTTEnabled") private var floatingPTTEnabled = !ProcessInfo.processInfo.isiOSAppOnMac
    @AppStorage(SettingKey.gduFullPFD) private var gduFullPFD = false
    /// What this window shows when unfolded / full-screen.
    @Binding var screen: Screen
    /// Plain reference to the shared cockpit so RootView never re-evaluates on 20–30 Hz telemetry ticks.
    let cockpit: Cockpit
    @ObservedObject private var session: CockpitSessionState
    @ObservedObject private var setup: FirstTimeSetupController
    @EnvironmentObject private var entitlements: EntitlementManager
    @EnvironmentObject private var demoMode: DemoModeManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showSettings = false
    @State private var showPilotsGuide = false
    @State private var pilotsGuideLink: ManualDeepLink?
    @State private var pilotsGuideSearch = ""
    @State private var showStore = false
    @State private var showInstructor = false
    @State private var showScenarios = false
    @State private var showATC = false
    @State private var trainerBarCollapsed = false
    @State private var didApplyDefaultDuoScreen = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsWindows
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    init(screen: Binding<Screen>, cockpit: Cockpit) {
        self._screen = screen
        self.cockpit = cockpit
        self._session = ObservedObject(wrappedValue: cockpit.link.session)
        self._setup = ObservedObject(wrappedValue: cockpit.setup)
    }

    private var link: XPlaneLink { cockpit.link }
    private var navigator: Navigator { cockpit.navigator }
    private var computer: EngineComputer { cockpit.computer }

    private var coverTabBinding: Binding<CoverTab> {
        Binding(
            get: { CoverTab(rawValue: coverTabRaw) ?? .gi275 },
            set: { coverTabRaw = $0.rawValue }
        )
    }

    /// GTN number 2 works the second radios and toggles GPS <-> VLOC2 independently.
    private func navigatorUnit(_ unit: Int, topPadding: CGFloat = 44) -> some View {
        GTNPanelSlot(link: link, telemetry: link.panelTelemetry, navigator: navigator,
                     computer: computer, unit: unit, topPadding: topPadding)
    }

    private var pfd: some View {
        PFDPanelSlot(link: link, navigator: navigator, computer: computer)
    }

    private var portraitPfd: some View {
        PortraitPFDPanelSlot(link: link, navigator: navigator)
    }

    private func mfd(fitted: Bool = true, compact: Bool = false, topTrailingReserve: CGFloat = 160,
                     splitFull: Bool = false) -> some View {
        MFDPanelSlot(link: link, telemetry: link.panelTelemetry, navigator: navigator,
                     computer: computer,
                     showGTNKey: screen != .quad && screen != .panel && screen != .duoSplit,
                     fitted: fitted,
                     forceCompact: compact,
                     topTrailingReserve: topTrailingReserve,
                     showSplitFullToggle: splitFull,
                     showFlightPlan: { if screen == .mfd { screen = .gtn } })
    }

    private var gi275: some View {
        GI275PanelSlot(link: link, navigator: navigator)
    }

    private func controls(topPadding: CGFloat = 0, fitted: Bool = true) -> some View {
        ControlsPanelSlot(link: link, telemetry: link.panelTelemetry, navigator: navigator,
                          topPadding: topPadding, fitted: fitted)
    }

    private var compactGFC: some View {
        CompactGFCPanelSlot(link: link, telemetry: link.panelTelemetry, navigator: navigator)
    }

    /// Stacked as in the SR22 G1 panel: GTN 650Xi #1 on top, #2 below.
    private var bothNavigators: some View {
        VStack(spacing: 0) {
            navigatorUnit(1)
            navigatorUnit(2)
        }
    }

    private func isUsingDuoSplit(metrics: CockpitLayoutMetrics) -> Bool {
        screen == .duoSplit || (screen == .pfdMfd && metrics.isDuoUnfolded)
    }

    @ViewBuilder
    private func instruments(metrics: CockpitLayoutMetrics, dockedTopBar: Bool) -> some View {
        let trailingReserve: CGFloat = dockedTopBar ? 8 : max(124, 124 + metrics.topTrailingOcclusionPadding.trailing)
        switch screen {
        case .pfd: pfd
        case .mfd: mfd(fitted: false, compact: false, topTrailingReserve: trailingReserve)
        case .gi275: gi275
        case .controls:
            controls(topPadding: dockedTopBar ? 8 : (metrics.isDuoUnfolded ? 36 : 44), fitted: false)
        case .gtn:
            navigatorUnit(1, topPadding: dockedTopBar ? 4 : (metrics.isDuoUnfolded ? 10 : 44))
        case .dual: bothNavigators
        case .atcCoach:
            CommsCoachView(onOpenScenarios: { showScenarios = true })
                .padding(.top, dockedTopBar ? 0 : 42)
        case .duoStack:
            DuoStackView(link: link, telemetry: link.panelTelemetry, navigator: navigator) {
                navigatorUnit(1, topPadding: 0)
            }
        case .duoSplit:
            DuoSplitView(
                division: metrics.verticalSplitDivision,
                showATCTab: true,
                leftPFD: { portraitPfd },
                rightMFD: { mfd(fitted: false, compact: true, topTrailingReserve: 8) },
                rightGTN: { navigatorUnit(1, topPadding: 0) },
                rightAP: { compactGFC.padding(6) },
                rightATC: { CommsCoachView(onOpenScenarios: { showScenarios = true }) }
            )
        case .pfdMfd:
            if metrics.isDuoUnfolded {
                DuoSplitView(
                    division: metrics.verticalSplitDivision,
                    showATCTab: true,
                    leftPFD: { portraitPfd },
                    rightMFD: { mfd(fitted: false, compact: true, topTrailingReserve: 8) },
                    rightGTN: { navigatorUnit(1, topPadding: 0) },
                    rightAP: { compactGFC.padding(6) },
                    rightATC: { CommsCoachView(onOpenScenarios: { showScenarios = true }) }
                )
            } else {
                GeometryReader { space in
                    let wide = space.size.width >= 900
                    HStack(spacing: 4) {
                        pfd.frame(width: gduFullPFD && wide ? space.size.width : nil)
                        if !(gduFullPFD && wide) {
                            mfd(splitFull: wide)
                        }
                    }
                }
            }
        case .pfdGtn:
            HStack(spacing: 4) {
                if metrics.isDuoUnfolded {
                    portraitPfd
                } else {
                    pfd
                }
                navigatorUnit(1, topPadding: dockedTopBar ? 4 : (metrics.isDuoUnfolded ? 10 : 44))
            }
        case .quad:
            GeometryReader { space in
                let topHeight = (space.size.height - 4) * 0.58
                let bottomHeight = (space.size.height - 4) * 0.42
                VStack(spacing: 4) {
                    HStack(spacing: 4) {
                        pfd
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .overlay { RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.22), lineWidth: 1) }
                        if !gduFullPFD {
                            mfd(splitFull: true)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .overlay { RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.22), lineWidth: 1) }
                        }
                    }
                    .frame(height: topHeight)

                    HStack(spacing: 4) {
                        controls(topPadding: 8)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .overlay { RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.22), lineWidth: 1) }

                        navigatorUnit(1, topPadding: 4)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .overlay { RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.22), lineWidth: 1) }
                    }
                    .frame(height: bottomHeight)
                }
            }
        case .panel:
            GeometryReader { space in
                HStack(spacing: 4) {
                    pfd.frame(width: space.size.width * 0.36)
                    VStack(spacing: 2) {
                        bothNavigators
                        gi275.frame(height: space.size.height * 0.24)
                    }
                    mfd().frame(width: space.size.width * 0.36)
                }
            }
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let metrics = CockpitLayoutMetrics.from(
                proxy: proxy,
                horizontalSizeClass: horizontalSizeClass,
                verticalSizeClass: verticalSizeClass
            )
            let dockedTrainerBar = session.isBench && !trainerBarCollapsed && metrics.posture != .compactCover
            let usingSplit = isUsingDuoSplit(metrics: metrics)

            ZStack(alignment: .topTrailing) {
                Color.black.ignoresSafeArea()
                HardwareKeyCaptureOverlay(manager: cockpit.keyboard)
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)

                VStack(spacing: 0) {
                    // Auto-hiding 36 pt Top Cockpit Bar: docked above instruments ONLY in Offline Trainer mode
                    // so it never overlaps PFD FMA annunciators or the GTN 650Xi bezel title.
                    if dockedTrainerBar {
                        DockedTrainerTopBar(
                            simulator: cockpit.simulator,
                            atc: cockpit.atc,
                            tracker: cockpit.tracker,
                            link: cockpit.link,
                            connext: cockpit.connext,
                            screen: $screen,
                            showATC: $showATC,
                            duoSplitRightPane: $duoSplitRightPane,
                            isDuoSplit: usingSplit,
                            isDuoUnfolded: metrics.isDuoUnfolded,
                            supportsWindows: supportsWindows,
                            occlusionPadding: metrics.topTrailingOcclusionPadding,
                            onOpenScenarios: { showScenarios = true },
                            onOpenInstructor: { showInstructor = true },
                            onOpenSettings: { showSettings = true },
                            onOpenConnection: { openConnectionSetup() },
                            onOpenHelp: {
                                openPilotsGuide(
                                    link: PilotsGuideContext.deepLink(
                                        for: screen,
                                        coverTab: CoverTab(rawValue: coverTabRaw),
                                        postureIsCover: metrics.posture == .compactCover
                                    )
                                )
                            },
                            onCollapseBar: { withAnimation(.easeInOut(duration: 0.18)) { trainerBarCollapsed = true } },
                            onOpenWindow: { openWindow(value: $0) }
                        )
                    }

                    Group {
                        if !screen.isAvailable(
                            on: DeviceClass.from(metrics: metrics),
                            entitlements: entitlements,
                            demo: demoMode
                        ) {
                            lockedScreenPlaceholder(device: DeviceClass.from(metrics: metrics))
                        } else if metrics.posture == .flexTabletop && autoFlexPose {
                            FlexTabletopView(
                                division: metrics.horizontalSplitDivision,
                                pfd: { pfd },
                                mfd: { mfd(fitted: false, compact: true, topTrailingReserve: 8) },
                                gtn: { navigatorUnit(1, topPadding: 0) },
                                ap: { compactGFC.padding(6) }
                            )
                        } else if metrics.posture == .compactCover {
                            CoverQuickSwitcherView(
                                selectedTab: coverTabBinding,
                                link: link,
                                navigator: navigator,
                                panelSync: cockpit.panelSync,
                                connext: cockpit.connext,
                                gi275: { gi275 },
                                gfc: { compactGFC },
                                pfd: { portraitPfd },
                                mfd: { mfd(fitted: false, compact: true, topTrailingReserve: 8) }
                            )
                        } else {
                            instruments(metrics: metrics, dockedTopBar: dockedTrainerBar)
                        }
                    }
                    .overlay {
                        demoWatermarkIfNeeded
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .onChange(of: metrics.isDuoUnfolded, initial: true) { _, isDuo in
                    applyDefaultDuoScreenIfNeeded(isDuo: isDuo)
                }
                .onChange(of: metrics.posture, initial: true) { _, _ in
                    setup.updateDeviceClass(DeviceClass.setupDevice(metrics: metrics))
                }

                // Slide-over ATC Coach drawer with tap-outside backdrop (works in Live X-Plane 12 & Offline Bench Mode)
                if showATC && screen != .atcCoach && !usingSplit {
                    let drawerWidth = min(400, max(320, proxy.size.width * 0.46))
                    let topOffset: CGFloat = dockedTrainerBar ? 42 : max(44, metrics.topTrailingOcclusionPadding.top + 38)
                    ZStack(alignment: .topTrailing) {
                        Color.black.opacity(0.35)
                            .ignoresSafeArea()
                            .onTapGesture {
                                withAnimation(.easeInOut(duration: 0.2)) { showATC = false }
                            }
                        CommsCoachView(
                            onClose: { withAnimation(.easeInOut(duration: 0.2)) { showATC = false } },
                            onOpenScenarios: { showScenarios = true }
                        )
                        .frame(width: drawerWidth)
                        .frame(maxHeight: max(300, proxy.size.height - topOffset - 10))
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .overlay { RoundedRectangle(cornerRadius: 14).stroke(Color.cyan.opacity(0.45), lineWidth: 1) }
                        .shadow(color: .black.opacity(0.65), radius: 14)
                        .padding(.top, topOffset)
                        .padding(.trailing, 10)
                    }
                    .transition(.opacity)
                }

                // Draggable Floating Yoke PTT Thumb-Switch (great for iPad, Duo & Offline flying without opening ATC drawer)
                if floatingPTTEnabled && !showATC && screen != .atcCoach && (session.isBench || cockpit.atc.atcMode == .freeFlightAI) {
                    FloatingPTTButton(containerSize: proxy.size)
                }

                // Compact floating top-trailing pill when NOT in Offline Trainer mode (or when Trainer bar is collapsed)
                if !dockedTrainerBar {
                    HStack(spacing: 4) {
                        CockpitStatusPill(status: CockpitConnectionStatus.from(isLive: session.isLive && !session.isBench, isBench: session.isBench)) {
                            openConnectionSetup()
                            CockpitHaptics.softkeyTap()
                        }
                        if session.isBench && metrics.posture != .compactCover {
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) { trainerBarCollapsed = false }
                                CockpitHaptics.softkeyTap()
                            } label: {
                                Image(systemName: "chevron.down.circle.fill")
                                    .font(.body)
                                    .foregroundStyle(.cyan)
                                    .padding(6)
                            }
                            .accessibilityLabel("Show Flight Trainer Bar")
                        }
                        if metrics.posture == .compactCover && !session.isLive {
                            Button {
                                bench.toggle()
                                navigator.release()
                                link.start(host: host)
                                CockpitHaptics.modeEngage()
                            } label: {
                                Text(session.isBench ? "Trainer ON" : "Offline")
                                    .font(.caption2.bold())
                                    .foregroundStyle(session.isBench ? .black : .cyan)
                                    .padding(.horizontal, 8).padding(.vertical, 5)
                                    .background(session.isBench ? Color.cyan : Color.cyan.opacity(0.16), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Toggle Offline Flight Trainer")
                        }
                        if metrics.posture != .compactCover && !(metrics.posture == .flexTabletop && autoFlexPose) {
                            QuickLayoutToggleButton(screen: $screen)
                            ScreenSwitcherButton(
                                screen: $screen,
                                isDuoUnfolded: metrics.isDuoUnfolded,
                                deviceClass: DeviceClass.from(metrics: metrics),
                                supportsWindows: supportsWindows,
                                onOpenWindow: { openWindow(value: $0) }
                            )
                        }
                        InstructorToolbarButton(tracker: cockpit.tracker) {
                            showInstructor = true
                            CockpitHaptics.softkeyTap()
                        }
                        Button {
                            if usingSplit {
                                duoSplitRightPane = (duoSplitRightPane == "ATC") ? "MFD" : "ATC"
                            } else {
                                withAnimation(.easeInOut(duration: 0.2)) { showATC.toggle() }
                            }
                            cockpit.atc.markATCRead()
                            CockpitHaptics.softkeyTap()
                        } label: {
                            let atcActive = usingSplit ? (duoSplitRightPane == "ATC") : (showATC || screen == .atcCoach)
                            Image(systemName: "waveform.and.mic")
                                .font(.body)
                                .foregroundStyle(atcActive ? .cyan : (cockpit.atc.filedIFRFlight != nil ? .green : .gray))
                                .padding(6)
                        }
                        .accessibilityLabel("AI IFR ATC & Radio Coach")
                        PilotsGuideHelpButton {
                            openPilotsGuide(
                                link: PilotsGuideContext.deepLink(
                                    for: screen,
                                    coverTab: CoverTab(rawValue: coverTabRaw),
                                    postureIsCover: metrics.posture == .compactCover
                                )
                            )
                            CockpitHaptics.softkeyTap()
                        }
                        Button { showSettings = true; CockpitHaptics.softkeyTap() } label: {
                            Image(systemName: "gearshape.fill")
                                .font(.body)
                                .padding(6)
                        }
                        .accessibilityLabel("Settings")
                    }
                    .foregroundStyle(.gray)
                    .background(Color.black.opacity(0.72), in: Capsule())
                    .overlay { Capsule().stroke(Color(white: 0.25), lineWidth: 1) }
                    .padding(metrics.topTrailingOcclusionPadding)
                }

                // 1-Tap Quick-Launch Offline Trainer pill when disconnected from X-Plane
                if !setup.isPresenting && !session.isLive && !session.isBench && metrics.posture != .compactCover {
                    VStack {
                        Spacer()
                        Button {
                            bench = true
                            navigator.release()
                            link.start(host: host)
                            CockpitHaptics.modeEngage()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "airplane.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(.cyan)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("No X-Plane Connected — Practice Offline")
                                        .font(.caption.bold())
                                        .foregroundStyle(.white)
                                    Text("Tap to launch 22 IFR/VFR Scenarios, Live ATIS & Virtual ATC")
                                        .font(.caption2)
                                        .foregroundStyle(.cyan)
                                }
                            }
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .background(Color.black.opacity(0.88), in: Capsule())
                            .overlay { Capsule().stroke(Color.cyan.opacity(0.65), lineWidth: 1.2) }
                            .shadow(color: .black.opacity(0.6), radius: 10)
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, 18)
                    }
                    .frame(maxWidth: .infinity)
                }

                NavigatorAlertsHost(navigator: navigator)

                if setup.isPresenting {
                    FirstTimeSetupOverlay(
                        setup: setup,
                        session: session,
                        metrics: metrics,
                        device: DeviceClass.setupDevice(metrics: metrics),
                        discoveredHost: session.discoveredHost ?? (session.isLive && !session.isBench ? (session.connectedEndpoint.split(separator: ":").first.map(String.init)) : nil),
                        localNetworkDeniedHint: setup.scanTimedOut && session.discoveredHost == nil && !session.isLive,
                        onScan: { beginSetupScan() },
                        onConnect: { connectFromSetup($0) },
                        onBench: { startBenchFromSetup() },
                        onPairCompanion: { pairCompanionFromSetup() },
                        onApplyAircraft: { applySetupAircraftAndPanel(device: DeviceClass.setupDevice(metrics: metrics)) },
                        onStartFlying: { finishSetup(device: DeviceClass.setupDevice(metrics: metrics)) },
                        onRadioCheck: {
                            Task { @MainActor in
                                setup.radioCheckStatus = await cockpit.atc.playSetupRadioCheck()
                            }
                        }
                    )
                    .environmentObject(cockpit.atc)
                    .environmentObject(cockpit.panelSync)
                    .transition(reduceMotion ? .opacity : .opacity)
                }
            }
        }
        .environment(\.cockpitLink, cockpit.link)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .sheet(isPresented: $showInstructor) {
            InstructorView()
                .cockpitEnvironment(cockpit, entitlements: entitlements, demoMode: demoMode)
        }
        .sheet(isPresented: $showScenarios) {
            ScenarioPickerView()
                .cockpitEnvironment(cockpit, entitlements: entitlements, demoMode: demoMode)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(host: host, screen: screen, bench: bench, discoveredHost: session.discoveredHost, onRunSetupAgain: {
                showSettings = false
                setup.presentFullAssistant(device: DeviceClass.current())
                CockpitAudio.shared.setupMuted = true
                if !link.isBench { link.startBenchPreview() }
            }) { newHost, newScreen, newBench in
                bench = newBench
                host = newHost
                screen = newScreen
                navigator.release()
                FirstTimeSetupStore.unlockLocalNetwork()
                cockpit.startLocalNetworkServicesIfAllowed()
                link.start(host: newHost)
            }
            .cockpitEnvironment(cockpit, entitlements: entitlements, demoMode: demoMode)
            .aiATCConsentAlerts(atc: cockpit.atc)
        }
        .fullScreenCover(isPresented: $showPilotsGuide) {
            PilotsGuideView(initialLink: pilotsGuideLink, initialSearch: pilotsGuideSearch)
        }
        .sheet(isPresented: $showStore) {
            AvionicsStoreView()
                .cockpitEnvironment(cockpit, entitlements: entitlements, demoMode: demoMode)
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            cockpit.keyboard.onToggleATCDrawer = {
                withAnimation(.easeInOut(duration: 0.2)) { showATC.toggle() }
            }
            setup.presentIfNeeded(device: DeviceClass.current())
            if setup.isPresenting {
                CockpitAudio.shared.setupMuted = setup.step != .aiATC && !setup.connectionOnly
                if !link.isBench { link.startBenchPreview() }
                if reduceMotion && !cockpit.simulator.isPaused {
                    cockpit.simulator.togglePause()
                    setup.notePausedTrainerForReduceMotion()
                }
            }
            refreshConnectTipEligibility()
        }
        .onChange(of: setup.step) { _, step in
            if setup.isPresenting {
                CockpitAudio.shared.setupMuted = step != .aiATC && !setup.connectionOnly
                restoreBenchPreviewIfNeeded()
            }
            let launch = PilotsGuideContext.launchRequest()
            if launch.open {
                openPilotsGuide(link: launch.link ?? PilotsGuideContext.deepLink(for: screen), search: launch.search ?? "")
            }
        }
        .onChange(of: screen) { _, new in
            UserDefaults.standard.set(new.rawValue, forKey: SettingKey.screen)
            PilotProfileStore.shared.noteLastScreen(new)
            if new == .atcCoach { showATC = false }
        }
        .onChange(of: setup.isPresenting) { _, presenting in
            CockpitAudio.shared.setupMuted = presenting && !setup.connectionOnly && setup.step != .aiATC
            if !presenting, setup.shouldRestoreBenchAfterConnectionOnlyDismiss() {
                _ = setup.consumeBenchRestoreAfterConnectionOnlyScan()
                setup.restoreLiveAfterConnectionOnly = false
                bench = true
                navigator.release()
                link.start(host: host)
            } else if !presenting, setup.shouldRestoreLiveAfterConnectionOnlyDismiss() {
                let originalHost = setup.liveHostBeforeConnectionOnly.isEmpty ? host : setup.liveHostBeforeConnectionOnly
                let scanChangedSession = setup.connectionOnlyScanStarted
                setup.restoreLiveAfterConnectionOnly = false
                setup.connectionOnlyScanStarted = false
                _ = setup.consumeBenchRestoreAfterConnectionOnlyScan()
                let stillOriginalLive = !scanChangedSession
                    && link.isLive
                    && !link.isBench
                    && FirstTimeSetupStore.hostsMatch(endpoint: link.session.connectedEndpoint, chosen: originalHost)
                // An uninterrupted live session must keep GPS with the current navigator.
                // A Scan that went live to a probe host is not an confirmed Connect.
                if !stillOriginalLive {
                    bench = false
                    host = originalHost
                    navigator.release()
                    cockpit.resumeLink(host: originalHost)
                }
            } else if !presenting {
                setup.restoreLiveAfterConnectionOnly = false
                _ = setup.consumeBenchRestoreAfterConnectionOnlyScan()
            }
        }
        .onChange(of: duoSplitRightPane) { _, new in
            guard !PilotProfileStore.shared.isApplyingProfile else { return }
            PilotProfileStore.shared.notePaneChoice("duoSplitRightPane", value: new)
        }
        .onChange(of: gduFullPFD) { _, full in
            guard !PilotProfileStore.shared.isApplyingProfile else { return }
            PilotProfileStore.shared.noteSplitOrFull(full ? "full" : "split")
        }
        .aiATCConsentAlerts(atc: cockpit.atc)
    }

    private func openPilotsGuide(link: ManualDeepLink?, search: String = "") {
        pilotsGuideLink = link
        pilotsGuideSearch = search
        showPilotsGuide = true
    }

    private func applyDefaultDuoScreenIfNeeded(isDuo: Bool) {
        guard isDuo, !didApplyDefaultDuoScreen else { return }
        didApplyDefaultDuoScreen = true
        let launch = FirstTimeSetupStore.launchScreen(device: .duoUnfolded)
        // Secondary windows are opened for a specific Screen and must keep that choice.
        guard screen == launch || screen == .duoStack || screen == .pfd else { return }
        if FirstTimeSetupStore.storedDefaultPanel(for: .duoUnfolded) != nil {
            screen = FirstTimeSetupStore.resolvedDefaultPanel(for: .duoUnfolded)
        } else if let profileScreen = PilotProfileStore.shared.launchScreen(for: .duoUnfolded) {
            screen = profileScreen
        } else if UserDefaults.standard.string(forKey: SettingKey.screen) == nil {
            screen = .duoStack
        }
    }

    private func openConnectionSetup() {
        let wasLive = !bench && session.isLive && !session.isBench
        setup.presentConnectionStep()
        setup.restoreLiveAfterConnectionOnly = wasLive
        setup.liveHostBeforeConnectionOnly = wasLive ? host : ""
    }

    private func beginSetupScan() {
        FirstTimeSetupStore.unlockLocalNetwork()
        cockpit.startLocalNetworkServicesIfAllowed()
        setup.rememberBenchRestoreIfNeeded(
            persistedBench: bench,
            liveBenchSession: link.isBench && !link.isBenchPreview
        )
        bench = false
        setup.noteScanStarted()
        _ = setup.nextScanGeneration()
        if link.isBenchPreview || link.isBench {
            link.stop()
        }
        link.beginUserDiscovery(host: setup.manualHost)
        cockpit.armSetupScanTimeout()
        CockpitHaptics.softkeyTap()
    }

    private func connectFromSetup(_ rawHost: String) {
        let chosen = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !chosen.isEmpty else { return }
        FirstTimeSetupStore.unlockLocalNetwork()
        cockpit.startLocalNetworkServicesIfAllowed()
        bench = false
        host = chosen
        setup.manualHost = chosen
        setup.noteLiveConnectionChosen()
        cockpit.panelSync.persistSoloLeavingCompanion()
        navigator.release()
        link.beginUserDiscovery(host: chosen)
        CockpitHaptics.modeEngage()
        if setup.connectionOnly {
            setup.dismissConnectionOnly()
        } else {
            setup.advance()
        }
    }

    private func restoreBenchPreviewIfNeeded() {
        guard setup.isPresenting else { return }
        guard !setup.choseLiveConnection, !setup.choseCompanionPairing else { return }
        guard session.discoveredHost == nil, !session.isLive || session.isBench else { return }
        if !link.isBench {
            link.startBenchPreview()
        }
    }

    private func startBenchFromSetup() {
        setup.choseBench = true
        setup.choseLiveConnection = false
        setup.choseCompanionPairing = false
        setup.isScanning = false
        setup.restoreBenchAfterConnectionOnlyScan = false
        setup.restoreLiveAfterConnectionOnly = false
        bench = true
        cockpit.panelSync.persistSoloLeavingCompanion()
        navigator.release()
        link.start(host: host)
        CockpitHaptics.modeEngage()
        if setup.connectionOnly {
            setup.dismissConnectionOnly()
        } else {
            setup.advance()
        }
    }

    private func pairCompanionFromSetup() {
        FirstTimeSetupStore.unlockLocalNetwork()
        cockpit.panelSync.clearCompanionSetupSuspension()
        cockpit.startLocalNetworkServicesIfAllowed()
        cockpit.panelSync.role = .companion
        setup.choseCompanionPairing = true
        setup.choseLiveConnection = false
        setup.isScanning = false
        setup.restoreBenchAfterConnectionOnlyScan = false
        setup.restoreLiveAfterConnectionOnly = false
        CockpitHaptics.modeEngage()
        if setup.connectionOnly {
            setup.dismissConnectionOnly()
        } else {
            setup.advance()
        }
    }

    private func applySetupAircraftAndPanel(device: DeviceClass) {
        FirstTimeSetupStore.applyAircraft(AircraftProfile.forID(setup.selectedProfileID))
        FirstTimeSetupStore.applyTailNumber(setup.tailNumber, atc: cockpit.atc)
        FirstTimeSetupStore.saveDefaultPanel(setup.defaultPanel, for: device)
        screen = setup.defaultPanel
        computer.full = AircraftProfile.forID(setup.selectedProfileID).fuelFullGal
        computer.tabs = AircraftProfile.forID(setup.selectedProfileID).fuelTabsGal
    }

    private func finishSetup(device: DeviceClass) {
        if setup.step == .aircraft || setup.step == .aiATC {
            applySetupAircraftAndPanel(device: device)
        }
        let typedHost = setup.chosenHost
        if !setup.choseLiveConnection, !typedHost.isEmpty {
            host = typedHost
            setup.choseLiveConnection = true
            bench = false
        }
        if setup.choseBench {
            bench = true
            if !link.isBench { link.start(host: host) }
        } else if setup.choseLiveConnection || setup.choseCompanionPairing {
            bench = false
            if setup.choseLiveConnection, !host.isEmpty, !alreadyConnected(to: host) {
                link.beginUserDiscovery(host: host)
            }
        } else if link.isBenchPreview {
            link.stop()
        }
        let shouldResumeTrainer = setup.consumePausedTrainerForReduceMotion()
        setup.finish()
        CockpitAudio.shared.setupMuted = false
        cockpit.startLocalNetworkServicesIfAllowed()
        cockpit.restorePanelSyncRoleAfterSetupIfNeeded()
        if !setup.choseBench && !link.isBench {
            cockpit.resumeLink(host: host)
        }
        if shouldResumeTrainer, cockpit.simulator.isPaused, bench || link.isBench {
            cockpit.simulator.togglePause()
        }
        refreshConnectTipEligibility()
        CockpitHaptics.modeEngage()
    }

    private func alreadyConnected(to host: String) -> Bool {
        guard link.isLive, !link.isBench else { return false }
        return FirstTimeSetupStore.hostsMatch(endpoint: link.session.connectedEndpoint, chosen: host)
    }

    private func refreshConnectTipEligibility() {
        let eligible = FirstTimeSetupStore.hasCompleted()
            && FirstTimeSetupStore.launchCount() >= 2
            && (bench || session.isBench)
        ConnectFromStatusPillTip.eligible = eligible
    }

    @ViewBuilder
    private func lockedScreenPlaceholder(device: DeviceClass) -> some View {
        let locked = screen.panelIDs.first { !entitlements.isUnlocked($0) && !demoMode.isDemoActive(for: $0) }
        if let locked, let module = PanelRegistry.module(for: locked) {
            module.makeView(context: PanelContext(device: device, isDemo: false))
        } else {
            Text("This panel is not available on this device.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
        }
    }

    @ViewBuilder
    private var demoWatermarkIfNeeded: some View {
        if let panel = screen.panelIDs.first(where: { demoMode.isDemoActive(for: $0) && !entitlements.isUnlocked($0) }) {
            DemoWatermarkOverlay(
                panelName: PanelRegistry.displayName(for: panel),
                remaining: demoMode.remaining(for: panel),
                onUpgrade: { showStore = true }
            )
        }
    }
}

// MARK: - Telemetry-Isolated Top Chrome & 2-Column Cockpit Layout Switcher

private struct NavigatorAlertsHost: View {
    @ObservedObject var navigator: Navigator

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .alert("Missed approach point", isPresented: $navigator.missedPrompt) {
                Button("Remain Suspended", role: .cancel) {}
                Button("Activate GPS Missed Approach") { navigator.activateMissed() }
            }
            .alert("Hold-in-Lieu of Procedure Turn", isPresented: $navigator.hilptPrompt) {
                Button("Fly Hold (Course Reversal)") { navigator.acceptHILPT() }
                Button("Continue Inbound (NoPT)") { navigator.skipHILPT() }
            } message: {
                Text("Approaching \(navigator.target?.ident ?? "fix"). Fly published course reversal hold or proceed inbound?")
            }
    }
}

private struct InstructorToolbarButton: View {
    @ObservedObject var tracker: ApproachTracker
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: tracker.isRecording ? "record.circle.fill" : "graduationcap.fill")
                .font(.body)
                .foregroundStyle(tracker.isRecording ? .red : .gray)
                .padding(6)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Instructor, Debrief & MIDI")
    }
}

private struct QuickLayoutToggleButton: View {
    @Binding var screen: Screen

    var body: some View {
        if screen == .duoStack || screen == .duoSplit {
            Button {
                screen = screen == .duoStack ? .duoSplit : .duoStack
                CockpitHaptics.softkeyTap()
            } label: {
                Text(screen == .duoStack ? "Split" : "Stack")
                    .font(.caption.bold())
                    .foregroundStyle(.cyan)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(Color.cyan.opacity(0.15), in: Capsule())
            }
            .buttonStyle(.plain)
        } else if screen == .pfd || screen == .mfd {
            Button {
                screen = screen == .pfd ? .mfd : .pfd
                CockpitHaptics.softkeyTap()
            } label: {
                Text(screen == .pfd ? "MFD" : "PFD")
                    .font(.caption.bold())
                    .foregroundStyle(.cyan)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(Color.cyan.opacity(0.15), in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }
}

/// Telemetry-isolated Screen Switcher using explicit Buttons inside a dark 2-column cockpit Popover.
/// Observes ZERO high-frequency ObservableObjects so every tap fires instantaneously and fits within 626 pt.
private struct ScreenSwitcherButton: View {
    @Binding var screen: Screen
    let isDuoUnfolded: Bool
    let deviceClass: DeviceClass
    let supportsWindows: Bool
    let onOpenWindow: (Screen) -> Void
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
            CockpitHaptics.softkeyTap()
        } label: {
            Image(systemName: "square.grid.2x2")
                .font(.body)
                .foregroundStyle(isPresented ? .cyan : .gray)
                .padding(6)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Switch Cockpit Screen")
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            ScreenSwitcherPopover(
                screen: $screen,
                isDuoUnfolded: isDuoUnfolded,
                deviceClass: deviceClass,
                supportsWindows: supportsWindows,
                onSelect: { chosen in
                    screen = chosen
                    isPresented = false
                    CockpitHaptics.softkeyTap()
                },
                onOpenWindow: { chosen in
                    isPresented = false
                    onOpenWindow(chosen)
                    CockpitHaptics.softkeyTap()
                }
            )
            .presentationCompactAdaptation(.popover)
        }
    }
}

private struct ScreenSwitcherPopover: View {
    @Binding var screen: Screen
    let isDuoUnfolded: Bool
    let deviceClass: DeviceClass
    let supportsWindows: Bool
    let onSelect: (Screen) -> Void
    let onOpenWindow: (Screen) -> Void
    @EnvironmentObject private var entitlements: EntitlementManager
    @EnvironmentObject private var demoMode: DemoModeManager

    private let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    private var instrumentChoices: [Screen] {
        Screen.availableInstruments(on: deviceClass, entitlements: entitlements, demo: demoMode)
    }

    private var layoutChoices: [Screen] {
        let layouts = Screen.availableLayouts(on: deviceClass, entitlements: entitlements, demo: demoMode)
        if isDuoUnfolded {
            return layouts.filter { $0 != .duoStack && $0 != .duoSplit }
        }
        return layouts
    }

    private func icon(for s: Screen) -> String {
        switch s {
        case .duoStack: return "rectangle.split.1x2.fill"
        case .duoSplit: return "rectangle.split.2x1.fill"
        case .pfd: return "airplane"
        case .mfd: return "map.fill"
        case .gtn: return "point.topleft.down.to.point.bottomright.curvepath"
        case .dual: return "square.stack.fill"
        case .gi275: return "gauge.with.needle"
        case .controls: return "slider.horizontal.3"
        case .atcCoach: return "waveform.and.mic"
        case .pfdMfd: return "rectangle.split.2x1"
        case .pfdGtn: return "sidebar.right"
        case .quad: return "square.grid.2x2.fill"
        case .panel: return "rectangle.split.3x1.fill"
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if isDuoUnfolded {
                    sectionHeader("IPHONE DUO LAYOUTS")
                    LazyVGrid(columns: columns, spacing: 8) {
                        screenTile(.duoStack)
                        screenTile(.duoSplit)
                    }
                }

                sectionHeader("INSTRUMENTS")
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(instrumentChoices, id: \.self) { choice in
                        screenTile(choice)
                    }
                }

                sectionHeader(isDuoUnfolded ? "OTHER PANEL LAYOUTS" : "MULTI-PANEL LAYOUTS")
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(layoutChoices, id: \.self) { choice in
                        screenTile(choice)
                    }
                }

                if supportsWindows {
                    Divider().background(Color(white: 0.25))
                    sectionHeader("OPEN IN NEW WINDOW")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(instrumentChoices, id: \.self) { choice in
                                Button {
                                    onOpenWindow(choice)
                                } label: {
                                    Text(choice.pickerTitle)
                                        .font(.caption.bold())
                                        .padding(.horizontal, 10).padding(.vertical, 6)
                                        .background(Color(white: 0.2), in: Capsule())
                                        .foregroundStyle(.white)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(14)
        }
        .frame(width: 360)
        .frame(maxHeight: 470)
        .background(Color(white: 0.10))
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.gray)
    }

    private func screenTile(_ choice: Screen) -> some View {
        let active = screen == choice
        return Button {
            onSelect(choice)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon(for: choice))
                    .font(.subheadline)
                    .foregroundStyle(active ? .black : .cyan)
                    .frame(width: 20)
                Text(choice.pickerTitle)
                    .font(.caption.bold())
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .foregroundStyle(active ? .black : .white)
                Spacer(minLength: 2)
                if active {
                    Image(systemName: "checkmark")
                        .font(.caption.bold())
                        .foregroundStyle(.black)
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
            .background(active ? Color.cyan : Color(white: 0.18), in: RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).stroke(active ? Color.cyan : Color(white: 0.28), lineWidth: 1) }
        }
        .buttonStyle(.plain)
    }
}

/// Docked 36 pt Offline Flight Trainer + Cockpit Chrome Bar shown above instruments ONLY in Trainer mode.
private struct DockedTrainerTopBar: View {
    @ObservedObject var simulator: FlightSimulator
    @ObservedObject var atc: ATCEngine
    let tracker: ApproachTracker
    let link: XPlaneLink
    let connext: ConnextBridge
    @Binding var screen: Screen
    @Binding var showATC: Bool
    @Binding var duoSplitRightPane: String
    let isDuoSplit: Bool
    let isDuoUnfolded: Bool
    let supportsWindows: Bool
    let occlusionPadding: EdgeInsets
    let onOpenScenarios: () -> Void
    let onOpenInstructor: () -> Void
    let onOpenSettings: () -> Void
    var onOpenConnection: () -> Void = {}
    let onOpenHelp: () -> Void
    let onCollapseBar: () -> Void
    let onOpenWindow: (Screen) -> Void

    @State private var showSimControls = false

    private var atcActive: Bool {
        if isDuoSplit { return duoSplitRightPane == "ATC" }
        return showATC || screen == .atcCoach
    }

    private var stepTag: String {
        if atc.atcMode == .freeFlightAI {
            if atc.isListeningMic { return "TX" }
            if atc.filedIFRFlight != nil {
                let khz = atc.activeIFRClearance.pendingHandoff?.frequencyKhz ?? atc.activeIFRClearance.activeFacilityFreqKhz
                return khz > 0 ? String(format: "AI %.2f", Double(khz) / 1000.0) : "AI IFR"
            }
            return "AI IFR"
        }
        guard !atc.steps.isEmpty else { return "ATC" }
        return "ATC \(min(atc.currentStepIndex + 1, atc.steps.count))/\(atc.steps.count)"
    }

    var body: some View {
        HStack(spacing: 6) {
            Button {
                onOpenScenarios()
                CockpitHaptics.softkeyTap()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "map.fill").font(.caption2)
                    Text(atc.activeScenario?.routeBadge ?? "TRAINER")
                        .font(.caption.bold().monospaced())
                        .lineLimit(1).minimumScaleFactor(0.75)
                    Text("· \(simulator.phase.rawValue)")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                }
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(Color.cyan.opacity(0.22), in: Capsule())
                .foregroundStyle(.cyan)
            }
            .buttonStyle(.plain)

            Button {
                simulator.togglePause()
                CockpitHaptics.modeEngage()
            } label: {
                Image(systemName: simulator.isPaused ? "play.fill" : "pause.fill")
                    .font(.caption.bold())
                    .frame(width: 26, height: 26)
                    .background(simulator.isPaused ? Color.green : Color(white: 0.22), in: Capsule())
                    .foregroundStyle(simulator.isPaused ? .black : .white)
            }
            .accessibilityLabel(simulator.isPaused ? "Resume" : "Pause")
            .buttonStyle(.plain)

            Button {
                simulator.cycleSimRate()
                CockpitHaptics.softkeyTap()
            } label: {
                Text("\(Int(simulator.simRate))×")
                    .font(.caption2.bold().monospacedDigit())
                    .padding(.horizontal, 8).frame(height: 26)
                    .background(simulator.simRate > 1 ? Color.orange : Color(white: 0.22), in: Capsule())
                    .foregroundStyle(simulator.simRate > 1 ? .black : .white)
            }
            .buttonStyle(.plain)

            Button {
                showSimControls.toggle()
                CockpitHaptics.softkeyTap()
            } label: {
                Label("Sim", systemImage: "slider.horizontal.3")
                    .font(.caption2.bold())
                    .padding(.horizontal, 8).frame(height: 26)
                    .background(showSimControls ? Color.cyan : Color(white: 0.22), in: Capsule())
                    .foregroundStyle(showSimControls ? .black : .white)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showSimControls) {
                SimControlsPopover()
                    .environmentObject(simulator)
                    .environmentObject(atc)
                    .environmentObject(connext)
            }

            if screen != .atcCoach {
                Button {
                    if isDuoSplit {
                        duoSplitRightPane = (duoSplitRightPane == "ATC") ? "MFD" : "ATC"
                    } else {
                        withAnimation(.easeInOut(duration: 0.2)) { showATC.toggle() }
                    }
                    atc.markATCRead()
                    CockpitHaptics.softkeyTap()
                } label: {
                    HStack(spacing: 4) {
                        if atc.hasUnreadATC && !atcActive {
                            Circle().fill(Color.orange).frame(width: 7, height: 7)
                        }
                        Image(systemName: atc.isListeningMic ? "mic.fill" : "waveform.and.mic")
                        Text(stepTag).monospacedDigit()
                    }
                    .font(.caption2.bold())
                    .padding(.horizontal, 9).frame(height: 26)
                    .background(atc.isListeningMic ? Color.red : (atcActive ? Color.green : (atc.hasUnreadATC ? Color.orange.opacity(0.32) : Color(white: 0.22))), in: Capsule())
                    .foregroundStyle(atc.isListeningMic ? .white : (atcActive ? .black : (atc.hasUnreadATC ? .orange : .white)))
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 4)

            CockpitStatusPill(status: CockpitConnectionStatus.from(isLive: link.isLive && !link.isBench, isBench: link.isBench)) {
                onOpenConnection()
                CockpitHaptics.softkeyTap()
            }

            QuickLayoutToggleButton(screen: $screen)

            ScreenSwitcherButton(
                screen: $screen,
                isDuoUnfolded: isDuoUnfolded,
                deviceClass: isDuoUnfolded ? .duoUnfolded : DeviceClass.current(),
                supportsWindows: supportsWindows,
                onOpenWindow: onOpenWindow
            )

            InstructorToolbarButton(tracker: tracker) {
                onOpenInstructor()
                CockpitHaptics.softkeyTap()
            }

            PilotsGuideHelpButton {
                onOpenHelp()
                CockpitHaptics.softkeyTap()
            }

            Button {
                onOpenSettings()
                CockpitHaptics.softkeyTap()
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.body)
                    .foregroundStyle(.gray)
                    .padding(6)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")

            Button {
                onCollapseBar()
                CockpitHaptics.softkeyTap()
            } label: {
                Image(systemName: "chevron.up")
                    .font(.caption.bold())
                    .foregroundStyle(.gray)
                    .padding(6)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Hide Trainer Bar")
        }
        .padding(.leading, 10)
        .padding(.trailing, max(10, occlusionPadding.trailing))
        .frame(height: 36)
        .background(Color(white: 0.08))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color(white: 0.20)).frame(height: 1)
        }
    }
}

struct SettingsView: View {
    @State var host: String
    @State var screen: Screen
    @State var bench: Bool
    let discoveredHost: String?
    var onRunSetupAgain: () -> Void = {}
    let save: (String, Screen, Bool) -> Void
    @EnvironmentObject private var computer: EngineComputer
    @EnvironmentObject private var atc: ATCEngine
    @EnvironmentObject private var panelSync: PanelSync
    @EnvironmentObject private var connext: ConnextBridge
    @EnvironmentObject private var fmsBridge: XPlaneFMSBridge
    @EnvironmentObject private var link: XPlaneLink
    @EnvironmentObject private var rsg: RealSimGearGFC500
    @EnvironmentObject private var midi: MIDIKnobController
    @EnvironmentObject private var keyboard: KeyboardShortcutManager
    @EnvironmentObject private var entitlements: EntitlementManager
    @EnvironmentObject private var demoMode: DemoModeManager
    @ObservedObject private var audio = CockpitAudio.shared
    @AppStorage(SettingKey.aircraftProfile) private var profileID = AircraftProfile.sr22G1.id
    @AppStorage(SettingKey.oilTempSourceUnit) private var oilTempSourceUnit = EngineComputer.OilTempSourceUnit.auto.rawValue
    @AppStorage(SettingKey.vr) private var vr = 70
    @AppStorage(SettingKey.vx) private var vx = 78
    @AppStorage(SettingKey.vy) private var vy = 101
    @AppStorage(SettingKey.vg) private var vg = 88
    @AppStorage(SettingKey.vref) private var vref = 80
    @AppStorage(SettingKey.cockpitHaptics) private var cockpitHaptics = true
    @AppStorage(SettingKey.pfdSvt60Fps) private var svt60Fps = false
    @AppStorage("autoFlexPose") private var autoFlexPose = true
    @AppStorage("floatingPTTEnabled") private var floatingPTTEnabled = !ProcessInfo.processInfo.isiOSAppOnMac
    @AppStorage(SettingKey.showCockpitTips) private var showCockpitTips = true
    @State private var vhfFilterEnabled = CockpitAudio.shared.vhfDSP.vhfFilterEnabled
    @State private var showStore = false
    @State private var showPilotsGuide = false
    @ObservedObject private var profileStore = PilotProfileStore.shared
    @ObservedObject private var profileSync = CloudProfileSyncEngine.shared
    @Environment(\.dismiss) private var dismiss

    private var activeProfile: AircraftProfile { AircraftProfile.forID(profileID) }

    private var settingsDeviceClass: DeviceClass { DeviceClass.current() }

    private var availableScreens: [Screen] {
        Screen.availableInstruments(on: settingsDeviceClass, entitlements: entitlements, demo: demoMode)
            + Screen.availableLayouts(on: settingsDeviceClass, entitlements: entitlements, demo: demoMode)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                HardwareKeyCaptureOverlay(manager: keyboard)
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)
                Form {
                Section("First-Time Setup") {
                    Button("Run Setup Assistant Again") {
                        onRunSetupAgain()
                        CockpitHaptics.softkeyTap()
                    }
                    Toggle("Show Cockpit Tips", isOn: $showCockpitTips)
                    Text("Tips appear once, in context, and never cover panel controls.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("Pilot's Guide") {
                    Button {
                        showPilotsGuide = true
                        CockpitHaptics.softkeyTap()
                    } label: {
                        Label("Pilot's Guide", systemImage: "book.closed")
                    }
                    Text("Offline chapters, search, and the printable kneeboard PDF.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                PilotProfileSettingsSections(
                    store: profileStore,
                    sync: profileSync,
                    host: $host,
                    screen: $screen,
                    bench: $bench,
                    deviceClass: settingsDeviceClass
                )
                AIATCSettingsFormSections()
                Section("ATC Radio & Coach") {
                    LabeledContent("Tail Number") {
                        TextField("N224SR", text: $atc.tailNumber)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("ATC Aircraft Type") {
                        TextField(activeProfile.atcTelephony, text: $atc.customAircraftType)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                    Picker("ATC Mode", selection: $atc.atcMode) {
                        ForEach(ATCMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    Toggle("VHF AM Radio Headset Filter (300–3kHz + Static)", isOn: $vhfFilterEnabled)
                        .onChange(of: vhfFilterEnabled) { _, on in
                            CockpitAudio.shared.vhfDSP.vhfFilterEnabled = on
                        }
                    Toggle("Ambient Party-Line Traffic Chatter", isOn: $atc.aiPartyLineEnabled)
                    Toggle("Proactive Handoffs & Deviation Callouts", isOn: $atc.proactiveHandoffsEnabled)
                    Toggle("Floating Yoke PTT Button (Draggable)", isOn: $floatingPTTEnabled)
                }
                Section("Keyboard Shortcuts (Hold Spacebar = Default PTT)") {
                    Text("Tap any action and press a key (or modifier + key) on your keyboard to bind it. Press Esc to cancel.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let learning = keyboard.learningAction {
                        Text("Listening for key for \"\(learning.rawValue)\"... (press Esc to cancel)")
                            .font(.caption.bold())
                            .foregroundStyle(.cyan)
                    }
                    ForEach(KeyboardShortcutManager.Action.allCases) { action in
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(action.rawValue).font(.subheadline)
                                Text(action.category).font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(keyboard.learningAction == action ? "Press Key..." : keyboard.bindingLabel(for: action)) {
                                keyboard.learningAction = (keyboard.learningAction == action) ? nil : action
                                CockpitHaptics.softkeyTap()
                            }
                            .buttonStyle(.bordered)
                            .tint(keyboard.learningAction == action ? .cyan : .secondary)
                            if keyboard.bindings[action] != nil {
                                Button {
                                    keyboard.clearBinding(for: action)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .accessibilityLabel("Clear binding for \(action.rawValue)")
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    Button("Reset Keyboard Shortcuts to Defaults", role: .destructive) {
                        keyboard.resetToDefaults()
                    }
                }
                Section("Standalone Offline Flight Trainer (No X-Plane needed)") {
                    Toggle("Offline Flight Trainer Mode (22 Scenarios + ATC)", isOn: $bench)
                    Text("Run every instrument (PFD/SVT, MFD/EIS, GTN 650Xi, GFC 500, Radios, GI 275) offline with 22 real FAA flight plans, live ATIS, virtual ATC, and EFB copy-by-ear readback practice.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if bench {
                        Picker("Radio Coach Mode", selection: $atc.coachMode) {
                            ForEach(RadioCoachMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        Picker("Controller Speech Pace", selection: $atc.controllerPace) {
                            ForEach(ControllerPace.allCases) { p in
                                Text(p.rawValue).tag(p)
                            }
                        }
                        Toggle("Copy-by-Ear (Mask Clearances for EFB Scratchpad)", isOn: $atc.copyByEarEnabled)
                        Toggle("Voice Mic Readback Check (On-Device)", isOn: $atc.voiceRecognitionEnabled)
                        Toggle("Proactive ATC Handoffs", isOn: $atc.proactiveHandoffsEnabled)
                    }
                }
                Section("X-Plane 12 Host (leave blank for automatic BECN discovery)") {
                    if panelSync.role == .companion {
                        Text("Companion Mode active — X-Plane telemetry & autopilot commands route through your Mac Master.")
                            .font(.caption)
                            .foregroundStyle(.cyan)
                    } else {
                        TextField("Auto-discover or e.g. 127.0.0.1 or 192.168.1.20:49000", text: $host)
                            .keyboardType(.numbersAndPunctuation)
                            .autocorrectionDisabled()
                        if let found = discoveredHost {
                            Button("Use discovered X-Plane at \(found)") { host = found }
                                .foregroundStyle(.cyan)
                        }
                        Button("Reconnect") {
                            link.start(host: host)
                            CockpitHaptics.softkeyTap()
                        }
                    }
                    LabeledContent("Connection", value: link.isLive
                                   ? "LIVE (\(link.session.connectedEndpoint.isEmpty ? "X-Plane" : link.session.connectedEndpoint))"
                                   : (link.session.connectedEndpoint.isEmpty ? "Disconnected" : link.session.connectedEndpoint))
                    if !link.session.lastCommandSent.isEmpty {
                        LabeledContent("Last Command (\(link.session.commandsSent))", value: link.session.lastCommandSent)
                            .font(.caption.monospaced())
                    }
                    if let err = link.session.lastSendError {
                        Text("UDP Error: \(err)").font(.caption).foregroundStyle(.red)
                    }
                }
                Section("Multi-Device Sync (Mac ↔ iPad Mini)") {
                    Picker("Sync Role", selection: $panelSync.role) {
                        ForEach(PanelSync.Role.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    LabeledContent("Status", value: panelSync.status)
                    if panelSync.role == .master {
                        LabeledContent("Pairing Code") {
                            Text(PairingCode.formatted(panelSync.masterCode))
                                .font(.body.monospaced())
                                .textSelection(.enabled)
                        }
                        Button("New Code (Disconnects Paired Devices)", role: .destructive) {
                            panelSync.renewMasterCode()
                        }
                    }
                    if panelSync.role == .companion {
                        TextField("Pairing code shown on the Mac", text: $panelSync.companionCode)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .font(.body.monospaced())
                    }
                    if panelSync.role == .companion {
                        TextField("Optional Mac IP (leave blank for Bonjour)", text: $panelSync.manualMasterHost)
                            .keyboardType(.numbersAndPunctuation)
                            .autocorrectionDisabled()
                    }
                    Text("Set Mac to Master and iPad Mini to Companion on the same Wi-Fi, then enter the Mac's pairing code on the iPad once. The connection is encrypted. All telemetry, autopilot buttons, knobs, and flight plans stay 100% synced.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("ForeFlight & Connext") {
                    Toggle("Wi-Fi Flight Stream Bridge (:8765)", isOn: $connext.wifiBridgeEnabled)
                    if let url = connext.bridgeURLString {
                        LabeledContent("Bridge URL") {
                            Text(url)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                    Button("Rotate Access Code") {
                        connext.rotateAccessCode()
                        CockpitHaptics.softkeyTap()
                    }
                    Toggle("Auto-Import Flight Plans from Clipboard", isOn: $connext.watchClipboard)
                    Toggle("Broadcast GDL90 Ownship & Traffic (:4000)", isOn: $connext.gdl90Enabled)
                    if connext.gdl90Enabled {
                        LabeledContent("GDL90 Packets Sent", value: "\(connext.gdl90PacketsSent)")
                            .font(.caption.monospacedDigit())
                    }
                    LabeledContent("Bridge Status", value: connext.lastStatus)
                        .font(.caption)
                }
                Section("Hardware & External Devices") {
                    Toggle("Auto-Connect RealSimGear GFC 500", isOn: $rsg.enabled)
                    Toggle("Physical GFC 500 Mode (Show GI 275 Standby on Screen)", isOn: $rsg.physicalReplacesOnScreen)
                    HStack {
                        Circle().fill(rsg.isConnected ? Color.green : Color.orange).frame(width: 10, height: 10)
                        Text(rsg.statusText).font(.subheadline)
                        Spacer()
                        if rsg.isConnected {
                            Button("Disconnect") { rsg.disconnect() }
                        } else {
                            Button("Scan USB") { rsg.scanAndConnect() }
                        }
                    }
                    if let err = rsg.lastError {
                        Text("RealSimGear Error: \(err)").font(.caption).foregroundStyle(.red)
                    }
                    if !rsg.availablePorts.isEmpty {
                        Picker("USB Serial Port", selection: Binding(
                            get: { rsg.selectedPort },
                            set: { rsg.connect(port: $0) }
                        )) {
                            Text("None").tag("")
                            ForEach(rsg.availablePorts, id: \.self) { port in
                                Text(URL(fileURLWithPath: port).lastPathComponent).tag(port)
                            }
                        }
                    }
                    if !rsg.deviceBanner.isEmpty {
                        LabeledContent("Firmware", value: rsg.deviceBanner).font(.caption.monospaced())
                    }
                    LabeledContent("Last Serial Token", value: rsg.lastRawToken).font(.caption.monospaced())
                    DisclosureGroup("Customize / Learn GFC 500 Tokens") {
                        ForEach(RealSimGearGFC500.GFCAction.allCases) { action in
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(action.rawValue).font(.subheadline)
                                    Text(rsg.customBindings[action] ?? "Default RSG mapping")
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if rsg.learningAction == action {
                                    Button("Press / Turn…") { rsg.learningAction = nil }
                                        .buttonStyle(.borderedProminent).tint(.orange)
                                } else {
                                    Button("Learn") { rsg.learningAction = action }
                                        .buttonStyle(.bordered)
                                }
                                if rsg.customBindings[action] != nil {
                                    Button(role: .destructive) { rsg.clearCustomBinding(for: action) } label: {
                                        Image(systemName: "xmark.circle")
                                    }
                                    .accessibilityLabel("Clear binding for \(action.rawValue)")
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        if !rsg.customBindings.isEmpty {
                            Button("Reset All to RSG Defaults", role: .destructive) { rsg.clearAllCustomBindings() }
                        }
                    }

                    Toggle("Master Cockpit Audio (Cavalry Charge, C-Chord)", isOn: $audio.enabled)
                    Toggle("Voice Callouts (Minimums, 500, Traffic, Terrain)", isOn: $audio.voiceEnabled)
                        .disabled(!audio.enabled)
                    HStack {
                        Button("Test Cavalry Charge") { audio.playAutopilotDisconnect() }
                        Spacer()
                        Button("Test Minimums") { audio.callMinimums() }
                    }

                    HStack {
                        Text(midi.connectedSources.isEmpty ? "No MIDI devices connected" : midi.connectedSources.joined(separator: ", "))
                            .font(.caption).foregroundStyle(midi.connectedSources.isEmpty ? Color.secondary : Color.green)
                        Spacer()
                        Button("Reconnect") {
                            midi.reconnect()
                            CockpitHaptics.softkeyTap()
                        }
                    }
                    if let err = midi.lastError {
                        Text("MIDI Error: \(err)").font(.caption).foregroundStyle(.red)
                    }
                    Toggle("Relative Endless Encoders (e.g. X-Touch MC Mode)", isOn: $midi.relativeEncoders)
                    LabeledContent("Last MIDI Event", value: midi.lastEventDescription)
                        .font(.caption.monospaced())
                    DisclosureGroup("CoreMIDI Rotary Knob Bindings") {
                        ForEach(MIDIKnobController.Action.allCases) { action in
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(action.rawValue).font(.subheadline)
                                    Text(midi.bindings[action]?.label ?? "Not bound")
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if midi.learningAction == action {
                                    Button("Twist / Press…") { midi.learningAction = nil }
                                        .buttonStyle(.borderedProminent).tint(.orange)
                                } else {
                                    Button("Learn") { midi.learningAction = action }
                                        .buttonStyle(.bordered)
                                }
                                if midi.bindings[action] != nil {
                                    Button(role: .destructive) { midi.clearBinding(for: action) } label: {
                                        Image(systemName: "xmark.circle")
                                    }
                                    .accessibilityLabel("Clear binding for \(action.rawValue)")
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        if !midi.bindings.isEmpty {
                            Button("Clear All MIDI Bindings", role: .destructive) { midi.clearAllBindings() }
                        }
                    }
                }
                Section("Engine Telemetry Units") {
                    Picker("Oil Temp Dataref Unit", selection: $oilTempSourceUnit) {
                        ForEach(EngineComputer.OilTempSourceUnit.allCases, id: \.rawValue) { unit in
                            Text(unit.rawValue).tag(unit.rawValue)
                        }
                    }
                }
                Section("X-Plane 12 Flight Plan Sync (G1000 / FMS)") {
                    LabeledContent("2-Way FMS Bridge", value: fmsBridge.status)
                    HStack {
                        Button("Push Plan to X-Plane") { fmsBridge.pushActivePlanNow() }
                            .disabled(!fmsBridge.isBridgeConnected || panelSync.role == .companion)
                        Spacer()
                        Button("Reconnect") {
                            fmsBridge.restart()
                            CockpitHaptics.softkeyTap()
                        }
                        Spacer()
                        Button("Export .fms File") { _ = fmsBridge.exportActivePlanToFMSFile() }
                    }
                    Text("Drop tools/XAvionics_FMS_Bridge.lua into X-Plane 12/Resources/plugins/FlyWithLua/Scripts/ for automatic 2-way G1000 flight plan sync.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("Aircraft Profile (V-speeds, Smart Glide & Fuel)") {
                    Picker("Aircraft", selection: $profileID) {
                        ForEach(AircraftProfile.all) { p in
                            Text("\(p.name) (\(p.engine))").tag(p.id)
                        }
                    }
                    .onChange(of: profileID) { _, newID in
                        let p = AircraftProfile.forID(newID)
                        p.apply()
                        computer.full = p.fuelFullGal
                        computer.tabs = p.fuelTabsGal
                    }
                    Text("Glide \(String(format: "%.1f", activeProfile.glideRatio)):1 @ \(activeProfile.vg) kt · \(Int(activeProfile.fuelFullGal)) gal usable (\(Int(activeProfile.fuelTabsGal)) tabs)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("\(activeProfile.name) V-speed bugs, knots (0 hides one)") {
                    ForEach([("Vr", $vr), ("Vx", $vx), ("Vy", $vy), ("Vg", $vg), ("Vref", $vref)], id: \.0) { name, speed in
                        LabeledContent(name) {
                            TextField("0", value: speed, format: .number)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                }
                Section("This window shows") {
                    Picker("Screen", selection: $screen) {
                        ForEach(availableScreens, id: \.self) { Text($0.pickerTitle) }
                    }
                }
                if AvionicsFeatureFlag.isStoreEnabled {
                    Section("Avionics Store") {
                        Button {
                            showStore = true
                            CockpitHaptics.softkeyTap()
                        } label: {
                            Label("Avionics Store / Upgrades", systemImage: "cart")
                        }
                        Text("Buy extra panel packs, restore purchases, or try a demo.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Restore Purchases") {
                            Task {
                                try? await entitlements.restore()
                                CockpitHaptics.softkeyTap()
                            }
                        }
                    }
                }
                Section("iPhone Duo & Display Ergonomics") {
                    Toggle("Cockpit Haptic Detents (Knobs & Keys)", isOn: $cockpitHaptics)
                    Toggle("ProMotion 60 FPS Synthetic Vision", isOn: $svt60Fps)
                    Toggle("Auto Desk-Stand Flex Pose (Horizontal Hinge)", isOn: $autoFlexPose)
                }
                Section("Keyboard or hardware knob box") {
                    Text("Every shortcut uses Option. Arrows set HDG/ALT; with Shift, CRS/OBS and Pitch Wheel. -/= Baro, [/] COM, Option+C CDI, Option+U OBS/UNSUSP, Option+Shift+A AP DISC.")
                        .font(.footnote)
                    }
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                Button("Done") {
                    save(host, screen, bench)
                    PilotProfileStore.shared.captureActiveProfileFromRuntime()
                    dismiss()
                }
            }
            .sheet(isPresented: $showStore) {
                AvionicsStoreView()
                    .environmentObject(entitlements)
                    .environmentObject(demoMode)
            }
            .fullScreenCover(isPresented: $showPilotsGuide) {
                PilotsGuideView(initialLink: .quickStart)
            }
        }
    }
}

// MARK: - Telemetry-Isolated Panel Containers

private struct PFDPanelSlot: View {
    @ObservedObject var link: XPlaneLink
    let navigator: Navigator
    let computer: EngineComputer

    var body: some View {
        PFDView(navigator: navigator, computer: computer, apDisconnected: link.apDisconnected,
                gfc: link.gfcStatus, toggleESP: { link.toggleESP() },
                values: link.values, isLive: link.isLive, traffic: link.traffic,
                set: { link.set($0, to: $1) })
    }
}

private struct PortraitPFDPanelSlot: View {
    @ObservedObject var link: XPlaneLink
    let navigator: Navigator

    var body: some View {
        PortraitPFDView(navigator: navigator, gfc: link.gfcStatus,
                        apDisconnected: link.apDisconnected,
                        values: link.values, isLive: link.isLive, traffic: link.traffic,
                        set: { link.set($0, to: $1) })
    }
}

private struct GI275PanelSlot: View {
    @ObservedObject var link: XPlaneLink
    let navigator: Navigator

    var body: some View {
        GI275View(navigator: navigator, values: link.values, isLive: link.isLive,
                  set: { link.set($0, to: $1) }, gfc: link.gfcStatus, toggleESP: { link.toggleESP() })
    }
}

private struct MFDPanelSlot: View {
    let link: XPlaneLink
    @ObservedObject var telemetry: PanelTelemetry
    let navigator: Navigator
    let computer: EngineComputer
    let showGTNKey: Bool
    var fitted: Bool = true
    var forceCompact: Bool = false
    var topTrailingReserve: CGFloat = 160
    var showSplitFullToggle: Bool = false
    let showFlightPlan: () -> Void

    @ViewBuilder
    var body: some View {
        let view = MFDView(navigator: navigator, computer: computer, values: telemetry.values,
                           isLive: telemetry.isLive, showFlightPlan: showFlightPlan,
                           showGTNKey: showGTNKey, topTrailingReserve: topTrailingReserve,
                           forceCompact: forceCompact, showSplitFullToggle: showSplitFullToggle,
                           traffic: telemetry.traffic,
                           set: { link.set($0, to: $1) })
        if fitted {
            Fitted { view }
        } else {
            view
        }
    }
}

private struct ControlsPanelSlot: View {
    let link: XPlaneLink
    @ObservedObject var telemetry: PanelTelemetry
    let navigator: Navigator
    let topPadding: CGFloat
    var fitted: Bool = true

    @ViewBuilder
    var body: some View {
        let view = ControlsView(navigator: navigator, level: { link.levelFlight() }, nudge: { link.nudge($0) },
                                gfc: telemetry.gfcStatus, toggleTrack: { link.toggleTrackMode() },
                                toggleESP: { link.toggleESP() }, setESPInterrupted: { link.setESPInterrupted($0) },
                                toggleVFR: { link.toggleVFRSquawk() },
                                values: telemetry.values, isLive: telemetry.isLive, identUntil: telemetry.identUntil,
                                topPadding: topPadding, fitted: fitted,
                                set: { link.set($0, to: $1) }, press: { link.press($0) })
        if fitted {
            Fitted { view }
        } else {
            view
        }
    }
}

private struct CompactGFCPanelSlot: View {
    let link: XPlaneLink
    @ObservedObject var telemetry: PanelTelemetry
    let navigator: Navigator

    var body: some View {
        CompactGFC500Bar(navigator: navigator, level: { link.levelFlight() }, nudge: { link.nudge($0) },
                         values: telemetry.values, isLive: telemetry.isLive,
                         identUntil: telemetry.identUntil, gfc: telemetry.gfcStatus,
                         toggleESP: { link.toggleESP() },
                         setESPInterrupted: { link.setESPInterrupted($0) },
                         toggleVFR: { link.toggleVFRSquawk() },
                         set: { link.set($0, to: $1) }, press: { link.press($0) })
    }
}

private struct GTNPanelSlot: View {
    let link: XPlaneLink
    @ObservedObject var telemetry: PanelTelemetry
    let navigator: Navigator
    let computer: EngineComputer
    let unit: Int
    let topPadding: CGFloat

    var body: some View {
        return GTNView(navigator: navigator, computer: computer, unit: unit, traffic: telemetry.traffic,
                       values: telemetry.values, isLive: telemetry.isLive, identUntil: telemetry.identUntil,
                       topPadding: topPadding,
                       set: { link.set($0, to: $1) },
                       press: { link.press($0) },
                       toggleVFR: { link.toggleVFRSquawk() })
    }
}

private extension View {
    func cockpitEnvironment(
        _ cockpit: Cockpit,
        entitlements: EntitlementManager,
        demoMode: DemoModeManager
    ) -> some View {
        self
            .environment(\.cockpitLink, cockpit.link)
            .environmentObject(cockpit.link)
            .environmentObject(cockpit.navigator)
            .environmentObject(cockpit.computer)
            .environmentObject(cockpit.connext)
            .environmentObject(cockpit.panelSync)
            .environmentObject(cockpit.fmsBridge)
            .environmentObject(cockpit.midi)
            .environmentObject(cockpit.rsgGfc500)
            .environmentObject(cockpit.tracker)
            .environmentObject(cockpit.alerts)
            .environmentObject(cockpit.simulator)
            .environmentObject(cockpit.atc)
            .environmentObject(cockpit.keyboard)
            .environmentObject(entitlements)
            .environmentObject(demoMode)
    }
}
