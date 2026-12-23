import Foundation
import Darwin
import AudioToolbox

/// Talks to X-Plane over an unconnected UDP socket, so replies are accepted
/// whatever source port X-Plane sends them from.
@MainActor
final class XPlaneLink: ObservableObject {
    @Published private(set) var values: [DataRef: Double] = [:]
    @Published private(set) var isLive = false
    /// Other aircraft, by X-Plane's TCAS slot.
    @Published private(set) var traffic: [Int: Target] = [:]
    private var heard: [Int: Target] = [:]
    /// When the autopilot last disconnected; cleared by the next AP press.
    @Published var apDisconnected: Date?
    /// No X-Plane: made-up values for an aircraft parked at KUZA, to try the buttons.
    @Published private(set) var isBench = false

    private var socketFD: Int32 = -1
    private var reader: DispatchSourceRead?
    private var timer: Timer?
    private var address = sockaddr_in()
    private var lastPacket = Date.distantPast
    private var lastSubscribe = Date.distantPast

    /// `host` is the Mac's IPv4 address, such as 192.168.1.20.
    func start(host: String) {
        stop()
        if UserDefaults.standard.bool(forKey: "bench") { return startBench() }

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

    private func startBench() {
        isBench = true
        isLive = true
        values = [
            .latitude: 34.9878, .longitude: -81.0572, .altitude: 666,
            .trueHeading: 12, .magHeading: 20, .heading: 20, .course: 20, .headingBug: 20,
            .airspeed: 0, .groundSpeed: 0, .baro: 29.92, .airTemp: 15, .selectedAltitude: 3000,
            .com1Active: 123050, .com1Standby: 120100, .nav1Active: 11090, .nav1Standby: 11180,
            .squawk: 1200, .transponderMode: 1, .source: 2,
            .fuelLeft: 120, .fuelRight: 120, .volts: 28,
            .com2Active: 121500, .com2Standby: 118100, .nav2Active: 11080, .nav2Standby: 11330,
            .micSelect: 6, .listenCom1: 1, .autopilot: 0,
        ]
        // Two aircraft to show on the traffic page.
        traffic = [1: Target(lat: 35.035, lon: -81.0572, elevation: 355),
                   2: Target(lat: 34.985, lon: -80.985, elevation: 900)]
    }

    func stop() {
        if isBench {
            isBench = false
            isLive = false
            values = [:]
            traffic = [:]
        }
        guard socketFD >= 0 else { return }
        subscribe(hertz: 0)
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
    }

    private func tick() {
        let now = Date()
        isLive = now.timeIntervalSince(lastPacket) < 1
        let present = heard.filter { $0.value.isThere }
        if present != traffic { traffic = present }
        // Ask again while silent: X-Plane may have restarted, or iOS may not
        // yet have been granted local network access.
        if !isLive && now.timeIntervalSince(lastSubscribe) > 2 {
            subscribe(hertz: 30)
        }
    }

    /// Changes a value in X-Plane, and shows it at once without waiting for the echo.
    func set(_ ref: DataRef, to value: Double) {
        guard isLive else { return }
        values[ref] = value
        send(RREF.write(ref, value: value))
    }

    /// Writes a value that is not one of the subscribed ones.
    func write(_ path: String, _ value: Double) {
        guard socketFD >= 0 else { return }
        send(RREF.write(path: path, value: value))
    }

    func press(_ command: XCommand) {
        guard isLive else { return }
        if isBench {
            switch command {
            case .swapCom1: exchange(.com1Active, .com1Standby)
            case .swapNav1: exchange(.nav1Active, .nav1Standby)
            case .swapCom2: exchange(.com2Active, .com2Standby)
            case .swapNav2: exchange(.nav2Active, .nav2Standby)
            case .autopilot:
                let engaged = (values[.autopilot] ?? 0) >= 1
                noteAutopilot(engaged ? 0 : 1)
                values[.autopilot] = engaged ? 0 : 1
            default: break
            }
            return
        }
        if command == .autopilot { apDisconnected = nil }
        send(command.packet)
    }

    /// Sounds and flags the autopilot coming off, however it was disconnected.
    private func noteAutopilot(_ new: Double) {
        if (values[.autopilot] ?? 0) >= 1 && new < 1 {
            apDisconnected = Date()
            AudioServicesPlayAlertSound(1005)
        } else if new >= 1 {
            apDisconnected = nil
        }
    }

    private func exchange(_ one: DataRef, _ other: DataRef) {
        let first = values[one]
        values[one] = values[other]
        values[other] = first
    }

    private func subscribe(hertz: Int32) {
        lastSubscribe = Date()
        for ref in DataRef.allCases {
            send(RREF.request(ref, hertz: hertz))
        }
        for (index, path) in Target.requests {
            send(RREF.request(path, index: index, hertz: min(hertz, 2)))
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

    private func receive() {
        var buffer = [UInt8](repeating: 0, count: 2048)
        while socketFD >= 0 {
            let count = recv(socketFD, &buffer, buffer.count, 0)
            if count <= 0 { break }
            let data = Data(buffer[0..<count])
            for (index, value) in RREF.pairs(data) where index >= Target.base {
                Target.store(value, index: index, in: &heard)
            }
            let update = RREF.parse(data)
            if update.isEmpty { continue }
            if let autopilot = update[.autopilot] { noteAutopilot(autopilot) }
            values.merge(update) { _, new in new }
            lastPacket = Date()
            isLive = true
        }
    }
}
