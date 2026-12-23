import Foundation

/// Values read from X-Plane. The raw value is the index echoed back by RREF.
enum DataRef: Int32, CaseIterable {
    case pitch
    case roll
    case airspeed
    case altitude
    case heading
    case verticalSpeed
    case slip
    case baro
    case trueAirspeed
    case groundSpeed
    case windFrom
    case windSpeed
    case airTemp
    case selectedAltitude
    case headingBug
    case source
    case course
    case lateralDots
    case verticalDots
    case hasLateral
    case hasVertical
    case fromTo
    case hasDistance
    case distance
    case minutes
    case autopilot
    case director
    case directorPitch
    case directorRoll
    case yawDamper
    case rollMode
    case headingMode
    case navMode
    case gpsMode
    case approachMode
    case pitchMode
    case altitudeMode
    case vsMode
    case speedMode
    case glideslopeMode
    case vso
    case vs1
    case vfe
    case vno
    case vne
    case com1Active
    case com1Standby
    case nav1Active
    case nav1Standby
    case squawk
    case transponderMode
    case selectedVerticalSpeed
    case selectedAirspeed
    case nav1Bearing
    case nav2Bearing
    case gpsBearing
    case nav1Received
    case nav2Received
    case outerMarker
    case middleMarker
    case innerMarker
    case latitude
    case longitude
    case trueHeading
    case magHeading
    case rpm
    case manifold
    case fuelFlow
    case oilTemp
    case oilPressure
    case power
    case maxPower
    case fuelLeft
    case fuelRight
    case volts
    case groundTrack
    case cht1, cht2, cht3, cht4, cht5, cht6
    case egt1, egt2, egt3, egt4, egt5, egt6
    case amps1, amps2, batteryAmps, hobbs
    case togaStatus, gpsFailure
    case com2Active, com2Standby, nav2Active, nav2Standby
    case micSelect, listenCom1, listenCom2, listenNav1, listenNav2, listenDME, listenMarker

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
        case .trueAirspeed: return "sim/cockpit2/gauges/indicators/true_airspeed_kts_pilot"
        case .groundSpeed: return "sim/cockpit2/gauges/indicators/ground_speed_kt"
        case .windFrom: return "sim/cockpit2/gauges/indicators/wind_heading_deg_mag"
        case .windSpeed: return "sim/cockpit2/gauges/indicators/wind_speed_kts"
        case .airTemp: return "sim/cockpit2/temperature/outside_air_temp_degc"
        case .selectedAltitude: return "sim/cockpit2/autopilot/altitude_dial_ft"
        case .headingBug: return "sim/cockpit2/autopilot/heading_dial_deg_mag_pilot"
        case .source: return "sim/cockpit2/radios/actuators/HSI_source_select_pilot"
        case .course: return "sim/cockpit2/radios/actuators/hsi_obs_deg_mag_pilot"
        case .lateralDots: return "sim/cockpit2/radios/indicators/hsi_hdef_dots_pilot"
        case .verticalDots: return "sim/cockpit2/radios/indicators/hsi_vdef_dots_pilot"
        case .hasLateral: return "sim/cockpit2/radios/indicators/hsi_display_horizontal_pilot"
        case .hasVertical: return "sim/cockpit2/radios/indicators/hsi_display_vertical_pilot"
        case .fromTo: return "sim/cockpit2/radios/indicators/hsi_flag_from_to_pilot"
        case .hasDistance: return "sim/cockpit2/radios/indicators/hsi_has_dme_pilot"
        case .distance: return "sim/cockpit2/radios/indicators/hsi_dme_distance_nm_pilot"
        case .minutes: return "sim/cockpit2/radios/indicators/hsi_dme_time_min_pilot"
        case .autopilot: return "sim/cockpit2/autopilot/servos_on"
        case .director: return "sim/cockpit2/autopilot/flight_director_mode"
        case .directorPitch: return "sim/cockpit2/autopilot/flight_director_pitch_deg"
        case .directorRoll: return "sim/cockpit2/autopilot/flight_director_roll_deg"
        case .yawDamper: return "sim/cockpit2/switches/yaw_damper_on"
        case .rollMode: return "sim/cockpit2/autopilot/roll_status"
        case .headingMode: return "sim/cockpit2/autopilot/heading_status"
        case .navMode: return "sim/cockpit2/autopilot/nav_status"
        case .gpsMode: return "sim/cockpit2/autopilot/gpss_status"
        case .approachMode: return "sim/cockpit2/autopilot/approach_status"
        case .pitchMode: return "sim/cockpit2/autopilot/pitch_status"
        case .altitudeMode: return "sim/cockpit2/autopilot/altitude_hold_status"
        case .vsMode: return "sim/cockpit2/autopilot/vvi_status"
        case .speedMode: return "sim/cockpit2/autopilot/speed_status"
        case .glideslopeMode: return "sim/cockpit2/autopilot/glideslope_status"
        case .vso: return "sim/aircraft/view/acf_Vso"
        case .vs1: return "sim/aircraft/view/acf_Vs"
        case .vfe: return "sim/aircraft/view/acf_Vfe"
        case .vno: return "sim/aircraft/view/acf_Vno"
        case .vne: return "sim/aircraft/view/acf_Vne"
        case .com1Active: return "sim/cockpit2/radios/actuators/com1_frequency_hz_833"
        case .com1Standby: return "sim/cockpit2/radios/actuators/com1_standby_frequency_hz_833"
        case .nav1Active: return "sim/cockpit2/radios/actuators/nav1_frequency_hz"
        case .nav1Standby: return "sim/cockpit2/radios/actuators/nav1_standby_frequency_hz"
        case .squawk: return "sim/cockpit/radios/transponder_code"
        case .transponderMode: return "sim/cockpit/radios/transponder_mode"
        case .selectedVerticalSpeed: return "sim/cockpit2/autopilot/vvi_dial_fpm"
        case .selectedAirspeed: return "sim/cockpit2/autopilot/airspeed_dial_kts"
        case .nav1Bearing: return "sim/cockpit2/radios/indicators/nav1_bearing_deg_mag"
        case .nav2Bearing: return "sim/cockpit2/radios/indicators/nav2_bearing_deg_mag"
        case .gpsBearing: return "sim/cockpit2/radios/indicators/gps_bearing_deg_mag"
        case .nav1Received: return "sim/cockpit2/radios/indicators/nav1_display_horizontal"
        case .nav2Received: return "sim/cockpit2/radios/indicators/nav2_display_horizontal"
        case .outerMarker: return "sim/cockpit2/radios/indicators/over_outer_marker"
        case .middleMarker: return "sim/cockpit2/radios/indicators/over_middle_marker"
        case .innerMarker: return "sim/cockpit2/radios/indicators/over_inner_marker"
        case .latitude: return "sim/flightmodel/position/latitude"
        case .longitude: return "sim/flightmodel/position/longitude"
        case .trueHeading: return "sim/flightmodel/position/true_psi"
        case .magHeading: return "sim/flightmodel/position/mag_psi"
        case .rpm: return "sim/cockpit2/engine/indicators/engine_speed_rpm[0]"
        case .manifold: return "sim/cockpit2/engine/indicators/MPR_in_hg[0]"
        case .fuelFlow: return "sim/cockpit2/engine/indicators/fuel_flow_kg_sec[0]"
        case .oilTemp: return "sim/cockpit2/engine/indicators/oil_temperature_deg_C[0]"
        case .oilPressure: return "sim/cockpit2/engine/indicators/oil_pressure_psi[0]"
        case .power: return "sim/cockpit2/engine/indicators/power_watts[0]"
        case .maxPower: return "sim/aircraft/engine/acf_pmax_per_engine[0]"
        case .hobbs: return "sim/time/hobbs_time"
        case .togaStatus: return "sim/cockpit2/autopilot/TOGA_status"
        case .gpsFailure: return "sim/operation/failures/rel_gps"
        case .com2Active: return "sim/cockpit2/radios/actuators/com2_frequency_hz_833"
        case .com2Standby: return "sim/cockpit2/radios/actuators/com2_standby_frequency_hz_833"
        case .nav2Active: return "sim/cockpit2/radios/actuators/nav2_frequency_hz"
        case .nav2Standby: return "sim/cockpit2/radios/actuators/nav2_standby_frequency_hz"
        case .micSelect: return "sim/cockpit2/radios/actuators/audio_com_selection"
        case .listenCom1: return "sim/cockpit2/radios/actuators/audio_selection_com1"
        case .listenCom2: return "sim/cockpit2/radios/actuators/audio_selection_com2"
        case .listenNav1: return "sim/cockpit2/radios/actuators/audio_selection_nav1"
        case .listenNav2: return "sim/cockpit2/radios/actuators/audio_selection_nav2"
        case .listenDME: return "sim/cockpit2/radios/actuators/audio_dme_enabled"
        case .listenMarker: return "sim/cockpit2/radios/actuators/audio_marker_enabled"
        case .amps1: return "sim/cockpit2/electrical/generator_amps[0]"
        case .amps2: return "sim/cockpit2/electrical/generator_amps[1]"
        case .batteryAmps: return "sim/cockpit2/electrical/battery_amps[0]"
        case .cht1: return "sim/flightmodel2/engines/CHT_CYL_cel[0]"
        case .cht2: return "sim/flightmodel2/engines/CHT_CYL_cel[1]"
        case .cht3: return "sim/flightmodel2/engines/CHT_CYL_cel[2]"
        case .cht4: return "sim/flightmodel2/engines/CHT_CYL_cel[3]"
        case .cht5: return "sim/flightmodel2/engines/CHT_CYL_cel[4]"
        case .cht6: return "sim/flightmodel2/engines/CHT_CYL_cel[5]"
        case .egt1: return "sim/flightmodel2/engines/EGT_CYL_cel[0]"
        case .egt2: return "sim/flightmodel2/engines/EGT_CYL_cel[1]"
        case .egt3: return "sim/flightmodel2/engines/EGT_CYL_cel[2]"
        case .egt4: return "sim/flightmodel2/engines/EGT_CYL_cel[3]"
        case .egt5: return "sim/flightmodel2/engines/EGT_CYL_cel[4]"
        case .egt6: return "sim/flightmodel2/engines/EGT_CYL_cel[5]"
        case .fuelLeft: return "sim/cockpit2/fuel/fuel_quantity[0]"
        case .fuelRight: return "sim/cockpit2/fuel/fuel_quantity[1]"
        case .volts: return "sim/cockpit2/electrical/bus_volts[0]"
        case .groundTrack: return "sim/cockpit2/gauges/indicators/ground_track_mag_pilot"
        }
    }
}

/// Buttons pressed in X-Plane with a UDP "CMND" message.
enum XCommand: String {
    case autopilot = "sim/autopilot/servos_toggle"
    case flightDirector = "sim/autopilot/fdir_toggle"
    case yawDamper = "sim/systems/yaw_damper_toggle"
    case level = "sim/autopilot/wing_leveler"
    case heading = "sim/autopilot/heading"
    case nav = "sim/autopilot/NAV"
    case approach = "sim/autopilot/approach"
    case indicatedAirspeed = "sim/autopilot/level_change"
    case verticalSpeed = "sim/autopilot/vertical_speed"
    case altitude = "sim/autopilot/altitude_hold"
    case noseUp = "sim/autopilot/nose_up"
    case noseDown = "sim/autopilot/nose_down"
    case goAround = "sim/autopilot/take_off_go_around"
    case swapCom1 = "sim/radios/com1_standy_flip"
    case swapNav1 = "sim/radios/nav1_standy_flip"
    case swapCom2 = "sim/radios/com2_standy_flip"
    case swapNav2 = "sim/radios/nav2_standy_flip"
    case ident = "sim/transponder/transponder_ident"

    var packet: Data { Data("CMND\0".utf8) + Data(rawValue.utf8) }
}

/// X-Plane's UDP "RREF" messages. Numbers are little-endian.
enum RREF {
    /// "RREF\0", frequency (Int32), index (Int32), dataref path padded to 400 bytes.
    /// A frequency of 0 cancels the subscription.
    static func request(_ ref: DataRef, hertz: Int32) -> Data {
        request(ref.path, index: ref.rawValue, hertz: hertz)
    }

    static func request(_ name: String, index: Int32, hertz: Int32) -> Data {
        var data = Data("RREF\0".utf8)
        for value in [hertz, index] {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        var path = Data(name.utf8)
        path.append(Data(count: 400 - path.count))
        data.append(path)
        return data
    }

    /// "DREF\0", value (Float32), dataref path padded to 500 bytes. Sets a value in X-Plane.
    static func write(_ ref: DataRef, value: Double) -> Data {
        write(path: ref.path, value: value)
    }

    static func write(path name: String, value: Double) -> Data {
        var data = Data("DREF\0".utf8)
        withUnsafeBytes(of: Float(value).bitPattern.littleEndian) { data.append(contentsOf: $0) }
        var path = Data(name.utf8)
        path.append(Data(count: 500 - path.count))
        data.append(path)
        return data
    }

    /// "RREF" plus one byte, then 8-byte pairs of index (Int32) and value (Float32).
    static func parse(_ data: Data) -> [DataRef: Double] {
        var values: [DataRef: Double] = [:]
        for (index, value) in pairs(data) {
            if let ref = DataRef(rawValue: index) { values[ref] = value }
        }
        return values
    }

    static func pairs(_ data: Data) -> [(Int32, Double)] {
        let bytes = [UInt8](data)
        guard bytes.count >= 13, bytes.starts(with: Array("RREF".utf8)) else { return [] }

        func word(_ at: Int) -> UInt32 {
            (0..<4).reduce(0) { $0 | UInt32(bytes[at + $1]) << (8 * $1) }
        }

        var found: [(Int32, Double)] = []
        for offset in stride(from: 5, through: bytes.count - 8, by: 8) {
            let value = Float(bitPattern: word(offset + 4))
            if value.isFinite { found.append((Int32(bitPattern: word(offset)), Double(value))) }
        }
        return found
    }
}

/// Another aircraft. Slot 0 is our own, so it is never asked for.
struct Target: Equatable {
    var lat = 0.0, lon = 0.0
    var elevation = 0.0         // metres above sea level

    var isThere: Bool { lat != 0 || lon != 0 }
    var point: GeoPoint { GeoPoint(lat: lat, lon: lon) }

    static let base: Int32 = 1000
    private static let slots = 1...12
    private static let names = ["lat", "lon", "ele"]

    static let requests: [(Int32, String)] = slots.flatMap { slot in
        names.enumerated().map { offset, name in
            (base + Int32(slot * 3 + offset), "sim/cockpit2/tcas/targets/position/\(name)[\(slot)]")
        }
    }

    static func store(_ value: Double, index: Int32, in targets: inout [Int: Target]) {
        let slot = Int(index - base) / 3, field = Int(index - base) % 3
        var target = targets[slot] ?? Target()
        switch field {
        case 0: target.lat = value
        case 1: target.lon = value
        default: target.elevation = value
        }
        targets[slot] = target
    }
}
