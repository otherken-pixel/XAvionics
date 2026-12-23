import SwiftUI

/// Actions shared by the on-screen keys, a keyboard and hardware knobs.
extension XPlaneLink {
    func isOn(_ ref: DataRef, _ level: Double = 1) -> Bool {
        isLive && (values[ref] ?? 0) >= level
    }

    /// Wings level and level flight, engaging the autopilot if it is off.
    /// These are toggles in X-Plane, so press only what is not already on.
    func levelFlight() {
        if !isOn(.autopilot) { press(.autopilot) }
        if !isOn(.rollMode, 2) { press(.level) }
        if !isOn(.altitudeMode, 2) { press(.altitude) }
    }

    /// The nose wheel: changes the target of the active vertical mode.
    func nudge(_ direction: Double) {
        if isOn(.vsMode, 2), let rate = values[.selectedVerticalSpeed] {
            set(.selectedVerticalSpeed, to: rate + direction * 100)
        } else if isOn(.speedMode, 2), let speed = values[.selectedAirspeed] {
            // Nose up means fly slower.
            set(.selectedAirspeed, to: speed - direction)
        } else if !isOn(.altitudeMode, 2) {
            // X-Plane does not let an app change the altitude hold reference.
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
        set(.baro, to: ((value * 100).rounded() + clicks) / 100)
    }

    /// COM 1 standby: whole megahertz, or 25 kHz steps.
    func tuneCom(megahertz: Int, steps: Int) {
        guard let value = values[.com1Standby] else { return }
        var whole = Int(value.rounded()) / 1000 + megahertz
        whole = whole > 136 ? 118 : whole < 118 ? 136 : whole
        let part = ((Int(value.rounded()) % 1000 + steps * 25) % 1000 + 1000) % 1000
        set(.com1Standby, to: Double(whole * 1000 + part))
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
            item("Altitude down", .downArrow) { link.turnAltitude(-1) }
            item("Altitude up", .upArrow) { link.turnAltitude(1) }
            item("Course left", .leftArrow, shift: true) { link.turn(.course, -1) }
            item("Course right", .rightArrow, shift: true) { link.turn(.course, 1) }
            item("Nose down", .downArrow, shift: true) { link.nudge(-1) }
            item("Nose up", .upArrow, shift: true) { link.nudge(1) }
            item("Baro down", "-") { link.turnBaro(-1) }
            item("Baro up", "=") { link.turnBaro(1) }
            item("Baro standard", "s") { link.set(.baro, to: 29.92) }
            item("COM MHz down", "[") { link.tuneCom(megahertz: -1, steps: 0) }
            item("COM MHz up", "]") { link.tuneCom(megahertz: 1, steps: 0) }
            item("COM kHz down", "[", shift: true) { link.tuneCom(megahertz: 0, steps: -1) }
            item("COM kHz up", "]", shift: true) { link.tuneCom(megahertz: 0, steps: 1) }
            item("COM swap", "x") { link.press(.swapCom1) }
        }
        CommandMenu("Autopilot") {
            item("AP", "a") { link.press(.autopilot) }
            item("FD", "f") { if !link.isOn(.autopilot) { link.press(.flightDirector) } }
            item("Yaw damper", "y") { link.press(.yawDamper) }
            item("Level", "l") { link.levelFlight() }
            item("HDG", "g") { link.press(.heading) }
            item("NAV", "n") { link.press(.nav) }
            item("APR", "p") { link.press(.approach) }
            item("ALT", "t") { link.press(.altitude) }
            item("VS", "v") { link.press(.verticalSpeed) }
            item("IAS", "i") { link.press(.indicatedAirspeed) }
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
