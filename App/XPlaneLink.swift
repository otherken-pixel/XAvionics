import Foundation
import Darwin
import AudioToolbox

/// Low-rate telemetry snapshot (5 Hz + immediate on user/discrete actions) so MFD, GTN,
/// and Controls panels avoid re-evaluating their entire SwiftUI trees on every 30 Hz attitude packet.
@MainActor
final class PanelTelemetry: ObservableObject {
    @Published var values: [DataRef: Double] = [:]
    @Published var isLive = false
    @Published var traffic: [Int: Target] = [:]
    @Published var identUntil: Date?
}

/// Talks to X-Plane over an unconnected UDP socket, so replies are accepted
/// whatever source port X-Plane sends them from. Also listens for X-Plane's
/// BECN multicast beacon so the host IP can be discovered automatically.
@MainActor
final class XPlaneLink: ObservableObject {
    @Published private(set) var values: [DataRef: Double] = [:]
    @Published private(set) var isLive = false
    /// Other aircraft, by X-Plane's TCAS slot.
    @Published private(set) var traffic: [Int: Target] = [:]
    /// Throttled snapshot for MFD/GTN/Controls panels (5 Hz + instant on button/knob actions).
    let panelTelemetry = PanelTelemetry()
    private var lastPanelSync = Date.distantPast
    private var heard: [Int: Target] = [:]
    /// When the autopilot last disconnected; cleared by the next AP press or second AP DISC.
    @Published var apDisconnected: Date?
    /// Active transponder IDENT window (18 seconds).
    @Published var identUntil: Date?
    /// No X-Plane: made-up SR22 G1 values parked at KUZA, to practice controls offline.
    @Published private(set) var isBench = false
    /// When true in Bench Mode, runs a 20 Hz kinematic flight model responding to GFC 500 & GTN.
    @Published private(set) var isBenchFlying = false
    /// Auto-discovered X-Plane host IP from the BECN multicast beacon.
    @Published private(set) var discoveredHost: String?

    /// Optional callback fired whenever TO/GA is pressed so Navigator can activate missed approach.
    var onGoAround: (() -> Void)?
    /// Optional callback fired when pitch wheel is moved so VNAV can hand off to VS cleanly.
    var onPitchWheel: (() -> Void)?
    /// Optional callback supplying lateral steering bank/heading & glidepath target for Bench Auto-Fly.
    var benchNavGuidance: (() -> (desiredHeadingMag: Double?, glidepathFpm: Double?))?

    private var socketFD: Int32 = -1
    private var reader: DispatchSourceRead?
    private var beaconFD: Int32 = -1
    private var beaconReader: DispatchSourceRead?
    private var timer: Timer?
    private var benchTimer: Timer?
    private var address = sockaddr_in()
    private var currentHost = ""
    private var lastPacket = Date.distantPast
    private var lastSubscribe = Date.distantPast

    /// `host` is the X-Plane computer's IPv4 address, such as 192.168.1.20.
    /// If empty, starts listening for X-Plane's BECN beacon and connects automatically.
    func start(host: String) {
        stop()
        if UserDefaults.standard.bool(forKey: "bench") { return startBench() }

        startBeaconListener()
        let trimmed = host.trimmingCharacters(in: .whitespaces)
        currentHost = trimmed
        let chosen = trimmed.isEmpty ? (discoveredHost ?? "") : trimmed
        connectSocket(to: chosen)
    }

    private func connectSocket(to ip: String) {
        guard !ip.isEmpty else { return }
        var target = sockaddr_in()
        target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        target.sin_family = sa_family_t(AF_INET)
        target.sin_port = in_port_t(49000).bigEndian
        guard inet_pton(AF_INET, ip, &target.sin_addr) == 1 else { return }
        address = target

        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        socketFD = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.receive() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        reader = source

        subscribe(active: true)
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    /// Listens on X-Plane's standard BECN multicast group 239.255.1.1:49707.
    private func startBeaconListener() {
        guard beaconFD < 0 else { return }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(49707).bigEndian
        addr.sin_addr.s_addr = INADDR_ANY.bigEndian
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            close(fd)
            return
        }

        var mreq = ip_mreq()
        inet_pton(AF_INET, "239.255.1.1", &mreq.imr_multiaddr)
        mreq.imr_interface.s_addr = INADDR_ANY.bigEndian
        setsockopt(fd, IPPROTO_IP, IP_ADD_MEMBERSHIP, &mreq, socklen_t(MemoryLayout<ip_mreq>.size))

        beaconFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.receiveBeacon() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        beaconReader = source
    }

    private func receiveBeacon() {
        var buffer = [UInt8](repeating: 0, count: 256)
        var sender = sockaddr_in()
        var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        while beaconFD >= 0 {
            let count = withUnsafeMutablePointer(to: &sender) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(beaconFD, &buffer, buffer.count, 0, $0, &senderLen)
                }
            }
            if count <= 0 { break }
            guard count >= 5, buffer.starts(with: Array("BECN".utf8)) else { continue }
            var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var sinAddr = sender.sin_addr
            if inet_ntop(AF_INET, &sinAddr, &ipBuf, socklen_t(INET_ADDRSTRLEN)) != nil {
                let ip = String(cString: ipBuf)
                if discoveredHost != ip { discoveredHost = ip }
                if currentHost.isEmpty && socketFD < 0 && !isBench {
                    connectSocket(to: ip)
                }
            }
        }
    }

    /// Cirrus SR22 G1 bench state (IO-550-N 6-cyl, 81 gal usable, 28V, parked at KUZA).
    private func startBench() {
        isBench = true
        isLive = true
        values = [
            .latitude: 34.9878, .longitude: -81.0572, .elevation: 203.0, .altitude: 666, .altitudeHoldFt: 3000,
            .radioAltitude: 0, .turnRate: 0,
            .trueHeading: 12, .magHeading: 20, .heading: 20, .course: 20, .headingBug: 20,
            .airspeed: 0, .trueAirspeed: 0, .groundSpeed: 0, .verticalSpeed: 0, .slip: 0,
            .baro: 29.92, .airTemp: 15, .windFrom: 220, .windSpeed: 8,
            .selectedAltitude: 3000, .selectedVerticalSpeed: 0, .selectedAirspeed: 101,
            .vso: 59, .vs1: 70, .vfe: 119, .vno: 178, .vne: 204,
            .com1Active: 123050, .com1Standby: 120125, .nav1Active: 11090, .nav1Standby: 11180,
            .com2Active: 121500, .com2Standby: 118125, .nav2Active: 11080, .nav2Standby: 11330,
            .squawk: 1200, .transponderMode: 1, .source: 2,
            // SR22 G1: 81 gal usable (40.5 gal/side * 2.72 kg/gal = 110.16 kg/side)
            .fuelLeft: 110.16, .fuelRight: 110.16, .volts: 28.0, .amps1: 22, .amps2: 6, .batteryAmps: 0,
            .rpm: 1000, .manifold: 14.2, .fuelFlow: 0.0022, .oilTemp: 82, .oilPressure: 55,
            .cht1: 168, .cht2: 171, .cht3: 174, .cht4: 172, .cht5: 176, .cht6: 169,
            .egt1: 680, .egt2: 695, .egt3: 705, .egt4: 690, .egt5: 710, .egt6: 685,
            .power: 45000, .maxPower: 231167, .hobbs: 1422 * 3600,
            .micSelect: 6, .listenCom1: 1, .autopilot: 0, .director: 0,
        ]
        traffic = [
            1: Target(lat: 35.035, lon: -81.0572, elevation: 355, verticalSpeed: -400, track: 185),
            2: Target(lat: 34.985, lon: -80.985, elevation: 900, verticalSpeed: 650, track: 310),
        ]
        syncPanelTelemetry(force: true)
        if UserDefaults.standard.bool(forKey: "benchFly") {
            setBenchFlying(true)
        }
    }

    /// Toggles interactive 20 Hz kinematic flight in Bench Mode (for offline IFR / SVT / VNAV practice).
    func setBenchFlying(_ fly: Bool) {
        guard isBench else { return }
        UserDefaults.standard.set(fly, forKey: "benchFly")
        benchTimer?.invalidate()
        benchTimer = nil
        isBenchFlying = fly
        if fly {
            // Initialize airborne cruise near KUZA if currently parked on the ground.
            if (values[.airspeed] ?? 0) < 60 {
                let alt = max(values[.selectedAltitude] ?? 3000, 3000)
                values[.altitude] = alt
                values[.elevation] = alt * 0.3048
                values[.radioAltitude] = max(0, alt - 666)
                values[.altitudeHoldFt] = alt
                values[.airspeed] = 140
                values[.trueAirspeed] = 147
                values[.groundSpeed] = 145
                values[.rpm] = 2500
                values[.manifold] = 23.5
                values[.fuelFlow] = 0.0112 // ~14.8 GPH
                values[.autopilot] = 1
                values[.director] = 2
                values[.headingMode] = 2
                values[.altitudeMode] = 2
                values[.rollMode] = 0
                values[.pitchMode] = 0
            }
            benchTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.stepBenchFlight(dt: 0.05) }
            }
        } else {
            values[.airspeed] = 0
            values[.trueAirspeed] = 0
            values[.groundSpeed] = 0
            values[.verticalSpeed] = 0
            values[.pitch] = 0
            values[.roll] = 0
            values[.turnRate] = 0
            values[.rpm] = 1000
            values[.manifold] = 14.2
            values[.fuelFlow] = 0.0022
        }
        syncPanelTelemetry(force: true)
    }

    private func stepBenchFlight(dt: Double) {
        guard isBench && isBenchFlying else { return }
        let magVar = 8.0 // KUZA ~8°W variation (true = mag - 8)
        var lat = values[.latitude] ?? 34.9878
        var lon = values[.longitude] ?? -81.0572
        var alt = values[.altitude] ?? 3000
        var hdg = values[.heading] ?? 20
        var ias = values[.airspeed] ?? 140
        var roll = values[.roll] ?? 0
        var pitch = values[.pitch] ?? 0
        var vs = values[.verticalSpeed] ?? 0

        // Lateral target heading
        let apOn = (values[.autopilot] ?? 0) >= 1
        let guidance = benchNavGuidance?()
        var targetBank = 0.0
        if apOn {
            if (values[.navMode] ?? 0) >= 2 || (values[.approachMode] ?? 0) >= 2,
               let navHdg = guidance?.desiredHeadingMag {
                let err = ((navHdg - hdg + 540).truncatingRemainder(dividingBy: 360)) - 180
                targetBank = max(-25, min(25, err * 1.4))
            } else if (values[.headingMode] ?? 0) >= 2 {
                let bug = values[.headingBug] ?? hdg
                let err = ((bug - hdg + 540).truncatingRemainder(dividingBy: 360)) - 180
                targetBank = max(-25, min(25, err * 1.4))
            }
        }
        roll += (targetBank - roll) * min(1, dt * 3.5)
        let turnRateDegSec = tan(roll * .pi / 180) * 1091.0 / max(ias, 60)
        hdg = (hdg + turnRateDegSec * dt + 360).truncatingRemainder(dividingBy: 360)

        // Vertical mode: ALT capture, VS, IAS, TO/GA, or Glidepath
        let altSel = values[.selectedAltitude] ?? 3000
        var targetVS = 0.0
        var targetIAS = AircraftProfile.current.cruiseIAS
        if (values[.togaStatus] ?? 0) >= 1 {
            targetVS = 900
            targetIAS = 105
        } else if (values[.glideslopeMode] ?? 0) >= 2, let gpFpm = guidance?.glidepathFpm {
            targetVS = max(-1200, min(300, gpFpm))
            targetIAS = 95
        } else if (values[.vsMode] ?? 0) >= 2 {
            targetVS = values[.selectedVerticalSpeed] ?? 0
            if abs(altSel - alt) < 80 && (altSel - alt) * targetVS > 0 {
                values[.vsMode] = 0
                values[.altitudeMode] = 2
                values[.altitudeHoldFt] = altSel
                targetVS = 0
            }
        } else if (values[.speedMode] ?? 0) >= 2 {
            targetIAS = values[.selectedAirspeed] ?? 101
            targetVS = altSel > alt + 50 ? 700 : (altSel < alt - 50 ? -600 : 0)
            if abs(altSel - alt) < 80 {
                values[.speedMode] = 0
                values[.altitudeMode] = 2
                values[.altitudeHoldFt] = altSel
                targetVS = 0
            }
        } else if (values[.altitudeMode] ?? 0) >= 2 {
            let held = values[.altitudeHoldFt] ?? altSel
            targetVS = max(-500, min(500, (held - alt) * 2.5))
        }

        vs += (targetVS - vs) * min(1, dt * 2.5)
        ias += (targetIAS - ias) * min(1, dt * 0.8)
        alt = max(666, alt + (vs / 60.0) * dt)

        let targetPitch = max(-10, min(14, vs / 180.0))
        pitch += (targetPitch - pitch) * min(1, dt * 3.0)

        let tas = ias * (1.0 + alt * 0.00002)
        let trueHdg = (hdg - magVar + 360).truncatingRemainder(dividingBy: 360)
        let windFromTrue = ((values[.windFrom] ?? 220) - magVar + 360).truncatingRemainder(dividingBy: 360)
        let windSpd = values[.windSpeed] ?? 8
        let vx = tas * sin(trueHdg * .pi / 180) - windSpd * sin(windFromTrue * .pi / 180)
        let vy = tas * cos(trueHdg * .pi / 180) - windSpd * cos(windFromTrue * .pi / 180)
        let gs = hypot(vx, vy)
        let track = (atan2(vx, vy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)

        let distNm = (gs / 3600.0) * dt
        lat += (distNm * cos(track * .pi / 180)) / 60.0
        lon += (distNm * sin(track * .pi / 180)) / (60.0 * max(0.2, cos(lat * .pi / 180)))

        values[.latitude] = lat
        values[.longitude] = lon
        values[.altitude] = alt
        values[.elevation] = alt * 0.3048
        values[.radioAltitude] = max(0, alt - 666)
        values[.heading] = hdg
        values[.magHeading] = hdg
        values[.trueHeading] = trueHdg
        values[.groundTrack] = track
        values[.airspeed] = ias
        values[.trueAirspeed] = tas
        values[.groundSpeed] = gs
        values[.verticalSpeed] = vs
        values[.pitch] = pitch
        values[.roll] = roll
        values[.directorPitch] = targetPitch
        values[.directorRoll] = targetBank
        values[.turnRate] = turnRateDegSec
        // Gently burn fuel
        let burnKg = (values[.fuelFlow] ?? 0.011) * dt
        values[.fuelLeft] = max(0, (values[.fuelLeft] ?? 110) - burnKg * 0.5)
        values[.fuelRight] = max(0, (values[.fuelRight] ?? 110) - burnKg * 0.5)
        syncPanelTelemetry(force: false)
    }

    func stop() {
        benchTimer?.invalidate()
        benchTimer = nil
        isBenchFlying = false
        if isBench {
            isBench = false
            isLive = false
            values = [:]
            traffic = [:]
            syncPanelTelemetry(force: true)
        }
        beaconReader?.cancel()
        beaconReader = nil
        beaconFD = -1
        guard socketFD >= 0 else { return }
        subscribe(active: false)
        timer?.invalidate()
        timer = nil
        reader?.cancel()
        reader = nil
        socketFD = -1
        isLive = false
        values = [:]
        traffic = [:]
        heard = [:]
        lastPacket = .distantPast
        syncPanelTelemetry(force: true)
    }

    private func tick() {
        let now = Date()
        let liveNow = now.timeIntervalSince(lastPacket) < 1
        if liveNow != isLive { isLive = liveNow }
        let present = heard.filter { $0.value.isThere }
        if present != traffic { traffic = present }
        if let until = identUntil, now > until { identUntil = nil }
        syncPanelTelemetry(force: false)
        if !isLive && now.timeIntervalSince(lastSubscribe) > 2 {
            subscribe(active: true)
        }
    }

    /// Changes a value in X-Plane, and shows it at once without waiting for the echo.
    func set(_ ref: DataRef, to value: Double) {
        guard isLive else { return }
        values[ref] = value
        syncPanelTelemetry(force: true)
        send(RREF.write(ref, value: value))
    }

    /// Writes a value that is not one of the subscribed ones.
    func write(_ path: String, _ value: Double) {
        guard socketFD >= 0 else { return }
        send(RREF.write(path: path, value: value))
    }

    func press(_ command: XCommand) {
        guard isLive else { return }
        if command == .ident { identUntil = Date().addingTimeInterval(18) }
        if command == .goAround { onGoAround?() }
        if command == .apDisconnect {
            if (values[.autopilot] ?? 0) < 1 && apDisconnected != nil {
                // Second press of red AP DISC silences the disconnect alert, as on GFC 500.
                apDisconnected = nil
            }
        }
        if isBench {
            handleBenchCommand(command)
            syncPanelTelemetry(force: true)
            return
        }
        if command == .autopilot { apDisconnected = nil }
        syncPanelTelemetry(force: true)
        send(command.packet)
    }

    private func handleBenchCommand(_ command: XCommand) {
        func clearLateral() {
            for r: DataRef in [.rollMode, .headingMode, .navMode, .gpsMode, .approachMode, .backCourseMode, .togaStatus] {
                values[r] = 0
            }
        }
        func clearVertical() {
            for r: DataRef in [.pitchMode, .altitudeMode, .vsMode, .speedMode, .glideslopeMode, .togaStatus] {
                values[r] = 0
            }
        }
        switch command {
        case .swapCom1: exchange(.com1Active, .com1Standby)
        case .swapNav1: exchange(.nav1Active, .nav1Standby)
        case .swapCom2: exchange(.com2Active, .com2Standby)
        case .swapNav2: exchange(.nav2Active, .nav2Standby)
        case .autopilot:
            let engaged = (values[.autopilot] ?? 0) >= 1
            noteAutopilot(engaged ? 0 : 1)
            values[.autopilot] = engaged ? 0 : 1
            if !engaged {
                values[.director] = 2
                if (values[.rollMode] ?? 0) == 0 && (values[.headingMode] ?? 0) == 0 && (values[.navMode] ?? 0) == 0 {
                    values[.rollMode] = 2
                }
                if (values[.pitchMode] ?? 0) == 0 && (values[.altitudeMode] ?? 0) == 0 && (values[.vsMode] ?? 0) == 0 && (values[.speedMode] ?? 0) == 0 {
                    values[.pitchMode] = 2
                }
            }
        case .apDisconnect:
            if (values[.autopilot] ?? 0) >= 1 {
                noteAutopilot(0)
                values[.autopilot] = 0
            } else {
                apDisconnected = nil
            }
        case .flightDirector:
            if (values[.autopilot] ?? 0) < 1 {
                let on = (values[.director] ?? 0) >= 1
                values[.director] = on ? 0 : 1
                if !on {
                    values[.rollMode] = 2
                    values[.pitchMode] = 2
                } else {
                    clearLateral()
                    clearVertical()
                }
            }
        case .yawDamper:
            values[.yawDamper] = (values[.yawDamper] ?? 0) >= 1 ? 0 : 1
        case .level:
            clearLateral()
            values[.rollMode] = 2
            values[.director] = 2
        case .heading:
            let was = (values[.headingMode] ?? 0) == 2
            clearLateral()
            values[was ? .rollMode : .headingMode] = 2
            values[.director] = max(values[.director] ?? 0, 1)
        case .nav:
            let was = (values[.navMode] ?? 0) >= 1
            clearLateral()
            if was { values[.rollMode] = 2 } else { values[.navMode] = 2 }
            values[.director] = max(values[.director] ?? 0, 1)
        case .approach:
            let was = (values[.approachMode] ?? 0) >= 1
            clearLateral()
            if was {
                values[.rollMode] = 2
                values[.glideslopeMode] = 0
            } else {
                values[.approachMode] = 1
                values[.glideslopeMode] = 1
            }
            values[.director] = max(values[.director] ?? 0, 1)
        case .backCourse:
            let was = (values[.backCourseMode] ?? 0) >= 1
            clearLateral()
            values[was ? .rollMode : .backCourseMode] = 2
            values[.director] = max(values[.director] ?? 0, 1)
        case .altitude:
            let was = (values[.altitudeMode] ?? 0) == 2
            clearVertical()
            if was {
                values[.pitchMode] = 2
            } else {
                values[.altitudeHoldFt] = ((values[.altitude] ?? 0) / 10).rounded() * 10
                values[.altitudeMode] = 2
            }
            values[.director] = max(values[.director] ?? 0, 1)
        case .verticalSpeed:
            let was = (values[.vsMode] ?? 0) == 2
            clearVertical()
            if was {
                values[.pitchMode] = 2
            } else {
                values[.selectedVerticalSpeed] = ((values[.verticalSpeed] ?? 0) / 100).rounded() * 100
                values[.vsMode] = 2
            }
            values[.director] = max(values[.director] ?? 0, 1)
        case .indicatedAirspeed:
            let was = (values[.speedMode] ?? 0) == 2
            clearVertical()
            if was {
                values[.pitchMode] = 2
            } else {
                values[.selectedAirspeed] = max((values[.airspeed] ?? 101).rounded(), 75)
                values[.speedMode] = 2
            }
            values[.director] = max(values[.director] ?? 0, 1)
        case .goAround:
            clearLateral()
            clearVertical()
            values[.togaStatus] = 2
            values[.director] = max(values[.director] ?? 0, 1)
        default: break
        }
    }

    /// Sounds and flags the autopilot coming off, however it was disconnected.
    private func noteAutopilot(_ new: Double) {
        if (values[.autopilot] ?? 0) >= 1 && new < 1 {
            apDisconnected = Date()
            CockpitAudio.shared.playAutopilotDisconnect()
        } else if new >= 1 {
            apDisconnected = nil
        }
    }

    private func exchange(_ one: DataRef, _ other: DataRef) {
        let first = values[one]
        values[one] = values[other]
        values[other] = first
    }

    private func subscribe(active: Bool) {
        lastSubscribe = Date()
        for ref in DataRef.allCases {
            send(RREF.request(ref, hertz: active ? ref.hertz : 0))
        }
        for (index, path) in Target.requests {
            send(RREF.request(path, index: index, hertz: active ? 2 : 0))
        }
    }

    private func send(_ packet: Data) {
        guard socketFD >= 0 else { return }
        var target = address
        packet.withUnsafeBytes { buffer in
            withUnsafePointer(to: &target) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    _ = sendto(socketFD, buffer.baseAddress, buffer.count, 0, $0,
                               socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    /// Discrete cockpit switches/radios that should push to MFD/GTN/Controls immediately.
    private static let immediatePanelRefs: Set<DataRef> = [
        .autopilot, .director, .yawDamper, .rollMode, .headingMode, .navMode, .gpsMode,
        .approachMode, .backCourseMode, .pitchMode, .altitudeMode, .vsMode, .speedMode,
        .glideslopeMode, .togaStatus, .source, .com1Active, .com1Standby, .nav1Active,
        .nav1Standby, .com2Active, .com2Standby, .nav2Active, .nav2Standby,
        .squawk, .transponderMode, .transponderIdent, .micSelect,
        .listenCom1, .listenCom2, .listenNav1, .listenNav2, .listenDME, .listenMarker
    ]

    private func syncPanelTelemetry(force: Bool) {
        let now = Date()
        guard force || now.timeIntervalSince(lastPanelSync) >= 0.20 else { return }
        lastPanelSync = now
        panelTelemetry.values = values
        if panelTelemetry.isLive != isLive { panelTelemetry.isLive = isLive }
        if panelTelemetry.traffic != traffic { panelTelemetry.traffic = traffic }
        if panelTelemetry.identUntil != identUntil { panelTelemetry.identUntil = identUntil }
    }

    private func receive() {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let nowRef = Date().timeIntervalSinceReferenceDate
        var batch: [DataRef: Double] = [:]
        var discreteChanged = false
        var gotPacket = false

        while socketFD >= 0 {
            let count = recv(socketFD, &buffer, buffer.count, 0)
            if count <= 0 { break }
            gotPacket = true
            let data = Data(buffer[0..<count])
            for (index, value) in RREF.pairs(data) {
                if index >= Target.base {
                    Target.store(value, index: index, in: &heard, now: nowRef)
                } else if let ref = DataRef(rawValue: index) {
                    if Self.immediatePanelRefs.contains(ref), values[ref] != value {
                        discreteChanged = true
                    }
                    batch[ref] = value
                }
            }
        }
        guard gotPacket else { return }
        lastPacket = Date()
        if !isLive { isLive = true }
        if !batch.isEmpty {
            if let autopilot = batch[.autopilot] { noteAutopilot(autopilot) }
            values.merge(batch) { _, new in new }
            syncPanelTelemetry(force: discreteChanged)
        }
    }
}
