import Foundation
import Darwin
import AudioToolbox

/// Snapshot of GFC 500 AFCS state driven by `XPlaneLink` for PFD FMA & ControlsView.
struct GFC500Status: Equatable, Codable {
    var lvlActive = false
    var trackMode = false
    var apDisconnected: Date? = nil
    var apAbnormalDisconnect = false
    var ydDisconnected: Date? = nil
    var ydAbnormalDisconnect = false
    var pftActive = false
    var espEnabled = true
    var espActiveRoll = 0      // -1 left active (30°), +1 right active (30°), 0 nominal (±45°)
    var espActiveReason: String? = nil
    var minSpdActive = false
    var maxSpdActive = false
    var abnormalLatRevertAt: Date? = nil
    var abnormalVertRevertAt: Date? = nil
}

/// Low-rate telemetry snapshot (5 Hz + immediate on user/discrete actions) so MFD, GTN,
/// and Controls panels avoid re-evaluating their entire SwiftUI trees on every 30 Hz attitude packet.
@MainActor
final class PanelTelemetry: ObservableObject {
    @Published var values: [DataRef: Double] = [:]
    @Published var isLive = false
    @Published var traffic: [Int: Target] = [:]
    @Published var identUntil: Date?
    @Published var gfcStatus = GFC500Status()
}

/// Discrete low-frequency session flags for root chrome so top bars and layout menus
/// never re-evaluate on 20–30 Hz flight telemetry updates.
@MainActor
final class CockpitSessionState: ObservableObject {
    @Published var isBench = false
    @Published var isLive = false
    @Published var discoveredHost: String?
    @Published var connectedEndpoint: String = ""
    @Published var lastCommandSent: String = ""
    @Published var lastSendError: String?
    @Published var commandsSent: Int = 0
}

/// Talks to X-Plane over an unconnected UDP socket, so replies are accepted
/// whatever source port X-Plane sends them from. Also listens for X-Plane's
/// BECN multicast beacon so the host IP can be discovered automatically.
@MainActor
final class XPlaneLink: ObservableObject {
    let session = CockpitSessionState()
    @Published private(set) var values: [DataRef: Double] = [:]
    @Published private(set) var isLive = false {
        didSet { if session.isLive != isLive { session.isLive = isLive } }
    }
    /// Other aircraft, by X-Plane's TCAS slot.
    @Published private(set) var traffic: [Int: Target] = [:]
    /// Throttled snapshot for MFD/GTN/Controls panels (5 Hz + instant on button/knob actions).
    let panelTelemetry = PanelTelemetry()
    private var lastPanelSync = Date.distantPast
    private var heard: [Int: Target] = [:]
    /// When the autopilot last disconnected; cleared by the next AP press or second AP DISC.
    @Published var apDisconnected: Date?
    @Published var apAbnormalDisconnect = false
    @Published var ydDisconnected: Date?
    @Published var ydAbnormalDisconnect = false
    /// Active GFC 500 LVL (Wings Level + Zero VS) & TRK (Ground Track) states.
    @Published var lvlActive = false
    @Published var trackMode = false
    /// GFC 500 Preflight Test (PFT) countdown on startup (AFMS §4 p. 4-2, §7 p. 7-7).
    @Published var pftUntil: Date?
    /// GFC 500 Electronic Stability & Protection (ESP) — defaults Enabled on power cycle (AFMS §4 p. 4-12).
    @Published var espEnabled = true
    @Published var espInterrupted = false
    @Published private(set) var espActiveRoll = 0
    @Published private(set) var espActiveReason: String?
    private var espEngagedSince: Date?
    /// GFC 500 USP (MINSPD: 77/82 kt) & OSP (MAXSPD: Vne-10 / 186 kt) latched hysteresis states.
    @Published private(set) var minSpdActive = false
    @Published private(set) var maxSpdActive = false
    /// Abnormal mode reversion timestamps (10s amber FMA flash per AFMS §4 p. 4-2).
    @Published var abnormalLatRevertAt: Date?
    @Published var abnormalVertRevertAt: Date?
    /// Altitude captured when ALT mode was engaged (pitch wheel nudges clamp to ±200 ft of this).
    var altHoldBaseFt: Double?
    /// Active transponder IDENT window (18 seconds).
    @Published var identUntil: Date?

    var gfcStatus: GFC500Status {
        GFC500Status(
            lvlActive: lvlActive,
            trackMode: trackMode,
            apDisconnected: apDisconnected,
            apAbnormalDisconnect: apAbnormalDisconnect,
            ydDisconnected: ydDisconnected,
            ydAbnormalDisconnect: ydAbnormalDisconnect,
            pftActive: pftUntil.map { Date() < $0 } ?? false,
            espEnabled: espEnabled,
            espActiveRoll: espActiveRoll,
            espActiveReason: espActiveReason,
            minSpdActive: minSpdActive,
            maxSpdActive: maxSpdActive,
            abnormalLatRevertAt: abnormalLatRevertAt,
            abnormalVertRevertAt: abnormalVertRevertAt
        )
    }
    /// No X-Plane: made-up SR22 G1 values parked at KUZA, to practice controls offline.
    @Published private(set) var isBench = false {
        didSet { if session.isBench != isBench { session.isBench = isBench } }
    }
    /// When true in Bench Mode, runs a 20 Hz kinematic flight model responding to GFC 500 & GTN.
    @Published private(set) var isBenchFlying = false
    /// Auto-discovered X-Plane host IP from the BECN multicast beacon.
    @Published private(set) var discoveredHost: String? {
        didSet { if session.discoveredHost != discoveredHost { session.discoveredHost = discoveredHost } }
    }

    /// Optional callback fired whenever TO/GA is pressed so Navigator can activate missed approach.
    var onGoAround: (() -> Void)?
    /// Optional callback fired when pitch wheel is moved so VNAV can hand off to VS cleanly.
    var onPitchWheel: (() -> Void)?
    /// Optional callback supplying lateral steering bank/heading & glidepath target for Bench Auto-Fly.
    var benchNavGuidance: (() -> (desiredHeadingMag: Double?, glidepathFpm: Double?))?
    /// Optional callback fired when Offline / Bench Mode starts or stops so FlightSimulator can take over.
    var onBenchStateChange: ((Bool) -> Void)?
    /// Companion relay mode: when true, telemetry comes from Mac Master via PanelSync
    /// and all button presses / dataref writes are relayed to Mac Master instead of opening a local X-Plane UDP socket.
    var isCompanionRelayed = false
    var onCompanionSet: ((DataRef, Double) -> Void)?
    var onCompanionPress: ((XCommand) -> Void)?
    var onCompanionLevel: (() -> Void)?
    var onCompanionNudge: ((Double) -> Void)?
    var onCompanionToggleTrack: (() -> Void)?
    var onCompanionToggleESP: (() -> Void)?

    private var socketFD: Int32 = -1
    private var reader: DispatchSourceRead?
    private var beaconFD: Int32 = -1
    private var beaconReader: DispatchSourceRead?
    private var timer: Timer?
    private var benchTimer: Timer?
    private var address = sockaddr_in()
    private var currentHost = ""
    /// What the pilot typed in Settings, with any port.
    private var requestedHost = ""
    private var currentPort: UInt16 = 49000
    private var discoveredPort: UInt16 = 49000
    private var lastPacket = Date.distantPast
    private var lastSubscribe = Date.distantPast

    /// `host` is the X-Plane computer's IPv4 address, such as 192.168.1.20 (optionally with :port).
    /// If empty, starts listening for X-Plane's BECN beacon and connects automatically.
    func start(host: String) {
        stop()
        if isCompanionRelayed {
            session.connectedEndpoint = "Waiting for Mac Master…"
            return
        }
        if UserDefaults.standard.bool(forKey: "bench") { return startBench() }

        startBeaconListener()
        let trimmed = host.trimmingCharacters(in: .whitespaces)
        requestedHost = trimmed
        let (parsedHost, parsedPort) = Self.parseHostPort(trimmed)
        currentHost = parsedHost
        let chosen = parsedHost.isEmpty ? (discoveredHost ?? "") : parsedHost
        let port = parsedPort ?? (parsedHost.isEmpty ? discoveredPort : 49000)
        connectSocket(to: chosen, port: port)
    }

    /// Called whenever the app comes to the front. Control Center, a permission dialog or switching
    /// windows all do that, so a link that is already up for the same settings is left running.
    func resume(host: String) {
        guard !isRunning(host: host) else { return }
        start(host: host)
    }

    private func isRunning(host: String) -> Bool {
        if isCompanionRelayed { return !isBench && socketFD < 0 && beaconFD < 0 }
        let wantsBench = UserDefaults.standard.bool(forKey: "bench")
        if wantsBench || isBench { return wantsBench && isBench }
        guard requestedHost == host.trimmingCharacters(in: .whitespaces) else { return false }
        // Without an address yet, waiting for the beacon is all there is to do.
        return socketFD >= 0 || (beaconFD >= 0 && currentHost.isEmpty && discoveredHost == nil)
    }

    /// Whether an address is the X-Plane computer: this device, the host in Settings or the one discovered.
    func isXPlaneHost(_ ip: String) -> Bool {
        ip.hasPrefix("127.") || ip == currentHost || ip == discoveredHost
    }

    nonisolated static func parseHostPort(_ raw: String) -> (host: String, port: UInt16?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", nil) }
        if let colon = trimmed.lastIndex(of: ":"),
           let port = UInt16(trimmed[trimmed.index(after: colon)...]), port > 0 {
            return (String(trimmed[..<colon]), port)
        }
        return (trimmed, nil)
    }

    private func connectSocket(to ip: String, port: UInt16 = 49000) {
        guard !ip.isEmpty else { return }
        var target = sockaddr_in()
        target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        target.sin_family = sa_family_t(AF_INET)
        target.sin_port = in_port_t(port).bigEndian
        guard inet_pton(AF_INET, ip, &target.sin_addr) == 1 else { return }
        address = target
        currentPort = port
        session.connectedEndpoint = "\(ip):\(port)"
        session.lastSendError = nil

        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else {
            session.lastSendError = "socket() failed: \(String(cString: strerror(errno)))"
            return
        }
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
                let port = BECN.parse(Data(buffer[0..<count]))?.port ?? 49000
                discoveredPort = port
                if discoveredHost != ip { discoveredHost = ip }
                if currentHost.isEmpty && socketFD < 0 && !isBench && !isCompanionRelayed {
                    connectSocket(to: ip, port: port)
                }
            }
        }
    }

    /// Cirrus SR22 G1 offline trainer state (hands off to FlightSimulator when attached).
    private func startBench() {
        isBench = true
        isLive = true
        pftUntil = Date().addingTimeInterval(3.0)
        espEnabled = true
        if let onBenchStateChange {
            onBenchStateChange(true)
            return
        }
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
            .power: 45000, .maxPower: 231167, .hobbs: 1422.0 * 3600.0,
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

    // MARK: - Offline Simulator Bridge (used by FlightSimulator & Navigator loopback)

    func seedOfflineValues(_ initial: [DataRef: Double]) {
        guard isBench else { return }
        values = initial
        syncPanelTelemetry(force: true)
    }

    func setOfflineValue(_ ref: DataRef, _ value: Double) {
        guard isBench else { return }
        values[ref] = value
    }

    func setOfflineTraffic(_ targets: [Int: Target]) {
        guard isBench else { return }
        if traffic != targets { traffic = targets }
    }

    func evaluateOfflineProtections() {
        guard isBench else { return }
        let now = Date()
        if let until = identUntil, now > until { identUntil = nil }
        evaluateGFC500Protections(now: now)
    }

    func syncOfflineThrottled() {
        guard isBench else { return }
        syncPanelTelemetry(force: false)
    }

    func syncOfflineNow() {
        guard isBench else { return }
        syncPanelTelemetry(force: true)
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

        // Lateral target heading (supports LVL, TRK with WCA, NAV/APR, and HDG)
        let apOn = (values[.autopilot] ?? 0) >= 1
        let guidance = benchNavGuidance?()
        var targetBank = 0.0
        if apOn {
            if lvlActive || (values[.togaStatus] ?? 0) >= 1 {
                targetBank = 0.0
            } else if trackMode {
                let bug = values[.headingBug] ?? hdg
                let curTrk = values[.groundTrack] ?? hdg
                let err = ((bug - curTrk + 540).truncatingRemainder(dividingBy: 360)) - 180
                targetBank = max(-30, min(30, err * 1.4))
            } else if (values[.navMode] ?? 0) >= 2 || (values[.approachMode] ?? 0) >= 2,
                      let navHdg = guidance?.desiredHeadingMag {
                let err = ((navHdg - hdg + 540).truncatingRemainder(dividingBy: 360)) - 180
                targetBank = max(-30, min(30, err * 1.4))
            } else if (values[.headingMode] ?? 0) >= 2 {
                let bug = values[.headingBug] ?? hdg
                let err = ((bug - hdg + 540).truncatingRemainder(dividingBy: 360)) - 180
                targetBank = max(-30, min(30, err * 1.4))
            }
        }
        roll += (targetBank - roll) * min(1, dt * 3.5)
        let turnRateDegSec = tan(roll * .pi / 180) * 1091.0 / max(ias, 60)
        hdg = (hdg + turnRateDegSec * dt + 360).truncatingRemainder(dividingBy: 360)

        // Vertical mode: LVL (zero VS), GA (+7° pitch), GP, VS, IAS, ALT
        let altSel = values[.selectedAltitude] ?? 3000
        var targetVS = 0.0
        var targetIAS = AircraftProfile.current.cruiseIAS
        var overridePitch: Double? = nil
        if lvlActive {
            targetVS = 0.0
        } else if (values[.togaStatus] ?? 0) >= 1 {
            // AFMS §7 p. 7-5: Go-Around commands +7° nose-up pitch, wings level.
            overridePitch = 7.0
            targetVS = 850
            targetIAS = 101
        } else if (values[.glideslopeMode] ?? 0) >= 2, let gpFpm = guidance?.glidepathFpm {
            targetVS = max(-1200, min(300, gpFpm))
            targetIAS = 95
        } else if (values[.vsMode] ?? 0) >= 2 {
            targetVS = values[.selectedVerticalSpeed] ?? 0
            if abs(altSel - alt) < 80 && (altSel - alt) * targetVS > 0 {
                values[.vsMode] = 0
                values[.altitudeMode] = 2
                values[.altitudeHoldFt] = altSel
                altHoldBaseFt = altSel
                targetVS = 0
            }
        } else if (values[.speedMode] ?? 0) >= 2 {
            targetIAS = values[.selectedAirspeed] ?? 101
            targetVS = altSel > alt + 50 ? 700 : (altSel < alt - 50 ? -600 : 0)
            if abs(altSel - alt) < 80 {
                values[.speedMode] = 0
                values[.altitudeMode] = 2
                values[.altitudeHoldFt] = altSel
                altHoldBaseFt = altSel
                targetVS = 0
            }
        } else if (values[.altitudeMode] ?? 0) >= 2 {
            let held = values[.altitudeHoldFt] ?? altSel
            targetVS = max(-500, min(500, (held - alt) * 2.5))
        }

        vs += (targetVS - vs) * min(1, dt * 2.5)
        ias += (targetIAS - ias) * min(1, dt * 0.8)
        alt = max(666, alt + (vs / 60.0) * dt)

        let targetPitch = overridePitch ?? max(-15, min(20, vs / 180.0))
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
        evaluateGFC500Protections(now: Date())
        syncPanelTelemetry(force: false)
    }

    func stop() {
        benchTimer?.invalidate()
        benchTimer = nil
        isBenchFlying = false
        if isBench {
            onBenchStateChange?(false)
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
        if isLive { evaluateGFC500Protections(now: now) }
        syncPanelTelemetry(force: false)
        if !isLive && now.timeIntervalSince(lastSubscribe) > 2 {
            subscribe(active: true)
        }
    }

    // MARK: - Companion Sync Receiver (fed by PanelSync when role == .companion)

    func applyCompanionTelemetry(values newValues: [DataRef: Double], isLive live: Bool,
                                 traffic newTraffic: [Int: Target], gfc: GFC500Status,
                                 endpoint: String) {
        guard isCompanionRelayed else { return }
        values = newValues
        if isLive != live { isLive = live }
        if traffic != newTraffic { traffic = newTraffic }
        lvlActive = gfc.lvlActive
        trackMode = gfc.trackMode
        apDisconnected = gfc.apDisconnected
        apAbnormalDisconnect = gfc.apAbnormalDisconnect
        ydDisconnected = gfc.ydDisconnected
        ydAbnormalDisconnect = gfc.ydAbnormalDisconnect
        espEnabled = gfc.espEnabled
        espActiveRoll = gfc.espActiveRoll
        espActiveReason = gfc.espActiveReason
        minSpdActive = gfc.minSpdActive
        maxSpdActive = gfc.maxSpdActive
        abnormalLatRevertAt = gfc.abnormalLatRevertAt
        abnormalVertRevertAt = gfc.abnormalVertRevertAt
        if session.connectedEndpoint != endpoint { session.connectedEndpoint = endpoint }
        syncPanelTelemetry(force: true)
    }

    func clearCompanionTelemetry() {
        guard isCompanionRelayed else { return }
        isLive = false
        values = [:]
        traffic = [:]
        session.connectedEndpoint = "Searching for Mac Master…"
        syncPanelTelemetry(force: true)
    }

    /// Changes a value in X-Plane, and shows it at once without waiting for the echo.
    func set(_ ref: DataRef, to value: Double) {
        guard isLive else { return }
        values[ref] = value
        syncPanelTelemetry(force: true)
        if isCompanionRelayed {
            onCompanionSet?(ref, value)
            session.lastCommandSent = "DREF \(ref.path) = \(String(format: "%.2f", value))"
            session.commandsSent += 1
            return
        }
        send(RREF.write(ref, value: value))
    }

    /// Writes a value that is not one of the subscribed ones.
    func write(_ path: String, _ value: Double) {
        guard socketFD >= 0, !isCompanionRelayed else { return }
        send(RREF.write(path: path, value: value))
    }

    func press(_ command: XCommand) {
        guard isLive else { return }
        if isCompanionRelayed {
            if command == .ident { identUntil = Date().addingTimeInterval(18) }
            onCompanionPress?(command)
            session.lastCommandSent = "RELAY \(command.rawValue)"
            session.commandsSent += 1
            return
        }
        if command == .ident { identUntil = Date().addingTimeInterval(18) }
        if command == .goAround {
            lvlActive = false
            trackMode = false
            onGoAround?()
        }
        if [.heading, .nav, .approach, .backCourse].contains(command) {
            lvlActive = false
            trackMode = false
        }
        if [.altitude, .verticalSpeed, .indicatedAirspeed].contains(command) {
            lvlActive = false
        }
        // AFMS §4 (p. 4-10) & §7 (p. 7-6): NAV key automatically arms BC if tuned to LOC within 75° of back course!
        var effectiveCommand = command
        if command == .nav {
            let src = Int(values[.source] ?? 2)
            if src == 0 || src == 1 {
                let freqRef: DataRef = src == 1 ? .nav2Active : .nav1Active
                let khz = values[freqRef] ?? 0
                let isLoc = khz >= 10800 && khz < 11200 && (Int(khz.rounded()) / 10) % 2 == 1
                if isLoc, let hdg = values[.heading], let crs = values[.course] {
                    let bcCourse = normalized(crs + 180)
                    let diff = abs(normalized(hdg - bcCourse + 180) - 180)
                    if diff <= 75.0 { effectiveCommand = .backCourse }
                }
            }
        }
        if effectiveCommand == .apDisconnect {
            lvlActive = false
            trackMode = false
            if (values[.autopilot] ?? 0) < 1 && (values[.yawDamper] ?? 0) < 1
                && (apDisconnected != nil || ydDisconnected != nil) {
                // Second press of red AP DISC silences & clears disconnect alerts (AFMS §3 p. 3-3).
                apDisconnected = nil
                apAbnormalDisconnect = false
                ydDisconnected = nil
                ydAbnormalDisconnect = false
            } else {
                // AFMS §4 (p. 4-2): Yoke AP DISC disconnects BOTH AP and Yaw Damper!
                if (values[.yawDamper] ?? 0) >= 1 {
                    ydDisconnected = Date()
                    ydAbnormalDisconnect = false
                    if !isBench { sendCommand(.yawDamper) }
                }
            }
        }
        if effectiveCommand == .yawDamper {
            if (values[.yawDamper] ?? 0) >= 1 {
                ydDisconnected = Date()
                ydAbnormalDisconnect = false
            } else {
                ydDisconnected = nil
                ydAbnormalDisconnect = false
            }
        }
        if effectiveCommand == .altitude, !isOn(.altitudeMode, 2), let alt = values[.altitude] {
            altHoldBaseFt = (alt / 10).rounded() * 10
        }
        if isBench {
            handleBenchCommand(effectiveCommand)
            syncPanelTelemetry(force: true)
            return
        }
        if effectiveCommand == .autopilot {
            let engaging = (values[.autopilot] ?? 0) < 1
            apDisconnected = nil
            apAbnormalDisconnect = false
            if engaging {
                // On X-Plane 12 G1000 / GFC 700 (e.g. SR22), ensure Flight Director is active before engaging servos.
                if (values[.director] ?? 0) < 1 {
                    sendCommand(.flightDirectorOn)
                }
                sendCommand(.servosOn)
                // AFMS §4 (p. 4-2): Engaging AP automatically engages Yaw Damper; pressing AP key off leaves YD on.
                if (values[.yawDamper] ?? 0) < 1 {
                    sendCommand(.yawDamper)
                    ydDisconnected = nil
                }
            } else {
                lvlActive = false
                sendCommand(.servosOff)
            }
            syncPanelTelemetry(force: true)
            return
        }
        syncPanelTelemetry(force: true)
        sendCommand(effectiveCommand)
    }

    private func sendCommand(_ command: XCommand) {
        session.lastCommandSent = command.rawValue
        session.commandsSent += 1
        send(command.packet)
    }

    /// Toggles GMC 507 Track Mode (TRK): tracks the selected bug as magnetic ground track (AFMS §4 p. 4-5).
    func toggleTrackMode() {
        guard isLive else { return }
        if isCompanionRelayed {
            onCompanionToggleTrack?()
            return
        }
        lvlActive = false
        if trackMode {
            trackMode = false
            if isBench {
                values[.headingMode] = 0
                values[.rollMode] = 2
            } else {
                sendCommand(.level)
            }
        } else {
            trackMode = true
            if let trk = values[.groundTrack], (values[.groundSpeed] ?? 0) > 15 {
                set(.headingBug, to: trk.rounded())
            }
            if isBench {
                for r: DataRef in [.rollMode, .headingMode, .navMode, .gpsMode, .approachMode, .backCourseMode, .togaStatus] {
                    values[r] = 0
                }
                values[.headingMode] = 2
                values[.director] = max(values[.director] ?? 0, 1)
            } else {
                sendCommand(.heading)
            }
        }
        syncPanelTelemetry(force: true)
    }

    /// Disables ESP via 5-second airborne AP DISC hold or PFD/GI 275 menu (AFMS §4 p. 4-12).
    func toggleESP() {
        if isCompanionRelayed {
            onCompanionToggleESP?()
            return
        }
        espEnabled.toggle()
        if !espEnabled {
            espActiveRoll = 0
            espActiveReason = nil
            espEngagedSince = nil
        }
        syncPanelTelemetry(force: true)
    }

    // MARK: - GFC 500 AFMS Protections (ESP, USP/OSP, Engagement Envelope)

    /// Pure SR22 GFC 500 ESP envelope evaluator (AFMS §7 p. 7-2–7-3).
    nonisolated static func evaluateESP(pitch: Double, roll: Double, ias: Double, agl: Double,
                                        prevRollSide: Int) -> (active: Bool, rollSide: Int, reason: String?) {
        // Must be within engagement envelope (±50° pitch, ±75° roll)
        guard abs(pitch) <= 50, abs(roll) <= 75 else { return (false, 0, nil) }
        // Roll ESP: engages at ±45°, disengages when back inside ±30° on the crossed side (Fig. 7-1 & 7-2).
        var rollSide = 0
        if roll > 45 || (prevRollSide == 1 && roll > 30) {
            rollSide = 1
        } else if roll < -45 || (prevRollSide == -1 && roll < -30) {
            rollSide = -1
        }
        if rollSide != 0 { return (true, rollSide, "ROLL") }
        if pitch > 23 || pitch < -15 { return (true, 0, "PITCH") }
        if ias > 201 { return (true, 0, "HIGH SPD") }
        if agl > 200 && ias > 35 && ias < 72 { return (true, 0, "LOW SPD") }
        return (false, 0, nil)
    }

    /// Pure SR22 GFC 500 Underspeed / Overspeed Protection hysteresis (AFMS §7 p. 7-1–7-2):
    /// MINSPD: activates <= 77 KIAS, clears > 82 KIAS.
    /// MAXSPD: activates >= Vne - 10 KIAS, clears < 186 KIAS (or Vne - 18).
    nonisolated static func evaluateSpeedProtection(ias: Double, vne: Double, apOn: Bool,
                                                    prevMin: Bool, prevMax: Bool) -> (minSpd: Bool, maxSpd: Bool) {
        guard apOn, ias > 35 else { return (false, false) }
        let minActive = prevMin ? (ias <= 82.0) : (ias <= 77.0)
        let maxTrigger = max(140.0, vne - 10.0)
        let maxClear = min(186.0, maxTrigger - 8.0)
        let maxActive = prevMax ? (ias >= maxClear) : (ias >= maxTrigger)
        return (minActive, maxActive)
    }

    /// AFMS §7 (p. 7-4–7-5) Pitch Wheel Clamping Helpers.
    nonisolated static func clampVS(_ fpm: Double) -> Double {
        min(2000.0, max(-2000.0, (fpm / 100.0).rounded() * 100.0))
    }

    nonisolated static func clampIAS(_ kt: Double, vne: Double) -> Double {
        let upper = max(77.0, (vne - 10.0).rounded())
        return min(upper, max(77.0, kt.rounded()))
    }

    nonisolated static func clampAltHoldNudge(current: Double, base: Double, delta: Double) -> Double {
        let next = ((current + delta) / 10.0).rounded() * 10.0
        return min(base + 200.0, max(base - 200.0, next))
    }

    private func evaluateGFC500Protections(now: Date) {
        let apOn = (values[.autopilot] ?? 0) >= 1
        let pitch = values[.pitch] ?? 0
        let roll = values[.roll] ?? 0
        let ias = values[.airspeed] ?? 0
        let agl = values[.radioAltitude] ?? 0
        let vne = (values[.vne] ?? 0) > 80 ? (values[.vne] ?? 204) : 204.0

        // 1. Engagement Envelope auto-disconnect if AP engaged beyond ±50° pitch or ±75° roll (AFMS §7 p. 7-6)
        if apOn && (abs(pitch) > 50 || abs(roll) > 75) {
            lvlActive = false
            trackMode = false
            apDisconnected = now
            apAbnormalDisconnect = true
            CockpitAudio.shared.playAutopilotDisconnect()
            if isBench {
                values[.autopilot] = 0
                values[.yawDamper] = 0
                ydDisconnected = now
                ydAbnormalDisconnect = true
            } else {
                send(XCommand.apDisconnect.packet)
            }
            return
        }

        // 2. USP (MINSPD) / OSP (MAXSPD) with AFMS hysteresis & "AIRSPEED, AIRSPEED" voice alert!
        let spd = Self.evaluateSpeedProtection(ias: ias, vne: vne, apOn: apOn,
                                               prevMin: minSpdActive, prevMax: maxSpdActive)
        if (spd.minSpd && !minSpdActive) || (spd.maxSpd && !maxSpdActive) {
            CockpitAudio.shared.callAirspeedProtection()
        }
        minSpdActive = spd.minSpd
        maxSpdActive = spd.maxSpd

        // 3. Electronic Stability & Protection (ESP) when AP is OFF (AFMS §7 p. 7-2–7-3)
        if !apOn && espEnabled && !espInterrupted && (values[.failServo] ?? 0) < 6 {
            let res = Self.evaluateESP(pitch: pitch, roll: roll, ias: ias, agl: agl, prevRollSide: espActiveRoll)
            espActiveRoll = res.rollSide
            espActiveReason = res.reason
            if res.active {
                if espEngagedSince == nil { espEngagedSince = now }
                if let since = espEngagedSince, now.timeIntervalSince(since) >= 10.0 {
                    // AFMS §3 p. 3-5 & §7 p. 7-2: 10s in ESP auto-engages AP in LVL mode!
                    espEngagedSince = nil
                    espActiveRoll = 0
                    espActiveReason = nil
                    CockpitAudio.shared.callEngagingAutopilot()
                    levelFlight()
                }
            } else {
                espEngagedSince = nil
            }
        } else {
            espActiveRoll = 0
            espActiveReason = nil
            espEngagedSince = nil
        }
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
                // AFMS §4 (p. 4-2): Engaging AP automatically engages Yaw Damper!
                values[.yawDamper] = 1
                ydDisconnected = nil
                ydAbnormalDisconnect = false
                values[.director] = 2
                if (values[.rollMode] ?? 0) == 0 && (values[.headingMode] ?? 0) == 0 && (values[.navMode] ?? 0) == 0 {
                    values[.rollMode] = 2
                }
                if (values[.pitchMode] ?? 0) == 0 && (values[.altitudeMode] ?? 0) == 0 && (values[.vsMode] ?? 0) == 0 && (values[.speedMode] ?? 0) == 0 {
                    values[.pitchMode] = 2
                }
            } else {
                lvlActive = false
            }
        case .apDisconnect:
            if (values[.autopilot] ?? 0) >= 1 || (values[.yawDamper] ?? 0) >= 1 {
                if (values[.autopilot] ?? 0) >= 1 { noteAutopilot(0) }
                if (values[.yawDamper] ?? 0) >= 1 {
                    ydDisconnected = Date()
                    ydAbnormalDisconnect = false
                }
                values[.autopilot] = 0
                values[.yawDamper] = 0
                lvlActive = false
                trackMode = false
            } else {
                apDisconnected = nil
                apAbnormalDisconnect = false
                ydDisconnected = nil
                ydAbnormalDisconnect = false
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
            if was {
                clearLateral()
                values[.rollMode] = 2
            } else {
                let hasLat = (values[.hasLateral] ?? 0) >= 1
                let offCourse = abs(values[.lateralDots] ?? 0) > 1.3
                if hasLat && offCourse && (values[.headingMode] ?? 0) >= 2 {
                    // Keep HDG active while NAV is armed (white NAV on FMA) until intercept!
                    values[.navMode] = 1
                } else {
                    clearLateral()
                    values[.navMode] = 2
                }
            }
            values[.director] = max(values[.director] ?? 0, 1)
        case .approach:
            let was = (values[.approachMode] ?? 0) >= 1
            if was {
                clearLateral()
                values[.rollMode] = 2
                values[.glideslopeMode] = 0
            } else {
                let offCourse = abs(values[.lateralDots] ?? 0) > 1.3
                if offCourse && (values[.headingMode] ?? 0) >= 2 {
                    values[.approachMode] = 1
                } else {
                    clearLateral()
                    values[.approachMode] = 1
                }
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
                let curVS = ((values[.verticalSpeed] ?? 0) / 100).rounded() * 100
                let alt = values[.altitude] ?? 0
                let altSel = values[.selectedAltitude] ?? alt
                let smartVS: Double
                if abs(curVS) < 120 && abs(altSel - alt) > 150 {
                    smartVS = altSel > alt ? 500 : -500
                } else {
                    smartVS = curVS
                }
                values[.selectedVerticalSpeed] = smartVS
                values[.vsMode] = 2
                if abs(altSel - alt) > 100 {
                    values[.altitudeMode] = 1 // Arm ALTS immediately
                }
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
        let sent: Int = packet.withUnsafeBytes { buffer in
            withUnsafePointer(to: &target) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(socketFD, buffer.baseAddress, buffer.count, 0, $0,
                           socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        if sent < 0 {
            session.lastSendError = String(cString: strerror(errno))
        } else if session.lastSendError != nil {
            session.lastSendError = nil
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
        let curGfc = gfcStatus
        if panelTelemetry.gfcStatus != curGfc { panelTelemetry.gfcStatus = curGfc }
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
