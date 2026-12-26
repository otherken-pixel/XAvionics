import SwiftUI

/// The one connection, navigator and engine computer that every window shares.
@MainActor
final class Cockpit: ObservableObject {
    let link = XPlaneLink()
    let navigator = Navigator()
    let computer = EngineComputer()
    let connext = ConnextBridge()
    let panelSync = PanelSync()
    let fmsBridge = XPlaneFMSBridge()
    let midi = MIDIKnobController()
    let rsgGfc500 = RealSimGearGFC500()
    let tracker = ApproachTracker()
    let alerts = AuralAlerts()
    let simulator = FlightSimulator()
    let atc = ATCEngine()
    let keyboard = KeyboardShortcutManager()
    let setup = FirstTimeSetupController()
    nonisolated(unsafe) private var tick: Timer?
    private var didStartFMSBridge = false
    private var didStartPanelSync = false
    private var panelSyncRoleSuspendedForSetup: PanelSync.Role?
    private var setupScanTimeoutTask: Task<Void, Never>?

    deinit {
        tick?.invalidate()
    }

    init() {
        PilotProfileStore.shared.bootstrap()
        PilotProfileStore.shared.attach(atc: atc)
        if let profileID = PilotProfileStore.shared.activeProfileID {
            CoachingSessionStore.shared.bootstrap(profileID: profileID)
        }
        navigator.attach(link)
        simulator.attach(link: link, navigator: navigator)
        atc.attach(link: link, navigator: navigator, simulator: simulator)
        link.onBenchStateChange = { [weak self] active in
            guard let self else { return }
            if active {
                Task { @MainActor in
                    // Wait for NavDatabase, AirportBook, and RunwayDatabase before building cold-boot scenario
                    var tries = 0
                    while self.navigator.isLoading && tries < 40 {
                        try? await Task.sleep(for: .milliseconds(100))
                        tries += 1
                    }
                    await self.simulator.ensureDatabasesLoaded()
                    await self.atc.ensureDatabasesLoaded()
                    guard self.link.isBench else { return }
                    if self.atc.activeScenario == nil {
                        await self.atc.ensureDefaultScenarioLoaded()
                    } else if self.atc.needsLoadInTrainer {
                        self.atc.restartCurrentScenario()
                    } else {
                        self.simulator.startLoop()
                    }
                }
            } else {
                self.simulator.stopLoop()
                self.atc.stopAll()
                // Going to the background also stops the trainer, but training carries on after that.
                if !UserDefaults.standard.bool(forKey: SettingKey.bench) {
                    self.navigator.restoreLivePlan()
                    self.atc.trainerEnded()
                }
            }
        }
        // Closed while training, and since switched back to X-Plane.
        if !UserDefaults.standard.bool(forKey: SettingKey.bench) { navigator.restoreLivePlan() }
        connext.start(navigator: navigator, link: link)
        FirstTimeSetupStore.onRerun = { [weak self] in
            self?.stopLocalNetworkServicesForSetupRerun()
        }
        // A relaunch mid-assistant must not bring Companion relay back before Bench, Connect, or Pair.
        if FirstTimeSetupStore.shouldPresentSetup() {
            panelSync.suspendCompanionForLocalSetup()
        }
        startLocalNetworkServicesIfAllowed()
        midi.start(link: link, navigator: navigator, atc: atc)
        keyboard.attach(link: link, navigator: navigator, simulator: simulator, atc: atc)
        rsgGfc500.start(link: link, navigator: navigator)
        tracker.start(link: link, navigator: navigator)
        alerts.start(link: link, navigator: navigator)
        atc.reloadPersistedSettings()
        CloudProfileSyncEngine.shared.start()
        tick = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.computer.update(self.link.isLive ? self.link.values : nil)
            }
        }
    }

    /// BECN, FMS UDP, PanelSync Bonjour, and related LAN sockets stay down until setup finishes or the pilot taps Connect / Scan / Pair.
    func startLocalNetworkServicesIfAllowed() {
        guard FirstTimeSetupStore.allowsLocalNetwork() else { return }
        if !didStartPanelSync {
            didStartPanelSync = true
            panelSync.start(navigator: navigator, link: link, atc: atc)
        }
        guard !didStartFMSBridge else { return }
        didStartFMSBridge = true
        fmsBridge.start(navigator: navigator, link: link)
    }

    func stopLocalNetworkServicesForSetupRerun() {
        panelSyncRoleSuspendedForSetup = panelSync.role
        panelSync.suspendCompanionForLocalSetup()
        panelSync.stop()
        fmsBridge.stop()
        didStartPanelSync = false
        didStartFMSBridge = false
        link.isCompanionRelayed = false
        link.onCompanionPress = nil
        link.onCompanionSet = nil
        link.onCompanionLevel = nil
        link.onCompanionNudge = nil
        link.onCompanionToggleTrack = nil
        link.onCompanionToggleESP = nil
        link.onCompanionSetESPInterrupted = nil
        link.onCompanionToggleVFR = nil
        link.stop()
    }

    /// If setup is skipped after a companion rerun, resume the still-persisted Companion role.
    /// Bench and Connect persist Solo. Pair keeps Companion.
    func restorePanelSyncRoleAfterSetupIfNeeded() {
        defer { panelSyncRoleSuspendedForSetup = nil }
        if setup.choseBench || setup.choseLiveConnection {
            panelSync.persistSoloLeavingCompanion()
            return
        }
        if setup.choseCompanionPairing {
            panelSync.clearCompanionSetupSuspension()
            return
        }
        panelSync.resumeSuspendedCompanionIfNeeded()
    }

    func cancelSetupScanTimeout() {
        setupScanTimeoutTask?.cancel()
        setupScanTimeoutTask = nil
    }

    func resumeLink(host: String) {
        let setupActive = FirstTimeSetupStore.shouldPresentSetup() || setup.isPresenting
        if setupActive {
            CockpitAudio.shared.setupMuted = setup.step != .aiATC && !setup.connectionOnly
            if FirstTimeSetupStore.shouldPreserveLinkOnSceneActivation(
                setupPresenting: setupActive,
                isScanning: setup.isScanning,
                beaconListening: link.isBeaconListening,
                isLive: link.isLive,
                isBench: link.isBench
            ) {
                return
            }
            if !FirstTimeSetupStore.allowsLocalNetwork() {
                if !link.isBench {
                    link.startBenchPreview()
                }
                return
            }
        }
        startLocalNetworkServicesIfAllowed()
        if setupActive {
            if setup.choseCompanionPairing {
                return
            }
            if setup.choseLiveConnection {
                let chosen = setup.chosenHost.isEmpty ? host : setup.chosenHost
                link.resume(host: chosen)
                return
            }
            if setup.isScanning {
                if !link.isBeaconListening {
                    setup.noteScanRestartedAfterInterruption()
                    link.beginUserDiscovery(host: setup.manualHost)
                    armSetupScanTimeout()
                }
                return
            }
            if setup.connectionOnly {
                if setup.restoreBenchAfterConnectionOnlyScan || setup.choseBench {
                    if !link.isBench { link.startBenchPreview() }
                    return
                }
                if setup.restoreLiveAfterConnectionOnly {
                    let saved = host.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !saved.isEmpty {
                        link.resume(host: saved)
                    }
                    return
                }
            }
            if !setup.choseBench,
               !link.isBeaconListening,
               !(link.isLive && !link.isBench) {
                if !link.isBench { link.startBenchPreview() }
                return
            }
        }
        link.resume(host: host)
    }

    /// One timeout for the current scan generation, including a scan restarted after backgrounding.
    func armSetupScanTimeout() {
        setupScanTimeoutTask?.cancel()
        let generation = setup.scanGeneration
        setupScanTimeoutTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(FirstTimeSetupStore.discoveryTimeout * 1_000_000_000))
            guard !Task.isCancelled, setup.scanGeneration == generation else { return }
            setup.noteScanTimedOut()
            setup.objectWillChange.send()
            guard setup.isPresenting else { return }
            guard !setup.choseLiveConnection, !setup.choseCompanionPairing else { return }
            guard link.session.discoveredHost == nil, !link.isLive || link.isBench else { return }
            if !link.isBench {
                link.startBenchPreview()
            }
        }
    }
}

@main
struct AvionicsApp: App {
    @StateObject private var cockpit = Cockpit()
    @StateObject private var entitlements = EntitlementManager()
    @StateObject private var demoMode = DemoModeManager()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        CockpitTips.configure()
        FirstTimeSetupStore.migrateIfNeeded()
    }

    var body: some Scene {
        // One window per screen; asking for one that is open brings it forward.
        WindowGroup(for: Screen.self) { $screen in
            RootView(screen: $screen, cockpit: cockpit)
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
                .onOpenURL { url in
                    cockpit.connext.handleIncomingFile(url)
                }
        } defaultValue: {
            PilotProfileStore.shared.bootstrap()
            let device = DeviceClass.current()
            if let stored = FirstTimeSetupStore.storedDefaultPanel(for: device) {
                return stored
            }
            if let screen = PilotProfileStore.shared.launchScreen(for: device) {
                return screen
            }
            return FirstTimeSetupStore.launchScreen(device: device)
        }
        .commands { CockpitCommands(link: cockpit.link, navigator: cockpit.navigator, simulator: cockpit.simulator, atc: cockpit.atc) }
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active:
                cockpit.resumeLink(host: UserDefaults.standard.string(forKey: SettingKey.host) ?? "")
                Task { await CloudProfileSyncEngine.shared.sync() }
            case .background:
                PilotProfileStore.shared.captureActiveProfileFromRuntime()
                // On a Mac, hiding the windows must not drop the GPS that X-Plane is flying.
                guard !ProcessInfo.processInfo.isiOSAppOnMac else { break }
                cockpit.cancelSetupScanTimeout()
                cockpit.navigator.release()
                cockpit.link.stop()
            case .inactive:
                // The key-up may go to another app.
                cockpit.keyboard.cancelAllHolds()
            default: break
            }
        }
    }
}
