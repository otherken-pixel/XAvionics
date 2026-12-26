import SwiftUI

/// Garmin GI 275 Standby Electronic Flight Instrument (3.125" round bezel).
/// Dual-concentric knob, four ADI corner touch buttons, swipe-up Page Menu,
/// 60-minute backup battery, and Red/Yellow X failure flags (Pilot's Guide §1.3–1.4).
enum GI275Battery {
    static let durationMinutes = 60

    static func minutesLeft(onBattery: Bool, started: Date?, now: Date) -> Int {
        guard onBattery, let start = started else { return durationMinutes }
        return max(0, durationMinutes - Int(now.timeIntervalSince(start) / 60))
    }
}

struct GI275View: View {
    @ObservedObject var navigator: Navigator
    let values: [DataRef: Double]
    let isLive: Bool
    let set: (DataRef, Double) -> Void
    var gfc: GFC500Status = GFC500Status()
    var toggleESP: () -> Void = {}

    private enum Page: String, CaseIterable { case adi = "ADI", hsi = "HSI" }
    private enum CornerField { case airspeed, altitude, heading, baro }
    private enum MenuItem: String, CaseIterable {
        case messages = "Messages"
        case backlight = "Backlight"
        case options = "Options"
        case system = "System"
        case esp = "ESP"
    }

    @State private var page = Page.adi
    @State private var stbyBaroOffset = 0.0
    @State private var selectedBugIAS: Double?
    @State private var selectedBugAlt: Double?
    @State private var selectedHeading: Double?
    @State private var activeField: CornerField?
    @State private var menuOpen = false
    @State private var menuIndex = 0
    @State private var keypad: CornerField?
    @State private var keypadText = ""
    @State private var batteryStarted: Date?
    @State private var batteryNow = Date()
    @State private var knobTurned = 0
    @State private var knobOuter = false
    @State private var knobHold = HoldPressLatch()
    @GestureState private var knobTouching = false
    @AppStorage(SettingKey.displayBrightness) private var brightness = 1.0

    private let cyan = Color(red: 0, green: 0.90, blue: 1)
    private let magenta = Color(red: 1, green: 0.24, blue: 0.94)
    private let green = Color(red: 0.18, green: 0.90, blue: 0.42)

    private var stbyBaro: Double { (values[.baro] ?? 29.92) + stbyBaroOffset }
    private var stbyAltitude: Double? {
        guard let alt = values[.altitude] else { return nil }
        return alt + stbyBaroOffset * 1000.0
    }
    private var onBattery: Bool {
        (values[.failBus1] ?? 0) >= 6 || (values[.volts] ?? 28) < 22
    }
    private var batteryMinutesLeft: Int {
        GI275Battery.minutesLeft(onBattery: onBattery, started: batteryStarted, now: batteryNow)
    }
    private var ahrsFailed: Bool { (values[.failAhars] ?? 0) >= 6 }
    private var airDataFailed: Bool { (values[.failPitot] ?? 0) >= 6 || (values[.failStatic] ?? 0) >= 6 }
    private var headingFailed: Bool { (values[.failHeading] ?? 0) >= 6 }
    private var primaryPFDFault: Bool { ahrsFailed || airDataFailed }

    var body: some View {
        GeometryReader { space in
            let side = min(space.size.width, space.size.height * 0.92)
            let compact = side < 260
            ZStack {
                RoundedRectangle(cornerRadius: side * 0.12)
                    .fill(Color(white: 0.12))
                    .overlay(RoundedRectangle(cornerRadius: side * 0.12).stroke(Color(white: 0.3), lineWidth: 2))

                instrumentFace(side: side)
                    .frame(width: side * 0.78, height: side * 0.78)
                    .overlay(Circle().stroke(Color(white: 0.45), lineWidth: 3))

                cornerButtons(side: side, compact: compact)
                dualKnob(side: side, compact: compact)

                VStack {
                    statusBar(side: side)
                    Spacer()
                }

                if menuOpen { pageMenu(side: side, compact: compact) }
                if let keypad { keypadOverlay(keypad, side: side) }
            }
            .frame(width: side, height: side)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .gesture(swipeGesture)
        }
        .foregroundStyle(.white)
        .overlay(Color.black.opacity(max(0, 1.0 - brightness) * 0.7).allowsHitTesting(false))
        .onAppear { refreshBatteryAndFaults() }
        .cockpitTip(GI275MenuTip(), arrowEdge: .bottom)
        .onChange(of: onBattery) { _, _ in refreshBatteryAndFaults() }
        .onChange(of: primaryPFDFault) { _, fault in
            if fault { page = .adi }
        }
        .onReceive(Timer.publish(every: 15, on: .main, in: .common).autoconnect()) { now in
            if onBattery { batteryNow = now }
        }
    }

    private func refreshBatteryAndFaults() {
        if onBattery {
            if batteryStarted == nil { batteryStarted = Date() }
            batteryNow = Date()
        } else {
            batteryStarted = nil
        }
        if primaryPFDFault { page = .adi }
    }

    private var swipeGesture: some Gesture {
        DragGesture(minimumDistance: 24)
            .onEnded { drag in
                if drag.translation.height < -40 {
                    menuOpen = true
                    CockpitHaptics.softkeyTap()
                } else if abs(drag.translation.width) > 50, !menuOpen, keypad == nil {
                    page = page == .adi ? .hsi : .adi
                    CockpitHaptics.softkeyTap()
                } else if drag.translation.height > 40, menuOpen {
                    menuOpen = false
                }
            }
    }

    private func instrumentFace(side: CGFloat) -> some View {
        Canvas { context, size in
            let r = min(size.width, size.height) / 2
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            context.clip(to: Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)))
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))

            guard isLive else {
                context.draw(Text("NO DATA").font(.system(size: r * 0.16, weight: .bold)).foregroundColor(.red),
                             at: center)
                return
            }
            if page == .adi {
                drawADI(context, center: center, r: r)
            } else {
                drawHSI(context, center: center, r: r)
            }
            if gfc.pftActive {
                let box = CGRect(x: center.x - r * 0.22, y: center.y + r * 0.28, width: r * 0.44, height: r * 0.16)
                context.fill(Path(box), with: .color(.black))
                context.stroke(Path(box), with: .color(.white), lineWidth: 1.2)
                context.draw(Text("PFT").font(.system(size: r * 0.11, weight: .bold)).foregroundColor(.white),
                             at: CGPoint(x: box.midX, y: box.midY))
            } else if gfc.pftFailed {
                let box = CGRect(x: center.x - r * 0.18, y: center.y + r * 0.28, width: r * 0.36, height: r * 0.16)
                context.fill(Path(box), with: .color(.yellow))
                context.draw(Text("AP").font(.system(size: r * 0.11, weight: .bold)).foregroundColor(.black),
                             at: CGPoint(x: box.midX, y: box.midY))
                var x = Path()
                x.move(to: CGPoint(x: box.minX, y: box.minY))
                x.addLine(to: CGPoint(x: box.maxX, y: box.maxY))
                x.move(to: CGPoint(x: box.minX, y: box.maxY))
                x.addLine(to: CGPoint(x: box.maxX, y: box.minY))
                context.stroke(x, with: .color(.red), lineWidth: 2)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Standby instrument")
        .accessibilityValue(PanelDescription.flight(values, isLive: isLive))
    }

    private func statusBar(side: CGFloat) -> some View {
        HStack {
            Text(page.rawValue)
                .font(.system(size: max(9, side * 0.032), weight: .heavy))
                .foregroundStyle(.gray)
            Spacer()
            if onBattery {
                Text("BATT \(batteryMinutesLeft)m")
                    .font(.system(size: max(9, side * 0.028), weight: .bold))
                    .foregroundStyle(batteryMinutesLeft <= 10 ? .red : .yellow)
            } else {
                Text("STBY")
                    .font(.system(size: max(9, side * 0.028), weight: .bold))
                    .foregroundStyle(.green)
            }
        }
        .padding(.horizontal, side * 0.10)
        .padding(.top, side * 0.04)
    }

    private func cornerButtons(side: CGFloat, compact: Bool) -> some View {
        let d = max(compact ? 36 : 44, side * 0.16)
        return ZStack {
            cornerButton("IAS", field: .airspeed, size: d)
                .position(x: side * 0.16, y: side * 0.16)
            cornerButton("ALT", field: .altitude, size: d)
                .position(x: side * 0.84, y: side * 0.16)
            cornerButton("HDG", field: .heading, size: d)
                .position(x: side * 0.22, y: side * 0.68)
            cornerButton("BARO", field: .baro, size: d)
                .position(x: side * 0.84, y: side * 0.72)
        }
        .frame(width: side, height: side)
    }

    private func cornerButton(_ title: String, field: CornerField, size: CGFloat) -> some View {
        Button {
            activeField = field
            keypad = field
            keypadText = ""
            CockpitHaptics.softkeyTap()
        } label: {
            Text(title)
                .font(.system(size: max(9, size * 0.26), weight: .bold))
                .lineLimit(1).minimumScaleFactor(0.6)
                .foregroundStyle(activeField == field ? .black : .white)
                .frame(width: size, height: size)
                .background(activeField == field ? cyan : Color(white: 0.18), in: Circle())
                .overlay(Circle().stroke(Color(white: 0.4), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func dualKnob(side: CGFloat, compact: Bool) -> some View {
        let outer = max(compact ? 46 : 58, side * 0.20)
        let inner = outer * 0.52
        return ZStack {
            Circle().fill(Color(white: 0.18)).frame(width: outer, height: outer)
                .overlay(Circle().stroke(Color.gray, lineWidth: 2))
            Circle().fill(Color(white: 0.08)).frame(width: inner, height: inner)
                .overlay(Circle().stroke(Color.gray.opacity(0.8), lineWidth: 1.5))
            Text("GI").font(.system(size: max(8, inner * 0.28), weight: .bold)).foregroundStyle(.gray)
        }
        .position(x: side * 0.16, y: side * 0.92)
        .gesture(DragGesture(minimumDistance: 0)
            .updating($knobTouching) { _, state, _ in state = true }
            .onChanged { drag in
                knobHold.touchBegan()
                if knobTurned == 0 {
                    let dx = drag.startLocation.x - outer / 2
                    let dy = drag.startLocation.y - outer / 2
                    knobOuter = hypot(dx, dy) > inner / 2
                }
                let total = Int(-drag.translation.height / 18)
                let clicks = total - knobTurned
                guard clicks != 0 else { return }
                knobTurned = total
                turnKnob(clicks: clicks, outer: knobOuter)
            }
            .onEnded { drag in
                if knobHold.consumeHoldRelease() {
                    knobTurned = 0
                    return
                }
                if knobTurned == 0 && abs(drag.translation.height) < 6 {
                    pushKnob(hold: false)
                }
                knobTurned = 0
            })
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.7).onEnded { _ in
            knobHold.holdCompleted()
            pushKnob(hold: true)
        })
        .onChange(of: knobTouching) { _, touching in
            if !touching { knobHold.touchEnded() }
        }
        .accessibilityLabel("GI 275 dual concentric knob")
    }

    private func turnKnob(clicks: Int, outer: Bool) {
        CockpitHaptics.knobDetent(coarse: outer)
        if menuOpen {
            if outer {
                menuIndex = GTX345Logic.wrapIndex(menuIndex + clicks, count: MenuItem.allCases.count)
            }
            return
        }
        if outer {
            let pages = Page.allCases
            let idx = pages.firstIndex(of: page) ?? 0
            let step = clicks > 0 ? 1 : -1
            page = pages[GTX345Logic.wrapIndex(idx + step * abs(clicks), count: pages.count)]
            return
        }
        let field = activeField ?? (page == .adi ? .baro : .heading)
        switch field {
        case .baro:
            stbyBaroOffset += Double(clicks) * 0.01
        case .airspeed:
            let base = selectedBugIAS ?? values[.airspeed] ?? 100
            selectedBugIAS = max(0, base + Double(clicks))
        case .altitude:
            let base = selectedBugAlt ?? stbyAltitude ?? 0
            selectedBugAlt = max(0, base + Double(clicks) * 100)
        case .heading:
            let base = selectedHeading ?? values[.heading] ?? 0
            selectedHeading = (base + Double(clicks) + 360).truncatingRemainder(dividingBy: 360)
            set(.headingBug, selectedHeading ?? 0)
        }
    }

    private func pushKnob(hold: Bool) {
        if hold {
            menuOpen.toggle()
            CockpitHaptics.modeEngage()
            return
        }
        if menuOpen {
            let idx = GTX345Logic.wrapIndex(menuIndex, count: MenuItem.allCases.count)
            activateMenuItem(MenuItem.allCases[idx])
            return
        }
        switch activeField ?? .baro {
        case .baro:
            if abs(stbyBaro - 29.92) < 0.005 {
                stbyBaroOffset = 0
            } else {
                stbyBaroOffset = 29.92 - (values[.baro] ?? 29.92)
            }
        case .heading:
            if let h = values[.heading] {
                selectedHeading = h.rounded()
                set(.headingBug, h.rounded())
            }
        case .airspeed:
            selectedBugIAS = values[.airspeed]
        case .altitude:
            selectedBugAlt = stbyAltitude
        }
        CockpitHaptics.modeEngage()
    }

    private func pageMenu(side: CGFloat, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("PAGE MENU").font(.caption.bold()).foregroundStyle(.cyan)
            ForEach(Array(MenuItem.allCases.enumerated()), id: \.offset) { idx, item in
                Button {
                    menuIndex = idx
                    activateMenuItem(item)
                } label: {
                    HStack {
                        Text(item.rawValue)
                            .font(.system(size: compact ? 12 : 14, weight: .semibold))
                            .lineLimit(1).minimumScaleFactor(0.7)
                        Spacer()
                        if item == .esp {
                            Text(gfc.espEnabled ? "ENABLED" : "DISABLED")
                                .font(.caption.bold())
                                .foregroundStyle(gfc.espEnabled ? .green : .orange)
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .background(idx == menuIndex ? Color.cyan.opacity(0.25) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }
            if MenuItem.allCases[menuIndex] == .messages {
                if navigator.advisories.isEmpty {
                    Text("No messages").font(.caption).foregroundStyle(.gray)
                } else {
                    ForEach(navigator.advisories.prefix(3), id: \.self) { msg in
                        Text(msg).font(.caption2).foregroundStyle(.yellow).lineLimit(2)
                    }
                }
            } else if MenuItem.allCases[menuIndex] == .backlight {
                Slider(value: $brightness, in: 0.25...1)
            } else if MenuItem.allCases[menuIndex] == .system {
                Text(onBattery ? "Battery \(batteryMinutesLeft) min remaining" : "Aircraft power")
                    .font(.caption).foregroundStyle(.gray)
            }
            Button("Back") { menuOpen = false }
                .font(.caption.bold())
        }
        .padding(10)
        .frame(width: side * 0.72)
        .background(Color(white: 0.08).opacity(0.96), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(white: 0.3), lineWidth: 1))
    }

    private func activateMenuItem(_ item: MenuItem) {
        switch item {
        case .esp: toggleESP()
        case .messages, .backlight, .options, .system: break
        }
        CockpitHaptics.softkeyTap()
    }

    private func keypadOverlay(_ field: CornerField, side: CGFloat) -> some View {
        VStack(spacing: 6) {
            Text(keypadTitle(field)).font(.caption.bold()).foregroundStyle(.cyan)
            Text(keypadText.isEmpty ? "----" : keypadText)
                .font(.title3.monospacedDigit().bold())
            ForEach([["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], [".", "0", "CLR"]], id: \.self) { row in
                HStack(spacing: 6) {
                    ForEach(row, id: \.self) { key in
                        Button(key) { keypadTap(key, field: field) }
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
            HStack {
                Button("Cancel") { keypad = nil }
                Spacer()
                Button("Enter") { commitKeypad(field) }
            }
            .font(.caption.bold())
        }
        .padding(10)
        .frame(width: min(side * 0.78, 260))
        .background(Color.black.opacity(0.94), in: RoundedRectangle(cornerRadius: 10))
        .buttonStyle(.plain)
    }

    private func keypadTitle(_ field: CornerField) -> String {
        switch field {
        case .airspeed: return "Airspeed Bug"
        case .altitude: return "Altitude Bug"
        case .heading: return "Heading Bug"
        case .baro: return "Baro (in Hg)"
        }
    }

    private func keypadTap(_ key: String, field: CornerField) {
        if key == "CLR" { keypadText = ""; return }
        if key == "." && field != .baro { return }
        if keypadText.count < 6 { keypadText += key }
    }

    private func commitKeypad(_ field: CornerField) {
        guard let value = Double(keypadText) else { keypad = nil; return }
        switch field {
        case .airspeed: selectedBugIAS = value
        case .altitude: selectedBugAlt = value
        case .heading:
            selectedHeading = value.truncatingRemainder(dividingBy: 360)
            set(.headingBug, selectedHeading ?? 0)
        case .baro:
            stbyBaroOffset = value - (values[.baro] ?? 29.92)
        }
        keypad = nil
    }

    private func drawADI(_ context: GraphicsContext, center: CGPoint, r: CGFloat) {
        if ahrsFailed {
            drawFailureX(context, center: center, r: r, color: .red, label: "ATTITUDE FAIL")
        } else {
            let pitch = values[.pitch] ?? 0
            let roll = values[.roll] ?? 0
            let pxPerDeg = Double(r) * 0.042

            var world = context
            world.translateBy(x: center.x, y: center.y)
            world.rotate(by: .degrees(-roll))

            var ladder = world
            ladder.translateBy(x: 0, y: pitch * pxPerDeg)
            ladder.fill(Path(CGRect(x: -r * 3, y: -r * 3, width: r * 6, height: r * 3)),
                        with: .color(Color(red: 0.11, green: 0.28, blue: 0.72)))
            ladder.fill(Path(CGRect(x: -r * 3, y: 0, width: r * 6, height: r * 3)),
                        with: .color(Color(red: 0.45, green: 0.28, blue: 0.12)))
            var horiz = Path()
            horiz.move(to: CGPoint(x: -r * 3, y: 0))
            horiz.addLine(to: CGPoint(x: r * 3, y: 0))
            ladder.stroke(horiz, with: .color(.white), lineWidth: 2)

            for deg in stride(from: -30, through: 30, by: 5) where deg != 0 {
                let y = -Double(deg) * pxPerDeg
                let half: Double = deg % 10 == 0 ? Double(r) * 0.22 : Double(r) * 0.11
                var p = Path()
                p.move(to: CGPoint(x: -half, y: y))
                p.addLine(to: CGPoint(x: half, y: y))
                ladder.stroke(p, with: .color(.white), lineWidth: 1.5)
            }

            var fixed = context
            fixed.translateBy(x: center.x, y: center.y)
            for angle in [-45.0, -30, -20, -10, 0, 10, 20, 30, 45] {
                var tick = fixed
                tick.rotate(by: .degrees(angle))
                var p = Path()
                p.move(to: CGPoint(x: 0, y: -r * 0.78))
                p.addLine(to: CGPoint(x: 0, y: -r * (angle == 0 ? 0.88 : 0.84)))
                tick.stroke(p, with: .color(.white), lineWidth: 2)
            }
            var ptr = Path()
            ptr.addLines([CGPoint(x: 0, y: -r * 0.77), CGPoint(x: -7, y: -r * 0.68), CGPoint(x: 7, y: -r * 0.68)])
            ptr.closeSubpath()
            world.fill(ptr, with: .color(.white))

            var ac = Path()
            ac.addLines([CGPoint(x: 0, y: 0), CGPoint(x: -r * 0.32, y: r * 0.12),
                         CGPoint(x: -r * 0.18, y: r * 0.12), CGPoint(x: 0, y: r * 0.05),
                         CGPoint(x: r * 0.18, y: r * 0.12), CGPoint(x: r * 0.32, y: r * 0.12)])
            ac.closeSubpath()
            fixed.fill(ac, with: .color(.yellow))
            fixed.stroke(ac, with: .color(.black), lineWidth: 1)
        }

        let iasRect = CGRect(x: center.x - r * 0.92, y: center.y - r * 0.14, width: r * 0.36, height: r * 0.28)
        context.fill(Path(iasRect), with: .color(.black.opacity(0.85)))
        context.stroke(Path(iasRect), with: .color(.white), lineWidth: 1.5)
        if airDataFailed {
            drawFailureX(context, rect: iasRect, color: .red)
        } else {
            let ias = values[.airspeed].map { "\(Int($0.rounded()))" } ?? "---"
            context.draw(Text(ias).font(.system(size: r * 0.13, weight: .bold, design: .monospaced)).foregroundColor(.white),
                         at: CGPoint(x: iasRect.midX, y: iasRect.midY))
            if let bug = selectedBugIAS {
                context.draw(Text("B \(Int(bug.rounded()))")
                    .font(.system(size: r * 0.07, weight: .bold, design: .monospaced)).foregroundColor(cyan),
                             at: CGPoint(x: iasRect.midX, y: iasRect.maxY + r * 0.08))
            }
        }

        let altRect = CGRect(x: center.x + r * 0.52, y: center.y - r * 0.14, width: r * 0.42, height: r * 0.28)
        context.fill(Path(altRect), with: .color(.black.opacity(0.85)))
        context.stroke(Path(altRect), with: .color(.white), lineWidth: 1.5)
        if airDataFailed {
            drawFailureX(context, rect: altRect, color: .red)
        } else {
            let altStr = stbyAltitude.map { "\(Int($0.rounded()))" } ?? "----"
            context.draw(Text(altStr).font(.system(size: r * 0.12, weight: .bold, design: .monospaced)).foregroundColor(.white),
                         at: CGPoint(x: altRect.midX, y: altRect.midY))
            if let bug = selectedBugAlt {
                context.draw(Text("B \(Int(bug.rounded()))")
                    .font(.system(size: r * 0.07, weight: .bold, design: .monospaced)).foregroundColor(cyan),
                             at: CGPoint(x: altRect.midX, y: altRect.maxY + r * 0.08))
            }
        }

        let hdgRect = CGRect(x: center.x - r * 0.22, y: center.y - r * 0.94, width: r * 0.44, height: r * 0.17)
        context.fill(Path(hdgRect), with: .color(.black.opacity(0.85)))
        context.stroke(Path(hdgRect), with: .color(.white), lineWidth: 1)
        if headingFailed {
            drawFailureX(context, rect: hdgRect, color: .yellow)
        } else {
            let hdg = values[.heading].map { String(format: "%03.0f°", $0 == 0 ? 360 : $0) } ?? "---"
            context.draw(Text(hdg).font(.system(size: r * 0.11, weight: .bold, design: .monospaced)).foregroundColor(.white),
                         at: CGPoint(x: hdgRect.midX, y: hdgRect.midY))
        }

        let srcColor = Int(values[.source] ?? 2) == 2 ? magenta : green
        if (values[.hasVertical] ?? 0) >= 1, let vDots = values[.verticalDots] {
            let vx = center.x + r * 0.44
            for dy in [-0.34, -0.17, 0.17, 0.34] {
                let dRect = CGRect(x: vx - 2.5, y: center.y + r * dy - 2.5, width: 5, height: 5)
                context.stroke(Path(ellipseIn: dRect), with: .color(.white), lineWidth: 1.5)
            }
            let vy = center.y + max(-2.5, min(2.5, vDots)) * r * 0.14
            var diam = Path()
            diam.addLines([CGPoint(x: vx, y: vy - 6), CGPoint(x: vx + 5, y: vy),
                           CGPoint(x: vx, y: vy + 6), CGPoint(x: vx - 5, y: vy)])
            diam.closeSubpath()
            context.fill(diam, with: .color(srcColor))
        }
        if (values[.hasLateral] ?? 0) >= 1, let dots = values[.lateralDots] {
            let cy = center.y + r * 0.56
            for dx in [-0.36, -0.18, 0.18, 0.36] {
                let dRect = CGRect(x: center.x + r * dx - 3, y: cy - 3, width: 6, height: 6)
                context.stroke(Path(ellipseIn: dRect), with: .color(.white), lineWidth: 1.5)
            }
            let x = center.x + max(-2.5, min(2.5, dots)) * r * 0.15
            var tri = Path()
            tri.addLines([CGPoint(x: x, y: cy - 7), CGPoint(x: x + 6, y: cy + 7), CGPoint(x: x - 6, y: cy + 7)])
            tri.closeSubpath()
            context.fill(tri, with: .color(srcColor))
        }
        let baroRect = CGRect(x: center.x - r * 0.28, y: center.y + r * 0.72, width: r * 0.56, height: r * 0.16)
        context.fill(Path(baroRect), with: .color(.black.opacity(0.85)))
        context.draw(Text(String(format: "%.2f IN", stbyBaro))
            .font(.system(size: r * 0.10, weight: .bold, design: .monospaced)).foregroundColor(cyan),
                     at: CGPoint(x: baroRect.midX, y: baroRect.midY))
    }

    private func drawHSI(_ context: GraphicsContext, center: CGPoint, r: CGFloat) {
        if headingFailed {
            drawFailureX(context, center: center, r: r, color: .yellow, label: "HDG FAIL")
            return
        }
        let heading = values[.heading] ?? 0
        let roseR = r * 0.82
        var card = context
        card.translateBy(x: center.x, y: center.y)
        card.rotate(by: .degrees(-heading))
        for deg in stride(from: 0, to: 360, by: 10) {
            var tick = card
            tick.rotate(by: .degrees(Double(deg)))
            var p = Path()
            p.move(to: CGPoint(x: 0, y: -roseR))
            p.addLine(to: CGPoint(x: 0, y: -roseR + (deg % 30 == 0 ? 12 : 6)))
            tick.stroke(p, with: .color(.white), lineWidth: 1.5)
            if deg % 30 == 0 {
                let lbl = [0: "N", 90: "E", 180: "S", 270: "W"][deg] ?? "\(deg / 10)"
                tick.draw(Text(lbl).font(.system(size: r * 0.11, weight: .bold)).foregroundColor(.white),
                          at: CGPoint(x: 0, y: -roseR + 22))
            }
        }
        let srcColor = Int(values[.source] ?? 2) == 2 ? magenta : green
        if let course = values[.course] {
            var needle = card
            needle.rotate(by: .degrees(course))
            var line = Path()
            line.move(to: CGPoint(x: 0, y: -roseR * 0.75))
            line.addLine(to: CGPoint(x: 0, y: -roseR * 0.35))
            line.move(to: CGPoint(x: 0, y: roseR * 0.35))
            line.addLine(to: CGPoint(x: 0, y: roseR * 0.75))
            needle.stroke(line, with: .color(srcColor), lineWidth: 4)
            if (values[.hasLateral] ?? 0) >= 1, let dots = values[.lateralDots] {
                let x = max(-2.5, min(2.5, dots)) * roseR * 0.16
                var bar = Path()
                bar.move(to: CGPoint(x: x, y: -roseR * 0.32))
                bar.addLine(to: CGPoint(x: x, y: roseR * 0.32))
                needle.stroke(bar, with: .color(srcColor), lineWidth: 4)
            }
        }
        let hdgRect = CGRect(x: center.x - r * 0.22, y: center.y - r * 0.96, width: r * 0.44, height: r * 0.16)
        context.fill(Path(hdgRect), with: .color(.black))
        context.stroke(Path(hdgRect), with: .color(.white), lineWidth: 1)
        context.draw(Text(String(format: "%03.0f°", heading == 0 ? 360 : heading))
            .font(.system(size: r * 0.10, weight: .bold, design: .monospaced)).foregroundColor(.white),
                     at: CGPoint(x: hdgRect.midX, y: hdgRect.midY))
    }

    private func drawFailureX(_ context: GraphicsContext, center: CGPoint, r: CGFloat, color: Color, label: String) {
        var x = Path()
        x.move(to: CGPoint(x: center.x - r * 0.55, y: center.y - r * 0.55))
        x.addLine(to: CGPoint(x: center.x + r * 0.55, y: center.y + r * 0.55))
        x.move(to: CGPoint(x: center.x - r * 0.55, y: center.y + r * 0.55))
        x.addLine(to: CGPoint(x: center.x + r * 0.55, y: center.y - r * 0.55))
        context.stroke(x, with: .color(color), lineWidth: 3)
        context.draw(Text(label).font(.system(size: r * 0.10, weight: .bold)).foregroundColor(color),
                     at: CGPoint(x: center.x, y: center.y + r * 0.08))
    }

    private func drawFailureX(_ context: GraphicsContext, rect: CGRect, color: Color) {
        var x = Path()
        x.move(to: CGPoint(x: rect.minX, y: rect.minY))
        x.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        x.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        x.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        context.stroke(x, with: .color(color), lineWidth: 2)
    }
}
