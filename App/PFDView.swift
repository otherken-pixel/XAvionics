import SwiftUI

/// Primary flight display, drawn on a 1000 x 660 canvas and scaled to fit.
struct PFDView: View {
    let values: [DataRef: Double]
    let isLive: Bool

    private let size = CGSize(width: 1000, height: 660)

    var body: some View {
        Canvas { context, available in
            let scale = min(available.width / size.width, available.height / size.height)
            context.translateBy(x: (available.width - size.width * scale) / 2,
                                y: (available.height - size.height * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            context.clip(to: Path(CGRect(origin: .zero, size: size)))

            // Never leave old numbers on screen when the feed stops.
            guard isLive else {
                drawNoData(context)
                return
            }
            drawAttitude(context)
            drawTape(context, value: values[.airspeed], x: 40, step: 10, pixelsPerUnit: 4,
                     label: "KT", minimum: 0, ticksOnRight: true)
            drawTape(context, value: values[.altitude], x: 810, step: 100, pixelsPerUnit: 0.5,
                     label: "FT", minimum: -2000, ticksOnRight: false)
            drawVerticalSpeed(context)
            drawHeading(context)
            drawBaro(context)
        }
    }

    // MARK: - Attitude

    private func drawAttitude(_ context: GraphicsContext) {
        let center = CGPoint(x: 500, y: 290)
        guard let pitch = values[.pitch], let roll = values[.roll] else {
            flag(context, "ATTITUDE", at: center)
            return
        }
        let pixelsPerDegree = 8.0

        var world = context
        world.translateBy(x: center.x, y: center.y)
        world.rotate(by: .degrees(-roll))

        var ladder = world
        ladder.translateBy(x: 0, y: pitch * pixelsPerDegree)
        ladder.fill(Path(CGRect(x: -1500, y: -1500, width: 3000, height: 1500)),
                    with: .color(Color(red: 0.10, green: 0.42, blue: 0.80)))
        ladder.fill(Path(CGRect(x: -1500, y: 0, width: 3000, height: 1500)),
                    with: .color(Color(red: 0.45, green: 0.29, blue: 0.13)))
        line(ladder, CGPoint(x: -1500, y: 0), CGPoint(x: 1500, y: 0), width: 3)

        // Pitch ladder, limited to the middle of the display.
        var marks = ladder
        marks.clip(to: Path(CGRect(x: -200, y: -pitch * pixelsPerDegree - 190,
                                   width: 400, height: 380)))
        for tenth in -36...36 where tenth != 0 {
            let degrees = Double(tenth) * 2.5
            let y = -degrees * pixelsPerDegree
            let half: Double = tenth % 4 == 0 ? 90 : (tenth % 2 == 0 ? 45 : 22)
            line(marks, CGPoint(x: -half, y: y), CGPoint(x: half, y: y), width: 2)
            if tenth % 4 == 0 {
                let number = "\(Int(abs(degrees)))"
                text(marks, number, at: CGPoint(x: -half - 22, y: y), size: 18)
                text(marks, number, at: CGPoint(x: half + 22, y: y), size: 18)
            }
        }

        // Bank scale turns with the horizon.
        for angle in [-60.0, -45, -30, -20, -10, 0, 10, 20, 30, 45, 60] {
            var tick = world
            tick.rotate(by: .degrees(angle))
            let length: Double = angle.truncatingRemainder(dividingBy: 30) == 0 ? 24 : 13
            line(tick, CGPoint(x: 0, y: -220), CGPoint(x: 0, y: -220 - length), width: 3)
        }

        // Fixed sky pointer and slip brick.
        var fixed = context
        fixed.translateBy(x: center.x, y: center.y)
        var pointer = Path()
        pointer.move(to: CGPoint(x: 0, y: -218))
        pointer.addLine(to: CGPoint(x: -13, y: -196))
        pointer.addLine(to: CGPoint(x: 13, y: -196))
        pointer.closeSubpath()
        fixed.fill(pointer, with: .color(.white))
        if let slip = values[.slip] {
            let offset = max(-40, min(40, slip * 5))
            fixed.fill(Path(CGRect(x: offset - 15, y: -192, width: 30, height: 8)),
                       with: .color(.white))
        }

        // Aircraft symbol.
        var symbol = Path()
        symbol.move(to: CGPoint(x: -150, y: 0))
        symbol.addLine(to: CGPoint(x: -70, y: 0))
        symbol.addLine(to: CGPoint(x: -70, y: 18))
        symbol.move(to: CGPoint(x: 150, y: 0))
        symbol.addLine(to: CGPoint(x: 70, y: 0))
        symbol.addLine(to: CGPoint(x: 70, y: 18))
        fixed.stroke(symbol, with: .color(.black), lineWidth: 12)
        fixed.stroke(symbol, with: .color(.yellow), lineWidth: 7)
        fixed.fill(Path(CGRect(x: -6, y: -6, width: 12, height: 12)), with: .color(.yellow))
    }

    // MARK: - Tapes

    private func drawTape(_ context: GraphicsContext, value: Double?, x: Double, step: Int,
                          pixelsPerUnit: Double, label: String, minimum: Int,
                          ticksOnRight: Bool) {
        let box = CGRect(x: x, y: 80, width: 120, height: 420)
        context.fill(Path(box), with: .color(.black.opacity(0.45)))
        text(context, label, at: CGPoint(x: box.midX, y: 62), size: 20)
        guard let value else {
            flag(context, label, at: CGPoint(x: box.midX, y: box.midY))
            return
        }

        var scale = context
        scale.clip(to: Path(box))
        let span = Int(box.height / 2 / pixelsPerUnit) + step
        let first = Int((value / Double(step)).rounded()) * step
        for mark in stride(from: first - span, through: first + span, by: step) where mark >= minimum {
            let y = box.midY - (Double(mark) - value) * pixelsPerUnit
            let edge = ticksOnRight ? box.maxX : box.minX
            let inward: Double = ticksOnRight ? -16 : 16
            line(scale, CGPoint(x: edge, y: y), CGPoint(x: edge + inward, y: y), width: 2)
            text(scale, "\(mark)", at: CGPoint(x: box.midX, y: y), size: 22)
        }

        let readout = CGRect(x: box.minX, y: box.midY - 26, width: box.width, height: 52)
        context.fill(Path(readout), with: .color(.black))
        context.stroke(Path(readout), with: .color(.white), lineWidth: 2)
        text(context, "\(Int(value.rounded()))", at: CGPoint(x: readout.midX, y: readout.midY), size: 34)
    }

    private func drawVerticalSpeed(_ context: GraphicsContext) {
        let box = CGRect(x: 940, y: 130, width: 46, height: 320)
        context.fill(Path(box), with: .color(.black.opacity(0.45)))
        guard let rate = values[.verticalSpeed] else {
            flag(context, "VS", at: CGPoint(x: box.midX, y: box.midY))
            return
        }
        // Full scale is 2000 feet per minute either way.
        for thousand in [-2, -1, 0, 1, 2] {
            let y = box.midY - Double(thousand) * 75
            line(context, CGPoint(x: box.minX, y: y), CGPoint(x: box.minX + 10, y: y), width: 2)
            text(context, "\(abs(thousand))", at: CGPoint(x: box.minX + 24, y: y), size: 16)
        }
        let y = box.midY - max(-2000, min(2000, rate)) * 0.075
        line(context, CGPoint(x: box.minX, y: y), CGPoint(x: box.maxX, y: y), width: 5, color: .green)
        let rounded = Int((rate / 50).rounded()) * 50
        text(context, "\(rounded)", at: CGPoint(x: box.midX, y: box.maxY + 18), size: 18)
    }

    // MARK: - Heading and baro

    private func drawHeading(_ context: GraphicsContext) {
        let box = CGRect(x: 260, y: 560, width: 480, height: 70)
        context.fill(Path(box), with: .color(.black.opacity(0.6)))
        guard let heading = values[.heading] else {
            flag(context, "HDG", at: CGPoint(x: box.midX, y: box.midY))
            return
        }

        var strip = context
        strip.clip(to: Path(box))
        let pixelsPerDegree = 6.0
        let first = Int((heading / 5).rounded()) * 5
        for mark in stride(from: first - 45, through: first + 45, by: 5) {
            let x = box.midX + (Double(mark) - heading) * pixelsPerDegree
            let degrees = (mark % 360 + 360) % 360
            line(strip, CGPoint(x: x, y: box.minY), CGPoint(x: x, y: box.minY + (degrees % 10 == 0 ? 16 : 8)), width: 2)
            if degrees % 30 == 0 {
                let cardinal = [0: "N", 90: "E", 180: "S", 270: "W"][degrees]
                text(strip, cardinal ?? "\(degrees / 10)", at: CGPoint(x: x, y: box.minY + 38), size: 22)
            }
        }

        let whole = Int(heading.rounded()) % 360
        let readout = CGRect(x: box.midX - 45, y: 510, width: 90, height: 42)
        context.fill(Path(readout), with: .color(.black))
        context.stroke(Path(readout), with: .color(.white), lineWidth: 2)
        text(context, String(format: "%03d°", whole == 0 ? 360 : whole),
             at: CGPoint(x: readout.midX, y: readout.midY), size: 26)
        line(context, CGPoint(x: box.midX, y: readout.maxY), CGPoint(x: box.midX, y: box.minY + 14),
             width: 3, color: .yellow)
    }

    private func drawBaro(_ context: GraphicsContext) {
        guard let baro = values[.baro] else { return }
        let box = CGRect(x: 810, y: 508, width: 120, height: 36)
        context.fill(Path(box), with: .color(.black))
        text(context, String(format: "%.2f IN", baro), at: CGPoint(x: box.midX, y: box.midY),
             size: 22, color: .cyan)
    }

    // MARK: - Helpers

    private func drawNoData(_ context: GraphicsContext) {
        let corners = CGRect(origin: .zero, size: size).insetBy(dx: 60, dy: 60)
        line(context, CGPoint(x: corners.minX, y: corners.minY),
             CGPoint(x: corners.maxX, y: corners.maxY), width: 6, color: .red)
        line(context, CGPoint(x: corners.minX, y: corners.maxY),
             CGPoint(x: corners.maxX, y: corners.minY), width: 6, color: .red)
        flag(context, "NO DATA FROM X-PLANE", at: CGPoint(x: size.width / 2, y: size.height / 2))
    }

    private func flag(_ context: GraphicsContext, _ string: String, at point: CGPoint) {
        let resolved = context.resolve(Text(string).font(.system(size: 26, weight: .bold))
            .foregroundColor(.white))
        let measured = resolved.measure(in: size)
        let box = CGRect(x: point.x - measured.width / 2 - 8, y: point.y - measured.height / 2 - 4,
                         width: measured.width + 16, height: measured.height + 8)
        context.fill(Path(box), with: .color(.red))
        context.draw(resolved, at: point)
    }

    private func line(_ context: GraphicsContext, _ from: CGPoint, _ to: CGPoint,
                      width: Double, color: Color = .white) {
        var path = Path()
        path.move(to: from)
        path.addLine(to: to)
        context.stroke(path, with: .color(color), lineWidth: width)
    }

    private func text(_ context: GraphicsContext, _ string: String, at point: CGPoint,
                      size: Double, color: Color = .white) {
        context.draw(Text(string).font(.system(size: size, weight: .semibold, design: .monospaced))
            .foregroundColor(color), at: point)
    }
}
