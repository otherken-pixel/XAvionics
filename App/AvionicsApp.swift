import SwiftUI

/// The one connection, navigator and engine computer that every window shares.
@MainActor
final class Cockpit: ObservableObject {
    let link = XPlaneLink()
    let navigator = Navigator()
    let computer = EngineComputer()
    let connext = ConnextBridge()
    let panelSync = PanelSync()
    let midi = MIDIKnobController()
    let rsgGfc500 = RealSimGearGFC500()
    let tracker = ApproachTracker()
    private var tick: Timer?

    init() {
        navigator.attach(link)
        link.benchNavGuidance = { [weak navigator] in
            guard let g = navigator?.guidance else { return (nil, nil) }
            let intercept = max(-45.0, min(45.0, -g.cross * 30.0))
            let desired = (g.course + intercept + 360.0).truncatingRemainder(dividingBy: 360.0)
            let gpFpm = g.glide.map { -500.0 - $0 * 250.0 }
            return (desired, gpFpm)
        }
        connext.start(navigator: navigator, link: link)
        panelSync.start(navigator: navigator)
        midi.start(link: link, navigator: navigator)
        rsgGfc500.start(link: link, navigator: navigator)
        tracker.start(link: link, navigator: navigator)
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
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        // One window per screen; asking for one that is open brings it forward.
        WindowGroup(for: Screen.self) { $screen in
            RootView(screen: $screen)
                .environmentObject(cockpit.link)
                .environmentObject(cockpit.navigator)
                .environmentObject(cockpit.computer)
                .environmentObject(cockpit.connext)
                .environmentObject(cockpit.panelSync)
                .environmentObject(cockpit.midi)
                .environmentObject(cockpit.rsgGfc500)
                .environmentObject(cockpit.tracker)
                .onOpenURL { url in
                    cockpit.connext.handleIncomingFile(url)
                }
        } defaultValue: {
            if let saved = UserDefaults.standard.string(forKey: "screen"),
               let screen = Screen(rawValue: saved) {
                return screen
            }
            return ProcessInfo.processInfo.isiOSAppOnMac ? .quad : .pfd
        }
        .commands { CockpitCommands(link: cockpit.link, navigator: cockpit.navigator) }
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active:
                cockpit.link.start(host: UserDefaults.standard.string(forKey: "host") ?? "")
            case .background:
                // On a Mac, hiding the windows must not drop the GPS that X-Plane is flying.
                guard !ProcessInfo.processInfo.isiOSAppOnMac else { break }
                cockpit.navigator.release()
                cockpit.link.stop()
            default: break
            }
        }
    }
}
