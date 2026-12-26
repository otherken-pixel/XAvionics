import Foundation
import Combine

extension Notification.Name {
    static let pilotProfileDidChange = Notification.Name("XAvionics.pilotProfileDidChange")
}

/// Local source of truth for pilot profiles, per-device layouts, and named panel presets.
/// CloudKit sync is optional and never required for launch or Settings.
@MainActor
final class PilotProfileStore: ObservableObject {
    static let shared = PilotProfileStore()

    static let activeProfileDefaultsKey = "activePilotProfileID"
    static let migratedDefaultsKey = "pilotProfilesMigratedFromUserDefaults"

    @Published private(set) var profiles: [PilotProfile] = []
    @Published private(set) var activeProfileID: UUID?
    @Published private(set) var presets: [PanelPresetRecord] = []
    @Published private(set) var tombstones: [SyncTombstone] = []

    private let defaults: UserDefaults
    private let fileURL: URL
    private var applying = false
    private var didBootstrap = false
    weak var atcEngine: ATCEngine?

    /// True while a profile is being written into defaults so UI observers do not treat that as a user layout edit.
    var isApplyingProfile: Bool { applying }

    func attach(atc: ATCEngine) {
        atcEngine = atc
    }

    var activeProfile: PilotProfile? {
        guard let activeProfileID else { return profiles.first }
        return profiles.first { $0.id == activeProfileID } ?? profiles.first
    }

    init(
        defaults: UserDefaults = .standard,
        fileURL: URL? = nil
    ) {
        self.defaults = defaults
        self.fileURL = fileURL ?? Self.defaultFileURL()
    }

    /// Isolated store for unit tests. Never touches the production Application Support file.
    static func testing(defaults: UserDefaults, directory: URL) -> PilotProfileStore {
        PilotProfileStore(
            defaults: defaults,
            fileURL: directory.appendingPathComponent("PilotProfiles.json")
        )
    }

    func bootstrap() {
        guard !didBootstrap else { return }
        didBootstrap = true
        if loadFromDisk() {
            // Keep Settings edits that were written to defaults but not yet captured.
            captureActiveProfileFromRuntime()
            applyActiveProfileToRuntime(atc: atcEngine)
            return
        }
        migrateFromUserDefaultsIfNeeded()
        applyActiveProfileToRuntime(atc: atcEngine)
    }

    /// First launch after upgrade: copy the existing flat settings into one default profile.
    @discardableResult
    func migrateFromUserDefaultsIfNeeded() -> PilotProfile {
        if let existing = activeProfile, defaults.bool(forKey: Self.migratedDefaultsKey) {
            return existing
        }
        let profile = PilotProfile.makeDefault(from: defaults)
        profiles = [profile]
        activeProfileID = profile.id
        persist()
        defaults.set(true, forKey: Self.migratedDefaultsKey)
        migrateLegacyKeys(into: profile.id)
        return profile
    }

    func switchTo(_ id: UUID, atc: ATCEngine? = nil) {
        guard profiles.contains(where: { $0.id == id }) else { return }
        captureActiveProfileFromRuntime()
        activeProfileID = id
        persist()
        applyActiveProfileToRuntime(atc: atc)
    }

    @discardableResult
    func createProfile(name: String, copyingActive: Bool = true) -> PilotProfile {
        captureActiveProfileFromRuntime()
        var profile: PilotProfile
        if copyingActive, let active = activeProfile {
            profile = active
            profile.id = UUID()
            profile.name = name
            profile.updatedAt = Date()
        } else {
            profile = PilotProfile.makeDefault(name: name, from: defaults)
        }
        profiles.append(profile)
        persist()
        return profile
    }

    func renameProfile(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].name = trimmed
        profiles[index].updatedAt = Date()
        persist()
    }

    func deleteProfile(_ id: UUID, atc: ATCEngine? = nil) {
        guard profiles.count > 1 else { return }
        profiles.removeAll { $0.id == id }
        let removedPresets = presets.filter { $0.profileID == id }
        presets.removeAll { $0.profileID == id }
        recordTombstone(id: id, kind: .profile)
        ProviderKeychain.forgetProfileID(id)
        for preset in removedPresets {
            recordTombstone(id: preset.id, kind: .preset)
        }
        if activeProfileID == id {
            activeProfileID = profiles.first?.id
            applyActiveProfileToRuntime(atc: atc ?? atcEngine)
        }
        persist()
    }

    func updateActiveProfile(_ mutate: (inout PilotProfile) -> Void, bumpProfileTimestamp: Bool = true) {
        guard let id = activeProfileID, let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        mutate(&profiles[index])
        if bumpProfileTimestamp {
            profiles[index].updatedAt = Date()
        }
        persist()
    }

    /// Snapshot the live Settings / ATC values into the active profile.
    func captureActiveProfileFromRuntime() {
        guard !applying, var profile = activeProfile else { return }
        let aircraftID = defaults.string(forKey: SettingKey.aircraftProfile) ?? profile.aircraftProfileID
        let aircraft = AircraftProfile.forID(aircraftID)
        profile.aircraftProfileID = aircraftID
        profile.vSpeeds = .from(defaults: defaults, aircraft: aircraft)
        profile.fuel = .from(defaults: defaults, aircraft: aircraft)
        profile.tailNumber = defaults.string(forKey: "practiceTailNumber") ?? profile.tailNumber
        let custom = defaults.string(forKey: SettingKey.customATCAircraftType)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        profile.customATCCallsign = (custom?.isEmpty == false) ? custom : nil
        profile.xplane = PilotXPlaneSettings(
            host: defaults.string(forKey: SettingKey.host) ?? "",
            benchMode: defaults.bool(forKey: SettingKey.bench)
        )
        let coachRaw = defaults.string(forKey: "radioCoachMode") ?? profile.atc.coachMode
        profile.atc = PilotATCPreferences(
            coachMode: coachRaw,
            pace: defaults.string(forKey: "atcControllerPace") ?? profile.atc.pace,
            copyByEar: defaults.object(forKey: "atcCopyByEar") == nil
                ? profile.atc.copyByEar : defaults.bool(forKey: "atcCopyByEar"),
            partyLine: defaults.object(forKey: "atcPartyLineEnabled") == nil
                ? profile.atc.partyLine : defaults.bool(forKey: "atcPartyLineEnabled"),
            activeProvider: AIProviderID(rawValue: defaults.string(forKey: "atcAIProvider") ?? "")
                ?? profile.atc.activeProvider,
            transportMode: defaults.string(forKey: "atcGeminiPipelineMode") ?? profile.atc.transportMode,
            ttsVoiceEngine: ATCVoiceEngine(rawValue: defaults.string(forKey: "atcVoiceEngine") ?? "")
                ?? profile.atc.ttsVoiceEngine
        )
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            if profiles[index] != profile {
                profile.updatedAt = Date()
                profiles[index] = profile
                persist()
            }
        }
    }

    func applyActiveProfileToRuntime(atc: ATCEngine? = nil) {
        guard let profile = activeProfile else { return }
        applying = true
        defer {
            // SwiftUI observers can fire after this method returns; keep write-back suppressed until then.
            DispatchQueue.main.async { [weak self] in
                self?.applying = false
            }
        }

        defaults.set(profile.id.uuidString, forKey: Self.activeProfileDefaultsKey)
        ProviderKeychain.activeProfileID = profile.id
        let aircraft = AircraftProfile.forID(profile.aircraftProfileID)
        defaults.set(profile.aircraftProfileID, forKey: SettingKey.aircraftProfile)
        defaults.set(profile.vSpeeds.vr, forKey: SettingKey.vr)
        defaults.set(profile.vSpeeds.vx, forKey: SettingKey.vx)
        defaults.set(profile.vSpeeds.vy, forKey: SettingKey.vy)
        defaults.set(profile.vSpeeds.vg, forKey: SettingKey.vg)
        defaults.set(profile.vSpeeds.vref, forKey: SettingKey.vref)
        defaults.set(profile.fuel.fullGal, forKey: SettingKey.fuelFull)
        defaults.set(profile.fuel.tabsGal, forKey: SettingKey.fuelTabs)
        defaults.set(profile.tailNumber.uppercased(), forKey: "practiceTailNumber")
        defaults.set(profile.customATCCallsign ?? "", forKey: SettingKey.customATCAircraftType)
        defaults.set(profile.xplane.host, forKey: SettingKey.host)
        defaults.set(profile.xplane.benchMode, forKey: SettingKey.bench)
        defaults.set(profile.atc.coachMode, forKey: "radioCoachMode")
        defaults.set(profile.atc.pace, forKey: "atcControllerPace")
        defaults.set(profile.atc.copyByEar, forKey: "atcCopyByEar")
        defaults.set(profile.atc.partyLine, forKey: "atcPartyLineEnabled")
        defaults.set(profile.atc.activeProvider.rawValue, forKey: "atcAIProvider")
        defaults.set(profile.atc.transportMode, forKey: "atcGeminiPipelineMode")
        defaults.set(profile.atc.ttsVoiceEngine.rawValue, forKey: "atcVoiceEngine")
        NotificationCenter.default.post(name: .aircraftProfileDidChange, object: aircraft)

        let device = DeviceClass.current()
        let layout = profile.layout(for: device)
        if let pane = layout.paneChoices["duoSplitRightPane"] {
            defaults.set(pane, forKey: SettingKey.duoSplitRightPane)
        }
        defaults.set(layout.splitOrFull == "full", forKey: SettingKey.gduFullPFD)

        (atc ?? atcEngine)?.reloadPersistedSettings()
        NotificationCenter.default.post(name: .pilotProfileDidChange, object: profile.id)
    }

    /// Screen to open on launch for this device class. Prefers `defaultPanelOnOpen`.
    func launchScreen(for device: DeviceClass = DeviceClass.current()) -> Screen? {
        bootstrap()
        guard let profile = activeProfile else { return nil }
        let layout = profile.layout(for: device)
        if let screen = Screen(rawValue: layout.defaultPanelOnOpen) {
            return screen
        }
        if let last = layout.lastScreen, let screen = Screen(rawValue: last) {
            return screen
        }
        return nil
    }

    func setDefaultPanelOnOpen(_ screen: Screen, device: DeviceClass = DeviceClass.current()) {
        updateLayout(device: device) { layout in
            layout.defaultPanelOnOpen = screen.rawValue
        }
    }

    func noteLastScreen(_ screen: Screen, device: DeviceClass = DeviceClass.current()) {
        updateLayout(device: device) { layout in
            layout.lastScreen = screen.rawValue
        }
        defaults.set(screen.rawValue, forKey: SettingKey.screen)
    }

    func notePaneChoice(_ key: String, value: String, device: DeviceClass = DeviceClass.current()) {
        updateLayout(device: device) { layout in
            layout.paneChoices[key] = value
        }
    }

    func noteSplitOrFull(_ value: String, device: DeviceClass = DeviceClass.current()) {
        updateLayout(device: device) { layout in
            layout.splitOrFull = value
        }
    }

    private func updateLayout(device: DeviceClass, mutate: (inout DeviceLayoutPreference) -> Void) {
        updateActiveProfile({ profile in
            var layout = profile.layout(for: device)
            mutate(&layout)
            layout.updatedAt = Date()
            profile.setLayout(layout, for: device)
        }, bumpProfileTimestamp: false)
    }

    @discardableResult
    func savePreset(name: String, screen: Screen, device: DeviceClass = DeviceClass.current()) -> PanelPresetRecord? {
        guard let profile = activeProfile else { return nil }
        let layout = profile.layout(for: device)
        let preset = PanelPresetRecord(
            id: UUID(),
            profileID: profile.id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            deviceClass: device,
            screen: screen.rawValue,
            paneChoices: layout.paneChoices,
            splitOrFull: layout.splitOrFull,
            updatedAt: Date()
        )
        guard !preset.name.isEmpty else { return nil }
        presets.append(preset)
        persist()
        return preset
    }

    func applyPreset(_ id: UUID) -> Screen? {
        guard let preset = presets.first(where: { $0.id == id }) else { return nil }
        updateLayout(device: preset.deviceClass) { layout in
            layout.lastScreen = preset.screen
            layout.paneChoices = preset.paneChoices
            layout.splitOrFull = preset.splitOrFull
        }
        if let pane = preset.paneChoices["duoSplitRightPane"] {
            defaults.set(pane, forKey: SettingKey.duoSplitRightPane)
        }
        defaults.set(preset.splitOrFull == "full", forKey: SettingKey.gduFullPFD)
        defaults.set(preset.screen, forKey: SettingKey.screen)
        return Screen(rawValue: preset.screen)
    }

    func deletePreset(_ id: UUID) {
        presets.removeAll { $0.id == id }
        recordTombstone(id: id, kind: .preset)
        persist()
    }

    func presets(for device: DeviceClass = DeviceClass.current()) -> [PanelPresetRecord] {
        guard let id = activeProfileID else { return [] }
        return presets.filter { $0.profileID == id && $0.deviceClass == device }
    }

    func mergeRemoteTombstones(_ remote: [SyncTombstone]) {
        var byKey = Dictionary(uniqueKeysWithValues: tombstones.map { ("\($0.kind.rawValue).\($0.id.uuidString)", $0) })
        for incoming in remote {
            let key = "\(incoming.kind.rawValue).\(incoming.id.uuidString)"
            if let local = byKey[key] {
                if incoming.deletedAt > local.deletedAt { byKey[key] = incoming }
            } else {
                byKey[key] = incoming
            }
        }
        tombstones = Array(byKey.values)
        profiles.removeAll { isTombstoned($0.id, kind: .profile, newerThan: $0.updatedAt) }
        presets.removeAll { isTombstoned($0.id, kind: .preset, newerThan: $0.updatedAt) }
        pruneSupersededTombstones()
        persist()
    }

    /// Last-write-wins merge used by CloudKit sync.
    func mergeRemoteProfiles(_ remote: [PilotProfile], reloadATC: Bool = true) {
        captureActiveProfileFromRuntime()
        var byID = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0) })
        for incoming in remote {
            if isTombstoned(incoming.id, kind: .profile, newerThan: incoming.updatedAt) { continue }
            if let local = byID[incoming.id] {
                byID[incoming.id] = mergeProfile(local: local, remote: incoming)
            } else {
                byID[incoming.id] = incoming
            }
        }
        profiles = byID.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if activeProfileID == nil || !profiles.contains(where: { $0.id == activeProfileID }) {
            activeProfileID = profiles.first?.id
        }
        pruneSupersededTombstones()
        persist()
        if reloadATC {
            applyActiveProfileToRuntime(atc: atcEngine)
        }
    }

    func mergeRemotePresets(_ remote: [PanelPresetRecord]) {
        var byID = Dictionary(uniqueKeysWithValues: presets.map { ($0.id, $0) })
        for incoming in remote {
            if isTombstoned(incoming.id, kind: .preset, newerThan: incoming.updatedAt) { continue }
            if let local = byID[incoming.id] {
                if incoming.updatedAt > local.updatedAt {
                    byID[incoming.id] = incoming
                }
            } else {
                byID[incoming.id] = incoming
            }
        }
        presets = Array(byID.values)
        pruneSupersededTombstones()
        persist()
    }

    func tombstonedProfileIDs() -> [UUID] {
        tombstones.compactMap { stone in
            guard stone.kind == .profile else { return nil }
            if let live = profiles.first(where: { $0.id == stone.id }), live.updatedAt > stone.deletedAt {
                return nil
            }
            return stone.id
        }
    }

    func tombstonedPresetIDs() -> [UUID] {
        tombstones.compactMap { stone in
            guard stone.kind == .preset else { return nil }
            if let live = presets.first(where: { $0.id == stone.id }), live.updatedAt > stone.deletedAt {
                return nil
            }
            return stone.id
        }
    }

    private func pruneSupersededTombstones() {
        tombstones.removeAll { stone in
            switch stone.kind {
            case .profile:
                return profiles.contains { $0.id == stone.id && $0.updatedAt > stone.deletedAt }
            case .preset:
                return presets.contains { $0.id == stone.id && $0.updatedAt > stone.deletedAt }
            }
        }
    }

    private func mergeProfile(local: PilotProfile, remote: PilotProfile) -> PilotProfile {
        var winner = remote.updatedAt > local.updatedAt ? remote : local
        let other = remote.updatedAt > local.updatedAt ? local : remote
        for device in DeviceClass.allCases {
            let localLayout = local.layout(for: device)
            let remoteLayout = remote.layout(for: device)
            winner.setLayout(remoteLayout.updatedAt > localLayout.updatedAt ? remoteLayout : localLayout, for: device)
        }
        return winner
    }

    private func isTombstoned(_ id: UUID, kind: SyncTombstone.Kind, newerThan date: Date) -> Bool {
        tombstones.contains { $0.id == id && $0.kind == kind && $0.deletedAt >= date }
    }

    private func recordTombstone(id: UUID, kind: SyncTombstone.Kind) {
        tombstones.removeAll { $0.id == id && $0.kind == kind }
        tombstones.append(SyncTombstone(id: id, kind: kind, deletedAt: Date()))
    }

    func replaceForTests(profiles: [PilotProfile], active: UUID, presets: [PanelPresetRecord] = []) {
        self.profiles = profiles
        self.activeProfileID = active
        self.presets = presets
        persist()
    }

    // MARK: - Disk

    private func persist() {
        if let id = activeProfileID {
            defaults.set(id.uuidString, forKey: Self.activeProfileDefaultsKey)
        }
        ProviderKeychain.rememberProfileIDs(profiles.map(\.id))
        let archive = PilotProfileArchive(
            profiles: profiles,
            activeProfileID: activeProfileID ?? profiles.first?.id ?? UUID(),
            presets: presets,
            migratedFromUserDefaults: defaults.bool(forKey: Self.migratedDefaultsKey),
            tombstones: tombstones
        )
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(archive).write(to: fileURL, options: .atomic)
        } catch {
            Log.data.error("Pilot profiles not saved: \(error.localizedDescription, privacy: .public)")
        }
    }

    @discardableResult
    private func loadFromDisk() -> Bool {
        guard let data = try? Data(contentsOf: fileURL) else { return false }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let archive = try? decoder.decode(PilotProfileArchive.self, from: data),
              !archive.profiles.isEmpty else { return false }
        profiles = archive.profiles
        activeProfileID = archive.activeProfileID
        presets = archive.presets
        tombstones = archive.tombstones
        if archive.migratedFromUserDefaults {
            defaults.set(true, forKey: Self.migratedDefaultsKey)
        }
        return true
    }

    private func migrateLegacyKeys(into profileID: UUID) {
        for slot in ProviderKeySlot.allCases {
            if let key = ProviderKeychain.loadUnscoped(slot), !key.isEmpty {
                ProviderKeychain.save(key, slot: slot, profileID: profileID)
            }
        }
    }

    private static func defaultFileURL() -> URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return folder.appendingPathComponent("XAvionics", isDirectory: true)
            .appendingPathComponent("PilotProfiles.json")
    }
}
