import Foundation

/// Values read from X-Plane. The raw value is the index echoed back by RREF.
enum DataRef: Int32, CaseIterable, Codable {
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
    case seaLevelPressurePa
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
    case elevation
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

    // Extended IFR / Garmin G500 TXi / GFC 500 / GTX 345 / Failure datarefs
    case altitudeHoldFt
    case backCourseMode
    case radioAltitude
    case turnRate
    case transponderLight
    case transponderIdent
    case nav1Hdef
    case nav1Vdef
    case nav1HasGs
    case nav1HasDme
    case nav2HasDme
    case nav1DmeDist
    case nav2DmeDist
    case nav1Obs
    case nav2Obs
    case markerSens
    case failPitot
    case failStatic
    case failAhars
    case failHeading
    case failNav1
    case failNav2
    case failCom1
    case failCom2
    case failXpndr
    case failBus1
    case failServo
    case elevatorTrim
    case elevatorTrimDir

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
        case .seaLevelPressurePa: return "sim/weather/region/sealevel_pressure_pas"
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
        case .selectedAirspeed: return "sim/cockpit2/autopilot/airspeed_dial_kts_mach"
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
        case .elevation: return "sim/flightmodel/position/elevation"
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
        case .altitudeHoldFt: return "sim/cockpit2/autopilot/altitude_hold_ft"
        case .backCourseMode: return "sim/cockpit2/autopilot/backcourse_status"
        case .radioAltitude: return "sim/cockpit2/gauges/indicators/radio_altimeter_height_ft_pilot"
        case .turnRate: return "sim/cockpit2/gauges/indicators/turn_rate_heading_deg_pilot"
        case .transponderLight: return "sim/cockpit2/radios/indicators/transponder_light"
        case .transponderIdent: return "sim/cockpit/radios/transponder_id"
        case .nav1Hdef: return "sim/cockpit2/radios/indicators/nav1_hdef_dots_pilot"
        case .nav1Vdef: return "sim/cockpit2/radios/indicators/nav1_vdef_dots_pilot"
        case .nav1HasGs: return "sim/cockpit2/radios/indicators/nav1_display_vertical"
        case .nav1HasDme: return "sim/cockpit2/radios/indicators/nav1_has_dme"
        case .nav2HasDme: return "sim/cockpit2/radios/indicators/nav2_has_dme"
        case .nav1DmeDist: return "sim/cockpit2/radios/indicators/nav1_dme_distance_nm"
        case .nav2DmeDist: return "sim/cockpit2/radios/indicators/nav2_dme_distance_nm"
        case .nav1Obs: return "sim/cockpit2/radios/actuators/nav1_obs_deg_mag_pilot"
        case .nav2Obs: return "sim/cockpit2/radios/actuators/nav2_obs_deg_mag_pilot"
        case .markerSens: return "sim/cockpit2/radios/actuators/audio_marker_sens"
        case .failPitot: return "sim/operation/failures/rel_pitot"
        case .failStatic: return "sim/operation/failures/rel_static"
        case .failAhars: return "sim/operation/failures/rel_g_arhoriz"
        case .failHeading: return "sim/operation/failures/rel_g_hdg"
        case .failNav1: return "sim/operation/failures/rel_nav1"
        case .failNav2: return "sim/operation/failures/rel_nav2"
        case .failCom1: return "sim/operation/failures/rel_com1"
        case .failCom2: return "sim/operation/failures/rel_com2"
        case .failXpndr: return "sim/operation/failures/rel_xpndr"
        case .failBus1: return "sim/operation/failures/rel_esys"
        case .failServo: return "sim/operation/failures/rel_auto_servos"
        case .elevatorTrim: return "sim/cockpit2/controls/elevator_trim"
        case .elevatorTrimDir: return "sim/cockpit2/autopilot/pitch_trim_direction"
        }
    }

    /// Tiered subscription rates keep flight instruments smooth without flooding UDP.
    var hertz: Int32 {
        switch self {
        case .pitch, .roll, .airspeed, .altitude, .heading, .verticalSpeed, .slip, .turnRate,
             .directorPitch, .directorRoll, .lateralDots, .verticalDots, .nav1Hdef, .nav1Vdef, .groundTrack:
            return 30
        case .latitude, .longitude, .elevation, .trueHeading, .magHeading, .groundSpeed, .trueAirspeed,
             .baro, .selectedAltitude, .headingBug, .course, .source, .hasLateral, .hasVertical,
             .fromTo, .hasDistance, .distance, .minutes, .autopilot, .director, .yawDamper,
             .rollMode, .headingMode, .navMode, .gpsMode, .approachMode, .pitchMode, .altitudeMode,
             .vsMode, .speedMode, .glideslopeMode, .togaStatus, .backCourseMode, .altitudeHoldFt,
             .selectedVerticalSpeed, .selectedAirspeed, .radioAltitude, .nav1Bearing, .nav2Bearing,
             .gpsBearing, .nav1Obs, .nav2Obs:
            return 10
        case .com1Active, .com1Standby, .nav1Active, .nav1Standby, .com2Active, .com2Standby,
             .nav2Active, .nav2Standby, .squawk, .transponderMode, .transponderLight, .transponderIdent,
             .micSelect, .listenCom1, .listenCom2, .listenNav1, .listenNav2, .listenDME, .listenMarker,
             .markerSens, .outerMarker, .middleMarker, .innerMarker, .windFrom, .windSpeed, .seaLevelPressurePa,
             .nav1Received, .nav2Received, .nav1HasGs, .nav1HasDme, .nav2HasDme, .nav1DmeDist, .nav2DmeDist,
             .elevatorTrim, .elevatorTrimDir:
            return 4
        case .rpm, .manifold, .fuelFlow, .oilTemp, .oilPressure, .power, .fuelLeft, .fuelRight,
             .volts, .cht1, .cht2, .cht3, .cht4, .cht5, .cht6, .egt1, .egt2, .egt3, .egt4, .egt5, .egt6,
             .amps1, .amps2, .batteryAmps, .airTemp, .gpsFailure, .failPitot, .failStatic, .failAhars,
             .failHeading, .failNav1, .failNav2, .failCom1, .failCom2, .failXpndr, .failBus1, .failServo:
            return 2
        case .vso, .vs1, .vfe, .vno, .vne, .maxPower, .hobbs:
            return 1
        }
    }
}

/// Buttons pressed in X-Plane with a UDP "CMND" message.
enum XCommand: String, Codable, CaseIterable {
    case autopilot = "sim/autopilot/servos_toggle"
    case servosOn = "sim/autopilot/servos_on"
    case servosOff = "sim/autopilot/servos_off"
    case apDisconnect = "sim/autopilot/servos_off_any"
    case flightDirector = "sim/autopilot/fdir_toggle"
    case flightDirectorOn = "sim/autopilot/fdir_on"
    case yawDamper = "sim/systems/yaw_damper_toggle"
    case level = "sim/autopilot/wing_leveler"
    case heading = "sim/autopilot/heading"
    case nav = "sim/autopilot/NAV"
    case approach = "sim/autopilot/approach"
    case backCourse = "sim/autopilot/back_course"
    case indicatedAirspeed = "sim/autopilot/level_change"
    case verticalSpeed = "sim/autopilot/vertical_speed"
    case altitude = "sim/autopilot/altitude_hold"
    case noseUp = "sim/autopilot/nose_up"
    case noseDown = "sim/autopilot/nose_down"
    case goAround = "sim/autopilot/take_off_go_around"
    case cws = "sim/autopilot/control_wheel_steer"
    case swapCom1 = "sim/radios/com1_standy_flip"
    case swapNav1 = "sim/radios/nav1_standy_flip"
    case swapCom2 = "sim/radios/com2_standy_flip"
    case swapNav2 = "sim/radios/nav2_standy_flip"
    case ident = "sim/transponder/transponder_ident"

    /// X-Plane UDP CMND format: "CMND\0" + null-terminated command path.
    /// Trailing \0 prevents X-Plane from reading leftover bytes from prior RREF/DREF packets.
    var packet: Data {
        var data = Data("CMND\0".utf8)
        data.append(contentsOf: rawValue.utf8)
        data.append(0)
        return data
    }
}

/// X-Plane's UDP "BECN" multicast beacon (239.255.1.1:49707).
enum BECN {
    struct Info: Equatable {
        let port: UInt16
        let hostName: String?
    }

    /// Parses the UDP receive port (bytes 19..20, little-endian) and optional computer name.
    static func parse(_ data: Data) -> Info? {
        let bytes = [UInt8](data)
        guard bytes.count >= 21, bytes.starts(with: Array("BECN".utf8)) else { return nil }
        let rawPort = UInt16(bytes[19]) | (UInt16(bytes[20]) << 8)
        let port = rawPort > 0 ? rawPort : 49000
        var name: String? = nil
        if bytes.count > 21 {
            let tail = bytes[21...]
            let end = tail.firstIndex(of: 0) ?? tail.endIndex
            let str = String(bytes: tail[..<end], encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let str, !str.isEmpty { name = str }
        }
        return Info(port: port, hostName: name)
    }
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
struct Target: Equatable, Codable {
    var lat = 0.0, lon = 0.0
    var elevation = 0.0         // metres above sea level
    var verticalSpeed = 0.0     // fpm (estimated from elevation delta)
    var track: Double?          // degrees true (estimated from position delta)
    var lastTime: TimeInterval = 0
    var prevLat: Double? = nil
    var prevLon: Double? = nil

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

    static func store(_ value: Double, index: Int32, in targets: inout [Int: Target], now: TimeInterval) {
        let slot = Int(index - base) / 3, field = Int(index - base) % 3
        var target = targets[slot] ?? Target()
        let prevEle = target.elevation
        let prevTime = target.lastTime
        switch field {
        case 0: target.lat = value
        case 1: target.lon = value
        default:
            target.elevation = value
            if prevTime > 0 && now - prevTime >= 0.4 && target.isThere {
                let dt = now - prevTime
                let fpm = (target.elevation - prevEle) * 3.28084 / dt * 60
                if abs(fpm) < 12000 {
                    target.verticalSpeed = target.verticalSpeed * 0.6 + fpm * 0.4
                }
                if let pLat = target.prevLat, let pLon = target.prevLon {
                    let prevPoint = GeoPoint(lat: pLat, lon: pLon)
                    if prevPoint.distance(to: target.point) > 0.005 {
                        target.track = prevPoint.bearing(to: target.point)
                    }
                }
                target.prevLat = target.lat
                target.prevLon = target.lon
                target.lastTime = now
            } else if prevTime == 0 {
                if target.isThere {
                    target.prevLat = target.lat
                    target.prevLon = target.lon
                }
                target.lastTime = now
            }
        }
        targets[slot] = target
    }
}
