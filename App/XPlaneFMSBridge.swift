import Foundation
import Darwin

/// Compact waypoint representation exchanged with `tools/XAvionics_FMS_Bridge.lua` over UDP.
struct XPlaneFMSWaypoint: Codable, Equatable {
    let ident: String
    /// X-Plane nav type: 1=Airport, 2=NDB, 3=VOR, 11=Fix, 28=LatLon
    let type: Int
    let lat: Double
    let lon: Double
    let alt: Double
}

struct XPlaneFMSPacket: Codable, Equatable {
    /// "xp_plan" (X-Plane -> XAvionics), "set_plan" (XAvionics -> X-Plane), or "hello" (heartbeat)
    let op: String
    let active: Int?
    let waypoints: [XPlaneFMSWaypoint]
    let token: String?

    init(op: String, active: Int?, waypoints: [XPlaneFMSWaypoint], token: String? = nil) {
        self.op = op
        self.active = active
        self.waypoints = waypoints
        self.token = token
    }

    var hasValidWaypoints: Bool {
        waypoints.count <= XPlaneFMSBridge.maxWaypoints && waypoints.allSatisfy { wp in
            wp.lat.isFinite && (-90.0...90.0).contains(wp.lat)
                && wp.lon.isFinite && (-180.0...180.0).contains(wp.lon)
                && wp.alt.isFinite
        }
    }
}

/// What to do with a plan that arrives from X-Plane. The pilot's own plan is never cleared or
/// replaced without a review: X-Plane also reports an empty plan when it starts or loads an aircraft.
enum FMSInboundAction: Equatable {
    /// Keep our plan, and send it to X-Plane when `push` is set.
    case keepOurs(push: Bool)
    /// The same route: only the leg being flown changed.
    case followLeg(Int?)
    /// X-Plane edited a route the two sides shared, or we had none.
    case adopt
    /// The two plans were never the same: queue X-Plane's for the pilot to review.
    case queueForReview

    static func decide(_ packet: XPlaneFMSPacket, ours: XPlaneFMSPacket, inSync: Bool) -> FMSInboundAction {
        if packet.waypoints.isEmpty { return .keepOurs(push: !inSync && !ours.waypoints.isEmpty) }
        if packet.isSameRoute(as: ours) {
            return inSync ? .followLeg(packet.active) : .keepOurs(push: packet.active != ours.active)
        }
        if ours.waypoints.isEmpty || inSync { return .adopt }
        return .queueForReview
    }
}

extension XPlaneFMSPacket {
    /// Compares positions, because X-Plane stores them as floats and may rename a lat/lon entry.
    func isSameRoute(as other: XPlaneFMSPacket) -> Bool {
        waypoints.count == other.waypoints.count
            && zip(waypoints, other.waypoints).allSatisfy { $0.isSamePlace(as: $1.lat, $1.lon) }
    }
}

extension XPlaneFMSWaypoint {
    func isSamePlace(as lat: Double, _ lon: Double) -> Bool {
        GeoPoint(lat: self.lat, lon: self.lon).distance(to: GeoPoint(lat: lat, lon: lon)) < 0.1
    }
}

/// Real-time 2-way UDP Flight Plan Bridge between XAvionics and X-Plane 12's G1000/FMS
/// (via the drop-in `tools/XAvionics_FMS_Bridge.lua` FlyWithLua script).
/// - Receives live G1000 flight plans on UDP port 49105 and loads them into `Navigator`.
/// - Pushes XAvionics flight plan edits/imports to X-Plane host UDP port 49106 so the exact
///   magenta route appears live on X-Plane's G1000 MFD/PFD.
@MainActor
final class XPlaneFMSBridge: ObservableObject {
    static let listenPort: UInt16 = 49105
    static let xplaneBridgePort: UInt16 = 49106
    static let maxWaypoints = 200

    @Published private(set) var isBridgeConnected = false
    @Published private(set) var status = "Waiting for X-Plane FMS Bridge (optional)"
    @Published private(set) var lastSyncAt: Date?
    /// Optional shared token matching `AUTH_TOKEN` in `XAvionics_FMS_Bridge.lua`.
    @Published var authToken: String = ""

    private weak var navigator: Navigator?
    private weak var link: XPlaneLink?
    private var socketFD: Int32 = -1
    private var reader: DispatchSourceRead?
    private var pollTimer: Timer?
    private var lastHeard = Date.distantPast
    private var bridgeAddress: sockaddr_in?
    private var lastSyncedSignature = ""
    private var suppressOutboundUntil = Date.distantPast
    /// X-Plane's plan has been seen since the bridge connected, so the two sides have been compared.
    private var hasComparedPlans = false
    /// Both sides hold the same route, so a change in X-Plane is an edit of ours.
    private var inSync = false
    private var connectedAt = Date.distantPast
    private var lastProbe = Date.distantPast

    func start(navigator: Navigator, link: XPlaneLink) {
        self.navigator = navigator
        self.link = link
        stop()

        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else {
            status = "FMS Bridge socket failed (port \(Self.listenPort))"
            return
        }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(Self.listenPort).bigEndian
        addr.sin_addr.s_addr = INADDR_ANY.bigEndian
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            close(fd)
            status = "FMS Bridge bind failed (port \(Self.listenPort))"
            return
        }

        socketFD = fd
        status = "Waiting for X-Plane FMS Bridge (optional)"
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.receive() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        reader = source

        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func stop() {
        pollTimer?.invalidate(); pollTimer = nil
        reader?.cancel(); reader = nil
        socketFD = -1
        isBridgeConnected = false
    }

    func restart() {
        guard let navigator, let link else { return }
        start(navigator: navigator, link: link)
    }

    /// Manually pushes the active XAvionics flight plan to X-Plane's G1000 now.
    func pushActivePlanNow() {
        guard let navigator, !navigator.isCompanionSlave else { return }
        let pkt = Self.makeOutboundPacket(plan: navigator.plan, active: navigator.active, token: outboundToken)
        lastSyncedSignature = Self.signature(of: pkt)
        hasComparedPlans = true
        inSync = true
        sendPacket(pkt)
        lastSyncAt = Date()
    }

    private var outboundToken: String? {
        let trimmed = authToken.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Exports the active XAvionics flight plan as an X-Plane v1100 `.fms` file into Documents.
    @discardableResult
    func exportActivePlanToFMSFile() -> URL? {
        guard let navigator, !navigator.plan.isEmpty else { return nil }
        let content = FlightPlanImport.xplaneFMSString(from: navigator.plan)
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        let url = docs.appendingPathComponent("XAVIONICS_ACTIVE.fms")
        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
            status = "Exported \(url.lastPathComponent)"
            return url
        } catch {
            status = "Export failed: \(error.localizedDescription)"
            return nil
        }
    }

    // MARK: - Wire Encoding / Signature

    nonisolated static func makeOutboundPacket(plan: [Waypoint], active: Int?, token: String? = nil) -> XPlaneFMSPacket {
        let wpts: [XPlaneFMSWaypoint] = plan.filter { $0.leg?.missed != true }.prefix(maxWaypoints).map { wp in
            let xpType: Int = switch wp.type {
            case "A": 1
            case "N": 2
            case "V": 3
            case "F": 11
            default:  28
            }
            return XPlaneFMSWaypoint(
                ident: wp.ident,
                type: xpType,
                lat: wp.lat,
                lon: wp.lon,
                alt: wp.target ?? wp.leg?.altitude ?? 0
            )
        }
        // Missed approach legs are not sent, so an index past them means "at the last leg we sent".
        let index = active.flatMap { index -> Int? in
            guard !wpts.isEmpty else { return nil }
            return min(plan.prefix(index).filter { $0.leg?.missed != true }.count, wpts.count - 1)
        }
        return XPlaneFMSPacket(op: "set_plan", active: index, waypoints: wpts, token: token)
    }

    nonisolated static func signature(of pkt: XPlaneFMSPacket) -> String {
        let ids = pkt.waypoints.map { String(format: "%@:%.3f,%.3f", $0.ident, $0.lat, $0.lon) }.joined(separator: "|")
        return "\(pkt.active ?? -1)#\(ids)"
    }

    // MARK: - Receive & Tick

    private func receive() {
        var buffer = [UInt8](repeating: 0, count: 16384)
        var sender = sockaddr_in()
        var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)

        while socketFD >= 0 {
            let count = withUnsafeMutablePointer(to: &sender) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(socketFD, &buffer, buffer.count, 0, $0, &senderLen)
                }
            }
            if count <= 0 { break }
            var ipBuffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &sender.sin_addr, &ipBuffer, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
            let ip = String(cString: ipBuffer)
            guard link?.isXPlaneHost(ip) == true else {
                // Anyone on the network could otherwise change the flight plan.
                if !isBridgeConnected { status = "Ignored \(ip): enter it as the X-Plane host to allow it" }
                continue
            }
            let data = Data(buffer[0..<count])
            guard let pkt = try? JSONDecoder().decode(XPlaneFMSPacket.self, from: data) else { continue }
            guard pkt.hasValidWaypoints else { continue }
            if let expectedToken = outboundToken {
                guard let receivedToken = pkt.token,
                      PairingCode.constantTimeEqual(receivedToken, expectedToken) else {
                    if !isBridgeConnected { status = "Ignored FMS packet: invalid auth token" }
                    continue
                }
            }

            lastHeard = Date()
            var replyAddr = sender
            replyAddr.sin_port = in_port_t(Self.xplaneBridgePort).bigEndian
            bridgeAddress = replyAddr

            if !isBridgeConnected {
                isBridgeConnected = true
                hasComparedPlans = false
                inSync = false
                connectedAt = Date()
                if pkt.op != "xp_plan" { requestPlan() }
                navigator?.fmsBridgeConnected = true
                status = "2-Way G1000 FMS Bridge Connected"
            }

            if pkt.op == "xp_plan" {
                applyIncomingXPlanePlan(pkt)
            }
        }
    }

    private func applyIncomingXPlanePlan(_ pkt: XPlaneFMSPacket) {
        guard let navigator, !navigator.isCompanionSlave, !(link?.isBench ?? false) else { return }
        let ours = Self.makeOutboundPacket(plan: navigator.plan, active: navigator.active)
        let action = FMSInboundAction.decide(pkt, ours: ours, inSync: inSync)
        hasComparedPlans = true
        suppressOutboundUntil = Date().addingTimeInterval(1.5)

        switch action {
        case .keepOurs(let push):
            if push {
                pushActivePlanNow()
                status = "Pushed to X-Plane (\(ours.waypoints.count) wpts)"
            } else {
                inSync = !pkt.waypoints.isEmpty
                // Not sent back at once: the pilot may have cleared X-Plane's plan on purpose.
                lastSyncedSignature = Self.signature(of: ours)
                if pkt.waypoints.isEmpty && !ours.waypoints.isEmpty {
                    status = "X-Plane's plan is empty: kept yours"
                }
            }
        case .followLeg(let index):
            if let index { navigator.followXPlaneLeg(sentIndex: index) }
            lastSyncedSignature = currentSignature(navigator)
        case .adopt:
            navigator.applySyncedXPlanePlan(pkt.waypoints, activeIndex: pkt.active)
            inSync = true
            lastSyncedSignature = currentSignature(navigator)
            lastSyncAt = Date()
            status = "Synced from X-Plane (\(pkt.waypoints.count) wpts)"
        case .queueForReview:
            navigator.queueXPlanePlanForReview(pkt.waypoints)
            lastSyncedSignature = Self.signature(of: ours)
            status = "X-Plane has a different plan: review it in Flight Stream imports"
        }
    }

    private func currentSignature(_ navigator: Navigator) -> String {
        Self.signature(of: Self.makeOutboundPacket(plan: navigator.plan, active: navigator.active))
    }

    /// Asks the script for X-Plane's plan, so the two can be compared before either is changed.
    private func requestPlan() {
        sendPacket(XPlaneFMSPacket(op: "get_plan", active: nil, waypoints: [], token: outboundToken))
    }

    private func tick() {
        let now = Date()
        let alive = now.timeIntervalSince(lastHeard) < 10.0
        if alive != isBridgeConnected {
            isBridgeConnected = alive
            navigator?.fmsBridgeConnected = alive
            if !alive {
                status = "Waiting for X-Plane FMS Bridge (optional)"
            }
        }

        if !alive, let link, link.isLive, !link.isBench, now.timeIntervalSince(lastProbe) > 5 {
            // The script answers whoever wrote to it last, so it has to hear from us first.
            lastProbe = now
            bridgeAddress = nil
            requestPlan()
        }

        guard alive, let navigator, !navigator.isCompanionSlave,
              !(link?.isBench ?? false), now > suppressOutboundUntil else { return }

        let pkt = Self.makeOutboundPacket(plan: navigator.plan, active: navigator.active, token: outboundToken)
        if !hasComparedPlans {
            // Scripts from before "get_plan" never answer; after a while, send ours if there is one.
            guard now.timeIntervalSince(connectedAt) > 6, !pkt.waypoints.isEmpty else { return }
            hasComparedPlans = true
        }
        let sig = Self.signature(of: pkt)
        if sig != lastSyncedSignature {
            lastSyncedSignature = sig
            inSync = true
            sendPacket(pkt)
            lastSyncAt = now
            status = "Pushed to X-Plane (\(pkt.waypoints.count) wpts)"
        }
    }

    private func sendPacket(_ pkt: XPlaneFMSPacket) {
        guard socketFD >= 0, let data = try? JSONEncoder().encode(pkt) else { return }
        var target: sockaddr_in
        if let bridgeAddress {
            target = bridgeAddress
        } else {
            let savedHost = UserDefaults.standard.string(forKey: SettingKey.host) ?? ""
            let (parsedHost, _) = XPlaneLink.parseHostPort(savedHost)
            let ip = parsedHost.isEmpty ? (link?.discoveredHost ?? "127.0.0.1") : parsedHost
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = in_port_t(Self.xplaneBridgePort).bigEndian
            guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { return }
            target = addr
        }

        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            withUnsafePointer(to: &target) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    _ = sendto(socketFD, base, data.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }
}
