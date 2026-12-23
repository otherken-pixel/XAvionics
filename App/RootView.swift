import SwiftUI

enum Screen: String, CaseIterable {
    case pfd = "PFD"
    case gtn = "Navigator"
}

struct RootView: View {
    @AppStorage("host") private var host = ""
    @AppStorage("screen") private var screen = Screen.pfd
    @StateObject private var link = XPlaneLink()
    @State private var showSettings = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()

            switch screen {
            case .pfd:
                PFDView(values: link.values, isLive: link.isLive)
            case .gtn:
                NavigatorView()
            }

            Button { showSettings = true } label: {
                Image(systemName: "gearshape.fill")
                    .font(.title2)
                    .foregroundStyle(.gray)
                    .padding(12)
            }
            .accessibilityLabel("Settings")
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .sheet(isPresented: $showSettings) {
            SettingsView(host: host, screen: screen) { newHost, newScreen in
                host = newHost
                screen = newScreen
                link.start(host: newHost)
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            if host.isEmpty { showSettings = true }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active: link.start(host: host)
            case .background: link.stop()
            default: break
            }
        }
    }
}

struct SettingsView: View {
    @State var host: String
    @State var screen: Screen
    let save: (String, Screen) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("IP address of the computer running X-Plane") {
                    TextField("192.168.1.20", text: $host)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                }
                Section("This iPad shows") {
                    Picker("Screen", selection: $screen) {
                        ForEach(Screen.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                Button("Done") {
                    save(host, screen)
                    dismiss()
                }
            }
        }
    }
}
