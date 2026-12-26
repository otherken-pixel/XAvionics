import SwiftUI

/// Shared GTX 345 (Rev. F) squawk, VFR, CLR, and FUNC-menu behavior used by
/// Controls, Duo, and the GTN remote transponder page.
enum GTX345Logic {
    static let vfrCode = 1200.0
    static let identSeconds: TimeInterval = 18

    /// Two-code VFR toggle: first press saves the current code and sets 1200;
    /// the next press restores the saved code; further presses keep toggling.
    static func toggleVFR(current: Double, previous: Double, showingVFR: Bool) -> (code: Double, previous: Double, showingVFR: Bool) {
        if showingVFR {
            return (previous, previous, false)
        }
        return (vfrCode, current, true)
    }

    /// Short CLR: backspace one digit. At digit 1 (or with no entry) cancel and keep the last code.
    static func clearShort(_ entry: String) -> (entry: String, cancelled: Bool) {
        if entry.count <= 1 { return ("", true) }
        return (String(entry.dropLast()), false)
    }

    /// Press-and-hold CLR: move the cursor back to digit 1 and keep entry active.
    static func clearHold() -> String { "" }

    /// Squawk codes are octal (Pilot's Guide §2.3). Digits 8 and 9 are never valid.
    static func appendDigit(_ entry: String, _ digit: Int) -> String {
        guard (0...7).contains(digit), entry.count < 4 else { return entry }
        return entry + "\(digit)"
    }

    /// `8▲` / `9▼`: ignored as squawk digits during code entry; otherwise step the FUNC menu.
    enum EightNinePress: Equatable {
        case ignoredDuringSquawkEntry
        case stepMenu(Int)
    }

    static func eightNinePress(up: Bool, squawkEntryActive: Bool) -> EightNinePress {
        if squawkEntryActive { return .ignoredDuringSquawkEntry }
        return .stepMenu(up ? -1 : 1)
    }

    static func modeLabel(_ mode: Int) -> String {
        switch mode {
        case 0: return "OFF"
        case 1: return "SBY"
        case 2: return "ON"
        case 3: return "ALT"
        case 4: return "TEST"
        case 5: return "GND"
        default: return "---"
        }
    }

    /// Pilot-selectable modes on GTX 3X5 Rev. F. GND is automatic and not a key.
    static let selectableModes: [(Int, String)] = [(0, "OFF"), (1, "SBY"), (2, "ON"), (3, "ALT")]

    static func trafficAuralAllowed(radioAltitudeFt: Double?) -> Bool {
        (radioAltitudeFt ?? 0) >= 500
    }

    /// Ground-to-air: SBY (1) or GND (5) automatically becomes ALT (3) when airborne.
    static func shouldAutoSwitchStandbyToAlt(previousOnGround: Bool, nowOnGround: Bool, mode: Int) -> Bool {
        previousOnGround && !nowOnGround && (mode == 1 || mode == 5)
    }

    /// Air-to-ground: ALT (3) automatically becomes GND (5) on touchdown.
    static func shouldAutoSwitchAltToGround(previousOnGround: Bool, nowOnGround: Bool, mode: Int) -> Bool {
        !previousOnGround && nowOnGround && mode == 3
    }

    static func isOnGround(radioAltitudeFt: Double?, groundSpeedKt: Double?) -> Bool {
        onGroundState(radioAltitudeFt: radioAltitudeFt, groundSpeedKt: groundSpeedKt) ?? false
    }

    /// Nil when neither radio altitude nor ground speed is available yet.
    static func onGroundState(radioAltitudeFt: Double?, groundSpeedKt: Double?) -> Bool? {
        guard radioAltitudeFt != nil || groundSpeedKt != nil else { return nil }
        let agl = radioAltitudeFt ?? 0
        let gs = groundSpeedKt ?? 0
        return agl < 40 && gs < 35
    }

    static func wrapIndex(_ index: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return (index % count + count) % count
    }
}

/// Ignores the release that belongs to a completed long-press. A leftover hold is
/// dropped when the next touch begins, so a cancelled gesture cannot swallow it.
struct HoldPressLatch: Equatable {
    private(set) var pressing = false
    private(set) var consumed = false

    mutating func touchBegan() {
        guard !pressing else { return }
        pressing = true
        consumed = false
    }

    mutating func touchEnded() {
        pressing = false
    }

    mutating func holdCompleted() {
        consumed = true
    }

    /// True when this release belongs to a hold and the short action should be skipped.
    mutating func consumeHoldRelease() -> Bool {
        let skip = consumed
        consumed = false
        pressing = false
        return skip
    }
}

private struct HoldReleaseTracking: ViewModifier {
    @Binding var latch: HoldPressLatch
    @GestureState private var touching = false

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .updating($touching) { _, state, _ in state = true }
                    .onChanged { _ in latch.touchBegan() }
                    .onEnded { _ in latch.touchEnded() }
            )
            .onChange(of: touching) { _, isTouching in
                if !isTouching { latch.touchEnded() }
            }
    }
}

private extension View {
    func trackHoldRelease(_ latch: Binding<HoldPressLatch>) -> some View {
        modifier(HoldReleaseTracking(latch: latch))
    }
}

enum GTXMenuGroup: String, CaseIterable {
    case xpdr = "XPDR"
    case tmr = "TMR"
    case alt = "ALT"
    case sys = "SYS"

    var pages: [String] {
        switch self {
        case .xpdr: return ["Flight ID", "1090ES TX"]
        case .tmr: return ["Flight Timer", "Up Counter", "Down Counter"]
        case .alt: return ["Pressure Alt", "Density Alt", "Alt Monitor"]
        case .sys: return ["Bluetooth", "Backlight", "Audio", "ADS-B Status"]
        }
    }
}

/// Full GTX 345 panel-mount face used on Controls and Duo. Scales with the available width.
struct GTX345Panel: View {
    let values: [DataRef: Double]
    let isLive: Bool
    var identUntil: Date? = nil
    var compact: Bool = false
    let set: (DataRef, Double) -> Void
    let press: (XCommand) -> Void
    var toggleVFR: () -> Void
    var previousSquawk: Double = 1200
    var showingVFR: Bool = false

    @State private var entry = ""
    @State private var entryActive = false
    @State private var menu: GTXMenuGroup? = nil
    @State private var pageIndex = 0
    @State private var cursorOn = false
    @State private var clrHold = HoldPressLatch()
    @State private var flightID = "SR22"
    @State private var editingFlightID = false
    @State private var adsbtxOn = true
    @State private var upElapsed: TimeInterval = 0
    @State private var upRunning = false
    @State private var upStarted: Date?
    @State private var downRemaining: TimeInterval = 5 * 60
    @State private var downRunning = false
    @State private var downStarted: Date?
    @State private var flightElapsed: TimeInterval = 0
    @State private var flightStarted: Date?
    @State private var altMonitorOn = false
    @State private var altMonitorRef: Double?
    @State private var bluetoothOn = true
    @State private var backlight = 80
    @State private var audioOn = true
    @AppStorage(SettingKey.displayBrightness) private var brightness = 1.0

    private var xpdrFailed: Bool { (values[.failXpndr] ?? 0) >= 6 }

    private var identLit: Bool {
        !xpdrFailed && ((values[.transponderIdent] ?? 0) >= 1 || (identUntil.map { Date() < $0 } ?? false))
    }

    private var mode: Int { Int(values[.transponderMode] ?? -1) }

    private var squawkText: String {
        if xpdrFailed { return "NO TX" }
        if entryActive {
            return entry + String(repeating: "_", count: max(0, 4 - entry.count))
        }
        return values[.squawk].map { String(format: "%04.0f", $0) } ?? "----"
    }

    var body: some View {
        GeometryReader { geo in
            let tight = compact || geo.size.width < 340
            let keyH: CGFloat = tight ? 36 : 44
            VStack(alignment: .leading, spacing: tight ? 6 : 8) {
                display(tight: tight)
                digitPad(keyH: keyH)
                functionRow(keyH: keyH, tight: tight)
                modeRow(keyH: keyH)
            }
            .padding(tight ? 8 : 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(minHeight: compact ? 280 : 320)
        .disabled(!isLive)
        .onReceive(Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()) { _ in
            tickTimers()
        }
    }

    private func display(tight: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    if identLit {
                        Text("IDENT").font(.caption.bold()).foregroundStyle(.yellow)
                    } else {
                        Text("XPDR").font(.caption.bold()).foregroundStyle(.gray)
                    }
                    if !xpdrFailed && (values[.transponderLight] ?? 0) >= 0.5 {
                        Text("R").font(.caption.bold()).foregroundStyle(.green)
                    }
                    Text(xpdrFailed ? "FAIL" : GTX345Logic.modeLabel(mode))
                        .font(.caption.bold())
                        .foregroundStyle(xpdrFailed ? .red : (mode == 3 ? .green : .white))
                }
                Text(squawkText)
                    .font((tight ? Font.title : Font.largeTitle).monospacedDigit().bold())
                    .foregroundStyle(xpdrFailed ? .red : (entryActive ? .cyan : .green))
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text(pressureAltText)
                    .font(.caption.monospacedDigit()).foregroundStyle(.cyan)
            }
            Spacer(minLength: 4)
            if let menu {
                menuPane(menu, tight: tight)
            }
        }
    }

    private var pressureAltText: String {
        guard let alt = values[.altitude], let baro = values[.baro] else { return "PA ----" }
        let pa = ((alt + (29.92 - baro) * 1000) / 100).rounded() * 100
        return pa >= 18000 ? String(format: "FL%03.0f", pa / 100) : String(format: "PA %.0f", pa)
    }

    private func menuPane(_ group: GTXMenuGroup, tight: Bool) -> some View {
        let pages = group.pages
        let title = pages[min(pageIndex, pages.count - 1)]
        return VStack(alignment: .trailing, spacing: 2) {
            Text(group.rawValue).font(.caption2.bold()).foregroundStyle(.cyan)
            Text(title).font(.caption.bold()).foregroundStyle(cursorOn ? .black : .white)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(cursorOn ? Color.cyan : Color.clear, in: RoundedRectangle(cornerRadius: 4))
            Text(menuValue(group, title: title))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.green)
                .lineLimit(2).minimumScaleFactor(0.7)
                .multilineTextAlignment(.trailing)
        }
        .frame(maxWidth: tight ? 120 : 160, alignment: .trailing)
    }

    private func menuValue(_ group: GTXMenuGroup, title: String) -> String {
        switch (group, title) {
        case (.xpdr, "Flight ID"): return editingFlightID ? flightID + "_" : flightID
        case (.xpdr, _): return adsbtxOn ? "ON" : "OFF"
        case (.tmr, "Flight Timer"): return formatTime(flightElapsedNow)
        case (.tmr, "Up Counter"): return formatTime(upElapsedNow)
        case (.tmr, _): return formatTime(downRemainingNow)
        case (.alt, "Pressure Alt"): return pressureAltText
        case (.alt, "Density Alt"):
            let sat = values[.airTemp] ?? 15
            let pa = pressureAltitude
            let isa = 15.0 - 0.0019812 * pa
            let da = pa + (sat - isa) * 120.0
            return String(format: "DA %.0f  SAT %.0f°", da, sat)
        case (.alt, _):
            if altMonitorOn, let ref = altMonitorRef, let alt = values[.altitude] {
                return String(format: "%@  Δ%.0f", "ON", alt - ref)
            }
            return "OFF"
        case (.sys, "Bluetooth"): return bluetoothOn ? "ON" : "OFF"
        case (.sys, "Backlight"): return "\(backlight)%"
        case (.sys, "Audio"): return audioOn ? "ON" : "OFF"
        case (.sys, _): return xpdrFailed ? "FAIL" : (isLive ? "RECEIVING" : "NO DATA")
        }
    }

    private var pressureAltitude: Double {
        guard let alt = values[.altitude], let baro = values[.baro] else { return 0 }
        return alt + (29.92 - baro) * 1000
    }

    private var upElapsedNow: TimeInterval {
        upElapsed + (upRunning ? Date().timeIntervalSince(upStarted ?? Date()) : 0)
    }
    private var downRemainingNow: TimeInterval {
        max(0, downRemaining - (downRunning ? Date().timeIntervalSince(downStarted ?? Date()) : 0))
    }
    private var flightElapsedNow: TimeInterval {
        flightElapsed + (flightStarted.map { Date().timeIntervalSince($0) } ?? 0)
    }

    private func formatTime(_ t: TimeInterval) -> String {
        let s = Int(t)
        return String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
    }

    private func tickTimers() {
        let airborne = !GTX345Logic.isOnGround(radioAltitudeFt: values[.radioAltitude],
                                               groundSpeedKt: values[.groundSpeed])
        if airborne {
            if flightStarted == nil { flightStarted = Date() }
        } else if let start = flightStarted {
            flightElapsed += Date().timeIntervalSince(start)
            flightStarted = nil
        }
        if downRunning, downRemainingNow <= 0 {
            downRunning = false
            downRemaining = 0
            CockpitAudio.shared.playChime()
        }
    }

    private func digitPad(keyH: CGFloat) -> some View {
        VStack(spacing: 6) {
            ForEach([[0, 1, 2, 3], [4, 5, 6, 7]], id: \.self) { row in
                HStack(spacing: 6) {
                    ForEach(row, id: \.self) { digit in
                        xpdrKey("\(digit)", height: keyH) { enterDigit(digit) }
                    }
                }
            }
        }
    }

    private func functionRow(keyH: CGFloat, tight: Bool) -> some View {
        let labels = tight
            ? ["FUNC", "CRSR", "ENT", "CLR", "IDNT"]
            : ["FUNC", "CRSR", "ENT", "START", "8▲", "9▼", "CLR", "VFR", "IDNT"]
        return VStack(spacing: 6) {
            HStack(spacing: 4) {
                ForEach(labels, id: \.self) { label in
                    functionKey(label, height: keyH)
                }
            }
            if tight {
                HStack(spacing: 4) {
                    xpdrKey("START", height: keyH) { handleFunction("START") }
                    xpdrKey("8▲", height: keyH) { handleFunction("8▲") }
                    xpdrKey("9▼", height: keyH) { handleFunction("9▼") }
                    xpdrKey("VFR", height: keyH) { handleFunction("VFR") }
                }
            }
        }
    }

    private func modeRow(keyH: CGFloat) -> some View {
        HStack(spacing: 4) {
            ForEach(GTX345Logic.selectableModes, id: \.0) { mode, name in
                xpdrKey(name, lit: isLive && self.mode == mode, height: keyH) {
                    set(.transponderMode, Double(mode))
                    menu = nil
                }
            }
        }
    }

    @ViewBuilder
    private func functionKey(_ label: String, height: CGFloat) -> some View {
        let key = xpdrKey(label, lit: label == "IDNT" && identLit, height: height) {
            if label == "CLR", clrHold.consumeHoldRelease() { return }
            handleFunction(label)
        }
        if label == "CLR" {
            key
                .trackHoldRelease($clrHold)
                .simultaneousGesture(LongPressGesture(minimumDuration: 0.7).onEnded { _ in
                    clrHold.holdCompleted()
                    holdClear()
                })
        } else {
            key
        }
    }

    private func xpdrKey(_ title: String, lit: Bool = false, height: CGFloat, action: @escaping () -> Void) -> some View {
        Button {
            CockpitHaptics.softkeyTap()
            action()
        } label: {
            Text(title)
                .font(.system(size: height < 40 ? 12 : 14, weight: .bold))
                .lineLimit(1).minimumScaleFactor(0.55)
                .foregroundStyle(lit ? .black : .white)
                .frame(maxWidth: .infinity, minHeight: height)
                .background(lit ? Color.green : Color(white: 0.2), in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
    }

    private func enterDigit(_ digit: Int) {
        if editingFlightID { return }
        if menu != nil && cursorOn { return }
        entryActive = true
        entry = GTX345Logic.appendDigit(entry, digit)
        if entry.count == 4, let code = Double(entry) {
            set(.squawk, code)
            entry = ""
            entryActive = false
        }
    }

    private func handleFunction(_ label: String) {
        switch label {
        case "FUNC":
            entryActive = false
            entry = ""
            editingFlightID = false
            if let menu, let idx = GTXMenuGroup.allCases.firstIndex(of: menu) {
                self.menu = GTXMenuGroup.allCases[(idx + 1) % GTXMenuGroup.allCases.count]
            } else {
                menu = .xpdr
            }
            pageIndex = 0
            cursorOn = false
        case "CRSR":
            if entryActive {
                entry = ""
                entryActive = false
            } else if menu != nil {
                cursorOn.toggle()
            }
        case "ENT":
            acknowledgeMenu()
        case "START", "START/STOP":
            toggleActiveTimer()
        case "8▲":
            applyEightNine(up: true)
        case "9▼":
            applyEightNine(up: false)
        case "CLR":
            shortClear()
        case "VFR":
            entry = ""
            entryActive = false
            toggleVFR()
        case "IDNT":
            press(.ident)
        default:
            break
        }
    }

    private func shortClear() {
        if menu != nil && !entryActive {
            menu = nil
            cursorOn = false
            editingFlightID = false
            return
        }
        let result = GTX345Logic.clearShort(entry)
        entry = result.entry
        if result.cancelled { entryActive = false }
        else { entryActive = true }
    }

    private func holdClear() {
        entry = GTX345Logic.clearHold()
        entryActive = true
        CockpitHaptics.modeEngage()
    }

    private func applyEightNine(up: Bool) {
        switch GTX345Logic.eightNinePress(up: up, squawkEntryActive: entryActive) {
        case .ignoredDuringSquawkEntry:
            return
        case .stepMenu(let delta):
            stepMenu(delta)
        }
    }

    private func stepMenu(_ delta: Int) {
        guard let menu else { return }
        let count = menu.pages.count
        pageIndex = (pageIndex + delta + count) % count
        if menu == .sys, cursorOn, menu.pages[pageIndex] == "Backlight" {
            backlight = min(100, max(10, backlight + (delta > 0 ? -10 : 10)))
            brightness = Double(backlight) / 100
        }
    }

    private func acknowledgeMenu() {
        guard let menu, cursorOn else { return }
        let title = menu.pages[safe: pageIndex] ?? ""
        switch (menu, title) {
        case (.xpdr, "Flight ID"): editingFlightID.toggle()
        case (.xpdr, _): adsbtxOn.toggle()
        case (.tmr, "Up Counter"):
            upElapsed = 0; upRunning = false; upStarted = nil
        case (.tmr, "Down Counter"):
            downRemaining = 5 * 60; downRunning = false; downStarted = nil
        case (.tmr, _):
            flightElapsed = 0; flightStarted = nil
        case (.alt, "Alt Monitor"):
            altMonitorOn.toggle()
            altMonitorRef = altMonitorOn ? values[.altitude] : nil
        case (.sys, "Bluetooth"): bluetoothOn.toggle()
        case (.sys, "Audio"):
            audioOn.toggle()
            CockpitAudio.shared.enabled = audioOn
        default: break
        }
    }

    private func toggleActiveTimer() {
        guard menu == .tmr else { return }
        switch menu?.pages[safe: pageIndex] {
        case "Up Counter":
            if upRunning {
                upElapsed = upElapsedNow
                upRunning = false
                upStarted = nil
            } else {
                upRunning = true
                upStarted = Date()
            }
        case "Down Counter":
            if downRunning {
                downRemaining = downRemainingNow
                downRunning = false
                downStarted = nil
            } else {
                downRunning = true
                downStarted = Date()
            }
        default:
            if flightStarted != nil {
                flightElapsed = flightElapsedNow
                flightStarted = nil
            } else {
                flightStarted = Date()
            }
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

/// Compact GTN remote transponder controls (GTX 3X5 §2.5): mode, squawk, VFR, CLR, IDNT.
struct GTX345RemotePad: View {
    let values: [DataRef: Double]
    let isLive: Bool
    var identUntil: Date? = nil
    let set: (DataRef, Double) -> Void
    let press: (XCommand) -> Void
    var toggleVFR: () -> Void
    @Binding var typed: String
    @State private var clrHold = HoldPressLatch()

    private var xpdrFailed: Bool { (values[.failXpndr] ?? 0) >= 6 }

    private var identLit: Bool {
        !xpdrFailed && ((values[.transponderIdent] ?? 0) >= 1 || (identUntil.map { Date() < $0 } ?? false))
    }
    private var mode: Int { Int(values[.transponderMode] ?? -1) }
    private var squawk: String { values[.squawk].map { String(format: "%04.0f", $0) } ?? "----" }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(xpdrFailed ? "NO TX" : (typed.isEmpty ? squawk : typed + String(repeating: "_", count: 4 - typed.count)))
                    .font(.system(size: 32, weight: .bold).monospacedDigit())
                    .foregroundStyle(xpdrFailed ? .red : .cyan)
                    .lineLimit(1).minimumScaleFactor(0.6)
                Spacer()
                if identLit {
                    Text("IDENT").font(.caption.bold()).foregroundStyle(.yellow)
                }
                Text(xpdrFailed ? "FAIL" : GTX345Logic.modeLabel(mode))
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(xpdrFailed ? .red : (mode == 3 ? .green : .white))
            }
            .padding(.horizontal, 8)
            HStack(spacing: 6) {
                ForEach(0..<8, id: \.self) { digit in
                    remoteKey("\(digit)") {
                        typed = GTX345Logic.appendDigit(typed, digit)
                        if typed.count == 4, let code = Double(typed) {
                            set(.squawk, code)
                            typed = ""
                        }
                    }
                }
            }
            HStack(spacing: 6) {
                remoteKey("CLR") {
                    if clrHold.consumeHoldRelease() { return }
                    let result = GTX345Logic.clearShort(typed)
                    typed = result.cancelled ? "" : result.entry
                }
                .trackHoldRelease($clrHold)
                .simultaneousGesture(LongPressGesture(minimumDuration: 0.7).onEnded { _ in
                    clrHold.holdCompleted()
                    typed = GTX345Logic.clearHold()
                })
                remoteKey("VFR") { typed = ""; toggleVFR() }
                remoteKey("IDNT", lit: identLit) { press(.ident) }
            }
            HStack(spacing: 6) {
                ForEach(GTX345Logic.selectableModes, id: \.0) { mode, name in
                    remoteKey(name, lit: self.mode == mode) { set(.transponderMode, Double(mode)) }
                }
            }
        }
    }

    private func remoteKey(_ title: String, lit: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.6)
                .foregroundStyle(lit ? .black : .white)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(lit ? Color.green : Color.black, in: RoundedRectangle(cornerRadius: 5))
                .overlay { RoundedRectangle(cornerRadius: 5).stroke(Color(white: 0.4), lineWidth: 1) }
        }
        .buttonStyle(.plain)
        .disabled(!isLive)
    }
}
