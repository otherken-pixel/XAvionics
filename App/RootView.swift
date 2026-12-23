import SwiftUI

enum Screen: String, CaseIterable, Codable, Hashable {
    case pfd = "PFD"
    case mfd = "MFD"
    case controls = "Controls"
    case gtn = "GTN"
    case dual = "2 GTN"
    case pfdMfd = "PFD + MFD"
    case pfdGtn = "PFD + GTN"
    case panel = "Full panel"

    static let instruments: [Screen] = [.pfd, .mfd, .gtn, .dual, .controls]
    static let layouts: [Screen] = [.pfdMfd, .pfdGtn, .panel]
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
    @AppStorage("host") private var host = ""
    @AppStorage("bench") private var bench = false
    /// What this window shows.
    @Binding var screen: Screen
    @EnvironmentObject private var link: XPlaneLink
    @EnvironmentObject private var navigator: Navigator
    @EnvironmentObject private var computer: EngineComputer
    @State private var showSettings = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsWindows

    /// GTN number 2 is the same navigator working the second radios.
    private func navigatorUnit(_ unit: Int) -> some View {
        let first: [DataRef] = [.com1Active, .com1Standby, .nav1Active, .nav1Standby]
        let second: [DataRef] = [.com2Active, .com2Standby, .nav2Active, .nav2Standby]
        func radio(_ ref: DataRef) -> DataRef {
            guard unit == 2, let index = first.firstIndex(of: ref) else { return ref }
            return second[index]
        }
        var values = link.values
        if unit == 2 {
            for (one, two) in zip(first, second) { values[one] = link.values[two] }
        }
        return GTNView(navigator: navigator, computer: computer, traffic: link.traffic,
                       values: values, isLive: link.isLive,
                       set: { link.set(radio($0), to: $1) },
                       press: { command in
                           switch command {
                           case .swapCom1 where unit == 2: link.press(.swapCom2)
                           case .swapNav1 where unit == 2: link.press(.swapNav2)
                           default: link.press(command)
                           }
                       })
    }

    private var pfd: some View {
        PFDView(navigator: navigator, apDisconnected: link.apDisconnected,
                values: link.values, isLive: link.isLive,
                set: { link.set($0, to: $1) })
    }

    private var mfd: some View {
        Fitted {
            MFDView(navigator: navigator, computer: computer, values: link.values, isLive: link.isLive,
                    showFlightPlan: { if screen == .mfd { screen = .gtn } }, traffic: link.traffic)
        }
    }

    /// Stacked as in the panel: number 1 on top.
    private var bothNavigators: some View {
        VStack(spacing: 0) {
            navigatorUnit(1)
            navigatorUnit(2)
        }
    }

    @ViewBuilder
    private var instruments: some View {
        switch screen {
        case .pfd: pfd
        case .mfd: mfd
        case .controls:
            Fitted {
                ControlsView(navigator: navigator, level: { link.levelFlight() }, nudge: { link.nudge($0) },
                             values: link.values, isLive: link.isLive,
                             set: { link.set($0, to: $1) }, press: { link.press($0) })
            }
        case .gtn: navigatorUnit(1)
        case .dual: bothNavigators
        case .pfdMfd:
            HStack(spacing: 4) {
                pfd
                mfd
            }
        case .pfdGtn:
            HStack(spacing: 4) {
                pfd
                navigatorUnit(1)
            }
        case .panel:
            GeometryReader { space in
                HStack(spacing: 4) {
                    pfd.frame(width: space.size.width * 0.37)
                    bothNavigators
                    mfd.frame(width: space.size.width * 0.37)
                }
            }
        }
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()

            instruments

            if link.isBench {
                Text("BENCH MODE · not connected to X-Plane")
                    .font(.headline).foregroundStyle(.yellow)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .allowsHitTesting(false)
            }

            HStack(spacing: 0) {
                // One tap swaps between the two displays.
                Button { screen = screen == .pfd ? .mfd : .pfd } label: {
                    Text(screen == .pfd ? "MFD" : "PFD")
                        .font(.headline)
                        .padding(12)
                }
                Menu {
                    Picker("This window shows", selection: $screen) {
                        ForEach(Screen.instruments + Screen.layouts, id: \.self) { Text($0.rawValue) }
                    }
                    if supportsWindows {
                        Menu("Open in a new window") {
                            ForEach(Screen.instruments, id: \.self) { choice in
                                Button(choice.rawValue) { openWindow(value: choice) }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "square.grid.2x2")
                        .font(.title2)
                        .padding(12)
                }
                Button { showSettings = true } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.title2)
                        .padding(12)
                }
                .accessibilityLabel("Settings")
            }
            .foregroundStyle(.gray)
        }
        .alert("Missed approach point", isPresented: $navigator.missedPrompt) {
            Button("Remain Suspended", role: .cancel) {}
            Button("Activate GPS Missed Approach") { navigator.activateMissed() }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .sheet(isPresented: $showSettings) {
            SettingsView(host: host, screen: screen, bench: bench) { newHost, newScreen, newBench in
                bench = newBench
                host = newHost
                screen = newScreen
                navigator.release()
                link.start(host: newHost)
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            if host.isEmpty && !bench { showSettings = true }
        }
        .onChange(of: screen) { _, new in UserDefaults.standard.set(new.rawValue, forKey: "screen") }
    }
}

struct SettingsView: View {
    @State var host: String
    @State var screen: Screen
    @State var bench: Bool
    let save: (String, Screen, Bool) -> Void
    @AppStorage("vr") private var vr = 0
    @AppStorage("vx") private var vx = 0
    @AppStorage("vy") private var vy = 0
    @AppStorage("vg") private var vg = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("IP address of the computer running X-Plane") {
                    TextField("192.168.1.20", text: $host)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                }
                Section("Try the buttons without X-Plane") {
                    Toggle("Bench mode (parked at KUZA)", isOn: $bench)
                }
                Section("V-speed bugs, knots, from your POH (0 hides one)") {
                    ForEach([("Vr", $vr), ("Vx", $vx), ("Vy", $vy), ("Vg", $vg)], id: \.0) { name, speed in
                        LabeledContent(name) {
                            TextField("0", value: speed, format: .number)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                }
                Section("This window shows") {
                    Picker("Screen", selection: $screen) {
                        ForEach(Screen.instruments + Screen.layouts, id: \.self) { Text($0.rawValue) }
                    }
                }
                Section("Keyboard or knob box") {
                    Text("Every shortcut uses Option. Arrows set heading and altitude; with Shift, course and nose up or down. - and = set baro, [ and ] tune COM. The Knobs and Autopilot menus list them all.")
                        .font(.footnote)
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                Button("Done") {
                    save(host, screen, bench)
                    dismiss()
                }
            }
        }
    }
}
