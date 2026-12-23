import Foundation

/// Values read from X-Plane. The raw value is the index echoed back by RREF.
enum DataRef: Int32, CaseIterable {
    case pitch, roll, airspeed, altitude, heading, verticalSpeed, slip, baro

    var path: String {
        switch self {
        case .pitch: return "sim/cockpit2/gauges/indicators/pitch_AHARS_deg_pilot"
        case .roll: return "sim/cockpit2/gauges/indicators/roll_AHARS_deg_pilot"
        case .airspeed: return "sim/cockpit2/gauges/indicators/airspeed_kts_pilot"
        case .altitude: return "sim/cockpit2/gauges/indicators/altitude_ft_pilot"
        case .heading: return "sim/cockpit2/gauges/indicators/heading_AHARS_deg_mag_pilot"
        case .verticalSpeed: return "sim/cockpit2/gauges/indicators/vvi_fpm_pilot"
        case .slip: return "sim/cockpit2/gauges/indicators/slip_deg"
        case .baro: return "sim/cockpit2/gauges/actuators/barometer_setting_in_hg_pilot"
        }
    }
}

/// X-Plane's UDP "RREF" messages. Numbers are little-endian.
enum RREF {
    /// "RREF\0", frequency (Int32), index (Int32), dataref path padded to 400 bytes.
    /// A frequency of 0 cancels the subscription.
    static func request(_ ref: DataRef, hertz: Int32) -> Data {
        var data = Data("RREF\0".utf8)
        for value in [hertz, ref.rawValue] {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        var path = Data(ref.path.utf8)
        path.append(Data(count: 400 - path.count))
        data.append(path)
        return data
    }

    /// "RREF" plus one byte, then 8-byte pairs of index (Int32) and value (Float32).
    static func parse(_ data: Data) -> [DataRef: Double] {
        let bytes = [UInt8](data)
        guard bytes.count >= 13, bytes.starts(with: Array("RREF".utf8)) else { return [:] }

        func word(_ at: Int) -> UInt32 {
            (0..<4).reduce(0) { $0 | UInt32(bytes[at + $1]) << (8 * $1) }
        }

        var values: [DataRef: Double] = [:]
        for offset in stride(from: 5, through: bytes.count - 8, by: 8) {
            guard let ref = DataRef(rawValue: Int32(bitPattern: word(offset))) else { continue }
            let value = Float(bitPattern: word(offset + 4))
            if value.isFinite { values[ref] = Double(value) }
        }
        return values
    }
}
