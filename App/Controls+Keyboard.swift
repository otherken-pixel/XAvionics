import SwiftUI

/// Actions shared by the on-screen keys, a keyboard and hardware knobs.
extension XPlaneLink {
    func isOn(_ ref: DataRef, _ level: Double = 1) -> Bool {
        isLive && (values[ref] ?? 0) >= level
    }

    /// Wings level and zero vertical speed (blue LVL button, AFMS §7 p. 7-5–7-6), engaging AP + YD if off.
    func levelFlight() {
        guard isLive else { return }
        if isCompanionRelayed {
            onCompanionLevel?()
            return
        }
        lvlActive = true
        trackMode = false
        if !isOn(.autopilot) { press(.autopilot) }
        if !isOn(.rollMode, 2) { press(.level) }
        // AFMS §7 p. 7-5–7-6: LVL is Wings Level + Zero Vertical Speed, not ALT hold.
        if isBench {
            set(.speedMode, to: 0)
            set(.glideslopeMode, to: 0)
            set(.altitudeMode, to: 0)
            set(.vsMode, to: 2)
            set(.selectedVerticalSpeed, to: 0)
        } else {
            // vertical_speed is a toggle: only press it when VS is not already active.
            if !isOn(.vsMode, 2) { press(.verticalSpeed) }
            set(.selectedVerticalSpeed, to: 0)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(75))
                guard let self, self.lvlActive else { return }
                self.set(.selectedVerticalSpeed, to: 0)
            }
        }
        // Re-assert LVL because press(.level/.verticalSpeed) clears lvlActive for normal button presses.
        lvlActive = true
    }

    /// The GFC 500 UP/DN pitch wheel (AFMS §4 p. 4-3, §7 p. 7-4–7-5):
    /// - VS: ±100 fpm clamped to -2000...+2000 fpm
    /// - IAS: ∓1 kt clamped to 77...(Vne - 10) KIAS
    /// - ALT: ±10 ft clamped to ±200 ft from captured reference altitude
    /// - PIT: ±0.5° nose up/down
    func nudge(_ direction: Double) {
        guard isLive else { return }
        if isCompanionRelayed {
            onCompanionNudge?(direction)
            return
        }
        onPitchWheel?()
        lvlActive = false
        if isOn(.vsMode, 2), let rate = values[.selectedVerticalSpeed] {
            set(.selectedVerticalSpeed, to: Self.clampVS(rate + direction * 100))
        } else if isOn(.speedMode, 2), let speed = values[.selectedAirspeed] {
            let profile = AircraftProfile.current
            let vne = (values[.vne] ?? 0) > 80 ? (values[.vne] ?? profile.vne) : profile.vne
            // Nose up means fly slower.
            set(.selectedAirspeed, to: Self.clampIAS(speed - direction, vne: vne, minKt: profile.uspMinKt))
        } else if isOn(.altitudeMode, 2) {
            let cur = values[.altitudeHoldFt] ?? values[.altitude] ?? 0
            let base = altHoldBaseFt ?? cur
            altHoldBaseFt = base
            let next = Self.clampAltHoldNudge(current: cur, base: base, delta: direction * 10)
            set(.altitudeHoldFt, to: next)
        } else {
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

    /// Engages VS mode at the current vertical speed (0 FPM if level) per AFMS §7 p. 7-5.
    func engageVSAtCurrentRate() {
        let wasVS = isOn(.vsMode, 2)
        press(.verticalSpeed)
        guard !wasVS else { return }
        let curVS = ((values[.verticalSpeed] ?? 0) / 100).rounded() * 100
        let targetVS = Self.clampVS(curVS)
        set(.selectedVerticalSpeed, to: targetVS)
        // On Live X-Plane 12, CMND vertical_speed can reset vvi_dial_fpm on the same frame.
        if !isBench {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(75))
                self?.set(.selectedVerticalSpeed, to: targetVS)
            }
        }
    }

    /// Kept so existing shortcut wiring continues to compile; behavior is current-VS, not ±500.
    func engageVSWithSmartRate() { engageVSAtCurrentRate() }

    /// Engages IAS (FLC) mode synced to current airspeed.
    func engageIASMode() {
        if !isOn(.speedMode, 2), let ias = values[.airspeed], ias > 40 {
            let profile = AircraftProfile.current
            let vne = (values[.vne] ?? 0) > 80 ? (values[.vne] ?? profile.vne) : profile.vne
            set(.selectedAirspeed, to: Self.clampIAS(ias.rounded(), vne: vne, minKt: profile.uspMinKt))
        }
        press(.indicatedAirspeed)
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
    struct Shortcut: Identifiable {
        let menu: String
        let title: String
        let key: KeyEquivalent
        let keyLabel: String
        let shift: Bool
        let action: () -> Void
        var id: String { "\(menu)|\(title)|\(keyLabel)|\(shift)" }
    }

    let link: XPlaneLink
    let navigator: Navigator
    var simulator: FlightSimulator? = nil
    var atc: ATCEngine? = nil

    var shortcuts: [Shortcut] {
        [
            // Knobs
            Shortcut(menu: "Knobs", title: "Heading left", key: .leftArrow, keyLabel: "leftArrow", shift: false) { link.turn(.headingBug, -1) },
            Shortcut(menu: "Knobs", title: "Heading right", key: .rightArrow, keyLabel: "rightArrow", shift: false) { link.turn(.headingBug, 1) },
            Shortcut(menu: "Knobs", title: "Heading sync", key: "h", keyLabel: "h", shift: false) {
                if let heading = link.values[.heading] { link.set(.headingBug, to: heading.rounded()) }
            },
            Shortcut(menu: "Knobs", title: "Altitude down (100 ft)", key: .downArrow, keyLabel: "downArrow", shift: false) { link.turnAltitude(-1) },
            Shortcut(menu: "Knobs", title: "Altitude up (100 ft)", key: .upArrow, keyLabel: "upArrow", shift: false) { link.turnAltitude(1) },
            Shortcut(menu: "Knobs", title: "Altitude sync", key: "t", keyLabel: "t", shift: true) {
                if let alt = link.values[.altitude] { link.set(.selectedAltitude, to: (alt / 100).rounded() * 100) }
            },
            Shortcut(menu: "Knobs", title: "Course / OBS left", key: .leftArrow, keyLabel: "leftArrow", shift: true) {
                if Int(link.values[.source] ?? 2) == 2 && navigator.obsCourse != nil {
                    navigator.turnOBS(-1)
                } else {
                    link.turn(.course, -1)
                }
            },
            Shortcut(menu: "Knobs", title: "Course / OBS right", key: .rightArrow, keyLabel: "rightArrow", shift: true) {
                if Int(link.values[.source] ?? 2) == 2 && navigator.obsCourse != nil {
                    navigator.turnOBS(1)
                } else {
                    link.turn(.course, 1)
                }
            },
            Shortcut(menu: "Knobs", title: "Nose down (Pitch wheel)", key: .downArrow, keyLabel: "downArrow", shift: true) { link.nudge(-1) },
            Shortcut(menu: "Knobs", title: "Nose up (Pitch wheel)", key: .upArrow, keyLabel: "upArrow", shift: true) { link.nudge(1) },
            Shortcut(menu: "Knobs", title: "Baro down", key: "-", keyLabel: "-", shift: false) { link.turnBaro(-1) },
            Shortcut(menu: "Knobs", title: "Baro up", key: "=", keyLabel: "=", shift: false) { link.turnBaro(1) },
            Shortcut(menu: "Knobs", title: "Baro standard (29.92)", key: "s", keyLabel: "s", shift: false) { link.set(.baro, to: 29.92) },
            Shortcut(menu: "Knobs", title: "CDI cycle (GPS/VLOC)", key: "c", keyLabel: "c", shift: false) {
                if let src = link.values[.source] { link.set(.source, to: Double((Int(src) + 1) % 3)) }
            },
            Shortcut(menu: "Knobs", title: "OBS / UNSUSP", key: "u", keyLabel: "u", shift: false) {
                if navigator.suspended { navigator.unsuspend() } else { navigator.toggleOBS() }
            },
            Shortcut(menu: "Knobs", title: "COM MHz down", key: "[", keyLabel: "[", shift: false) { link.tuneCom(megahertz: -1, steps: 0) },
            Shortcut(menu: "Knobs", title: "COM MHz up", key: "]", keyLabel: "]", shift: false) { link.tuneCom(megahertz: 1, steps: 0) },
            Shortcut(menu: "Knobs", title: "COM kHz down", key: "[", keyLabel: "[", shift: true) { link.tuneCom(megahertz: 0, steps: -1) },
            Shortcut(menu: "Knobs", title: "COM kHz up", key: "]", keyLabel: "]", shift: true) { link.tuneCom(megahertz: 0, steps: 1) },
            Shortcut(menu: "Knobs", title: "COM swap", key: "x", keyLabel: "x", shift: false) { link.press(.swapCom1) },
            Shortcut(menu: "Knobs", title: "NAV MHz down", key: ",", keyLabel: ",", shift: false) { link.tuneNav(megahertz: -1, steps: 0) },
            Shortcut(menu: "Knobs", title: "NAV MHz up", key: ".", keyLabel: ".", shift: false) { link.tuneNav(megahertz: 1, steps: 0) },
            Shortcut(menu: "Knobs", title: "NAV kHz down", key: ",", keyLabel: ",", shift: true) { link.tuneNav(megahertz: 0, steps: -1) },
            Shortcut(menu: "Knobs", title: "NAV kHz up", key: ".", keyLabel: ".", shift: true) { link.tuneNav(megahertz: 0, steps: 1) },
            Shortcut(menu: "Knobs", title: "NAV swap", key: "x", keyLabel: "x", shift: true) { link.press(.swapNav1) },
            Shortcut(menu: "Knobs", title: "XPDR IDENT", key: "i", keyLabel: "i", shift: true) { link.press(.ident) },
            Shortcut(menu: "Knobs", title: "Mute / Unmute Cockpit Audio", key: "m", keyLabel: "m", shift: false) { CockpitAudio.shared.enabled.toggle() },

            // Autopilot
            Shortcut(menu: "Autopilot", title: "AP Toggle", key: "a", keyLabel: "a", shift: false) { link.press(.autopilot) },
            Shortcut(menu: "Autopilot", title: "AP DISC (Yoke)", key: "a", keyLabel: "a", shift: true) { link.press(.apDisconnect) },
            Shortcut(menu: "Autopilot", title: "FD", key: "f", keyLabel: "f", shift: false) { if !link.isOn(.autopilot) { link.press(.flightDirector) } },
            Shortcut(menu: "Autopilot", title: "Yaw damper", key: "y", keyLabel: "y", shift: false) { link.press(.yawDamper) },
            Shortcut(menu: "Autopilot", title: "Level (LVL)", key: "l", keyLabel: "l", shift: false) { link.levelFlight() },
            Shortcut(menu: "Autopilot", title: "HDG", key: "g", keyLabel: "g", shift: false) { link.press(.heading) },
            Shortcut(menu: "Autopilot", title: "NAV", key: "n", keyLabel: "n", shift: false) { link.press(.nav) },
            Shortcut(menu: "Autopilot", title: "APR", key: "p", keyLabel: "p", shift: false) { link.press(.approach) },
            Shortcut(menu: "Autopilot", title: "ALT", key: "t", keyLabel: "t", shift: false) { link.press(.altitude) },
            Shortcut(menu: "Autopilot", title: "VS", key: "v", keyLabel: "v", shift: false) {
                link.engageVSAtCurrentRate()
            },
            Shortcut(menu: "Autopilot", title: "IAS", key: "i", keyLabel: "i", shift: false) {
                link.engageIASMode()
            },
            Shortcut(menu: "Autopilot", title: "VNAV", key: "b", keyLabel: "b", shift: false) { navigator.toggleVNAV() },
            Shortcut(menu: "Autopilot", title: "TO/GA (Go-Around)", key: "o", keyLabel: "o", shift: false) { link.press(.goAround) },
            Shortcut(menu: "Autopilot", title: "Ident", key: "d", keyLabel: "d", shift: false) { link.press(.ident) },
            // Offline Trainer
            Shortcut(menu: "Trainer", title: "Push-to-Talk (PTT)", key: .space, keyLabel: "space", shift: false) { atc?.handlePTTPress() },
            Shortcut(menu: "Trainer", title: "Pause / Resume Offline Sim", key: "p", keyLabel: "p", shift: true) { simulator?.togglePause() },
            Shortcut(menu: "Trainer", title: "Cycle Sim Rate (1×–8×)", key: "r", keyLabel: "r", shift: false) { simulator?.cycleSimRate() },
            Shortcut(menu: "Trainer", title: "ATC Say Again", key: "r", keyLabel: "r", shift: true) { atc?.sayAgain() },
        ]
    }

    var body: some Commands {
        CommandMenu("Knobs") {
            ForEach(shortcuts.filter { $0.menu == "Knobs" }) { s in
                Button(s.title, action: s.action)
                    .keyboardShortcut(s.key, modifiers: s.shift ? [.option, .shift] : .option)
            }
        }
        CommandMenu("Autopilot") {
            ForEach(shortcuts.filter { $0.menu == "Autopilot" }) { s in
                Button(s.title, action: s.action)
                    .keyboardShortcut(s.key, modifiers: s.shift ? [.option, .shift] : .option)
            }
        }
        CommandMenu("Trainer") {
            ForEach(shortcuts.filter { $0.menu == "Trainer" }) { s in
                Button(s.title, action: s.action)
                    .keyboardShortcut(s.key, modifiers: s.shift ? [.option, .shift] : .option)
            }
        }
    }
}
