import Foundation
import Darwin

/// Native Apple Silicon / macOS USB-Serial driver for the RealSimGear GFC 500 autopilot.
/// Communicates directly over POSIX termios (`/dev/cu.usbmodem*` / `/dev/cu.usbserial*` at 115200 8N1)
/// with zero X-Plane plugins or Rosetta required, supports full GFC 500 buttons/encoders/pitch wheel,
/// arms XAVIONICS GTN VNAV directly, sends bidirectional LED updates, and includes 1-tap Token Learn.
@MainActor
final class RealSimGearGFC500: ObservableObject {
    enum GFCAction: String, CaseIterable, Codable, Identifiable {
        case ap = "AP"
        case fd = "FD"
        case yd = "YD"
        case lvl = "LVL (Blue)"
        case hdg = "HDG Mode"
        case trk = "TRK Mode"
        case nav = "NAV Mode"
        case apr = "APR Mode"
        case bc = "BC Mode"
        case alt = "ALT Mode"
        case vs = "VS Mode"
        case ias = "IAS / FLC Mode"
        case vnv = "VNV (GTN VNAV)"
        case toga = "TO/GA"
        case hdgUp = "HDG Knob CW (+1°)"
        case hdgDown = "HDG Knob CCW (-1°)"
        case hdgSync = "HDG Knob Push (Sync)"
        case altUp = "ALT Knob CW (+100 ft)"
        case altDown = "ALT Knob CCW (-100 ft)"
        case altCoarseUp = "ALT Outer CW (+1000 ft)"
        case altCoarseDown = "ALT Outer CCW (-1000 ft)"
        case altSync = "ALT Knob Push (Sync)"
        case wheelUp = "Pitch Wheel UP (Nose Up)"
        case wheelDown = "Pitch Wheel DN (Nose Down)"
        case crsUp = "CRS Knob CW (+1°)"
        case crsDown = "CRS Knob CCW (-1°)"

        var id: String { rawValue }
    }

    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "rsgGfc500Enabled")
            if enabled { scanAndConnect() } else { disconnect() }
        }
    }
    @Published var physicalReplacesOnScreen: Bool {
        didSet { UserDefaults.standard.set(physicalReplacesOnScreen, forKey: "rsgReplaceOnScreenAP") }
    }
    @Published private(set) var availablePorts: [String] = []
    @Published var selectedPort: String {
        didSet { UserDefaults.standard.set(selectedPort, forKey: "rsgGfc500Port") }
    }
    @Published private(set) var isConnected = false
    @Published private(set) var statusText = "Not connected"
    @Published private(set) var lastError: String?
    @Published private(set) var deviceBanner = ""
    @Published private(set) var lastRawToken = "Waiting for hardware…"
    @Published private(set) var customBindings: [GFCAction: String] = [:]
    @Published var learningAction: GFCAction?

    private weak var link: XPlaneLink?
    private weak var navigator: Navigator?
    private var fd: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var scanTimer: Timer?
    private var ledTimer: Timer?
    private var lineBuffer = ""
    private var lastLEDKey = ""

    init() {
        let d = UserDefaults.standard
        physicalReplacesOnScreen = d.bool(forKey: "rsgReplaceOnScreenAP")
        let port = d.string(forKey: "rsgGfc500Port") ?? ""
        selectedPort = port
        // On from the start only for those who already use it.
        enabled = d.object(forKey: "rsgGfc500Enabled") == nil ? !port.isEmpty : d.bool(forKey: "rsgGfc500Enabled")
        if let data = d.data(forKey: "rsgCustomBindings"),
           let saved = try? JSONDecoder().decode([GFCAction: String].self, from: data) {
            customBindings = saved
        }
    }

    func start(link: XPlaneLink, navigator: Navigator) {
        self.link = link
        self.navigator = navigator
        refreshPorts()
        if enabled { scanAndConnect() }

        scanTimer?.invalidate()
        scanTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.enabled else { return }
                self.refreshPorts()
                if !self.isConnected { self.scanAndConnect() }
            }
        }

        ledTimer?.invalidate()
        ledTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncLEDs() }
        }
    }

    func refreshPorts() {
        let devPath = "/dev"
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: devPath) else {
            availablePorts = []
            return
        }
        availablePorts = entries
            .filter { $0.hasPrefix("cu.usbmodem") || $0.hasPrefix("cu.usbserial") || $0.hasPrefix("cu.wchusbserial") || $0.hasPrefix("cu.SLAB_") }
            .sorted()
            .map { "\(devPath)/\($0)" }
    }

    func connect(port path: String) {
        disconnect()
        selectedPort = path
        guard !path.isEmpty else { return }

        let handle = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard handle >= 0 else {
            let err = String(cString: strerror(errno))
            lastError = err
            statusText = "Cannot open \(URL(fileURLWithPath: path).lastPathComponent): \(err)"
            return
        }

        var options = termios()
        if tcgetattr(handle, &options) == 0 {
            cfmakeraw(&options)
            cfsetispeed(&options, speed_t(B115200))
            cfsetospeed(&options, speed_t(B115200))
            options.c_cflag |= tcflag_t(CLOCAL | CREAD | CS8)
            options.c_cflag &= ~tcflag_t(PARENB | CSTOPB)
            _ = tcsetattr(handle, TCSANOW, &options)
        }

        fd = handle
        isConnected = true
        lastError = nil
        lineBuffer = ""
        statusText = "Connected: \(URL(fileURLWithPath: path).lastPathComponent)"

        let src = DispatchSource.makeReadSource(fileDescriptor: handle, queue: .main)
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.readIncoming() }
        }
        src.setCancelHandler {
            close(handle)
        }
        src.resume()
        readSource = src

        // Send standard RealSimGear firmware identification query
        writeLine("\\\\VERSION")
    }

    func scanAndConnect() {
        refreshPorts()
        guard !isConnected else { return }
        if !selectedPort.isEmpty && availablePorts.contains(selectedPort) {
            connect(port: selectedPort)
        } else if !availablePorts.isEmpty {
            // It could be any USB device: opening it and writing to it is the pilot's decision.
            statusText = "Choose the GFC 500's USB port below"
        } else {
            statusText = "Plug in RealSimGear GFC 500 via USB"
        }
    }

    func disconnect(error: String? = nil) {
        readSource?.cancel()
        readSource = nil
        fd = -1
        isConnected = false
        deviceBanner = ""
        lastLEDKey = ""
        lastError = error
        statusText = error ?? (enabled ? "Disconnected" : "Disabled")
    }

    func clearCustomBinding(for action: GFCAction) {
        customBindings.removeValue(forKey: action)
        saveCustomBindings()
    }

    func clearAllCustomBindings() {
        customBindings.removeAll()
        saveCustomBindings()
    }

    private func saveCustomBindings() {
        UserDefaults.standard.set(try? JSONEncoder().encode(customBindings), forKey: "rsgCustomBindings")
    }

    // MARK: - Serial I/O

    private func readIncoming() {
        guard fd >= 0 else { return }
        var buf = [UInt8](repeating: 0, count: 512)
        while true {
            let n = read(fd, &buf, buf.count)
            if n > 0 {
                let chunk = String(decoding: buf[0..<n], as: UTF8.self)
                lineBuffer += chunk
                processBufferedLines()
            } else if n == 0 {
                // Device unplugged
                disconnect()
                break
            } else {
                let errCode = errno
                if errCode != EAGAIN && errCode != EWOULDBLOCK {
                    let msg = String(cString: strerror(errCode))
                    disconnect(error: "Serial read error: \(msg)")
                }
                break
            }
        }
    }

    private func processBufferedLines() {
        while let range = lineBuffer.rangeOfCharacter(from: .newlines) {
            let raw = String(lineBuffer[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            lineBuffer.removeSubrange(..<range.upperBound)
            if !raw.isEmpty { handleToken(raw) }
        }
        if lineBuffer.count > 2048 { lineBuffer = "" }
    }

    private func writeLine(_ text: String) {
        guard fd >= 0 else { return }
        let payload = text + "\n"
        payload.withCString { ptr in
            _ = write(fd, ptr, strlen(ptr))
        }
    }

    // MARK: - RealSimGear GFC 500 Token Parsing

    /// Handles incoming ASCII tokens from RealSimGear GFC 500 firmware (and custom learned tokens).
    func handleToken(_ raw: String) {
        lastRawToken = raw
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        // Device identification / banner reply (e.g. "RealSimGear#RealSimGear-GFC500#3.1.9#...")
        if cleaned.contains("RealSimGear") || cleaned.contains("GFC500") || cleaned.hasPrefix("\\\\") {
            deviceBanner = cleaned
            return
        }

        // Ignore key-release events ("BTN_HDG=0")
        let upper = cleaned.uppercased()
        if upper.hasSuffix("=0") { return }

        // Normalize "BTN_HDG=1" -> "BTN_HDG"
        let baseToken: String
        let numericDelta: Int
        if let eq = upper.firstIndex(of: "=") {
            baseToken = String(upper[..<eq])
            let rhs = String(upper[upper.index(after: eq)...])
            numericDelta = Int(rhs) ?? 1
        } else {
            baseToken = upper
            numericDelta = 1
        }

        // 1-Tap Token Learn mode
        if let target = learningAction {
            customBindings[target] = upper
            learningAction = nil
            saveCustomBindings()
            CockpitAudio.shared.playChime()
            return
        }

        // 1. Check user custom learned override first
        if let matched = customBindings.first(where: { $0.value == upper || $0.value == baseToken })?.key {
            perform(matched, clicks: max(1, abs(numericDelta)))
            return
        }

        // 2. Built-in RealSimGear GFC 500 default token table (supports all firmware naming variants)
        if let action = defaultAction(for: baseToken, rawUpper: upper, delta: numericDelta) {
            perform(action, clicks: max(1, abs(numericDelta)))
        }
    }

    private func defaultAction(for base: String, rawUpper: String, delta: Int) -> GFCAction? {
        switch base {
        // Autopilot & Lateral/Vertical mode buttons
        case "BTN_AP", "SW_AP": return .ap
        case "BTN_FD", "SW_FD": return .fd
        case "BTN_YD", "SW_YD": return .yd
        case "BTN_LVL", "SW_LVL", "BTN_LEVEL": return .lvl
        case "BTN_HDG", "SW_HDG": return .hdg
        case "BTN_TRK", "SW_TRK": return .trk
        case "BTN_NAV", "SW_NAV": return .nav
        case "BTN_APR", "SW_APR", "BTN_APPR": return .apr
        case "BTN_BC", "SW_BC", "BTN_REV": return .bc
        case "BTN_ALT", "SW_ALT": return .alt
        case "BTN_VS", "SW_VS": return .vs
        case "BTN_IAS", "BTN_FLC", "SW_IAS", "SW_FLC": return .ias
        case "BTN_VNV", "BTN_VNAV", "SW_VNV": return .vnv
        case "BTN_TOGA", "BTN_GA": return .toga

        // Knob push (Sync)
        case "BTN_HDG_SYNC", "BTN_HDG_PUSH", "ENC_HDG_BTN", "BTN_ENC_HDG": return .hdgSync
        case "BTN_ALT_SYNC", "BTN_ALT_PUSH", "ENC_ALT_BTN", "BTN_ENC_ALT": return .altSync

        // Heading encoder
        case "ENC_HDG_UP", "ENC_HDG_CW", "ENC_HDG_INC", "ENC_HDG_RIGHT": return .hdgUp
        case "ENC_HDG_DN", "ENC_HDG_DOWN", "ENC_HDG_CCW", "ENC_HDG_DEC", "ENC_HDG_LEFT": return .hdgDown
        case "ENC_HDG": return delta >= 0 ? .hdgUp : .hdgDown

        // Altitude selector encoder (fine 100 ft & coarse 1000 ft)
        case "ENC_ALT_UP", "ENC_ALT_CW", "ENC_ALT_INC", "ENC_ALT_INNER_UP", "ENC_ALT_INNER_CW": return .altUp
        case "ENC_ALT_DN", "ENC_ALT_DOWN", "ENC_ALT_CCW", "ENC_ALT_DEC", "ENC_ALT_INNER_DN", "ENC_ALT_INNER_CCW": return .altDown
        case "ENC_ALT_OUTER_UP", "ENC_ALT_OUTER_CW", "ENC_ALT_1000_UP": return .altCoarseUp
        case "ENC_ALT_OUTER_DN", "ENC_ALT_OUTER_CCW", "ENC_ALT_1000_DN": return .altCoarseDown
        case "ENC_ALT": return delta >= 0 ? .altUp : .altDown

        // Vertical Pitch Wheel (GFC 500 NOSE UP / NOSE DN wheel)
        case "ENC_VS_UP", "ENC_WHEEL_UP", "ENC_NOSE_UP", "BTN_NOSE_UP", "BTN_UP", "ENC_PITCH_UP": return .wheelUp
        case "ENC_VS_DN", "ENC_VS_DOWN", "ENC_WHEEL_DN", "ENC_NOSE_DN", "BTN_NOSE_DN", "BTN_DN", "ENC_PITCH_DN": return .wheelDown
        case "ENC_VS", "ENC_WHEEL": return delta >= 0 ? .wheelUp : .wheelDown

        // Course encoder (if mapped)
        case "ENC_CRS_UP", "ENC_CRS_CW": return .crsUp
        case "ENC_CRS_DN", "ENC_CRS_CCW": return .crsDown

        default:
            // Fuzzy fallback for slightly different RSG firmware revisions
            if rawUpper.contains("HDG") && (rawUpper.contains("_UP") || rawUpper.contains("_CW")) { return .hdgUp }
            if rawUpper.contains("HDG") && (rawUpper.contains("_DN") || rawUpper.contains("_CCW")) { return .hdgDown }
            if rawUpper.contains("ALT") && (rawUpper.contains("_UP") || rawUpper.contains("_CW")) { return .altUp }
            if rawUpper.contains("ALT") && (rawUpper.contains("_DN") || rawUpper.contains("_CCW")) { return .altDown }
            if (rawUpper.contains("WHEEL") || rawUpper.contains("NOSE") || rawUpper.contains("VS"))
                && (rawUpper.contains("_UP") || rawUpper.contains("_CW")) { return .wheelUp }
            if (rawUpper.contains("WHEEL") || rawUpper.contains("NOSE") || rawUpper.contains("VS"))
                && (rawUpper.contains("_DN") || rawUpper.contains("_CCW")) { return .wheelDown }
            return nil
        }
    }

    private func perform(_ action: GFCAction, clicks: Int) {
        guard let link, let navigator else { return }
        let c = Double(clicks)
        switch action {
        case .ap: link.press(.autopilot)
        case .fd: if !link.isOn(.autopilot) { link.press(.flightDirector) }
        case .yd: link.press(.yawDamper)
        case .lvl: link.levelFlight()
        case .hdg: link.press(.heading)
        case .trk: link.toggleTrackMode()
        case .nav: link.press(.nav)
        case .apr: link.press(.approach)
        case .bc: link.press(.backCourse)
        case .alt: link.press(.altitude)
        case .vs:
            // Authentic GFC 500 behavior: syncs VS target to current vertical speed on engage (clamped ±2000 FPM)
            if !link.isOn(.vsMode, 2), let curVS = link.values[.verticalSpeed] {
                link.set(.selectedVerticalSpeed, to: XPlaneLink.clampVS((curVS / 100).rounded() * 100))
            }
            link.press(.verticalSpeed)
        case .ias:
            // Authentic GFC 500 behavior: syncs IAS target to current airspeed on engage (77..Vne-10 kt)
            if !link.isOn(.speedMode, 2), let curIAS = link.values[.airspeed], curIAS > 40 {
                link.set(.selectedAirspeed, to: XPlaneLink.clampIAS(curIAS.rounded(), vne: link.values[.vne] ?? 204))
            }
            link.press(.indicatedAirspeed)
        case .vnv: navigator.toggleVNAV()
        case .toga: link.press(.goAround)
        case .hdgUp: link.turn(.headingBug, c)
        case .hdgDown: link.turn(.headingBug, -c)
        case .hdgSync:
            if let hdg = link.values[.heading] { link.set(.headingBug, to: hdg.rounded()) }
        case .altUp: link.turnAltitude(c)
        case .altDown: link.turnAltitude(-c)
        case .altCoarseUp: link.turnAltitude(c * 10)
        case .altCoarseDown: link.turnAltitude(-c * 10)
        case .altSync:
            if let alt = link.values[.altitude] { link.set(.selectedAltitude, to: (alt / 100).rounded() * 100) }
        case .wheelUp: link.nudge(c)
        case .wheelDown: link.nudge(-c)
        case .crsUp:
            if Int(link.values[.source] ?? 2) == 2 && navigator.obsCourse != nil {
                navigator.turnOBS(c)
            } else {
                link.turn(.course, c)
            }
        case .crsDown:
            if Int(link.values[.source] ?? 2) == 2 && navigator.obsCourse != nil {
                navigator.turnOBS(-c)
            } else {
                link.turn(.course, -c)
            }
        }
    }

    // MARK: - Bidirectional Hardware LED Feedback

    private func syncLEDs() {
        guard isConnected, fd >= 0, let link, let navigator, link.isLive else { return }
        let states: [(String, Bool)] = [
            ("AP", link.isOn(.autopilot)),
            ("FD", link.isOn(.director)),
            ("YD", link.isOn(.yawDamper)),
            ("LVL", link.lvlActive),
            ("HDG", link.isOn(.headingMode, 2) && !link.trackMode),
            ("TRK", link.trackMode && link.isOn(.headingMode, 2)),
            ("NAV", link.isOn(.navMode, 1) || link.isOn(.gpsMode, 1)),
            ("APR", link.isOn(.approachMode, 1)),
            ("BC", link.isOn(.backCourseMode, 1)),
            ("ALT", link.isOn(.altitudeMode, 2) || navigator.vnavAltCaptured != nil),
            ("VS", link.isOn(.vsMode, 2)),
            ("IAS", link.isOn(.speedMode, 2)),
            ("VNV", navigator.vnavArmed || navigator.vnavCoupled),
        ]
        let key = states.map { $0.1 ? "1" : "0" }.joined()
        guard key != lastLEDKey else { return }
        lastLEDKey = key
        for (name, on) in states {
            writeLine("LED_\(name)=\(on ? 1 : 0)")
        }
    }
}
