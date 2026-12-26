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
    nonisolated(unsafe) private var tick: Timer?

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
        panelSync.start(navigator: navigator, link: link, atc: atc)
        fmsBridge.start(navigator: navigator, link: link)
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
}

@main
struct AvionicsApp: App {
    @StateObject private var cockpit = Cockpit()
    @StateObject private var entitlements = EntitlementManager()
    @StateObject private var demoMode = DemoModeManager()
    @Environment(\.scenePhase) private var scenePhase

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
            if let screen = PilotProfileStore.shared.launchScreen() {
                return screen
            }
            if let saved = UserDefaults.standard.string(forKey: SettingKey.screen),
               let screen = Screen(rawValue: saved) {
                return screen
            }
            return ProcessInfo.processInfo.isiOSAppOnMac ? .quad : .pfd
        }
        .commands { CockpitCommands(link: cockpit.link, navigator: cockpit.navigator, simulator: cockpit.simulator, atc: cockpit.atc) }
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active:
                cockpit.link.resume(host: UserDefaults.standard.string(forKey: SettingKey.host) ?? "")
                Task { await CloudProfileSyncEngine.shared.sync() }
            case .background:
                PilotProfileStore.shared.captureActiveProfileFromRuntime()
                // On a Mac, hiding the windows must not drop the GPS that X-Plane is flying.
                guard !ProcessInfo.processInfo.isiOSAppOnMac else { break }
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
