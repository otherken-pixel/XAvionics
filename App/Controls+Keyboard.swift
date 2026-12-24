import SwiftUI

/// Actions shared by the on-screen keys, a keyboard and hardware knobs.
extension XPlaneLink {
    func isOn(_ ref: DataRef, _ level: Double = 1) -> Bool {
        isLive && (values[ref] ?? 0) >= level
    }

    /// Wings level and level flight (blue LVL button), engaging the autopilot if it is off.
    func levelFlight() {
        if !isOn(.autopilot) { press(.autopilot) }
        if !isOn(.rollMode, 2) { press(.level) }
        if !isOn(.altitudeMode, 2) { press(.altitude) }
    }

    /// The GFC 500 pitch wheel: changes the target of the active vertical mode.
    /// Moving it while VNAV is coupled smoothly cancels VNAV into VS mode.
    func nudge(_ direction: Double) {
        onPitchWheel?()
        if isOn(.vsMode, 2), let rate = values[.selectedVerticalSpeed] {
            set(.selectedVerticalSpeed, to: rate + direction * 100)
        } else if isOn(.speedMode, 2), let speed = values[.selectedAirspeed] {
            // Nose up means fly slower.
            set(.selectedAirspeed, to: max(50, speed - direction))
        } else if !isOn(.altitudeMode, 2) {
            press(direction > 0 ? .noseUp : .noseDown)
        }
    }

    /// Turns a degrees bug or course.
    func turn(_ ref: DataRef, _ clicks: Double) {
        guard let value = values[ref] else { return }
        set(ref, to: (value.rounded() + clicks + 360).truncatingRemainder(dividingBy: 360))
    }

    func turnAltitude(_ clicks: Double) {
        guard let value = values[.selectedAltitude] else { return }
        set(.selectedAltitude, to: max(0, (value / 100).rounded() * 100 + clicks * 100))
    }

    func turnBaro(_ clicks: Double) {
        guard let value = values[.baro] else { return }
        set(.baro, to: max(28.0, min(31.0, ((value * 100).rounded() + clicks) / 100)))
    }

    /// COM 1 standby: whole megahertz, or 25 kHz steps.
    func tuneCom(megahertz: Int, steps: Int) {
        guard let value = values[.com1Standby] else { return }
        var whole = Int(value.rounded()) / 1000 + megahertz
        whole = whole > 136 ? 118 : whole < 118 ? 136 : whole
        let part = ((Int(value.rounded()) % 1000 + steps * 25) % 1000 + 1000) % 1000
        set(.com1Standby, to: Double(whole * 1000 + part))
    }

    /// NAV 1 standby: whole megahertz, or 50 kHz steps.
    func tuneNav(megahertz: Int, steps: Int) {
        guard let value = values[.nav1Standby] else { return }
        var whole = Int(value.rounded()) / 100 + megahertz
        whole = whole > 117 ? 108 : whole < 108 ? 117 : whole
        let part = ((Int(value.rounded()) % 100 + steps * 5) % 100 + 100) % 100
        set(.nav1Standby, to: Double(whole * 100 + part))
    }
}

/// Keyboard control. A hardware knob box that types these keys works the same way.
struct CockpitCommands: Commands {
    let link: XPlaneLink
    let navigator: Navigator

    var body: some Commands {
        CommandMenu("Knobs") {
            item("Heading left", .leftArrow) { link.turn(.headingBug, -1) }
            item("Heading right", .rightArrow) { link.turn(.headingBug, 1) }
            item("Heading sync", "h") {
                if let heading = link.values[.heading] { link.set(.headingBug, to: heading.rounded()) }
            }
            item("Altitude down (100 ft)", .downArrow) { link.turnAltitude(-1) }
            item("Altitude up (100 ft)", .upArrow) { link.turnAltitude(1) }
            item("Altitude sync", "t", shift: true) {
                if let alt = link.values[.altitude] { link.set(.selectedAltitude, to: (alt / 100).rounded() * 100) }
            }
            item("Course / OBS left", .leftArrow, shift: true) {
                if Int(link.values[.source] ?? 2) == 2 && navigator.obsCourse != nil {
                    navigator.turnOBS(-1)
                } else {
                    link.turn(.course, -1)
                }
            }
            item("Course / OBS right", .rightArrow, shift: true) {
                if Int(link.values[.source] ?? 2) == 2 && navigator.obsCourse != nil {
                    navigator.turnOBS(1)
                } else {
                    link.turn(.course, 1)
                }
            }
            item("Nose down (Pitch wheel)", .downArrow, shift: true) { link.nudge(-1) }
            item("Nose up (Pitch wheel)", .upArrow, shift: true) { link.nudge(1) }
            item("Baro down", "-") { link.turnBaro(-1) }
            item("Baro up", "=") { link.turnBaro(1) }
            item("Baro standard (29.92)", "s") { link.set(.baro, to: 29.92) }
            item("CDI cycle (GPS/VLOC)", "c") {
                if let src = link.values[.source] { link.set(.source, to: Double((Int(src) + 1) % 3)) }
            }
            item("OBS / UNSUSP", "u") {
                if navigator.suspended { navigator.unsuspend() } else { navigator.toggleOBS() }
            }
            item("COM MHz down", "[") { link.tuneCom(megahertz: -1, steps: 0) }
            item("COM MHz up", "]") { link.tuneCom(megahertz: 1, steps: 0) }
            item("COM kHz down", "[", shift: true) { link.tuneCom(megahertz: 0, steps: -1) }
            item("COM kHz up", "]", shift: true) { link.tuneCom(megahertz: 0, steps: 1) }
            item("COM swap", "x") { link.press(.swapCom1) }
            item("NAV MHz down", ",") { link.tuneNav(megahertz: -1, steps: 0) }
            item("NAV MHz up", ".") { link.tuneNav(megahertz: 1, steps: 0) }
            item("NAV kHz down", ",", shift: true) { link.tuneNav(megahertz: 0, steps: -1) }
            item("NAV kHz up", ".", shift: true) { link.tuneNav(megahertz: 0, steps: 1) }
            item("NAV swap", "x", shift: true) { link.press(.swapNav1) }
            item("XPDR IDENT", "i", shift: true) { link.press(.ident) }
            item("Mute / Unmute Cockpit Audio", "m") { CockpitAudio.shared.enabled.toggle() }
        }
        CommandMenu("Autopilot") {
            item("AP Toggle", "a") { link.press(.autopilot) }
            item("AP DISC (Yoke)", "a", shift: true) { link.press(.apDisconnect) }
            item("TO/GA (Go-Around)", "t") { link.press(.goAround) }
            item("FD", "f") { if !link.isOn(.autopilot) { link.press(.flightDirector) } }
            item("Yaw damper", "y") { link.press(.yawDamper) }
            item("Level (LVL)", "l") { link.levelFlight() }
            item("HDG", "g") { link.press(.heading) }
            item("NAV", "n") { link.press(.nav) }
            item("APR", "p") { link.press(.approach) }
            item("ALT", "t") { link.press(.altitude) }
            item("VS", "v") {
                if !link.isOn(.vsMode, 2), let vs = link.values[.verticalSpeed] {
                    link.set(.selectedVerticalSpeed, to: (vs / 100).rounded() * 100)
                }
                link.press(.verticalSpeed)
            }
            item("IAS", "i") {
                if !link.isOn(.speedMode, 2), let ias = link.values[.airspeed], ias > 40 {
                    link.set(.selectedAirspeed, to: ias.rounded())
                }
                link.press(.indicatedAirspeed)
            }
            item("VNAV", "b") { navigator.toggleVNAV() }
            item("TO/GA", "o") { link.press(.goAround) }
            item("Ident", "d") { link.press(.ident) }
        }
    }

    /// Every shortcut uses Option, so plain typing in a text box is left alone.
    private func item(_ title: String, _ key: KeyEquivalent, shift: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .keyboardShortcut(key, modifiers: shift ? [.option, .shift] : .option)
    }
}
