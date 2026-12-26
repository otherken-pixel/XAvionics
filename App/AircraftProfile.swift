import Foundation

/// Selectable GA aircraft performance & avionics configuration profile.
/// Drives PFD V-speed defaults, Smart Glide L/D & Vg, Engine fuel capacity, and Bench Mode cruise.
struct AircraftProfile: Identifiable, Equatable, Hashable {
    let id: String
    let name: String
    let icaoType: String
    let atcTelephony: String
    let engine: String
    let cylinders: Int
    let fuelFullGal: Double
    let fuelTabsGal: Double
    let vr: Int
    let vx: Int
    let vy: Int
    let vg: Int
    let vref: Int
    let glideRatio: Double
    let cruiseIAS: Double

    static let sr22G1 = AircraftProfile(
        id: "sr22g1", name: "Cirrus SR22 G1", icaoType: "SR22", atcTelephony: "Cirrus", engine: "IO-550-N", cylinders: 6,
        fuelFullGal: 81, fuelTabsGal: 56,
        vr: 70, vx: 78, vy: 101, vg: 88, vref: 80,
        glideRatio: 9.6, cruiseIAS: 140
    )

    static let sr22T = AircraftProfile(
        id: "sr22t", name: "Cirrus SR22T", icaoType: "S22T", atcTelephony: "Cirrus", engine: "TSIO-550-K", cylinders: 6,
        fuelFullGal: 92, fuelTabsGal: 60,
        vr: 73, vx: 80, vy: 101, vg: 92, vref: 85,
        glideRatio: 9.6, cruiseIAS: 165
    )

    static let c172S = AircraftProfile(
        id: "c172s", name: "Cessna 172S Skyhawk", icaoType: "C172", atcTelephony: "Skyhawk", engine: "IO-360-L2A", cylinders: 4,
        fuelFullGal: 53, fuelTabsGal: 36,
        vr: 55, vx: 62, vy: 74, vg: 68, vref: 65,
        glideRatio: 9.0, cruiseIAS: 115
    )

    static let da40NG = AircraftProfile(
        id: "da40ng", name: "Diamond DA40 NG", icaoType: "DA40", atcTelephony: "Diamond", engine: "Austro AE300", cylinders: 4,
        fuelFullGal: 39, fuelTabsGal: 28,
        vr: 59, vx: 66, vy: 76, vg: 73, vref: 70,
        glideRatio: 11.0, cruiseIAS: 125
    )

    static let bonanzaA36 = AircraftProfile(
        id: "a36", name: "Beechcraft Bonanza A36", icaoType: "BE36", atcTelephony: "Bonanza", engine: "IO-550-B", cylinders: 6,
        fuelFullGal: 74, fuelTabsGal: 50,
        vr: 72, vx: 84, vy: 100, vg: 110, vref: 85,
        glideRatio: 10.2, cruiseIAS: 160
    )

    static let all: [AircraftProfile] = [.sr22G1, .sr22T, .c172S, .da40NG, .bonanzaA36]

    static func forID(_ id: String) -> AircraftProfile {
        all.first { $0.id == id } ?? .sr22G1
    }

    static var current: AircraftProfile {
        forID(UserDefaults.standard.string(forKey: SettingKey.aircraftProfile) ?? sr22G1.id)
    }

    /// Spoken FAA ATC aircraft type (uses user's custom override if set, otherwise the selected profile's telephony).
    static var effectiveATCTelephony: String {
        let custom = (UserDefaults.standard.string(forKey: SettingKey.customATCAircraftType) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return custom.isEmpty ? current.atcTelephony : custom
    }

    /// Persists this profile and applies its V-speed and fuel defaults.
    func apply() {
        let defaults = UserDefaults.standard
        defaults.set(id, forKey: SettingKey.aircraftProfile)
        defaults.set(vr, forKey: SettingKey.vr)
        defaults.set(vx, forKey: SettingKey.vx)
        defaults.set(vy, forKey: SettingKey.vy)
        defaults.set(vg, forKey: SettingKey.vg)
        defaults.set(vref, forKey: SettingKey.vref)
        defaults.set(fuelFullGal, forKey: SettingKey.fuelFull)
        defaults.set(fuelTabsGal, forKey: SettingKey.fuelTabs)
    }
}
