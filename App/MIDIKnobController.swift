import Foundation
import CoreMIDI

/// Native CoreMIDI controller for physical rotary encoder boxes (e.g. Behringer X-Touch Mini,
/// MIDI Knobsters, Stream Deck MIDI) with 1-tap MIDI Learn in Settings.
@MainActor
final class MIDIKnobController: ObservableObject {
    enum Action: String, CaseIterable, Codable, Identifiable {
        // Rotary knobs (CC)
        case hdgBug = "HDG Bug"
        case crsObs = "CRS / OBS"
        case alt100 = "ALT SEL (100 ft)"
        case alt1000 = "ALT SEL (1000 ft)"
        case baro = "Baro (0.01 inHg)"
        case pitchWheel = "Pitch Wheel / VS"
        case comMhz = "COM1 MHz"
        case comKhz = "COM1 kHz"
        case navMhz = "NAV1 MHz"
        case navKhz = "NAV1 kHz"
        // Push buttons (Note or CC >= 64)
        case apToggle = "AP Toggle"
        case apDisc = "AP DISC (Yoke)"
        case fd = "FD"
        case hdg = "HDG Mode"
        case nav = "NAV Mode"
        case apr = "APR Mode"
        case alt = "ALT Mode"
        case vs = "VS Mode"
        case ias = "IAS Mode"
        case vnav = "VNAV Mode"
        case lvl = "LVL (Blue)"
        case toga = "TO/GA"
        case comSwap = "COM1 Swap"
        case navSwap = "NAV1 Swap"
        case cdi = "CDI GPS/VLOC"
        case obsUnsusp = "OBS / UNSUSP"
        case ident = "XPDR IDENT"
        case pttHold = "PTT (Hold)"

        var id: String { rawValue }
        var isRotary: Bool {
            switch self {
            case .hdgBug, .crsObs, .alt100, .alt1000, .baro, .pitchWheel,
                 .comMhz, .comKhz, .navMhz, .navKhz:
                return true
            default:
                return false
            }
        }
    }

    struct BindingKey: Codable, Hashable {
        let isNote: Bool
        let channel: UInt8
        let number: UInt8

        var label: String {
            "\(isNote ? "Note" : "CC") #\(number) (Ch \(channel + 1))"
        }
    }

    @Published private(set) var connectedSources: [String] = []
    @Published private(set) var bindings: [Action: BindingKey] = [:]
    @Published var learningAction: Action?
    @Published private(set) var lastEventDescription = "No MIDI activity yet"
    @Published private(set) var lastError: String?
    @Published var relativeEncoders: Bool {
        didSet { UserDefaults.standard.set(relativeEncoders, forKey: "midiRelativeEncoders") }
    }

    private weak var link: XPlaneLink?
    private weak var navigator: Navigator?
    private weak var atc: ATCEngine?
    private var client = MIDIClientRef()
    private var inputPort = MIDIPortRef()
    private var lastCCValue: [BindingKey: UInt8] = [:]

    init() {
        relativeEncoders = UserDefaults.standard.bool(forKey: "midiRelativeEncoders")
        if let data = UserDefaults.standard.data(forKey: "midiBindings"),
           let saved = try? JSONDecoder().decode([Action: BindingKey].self, from: data) {
            bindings = saved
        }
    }

    func start(link: XPlaneLink, navigator: Navigator, atc: ATCEngine? = nil) {
        self.link = link
        self.navigator = navigator
        if let atc { self.atc = atc }
        guard client == 0 else { refreshSources(); return }

        let status = MIDIClientCreateWithBlock("XAVIONICS MIDI" as CFString, &client) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshSources() }
        }
        guard status == noErr else {
            lastError = "CoreMIDI client error (\(status))"
            return
        }

        let portStatus = MIDIInputPortCreateWithProtocol(client, "XAVIONICS In" as CFString, ._1_0, &inputPort) { [weak self] eventListPtr, _ in
            var packet = eventListPtr.pointee.packet
            let count = Int(eventListPtr.pointee.numPackets)
            for _ in 0..<count {
                let word = packet.words.0
                let msgType = (word >> 28) & 0xF
                if msgType == 0x2 { // MIDI 1.0 Channel Voice UMP
                    let statusByte = UInt8((word >> 16) & 0xFF)
                    let data1 = UInt8((word >> 8) & 0xFF)
                    let data2 = UInt8(word & 0xFF)
                    Task { @MainActor [weak self] in
                        self?.handleMIDI1(status: statusByte, data1: data1, data2: data2)
                    }
                }
                packet = MIDIEventPacketNext(&packet).pointee
            }
        }
        guard portStatus == noErr else {
            lastError = "CoreMIDI input port error (\(portStatus))"
            return
        }
        lastError = nil
        refreshSources()
    }

    func reconnect() {
        if inputPort != 0 {
            MIDIPortDispose(inputPort)
            inputPort = 0
        }
        if client != 0 {
            MIDIClientDispose(client)
            client = 0
        }
        lastError = nil
        guard let link, let navigator else { return }
        start(link: link, navigator: navigator, atc: atc)
    }

    func refreshSources() {
        let count = MIDIGetNumberOfSources()
        var names: [String] = []
        var firstError: OSStatus?
        for i in 0..<count {
            let src = MIDIGetSource(i)
            let connectStatus = MIDIPortConnectSource(inputPort, src, nil)
            if connectStatus != noErr, firstError == nil {
                firstError = connectStatus
            }
            var cfName: Unmanaged<CFString>?
            if MIDIObjectGetStringProperty(src, kMIDIPropertyDisplayName, &cfName) == noErr,
               let name = cfName?.takeRetainedValue() as String? {
                names.append(name)
            } else {
                names.append("MIDI Device \(i + 1)")
            }
        }
        if let firstError {
            lastError = "CoreMIDI connect error (\(firstError))"
        } else {
            lastError = nil
        }
        connectedSources = names
    }

    func clearBinding(for action: Action) {
        bindings.removeValue(forKey: action)
        saveBindings()
    }

    func clearAllBindings() {
        bindings.removeAll()
        saveBindings()
    }

    private func saveBindings() {
        UserDefaults.standard.set(try? JSONEncoder().encode(bindings), forKey: "midiBindings")
    }

    // MARK: - Message Dispatch

    private func handleMIDI1(status: UInt8, data1: UInt8, data2: UInt8) {
        let cmd = status & 0xF0
        let ch = status & 0x0F
        let isNoteOn = (cmd == 0x90 && data2 > 0)
        let isNoteOff = (cmd == 0x80) || (cmd == 0x90 && data2 == 0)
        let isCC = (cmd == 0xB0)
        guard isNoteOn || isNoteOff || isCC else { return }

        let key = BindingKey(isNote: isNoteOn || isNoteOff, channel: ch, number: data1)
        lastEventDescription = "\(key.label) = \(data2)"

        if let target = learningAction {
            // Avoid accidentally binding NoteOff or CC release (0) when learning a button
            if isNoteOff || (!target.isRotary && isCC && data2 == 0) { return }
            bindings[target] = key
            learningAction = nil
            saveBindings()
            CockpitAudio.shared.playChime()
            return
        }

        guard let match = bindings.first(where: { $0.value == key })?.key else { return }
        if match == .pttHold {
            if isNoteOn || (isCC && data2 >= 64) {
                atc?.beginHoldPTT()
            } else if isNoteOff || (isCC && data2 < 64) {
                atc?.endHoldPTT()
            }
            return
        }
        if match.isRotary {
            let delta = rotaryDelta(for: key, value: data2)
            if delta != 0 { performRotary(match, delta: delta) }
        } else {
            if isNoteOn || (isCC && data2 >= 64) { performButton(match) }
        }
    }

    private func rotaryDelta(for key: BindingKey, value: UInt8) -> Int {
        if relativeEncoders {
            // Supports both standard Binary Offset (65=+1, 63=-1) and 2's complement (1=+1, 127=-1)
            if value == 0 || value == 64 { return 0 }
            if value > 64 && value < 96 { return Int(value) - 64 }
            if value >= 96 { return Int(value) - 128 }
            if value <= 32 { return Int(value) }
            return Int(value) - 64
        } else {
            defer { lastCCValue[key] = value }
            guard let prev = lastCCValue[key] else { return 0 }
            if value == prev {
                if value == 127 { return 1 }
                if value == 0 { return -1 }
                return 0
            }
            return value > prev ? 1 : -1
        }
    }

    private func performRotary(_ action: Action, delta: Int) {
        guard let link, let navigator else { return }
        let d = Double(delta)
        switch action {
        case .hdgBug: link.turn(.headingBug, d)
        case .crsObs:
            if Int(link.values[.source] ?? 2) == 2 && navigator.obsCourse != nil {
                navigator.turnOBS(d)
            } else {
                link.turn(.course, d)
            }
        case .alt100: link.turnAltitude(d)
        case .alt1000: link.turnAltitude(d * 10)
        case .baro: link.turnBaro(d)
        case .pitchWheel: link.nudge(d)
        case .comMhz: link.tuneCom(megahertz: delta, steps: 0)
        case .comKhz: link.tuneCom(megahertz: 0, steps: delta)
        case .navMhz: link.tuneNav(megahertz: delta, steps: 0)
        case .navKhz: link.tuneNav(megahertz: 0, steps: delta)
        default: break
        }
    }

    private func performButton(_ action: Action) {
        guard let link, let navigator else { return }
        switch action {
        case .apToggle: link.press(.autopilot)
        case .apDisc: link.press(.apDisconnect)
        case .fd: if !link.isOn(.autopilot) { link.press(.flightDirector) }
        case .hdg: link.press(.heading)
        case .nav: link.press(.nav)
        case .apr: link.press(.approach)
        case .alt: link.press(.altitude)
        case .vs: link.press(.verticalSpeed)
        case .ias: link.press(.indicatedAirspeed)
        case .vnav: navigator.toggleVNAV()
        case .lvl: link.levelFlight()
        case .toga: link.press(.goAround)
        case .comSwap: link.press(.swapCom1)
        case .navSwap: link.press(.swapNav1)
        case .cdi: navigator.toggleCDI(unit: 1)
        case .obsUnsusp: if navigator.suspended { navigator.unsuspend() } else { navigator.toggleOBS() }
        case .ident: link.press(.ident)
        default: break
        }
    }
}
