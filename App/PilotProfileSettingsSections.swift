import SwiftUI

/// Settings sections for pilot profiles, per-device default panels, and named presets.
struct PilotProfileSettingsSections: View {
    @ObservedObject var store: PilotProfileStore
    @ObservedObject var sync: CloudProfileSyncEngine
    @EnvironmentObject private var atc: ATCEngine
    @Binding var host: String
    @Binding var screen: Screen
    @Binding var bench: Bool
    var deviceClass: DeviceClass

    @State private var newProfileName = ""
    @State private var renameDraft = ""
    @State private var presetName = ""
    @State private var defaultPanel: Screen = .pfd
    @State private var defaultPanelReady = false

    var body: some View {
        Section("Pilot Profiles") {
            if let active = store.activeProfile {
                Picker("Active Profile", selection: Binding(
                    get: { active.id },
                    set: { id in
                        store.switchTo(id, atc: atc)
                        applyPublishedSettings()
                    }
                )) {
                    ForEach(store.profiles) { profile in
                        Text(profile.name).tag(profile.id)
                    }
                }
                LabeledContent("Rename") {
                    TextField(active.name, text: $renameDraft)
                        .multilineTextAlignment(.trailing)
                        .onSubmit { store.renameProfile(active.id, to: renameDraft) }
                }
                Button("Save Name") {
                    store.renameProfile(active.id, to: renameDraft.isEmpty ? active.name : renameDraft)
                    CockpitHaptics.softkeyTap()
                }
                .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            HStack {
                TextField("New profile name", text: $newProfileName)
                Button("Create") {
                    let name = newProfileName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else { return }
                    let created = store.createProfile(name: name)
                    store.switchTo(created.id, atc: atc)
                    applyPublishedSettings()
                    newProfileName = ""
                    CockpitHaptics.softkeyTap()
                }
                .disabled(newProfileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if store.profiles.count > 1, let active = store.activeProfile {
                Button("Delete \(active.name)", role: .destructive) {
                    store.deleteProfile(active.id, atc: atc)
                    applyPublishedSettings()
                }
            }
            Text("Switching a profile applies aircraft, V-speeds, tail number, X-Plane host, and ATC preferences together. API keys stay in iCloud Keychain, scoped to this profile.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        Section("Default Panel on Open (\(deviceLabel))") {
            Picker("Opens to", selection: $defaultPanel) {
                ForEach(Screen.allCases, id: \.self) { choice in
                    Text(choice.rawValue).tag(choice)
                }
            }
            .onChange(of: defaultPanel) { _, newValue in
                guard defaultPanelReady else { return }
                let stored = store.activeProfile?.layout(for: deviceClass).defaultPanelOnOpen
                guard stored != newValue.rawValue else { return }
                store.setDefaultPanelOnOpen(newValue, device: deviceClass)
            }
            Text("Mac, iPad, Duo folded, and Duo unfolded keep separate default panels so one device never overwrites another.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        Section("Named Panel Presets") {
            HStack {
                TextField("Preset name", text: $presetName)
                Button("Save Current") {
                    _ = store.savePreset(name: presetName, screen: screen, device: deviceClass)
                    presetName = ""
                    CockpitHaptics.softkeyTap()
                }
                .disabled(presetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            let presets = store.presets(for: deviceClass)
            if presets.isEmpty {
                Text("No presets saved for this device yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(presets) { preset in
                    HStack {
                        Button(preset.name) {
                            if let applied = store.applyPreset(preset.id) {
                                screen = applied
                            }
                            CockpitHaptics.softkeyTap()
                        }
                        Spacer()
                        Text(preset.screen).font(.caption).foregroundStyle(.secondary)
                        Button(role: .destructive) {
                            store.deletePreset(preset.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }

        Section("iCloud Sync") {
            LabeledContent("Status", value: syncStatusLabel)
            Text("Profiles, panel presets, and coaching scores sync through your private iCloud database when you are signed in. The app works fully offline and never asks you to sign in.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Sync Now") {
                Task { await sync.sync() }
                CockpitHaptics.softkeyTap()
            }
        }
        .onAppear {
            if let active = store.activeProfile {
                renameDraft = active.name
                defaultPanel = Screen(rawValue: active.layout(for: deviceClass).defaultPanelOnOpen) ?? defaultPanel
            }
            defaultPanelReady = true
        }
    }

    private var deviceLabel: String {
        switch deviceClass {
        case .mac: return "Mac"
        case .iPad: return "iPad"
        case .iPhone: return "iPhone"
        case .duoFolded: return "Duo folded"
        case .duoUnfolded: return "Duo unfolded"
        }
    }

    private var syncStatusLabel: String {
        switch sync.status {
        case .idle: return "Ready"
        case .syncing: return "Syncing"
        case .synced: return "Up to date"
        case .unavailable: return "iCloud unavailable · local only"
        case .offline: return "Offline · local only"
        }
    }

    private func applyPublishedSettings() {
        guard let profile = store.activeProfile else { return }
        host = profile.xplane.host
        bench = profile.xplane.benchMode
        if let last = profile.layout(for: deviceClass).lastScreen,
           let saved = Screen(rawValue: last) {
            screen = saved
        }
        defaultPanel = Screen(rawValue: profile.layout(for: deviceClass).defaultPanelOnOpen) ?? defaultPanel
        renameDraft = profile.name
    }
}
