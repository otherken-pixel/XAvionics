import SwiftUI

/// Garmin GI 275 Standby Electronic Flight Instrument (3.125" round bezel).
/// Stays alive on internal backup battery during primary PFD/AHRS/bus failures
/// so you can practice realistic partial-panel IFR approaches.
struct GI275View: View {
    @ObservedObject var navigator: Navigator
    let values: [DataRef: Double]
    let isLive: Bool
    let set: (DataRef, Double) -> Void

    private enum Page: String, CaseIterable { case adi = "ADI", hsi = "HSI" }
    @State private var page = Page.adi
    @State private var stbyBaroOffset = 0.0 // independent standby altimeter offset in inHg if adjusted
    @AppStorage(SettingKey.displayBrightness) private var brightness = 1.0

    private let cyan = Color(red: 0, green: 0.90, blue: 1)
    private let magenta = Color(red: 1, green: 0.24, blue: 0.94)
    private let green = Color(red: 0.18, green: 0.90, blue: 0.42)

    private var stbyBaro: Double {
        (values[.baro] ?? 29.92) + stbyBaroOffset
    }

    private var stbyAltitude: Double? {
        guard let alt = values[.altitude] else { return nil }
        return alt + stbyBaroOffset * 1000.0
    }

    var body: some View {
        GeometryReader { space in
            let side = min(space.size.width, space.size.height) * 0.88
            VStack(spacing: 12) {
                ZStack {
                    // Square-cornered round-cutout GI 275 instrument bezel
                    RoundedRectangle(cornerRadius: side * 0.14)
                        .fill(Color(white: 0.12))
                        .frame(width: side, height: side)
                        .overlay(RoundedRectangle(cornerRadius: side * 0.14).stroke(Color(white: 0.3), lineWidth: 2))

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
                    }
                    .accessibilityElement()
                    .accessibilityLabel("Standby instrument")
                    .accessibilityValue(PanelDescription.flight(values, isLive: isLive))
                    .frame(width: side * 0.86, height: side * 0.86)
                    .overlay(Circle().stroke(Color(white: 0.45), lineWidth: 3))
                    .contentShape(Circle())
                    .onTapGesture { page = page == .adi ? .hsi : .adi }

                    // Top bezel Garmin GI 275 label & battery status
                    VStack {
                        HStack {
                            Text("GARMIN GI 275").font(.system(size: max(10, side * 0.032), weight: .heavy)).foregroundStyle(.gray)
                            Spacer()
                            let onBattery = (values[.failBus1] ?? 0) >= 6 || (values[.volts] ?? 28) < 22
                            Text(onBattery ? "BATT 60m" : "STBY")
                                .font(.system(size: max(9, side * 0.028), weight: .bold))
                                .foregroundStyle(onBattery ? .yellow : .green)
                        }
                        .padding(.horizontal, side * 0.08)
                        .padding(.top, side * 0.03)
                        Spacer()
                        // Bottom-left physical dual-concentric knob + baro/page controls
                        HStack(spacing: 8) {
                            knobControls(side: side)
                            Spacer()
                            Button { page = page == .adi ? .hsi : .adi } label: {
                                Text(page == .adi ? "HSI ›" : "‹ ADI")
                                    .font(.system(size: max(10, side * 0.032), weight: .bold))
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(Color(white: 0.22), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, side * 0.06)
                        .padding(.bottom, side * 0.03)
                    }
                    .frame(width: side, height: side)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(.white)
        .overlay(Color.black.opacity(max(0, 1.0 - brightness) * 0.7).allowsHitTesting(false))
    }

    private func knobControls(side: CGFloat) -> some View {
        let compact = side < 260
        let h: CGFloat = compact ? 22 : 28
        return HStack(spacing: compact ? 2 : 4) {
            Button("−") { stbyBaroOffset -= 0.01 }
                .frame(width: h, height: h).background(Color(white: 0.22), in: Circle())
            Button("STD") { stbyBaroOffset = 29.92 - (values[.baro] ?? 29.92) }
                .font(.system(size: compact ? 8 : 10, weight: .bold))
                .padding(.horizontal, compact ? 5 : 8).frame(height: h)
                .background(Color(white: 0.22), in: Capsule())
            Button("+") { stbyBaroOffset += 0.01 }
                .frame(width: h, height: h).background(Color(white: 0.22), in: Circle())
            Button("SYNC") { stbyBaroOffset = 0 }
                .font(.system(size: compact ? 8 : 10, weight: .bold)).foregroundStyle(cyan)
                .padding(.horizontal, compact ? 5 : 8).frame(height: h)
                .background(Color(white: 0.22), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func drawADI(_ context: GraphicsContext, center: CGPoint, r: CGFloat) {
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

        // Fixed bank scale (Sky Pointer)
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
        // Rotating roll triangle + slip
        var ptr = Path()
        ptr.addLines([CGPoint(x: 0, y: -r * 0.77), CGPoint(x: -7, y: -r * 0.68), CGPoint(x: 7, y: -r * 0.68)])
        ptr.closeSubpath()
        world.fill(ptr, with: .color(.white))

        // Aircraft delta symbol
        var ac = Path()
        ac.addLines([CGPoint(x: 0, y: 0), CGPoint(x: -r * 0.32, y: r * 0.12),
                     CGPoint(x: -r * 0.18, y: r * 0.12), CGPoint(x: 0, y: r * 0.05),
                     CGPoint(x: r * 0.18, y: r * 0.12), CGPoint(x: r * 0.32, y: r * 0.12)])
        ac.closeSubpath()
        fixed.fill(ac, with: .color(.yellow))
        fixed.stroke(ac, with: .color(.black), lineWidth: 1)

        // Compact Left Airspeed Box
        let iasRect = CGRect(x: center.x - r * 0.92, y: center.y - r * 0.14, width: r * 0.36, height: r * 0.28)
        context.fill(Path(iasRect), with: .color(.black.opacity(0.85)))
        context.stroke(Path(iasRect), with: .color(.white), lineWidth: 1.5)
        let ias = values[.airspeed].map { "\(Int($0.rounded()))" } ?? "---"
        context.draw(Text(ias).font(.system(size: r * 0.13, weight: .bold, design: .monospaced)).foregroundColor(.white),
                     at: CGPoint(x: iasRect.midX, y: iasRect.midY))

        // Compact Right Altitude Box
        let altRect = CGRect(x: center.x + r * 0.52, y: center.y - r * 0.14, width: r * 0.42, height: r * 0.28)
        context.fill(Path(altRect), with: .color(.black.opacity(0.85)))
        context.stroke(Path(altRect), with: .color(.white), lineWidth: 1.5)
        let altStr = stbyAltitude.map { "\(Int($0.rounded()))" } ?? "----"
        context.draw(Text(altStr).font(.system(size: r * 0.12, weight: .bold, design: .monospaced)).foregroundColor(.white),
                     at: CGPoint(x: altRect.midX, y: altRect.midY))

        // Top Heading Box
        let hdgRect = CGRect(x: center.x - r * 0.22, y: center.y - r * 0.94, width: r * 0.44, height: r * 0.17)
        context.fill(Path(hdgRect), with: .color(.black.opacity(0.85)))
        context.stroke(Path(hdgRect), with: .color(.white), lineWidth: 1)
        let hdg = values[.heading].map { String(format: "%03.0f°", $0 == 0 ? 360 : $0) } ?? "---"
        context.draw(Text(hdg).font(.system(size: r * 0.11, weight: .bold, design: .monospaced)).foregroundColor(.white),
                     at: CGPoint(x: hdgRect.midX, y: hdgRect.midY))

        // Vertical Glideslope / Glidepath deviation bar (right of attitude, for partial-panel ILS/LPV!)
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
        // Bottom Baro & Lateral CDI strip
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
}
