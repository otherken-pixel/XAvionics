import SwiftUI
import AudioToolbox

/// Garmin TAS / ADS-B Traffic page: configurable range rings (2/6, 6/12, 12/24 nm),
/// altitude filter (Normal / Above / Below / Unrestricted), directional track chevrons,
/// vertical trend arrows (↑/↓ >= 500 fpm), and Traffic Advisory (TA) aural alert.
struct TrafficView: View {
    let traffic: [Int: Target]
    let position: GeoPoint?
    let values: [DataRef: Double]

    private enum AltFilter: String, CaseIterable {
        case normal = "NORM (±2700)"
        case above = "ABV (+9000/-2700)"
        case below = "BLW (+2700/-9000)"
        case unrestricted = "UNRES"
    }

    @State private var outerRange = 6.0   // 6, 12, or 24 nm
    @State private var filter = AltFilter.normal
    @State private var lastAlert = Date.distantPast

    private var innerRange: Double {
        outerRange == 6 ? 2 : outerRange / 2
    }

    private func passesFilter(_ relFeet: Double) -> Bool {
        switch filter {
        case .normal: return abs(relFeet) <= 2700
        case .above: return relFeet <= 9000 && relFeet >= -2700
        case .below: return relFeet <= 2700 && relFeet >= -9000
        case .unrestricted: return true
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height * 0.56)
                let scale = size.height * 0.44 / outerRange
                for miles in [innerRange, outerRange] {
                    let radius = miles * scale
                    context.stroke(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                          width: radius * 2, height: radius * 2)),
                                   with: .color(.white.opacity(0.6)),
                                   style: StrokeStyle(lineWidth: 1, dash: miles == innerRange ? [4, 4] : []))
                    context.draw(Text("\(Int(miles)) NM").font(.caption).foregroundStyle(.cyan),
                                 at: CGPoint(x: center.x + radius - 18, y: center.y + 12))
                }
                context.draw(Text(Image(systemName: "airplane")).font(.title).foregroundStyle(.white), at: center)
                guard let position else {
                    context.draw(Text("No position from X-Plane").foregroundStyle(.gray),
                                 at: CGPoint(x: size.width / 2, y: 24))
                    return
                }
                let heading = values[.trueHeading] ?? 0
                let ownAlt = values[.altitude] ?? 0
                var alert = false
                for target in traffic.values {
                    let miles = position.distance(to: target.point)
                    guard miles <= outerRange * 1.15 else { continue }
                    let feet = target.elevation * 3.28084 - ownAlt
                    guard passesFilter(feet) else { continue }
                    let angle = (position.bearing(to: target.point) - heading).radians
                    let at = CGPoint(x: center.x + sin(angle) * miles * scale,
                                     y: center.y - cos(angle) * miles * scale)
                    let close = miles < 1.2 && abs(feet) < 800
                    alert = alert || close
                    let color: Color = close ? .yellow : .cyan
                    if close {
                        let circle = Path(ellipseIn: CGRect(x: at.x - 8, y: at.y - 8, width: 16, height: 16))
                        context.fill(circle, with: .color(.yellow))
                    } else if let trk = target.track {
                        // Directional ADS-B chevron pointing along target's track!
                        var chev = context
                        chev.translateBy(x: at.x, y: at.y)
                        chev.rotate(by: .degrees(trk - heading))
                        var p = Path()
                        p.addLines([CGPoint(x: 0, y: -9), CGPoint(x: 7, y: 7),
                                    CGPoint(x: 0, y: 3), CGPoint(x: -7, y: 7)])
                        p.closeSubpath()
                        if miles < 5 && abs(feet) < 1200 { chev.fill(p, with: .color(color)) }
                        chev.stroke(p, with: .color(color), lineWidth: 2)
                    } else {
                        var shape = Path()
                        shape.addLines([CGPoint(x: at.x, y: at.y - 8), CGPoint(x: at.x + 7, y: at.y),
                                        CGPoint(x: at.x, y: at.y + 8), CGPoint(x: at.x - 7, y: at.y)])
                        shape.closeSubpath()
                        if miles < 5 && abs(feet) < 1200 { context.fill(shape, with: .color(color)) }
                        context.stroke(shape, with: .color(color), lineWidth: 2)
                    }
                    let arrow = target.verticalSpeed >= 500 ? "↑" : target.verticalSpeed <= -500 ? "↓" : ""
                    context.draw(Text(String(format: "%+03.0f%@", feet / 100, arrow))
                        .font(.caption.bold()).foregroundStyle(color),
                                 at: CGPoint(x: at.x, y: at.y + (feet < 0 ? 18 : -18)))
                }
                if alert {
                    context.draw(Text("TRAFFIC").font(.title2.bold()).foregroundStyle(.yellow),
                                 at: CGPoint(x: size.width / 2, y: 24))
                }
            }
            .background(.black)

            HStack(spacing: 8) {
                Button("RNG \(Int(outerRange)) NM") {
                    outerRange = outerRange == 6 ? 12 : outerRange == 12 ? 24 : 6
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 6))

                Button(filter.rawValue) {
                    let all = AltFilter.allCases
                    filter = all[(all.firstIndex(of: filter)! + 1) % all.count]
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 6))
            }
            .font(.caption.bold())
            .foregroundStyle(.cyan)
            .buttonStyle(.plain)
            .padding(8)
        }
        .onChange(of: hasAlert) { _, active in
            if active && Date().timeIntervalSince(lastAlert) > 10 {
                lastAlert = Date()
                if GTX345Logic.trafficAuralAllowed(radioAltitudeFt: values[.radioAltitude]), let position {
                    let ownAlt = values[.altitude] ?? 0
                    let hdg = values[.trueHeading] ?? 0
                    if let (slot, t) = traffic.first(where: { position.distance(to: $0.value.point) < 1.2 && abs($0.value.elevation * 3.28084 - ownAlt) < 800 }) {
                        let relBrg = normalized(position.bearing(to: t.point) - hdg)
                        let clockPos = max(1, min(12, Int(((relBrg + 15).truncatingRemainder(dividingBy: 360)) / 30) == 0 ? 12 : Int(((relBrg + 15).truncatingRemainder(dividingBy: 360)) / 30)))
                        let relFt = Int(t.elevation * 3.28084 - ownAlt)
                        CockpitAudio.shared.callTraffic(slot: slot, clock: clockPos, relAltFt: relFt, distanceNM: position.distance(to: t.point))
                    } else {
                        AudioServicesPlayAlertSound(1005)
                    }
                }
            }
        }
    }

    private var hasAlert: Bool {
        guard let position else { return false }
        let ownAlt = values[.altitude] ?? 0
        return traffic.values.contains { t in
            position.distance(to: t.point) < 1.2 && abs(t.elevation * 3.28084 - ownAlt) < 800
        }
    }
}
