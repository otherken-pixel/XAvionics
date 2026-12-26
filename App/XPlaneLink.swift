import Foundation
import Darwin
import AudioToolbox

/// Snapshot of GFC 500 AFCS state driven by `XPlaneLink` for PFD FMA & ControlsView.
struct GFC500Status: Equatable, Codable {
    var lvlActive = false
    /// GMC 507 / Duo LVL lamp follows LVL mode, not ALT hold (AFMS §7).
    var lvlAnnunciatorLit: Bool { lvlActive }
    var trackMode = false
    var apDisconnected: Date? = nil
    var apAbnormalDisconnect = false
    var ydDisconnected: Date? = nil
    var ydAbnormalDisconnect = false
    var pftActive = false
    var pftFailed = false
    var espEnabled = true
    var espInterrupted = false
    var espActiveRoll = 0      // -1 left active (30°), +1 right active (30°), 0 nominal (±45°)
    var espActiveReason: String? = nil
    var minSpdActive = false
    var maxSpdActive = false
    var abnormalLatRevertAt: Date? = nil
    var abnormalVertRevertAt: Date? = nil
}

extension GFC500Status {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lvlActive = try c.decodeIfPresent(Bool.self, forKey: .lvlActive) ?? false
        trackMode = try c.decodeIfPresent(Bool.self, forKey: .trackMode) ?? false
        apDisconnected = try c.decodeIfPresent(Date.self, forKey: .apDisconnected)
        apAbnormalDisconnect = try c.decodeIfPresent(Bool.self, forKey: .apAbnormalDisconnect) ?? false
        ydDisconnected = try c.decodeIfPresent(Date.self, forKey: .ydDisconnected)
        ydAbnormalDisconnect = try c.decodeIfPresent(Bool.self, forKey: .ydAbnormalDisconnect) ?? false
        pftActive = try c.decodeIfPresent(Bool.self, forKey: .pftActive) ?? false
        pftFailed = try c.decodeIfPresent(Bool.self, forKey: .pftFailed) ?? false
        espEnabled = try c.decodeIfPresent(Bool.self, forKey: .espEnabled) ?? true
        espInterrupted = try c.decodeIfPresent(Bool.self, forKey: .espInterrupted) ?? false
        espActiveRoll = try c.decodeIfPresent(Int.self, forKey: .espActiveRoll) ?? 0
        espActiveReason = try c.decodeIfPresent(String.self, forKey: .espActiveReason)
        minSpdActive = try c.decodeIfPresent(Bool.self, forKey: .minSpdActive) ?? false
        maxSpdActive = try c.decodeIfPresent(Bool.self, forKey: .maxSpdActive) ?? false
        abnormalLatRevertAt = try c.decodeIfPresent(Date.self, forKey: .abnormalLatRevertAt)
        abnormalVertRevertAt = try c.decodeIfPresent(Date.self, forKey: .abnormalVertRevertAt)
    }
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
    private(set) var values: [DataRef: Double] = [:] {
        willSet { if !isBatching { objectWillChange.send() } }
    }
    private var isBatching = false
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
    @Published var pftFailed = false
    private var pftStarted = false
    /// Previous GTX 345 ground state for automatic SBY → ALT switching.
    private var xpdrWasOnGround = true
    private var xpdrGroundStateKnown = false
    private var envelopeDisconnectLatched = false
    /// Saved squawk for the GTX 345 two-code VFR toggle.
    @Published var xpdrPreviousSquawk = 1200.0
    @Published var xpdrShowingVFR = false
    /// GFC 500 Electronic Stability & Protection (ESP) — defaults Enabled on power cycle (AFMS §4 p. 4-12).
    @Published var espEnabled = true
    @Published var espInterrupted = false
    @Published private(set) var espActiveRoll = 0
    @Published private(set) var espActiveReason: String?
    private var espEngagedSince: Date?
    private var wasFollowingLateral = false
    private var wasFollowingVertical = false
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
            pftFailed: pftFailed,
            espEnabled: espEnabled,
            espInterrupted: espInterrupted,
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
    /// Auto-discovered X-Plane host IP from the BECN multicast beacon.
    @Published private(set) var discoveredHost: String? {
        didSet { if session.discoveredHost != discoveredHost { session.discoveredHost = discoveredHost } }
    }
    /// True while the BECN multicast socket is open. Used to prove first-launch discovery stays deferred.
    var isBeaconListening: Bool { beaconFD >= 0 }
    /// Setup preview runs Bench Mode without writing the persisted bench preference.
    private(set) var isBenchPreview = false

    /// Optional callback fired whenever TO/GA is pressed so Navigator can activate missed approach.
    var onGoAround: (() -> Void)?
    /// Optional callback fired when pitch wheel is moved so VNAV can hand off to VS cleanly.
    var onPitchWheel: (() -> Void)?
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
    var onCompanionSetESPInterrupted: ((Bool) -> Void)?
    var onCompanionToggleVFR: (() -> Void)?

    private var socketFD: Int32 = -1
    private var reader: DispatchSourceRead?
    private var beaconFD: Int32 = -1
    private var beaconReader: DispatchSourceRead?
    private var timer: Timer?
    private var address = sockaddr_in()
    private var currentHost = ""
    /// What the pilot typed in Settings, with any port.
    private var requestedHost = ""
    private var discoveredPort: UInt16 = 49000
    private var lastPacket = Date.distantPast
    private var lastSubscribe = Date.distantPast

    /// `host` is the X-Plane computer's IPv4 address, such as 192.168.1.20 (optionally with :port).
    /// If empty, starts listening for X-Plane's BECN beacon to surface a candidate host in Settings.
    func start(host: String) {
        stop()
        if isCompanionRelayed {
            session.connectedEndpoint = "Waiting for Mac Master…"
            return
        }
        if UserDefaults.standard.bool(forKey: SettingKey.bench) { return startBench() }

        startBeaconListener()
        let trimmed = host.trimmingCharacters(in: .whitespaces)
        requestedHost = trimmed
        let (parsedHost, parsedPort) = Self.parseHostPort(trimmed)
        currentHost = parsedHost
        let port = parsedPort ?? 49000
        connectSocket(to: parsedHost, port: port)
    }

    /// Called whenever the app comes to the front. Control Center, a permission dialog or switching
    /// windows all do that, so a link that is already up for the same settings is left running.
    func resume(host: String) {
        guard !isRunning(host: host) else { return }
        start(host: host)
    }

    private func isRunning(host: String) -> Bool {
        if isCompanionRelayed { return !isBench && socketFD < 0 && beaconFD < 0 }
        let wantsBench = UserDefaults.standard.bool(forKey: SettingKey.bench)
        if wantsBench || isBench { return (wantsBench || isBenchPreview) && isBench }
        guard requestedHost == host.trimmingCharacters(in: .whitespaces) else { return false }
        // Without an address yet, waiting for the beacon is all there is to do.
        return socketFD >= 0 || (beaconFD >= 0 && currentHost.isEmpty)
    }

    /// Starts BECN discovery after the pilot taps Connect or Scan. Safe to call more than once.
    func beginUserDiscovery(host: String, probeMacLocalhost: Bool = ProcessInfo.processInfo.isiOSAppOnMac) {
        FirstTimeSetupStore.unlockLocalNetwork()
        UserDefaults.standard.set(false, forKey: SettingKey.bench)
        isBenchPreview = false
        start(host: host)
        if probeMacLocalhost {
            probeLocalXPlane()
        }
    }

    /// Starts only the BECN listener so the dimmed bench preview can keep flying during Scan.
    func startBeaconDiscoveryPreservingPreview() {
        FirstTimeSetupStore.unlockLocalNetwork()
        startBeaconListener()
    }

    /// Gentle Bench Mode flight behind the first-launch card. Does not persist the bench preference.
    func startBenchPreview() {
        if isBenchPreview && isBench { return }
        if !isBench {
            stop()
        }
        isBenchPreview = true
        startBench()
    }

    /// On Mac, X-Plane often runs on this same computer. Probe 127.0.0.1:49000 after Scan.
    func probeLocalXPlane() {
        guard ProcessInfo.processInfo.isiOSAppOnMac else { return }
        guard !isBench, !isCompanionRelayed else { return }
        if socketFD < 0 {
            connectSocket(to: "127.0.0.1", port: 49000)
        }
    }

    /// Whether an address is the X-Plane computer: this device or the host confirmed in Settings.
    func isXPlaneHost(_ ip: String) -> Bool {
        ip.hasPrefix("127.") || (!currentHost.isEmpty && ip == currentHost)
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
        guard inet_pton(AF_INET, ip, &target.sin_addr) == 1 else {
            session.lastSendError = "Invalid IPv4 address: \(ip)"
            return
        }
        address = target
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
        guard fd >= 0 else {
            session.lastSendError = "Beacon socket failed: \(String(cString: strerror(errno)))"
            return
        }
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
            let err = String(cString: strerror(errno))
            close(fd)
            session.lastSendError = "Beacon bind failed: \(err)"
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
            guard currentHost.isEmpty && !isLive else { continue }
            guard let info = BECN.parse(Data(buffer[0..<count])) else { continue }
            var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var sinAddr = sender.sin_addr
            if inet_ntop(AF_INET, &sinAddr, &ipBuf, socklen_t(INET_ADDRSTRLEN)) != nil {
                let ip = String(cString: ipBuf)
                discoveredPort = info.port
                if discoveredHost != ip { discoveredHost = ip }
            }
        }
    }

    /// Cirrus SR22 G1 offline trainer state (hands off to FlightSimulator when attached).
    private func startBench() {
        isBench = true
        isLive = true
        beginPowerUpPFT()
        espEnabled = true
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
        onBenchStateChange?(true)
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

    /// Announces many changes of `values` as one: the trainer changes about 45 of them 20 times a second.
    func publishOnce(_ changes: () -> Void) {
        guard !isBatching else { return changes() }
        objectWillChange.send()
        isBatching = true
        changes()
        isBatching = false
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
        evaluateTransponderAutomation()
        evaluatePFT(now: now)
    }

    func syncOfflineThrottled() {
        guard isBench else { return }
        syncPanelTelemetry(force: false)
    }

    func syncOfflineNow() {
        guard isBench else { return }
        syncPanelTelemetry(force: true)
    }

    func stop() {
        if isBench {
            onBenchStateChange?(false)
            isBench = false
            isBenchPreview = false
            isLive = false
            values = [:]
            traffic = [:]
            pftStarted = false
            pftUntil = nil
            pftFailed = false
            xpdrGroundStateKnown = false
            envelopeDisconnectLatched = false
            CockpitAudio.shared.silenceAbnormalDisconnectTone()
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
        pftStarted = false
        pftUntil = nil
        pftFailed = false
        xpdrGroundStateKnown = false
        envelopeDisconnectLatched = false
        CockpitAudio.shared.silenceAbnormalDisconnectTone()
        syncPanelTelemetry(force: true)
    }

    private func tick() {
        let now = Date()
        let wasLive = isLive
        let liveNow = now.timeIntervalSince(lastPacket) < 1
        if liveNow != isLive { isLive = liveNow }
        if wasLive && !liveNow {
            heard = [:]
            if !traffic.isEmpty { traffic = [:] }
            if !values.isEmpty { values = [:] }
            syncPanelTelemetry(force: true)
        } else {
            let nowRef = now.timeIntervalSinceReferenceDate
            heard = heard.filter { nowRef - $0.value.lastTime <= 5.0 }
            let present = heard.filter { $0.value.isThere }
            if present != traffic { traffic = present }
        }
        if let until = identUntil, now > until { identUntil = nil }
        if isLive {
            if !pftStarted { beginPowerUpPFT() }
            evaluateGFC500Protections(now: now)
            evaluateTransponderAutomation()
            evaluatePFT(now: now)
        }
        syncPanelTelemetry(force: false)
        if !isLive && now.timeIntervalSince(lastSubscribe) > 2 {
            subscribe(active: true)
        }
    }

    // MARK: - Companion Sync Receiver (fed by PanelSync when role == .companion)

    func applyCompanionTelemetry(values newValues: [DataRef: Double], isLive live: Bool,
                                 traffic newTraffic: [Int: Target], gfc: GFC500Status,
                                 endpoint: String, identUntil newIdentUntil: Date? = nil) {
        guard isCompanionRelayed else { return }
        values = newValues
        if isLive != live { isLive = live }
        if traffic != newTraffic { traffic = newTraffic }
        if lvlActive != gfc.lvlActive { lvlActive = gfc.lvlActive }
        if trackMode != gfc.trackMode { trackMode = gfc.trackMode }
        if apDisconnected != gfc.apDisconnected { apDisconnected = gfc.apDisconnected }
        if apAbnormalDisconnect != gfc.apAbnormalDisconnect { apAbnormalDisconnect = gfc.apAbnormalDisconnect }
        if ydDisconnected != gfc.ydDisconnected { ydDisconnected = gfc.ydDisconnected }
        if ydAbnormalDisconnect != gfc.ydAbnormalDisconnect { ydAbnormalDisconnect = gfc.ydAbnormalDisconnect }
        if pftFailed != gfc.pftFailed { pftFailed = gfc.pftFailed }
        if gfc.pftActive {
            if !(pftUntil.map { Date() < $0 } ?? false) { pftUntil = Date().addingTimeInterval(1) }
        } else if pftUntil != nil {
            pftUntil = nil
        }
        if espEnabled != gfc.espEnabled { espEnabled = gfc.espEnabled }
        if espInterrupted != gfc.espInterrupted { espInterrupted = gfc.espInterrupted }
        if espActiveRoll != gfc.espActiveRoll { espActiveRoll = gfc.espActiveRoll }
        if espActiveReason != gfc.espActiveReason { espActiveReason = gfc.espActiveReason }
        if minSpdActive != gfc.minSpdActive { minSpdActive = gfc.minSpdActive }
        if maxSpdActive != gfc.maxSpdActive { maxSpdActive = gfc.maxSpdActive }
        if abnormalLatRevertAt != gfc.abnormalLatRevertAt { abnormalLatRevertAt = gfc.abnormalLatRevertAt }
        if abnormalVertRevertAt != gfc.abnormalVertRevertAt { abnormalVertRevertAt = gfc.abnormalVertRevertAt }
        if identUntil != newIdentUntil { identUntil = newIdentUntil }
        if session.connectedEndpoint != endpoint { session.connectedEndpoint = endpoint }
        syncPanelTelemetry(force: true)
    }

    func clearCompanionTelemetry() {
        guard isCompanionRelayed else { return }
        if isLive { isLive = false }
        if !values.isEmpty { values = [:] }
        if !traffic.isEmpty { traffic = [:] }
        if lvlActive { lvlActive = false }
        if trackMode { trackMode = false }
        if apDisconnected != nil { apDisconnected = nil }
        if apAbnormalDisconnect { apAbnormalDisconnect = false }
        if ydDisconnected != nil { ydDisconnected = nil }
        if ydAbnormalDisconnect { ydAbnormalDisconnect = false }
        if pftUntil != nil { pftUntil = nil }
        if pftFailed { pftFailed = false }
        if espActiveRoll != 0 { espActiveRoll = 0 }
        if espActiveReason != nil { espActiveReason = nil }
        if minSpdActive { minSpdActive = false }
        if maxSpdActive { maxSpdActive = false }
        if espInterrupted { espInterrupted = false }
        if abnormalLatRevertAt != nil { abnormalLatRevertAt = nil }
        if abnormalVertRevertAt != nil { abnormalVertRevertAt = nil }
        if identUntil != nil { identUntil = nil }
        session.connectedEndpoint = "Searching for Mac Master…"
        syncPanelTelemetry(force: true)
    }

    /// Changes a value in X-Plane, and shows it at once without waiting for the echo.
    func set(_ ref: DataRef, to value: Double) {
        guard isLive else { return }
        values[ref] = value
        if ref == .squawk, abs(value - GTX345Logic.vfrCode) > 0.5 {
            xpdrShowingVFR = false
        }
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
                CockpitAudio.shared.silenceAbnormalDisconnectTone()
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
            envelopeDisconnectLatched = false
            CockpitAudio.shared.silenceAbnormalDisconnectTone()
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
            if espActiveRoll != 0 { espActiveRoll = 0 }
            if espActiveReason != nil { espActiveReason = nil }
            espEngagedSince = nil
        }
        syncPanelTelemetry(force: true)
    }

    /// Temporarily interrupts ESP while CWS / AP DISC is held, relaying to Master when Companion.
    func setESPInterrupted(_ interrupted: Bool) {
        if isCompanionRelayed {
            onCompanionSetESPInterrupted?(interrupted)
            return
        }
        if espInterrupted != interrupted {
            espInterrupted = interrupted
            syncPanelTelemetry(force: true)
        }
    }

    /// GTX 345 Rev. F two-code VFR toggle.
    func toggleVFRSquawk() {
        guard isLive else { return }
        if isCompanionRelayed {
            onCompanionToggleVFR?()
            return
        }
        let current = values[.squawk] ?? 1200
        let showingVFR = xpdrShowingVFR && abs(current - GTX345Logic.vfrCode) < 0.5
        let next = GTX345Logic.toggleVFR(current: current, previous: xpdrPreviousSquawk, showingVFR: showingVFR)
        xpdrPreviousSquawk = next.previous
        xpdrShowingVFR = next.showingVFR
        set(.squawk, to: next.code)
    }

    private func beginPowerUpPFT() {
        pftStarted = true
        pftFailed = false
        pftUntil = Date().addingTimeInterval(5.0)
        syncPanelTelemetry(force: true)
    }

    private func evaluatePFT(now: Date) {
        guard pftStarted else { return }
        let inWindow = pftUntil.map { now < $0 } ?? false
        if inWindow {
            let servoFail = (values[.failServo] ?? 0) >= 6
            let ahrsFail = (values[.failAhars] ?? 0) >= 6
            let failed = Self.latchedPFTFailure(previouslyFailed: pftFailed, inWindow: true,
                                                servoFailed: servoFail, ahrsFailed: ahrsFail)
            if pftFailed != failed { pftFailed = failed }
        } else if pftUntil != nil {
            pftUntil = nil
        }
    }

    /// GTX 3X5 §2.2: automatic SBY/GND → ALT on liftoff and ALT → GND on touchdown.
    private func evaluateTransponderAutomation() {
        guard let onGround = GTX345Logic.onGroundState(radioAltitudeFt: values[.radioAltitude],
                                                       groundSpeedKt: values[.groundSpeed]) else { return }
        if !xpdrGroundStateKnown {
            xpdrWasOnGround = onGround
            xpdrGroundStateKnown = true
            return
        }
        let mode = Int(values[.transponderMode] ?? 0)
        if GTX345Logic.shouldAutoSwitchStandbyToAlt(previousOnGround: xpdrWasOnGround, nowOnGround: onGround, mode: mode) {
            set(.transponderMode, to: 3)
        } else if GTX345Logic.shouldAutoSwitchAltToGround(previousOnGround: xpdrWasOnGround, nowOnGround: onGround, mode: mode) {
            set(.transponderMode, to: 5)
        }
        xpdrWasOnGround = onGround
    }

    // MARK: - GFC 500 AFMS Protections (ESP, USP/OSP, Engagement Envelope)

    /// Pure GFC 500 ESP envelope evaluator (AFMS §7 p. 7-2–7-3).
    nonisolated static func evaluateESP(pitch: Double, roll: Double, ias: Double, agl: Double,
                                        prevRollSide: Int,
                                        lowKt: Double = 72.0,
                                        highKt: Double = 201.0) -> (active: Bool, rollSide: Int, reason: String?) {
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
        if ias > highKt { return (true, 0, "HIGH SPD") }
        if agl > 200 && ias > 35 && ias < lowKt { return (true, 0, "LOW SPD") }
        return (false, 0, nil)
    }

    /// Pure GFC 500 Underspeed / Overspeed Protection hysteresis (AFMS §7 p. 7-1–7-2):
    /// MINSPD: activates <= minKt, clears > minClearKt.
    /// MAXSPD: activates >= maxKt (default Vne - 10), clears < maxClearKt.
    nonisolated static func evaluateSpeedProtection(ias: Double, vne: Double, apOn: Bool,
                                                    prevMin: Bool, prevMax: Bool,
                                                    minKt: Double = 77.0,
                                                    minClearKt: Double = 82.0,
                                                    maxKt: Double? = nil,
                                                    maxClearKt: Double? = nil) -> (minSpd: Bool, maxSpd: Bool) {
        guard apOn, ias > 35 else { return (false, false) }
        let minActive = prevMin ? (ias <= minClearKt) : (ias <= minKt)
        let maxTrigger = maxKt ?? max(140.0, vne - 10.0)
        let maxClear = maxClearKt ?? min(186.0, maxTrigger - 8.0)
        let maxActive = prevMax ? (ias >= maxClear) : (ias >= maxTrigger)
        return (minActive, maxActive)
    }

    /// AFMS §7 (p. 7-4–7-5) Pitch Wheel Clamping Helpers.
    nonisolated static func clampVS(_ fpm: Double) -> Double {
        min(2000.0, max(-2000.0, (fpm / 100.0).rounded() * 100.0))
    }

    nonisolated static func clampIAS(_ kt: Double, vne: Double, minKt: Double = 77.0) -> Double {
        let floor = minKt.rounded()
        let upper = max(floor, (vne - 10.0).rounded())
        return min(upper, max(floor, kt.rounded()))
    }

    nonisolated static func clampAltHoldNudge(current: Double, base: Double, delta: Double) -> Double {
        let next = ((current + delta) / 10.0).rounded() * 10.0
        return min(base + 200.0, max(base - 200.0, next))
    }

    /// AFMS §7 p. 7-6: AP must disconnect beyond ±50° pitch or ±75° roll.
    nonisolated static func isOutsideEnvelope(pitch: Double, roll: Double) -> Bool {
        abs(pitch) > 50 || abs(roll) > 75
    }

    /// Disconnect is commanded for as long as the AP still reports engaged outside the
    /// envelope. The abnormal tone starts only once per excursion. The tone latch clears
    /// when the AP is off or attitude is back inside the envelope.
    nonisolated static func envelopeDisconnect(apOn: Bool, pitch: Double, roll: Double, toneLatched: Bool)
        -> (commandDisconnect: Bool, startTone: Bool, toneLatched: Bool) {
        if apOn && isOutsideEnvelope(pitch: pitch, roll: roll) {
            return (true, !toneLatched, true)
        }
        return (false, false, false)
    }

    /// A servo or AHRS failure seen at any sample in the PFT window stays failed.
    nonisolated static func latchedPFTFailure(previouslyFailed: Bool, inWindow: Bool,
                                              servoFailed: Bool, ahrsFailed: Bool) -> Bool {
        previouslyFailed || (inWindow && (servoFailed || ahrsFailed))
    }

    /// The autopilot fell back to ROL or PIT because the signal it was following went away, as opposed to
    /// the pilot choosing another mode.
    private func noteModeReversions(now: Date) {
        let lateral = [DataRef.navMode, .gpsMode, .approachMode].contains { (values[$0] ?? 0) >= 2 }
        let vertical = (values[.glideslopeMode] ?? 0) >= 2
        let engaged = (values[.director] ?? 0) >= 1 || (values[.autopilot] ?? 0) >= 1
        if engaged, wasFollowingLateral, !lateral, (values[.rollMode] ?? 0) >= 2, (values[.hasLateral] ?? 0) < 1 {
            abnormalLatRevertAt = now
        }
        if engaged, wasFollowingVertical, !vertical, (values[.pitchMode] ?? 0) >= 2, (values[.hasVertical] ?? 0) < 1 {
            abnormalVertRevertAt = now
        }
        wasFollowingLateral = lateral
        wasFollowingVertical = vertical
    }

    private func evaluateGFC500Protections(now: Date) {
        noteModeReversions(now: now)
        let apOn = (values[.autopilot] ?? 0) >= 1
        let pitch = values[.pitch] ?? 0
        let roll = values[.roll] ?? 0
        let ias = values[.airspeed] ?? 0
        let agl = values[.radioAltitude] ?? 0
        let profile = AircraftProfile.current
        let liveVne = values[.vne] ?? 0
        let vne = liveVne > 0 ? liveVne : profile.vne
        let liveVs1 = values[.vs1] ?? 0
        let espLowKt = liveVs1 > 0 ? (liveVs1 * 1.03).rounded() : profile.espLowKt
        let espHighKt = liveVne > 0 ? max(espLowKt + 20, vne - 3.0) : profile.espHighKt
        let uspMinKt = liveVs1 > 0 ? (liveVs1 * 1.10).rounded() : profile.uspMinKt
        let uspClearKt = liveVs1 > 0 ? (uspMinKt + 5.0) : profile.uspClearKt
        let ospMaxKt = liveVne > 0 ? max(uspClearKt + 20, vne - 10.0) : profile.ospMaxKt
        let ospClearKt = liveVne > 0 ? max(uspClearKt + 12, ospMaxKt - 8.0) : profile.ospClearKt

        // 1. Engagement Envelope auto-disconnect if AP engaged beyond ±50° pitch or ±75° roll (AFMS §7 p. 7-6)
        let envelope = Self.envelopeDisconnect(apOn: apOn, pitch: pitch, roll: roll,
                                               toneLatched: envelopeDisconnectLatched)
        envelopeDisconnectLatched = envelope.toneLatched
        if envelope.commandDisconnect {
            if lvlActive { lvlActive = false }
            if trackMode { trackMode = false }
            apDisconnected = now
            if !apAbnormalDisconnect { apAbnormalDisconnect = true }
            if envelope.startTone {
                CockpitAudio.shared.startAbnormalDisconnectTone()
            }
            if isBench {
                values[.autopilot] = 0
                values[.yawDamper] = 0
                ydDisconnected = now
                if !ydAbnormalDisconnect { ydAbnormalDisconnect = true }
            } else {
                send(XCommand.apDisconnect.packet)
            }
            return
        }

        // 2. USP (MINSPD) / OSP (MAXSPD) with AFMS hysteresis & "AIRSPEED, AIRSPEED" voice alert!
        let spd = Self.evaluateSpeedProtection(ias: ias, vne: vne, apOn: apOn,
                                               prevMin: minSpdActive, prevMax: maxSpdActive,
                                               minKt: uspMinKt, minClearKt: uspClearKt,
                                               maxKt: ospMaxKt, maxClearKt: ospClearKt)
        if (spd.minSpd && !minSpdActive) || (spd.maxSpd && !maxSpdActive) {
            CockpitAudio.shared.callAirspeedProtection()
        }
        if minSpdActive != spd.minSpd { minSpdActive = spd.minSpd }
        if maxSpdActive != spd.maxSpd { maxSpdActive = spd.maxSpd }

        // 3. Electronic Stability & Protection (ESP) when AP is OFF (AFMS §7 p. 7-2–7-3)
        if !apOn && espEnabled && !espInterrupted && (values[.failServo] ?? 0) < 6 {
            let res = Self.evaluateESP(pitch: pitch, roll: roll, ias: ias, agl: agl,
                                       prevRollSide: espActiveRoll, lowKt: espLowKt, highKt: espHighKt)
            if espActiveRoll != res.rollSide { espActiveRoll = res.rollSide }
            if espActiveReason != res.reason { espActiveReason = res.reason }
            if res.active {
                if espEngagedSince == nil { espEngagedSince = now }
                if let since = espEngagedSince, now.timeIntervalSince(since) >= 10.0 {
                    // AFMS §3 p. 3-5 & §7 p. 7-2: 10s in ESP auto-engages AP in LVL mode!
                    espEngagedSince = nil
                    if espActiveRoll != 0 { espActiveRoll = 0 }
                    if espActiveReason != nil { espActiveReason = nil }
                    CockpitAudio.shared.callEngagingAutopilot()
                    levelFlight()
                }
            } else {
                espEngagedSince = nil
            }
        } else {
            if espActiveRoll != 0 { espActiveRoll = 0 }
            if espActiveReason != nil { espActiveReason = nil }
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
                values[.selectedVerticalSpeed] = Self.clampVS(curVS)
                values[.vsMode] = 2
                let alt = values[.altitude] ?? 0
                let altSel = values[.selectedAltitude] ?? alt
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
                let profile = AircraftProfile.current
                let liveVne = values[.vne] ?? 0
                let vne = liveVne > 0 ? liveVne : profile.vne
                let liveVs1 = values[.vs1] ?? 0
                let minKt = liveVs1 > 0 ? (liveVs1 * 1.10).rounded() : profile.uspMinKt
                values[.selectedAirspeed] = Self.clampIAS((values[.airspeed] ?? Double(profile.vy)).rounded(), vne: vne, minKt: minKt)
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
        if !isLive {
            isLive = true
            if !pftStarted { beginPowerUpPFT() }
        }
        if !batch.isEmpty {
            if let autopilot = batch[.autopilot] { noteAutopilot(autopilot) }
            values.merge(batch) { _, new in new }
            syncPanelTelemetry(force: discreteChanged)
        }
    }
}
