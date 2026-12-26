import Foundation

/// V-speed bugs stored with a pilot profile. `0` hides a bug, matching Settings.
struct PilotVSpeeds: Codable, Equatable, Sendable {
    var vr: Int
    var vx: Int
    var vy: Int
    var vg: Int
    var vref: Int

    static func from(defaults: UserDefaults, aircraft: AircraftProfile) -> PilotVSpeeds {
        PilotVSpeeds(
            vr: defaults.object(forKey: SettingKey.vr) as? Int ?? aircraft.vr,
            vx: defaults.object(forKey: SettingKey.vx) as? Int ?? aircraft.vx,
            vy: defaults.object(forKey: SettingKey.vy) as? Int ?? aircraft.vy,
            vg: defaults.object(forKey: SettingKey.vg) as? Int ?? aircraft.vg,
            vref: defaults.object(forKey: SettingKey.vref) as? Int ?? aircraft.vref
        )
    }
}

/// Usable fuel copied from the selected aircraft, with any Settings overrides.
struct PilotFuelSettings: Codable, Equatable, Sendable {
    var fullGal: Double
    var tabsGal: Double

    static func from(defaults: UserDefaults, aircraft: AircraftProfile) -> PilotFuelSettings {
        PilotFuelSettings(
            fullGal: defaults.object(forKey: SettingKey.fuelFull) as? Double ?? aircraft.fuelFullGal,
            tabsGal: defaults.object(forKey: SettingKey.fuelTabs) as? Double ?? aircraft.fuelTabsGal
        )
    }
}

/// X-Plane host and Offline Trainer flag for this profile.
struct PilotXPlaneSettings: Codable, Equatable, Sendable {
    var host: String
    var benchMode: Bool
}

/// Radio-coach and AI ATC preferences. API keys stay in `ProviderKeychain`.
struct PilotATCPreferences: Codable, Equatable, Sendable {
    var coachMode: String
    var pace: String
    var copyByEar: Bool
    var partyLine: Bool
    var activeProvider: AIProviderID
    var transportMode: String
    var ttsVoiceEngine: ATCVoiceEngine
}

/// Per-device-class panel layout. Mac Quad never overwrites Duo Stack.
struct DeviceLayoutPreference: Codable, Equatable, Sendable {
    var defaultPanelOnOpen: String
    var lastScreen: String?
    var paneChoices: [String: String]
    /// `"split"` or `"full"` for GDU / Duo layouts.
    var splitOrFull: String
    /// Layout-only timestamp so panel changes do not decide profile-settings conflicts.
    var updatedAt: Date

    static func defaults(for device: DeviceClass) -> DeviceLayoutPreference {
        let panel: String
        switch device {
        case .mac: panel = Screen.quad.rawValue
        case .iPad: panel = Screen.pfd.rawValue
        case .iPhone: panel = Screen.pfd.rawValue
        case .duoFolded: panel = Screen.gi275.rawValue
        case .duoUnfolded: panel = Screen.duoStack.rawValue
        }
        return DeviceLayoutPreference(
            defaultPanelOnOpen: panel,
            lastScreen: nil,
            paneChoices: [:],
            splitOrFull: "split",
            updatedAt: Date.distantPast
        )
    }

    enum CodingKeys: String, CodingKey {
        case defaultPanelOnOpen, lastScreen, paneChoices, splitOrFull, updatedAt
    }

    init(
        defaultPanelOnOpen: String,
        lastScreen: String?,
        paneChoices: [String: String],
        splitOrFull: String,
        updatedAt: Date = Date.distantPast
    ) {
        self.defaultPanelOnOpen = defaultPanelOnOpen
        self.lastScreen = lastScreen
        self.paneChoices = paneChoices
        self.splitOrFull = splitOrFull
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        defaultPanelOnOpen = try container.decode(String.self, forKey: .defaultPanelOnOpen)
        lastScreen = try container.decodeIfPresent(String.self, forKey: .lastScreen)
        paneChoices = try container.decodeIfPresent([String: String].self, forKey: .paneChoices) ?? [:]
        splitOrFull = try container.decodeIfPresent(String.self, forKey: .splitOrFull) ?? "split"
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date.distantPast
    }
}

/// Remembers a deleted profile or preset so CloudKit merge cannot resurrect it.
struct SyncTombstone: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case profile
        case preset
    }

    var id: UUID
    var kind: Kind
    var deletedAt: Date
}

/// Named custom panel configuration for one profile and device class.
struct PanelPresetRecord: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var profileID: UUID
    var name: String
    var deviceClass: DeviceClass
    var screen: String
    var paneChoices: [String: String]
    var splitOrFull: String
    var updatedAt: Date
}

/// Local pilot / aircraft profile. Contains no secrets.
struct PilotProfile: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var name: String
    var tailNumber: String
    var customATCCallsign: String?
    var aircraftProfileID: String
    var vSpeeds: PilotVSpeeds
    var fuel: PilotFuelSettings
    var xplane: PilotXPlaneSettings
    var atc: PilotATCPreferences
    /// Keyed by `DeviceClass.rawValue` so Mac, iPad, and Duo layouts stay independent.
    var layouts: [String: DeviceLayoutPreference]
    var updatedAt: Date

    func layout(for device: DeviceClass) -> DeviceLayoutPreference {
        layouts[device.rawValue] ?? .defaults(for: device)
    }

    mutating func setLayout(_ layout: DeviceLayoutPreference, for device: DeviceClass) {
        layouts[device.rawValue] = layout
    }

    static func makeDefault(
        name: String? = nil,
        from defaults: UserDefaults = .standard,
        id: UUID = UUID(),
        now: Date = Date()
    ) -> PilotProfile {
        let aircraftID = defaults.string(forKey: SettingKey.aircraftProfile) ?? AircraftProfile.sr22G1.id
        let aircraft = AircraftProfile.forID(aircraftID)
        let tail = defaults.string(forKey: "practiceTailNumber") ?? "N224SR"
        let custom = defaults.string(forKey: SettingKey.customATCAircraftType)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let coachRaw = defaults.string(forKey: "radioCoachMode") ?? RadioCoachMode.guided.rawValue
        let copyByEar: Bool = {
            if defaults.object(forKey: "atcCopyByEar") != nil {
                return defaults.bool(forKey: "atcCopyByEar")
            }
            return coachRaw != RadioCoachMode.guided.rawValue
        }()
        let partyLine = defaults.object(forKey: "atcPartyLineEnabled") == nil
            ? true : defaults.bool(forKey: "atcPartyLineEnabled")
        let provider = AIProviderID(rawValue: defaults.string(forKey: "atcAIProvider") ?? "") ?? .gemini
        let transport = defaults.string(forKey: "atcGeminiPipelineMode") ?? GeminiATCPipelineMode.structured.rawValue
        let voice = ATCVoiceEngine(rawValue: defaults.string(forKey: "atcVoiceEngine") ?? "") ?? .appleOnDevice
        let savedScreen = defaults.string(forKey: SettingKey.screen)
        var layouts: [String: DeviceLayoutPreference] = [:]
        for device in DeviceClass.allCases {
            var layout = DeviceLayoutPreference.defaults(for: device)
            if let savedScreen {
                layout.lastScreen = savedScreen
            }
            if let pane = defaults.string(forKey: SettingKey.duoSplitRightPane) {
                layout.paneChoices["duoSplitRightPane"] = pane
            }
            if defaults.object(forKey: SettingKey.gduFullPFD) != nil {
                layout.splitOrFull = defaults.bool(forKey: SettingKey.gduFullPFD) ? "full" : "split"
            }
            layouts[device.rawValue] = layout
        }
        return PilotProfile(
            id: id,
            name: name ?? "Default — \(aircraft.icaoType)",
            tailNumber: tail,
            customATCCallsign: (custom?.isEmpty == false) ? custom : nil,
            aircraftProfileID: aircraftID,
            vSpeeds: .from(defaults: defaults, aircraft: aircraft),
            fuel: .from(defaults: defaults, aircraft: aircraft),
            xplane: PilotXPlaneSettings(
                host: defaults.string(forKey: SettingKey.host) ?? "",
                benchMode: defaults.bool(forKey: SettingKey.bench)
            ),
            atc: PilotATCPreferences(
                coachMode: coachRaw,
                pace: defaults.string(forKey: "atcControllerPace") ?? ControllerPace.normal.rawValue,
                copyByEar: copyByEar,
                partyLine: partyLine,
                activeProvider: provider,
                transportMode: transport,
                ttsVoiceEngine: voice
            ),
            layouts: layouts,
            updatedAt: now
        )
    }
}

/// On-disk snapshot of profiles, the active profile, and named panel presets.
struct PilotProfileArchive: Codable, Equatable, Sendable {
    var profiles: [PilotProfile]
    var activeProfileID: UUID
    var presets: [PanelPresetRecord]
    var migratedFromUserDefaults: Bool
    var tombstones: [SyncTombstone]

    enum CodingKeys: String, CodingKey {
        case profiles, activeProfileID, presets, migratedFromUserDefaults, tombstones
    }

    init(
        profiles: [PilotProfile],
        activeProfileID: UUID,
        presets: [PanelPresetRecord],
        migratedFromUserDefaults: Bool,
        tombstones: [SyncTombstone] = []
    ) {
        self.profiles = profiles
        self.activeProfileID = activeProfileID
        self.presets = presets
        self.migratedFromUserDefaults = migratedFromUserDefaults
        self.tombstones = tombstones
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        profiles = try container.decode([PilotProfile].self, forKey: .profiles)
        activeProfileID = try container.decode(UUID.self, forKey: .activeProfileID)
        presets = try container.decode([PanelPresetRecord].self, forKey: .presets)
        migratedFromUserDefaults = try container.decode(Bool.self, forKey: .migratedFromUserDefaults)
        tombstones = try container.decodeIfPresent([SyncTombstone].self, forKey: .tombstones) ?? []
    }
}
