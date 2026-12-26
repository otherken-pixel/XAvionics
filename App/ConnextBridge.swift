import Foundation
import Network
import UIKit
import CoreImage
import Darwin

/// Simulates a Garmin Flight Stream 510 / Connext wireless gateway:
/// 1. Local Wi-Fi HTTP + Bonjour bridge (:8765) for 1-tap iPhone Shortcuts & mobile web drop page
/// 2. Universal Clipboard watcher (copy in ForeFlight on iPhone -> instant GTN import on Mac)
/// 3. Optional GDL90 + ForeFlight AHRS UDP broadcaster (port 4000) for live ownship/traffic in ForeFlight
@MainActor
final class ConnextBridge: ObservableObject {
    @Published private(set) var isListening = false
    @Published private(set) var listenPort: UInt16 = 8765
    @Published private(set) var localIP: String?
    @Published private(set) var lastStatus = "Off"
    @Published private(set) var lastReceivedAt: Date?
    @Published private(set) var gdl90PacketsSent = 0

    /// Off until the pilot asks for it: it opens a port to everyone on the network.
    @Published var wifiBridgeEnabled: Bool {
        didSet {
            UserDefaults.standard.set(wifiBridgeEnabled, forKey: "connextWifiBridgeEnabled")
            guard wifiBridgeEnabled != oldValue else { return }
            if wifiBridgeEnabled { startHTTPListener(preferredPort: 8765) } else { stopHTTPListener() }
        }
    }
    /// Ephemeral, rotatable token embedded in the QR code fragment; requests without it are refused.
    @Published private(set) var accessCode = PairingCode.generate()

    func rotateAccessCode() {
        accessCode = PairingCode.generate()
    }

    @Published var watchClipboard: Bool {
        didSet { UserDefaults.standard.set(watchClipboard, forKey: "connextClipboardWatch") }
    }
    @Published var gdl90Enabled: Bool {
        didSet {
            UserDefaults.standard.set(gdl90Enabled, forKey: "connextGdl90Enabled")
            updateGDL90Timer()
        }
    }
    @Published var gdl90Host: String {
        didSet { UserDefaults.standard.set(gdl90Host, forKey: "connextGdl90Host") }
    }

    var bridgeURLString: String? {
        guard isListening, let ip = localIP else { return nil }
        return "http://\(ip):\(listenPort)/#k=\(accessCode)"
    }

    private static let maxHTTPConnections = 8
    private static let maxHTTPBodyBytes = 512_000

    private weak var navigator: Navigator?
    private weak var link: XPlaneLink?
    private var listener: NWListener?
    private let networkQueue = DispatchQueue(label: "com.xplaneavionics.connext", qos: .utility)
    nonisolated(unsafe) private var activeHTTPConnections = 0

    private var clipboardTimer: Timer?
    private var lastChangeCount = UIPasteboard.general.changeCount
    private var ignoredClipboardText: String?

    private var gdl90Timer: Timer?
    nonisolated(unsafe) private var gdl90Socket: Int32 = -1
    private var gdl90TickCount = 0
    nonisolated(unsafe) private var pendingGDL90Packets = 0
    nonisolated(unsafe) private var lastGDL90PublishedAt: CFAbsoluteTime = 0

    init() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "connextAccessCode")
        if defaults.object(forKey: "connextClipboardWatch") == nil {
            // Default ON on Mac (Universal Clipboard from iPhone ForeFlight), OFF on iPad to avoid iOS paste prompts.
            watchClipboard = ProcessInfo.processInfo.isiOSAppOnMac
        } else {
            watchClipboard = defaults.bool(forKey: "connextClipboardWatch")
        }
        wifiBridgeEnabled = defaults.bool(forKey: "connextWifiBridgeEnabled")
        gdl90Enabled = defaults.bool(forKey: "connextGdl90Enabled")
        gdl90Host = defaults.string(forKey: "connextGdl90Host") ?? "255.255.255.255"
    }

    func start(navigator: Navigator, link: XPlaneLink) {
        self.navigator = navigator
        self.link = link
        refreshLocalIP()
        if wifiBridgeEnabled { startHTTPListener(preferredPort: 8765) }
        startClipboardWatcher()
        updateGDL90Timer()
    }

    func stop() {
        stopHTTPListener()
        clipboardTimer?.invalidate()
        clipboardTimer = nil
        gdl90Timer?.invalidate()
        gdl90Timer = nil
        networkQueue.async { [weak self] in
            self?.closeGDL90SocketOnQueue()
        }
    }

    /// Call when our own app copies a route to ForeFlight so we don't re-import our own clipboard text.
    func ignoreOwnClipboardCopy(_ text: String) {
        ignoredClipboardText = text
        lastChangeCount = UIPasteboard.general.changeCount
    }

    /// Manually check clipboard now (also useful on iPad via an explicit "Import from Clipboard" tap).
    @discardableResult
    func importFromClipboardNow(strict: Bool = false) -> Bool {
        guard let navigator, let text = UIPasteboard.general.string else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ignoredClipboardText else { return false }
        if strict && !FlightPlanImport.looksLikeFlightPlan(trimmed, database: navigator.database) {
            return false
        }
        if navigator.receiveImportedText(trimmed, source: "ForeFlight (Clipboard)") != nil {
            ignoredClipboardText = trimmed
            lastReceivedAt = Date()
            lastStatus = "Imported from Clipboard"
            return true
        }
        return false
    }

    func handleIncomingFile(_ url: URL) {
        guard let navigator else { return }
        if navigator.receiveImportedFile(url) != nil {
            lastReceivedAt = Date()
            lastStatus = "Imported \(url.lastPathComponent)"
        }
    }

    // MARK: - Universal Clipboard Watcher

    private func startClipboardWatcher() {
        clipboardTimer?.invalidate()
        lastChangeCount = UIPasteboard.general.changeCount
        clipboardTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollClipboard() }
        }
    }

    private func pollClipboard() {
        guard watchClipboard, let navigator, !navigator.database.isEmpty else { return }
        let count = UIPasteboard.general.changeCount
        guard count != lastChangeCount else { return }
        lastChangeCount = count
        guard UIPasteboard.general.hasStrings else { return }
        _ = importFromClipboardNow(strict: true)
    }

    // MARK: - Local Wi-Fi HTTP + Bonjour Bridge

    private func stopHTTPListener() {
        listener?.cancel()
        listener = nil
        isListening = false
        lastStatus = "Off"
        rotateAccessCode()
    }

    private func startHTTPListener(preferredPort: UInt16) {
        listener?.cancel()
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let nwPort = NWEndpoint.Port(rawValue: preferredPort)
        guard let newListener = try? (nwPort.map { try NWListener(using: params, on: $0) } ?? NWListener(using: params)) else {
            if preferredPort != 0 { startHTTPListener(preferredPort: 0) }
            return
        }
        newListener.service = NWListener.Service(name: "Flight Stream 510 (Sim)", type: "_http._tcp")
        newListener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self, self.listener === newListener else { return }
                switch state {
                case .ready:
                    self.isListening = true
                    self.listenPort = newListener.port?.rawValue ?? preferredPort
                    self.refreshLocalIP()
                    self.lastStatus = "Ready on port \(self.listenPort)"
                case .failed(let error):
                    self.isListening = false
                    self.lastStatus = "Listener error: \(error.localizedDescription)"
                    if preferredPort != 0 {
                        self.startHTTPListener(preferredPort: 0)
                    }
                default:
                    break
                }
            }
        }
        newListener.newConnectionHandler = { [weak self] connection in
            self?.handleHTTPConnection(connection)
        }
        listener = newListener
        newListener.start(queue: networkQueue)
    }

    nonisolated private func handleHTTPConnection(_ connection: NWConnection) {
        if activeHTTPConnections >= Self.maxHTTPConnections {
            connection.cancel()
            return
        }
        activeHTTPConnections += 1
        nonisolated(unsafe) var released = false
        let releaseOnce: @Sendable () -> Void = { [weak self] in
            guard !released else { return }
            released = true
            self?.activeHTTPConnections = max(0, (self?.activeHTTPConnections ?? 1) - 1)
        }
        connection.stateUpdateHandler = { state in
            switch state {
            case .cancelled, .failed:
                releaseOnce()
            default:
                break
            }
        }
        connection.start(queue: networkQueue)
        // A phone that goes to sleep halfway must not keep the connection open. No effect once closed.
        networkQueue.asyncAfter(deadline: .now() + 120) { connection.cancel() }
        receiveHTTPRequest(connection: connection, accumulated: Data())
    }

    nonisolated private func receiveHTTPRequest(connection: NWConnection, accumulated: Data) {
        // A slow upload may take a while, as long as something keeps arriving.
        nonisolated(unsafe) let silence = DispatchWorkItem { connection.cancel() }
        networkQueue.asyncAfter(deadline: .now() + 20, execute: silence)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            silence.cancel()
            guard let self else { connection.cancel(); return }
            var buffer = accumulated
            if let data { buffer.append(data) }

            let headerEnd = Data("\r\n\r\n".utf8)
            if let range = buffer.range(of: headerEnd) {
                let headerData = buffer[..<range.lowerBound]
                let headerStr = String(decoding: headerData, as: UTF8.self)
                guard let contentLength = Self.parseContentLength(headerStr) else {
                    connection.cancel()
                    return
                }
                let bodyData = buffer[range.upperBound...]
                if bodyData.count >= contentLength || isComplete || error != nil {
                    let body = Data(bodyData.prefix(min(contentLength, bodyData.count)))
                    Task { @MainActor [weak self] in
                        await self?.processHTTPRequest(header: headerStr, body: body, connection: connection)
                    }
                    return
                }
            }

            if isComplete || error != nil || buffer.count > Self.maxHTTPBodyBytes {
                connection.cancel()
                return
            }
            self.receiveHTTPRequest(connection: connection, accumulated: buffer)
        }
    }

    nonisolated private static func parseContentLength(_ header: String) -> Int? {
        for line in header.split(separator: "\r\n") {
            let lower = line.lowercased()
            if lower.hasPrefix("content-length:") {
                let val = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                guard let len = Int(val), len >= 0, len <= maxHTTPBodyBytes else { return nil }
                return len
            }
        }
        return 0
    }

    nonisolated private static func parseHeader(_ name: String, from header: String) -> String? {
        let prefix = name.lowercased() + ":"
        for line in header.split(separator: "\r\n").dropFirst() {
            if line.lowercased().hasPrefix(prefix) {
                return line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private func processHTTPRequest(header: String, body: Data, connection: NWConnection) async {
        let firstLine = header.split(separator: "\r\n").first ?? ""
        let parts = firstLine.split(separator: " ")
        let method = parts.count > 0 ? String(parts[0]) : "GET"
        let path = parts.count > 1 ? String(parts[1]) : "/"
        let authHeader = Self.parseHeader("Authorization", from: header)

        if method == "GET" && (path == "/" || path.hasPrefix("/?")) {
            let html = Self.companionHTML()
            sendHTTP(connection, status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(html.utf8))
            return
        }

        guard PairingCode.allows(target: path, authorizationHeader: authHeader, code: accessCode) else {
            sendHTTP(connection, status: "403 Forbidden", contentType: "text/plain",
                     body: Data("Scan the QR code on the Flight Stream 510 page again.".utf8))
            return
        }

        if method == "GET" && path.hasPrefix("/active") {
            let activeRoute = navigator.map { FlightPlanImport.foreflightRouteString(from: $0.plan) } ?? ""
            let ffURL = navigator.flatMap { FlightPlanImport.foreflightURL(from: $0.plan) } ?? ""
            let payload: [String: String] = ["route": activeRoute, "foreflightURL": ffURL]
            let json = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
            sendHTTP(connection, status: "200 OK", contentType: "application/json", body: json)
            return
        }

        if method == "POST" && (path.hasPrefix("/fpl") || path.hasPrefix("/import")) {
            let rawText = extractRouteText(from: body)
            if let navigator, let imported = navigator.receiveImportedText(rawText, source: "ForeFlight (Wi-Fi)") {
                lastReceivedAt = Date()
                lastStatus = "Received \(imported.name)"
                let payload: [String: Any] = [
                    "ok": true,
                    "name": imported.name,
                    "waypoints": imported.waypoints.count,
                    "route": imported.summaryRoute,
                    "warnings": imported.warnings
                ]
                let json = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{\"ok\":true}".utf8)
                sendHTTP(connection, status: "200 OK", contentType: "application/json", body: json)
            } else {
                let payload: [String: Any] = ["ok": false, "error": "Could not decode flight plan waypoints"]
                let json = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{\"ok\":false}".utf8)
                sendHTTP(connection, status: "400 Bad Request", contentType: "application/json", body: json)
            }
            return
        }

        sendHTTP(connection, status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8))
    }

    private func extractRouteText(from body: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            if let r = json["route"] as? String { return r }
            if let r = json["fpl"] as? String { return r }
            if let r = json["text"] as? String { return r }
        }
        let text = String(decoding: body, as: UTF8.self)
        // Also handle application/x-www-form-urlencoded `route=...`
        if text.hasPrefix("route="),
           let decoded = text.dropFirst(6).replacingOccurrences(of: "+", with: " ").removingPercentEncoding {
            return decoded
        }
        return text
    }

    private func sendHTTP(_ connection: NWConnection, status: String, contentType: String, body: Data) {
        let header = "HTTP/1.1 \(status)\r\n"
            + "Content-Type: \(contentType)\r\n"
            + "Content-Length: \(body.count)\r\n"
            + "Referrer-Policy: no-referrer\r\n"
            + "Connection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func refreshLocalIP() {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let interface = ptr.pointee
            let addrFamily = interface.ifa_addr.pointee.sa_family
            guard addrFamily == UInt8(AF_INET) else { continue }
            let name = String(cString: interface.ifa_name)
            guard name == "en0" || name == "en1" || name == "en2" || name == "bridge100" else { continue }
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(interface.ifa_addr, socklen_t(interface.ifa_addr.pointee.sa_len),
                        &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST)
            let ip = String(cString: hostname)
            if !ip.hasPrefix("127.") && !ip.hasPrefix("169.254.") {
                address = ip
                if name == "en0" { break }
            }
        }
        localIP = address ?? "127.0.0.1"
    }

    private static func companionHTML() -> String {
        return """
        <!doctype html>
        <html lang="en"><head>
        <meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1">
        <title>XAVIONICS · Flight Stream 510</title>
        <style>
          body{font-family:-apple-system,system-ui,sans-serif;background:#0a0e14;color:#f1f5f9;margin:0;padding:18px}
          .card{background:#141b24;border:1px solid #263241;border-radius:14px;padding:16px;margin-bottom:14px}
          h1{font-size:20px;margin:0 0 4px;color:#00e5ff}
          p{font-size:13px;color:#94a3b8;margin:4px 0 12px}
          textarea{width:100%;box-sizing:border-box;min-height:92px;background:#070a0f;color:#fff;border:1px solid #334155;border-radius:10px;padding:12px;font-size:16px;font-family:ui-monospace,monospace}
          button,.btn{display:block;width:100%;box-sizing:border-box;text-align:center;text-decoration:none;background:#0099cc;color:#fff;font-weight:700;font-size:16px;border:none;border-radius:10px;padding:14px;margin-top:10px;cursor:pointer}
          .btn2{background:#1e293b;border:1px solid #334155}
          #status{margin-top:10px;font-size:14px;min-height:20px}
          .ok{color:#2ee66b}.err{color:#ff5555}
          code{color:#e879f9;font-size:14px;word-break:break-word}
        </style></head><body>
        <div class="card">
          <h1>XAVIONICS · Flight Stream 510</h1>
          <p>Paste a route copied from ForeFlight (FPL &rarr; Send To &rarr; Copy) or upload a .fpl / .gpx file.</p>
          <textarea id="r" placeholder="KUZA CLT V20 RDU" autocapitalize="characters" autocorrect="off"></textarea>
          <button onclick="sendRoute()">Send to GTN 650Xi</button>
          <input type="file" id="f" accept=".fpl,.gpx,.xml,.txt" style="margin-top:12px;color:#94a3b8;width:100%" onchange="sendFile(this)">
          <div id="status"></div>
        </div>
        <div class="card">
          <h1 style="font-size:16px">Active GTN Flight Plan</h1>
          <p><code id="activeRoute">Loading…</code></p>
          <a id="ffLink" class="btn btn2" href="#" style="display:none">Open in ForeFlight</a>
        </div>
        <script>
        let token='';
        (function initToken(){
          const h=new URLSearchParams(location.hash.replace(/^#/,''));
          const q=new URLSearchParams(location.search);
          token=h.get('k')||q.get('k')||'';
          if(location.hash||location.search){
            history.replaceState(null,'',location.pathname);
          }
        })();
        function authHeaders(extra){
          const h=Object.assign({},extra||{});
          if(token)h['Authorization']='Bearer '+token;
          return h;
        }
        async function loadActive(){
          const el=document.getElementById('activeRoute');
          const link=document.getElementById('ffLink');
          if(!token){el.textContent='Scan the QR code on the Flight Stream 510 page again.';return;}
          try{
            const res=await fetch('/active',{headers:authHeaders()});
            if(!res.ok){el.textContent='Scan the QR code on the Flight Stream 510 page again.';return;}
            const j=await res.json();
            el.textContent=j.route||'No active flight plan';
            if(j.foreflightURL){link.href=j.foreflightURL;link.style.display='block';}
          }catch(e){el.textContent='No active flight plan';}
        }
        async function postData(body){
          const st=document.getElementById('status');
          st.className='';st.textContent='Sending to panel…';
          try{
            const res=await fetch('/fpl',{method:'POST',headers:authHeaders({'Content-Type':'text/plain'}),body});
            if(res.status===403){st.className='err';st.textContent='Scan the QR code on the Flight Stream 510 page again.';return;}
            const j=await res.json();
            if(j.ok){st.className='ok';st.textContent='Sent: '+j.name+' ('+j.waypoints+' wpts) — check GTN MSG!';loadActive();}
            else{st.className='err';st.textContent=j.error||'Import failed';}
          }catch(e){st.className='err';st.textContent='Network error: '+e;}
        }
        function sendRoute(){const v=document.getElementById('r').value.trim();if(v)postData(v);}
        function sendFile(inp){const f=inp.files[0];if(!f)return;const rd=new FileReader();rd.onload=()=>postData(rd.result);rd.readAsText(f);}
        loadActive();
        </script></body></html>
        """
    }

    // MARK: - Optional GDL90 + ForeFlight AHRS Broadcaster (UDP Port 4000)

    private func updateGDL90Timer() {
        gdl90Timer?.invalidate()
        gdl90Timer = nil
        guard gdl90Enabled else {
            networkQueue.async { [weak self] in
                self?.closeGDL90SocketOnQueue()
            }
            return
        }

        networkQueue.async { [weak self] in
            self?.openGDL90SocketOnQueue()
        }

        gdl90Timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sendGDL90Tick() }
        }
    }

    nonisolated private func openGDL90SocketOnQueue() {
        closeGDL90SocketOnQueue()
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        gdl90Socket = fd
        pendingGDL90Packets = 0
        lastGDL90PublishedAt = CFAbsoluteTimeGetCurrent()
    }

    nonisolated private func closeGDL90SocketOnQueue() {
        if gdl90Socket >= 0 {
            close(gdl90Socket)
            gdl90Socket = -1
        }
        pendingGDL90Packets = 0
    }

    private func sendGDL90Tick() {
        guard gdl90Enabled, let link, link.isLive else { return }
        gdl90TickCount += 1
        let isOneHzTick = (gdl90TickCount % 5 == 0)

        let values = link.values
        let traffic = isOneHzTick ? link.traffic : [:]
        let variation = isOneHzTick ? (navigator?.variation ?? 0) : 0
        let host = gdl90Host

        networkQueue.async { [weak self] in
            guard let self, self.gdl90Socket >= 0 else { return }
            var sent = 0
            // 5 Hz: ForeFlight AHRS packet (0x65 0x01)
            if self.sendGDL90OnQueue(GDL90Encoder.foreflightAHRS(values: values), host: host) { sent += 1 }

            // 1 Hz: Heartbeat, ForeFlight ID, Ownship, Geometric Alt, and Traffic
            if isOneHzTick {
                if self.sendGDL90OnQueue(GDL90Encoder.heartbeat(), host: host) { sent += 1 }
                if self.sendGDL90OnQueue(GDL90Encoder.foreflightID(), host: host) { sent += 1 }
                if let own = GDL90Encoder.ownship(values: values, variation: variation),
                   self.sendGDL90OnQueue(own, host: host) { sent += 1 }
                if let geo = GDL90Encoder.geometricAltitude(values: values),
                   self.sendGDL90OnQueue(geo, host: host) { sent += 1 }
                for (slot, target) in traffic {
                    if self.sendGDL90OnQueue(GDL90Encoder.traffic(slot: slot, target: target), host: host) { sent += 1 }
                }
            }

            self.pendingGDL90Packets += sent
            let now = CFAbsoluteTimeGetCurrent()
            if self.pendingGDL90Packets > 0 && now - self.lastGDL90PublishedAt >= 1.0 {
                let delta = self.pendingGDL90Packets
                self.pendingGDL90Packets = 0
                self.lastGDL90PublishedAt = now
                Task { @MainActor [weak self] in
                    self?.gdl90PacketsSent += delta
                }
            }
        }
    }

    nonisolated private func sendGDL90OnQueue(_ framed: Data, host rawHost: String) -> Bool {
        guard gdl90Socket >= 0 else { return false }
        let host = rawHost.trimmingCharacters(in: .whitespaces).isEmpty ? "255.255.255.255" : rawHost
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(4000).bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { return false }
        let sentBytes = framed.withUnsafeBytes { raw -> ssize_t in
            guard let ptr = raw.baseAddress else { return -1 }
            return withUnsafePointer(to: &addr) { addrPtr in
                addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(gdl90Socket, ptr, framed.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        return sentBytes >= 0
    }
}

// MARK: - GDL90 Framing & Packet Encoder

private enum GDL90Encoder {
    private static let crcTable: [UInt16] = (0..<256).map { i in
        var crc = UInt16(i) << 8
        for _ in 0..<8 {
            crc = (crc & 0x8000) != 0 ? (crc << 1) ^ 0x1021 : (crc << 1)
        }
        return crc
    }

    private static func frame(_ payload: [UInt8]) -> Data {
        var crc: UInt16 = 0
        for b in payload {
            crc = crcTable[Int((crc >> 8) ^ UInt16(b))] ^ (crc << 8)
        }
        var out = Data()
        out.reserveCapacity(payload.count + 8)
        out.append(0x7E)
        func emit(_ byte: UInt8) {
            if byte == 0x7E || byte == 0x7D {
                out.append(0x7D)
                out.append(byte ^ 0x20)
            } else {
                out.append(byte)
            }
        }
        for b in payload { emit(b) }
        emit(UInt8(crc & 0xFF))
        emit(UInt8((crc >> 8) & 0xFF))
        out.append(0x7E)
        return out
    }

    static func heartbeat() -> Data {
        let secs = Int(Date().timeIntervalSince1970) % 86400
        let tsMSB: UInt8 = (secs >> 16) & 1 == 1 ? 0x80 : 0x00
        let payload: [UInt8] = [
            0x00,
            0x81, // GPS valid + UAT initialized
            tsMSB | 0x01,
            UInt8(secs & 0xFF),
            UInt8((secs >> 8) & 0xFF),
            0x00, 0x00
        ]
        return frame(payload)
    }

    static func foreflightID() -> Data {
        var payload: [UInt8] = [0x65, 0x00, 0x01]
        payload.append(contentsOf: [UInt8](repeating: 0, count: 8)) // serial
        payload.append(contentsOf: paddedASCII("XP-FS510", length: 8))
        payload.append(contentsOf: paddedASCII("Flight Stream 510", length: 16))
        payload.append(contentsOf: [0x00, 0x00, 0x00, 0x01]) // capabilities: geometric alt MSL
        return frame(payload)
    }

    static func foreflightAHRS(values: [DataRef: Double]) -> Data {
        let roll = Int16(max(-1800, min(1800, ((values[.roll] ?? 0) * 10).rounded())))
        let pitch = Int16(max(-1800, min(1800, ((values[.pitch] ?? 0) * 10).rounded())))
        let hdg = UInt16(max(0, min(3599, (normalized(values[.magHeading] ?? values[.heading] ?? 0) * 10).rounded()))) | 0x8000 // magnetic bit
        let ias = UInt16(max(0, min(0xFFFE, (values[.airspeed] ?? 0).rounded())))
        let tas = UInt16(max(0, min(0xFFFE, (values[.trueAirspeed] ?? values[.airspeed] ?? 0).rounded())))
        let payload: [UInt8] = [
            0x65, 0x01,
            UInt8(bitPattern: Int8(truncatingIfNeeded: roll >> 8)),
            UInt8(truncatingIfNeeded: roll),
            UInt8(bitPattern: Int8(truncatingIfNeeded: pitch >> 8)),
            UInt8(truncatingIfNeeded: pitch),
            UInt8(hdg >> 8), UInt8(hdg & 0xFF),
            UInt8(ias >> 8), UInt8(ias & 0xFF),
            UInt8(tas >> 8), UInt8(tas & 0xFF)
        ]
        return frame(payload)
    }

    static func ownship(values: [DataRef: Double], variation: Double) -> Data? {
        guard let lat = values[.latitude], let lon = values[.longitude] else { return nil }
        let altFt = values[.altitude] ?? 0
        let gsKt = values[.groundSpeed] ?? 0
        let trkMag = values[.groundTrack] ?? values[.heading] ?? 0
        let trkTrue = normalized(trkMag + variation)
        let vsFpm = values[.verticalSpeed] ?? 0
        return frame(reportPayload(messageID: 0x0A, address: 0x000001, lat: lat, lon: lon,
                                   altFt: altFt, gsKt: gsKt, trkTrue: trkTrue, vsFpm: vsFpm,
                                   callsign: "N22SR   "))
    }

    static func geometricAltitude(values: [DataRef: Double]) -> Data? {
        let altFt = values[.elevation].map { $0 * 3.28084 } ?? values[.altitude]
        guard let altFt else { return nil }
        let encoded = Int16(max(-30000, min(30000, (altFt / 5.0).rounded())))
        let payload: [UInt8] = [
            0x0B,
            UInt8(bitPattern: Int8(truncatingIfNeeded: encoded >> 8)),
            UInt8(truncatingIfNeeded: encoded),
            0x00, 0x05
        ]
        return frame(payload)
    }

    static func traffic(slot: Int, target: Target) -> Data {
        frame(reportPayload(messageID: 0x14, address: UInt32(0xA00000 + slot),
                            lat: target.point.lat, lon: target.point.lon,
                            altFt: target.elevation * 3.28084, gsKt: 120,
                            trkTrue: target.track ?? 0, vsFpm: target.verticalSpeed,
                            callsign: String(format: "TFC%02d   ", slot)))
    }

    private static func reportPayload(messageID: UInt8, address: UInt32, lat: Double, lon: Double,
                                      altFt: Double, gsKt: Double, trkTrue: Double, vsFpm: Double,
                                      callsign: String) -> [UInt8] {
        let latEnc = encodeCoord(lat)
        let lonEnc = encodeCoord(lon)
        let altRaw = max(0, min(0xFFE, Int(((altFt + 1000) / 25.0).rounded())))
        let misc: UInt8 = 0x09 // airborne, true track valid
        let hVel = max(0, min(0xFFE, Int(gsKt.rounded())))
        let vVelSigned = max(-510, min(510, Int((vsFpm / 64.0).rounded())))
        let vVel = vVelSigned < 0 ? (vVelSigned + 0x1000) : vVelSigned
        let trk = UInt8(max(0, min(255, Int((normalized(trkTrue) * 256.0 / 360.0).rounded()) % 256)))

        var p: [UInt8] = [
            messageID,
            0x00, // status / address type
            UInt8((address >> 16) & 0xFF), UInt8((address >> 8) & 0xFF), UInt8(address & 0xFF),
            latEnc.0, latEnc.1, latEnc.2,
            lonEnc.0, lonEnc.1, lonEnc.2,
            UInt8((altRaw >> 4) & 0xFF),
            UInt8(((altRaw & 0x0F) << 4) | Int(misc & 0x0F)),
            0x88, // NIC=8, NACp=8
            UInt8((hVel >> 4) & 0xFF),
            UInt8(((hVel & 0x0F) << 4) | ((vVel >> 8) & 0x0F)),
            UInt8(vVel & 0xFF),
            trk,
            0x01 // Light aircraft
        ]
        p.append(contentsOf: paddedASCII(callsign, length: 8))
        p.append(0x00) // emergency / priority
        return p
    }

    private static func encodeCoord(_ degrees: Double) -> (UInt8, UInt8, UInt8) {
        var val = Int((degrees * Double(1 << 23) / 180.0).rounded())
        if val < 0 { val += (1 << 24) }
        return (UInt8((val >> 16) & 0xFF), UInt8((val >> 8) & 0xFF), UInt8(val & 0xFF))
    }

    private static func paddedASCII(_ text: String, length: Int) -> [UInt8] {
        var bytes = Array(text.utf8.prefix(length))
        while bytes.count < length { bytes.append(0x20) }
        return bytes
    }
}

// MARK: - QR Code Generator (for Connext Bridge & Reverse ForeFlight Push)

enum QRCodeHelper {
    private static let context = CIContext()

    static func image(for string: String) -> UIImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator"),
              let data = string.data(using: .utf8) else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
