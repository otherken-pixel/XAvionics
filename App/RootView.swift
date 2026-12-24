import SwiftUI

enum Screen: String, CaseIterable, Codable, Hashable {
    case pfd = "PFD"
    case mfd = "MFD"
    case gi275 = "GI 275"
    case controls = "Controls"
    case gtn = "GTN"
    case dual = "2 GTN"
    case pfdMfd = "PFD + MFD"
    case pfdGtn = "PFD + GTN"
    case quad = "Quad cockpit"
    case panel = "Full panel"

    static let instruments: [Screen] = [.pfd, .mfd, .gi275, .gtn, .dual, .controls]
    static let layouts: [Screen] = [.quad, .pfdMfd, .pfdGtn, .panel]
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
    @EnvironmentObject private var tracker: ApproachTracker
    @State private var showSettings = false
    @State private var showInstructor = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsWindows

    /// GTN number 2 works the second radios and toggles GPS <-> VLOC2 independently.
    private func navigatorUnit(_ unit: Int, topPadding: CGFloat = 44) -> some View {
        GTNPanelSlot(link: link, telemetry: link.panelTelemetry, navigator: navigator,
                     computer: computer, unit: unit, topPadding: topPadding)
    }

    private var pfd: some View {
        PFDPanelSlot(link: link, navigator: navigator, computer: computer)
    }

    private var mfd: some View {
        MFDPanelSlot(link: link, telemetry: link.panelTelemetry, navigator: navigator,
                     computer: computer, showGTNKey: screen != .quad && screen != .panel,
                     showFlightPlan: { if screen == .mfd { screen = .gtn } })
    }

    private var gi275: some View {
        GI275PanelSlot(link: link, navigator: navigator)
    }

    private func controls(topPadding: CGFloat = 0) -> some View {
        ControlsPanelSlot(link: link, telemetry: link.panelTelemetry, navigator: navigator,
                          topPadding: topPadding)
    }

    /// Stacked as in the SR22 G1 panel: GTN 650Xi #1 on top, #2 below.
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
        case .gi275: gi275
        case .controls:
            controls()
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
        case .quad:
            GeometryReader { space in
                let topHeight = (space.size.height - 4) * 0.58
                let bottomHeight = (space.size.height - 4) * 0.42
                VStack(spacing: 4) {
                    HStack(spacing: 4) {
                        pfd
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.22), lineWidth: 1))
                        mfd
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.22), lineWidth: 1))
                    }
                    .frame(height: topHeight)

                    HStack(spacing: 4) {
                        controls(topPadding: 8)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.22), lineWidth: 1))

                        navigatorUnit(1, topPadding: 4)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(white: 0.22), lineWidth: 1))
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
                    mfd.frame(width: space.size.width * 0.36)
                }
            }
        }
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()

            instruments

            if link.isBench {
                HStack(spacing: 10) {
                    Text(link.isBenchFlying ? "BENCH AUTO-FLY · 20 Hz Sim" : "BENCH MODE · Parked at KUZA")
                        .font(.subheadline.bold())
                        .foregroundStyle(.yellow)
                    Button(link.isBenchFlying ? "PARK" : "AUTO-FLY") {
                        link.setBenchFlying(!link.isBenchFlying)
                    }
                    .font(.caption.bold())
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(link.isBenchFlying ? Color.orange : Color.green, in: Capsule())
                    .foregroundStyle(.black)
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Color.black.opacity(0.75), in: Capsule())
                .padding(.top, 8)
                .frame(maxWidth: .infinity, alignment: .center)
            }

            HStack(spacing: 4) {
                if screen == .pfd || screen == .mfd {
                    Button { screen = screen == .pfd ? .mfd : .pfd } label: {
                        Text(screen == .pfd ? "MFD" : "PFD")
                            .font(.subheadline.bold())
                            .padding(.horizontal, 8).padding(.vertical, 6)
                    }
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
                        .font(.body)
                        .padding(6)
                }
                Button { showInstructor = true } label: {
                    Image(systemName: tracker.isRecording ? "record.circle.fill" : "graduationcap.fill")
                        .font(.body)
                        .foregroundStyle(tracker.isRecording ? .red : .gray)
                        .padding(6)
                }
                .accessibilityLabel("Instructor, Debrief & MIDI")
                Button { showSettings = true } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.body)
                        .padding(6)
                }
                .accessibilityLabel("Settings")
            }
            .foregroundStyle(.gray)
            .background(Color.black.opacity(0.65), in: Capsule())
            .padding(4)
        }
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
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .sheet(isPresented: $showInstructor) {
            InstructorView()
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(host: host, screen: screen, bench: bench, discoveredHost: link.discoveredHost) { newHost, newScreen, newBench in
                bench = newBench
                host = newHost
                screen = newScreen
                navigator.release()
                link.start(host: newHost)
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            if host.isEmpty && !bench && link.discoveredHost == nil { showSettings = true }
        }
        .onChange(of: screen) { _, new in UserDefaults.standard.set(new.rawValue, forKey: "screen") }
    }
}

struct SettingsView: View {
    @State var host: String
    @State var screen: Screen
    @State var bench: Bool
    let discoveredHost: String?
    let save: (String, Screen, Bool) -> Void
    @EnvironmentObject private var computer: EngineComputer
    @AppStorage("aircraftProfile") private var profileID = AircraftProfile.sr22G1.id
    @AppStorage("vr") private var vr = 70
    @AppStorage("vx") private var vx = 78
    @AppStorage("vy") private var vy = 101
    @AppStorage("vg") private var vg = 88
    @AppStorage("vref") private var vref = 80
    @Environment(\.dismiss) private var dismiss

    private var activeProfile: AircraftProfile { AircraftProfile.forID(profileID) }

    var body: some View {
        NavigationStack {
            Form {
                Section("X-Plane 12 Host (leave blank for automatic BECN discovery)") {
                    TextField("Auto-discover or e.g. 192.168.1.20", text: $host)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                    if let found = discoveredHost {
                        Button("Use discovered X-Plane at \(found)") { host = found }
                            .foregroundStyle(.cyan)
                    }
                }
                Section("Offline Practice (No X-Plane needed)") {
                    Toggle("Bench mode (\(activeProfile.name) at KUZA)", isOn: $bench)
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
                        ForEach(Screen.instruments + Screen.layouts, id: \.self) { Text($0.rawValue) }
                    }
                }
                Section("Keyboard or hardware knob box") {
                    Text("Every shortcut uses Option. Arrows set HDG/ALT; with Shift, CRS/OBS and Pitch Wheel. -/= Baro, [/] COM, Option+C CDI, Option+U OBS/UNSUSP, Option+Shift+A AP DISC.")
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

private struct GI275PanelSlot: View {
    @ObservedObject var link: XPlaneLink
    let navigator: Navigator

    var body: some View {
        GI275View(navigator: navigator, values: link.values, isLive: link.isLive,
                  set: { link.set($0, to: $1) })
    }
}

private struct MFDPanelSlot: View {
    let link: XPlaneLink
    @ObservedObject var telemetry: PanelTelemetry
    let navigator: Navigator
    let computer: EngineComputer
    let showGTNKey: Bool
    let showFlightPlan: () -> Void

    var body: some View {
        Fitted {
            MFDView(navigator: navigator, computer: computer, values: telemetry.values, isLive: telemetry.isLive,
                    showFlightPlan: showFlightPlan, showGTNKey: showGTNKey, traffic: telemetry.traffic,
                    set: { link.set($0, to: $1) })
        }
    }
}

private struct ControlsPanelSlot: View {
    let link: XPlaneLink
    @ObservedObject var telemetry: PanelTelemetry
    let navigator: Navigator
    let topPadding: CGFloat

    var body: some View {
        Fitted {
            ControlsView(navigator: navigator, level: { link.levelFlight() }, nudge: { link.nudge($0) },
                         gfc: telemetry.gfcStatus, toggleTrack: { link.toggleTrackMode() },
                         toggleESP: { link.toggleESP() }, setESPInterrupted: { link.espInterrupted = $0 },
                         values: telemetry.values, isLive: telemetry.isLive, identUntil: telemetry.identUntil,
                         topPadding: topPadding,
                         set: { link.set($0, to: $1) }, press: { link.press($0) })
        }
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
        let first: [DataRef] = [.com1Active, .com1Standby, .nav1Active, .nav1Standby]
        let second: [DataRef] = [.com2Active, .com2Standby, .nav2Active, .nav2Standby]
        func radio(_ ref: DataRef) -> DataRef {
            guard unit == 2, let index = first.firstIndex(of: ref) else { return ref }
            return second[index]
        }
        var values = telemetry.values
        if unit == 2 {
            for (one, two) in zip(first, second) { values[one] = telemetry.values[two] }
        }
        return GTNView(navigator: navigator, computer: computer, unit: unit, traffic: telemetry.traffic,
                       values: values, isLive: telemetry.isLive, identUntil: telemetry.identUntil,
                       topPadding: topPadding,
                       set: { link.set(radio($0), to: $1) },
                       press: { command in
                           switch command {
                           case .swapCom1 where unit == 2: link.press(.swapCom2)
                           case .swapNav1 where unit == 2: link.press(.swapNav2)
                           default: link.press(command)
                           }
                       })
    }
}
