import SwiftUI
import simd

private let cyan = Color(red: 0, green: 0.90, blue: 1)
private let magenta = Color(red: 1, green: 0.24, blue: 0.94)
private let green = Color(red: 0.18, green: 0.90, blue: 0.42)
private let amber = Color(red: 1.0, green: 0.78, blue: 0.0)

extension PFDView {
    // MARK: - Garmin G500 TXi SVT Conformal Overlays

    func drawSVTRunways(_ context: GraphicsContext, cam: SVTCamera) {
        let nearby = runways.nearby(cam.position, radiusNM: 14)
        guard !nearby.isEmpty else { return }
        let destApt = UserDefaults.standard.string(forKey: "destination") ?? navigator.planAirports.last ?? ""

        for rwy in nearby {
            let isDest = rwy.airport == destApt
            let elevFt = rwy.elevationFt + 3.0 // slight lift so crisp above DEM triangles
            let p1 = cam.enu(of: rwy.p1, altitudeFt: elevFt)
            let p2 = cam.enu(of: rwy.p2, altitudeFt: elevFt)
            let axis = p2 - p1
            let horizLen = hypot(axis.x, axis.z)
            guard horizLen > 50 else { continue }
            // Perpendicular right unit vector in horizontal plane
            let halfWidM = max(12.0, rwy.widthFt * 0.3048 * 0.5)
            let perp = SIMD3<Double>(-axis.z / horizLen, 0, axis.x / horizLen) * halfWidM

            guard let c1 = cam.projectENU(p1 - perp),
                  let c2 = cam.projectENU(p1 + perp),
                  let c3 = cam.projectENU(p2 + perp),
                  let c4 = cam.projectENU(p2 - perp) else { continue }

            var poly = Path()
            poly.move(to: c1.screen)
            poly.addLine(to: c2.screen)
            poly.addLine(to: c3.screen)
            poly.addLine(to: c4.screen)
            poly.closeSubpath()

            context.fill(poly, with: .color(Color(white: 0.14).opacity(0.88)))
            context.stroke(poly, with: .color(isDest ? cyan : .white), lineWidth: isDest ? 2.2 : 1.5)

            // Centerline & extended final approach centerline for destination airport runways
            if let mid1 = cam.projectENU(p1), let mid2 = cam.projectENU(p2) {
                var cl = Path()
                cl.move(to: mid1.screen)
                cl.addLine(to: mid2.screen)
                context.stroke(cl, with: .color(.white.opacity(0.8)),
                               style: StrokeStyle(lineWidth: 1, dash: [6, 5]))
            }
            if isDest {
                let unitAxis = SIMD3<Double>(axis.x / horizLen, 0, axis.z / horizLen)
                let ext1 = p1 - unitAxis * 5500.0 // ~3 NM extended centerline from end 1
                let ext2 = p2 + unitAxis * 5500.0 // ~3 NM extended centerline from end 2
                if let a = cam.projectENU(ext1), let b = cam.projectENU(p1) {
                    var ext = Path()
                    ext.move(to: a.screen); ext.addLine(to: b.screen)
                    context.stroke(ext, with: .color(cyan.opacity(0.65)),
                                   style: StrokeStyle(lineWidth: 1.5, dash: [10, 8]))
                }
                if let a = cam.projectENU(ext2), let b = cam.projectENU(p2) {
                    var ext = Path()
                    ext.move(to: a.screen); ext.addLine(to: b.screen)
                    context.stroke(ext, with: .color(cyan.opacity(0.65)),
                                   style: StrokeStyle(lineWidth: 1.5, dash: [10, 8]))
                }
            }
        }
    }

    func drawSVTAirportSigns(_ context: GraphicsContext, cam: SVTCamera) {
        let airports = navigator.database.nearby(cam.position, radius: 15)
            .filter { $0.type == "A" }
            .sorted { cam.position.distance(to: $0.point) < cam.position.distance(to: $1.point) }
            .prefix(10)

        var placed: [CGPoint] = []
        let activeDest = UserDefaults.standard.string(forKey: "destination") ?? navigator.planAirports.last ?? ""

        for apt in airports {
            let elevFt = runways.elevations[apt.ident]
                ?? terrain.elevationMeters(lat: apt.lat, lon: apt.lon).map { Double($0) * 3.28084 }
                ?? 0
            guard let base = cam.project(apt.point, altitudeFt: elevFt + 5),
                  let top = cam.project(apt.point, altitudeFt: elevFt + 650) else { continue }
            let pt = top.screen
            // Keep signposts inside the attitude viewport and clear of airspeed/altitude tapes
            guard pt.x > 290, pt.x < 860, pt.y > 46, pt.y < 340 else { continue }
            if placed.contains(where: { abs($0.x - pt.x) < 62 && abs($0.y - pt.y) < 24 }) { continue }
            placed.append(pt)

            let highlight = apt.ident == activeDest
            line(context, CGPoint(x: pt.x, y: pt.y + 10), base.screen,
                 width: 1.2, color: (highlight ? magenta : cyan).opacity(0.75))

            let tagRect = CGRect(x: pt.x - 28, y: pt.y - 10, width: 56, height: 20)
            fill(context, tagRect, Color.black.opacity(0.72))
            context.stroke(Path(tagRect), with: .color(highlight ? magenta : cyan), lineWidth: 1.2)
            text(context, apt.ident, at: pt, size: 12, color: highlight ? magenta : cyan)
        }
    }

    func drawSVTPathways(_ context: GraphicsContext, cam: SVTCamera) {
        guard let g = navigator.guidance, !navigator.suspended else { return }
        let trueCourse = normalized(g.course + navigator.variation)
        let isApproach = g.to.leg?.kind == .approach && g.to.leg?.missed != true
        let courseRad = trueCourse.radians
        let dirHoriz = SIMD3<Double>(sin(courseRad), 0, cos(courseRad))
        let rightVec = SIMD3<Double>(cos(courseRad), 0, -sin(courseRad))

        // Target altitude along the pathway: glidepath/VNAV target or selected altitude
        let targetAltFt: Double = {
            if let legAlt = g.to.leg?.altitude { return legAlt }
            if let v = navigator.vertical { return v.altitude }
            return values[.selectedAltitude] ?? (cam.altitudeMeters * 3.28084)
        }()
        let glideDeg = g.to.leg?.glidepath ?? (navigator.vertical != nil ? navigator.vnavAngle : 0.0)

        // Anchor pathway laterally to the active leg track passing through g.to
        let toENU = cam.enu(of: g.to.point, altitudeFt: targetAltFt)
        let alongDistM = toENU.x * dirHoriz.x + toENU.z * dirHoriz.z
        let crossM = toENU.x * rightVec.x + toENU.z * rightVec.z
        guard alongDistM > 180 else { return }

        let halfW: Double = isApproach ? 42.0 : 95.0
        let halfH: Double = isApproach ? 24.0 : 52.0
        let distancesNM: [Double] = isApproach ? [0.4, 0.8, 1.3, 1.9, 2.6] : [0.6, 1.3, 2.1, 3.0, 4.0]

        for (i, dNM) in distancesNM.enumerated() {
            let aheadM = dNM * 1852.0
            guard aheadM < alongDistM else { continue }
            let remainingM = alongDistM - aheadM
            let boxAltFt: Double = {
                if glideDeg > 0.2 {
                    let climbFt = remainingM * tan(glideDeg.radians) * 3.28084
                    let selAlt = values[.selectedAltitude] ?? 99_999
                    return min(targetAltFt + climbFt, isApproach ? targetAltFt + climbFt : max(targetAltFt, selAlt))
                }
                return values[.selectedAltitude] ?? (cam.altitudeMeters * 3.28084)
            }()

            let centerENU = dirHoriz * aheadM + rightVec * crossM
                + SIMD3<Double>(0, boxAltFt * 0.3048 - cam.altitudeMeters, 0)

            guard let tl = cam.projectENU(centerENU - rightVec * halfW + SIMD3<Double>(0, halfH, 0)),
                  let tr = cam.projectENU(centerENU + rightVec * halfW + SIMD3<Double>(0, halfH, 0)),
                  let br = cam.projectENU(centerENU + rightVec * halfW - SIMD3<Double>(0, halfH, 0)),
                  let bl = cam.projectENU(centerENU - rightVec * halfW - SIMD3<Double>(0, halfH, 0)) else { continue }

            let alpha = max(0.28, 0.90 - Double(i) * 0.14)
            let boxColor = magenta.opacity(alpha)
            // Garmin SVT Pathways: open corner brackets for a clean, uncluttered Highway-in-the-Sky
            drawPathwayBracket(context, corner: tl.screen, a: tr.screen, b: bl.screen, color: boxColor)
            drawPathwayBracket(context, corner: tr.screen, a: tl.screen, b: br.screen, color: boxColor)
            drawPathwayBracket(context, corner: br.screen, a: bl.screen, b: tr.screen, color: boxColor)
            drawPathwayBracket(context, corner: bl.screen, a: br.screen, b: tl.screen, color: boxColor)
        }
    }

    func drawPathwayBracket(_ context: GraphicsContext, corner: CGPoint,
                                    a: CGPoint, b: CGPoint, color: Color) {
        let p1 = CGPoint(x: corner.x + (a.x - corner.x) * 0.26, y: corner.y + (a.y - corner.y) * 0.26)
        let p2 = CGPoint(x: corner.x + (b.x - corner.x) * 0.26, y: corner.y + (b.y - corner.y) * 0.26)
        var path = Path()
        path.move(to: p1)
        path.addLine(to: corner)
        path.addLine(to: p2)
        context.stroke(path, with: .color(color), lineWidth: 2.2)
    }

    func drawSVTHorizonHeading(_ context: GraphicsContext, cam: SVTCamera) {
        let variation = navigator.variation
        for magDeg in stride(from: 0, to: 360, by: 10) {
            let trueBrg = normalized(Double(magDeg) + variation)
            guard let pt = cam.projectDirection(trueBearing: trueBrg, elevationDeg: 0),
                  pt.x > 260, pt.x < 890, pt.y > 52, pt.y < 365 else { continue }
            let major = magDeg % 30 == 0
            line(context, CGPoint(x: pt.x, y: pt.y - (major ? 7 : 4)),
                 CGPoint(x: pt.x, y: pt.y + 2), width: major ? 1.8 : 1.1, color: .white.opacity(0.9))
            if major {
                let label = String(format: "%03d", magDeg == 0 ? 360 : magDeg)
                text(context, label, at: CGPoint(x: pt.x, y: pt.y - 16), size: 12, color: .white.opacity(0.92))
            }
        }
    }

    func drawFlightPathMarker(_ context: GraphicsContext, cam: SVTCamera) {
        guard let gs = values[.groundSpeed], gs > 30 else { return }
        let vsFpm = values[.verticalSpeed] ?? 0
        let gsFpm = gs * 101.2686 // 1 kt = 101.2686 ft/min
        let fpaDeg = atan2(vsFpm, gsFpm) * 180.0 / .pi
        let trackMag = values[.groundTrack] ?? values[.heading] ?? 0
        let trackTrue = normalized(trackMag + navigator.variation)
        guard let rawPt = cam.projectDirection(trueBearing: trackTrue, elevationDeg: fpaDeg) else { return }
        let pt = CGPoint(x: max(300, min(860, rawPt.x)), y: max(68, min(338, rawPt.y)))

        // Draw crisp black backing then Garmin green FPM symbol (circle + wings + vertical tail)
        for (color, width) in [(Color.black.opacity(0.75), 5.0), (green, 2.6)] {
            context.stroke(Path(ellipseIn: CGRect(x: pt.x - 10, y: pt.y - 10, width: 20, height: 20)),
                           with: .color(color), lineWidth: width)
            line(context, CGPoint(x: pt.x - 24, y: pt.y), CGPoint(x: pt.x - 10, y: pt.y), width: width, color: color)
            line(context, CGPoint(x: pt.x + 10, y: pt.y), CGPoint(x: pt.x + 24, y: pt.y), width: width, color: color)
            line(context, CGPoint(x: pt.x, y: pt.y - 10), CGPoint(x: pt.x, y: pt.y - 21), width: width, color: color)
        }
    }

    /// Conformal 3D TCAS traffic targets in Synthetic Vision (amber TA, cyan proximate, white other).
    func drawSVTTraffic(_ context: GraphicsContext, cam: SVTCamera) {
        let myAltFt = cam.altitudeMeters * 3.28084
        for target in traffic.values where target.isThere {
            let distNM = cam.position.distance(to: target.point)
            guard distNM > 0.05, distNM <= 15.0 else { continue }
            let tAltFt = target.elevation * 3.28084
            guard let proj = cam.project(target.point, altitudeFt: tAltFt) else { continue }
            let pt = proj.screen
            guard pt.x > 260, pt.x < 890, pt.y > 50, pt.y < 360 else { continue }

            let relFt = tAltFt - myAltFt
            let isTA = distNM < 3.0 && abs(relFt) < 1000
            let isProx = distNM < 6.0 && abs(relFt) < 1200
            let sz: Double = max(6, min(14, 16 - distNM * 0.7))

            if isTA {
                let circle = Path(ellipseIn: CGRect(x: pt.x - sz, y: pt.y - sz, width: sz * 2, height: sz * 2))
                context.fill(circle, with: .color(amber))
                context.stroke(circle, with: .color(.black), lineWidth: 1.5)
            } else {
                var diamond = Path()
                diamond.addLines([
                    CGPoint(x: pt.x, y: pt.y - sz), CGPoint(x: pt.x + sz, y: pt.y),
                    CGPoint(x: pt.x, y: pt.y + sz), CGPoint(x: pt.x - sz, y: pt.y)
                ])
                diamond.closeSubpath()
                if isProx {
                    context.fill(diamond, with: .color(cyan))
                    context.stroke(diamond, with: .color(.black), lineWidth: 1.2)
                } else {
                    context.fill(diamond, with: .color(.black.opacity(0.55)))
                    context.stroke(diamond, with: .color(.white), lineWidth: 1.8)
                }
            }
            let hundreds = Int((relFt / 100.0).rounded())
            let arrow = target.verticalSpeed > 500 ? "↑" : (target.verticalSpeed < -500 ? "↓" : "")
            let tag = String(format: "%+03d%@", hundreds, arrow)
            text(context, tag, at: CGPoint(x: pt.x, y: pt.y - sz - 9), size: 11,
                 color: isTA ? amber : isProx ? cyan : .white)
        }
    }

    /// 3D FAA Obstacle Towers in Synthetic Vision (amber within 1000 ft, red within 100 ft / above).
    func drawSVTObstacles(_ context: GraphicsContext, cam: SVTCamera) {
        let obs = ObstacleDatabase.Store.shared.database.nearby(cam.position, radiusNM: 10, minAGL: 300)
        guard !obs.isEmpty else { return }
        let myAltFt = cam.altitudeMeters * 3.28084
        for o in obs.prefix(25) {
            let baseFt = o.mslFt - o.aglFt
            guard let base = cam.project(o.point, altitudeFt: baseFt),
                  let top = cam.project(o.point, altitudeFt: o.mslFt) else { continue }
            let relFt = o.mslFt - myAltFt
            let col: Color = relFt >= -100 ? .red : relFt >= -1000 ? amber : Color(white: 0.78)
            line(context, base.screen, top.screen, width: 2.0, color: col)
            let cap = Path(ellipseIn: CGRect(x: top.screen.x - 3, y: top.screen.y - 3, width: 6, height: 6))
            context.fill(cap, with: .color(col))
        }
    }

    /// Authentic Garmin G500 TXi lower-left PFD Inset Mini-Map (active route, airports, traffic).
    func drawInsetMap(_ context: GraphicsContext) {
        guard let ship = navigator.position else { return }
        let rect = CGRect(x: 16, y: 534, width: 186, height: 158)
        fill(context, rect, Color.black.opacity(0.84))
        context.stroke(Path(rect), with: .color(Color(white: 0.45)), lineWidth: 1.5)

        var clipped = context
        clipped.clip(to: Path(rect))
        let rangeNM = 15.0
        let anchor = CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.68)
        let hdgTrue = values[.trueHeading] ?? 0
        let proj = Projection(middle: ship, anchor: anchor, scale: (rect.height * 0.55) / rangeNM, rotation: hdgTrue)

        // Range ring
        let ringR = rect.height * 0.36
        clipped.stroke(Path(ellipseIn: CGRect(x: anchor.x - ringR, y: anchor.y - ringR, width: ringR * 2, height: ringR * 2)),
                       with: .color(.white.opacity(0.28)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

        // Nearby airports
        for apt in navigator.database.nearby(ship, radius: 18) where apt.type == "A" {
            let p = proj.screen(apt.point)
            guard rect.contains(p) else { continue }
            clipped.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(cyan))
            text(clipped, apt.ident, at: CGPoint(x: p.x + 18, y: p.y), size: 9, color: cyan)
        }

        // Active flight plan
        if navigator.plan.count >= 2 {
            for i in 1..<navigator.plan.count {
                let isAct = navigator.active == i && navigator.offPlan == nil
                line(clipped, proj.screen(navigator.plan[i - 1].point), proj.screen(navigator.plan[i].point),
                     width: isAct ? 2.4 : 1.4, color: isAct ? magenta : .white.opacity(0.7))
            }
        }
        if let off = navigator.offPlan {
            line(clipped, anchor, proj.screen(off.point), width: 2.2, color: magenta)
        }

        // Traffic dots
        let myAltFt = values[.elevation].map { $0 * 3.28084 } ?? (values[.altitude] ?? 0)
        for t in traffic.values where t.isThere {
            let p = proj.screen(t.point)
            guard rect.contains(p) else { continue }
            let rel = abs(t.elevation * 3.28084 - myAltFt)
            let c: Color = ship.distance(to: t.point) < 3 && rel < 1000 ? amber : .white
            clipped.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(c))
        }

        // Ownship chevron
        triangle(clipped, CGPoint(x: anchor.x, y: anchor.y - 7),
                 CGPoint(x: anchor.x - 5, y: anchor.y + 5),
                 CGPoint(x: anchor.x + 5, y: anchor.y + 5), .white)
        text(clipped, "INSET 15NM", at: CGPoint(x: rect.minX + 42, y: rect.minY + 11), size: 10, color: cyan)
    }

}
