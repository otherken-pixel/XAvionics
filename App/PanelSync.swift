import Foundation
import Network

/// Synced flight plan & navigator state exchanged between Mac (Master) and iPad (Companion).
struct NavigatorSyncSnapshot: Codable, Equatable {
    /// What is being flown. These only make sense together, so they are always taken as one.
    struct Flying: Codable, Equatable {
        var active: Int?
        var offPlan: Waypoint?
        /// Where the leg starts after a Direct-To. Without it the other device flies another course.
        var origin: GeoPoint?
        var obsCourse: Double?
        var suspended = false
        var isVectored = false
        var pattern: Pattern?
        var missedArmed = false
        var missedPrompt = false
        var hilptPrompt = false
        var hilptDeclinedIndex: Int?
        var switchedToVLOC = false
    }

    struct VNAV: Codable, Equatable {
        var on = true
        var angle = 3.0
        var armed = false
        var coupled = false
        var altCaptured: Double?
        var directTargetIndex: Int?
        var directAngle: Double?
    }

    var plan: [Waypoint]
    var flying: Flying
    var vnav: VNAV
    var offsetMiles: Double
    var tempCompEnabled: Bool
    var destTempC: Double?
    var destination: String
    var pendingImports: [ImportedFlightPlan]

    /// This state with an edit made elsewhere applied: only what the edit changed from the state it
    /// was made on. Anything else that has moved on here since, such as the active leg, is kept.
    func applying(edit: NavigatorSyncSnapshot, base: NavigatorSyncSnapshot) -> NavigatorSyncSnapshot {
        var result = self
        func take<T: Equatable>(_ field: WritableKeyPath<NavigatorSyncSnapshot, T>) {
            if edit[keyPath: field] != base[keyPath: field] { result[keyPath: field] = edit[keyPath: field] }
        }
        take(\.plan)
        take(\.flying)
        take(\.vnav)
        take(\.offsetMiles)
        take(\.tempCompEnabled)
        take(\.destTempC)
        take(\.destination)
        take(\.pendingImports)
        if let active = result.flying.active, !result.plan.indices.contains(active) {
            result.flying = Flying()
        }
        return result
    }
}

/// Live telemetry & GFC 500 AFCS state streamed from Mac (Master) to iPad (Companion).
struct TelemetrySyncSnapshot: Codable, Equatable {
    let isLive: Bool
    let values: [DataRef: Double]
    let traffic: [Int: Target]
    let gfc: GFC500Status
    let endpoint: String
    var identUntil: Date? = nil
}

/// Compact transcript item relayed over `_xavionics._tcp` for iPad Companion ATC sync.
struct ATCSyncTranscriptItem: Codable, Equatable {
    let speaker: String
    let station: String
    let text: String
    let badge: String?
    let isMasked: Bool
}

/// Synced Free-Flight AI IFR state relayed from Mac (Master) to iPad (Companion).
struct ATCSyncSnapshot: Codable, Equatable {
    let atcMode: ATCMode
    let filedFlight: FiledIFRFlight?
    let clearance: ActiveIFRClearance
    let statusLine: String
    let isListeningMic: Bool
    let isThinking: Bool
    let recentTranscript: [ATCSyncTranscriptItem]
}

/// Wire envelope exchanged over `_xavionics._tcp` (newline-delimited JSON).
enum PanelSyncMessage: Codable, Equatable {
    /// Master -> Companion: the state to show.
    case navigator(NavigatorSyncSnapshot)
    /// Companion -> Master: what the pilot changed, and the state it was changed from.
    case navigatorEdit(NavigatorSyncSnapshot, base: NavigatorSyncSnapshot)
    case telemetry(TelemetrySyncSnapshot)
    case atc(ATCSyncSnapshot)
    case pttPress
    case pttBegin
    case pttEnd
    case syncGeminiAPIKey(String)
    /// Active BYOK provider key, plus optional ElevenLabs TTS key. Never logged.
    case syncProviderAPIKeys(provider: String, key: String, elevenLabsKey: String?)
    case command(XCommand)
    case setDataRef(DataRef, Double)
    case levelFlight
    case nudge(Double)
    case toggleTrackMode
    case toggleESP
    case setESPInterrupted(Bool)
    case toggleVFR
    case ping
}

/// Multi-device Bonjour/TCP cockpit bus so a Mac (Master driving X-Plane) and an iPad Mini
/// (Companion running Controls/GFC 500, GTN 650Xi, PFD, or MFD) stay 100% synchronized:
/// - Master -> Companion: live X-Plane telemetry, GFC 500 state, traffic, and flight plan/VNAV/OBS
/// - Companion -> Master: AP/radio/transponder commands, dataref knob writes, and flight plan edits
/// The Master alone sequences the flight plan; the Companion shows it and sends the pilot's edits.
@MainActor
final class PanelSync: ObservableObject {
    enum Role: String, CaseIterable {
        case solo = "Solo (Off)"
        case master = "Master (Mac → X-Plane)"
        case companion = "Companion (iPad → Mac)"
    }

    static let defaultPort: UInt16 = 49100
    private static let bonjourType = "_xavionics._tcp"
    private static let maxConnections = 4

    @Published var role: Role {
        didSet {
            UserDefaults.standard.set(role.rawValue, forKey: "panelSyncRole")
            restart()
        }
    }
    /// In-memory only: setup rerun must not overwrite a persisted Companion role if the app exits mid-assistant.
    private(set) var isCompanionSuspendedForSetup = false
    /// Optional manual Master IP (or IP:port) when Bonjour discovery is blocked by router settings.
    @Published var manualMasterHost: String {
        didSet {
            UserDefaults.standard.set(manualMasterHost, forKey: "panelSyncMasterHost")
            if role == .companion { restart() }
        }
    }
    /// The Mac's own code, for other devices to enter.
    @Published private(set) var masterCode = PairingCode.storedKeychain(key: "panelSyncMasterCode")
    /// The code of the Mac this companion connects to.
    @Published var companionCode: String {
        didSet {
            UserDefaults.standard.set(companionCode, forKey: "panelSyncCompanionCode")
            guard role == .companion, PairingCode.normalize(companionCode) != PairingCode.normalize(oldValue) else { return }
            restart()
        }
    }
    @Published private(set) var status = "Off"
    @Published private(set) var peerCount = 0
    @Published private(set) var listenPort: UInt16 = defaultPort

    private weak var navigator: Navigator?
    private weak var link: XPlaneLink?
    private weak var atc: ATCEngine?
    private let queue = DispatchQueue(label: "com.xavionics.panelsync", qos: .userInitiated)
    private nonisolated(unsafe) let encoder = JSONEncoder()
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var connections: [NWConnection] = []
    /// Connections that proved they know the pairing code.
    private var paired: Set<ObjectIdentifier> = []
    /// Bytes handed to each connection and not sent yet.
    private var unsent: [ObjectIdentifier: Int] = [:]
    private var discoveredEndpoint: NWEndpoint?
    private var pollTimer: Timer?
    private var telemetryTimer: Timer?
    private var watchdogTimer: Timer?
    private var lastNavSnapshot: NavigatorSyncSnapshot?
    private var lastTelemetrySnapshot: TelemetrySyncSnapshot?
    /// When each peer was last heard from. A sleeping Mac or lost Wi-Fi never closes the TCP connection.
    private var lastHeard: [ObjectIdentifier: Date] = [:]
    /// The peer holding push-to-talk, so that losing it lets go of the microphone.
    private var pttHolder: ObjectIdentifier?
    /// Companion: silence after which what is shown can no longer be trusted.
    nonisolated static let staleAfter: TimeInterval = 4

    init() {
        let defaults = UserDefaults.standard
        let raw = defaults.string(forKey: "panelSyncRole") ?? Role.solo.rawValue
        // Migrate previous enum raw values gracefully.
        if let parsed = Role(rawValue: raw) {
            role = parsed
        } else if raw.hasPrefix("Master") {
            role = .master
        } else if raw.hasPrefix("Companion") {
            role = .companion
        } else {
            role = .solo
        }
        manualMasterHost = defaults.string(forKey: "panelSyncMasterHost") ?? ""
        companionCode = defaults.string(forKey: "panelSyncCompanionCode") ?? ""
    }

    /// Makes a new code, which disconnects every device paired with the old one.
    func renewMasterCode() {
        masterCode = PairingCode.generate()
        PairingCode.saveKeychain(masterCode, key: "panelSyncMasterCode")
        if role == .master { restart() }
    }

    /// Setup rerun keeps the persisted Companion role and only suspends relay in memory.
    /// Does not start a local X-Plane link; the caller stops the link after this returns.
    func suspendCompanionForLocalSetup() {
        guard role == .companion else { return }
        isCompanionSuspendedForSetup = true
        stop()
    }

    func clearCompanionSetupSuspension() {
        isCompanionSuspendedForSetup = false
    }

    /// Bench or Connect must leave Companion, including after a relaunch that lost the in-memory suspension flag.
    func persistSoloLeavingCompanion() {
        isCompanionSuspendedForSetup = false
        if role == .companion {
            role = .solo
        }
    }

    /// Setup finished without Bench, Connect, or Pair: resume the still-persisted Companion role.
    func resumeSuspendedCompanionIfNeeded() {
        guard isCompanionSuspendedForSetup else { return }
        isCompanionSuspendedForSetup = false
        if role == .companion {
            restart()
        }
    }

    func start(navigator: Navigator, link: XPlaneLink? = nil, atc: ATCEngine? = nil) {
        self.navigator = navigator
        if let link { self.link = link }
        if let atc {
            self.atc = atc
            atc.onATCSyncBroadcast = { [weak self] snap in
                guard let self, self.role == .master, !self.connections.isEmpty else { return }
                self.send(.atc(snap), to: self.connections)
            }
            atc.onCompanionPTTPress = { [weak self] in self?.sendToMaster(.pttPress) }
            atc.onCompanionPTTBegin = { [weak self] in self?.sendToMaster(.pttBegin) }
            atc.onCompanionPTTEnd = { [weak self] in self?.sendToMaster(.pttEnd) }
        }
        restart()
    }

    func restart() {
        let wasRelayed = link?.isCompanionRelayed == true
        stop()
        if isCompanionSuspendedForSetup {
            navigator?.isCompanionSlave = false
            configureLinkRelay(enabled: false)
            status = "Off (Solo)"
            return
        }
        let isComp = (role == .companion)
        navigator?.isCompanionSlave = isComp
        configureLinkRelay(enabled: isComp)
        // stop() clears the relay flag, so leaving Companion must restart the local X-Plane link here.
        if wasRelayed && !isComp {
            link?.start(host: UserDefaults.standard.string(forKey: SettingKey.host) ?? "")
        }

        switch role {
        case .solo:
            status = "Off (Solo)"
        case .master:
            startMaster(preferredPort: Self.defaultPort)
        case .companion:
            startCompanion()
        }
    }

    func stop() {
        pollTimer?.invalidate(); pollTimer = nil
        telemetryTimer?.invalidate(); telemetryTimer = nil
        watchdogTimer?.invalidate(); watchdogTimer = nil
        listener?.cancel(); listener = nil
        browser?.cancel(); browser = nil
        discoveredEndpoint = nil
        for c in connections { c.cancel() }
        connections.removeAll()
        peerCount = 0
        lastHeard.removeAll()
        paired.removeAll()
        unsent.removeAll()
        releasePTT()
        lastTelemetrySnapshot = nil
        lastNavSnapshot = nil
        status = "Off"
        clearCompanionRelay()
    }

    /// Companion relay blocks `link.start`, so stopping sync must return the link to local Bench / Connect.
    private func clearCompanionRelay() {
        guard let link else { return }
        link.isCompanionRelayed = false
        link.onCompanionPress = nil
        link.onCompanionSet = nil
        link.onCompanionLevel = nil
        link.onCompanionNudge = nil
        link.onCompanionToggleTrack = nil
        link.onCompanionToggleESP = nil
        link.onCompanionSetESPInterrupted = nil
        link.onCompanionToggleVFR = nil
    }

    private func configureLinkRelay(enabled: Bool) {
        guard let link else { return }
        let wasRelayed = link.isCompanionRelayed
        link.isCompanionRelayed = enabled
        if enabled {
            link.onCompanionPress = { [weak self] cmd in self?.sendToMaster(.command(cmd)) }
            link.onCompanionSet = { [weak self] ref, val in self?.sendToMaster(.setDataRef(ref, val)) }
            link.onCompanionLevel = { [weak self] in self?.sendToMaster(.levelFlight) }
            link.onCompanionNudge = { [weak self] dir in self?.sendToMaster(.nudge(dir)) }
            link.onCompanionToggleTrack = { [weak self] in self?.sendToMaster(.toggleTrackMode) }
            link.onCompanionToggleESP = { [weak self] in self?.sendToMaster(.toggleESP) }
            link.onCompanionSetESPInterrupted = { [weak self] interrupted in self?.sendToMaster(.setESPInterrupted(interrupted)) }
            link.onCompanionToggleVFR = { [weak self] in self?.sendToMaster(.toggleVFR) }
            link.start(host: "")
        } else {
            link.onCompanionPress = nil
            link.onCompanionSet = nil
            link.onCompanionLevel = nil
            link.onCompanionNudge = nil
            link.onCompanionToggleTrack = nil
            link.onCompanionToggleESP = nil
            link.onCompanionSetESPInterrupted = nil
            link.onCompanionToggleVFR = nil
            if wasRelayed {
                link.start(host: UserDefaults.standard.string(forKey: SettingKey.host) ?? "")
            }
        }
    }

    // MARK: - Master (Listener on Mac)

    private func startMaster(preferredPort: UInt16) {
        let params = PairingCode.parameters(code: masterCode)
        params.allowLocalEndpointReuse = true
        let nwPort = NWEndpoint.Port(rawValue: preferredPort)
        guard let l = try? (nwPort.map { try NWListener(using: params, on: $0) } ?? NWListener(using: params)) else {
            if preferredPort != 0 {
                startMaster(preferredPort: 0)
            } else {
                status = "Failed to start sync listener"
            }
            return
        }
        l.service = NWListener.Service(name: "XAVIONICS Master", type: Self.bonjourType)
        l.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                // Late news of a listener that has been replaced or stopped.
                guard let self, self.listener === l else { return }
                switch state {
                case .ready:
                    self.listenPort = l.port?.rawValue ?? preferredPort
                    self.status = "Master ready on :\(self.listenPort) (waiting for iPad…)"
                case .failed(let err):
                    if preferredPort != 0 {
                        self.startMaster(preferredPort: 0)
                    } else {
                        self.status = "Master error: \(err.localizedDescription)"
                    }
                default: break
                }
            }
        }
        l.newConnectionHandler = { [weak self] conn in
            Task { @MainActor [weak self] in
                guard let self, self.listener === l, self.connections.count < Self.maxConnections else {
                    conn.cancel()
                    return
                }
                self.attachConnection(conn, sendInitial: true)
            }
        }
        listener = l
        l.start(queue: queue)
        startSnapshotPoller()
        startTelemetryBroadcaster()
    }

    // MARK: - Companion (Browser / Direct IP on iPad)

    private func startCompanion() {
        guard PairingCode.isComplete(companionCode) else {
            status = "Enter the pairing code shown on the Mac"
            return
        }
        let manual = manualMasterHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if !manual.isEmpty {
            connectManualMaster(manual)
        } else {
            startBonjourBrowser()
        }
        startSnapshotPoller()
        startCompanionWatchdog()
    }

    private func startBonjourBrowser() {
        browser?.cancel()
        status = "Searching for Mac Master…"
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let b = NWBrowser(for: .bonjour(type: Self.bonjourType, domain: nil), using: params)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let first = results.first {
                    self.discoveredEndpoint = first.endpoint
                    if self.connections.isEmpty {
                        self.connectToEndpoint(first.endpoint)
                    }
                } else {
                    self.discoveredEndpoint = nil
                }
            }
        }
        browser = b
        b.start(queue: queue)
    }

    private func connectManualMaster(_ raw: String) {
        let (host, port) = XPlaneLink.parseHostPort(raw)
        guard !host.isEmpty, let nwPort = NWEndpoint.Port(rawValue: port ?? Self.defaultPort) else {
            status = "Invalid Master IP"
            return
        }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: nwPort)
        discoveredEndpoint = endpoint
        connectToEndpoint(endpoint)
    }

    private func connectToEndpoint(_ endpoint: NWEndpoint) {
        guard connections.isEmpty else { return }
        // While it keeps trying, leave the reason of the last failure on screen.
        if !explainsFailure { status = "Connecting to Mac Master…" }
        let conn = NWConnection(to: endpoint, using: PairingCode.parameters(code: companionCode))
        attachConnection(conn, sendInitial: false)
    }

    private func startCompanionWatchdog() {
        watchdogTimer?.invalidate()
        watchdogTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.companionWatchdogTick() }
        }
    }

    private func companionWatchdogTick() {
        guard role == .companion else { return }
        dropSilentPeers(after: Self.staleAfter)
        if !connections.isEmpty {
            send(.ping, to: connections)
            return
        }
        let manual = manualMasterHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if !manual.isEmpty {
            connectManualMaster(manual)
        } else if let endpoint = discoveredEndpoint {
            connectToEndpoint(endpoint)
        } else {
            startBonjourBrowser()
        }
    }

    private func dropSilentPeers(after limit: TimeInterval) {
        let now = Date()
        for conn in connections where now.timeIntervalSince(lastHeard[ObjectIdentifier(conn)] ?? now) > limit {
            Log.sync.notice("Dropped a peer that went silent")
            let wasPaired = paired.contains(ObjectIdentifier(conn))
            conn.cancel()
            detach(conn)
            // A refused handshake can also end in silence.
            if role == .companion, !wasPaired, status != Self.wrongCode { status = Self.noAnswer }
        }
    }

    private func detach(_ conn: NWConnection) {
        guard connections.contains(where: { $0 === conn }) else { return }
        connections.removeAll { $0 === conn }
        let id = ObjectIdentifier(conn)
        lastHeard[id] = nil
        unsent[id] = nil
        paired.remove(id)
        if pttHolder == id { releasePTT() }
        peerCount = paired.count
        if role == .master {
            updateMasterStatus()
        } else {
            if !explainsFailure { status = "Reconnecting to Mac Master…" }
            lastNavSnapshot = nil
            link?.clearCompanionTelemetry()
        }
    }

    private static let wrongCode = "The pairing code doesn't match the Mac's"
    private static let noAnswer = "The Mac doesn't answer. Check the pairing code and the network"
    private var explainsFailure: Bool { status == Self.wrongCode || status == Self.noAnswer }

    private func updateMasterStatus() {
        status = peerCount == 0
            ? "Master ready on :\(listenPort) (waiting for iPad…)"
            : "Master synced (\(peerCount) companion\(peerCount == 1 ? "" : "s"))"
    }

    private func releasePTT() {
        guard pttHolder != nil else { return }
        pttHolder = nil
        atc?.endHoldPTT()
    }

    // MARK: - Connection & Framing (Newline-delimited JSON)

    private func attachConnection(_ conn: NWConnection, sendInitial: Bool) {
        connections.append(conn)
        // Allow longer than usual for the connection itself to be made.
        lastHeard[ObjectIdentifier(conn)] = Date().addingTimeInterval(6)
        conn.stateUpdateHandler = { [weak self, weak conn] state in
            Task { @MainActor [weak self, weak conn] in
                guard let self, let conn else { return }
                switch state {
                case .ready:
                    self.lastHeard[ObjectIdentifier(conn)] = Date()
                    self.paired.insert(ObjectIdentifier(conn))
                    self.peerCount = self.paired.count
                    if self.role == .master {
                        self.updateMasterStatus()
                    } else {
                        self.status = "Synced with Mac Master"
                    }
                    if sendInitial {
                        if let navSnap = self.navigator?.exportSyncSnapshot() {
                            self.lastNavSnapshot = navSnap
                            self.send(.navigator(navSnap), to: [conn])
                        }
                        if let telSnap = self.exportTelemetrySnapshot() {
                            self.lastTelemetrySnapshot = telSnap
                            self.send(.telemetry(telSnap), to: [conn])
                        }
                    }
                case .waiting(let error), .failed(let error):
                    // The handshake fails when the two codes differ.
                    if self.role == .companion, case .tls = error { self.status = Self.wrongCode }
                    Log.sync.error("Connection: \(String(describing: error), privacy: .public)")
                    if case .failed = state {
                        // Closes the socket, so that the other side hears of it.
                        conn.cancel()
                        self.detach(conn)
                    }
                case .cancelled:
                    self.detach(conn)
                default:
                    break
                }
            }
        }
        conn.start(queue: queue)
        receiveLoop(on: conn, buffer: Data())
    }

    nonisolated private func receiveLoop(on conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 131072) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            var acc = buffer
            if let data { acc.append(data) }

            while let nl = acc.firstIndex(of: 0x0A) {
                let line = Data(acc[..<nl])
                acc = Data(acc[acc.index(after: nl)...])
                if let msg = Self.decodeMessage(line) {
                    Task { @MainActor [weak self] in
                        self?.handleMessage(msg, from: conn)
                    }
                }
            }

            if isComplete || error != nil || acc.count > Self.maxMessageBytes {
                conn.cancel()
                return
            }
            self.receiveLoop(on: conn, buffer: acc)
        }
    }

    /// Far above the largest flight plan; a peer that sends more without ending the message is broken.
    nonisolated private static let maxMessageBytes = 8_000_000

    nonisolated static func encodeMessage(_ message: PanelSyncMessage) -> Data? {
        guard var data = try? JSONEncoder().encode(message) else { return nil }
        data.append(0x0A)
        return data
    }

    nonisolated static func decodeMessage(_ line: Data) -> PanelSyncMessage? {
        do {
            return try JSONDecoder().decode(PanelSyncMessage.self, from: line)
        } catch {
            Log.sync.error("Unreadable message; do both devices have the same app version?")
            return nil
        }
    }

    private func handleMessage(_ message: PanelSyncMessage, from sender: NWConnection) {
        guard connections.contains(where: { $0 === sender }) else { return }
        lastHeard[ObjectIdentifier(sender)] = Date()
        switch message {
        case .ping:
            // Answered, so that a companion can tell a quiet Master from a lost one.
            if role == .master { send(.ping, to: [sender]) }

        case .navigator(let snap):
            guard role == .companion, let navigator else { return }
            // An edit not sent yet wins over what is arriving: the Master answers it with the result.
            if sendCompanionEdit() { return }
            navigator.applySyncSnapshot(snap)
            lastNavSnapshot = navigator.exportSyncSnapshot()

        case .navigatorEdit(let edit, let base):
            guard role == .master, let navigator else { return }
            navigator.applySyncSnapshot(navigator.exportSyncSnapshot().applying(edit: edit, base: base))
            let result = navigator.exportSyncSnapshot()
            lastNavSnapshot = result
            send(.navigator(result), to: connections)

        case .telemetry(let tel):
            guard role == .companion else { return }
            link?.applyCompanionTelemetry(
                values: tel.values,
                isLive: tel.isLive,
                traffic: tel.traffic,
                gfc: tel.gfc,
                endpoint: tel.endpoint.isEmpty ? "Synced via Mac Master" : "Mac Master → \(tel.endpoint)",
                identUntil: tel.identUntil
            )

        case .command(let cmd):
            guard role == .master else { return }
            link?.press(cmd)
            broadcastTelemetryNow()

        case .setDataRef(let ref, let val):
            guard role == .master else { return }
            link?.set(ref, to: val)
            broadcastTelemetryNow()

        case .levelFlight:
            guard role == .master else { return }
            link?.levelFlight()
            broadcastTelemetryNow()

        case .nudge(let dir):
            guard role == .master else { return }
            link?.nudge(dir)
            broadcastTelemetryNow()

        case .toggleTrackMode:
            guard role == .master else { return }
            link?.toggleTrackMode()
            broadcastTelemetryNow()

        case .toggleESP:
            guard role == .master else { return }
            link?.toggleESP()
            broadcastTelemetryNow()

        case .setESPInterrupted(let interrupted):
            guard role == .master else { return }
            link?.setESPInterrupted(interrupted)
            broadcastTelemetryNow()

        case .toggleVFR:
            guard role == .master else { return }
            link?.toggleVFRSquawk()
            broadcastTelemetryNow()

        case .atc(let snap):
            guard role == .companion else { return }
            atc?.applySyncSnapshot(snap)

        case .pttPress:
            guard role == .master else { return }
            pttHolder = atc?.isListeningMic == true ? nil : ObjectIdentifier(sender)
            atc?.handlePTTPress()

        case .pttBegin:
            guard role == .master else { return }
            pttHolder = ObjectIdentifier(sender)
            atc?.beginHoldPTT()

        case .pttEnd:
            guard role == .master else { return }
            pttHolder = nil
            atc?.endHoldPTT()

        case .syncGeminiAPIKey(let key):
            atc?.saveGeminiAPIKey(key)

        case .syncProviderAPIKeys(let provider, let key, let elevenLabsKey):
            if let id = AIProviderID(rawValue: provider) {
                atc?.aiProvider = id
                atc?.saveProviderAPIKey(key, provider: id)
            } else {
                atc?.saveGeminiAPIKey(key)
            }
            if let elevenLabsKey, !elevenLabsKey.isEmpty {
                atc?.saveElevenLabsAPIKey(elevenLabsKey)
            }
        }
    }

    // MARK: - Periodic Broadcasts

    private func startSnapshotPoller() {
        pollTimer?.invalidate()
        // A companion has nothing to compare its edits with until the Master's state arrives.
        lastNavSnapshot = role == .master ? navigator?.exportSyncSnapshot() : nil
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkAndBroadcastNavigator() }
        }
    }

    private func startTelemetryBroadcaster() {
        telemetryTimer?.invalidate()
        telemetryTimer = Timer.scheduledTimer(withTimeInterval: 0.10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkAndBroadcastTelemetry() }
        }
    }

    private func checkAndBroadcastNavigator() {
        guard !connections.isEmpty else { return }
        if role == .companion {
            sendCompanionEdit()
            return
        }
        dropSilentPeers(after: 10)
        guard let snap = navigator?.exportSyncSnapshot(), snap != lastNavSnapshot else { return }
        lastNavSnapshot = snap
        send(.navigator(snap), to: connections)
    }

    /// Sends what the pilot changed on this device since the last state from the Master.
    @discardableResult
    private func sendCompanionEdit() -> Bool {
        guard let base = lastNavSnapshot, let snap = navigator?.exportSyncSnapshot(), snap != base else { return false }
        lastNavSnapshot = snap
        sendToMaster(.navigatorEdit(snap, base: base))
        return true
    }

    private func exportTelemetrySnapshot() -> TelemetrySyncSnapshot? {
        guard let link else { return nil }
        return TelemetrySyncSnapshot(
            isLive: link.isLive,
            values: link.values,
            traffic: link.traffic,
            gfc: link.gfcStatus,
            endpoint: link.session.connectedEndpoint,
            identUntil: link.identUntil
        )
    }

    private func checkAndBroadcastTelemetry() {
        guard role == .master, !connections.isEmpty,
              let snap = exportTelemetrySnapshot(),
              snap != lastTelemetrySnapshot else { return }
        lastTelemetrySnapshot = snap
        send(.telemetry(snap), to: connections)
    }

    private func broadcastTelemetryNow() {
        guard role == .master, !connections.isEmpty,
              let snap = exportTelemetrySnapshot() else { return }
        lastTelemetrySnapshot = snap
        send(.telemetry(snap), to: connections)
    }

    private func sendToMaster(_ message: PanelSyncMessage) {
        guard role == .companion, !connections.isEmpty else { return }
        send(message, to: connections)
    }

    /// Sends the active provider key, and the ElevenLabs key when present, over the encrypted pairing session.
    func shareActiveProviderKeysWithPeers() -> Bool {
        guard !paired.isEmpty else { return false }
        let provider = atc?.aiProvider ?? .gemini
        guard let key = ProviderKeychain.load(provider.keySlot), !key.isEmpty else { return false }
        let eleven = ProviderKeychain.load(.elevenlabs)
        send(.syncProviderAPIKeys(provider: provider.rawValue, key: key, elevenLabsKey: eleven), to: connections)
        if provider == .gemini {
            send(.syncGeminiAPIKey(key), to: connections)
        }
        return true
    }

    private func send(_ message: PanelSyncMessage, to targets: [NWConnection]) {
        guard !targets.isEmpty else { return }
        var eligible: [(NWConnection, ObjectIdentifier)] = []
        for conn in targets {
            let id = ObjectIdentifier(conn)
            // Telemetry is only worth having fresh: on slow Wi-Fi, skip it instead of queueing it up.
            if case .telemetry = message, unsent[id, default: 0] > 200_000 {
                lastTelemetrySnapshot = nil
                continue
            }
            eligible.append((conn, id))
        }
        guard !eligible.isEmpty else { return }
        let enc = self.encoder
        queue.async { [weak self] in
            guard var data = try? enc.encode(message) else { return }
            data.append(0x0A)
            let byteCount = data.count
            Task { @MainActor [weak self] in
                guard let self else { return }
                for (_, id) in eligible {
                    self.unsent[id, default: 0] += byteCount
                }
            }
            for (conn, id) in eligible {
                conn.send(content: data, completion: .contentProcessed { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, let bytes = self.unsent[id] else { return }
                        self.unsent[id] = max(0, bytes - byteCount)
                    }
                })
            }
        }
    }
}
