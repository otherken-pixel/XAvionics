import Foundation
import SwiftUI
import UIKit

/// User-customizable hardware keyboard shortcut manager with true key-down / key-up support
/// (enabling hold-Spacebar-to-talk, release-to-send PTT) on both Mac (Designed for iPad) and iPadOS.
@MainActor
final class KeyboardShortcutManager: ObservableObject {
    enum Action: String, CaseIterable, Codable, Identifiable {
        // ATC & Radio
        case pttHold = "PTT (Hold to Talk)"
        case sayAgain = "ATC Say Again"
        case sayAgainNumbers = "ATC Say Again Numbers"
        case toggleATCDrawer = "Open / Close ATC Drawer"

        // Autopilot (GFC 500)
        case apToggle = "AP Toggle"
        case apDisc = "AP DISC (Yoke)"
        case fd = "FD"
        case yd = "Yaw Damper (YD)"
        case lvl = "Level (LVL)"
        case hdg = "HDG Mode"
        case nav = "NAV Mode"
        case apr = "APR Mode"
        case alt = "ALT Mode"
        case vs = "VS Mode"
        case ias = "IAS Mode"
        case vnav = "VNAV Mode"
        case toga = "TO/GA (Go-Around)"

        // Knobs & Radios
        case hdgSync = "HDG Sync"
        case altSync = "ALT Sync"
        case baroStd = "Baro Standard (29.92)"
        case comSwap = "COM1 Swap"
        case navSwap = "NAV1 Swap"
        case cdi = "CDI GPS / VLOC"
        case obsUnsusp = "OBS / UNSUSP"
        case ident = "XPDR IDENT"
        case muteAudio = "Mute / Unmute Audio"

        // Offline Trainer
        case simPause = "Pause / Resume Offline Sim"
        case simRate = "Cycle Sim Rate (1×–8×)"

        var id: String { rawValue }

        var isHoldAction: Bool { self == .pttHold }

        var category: String {
            switch self {
            case .pttHold, .sayAgain, .sayAgainNumbers, .toggleATCDrawer:
                return "ATC & Radio"
            case .apToggle, .apDisc, .fd, .yd, .lvl, .hdg, .nav, .apr, .alt, .vs, .ias, .vnav, .toga:
                return "Autopilot (GFC 500)"
            case .hdgSync, .altSync, .baroStd, .comSwap, .navSwap, .cdi, .obsUnsusp, .ident, .muteAudio:
                return "Knobs & Radios"
            case .simPause, .simRate:
                return "Offline Trainer"
            }
        }
    }

    struct KeyCombo: Codable, Hashable {
        /// `UIKeyboardHIDUsage.rawValue` (e.g. 44 = Spacebar)
        let hidUsage: Int
        /// Bitmask of option(1), shift(2), command(4), control(8)
        let modifiers: Int
        /// Human-readable key label (e.g. "Space", "A", "R")
        let keyName: String

        var displayLabel: String {
            var parts: [String] = []
            if (modifiers & 8) != 0 { parts.append("⌃") }
            if (modifiers & 1) != 0 { parts.append("⌥") }
            if (modifiers & 2) != 0 { parts.append("⇧") }
            if (modifiers & 4) != 0 { parts.append("⌘") }
            parts.append(keyName)
            return parts.joined(separator: "")
        }

        static func modifierBits(from flags: UIKeyModifierFlags) -> Int {
            var bits = 0
            if flags.contains(.alternate) { bits |= 1 }
            if flags.contains(.shift) { bits |= 2 }
            if flags.contains(.command) { bits |= 4 }
            if flags.contains(.control) { bits |= 8 }
            return bits
        }

        @MainActor
        static func from(key: UIKey) -> KeyCombo? {
            let code = key.keyCode
            // Ignore pure modifier presses
            let modifierCodes: Set<UIKeyboardHIDUsage> = [
                .keyboardLeftControl, .keyboardRightControl,
                .keyboardLeftShift, .keyboardRightShift,
                .keyboardLeftAlt, .keyboardRightAlt,
                .keyboardLeftGUI, .keyboardRightGUI,
                .keyboardCapsLock
            ]
            guard !modifierCodes.contains(code), code.rawValue != 0 else { return nil }
            let mods = modifierBits(from: key.modifierFlags)
            let name = Self.readableName(for: key)
            return KeyCombo(hidUsage: code.rawValue, modifiers: mods, keyName: name)
        }

        @MainActor
        private static func readableName(for key: UIKey) -> String {
            switch key.keyCode {
            case .keyboardSpacebar: return "Space"
            case .keyboardReturnOrEnter: return "Return"
            case .keyboardEscape: return "Esc"
            case .keyboardTab: return "Tab"
            case .keyboardDeleteOrBackspace: return "Delete"
            case .keyboardUpArrow: return "↑"
            case .keyboardDownArrow: return "↓"
            case .keyboardLeftArrow: return "←"
            case .keyboardRightArrow: return "→"
            default:
                let chars = key.charactersIgnoringModifiers.trimmingCharacters(in: .whitespacesAndNewlines)
                if !chars.isEmpty { return chars.uppercased() }
                return "Key \(key.keyCode.rawValue)"
            }
        }
    }

    @Published private(set) var bindings: [Action: KeyCombo] = [:]
    @Published var learningAction: Action? = nil
    @Published private(set) var lastKeyEvent: String = ""

    private weak var link: XPlaneLink?
    private weak var navigator: Navigator?
    private weak var simulator: FlightSimulator?
    private weak var atc: ATCEngine?
    var onToggleATCDrawer: (() -> Void)?
    private var activeHoldKeys: Set<Int> = []

    static let defaults: [Action: KeyCombo] = [
        .pttHold: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardSpacebar.rawValue, modifiers: 0, keyName: "Space"),
        .sayAgain: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardR.rawValue, modifiers: 3, keyName: "R"), // ⌥⇧R
        .sayAgainNumbers: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardN.rawValue, modifiers: 3, keyName: "N"), // ⌥⇧N
        .toggleATCDrawer: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardT.rawValue, modifiers: 1, keyName: "T"), // ⌥T
        .apToggle: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardA.rawValue, modifiers: 1, keyName: "A"),
        .apDisc: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardA.rawValue, modifiers: 3, keyName: "A"),
        .fd: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardF.rawValue, modifiers: 1, keyName: "F"),
        .yd: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardY.rawValue, modifiers: 1, keyName: "Y"),
        .lvl: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardL.rawValue, modifiers: 1, keyName: "L"),
        .hdg: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardG.rawValue, modifiers: 1, keyName: "G"),
        .nav: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardN.rawValue, modifiers: 1, keyName: "N"),
        .apr: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardP.rawValue, modifiers: 1, keyName: "P"),
        .alt: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardT.rawValue, modifiers: 3, keyName: "T"),
        .vs: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardV.rawValue, modifiers: 1, keyName: "V"),
        .ias: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardI.rawValue, modifiers: 1, keyName: "I"),
        .vnav: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardB.rawValue, modifiers: 1, keyName: "B"),
        .toga: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardO.rawValue, modifiers: 1, keyName: "O"),
        .hdgSync: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardH.rawValue, modifiers: 1, keyName: "H"),
        .baroStd: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardS.rawValue, modifiers: 1, keyName: "S"),
        .comSwap: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardX.rawValue, modifiers: 1, keyName: "X"),
        .navSwap: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardX.rawValue, modifiers: 3, keyName: "X"),
        .cdi: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardC.rawValue, modifiers: 1, keyName: "C"),
        .obsUnsusp: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardU.rawValue, modifiers: 1, keyName: "U"),
        .ident: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardD.rawValue, modifiers: 1, keyName: "D"),
        .muteAudio: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardM.rawValue, modifiers: 1, keyName: "M"),
        .simPause: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardP.rawValue, modifiers: 3, keyName: "P"),
        .simRate: KeyCombo(hidUsage: UIKeyboardHIDUsage.keyboardR.rawValue, modifiers: 1, keyName: "R"),
    ]

    init() {
        if let data = UserDefaults.standard.data(forKey: "customKeyboardBindings"),
           let saved = try? JSONDecoder().decode([Action: KeyCombo].self, from: data),
           !saved.isEmpty {
            bindings = saved
        } else {
            bindings = Self.defaults
        }
    }

    func attach(link: XPlaneLink, navigator: Navigator, simulator: FlightSimulator, atc: ATCEngine) {
        self.link = link
        self.navigator = navigator
        self.simulator = simulator
        self.atc = atc
    }

    func bindingLabel(for action: Action) -> String {
        bindings[action]?.displayLabel ?? "Unbound"
    }

    func clearBinding(for action: Action) {
        bindings.removeValue(forKey: action)
        save()
    }

    func resetToDefaults() {
        bindings = Self.defaults
        learningAction = nil
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(bindings) {
            UserDefaults.standard.set(data, forKey: "customKeyboardBindings")
        }
    }

    // MARK: - Key Down / Key Up Dispatch (returns true if consumed)

    @discardableResult
    func handleKeyDown(_ key: UIKey) -> Bool {
        guard let combo = KeyCombo.from(key: key) else { return false }
        lastKeyEvent = "↓ \(combo.displayLabel)"

        // Learning mode in Settings
        if let target = learningAction {
            if key.keyCode == .keyboardEscape {
                learningAction = nil
                return true
            }
            // Remove any duplicate binding using the exact same combo
            for (act, existing) in bindings where existing == combo {
                bindings.removeValue(forKey: act)
            }
            bindings[target] = combo
            learningAction = nil
            save()
            CockpitAudio.shared.playChime()
            return true
        }

        guard let match = bindings.first(where: { $0.value == combo })?.key else { return false }

        if match.isHoldAction {
            // Ignore OS key-repeat events while already holding
            guard !activeHoldKeys.contains(combo.hidUsage) else { return true }
            activeHoldKeys.insert(combo.hidUsage)
            atc?.beginHoldPTT()
            return true
        }

        performAction(match)
        return true
    }

    @discardableResult
    func handleKeyUp(_ key: UIKey) -> Bool {
        let usage = key.keyCode.rawValue
        guard activeHoldKeys.contains(usage) else { return false }
        activeHoldKeys.remove(usage)
        lastKeyEvent = "↑ \(key.keyCode == .keyboardSpacebar ? "Space" : key.charactersIgnoringModifiers.uppercased())"
        atc?.endHoldPTT()
        return true
    }

    func cancelAllHolds() {
        guard !activeHoldKeys.isEmpty else { return }
        activeHoldKeys.removeAll()
        atc?.endHoldPTT()
    }

    private func performAction(_ action: Action) {
        switch action {
        case .pttHold: break
        case .sayAgain: atc?.sayAgain()
        case .sayAgainNumbers: atc?.sayAgainNumbers()
        case .toggleATCDrawer: onToggleATCDrawer?()
        case .apToggle: link?.press(.autopilot)
        case .apDisc: link?.press(.apDisconnect)
        case .fd: if link?.isOn(.autopilot) == false { link?.press(.flightDirector) }
        case .yd: link?.press(.yawDamper)
        case .lvl: link?.levelFlight()
        case .hdg: link?.press(.heading)
        case .nav: link?.press(.nav)
        case .apr: link?.press(.approach)
        case .alt: link?.press(.altitude)
        case .vs: link?.engageVSWithSmartRate()
        case .ias: link?.engageIASMode()
        case .vnav: navigator?.toggleVNAV()
        case .toga: link?.press(.goAround)
        case .hdgSync:
            if let hdg = link?.values[.heading] { link?.set(.headingBug, to: hdg.rounded()) }
        case .altSync:
            if let alt = link?.values[.altitude] { link?.set(.selectedAltitude, to: (alt / 100).rounded() * 100) }
        case .baroStd: link?.set(.baro, to: 29.92)
        case .comSwap: link?.press(.swapCom1)
        case .navSwap: link?.press(.swapNav1)
        case .cdi: navigator?.toggleCDI(unit: 1)
        case .obsUnsusp:
            if navigator?.suspended == true { navigator?.unsuspend() } else { navigator?.toggleOBS() }
        case .ident: link?.press(.ident)
        case .muteAudio: CockpitAudio.shared.enabled.toggle()
        case .simPause: simulator?.togglePause()
        case .simRate: simulator?.cycleSimRate()
        }
    }
}

// MARK: - UIResponder Hardware Key Listener Overlay (Non-Intrusive, Yields to TextFields)

struct HardwareKeyCaptureOverlay: UIViewControllerRepresentable {
    let manager: KeyboardShortcutManager

    func makeUIViewController(context: Context) -> KeyCaptureViewController {
        let vc = KeyCaptureViewController()
        vc.manager = manager
        return vc
    }

    func updateUIViewController(_ uiViewController: KeyCaptureViewController, context: Context) {
        uiViewController.manager = manager
        uiViewController.ensureResponderIfIdle()
    }

    final class KeyCaptureViewController: UIViewController {
        weak var manager: KeyboardShortcutManager?

        override var canBecomeFirstResponder: Bool { true }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            ensureResponderIfIdle()
        }

        func ensureResponderIfIdle() {
            // Only become first responder when no text field / editor is currently focused
            guard !isTextInputFocused() else { return }
            if !isFirstResponder {
                _ = becomeFirstResponder()
            }
        }

        private func isTextInputFocused() -> Bool {
            guard let win = view.window else { return false }
            return Self.findFirstResponder(in: win) is UITextInput
        }

        private static func findFirstResponder(in view: UIView) -> UIResponder? {
            if view.isFirstResponder { return view }
            for sub in view.subviews {
                if let found = findFirstResponder(in: sub) { return found }
            }
            return nil
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            guard !isTextInputFocused(), let manager else {
                super.pressesBegan(presses, with: event)
                return
            }
            var handled = false
            for press in presses {
                if let key = press.key, manager.handleKeyDown(key) {
                    handled = true
                }
            }
            if !handled { super.pressesBegan(presses, with: event) }
        }

        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            guard let manager else {
                super.pressesEnded(presses, with: event)
                return
            }
            var handled = false
            for press in presses {
                if let key = press.key, manager.handleKeyUp(key) {
                    handled = true
                }
            }
            if !handled { super.pressesEnded(presses, with: event) }
        }

        override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            manager?.cancelAllHolds()
            super.pressesCancelled(presses, with: event)
        }
    }
}
