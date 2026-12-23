import Foundation
import Darwin

/// Talks to X-Plane over an unconnected UDP socket, so replies are accepted
/// whatever source port X-Plane sends them from.
@MainActor
final class XPlaneLink: ObservableObject {
    @Published private(set) var values: [DataRef: Double] = [:]
    @Published private(set) var isLive = false

    private var socketFD: Int32 = -1
    private var reader: DispatchSourceRead?
    private var timer: Timer?
    private var address = sockaddr_in()
    private var lastPacket = Date.distantPast
    private var lastSubscribe = Date.distantPast

    /// `host` is the Mac's IPv4 address, such as 192.168.1.20.
    func start(host: String) {
        stop()

        var target = sockaddr_in()
        target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        target.sin_family = sa_family_t(AF_INET)
        target.sin_port = in_port_t(49000).bigEndian
        let trimmed = host.trimmingCharacters(in: .whitespaces)
        guard inet_pton(AF_INET, trimmed, &target.sin_addr) == 1 else { return }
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

        subscribe(hertz: 30)
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func stop() {
        guard socketFD >= 0 else { return }
        subscribe(hertz: 0)
        timer?.invalidate()
        timer = nil
        reader?.cancel()
        reader = nil
        socketFD = -1
        isLive = false
        values = [:]
        lastPacket = .distantPast
    }

    private func tick() {
        let now = Date()
        isLive = now.timeIntervalSince(lastPacket) < 1
        // Ask again while silent: X-Plane may have restarted, or iOS may not
        // yet have been granted local network access.
        if !isLive && now.timeIntervalSince(lastSubscribe) > 2 {
            subscribe(hertz: 30)
        }
    }

    private func subscribe(hertz: Int32) {
        lastSubscribe = Date()
        for ref in DataRef.allCases {
            let packet = RREF.request(ref, hertz: hertz)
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
    }

    private func receive() {
        var buffer = [UInt8](repeating: 0, count: 2048)
        while socketFD >= 0 {
            let count = recv(socketFD, &buffer, buffer.count, 0)
            if count <= 0 { break }
            let update = RREF.parse(Data(buffer[0..<count]))
            if update.isEmpty { continue }
            values.merge(update) { _, new in new }
            lastPacket = Date()
            isLive = true
        }
    }
}
