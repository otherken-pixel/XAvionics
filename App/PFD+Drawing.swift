import SwiftUI

/// Shared stateless canvas drawing primitives for landscape PFDView and PortraitPFDView.
enum PFDCanvas {
    static func wrapped(_ degrees: Double) -> Double {
        (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
    }

    static func degrees(_ value: Double) -> String {
        let whole = Int(wrapped(value).rounded()) % 360
        return String(format: "%03d°", whole == 0 ? 360 : whole)
    }

    static func fill(_ context: GraphicsContext, _ rect: CGRect, _ color: Color) {
        context.fill(Path(rect), with: .color(color))
    }

    static func line(_ context: GraphicsContext, _ from: CGPoint, _ to: CGPoint,
                     width: Double = 1.5, color: Color = .white) {
        var path = Path()
        path.move(to: from)
        path.addLine(to: to)
        context.stroke(path, with: .color(color), lineWidth: width)
    }

    static func triangle(_ context: GraphicsContext, _ a: CGPoint, _ b: CGPoint, _ c: CGPoint,
                         _ color: Color) {
        var path = Path()
        path.move(to: a)
        path.addLine(to: b)
        path.addLine(to: c)
        path.closeSubpath()
        context.fill(path, with: .color(color))
    }

    static func text(_ context: GraphicsContext, _ string: String, at point: CGPoint,
                     size: Double, weight: Font.Weight = .semibold, color: Color = .white) {
        context.draw(Text(string).font(.system(size: size, weight: weight, design: .monospaced))
            .foregroundStyle(color), at: point)
    }

    static func box(_ context: GraphicsContext, label: String, value: String,
                    in rect: CGRect, color: Color,
                    fillColor: Color = .black, borderColor: Color? = nil,
                    labelColor: Color? = nil, labelSize: Double = 13, valueSize: Double = 17,
                    weight: Font.Weight = .semibold) {
        fill(context, rect, fillColor)
        context.stroke(Path(rect), with: .color(borderColor ?? color), lineWidth: 1)
        text(context, label, at: CGPoint(x: rect.midX, y: rect.minY + 12),
             size: labelSize, weight: weight, color: labelColor ?? color)
        text(context, value, at: CGPoint(x: rect.midX, y: rect.maxY - 13),
             size: valueSize, weight: weight, color: color)
    }
}

extension PFDView {
    // MARK: - Helpers

    func wrapped(_ degrees: Double) -> Double {
        PFDCanvas.wrapped(degrees)
    }

    func degrees(_ value: Double) -> String {
        PFDCanvas.degrees(value)
    }

    func whole(_ value: Double?) -> String {
        value.map { "\(Int($0.rounded()))" } ?? "---"
    }

    func box(_ context: GraphicsContext, label: String, value: String,
             in rect: CGRect, color: Color) {
        PFDCanvas.box(context, label: label, value: value, in: rect, color: color)
    }

    func readout(_ context: GraphicsContext, _ string: String, tip: CGPoint, width: Double,
                 pointsRight: Bool, background: Color) {
        let step: Double = pointsRight ? -1 : 1
        var path = Path()
        path.move(to: tip)
        path.addLine(to: CGPoint(x: tip.x + step * 16, y: tip.y - 20))
        path.addLine(to: CGPoint(x: tip.x + step * width, y: tip.y - 20))
        path.addLine(to: CGPoint(x: tip.x + step * width, y: tip.y + 20))
        path.addLine(to: CGPoint(x: tip.x + step * 16, y: tip.y + 20))
        path.closeSubpath()
        context.fill(path, with: .color(background))
        context.stroke(path, with: .color(.white), lineWidth: 2)
        text(context, string, at: CGPoint(x: tip.x + step * (width + 16) / 2, y: tip.y), size: 26)
    }

    func flag(_ context: GraphicsContext, _ string: String, at point: CGPoint) {
        let resolved = context.resolve(Text(string).font(.system(size: 24, weight: .bold))
            .foregroundStyle(.white))
        let measured = resolved.measure(in: Self.size)
        fill(context, CGRect(x: point.x - measured.width / 2 - 8, y: point.y - measured.height / 2 - 4,
                             width: measured.width + 16, height: measured.height + 8), .red)
        context.draw(resolved, at: point)
    }

    func fill(_ context: GraphicsContext, _ rect: CGRect, _ color: Color) {
        PFDCanvas.fill(context, rect, color)
    }

    func circle(_ context: GraphicsContext, _ center: CGPoint, radius: Double) {
        context.stroke(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                              width: radius * 2, height: radius * 2)),
                       with: .color(.white), lineWidth: 2)
    }

    func triangle(_ context: GraphicsContext, _ a: CGPoint, _ b: CGPoint, _ c: CGPoint,
                  _ color: Color) {
        PFDCanvas.triangle(context, a, b, c, color)
    }

    func line(_ context: GraphicsContext, _ from: CGPoint, _ to: CGPoint,
              width: Double, color: Color = .white) {
        PFDCanvas.line(context, from, to, width: width, color: color)
    }

    func text(_ context: GraphicsContext, _ string: String, at point: CGPoint,
              size: Double, color: Color = .white) {
        PFDCanvas.text(context, string, at: point, size: size, color: color)
    }
}
