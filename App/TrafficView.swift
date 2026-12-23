import SwiftUI

/// Traffic around the aircraft, heading up, with rings at 2 and 6 nm.
struct TrafficView: View {
    let traffic: [Int: Target]
    let position: GeoPoint?
    let values: [DataRef: Double]

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height * 0.6)
            let scale = size.height * 0.55 / 6     // points per nm
            for miles in [2.0, 6.0] {
                let radius = miles * scale
                context.stroke(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                      width: radius * 2, height: radius * 2)),
                               with: .color(.white.opacity(0.6)), lineWidth: 1)
                context.draw(Text("\(Int(miles))").font(.caption).foregroundColor(.gray),
                             at: CGPoint(x: center.x + radius - 8, y: center.y))
            }
            context.draw(Text(Image(systemName: "airplane")).font(.title).foregroundColor(.white), at: center)
            guard let position else {
                context.draw(Text("No position from X-Plane").foregroundColor(.gray),
                             at: CGPoint(x: size.width / 2, y: 20))
                return
            }
            var alert = false
            for target in traffic.values {
                let miles = position.distance(to: target.point)
                guard miles < 12 else { continue }
                let feet = target.elevation * 3.28084 - (values[.altitude] ?? 0)
                let angle = (position.bearing(to: target.point) - (values[.trueHeading] ?? 0)).radians
                let at = CGPoint(x: center.x + sin(angle) * miles * scale,
                                 y: center.y - cos(angle) * miles * scale)
                // A simple practice alert: close in both distance and height.
                let close = miles < 1 && abs(feet) < 800
                alert = alert || close
                let color: Color = close ? .yellow : .white
                var shape = Path()
                if close {
                    shape.addEllipse(in: CGRect(x: at.x - 7, y: at.y - 7, width: 14, height: 14))
                } else {
                    shape.addLines([CGPoint(x: at.x, y: at.y - 8), CGPoint(x: at.x + 7, y: at.y),
                                    CGPoint(x: at.x, y: at.y + 8), CGPoint(x: at.x - 7, y: at.y)])
                    shape.closeSubpath()
                }
                // Filled when within 5 nm and 1,200 ft.
                if miles < 5 && abs(feet) < 1200 { context.fill(shape, with: .color(color)) }
                context.stroke(shape, with: .color(color), lineWidth: 2)
                context.draw(Text(String(format: "%+03.0f", feet / 100)).font(.caption.bold()).foregroundColor(color),
                             at: CGPoint(x: at.x, y: at.y + (feet < 0 ? 17 : -17)))
            }
            if alert {
                context.draw(Text("TRAFFIC").font(.title2.bold()).foregroundColor(.yellow),
                             at: CGPoint(x: size.width / 2, y: 20))
            }
        }
        .background(.black)
    }
}
