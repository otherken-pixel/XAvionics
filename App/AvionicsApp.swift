import SwiftUI

/// The one connection, navigator and engine computer that every window shares.
@MainActor
final class Cockpit: ObservableObject {
    let link = XPlaneLink()
    let navigator = Navigator()
    let computer = EngineComputer()
    private var tick: Timer?

    init() {
        navigator.attach(link)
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
        } defaultValue: {
            Screen(rawValue: UserDefaults.standard.string(forKey: "screen") ?? "") ?? .pfd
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
