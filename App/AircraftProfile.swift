import Foundation

extension Notification.Name {
    static let aircraftProfileDidChange = Notification.Name("XAvionics.aircraftProfileDidChange")
}

/// Selectable GA aircraft performance & avionics configuration profile.
/// Drives PFD V-speed defaults, GFC 500 protections, Smart Glide L/D & Vg, Engine limits, and Bench Mode cruise.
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
    let vso: Double
    let vs1: Double
    let vfe: Double
    let vno: Double
    let vne: Double
    let espLowKt: Double
    let espHighKt: Double
    let uspMinKt: Double
    let uspClearKt: Double
    let ospMaxKt: Double
    let ospClearKt: Double
    let maxRPM: Double
    let cautionRPM: Double
    let maxMAP: Double
    let maxFuelFlow: Double
    let cautionCHT: Double
    let redlineCHT: Double
    let cautionOilTemp: Double
    let redlineOilTemp: Double
    let minVolts: Double
    let maxVolts: Double
    let fuelKgPerGal: Double
    let glideRatio: Double
    let cruiseIAS: Double

    static let sr22G1 = AircraftProfile(
        id: "sr22g1", name: "Cirrus SR22 G1", icaoType: "SR22", atcTelephony: "Cirrus", engine: "IO-550-N", cylinders: 6,
        fuelFullGal: 81, fuelTabsGal: 56,
        vr: 70, vx: 78, vy: 101, vg: 88, vref: 80,
        vso: 59, vs1: 70, vfe: 119, vno: 178, vne: 204,
        espLowKt: 72, espHighKt: 201, uspMinKt: 77, uspClearKt: 82, ospMaxKt: 194, ospClearKt: 186,
        maxRPM: 2700, cautionRPM: 2550, maxMAP: 30.5, maxFuelFlow: 28,
        cautionCHT: 420, redlineCHT: 460, cautionOilTemp: 220, redlineOilTemp: 240,
        minVolts: 24.5, maxVolts: 30.0, fuelKgPerGal: 2.662,
        glideRatio: 9.6, cruiseIAS: 140
    )

    static let sr22T = AircraftProfile(
        id: "sr22t", name: "Cirrus SR22T", icaoType: "S22T", atcTelephony: "Cirrus", engine: "TSIO-550-K", cylinders: 6,
        fuelFullGal: 92, fuelTabsGal: 60,
        vr: 73, vx: 80, vy: 101, vg: 92, vref: 85,
        vso: 60, vs1: 73, vfe: 119, vno: 176, vne: 205,
        espLowKt: 75, espHighKt: 202, uspMinKt: 80, uspClearKt: 85, ospMaxKt: 195, ospClearKt: 187,
        maxRPM: 2500, cautionRPM: 2450, maxMAP: 36.5, maxFuelFlow: 36,
        cautionCHT: 420, redlineCHT: 460, cautionOilTemp: 220, redlineOilTemp: 240,
        minVolts: 24.5, maxVolts: 30.0, fuelKgPerGal: 2.662,
        glideRatio: 9.6, cruiseIAS: 165
    )

    static let c172S = AircraftProfile(
        id: "c172s", name: "Cessna 172S Skyhawk", icaoType: "C172", atcTelephony: "Skyhawk", engine: "IO-360-L2A", cylinders: 4,
        fuelFullGal: 53, fuelTabsGal: 36,
        vr: 55, vx: 62, vy: 74, vg: 68, vref: 65,
        vso: 40, vs1: 48, vfe: 85, vno: 129, vne: 163,
        espLowKt: 52, espHighKt: 160, uspMinKt: 55, uspClearKt: 60, ospMaxKt: 153, ospClearKt: 145,
        maxRPM: 2700, cautionRPM: 2550, maxMAP: 30.0, maxFuelFlow: 14,
        cautionCHT: 435, redlineCHT: 500, cautionOilTemp: 225, redlineOilTemp: 245,
        minVolts: 24.5, maxVolts: 30.0, fuelKgPerGal: 2.662,
        glideRatio: 9.0, cruiseIAS: 115
    )

    static let da40NG = AircraftProfile(
        id: "da40ng", name: "Diamond DA40 NG", icaoType: "DA40", atcTelephony: "Diamond", engine: "Austro AE300", cylinders: 4,
        fuelFullGal: 39, fuelTabsGal: 28,
        vr: 59, vx: 66, vy: 76, vg: 73, vref: 70,
        vso: 49, vs1: 52, vfe: 98, vno: 130, vne: 172,
        espLowKt: 56, espHighKt: 169, uspMinKt: 60, uspClearKt: 65, ospMaxKt: 162, ospClearKt: 154,
        maxRPM: 2300, cautionRPM: 2150, maxMAP: 36.0, maxFuelFlow: 12,
        cautionCHT: 210, redlineCHT: 225, cautionOilTemp: 265, redlineOilTemp: 284,
        minVolts: 24.5, maxVolts: 30.0, fuelKgPerGal: 3.039,
        glideRatio: 11.0, cruiseIAS: 125
    )

    static let bonanzaA36 = AircraftProfile(
        id: "a36", name: "Beechcraft Bonanza A36", icaoType: "BE36", atcTelephony: "Bonanza", engine: "IO-550-B", cylinders: 6,
        fuelFullGal: 74, fuelTabsGal: 50,
        vr: 72, vx: 84, vy: 100, vg: 110, vref: 85,
        vso: 59, vs1: 68, vfe: 124, vno: 167, vne: 205,
        espLowKt: 72, espHighKt: 202, uspMinKt: 76, uspClearKt: 81, ospMaxKt: 195, ospClearKt: 187,
        maxRPM: 2700, cautionRPM: 2550, maxMAP: 30.5, maxFuelFlow: 28,
        cautionCHT: 420, redlineCHT: 460, cautionOilTemp: 220, redlineOilTemp: 240,
        minVolts: 24.5, maxVolts: 30.0, fuelKgPerGal: 2.662,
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
        NotificationCenter.default.post(name: .aircraftProfileDidChange, object: self)
    }
}
