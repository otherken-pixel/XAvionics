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

    @Published private(set) var isBridgeConnected = false
    @Published private(set) var status = "Waiting for X-Plane FMS Bridge (optional)"
    @Published private(set) var lastSyncAt: Date?

    private weak var navigator: Navigator?
    private weak var link: XPlaneLink?
    private var socketFD: Int32 = -1
    private var reader: DispatchSourceRead?
    private var pollTimer: Timer?
    private var lastHeard = Date.distantPast
    private var bridgeAddress: sockaddr_in?
    private var lastSyncedSignature = ""
    private var suppressOutboundUntil = Date.distantPast

    func start(navigator: Navigator, link: XPlaneLink) {
        self.navigator = navigator
        self.link = link
        stop()

        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }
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
            return
        }

        socketFD = fd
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

    /// Manually pushes the active XAvionics flight plan to X-Plane's G1000 now.
    func pushActivePlanNow() {
        guard let navigator, !navigator.isCompanionSlave else { return }
        let pkt = Self.makeOutboundPacket(plan: navigator.plan, active: navigator.active)
        lastSyncedSignature = Self.signature(of: pkt)
        sendPacket(pkt)
        lastSyncAt = Date()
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

    nonisolated static func makeOutboundPacket(plan: [Waypoint], active: Int?) -> XPlaneFMSPacket {
        let wpts: [XPlaneFMSWaypoint] = plan.filter { $0.leg?.missed != true }.map { wp in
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
        return XPlaneFMSPacket(op: "set_plan", active: active, waypoints: wpts)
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
            let data = Data(buffer[0..<count])
            guard let pkt = try? JSONDecoder().decode(XPlaneFMSPacket.self, from: data) else { continue }

            lastHeard = Date()
            var replyAddr = sender
            replyAddr.sin_port = in_port_t(Self.xplaneBridgePort).bigEndian
            bridgeAddress = replyAddr

            if !isBridgeConnected {
                isBridgeConnected = true
                navigator?.fmsBridgeConnected = true
                status = "2-Way G1000 FMS Bridge Connected"
            }

            if pkt.op == "xp_plan" {
                applyIncomingXPlanePlan(pkt)
            }
        }
    }

    private func applyIncomingXPlanePlan(_ pkt: XPlaneFMSPacket) {
        guard let navigator, !navigator.isCompanionSlave else { return }
        let sig = Self.signature(of: pkt)
        guard sig != lastSyncedSignature else { return }
        lastSyncedSignature = sig
        suppressOutboundUntil = Date().addingTimeInterval(1.5)

        if pkt.waypoints.isEmpty {
            if !navigator.plan.isEmpty {
                navigator.clear()
                lastSyncAt = Date()
            }
            return
        }

        let resolved: [Waypoint] = pkt.waypoints.map { item in
            let coord = GeoPoint(lat: item.lat, lon: item.lon)
            if !item.ident.isEmpty,
               let match = navigator.database.find(item.ident, near: coord).first,
               match.point.distance(to: coord) < 5.0 {
                var wp = match
                if item.alt > 0 { wp.target = item.alt }
                return wp
            }
            let typeCode: String = switch item.type {
            case 1: "A"
            case 2: "N"
            case 3: "V"
            case 11: "F"
            default: "U"
            }
            var wp = Waypoint(ident: item.ident, type: typeCode, lat: item.lat, lon: item.lon, region: "")
            if item.alt > 0 { wp.target = item.alt }
            return wp
        }

        navigator.applySyncedXPlanePlan(resolved, activeIndex: pkt.active)
        lastSyncAt = Date()
        status = "Synced from X-Plane (\(resolved.count) wpts)"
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

        guard alive, let navigator, !navigator.isCompanionSlave,
              !(link?.isBench ?? false), now > suppressOutboundUntil else { return }

        let pkt = Self.makeOutboundPacket(plan: navigator.plan, active: navigator.active)
        let sig = Self.signature(of: pkt)
        if sig != lastSyncedSignature {
            lastSyncedSignature = sig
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
            let savedHost = UserDefaults.standard.string(forKey: "host") ?? ""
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
