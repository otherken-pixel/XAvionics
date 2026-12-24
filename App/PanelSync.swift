import Foundation
import Network

/// Synced flight plan & navigator state exchanged between Mac (Master) and iPad (Companion).
struct NavigatorSyncSnapshot: Codable, Equatable {
    let plan: [Waypoint]
    let active: Int?
    let offPlan: Waypoint?
    let obsCourse: Double?
    let suspended: Bool
    let isVectored: Bool
    let offsetMiles: Double
    let vnavOn: Bool
    let vnavAngle: Double
    let tempCompEnabled: Bool
    let destTempC: Double?
    let destination: String
    let pendingImports: [ImportedFlightPlan]
}

/// Multi-device Bonjour/TCP sync so a Mac (PFD + MFD) and an iPad (touchscreen GTN 650Xi)
/// share one live flight plan, procedures, OBS, VNAV, and ForeFlight imports in real time.
@MainActor
final class PanelSync: ObservableObject {
    enum Role: String, CaseIterable {
        case solo = "Solo (Off)"
        case master = "Master (Drives X-Plane GPS)"
        case companion = "Companion (Syncs to Master)"
    }

    @Published var role: Role {
        didSet {
            UserDefaults.standard.set(role.rawValue, forKey: "panelSyncRole")
            restart()
        }
    }
    @Published private(set) var status = "Off"
    @Published private(set) var peerCount = 0

    private weak var navigator: Navigator?
    private let queue = DispatchQueue(label: "com.xavionics.panelsync", qos: .userInitiated)
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var connections: [NWConnection] = []
    private var pollTimer: Timer?
    private var lastSnapshot: NavigatorSyncSnapshot?
    private var suppressOutboundUntil: Date = .distantPast

    private static let bonjourType = "_xavionics._tcp"

    init() {
        let raw = UserDefaults.standard.string(forKey: "panelSyncRole") ?? Role.solo.rawValue
        role = Role(rawValue: raw) ?? .solo
    }

    func start(navigator: Navigator) {
        self.navigator = navigator
        restart()
    }

    func restart() {
        stop()
        navigator?.isCompanionSlave = (role == .companion)
        switch role {
        case .solo:
            status = "Off (Solo)"
        case .master:
            startMaster()
        case .companion:
            startCompanion()
        }
    }

    func stop() {
        pollTimer?.invalidate(); pollTimer = nil
        listener?.cancel(); listener = nil
        browser?.cancel(); browser = nil
        for c in connections { c.cancel() }
        connections.removeAll()
        peerCount = 0
        status = "Off"
    }

    // MARK: - Master (Listener)

    private func startMaster() {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params) else {
            status = "Failed to start sync listener"
            return
        }
        l.service = NWListener.Service(name: "XAVIONICS Master", type: Self.bonjourType)
        l.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready: self.status = "Master ready (waiting for iPhone Duo / iPad…)"
                case .failed(let err): self.status = "Master error: \(err.localizedDescription)"
                default: break
                }
            }
        }
        l.newConnectionHandler = { [weak self] conn in
            Task { @MainActor [weak self] in self?.attachConnection(conn, sendInitial: true) }
        }
        listener = l
        l.start(queue: queue)
        startSnapshotPoller()
    }

    // MARK: - Companion (Browser)

    private func startCompanion() {
        status = "Searching for XAVIONICS Master…"
        let b = NWBrowser(for: .bonjour(type: Self.bonjourType, domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                guard let self, self.connections.isEmpty, let first = results.first else { return }
                self.status = "Connecting to Master…"
                let conn = NWConnection(to: first.endpoint, using: .tcp)
                self.attachConnection(conn, sendInitial: false)
            }
        }
        browser = b
        b.start(queue: queue)
        startSnapshotPoller()
    }

    // MARK: - Connection & Framing (Newline-delimited JSON)

    private func attachConnection(_ conn: NWConnection, sendInitial: Bool) {
        connections.append(conn)
        conn.stateUpdateHandler = { [weak self, weak conn] state in
            Task { @MainActor [weak self, weak conn] in
                guard let self, let conn else { return }
                switch state {
                case .ready:
                    self.peerCount = self.connections.count
                    self.status = self.role == .master
                        ? "Master synced (\(self.peerCount) companion\(self.peerCount == 1 ? "" : "s"))"
                        : "Synced with Master"
                    if sendInitial, let snap = self.navigator?.exportSyncSnapshot() {
                        self.lastSnapshot = snap
                        self.send(snap, to: [conn])
                    }
                case .failed, .cancelled:
                    self.connections.removeAll { $0 === conn }
                    self.peerCount = self.connections.count
                    if self.connections.isEmpty {
                        self.status = self.role == .master ? "Master ready (waiting for iPad…)" : "Searching for Master…"
                    }
                default:
                    break
                }
            }
        }
        conn.start(queue: queue)
        receiveLoop(on: conn, buffer: Data())
    }

    nonisolated private func receiveLoop(on conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            var acc = buffer
            if let data { acc.append(data) }

            while let nl = acc.firstIndex(of: 0x0A) {
                let line = acc[..<nl]
                acc = Data(acc[acc.index(after: nl)...])
                if let snap = try? JSONDecoder().decode(NavigatorSyncSnapshot.self, from: line) {
                    Task { @MainActor [weak self] in
                        self?.receiveSnapshot(snap, from: conn)
                    }
                }
            }

            if isComplete || error != nil {
                conn.cancel()
                return
            }
            self.receiveLoop(on: conn, buffer: acc)
        }
    }

    private func receiveSnapshot(_ snap: NavigatorSyncSnapshot, from sender: NWConnection) {
        guard let navigator else { return }
        if snap == lastSnapshot { return }
        suppressOutboundUntil = Date().addingTimeInterval(0.6)
        lastSnapshot = snap
        navigator.applySyncSnapshot(snap)
        // If Master received an edit from a Companion, fan it out to any other Companions.
        if role == .master {
            let others = connections.filter { $0 !== sender }
            if !others.isEmpty { send(snap, to: others) }
        }
    }

    private func startSnapshotPoller() {
        pollTimer?.invalidate()
        lastSnapshot = navigator?.exportSyncSnapshot()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkAndBroadcast() }
        }
    }

    private func checkAndBroadcast() {
        guard !connections.isEmpty, Date() > suppressOutboundUntil,
              let snap = navigator?.exportSyncSnapshot(),
              snap != lastSnapshot else { return }
        lastSnapshot = snap
        send(snap, to: connections)
    }

    private func send(_ snap: NavigatorSyncSnapshot, to targets: [NWConnection]) {
        guard var data = try? JSONEncoder().encode(snap) else { return }
        data.append(0x0A)
        for conn in targets {
            conn.send(content: data, completion: .contentProcessed { _ in })
        }
    }
}
