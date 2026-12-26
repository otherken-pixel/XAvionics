import SwiftUI

extension PFDView {
    // MARK: - Navigation & HSI

    var gpsLOI: Bool {
        Int(values[.source] ?? 2) == 2 && (values[.gpsFailure] ?? 0) >= 6
    }

    var sourceColor: Color {
        Int(values[.source] ?? 2) == 2 ? magenta : green
    }

    private var sourceName: String {
        switch Int(values[.source] ?? -1) {
        case 0: return localizerTuned ? "LOC1" : "VOR1"
        case 1: return localizerTuned ? "LOC2" : "VOR2"
        case 2: return "GPS"
        default: return "---"
        }
    }

    /// Decoded VOR/LOC station ident for active VLOC source (Pilot's Guide §2.9 p. 2-32).
    private var activeNavStationIdent: String? {
        let src = Int(values[.source] ?? 2)
        guard src == 0 || src == 1 else { return nil }
        let freqRef: DataRef = src == 1 ? .nav2Active : .nav1Active
        guard let raw = values[freqRef] else { return nil }
        let freqInt = Int(raw.rounded())
        if src == 0, let loc = navigator.loadedLocalizer, loc.frequency == freqInt, let id = loc.ident {
            return id
        }
        return navigator.database.navaidIdent(frequency: freqInt, near: navigator.position)
    }

    func drawDeviationBar(_ context: GraphicsContext) {
        fill(context, CGRect(x: 468, y: 318, width: 264, height: 28), .black.opacity(0.75))
        text(context, sourceName, at: CGPoint(x: 500, y: 332), size: 15, color: sourceColor)
        // Pilot's Guide §2.11 (p. 2-43): Right side of LDI shows GPS phase (ENR/TERM/LPV) or VOR/LOC ident.
        let rightLabel: String = {
            if gpsLOI { return "LOI" }
            if Int(values[.source] ?? 2) == 2 { return navigator.guidance?.phase ?? "" }
            return activeNavStationIdent ?? ([1: "TO", 2: "FR"][Int(values[.fromTo] ?? 0)] ?? "")
        }()
        text(context, rightLabel, at: CGPoint(x: 700, y: 332), size: 14, color: gpsLOI ? amber : sourceColor)
        for x in [545.0, 572, 628, 655] {
            circle(context, CGPoint(x: x, y: 332), radius: 4)
        }
        if !gpsLOI, (values[.hasLateral] ?? 0) >= 1, let dots = values[.lateralDots] {
            let x = 600 + max(-2.5, min(2.5, dots)) * 27.5
            triangle(context, CGPoint(x: x, y: 321), CGPoint(x: x + 9, y: 343), CGPoint(x: x - 9, y: 343), sourceColor)
        }
    }

    func drawHSI(_ context: GraphicsContext, declutter: Bool) {
        let showHsiMap = hsiMap && !declutter
        let center = hsiArc ? CGPoint(x: 600, y: 618) : CGPoint(x: 600, y: 536)
        let radius = hsiArc ? 216.0 : 166.0

        // Clip Arc mode cleanly between the left and right softkey columns (zero button overlap!)
        var hsiCtx = context
        if hsiArc {
            hsiCtx.clip(to: Path(CGRect(x: 424, y: 392, width: 352, height: 312)))
        }

        let rose = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                          width: radius * 2, height: radius * 2))
        hsiCtx.fill(rose, with: .color(.black.opacity(0.72)))
        hsiCtx.stroke(rose, with: .color(.white), lineWidth: 2)

        if !declutter {
            let xpHasDist = (values[.hasDistance] ?? 0) >= 1
            let resolvedDist: Double? = xpHasDist ? values[.distance] : navigator.activeDistanceNM
            if let distance = resolvedDist {
                let eteSec: Double?
                if xpHasDist, let mins = values[.minutes], mins > 0 {
                    eteSec = mins * 60.0
                } else {
                    eteSec = navigator.activeETESeconds(gsKt: values[.groundSpeed])
                }
                let time = Navigator.formatETE(eteSec)
                drawStrip(context, String(format: "DIS %.1f NM   ETE ", distance) + time)
            }
        }

        let hdgFailed = (values[.failHeading] ?? 0) >= 6
        guard !hdgFailed, let heading = values[.heading] else {
            flag(context, "HDG FAIL", at: CGPoint(x: 600, y: 536))
            return
        }

        // Optional Garmin HSI Map Overlay (configurable range, airports, flight plan & traffic!)
        if showHsiMap, let ship = navigator.position {
            var mapClip = hsiCtx
            mapClip.clip(to: rose)
            let proj = Projection(middle: ship, anchor: center, scale: (radius * 0.85) / hsiRange,
                                  rotation: values[.trueHeading] ?? heading)
            // Nearby airports on HSI Map
            for apt in navigator.database.nearby(ship, radius: hsiRange * 1.1) where apt.type == "A" && (apt.runway ?? 0) >= 2500 {
                let pt = proj.screen(apt.point)
                mapClip.stroke(Path(ellipseIn: CGRect(x: pt.x - 4, y: pt.y - 4, width: 8, height: 8)), with: .color(cyan), lineWidth: 1.5)
                text(mapClip, apt.ident, at: CGPoint(x: pt.x, y: pt.y + 11), size: 9, color: cyan)
            }
            let plan = navigator.plan
            if plan.count > 1 {
                for i in 1..<plan.count {
                    var p = Path()
                    p.move(to: proj.screen(plan[i - 1].point))
                    p.addLine(to: proj.screen(plan[i].point))
                    mapClip.stroke(p, with: .color(.white.opacity(0.65)), lineWidth: 1.5)
                }
            }
            if let s = navigator.legStart, let t = navigator.target?.point {
                var p = Path()
                p.move(to: proj.screen(s))
                p.addLine(to: proj.screen(t))
                mapClip.stroke(p, with: .color(magenta), lineWidth: 3)
            }
            for wp in plan {
                let pt = proj.screen(wp.point)
                mapClip.fill(Path(ellipseIn: CGRect(x: pt.x - 3, y: pt.y - 3, width: 6, height: 6)), with: .color(.cyan))
                text(mapClip, wp.ident, at: CGPoint(x: pt.x, y: pt.y - 10), size: 11, color: .cyan)
            }
            for t in traffic.values where ship.distance(to: t.point) <= hsiRange {
                let pt = proj.screen(t.point)
                var d = Path()
                d.addLines([CGPoint(x: pt.x, y: pt.y - 5), CGPoint(x: pt.x + 5, y: pt.y),
                            CGPoint(x: pt.x, y: pt.y + 5), CGPoint(x: pt.x - 5, y: pt.y)])
                d.closeSubpath()
                mapClip.stroke(d, with: .color(.white), lineWidth: 1.5)
            }
            text(mapClip, "\(Int(hsiRange))NM", at: CGPoint(x: center.x - radius * 0.55, y: center.y + radius * 0.55),
                 size: 11, color: cyan)
        }

        // Pilot's Guide §2.9 (p. 2-32): 6-second Rate-of-Turn arc (1.5°/s = 9° tick, 3.0°/s = 18° tick; arrowhead > 4°/s)!
        if let tr = values[.turnRate], !hsiArc {
            let rateR = radius + 9
            for tickDeg in [-18.0, -9, 9, 18] {
                var t = hsiCtx
                t.translateBy(x: center.x, y: center.y)
                t.rotate(by: .degrees(tickDeg))
                line(t, CGPoint(x: 0, y: -radius - 2), CGPoint(x: 0, y: -radius - 13), width: 2, color: .white)
            }
            if abs(tr) > 0.25 {
                let sweep = max(-24.0, min(24.0, tr * 6.0))
                var turnArc = Path()
                turnArc.addArc(center: center, radius: rateR,
                               startAngle: .degrees(-90), endAngle: .degrees(-90 + sweep),
                               clockwise: sweep < 0)
                hsiCtx.stroke(turnArc, with: .color(magenta), lineWidth: 4)
                if abs(tr) > 4.0 {
                    var tip = hsiCtx
                    tip.translateBy(x: center.x, y: center.y)
                    tip.rotate(by: .degrees(sweep))
                    let dir = sweep > 0 ? 1.0 : -1.0
                    triangle(tip, CGPoint(x: dir * 7, y: -rateR),
                             CGPoint(x: -dir * 2, y: -rateR - 6),
                             CGPoint(x: -dir * 2, y: -rateR + 6), magenta)
                }
            }
        }

        var card = hsiCtx
        card.translateBy(x: center.x, y: center.y)
        card.rotate(by: .degrees(-heading))
        for mark in stride(from: 0, to: 360, by: 5) {
            var tick = card
            tick.rotate(by: .degrees(Double(mark)))
            line(tick, CGPoint(x: 0, y: -radius), CGPoint(x: 0, y: -radius + (mark % 10 == 0 ? 14 : 7)), width: 2)
            if mark % 30 == 0 {
                let cardinal = [0: "N", 90: "E", 180: "S", 270: "W"][mark]
                text(tick, cardinal ?? "\(mark / 10)", at: CGPoint(x: 0, y: -radius + 29), size: 19)
            }
        }

        // Ground Track Bug (magenta diamond on compass ring — key Garmin WCA cue!)
        if (values[.groundSpeed] ?? 0) > 5, let track = values[.groundTrack] {
            var trk = card
            trk.rotate(by: .degrees(track))
            var diamond = Path()
            diamond.addLines([CGPoint(x: 0, y: -radius + 2), CGPoint(x: 6, y: -radius + 9),
                              CGPoint(x: 0, y: -radius + 16), CGPoint(x: -6, y: -radius + 9)])
            diamond.closeSubpath()
            trk.fill(diamond, with: .color(magenta))
        }

        // Heading Bug (cyan notched block)
        if let bug = values[.headingBug] {
            var marker = card
            marker.rotate(by: .degrees(bug))
            fill(marker, CGRect(x: -15, y: -radius - 3, width: 11, height: 12), cyan)
            fill(marker, CGRect(x: 4, y: -radius - 3, width: 11, height: 12), cyan)
        }

        // Pilot's Guide §2.13 (p. 2-46): Preview (Ghost) Localizer CDI Needle is GRAY!
        if !declutter, Int(values[.source] ?? 2) == 2,
           let loc = navigator.loadedLocalizer,
           values[.nav1Active] == Double(loc.frequency),
           (values[.nav1Received] ?? 0) >= 1,
           let locCourse = loc.course ?? values[.nav1Obs] {
            let previewGray = Color(white: 0.72)
            var ghost = card
            ghost.rotate(by: .degrees(locCourse))
            let tail = radius * 0.74
            let inner = radius * 0.40
            line(ghost, CGPoint(x: 0, y: -tail), CGPoint(x: 0, y: -inner), width: 3, color: previewGray)
            line(ghost, CGPoint(x: 0, y: inner), CGPoint(x: 0, y: tail), width: 3, color: previewGray)
            var head = Path()
            head.addLines([CGPoint(x: 0, y: -tail - 16), CGPoint(x: -10, y: -tail + 4), CGPoint(x: 10, y: -tail + 4)])
            head.closeSubpath()
            ghost.stroke(head, with: .color(previewGray), lineWidth: 2)
            if let navDots = values[.nav1Hdef] {
                let gx = max(-2.5, min(2.5, navDots)) * 28
                line(ghost, CGPoint(x: gx, y: -inner + 6), CGPoint(x: gx, y: inner - 6), width: 3, color: previewGray)
            }
        }

        // Active Primary CDI Course Needle (single-line for #1/GPS, double-line for NAV2 per §2.10 p. 2-38)!
        let isNav2 = Int(values[.source] ?? 2) == 1
        let displayedCourse = (Int(values[.source] ?? 2) == 2 && navigator.obsCourse == nil)
            ? (navigator.guidance?.course ?? values[.course])
            : (Int(values[.source] ?? 2) == 2 ? (navigator.obsCourse ?? values[.course]) : values[.course])
        if !gpsLOI, let course = displayedCourse {
            var needle = card
            needle.rotate(by: .degrees(course))
            let outerLen = radius * 0.75
            let innerLen = radius * 0.40
            if isNav2 {
                for ox in [-3.5, 3.5] {
                    line(needle, CGPoint(x: ox, y: -outerLen), CGPoint(x: ox, y: -innerLen), width: 2.4, color: sourceColor)
                    line(needle, CGPoint(x: ox, y: innerLen), CGPoint(x: ox, y: outerLen), width: 2.4, color: sourceColor)
                }
            } else {
                line(needle, CGPoint(x: 0, y: -outerLen), CGPoint(x: 0, y: -innerLen), width: 6, color: sourceColor)
                line(needle, CGPoint(x: 0, y: innerLen), CGPoint(x: 0, y: outerLen), width: 6, color: sourceColor)
            }
            triangle(needle, CGPoint(x: 0, y: -outerLen - 22),
                     CGPoint(x: -14, y: -outerLen + 6), CGPoint(x: 14, y: -outerLen + 6), sourceColor)
            for x in [-56.0, -28, 28, 56] {
                circle(needle, CGPoint(x: x, y: 0), radius: 4)
            }
            // Authentic Garmin TO/FROM pointer triangle inside the compass rose!
            let fromToVal = Int(values[.fromTo] ?? 0)
            if fromToVal == 1 {
                triangle(needle, CGPoint(x: 0, y: -innerLen + 10),
                         CGPoint(x: -11, y: -innerLen + 28), CGPoint(x: 11, y: -innerLen + 28), sourceColor)
            } else if fromToVal == 2 {
                triangle(needle, CGPoint(x: 0, y: innerLen - 10),
                         CGPoint(x: -11, y: innerLen - 28), CGPoint(x: 11, y: innerLen - 28), sourceColor)
            }
            if (values[.hasLateral] ?? 0) >= 1, let dots = values[.lateralDots] {
                let x = max(-2.5, min(2.5, dots)) * 28
                if isNav2 {
                    line(needle, CGPoint(x: x - 2.5, y: -innerLen + 6), CGPoint(x: x - 2.5, y: innerLen - 6), width: 2.4, color: sourceColor)
                    line(needle, CGPoint(x: x + 2.5, y: -innerLen + 6), CGPoint(x: x + 2.5, y: innerLen - 6), width: 2.4, color: sourceColor)
                } else {
                    line(needle, CGPoint(x: x, y: -innerLen + 6), CGPoint(x: x, y: innerLen - 6), width: 6, color: sourceColor)
                }
            }
        }

        // Pilot's Guide §2.14 (p. 2-49): Bearing pointers are mutually exclusive with HSI Map (and hidden in declutter).
        let pointers: [Bearing: (DataRef, DataRef?)] = [.nav1: (.nav1Bearing, .nav1Received),
                                                        .nav2: (.nav2Bearing, .nav2Received),
                                                        .gps: (.gpsBearing, nil)]
        if !showHsiMap && !declutter {
            if let (ref, received) = pointers[bearing], let toStation = values[ref],
               received.map({ (values[$0] ?? 0) >= 1 }) ?? true {
                var pointer = card
                pointer.rotate(by: .degrees(toStation))
                line(pointer, CGPoint(x: 0, y: -radius * 0.86), CGPoint(x: 0, y: -radius * 0.60), width: 3, color: cyan)
                line(pointer, CGPoint(x: 0, y: radius * 0.60), CGPoint(x: 0, y: radius * 0.86), width: 3, color: cyan)
                triangle(pointer, CGPoint(x: 0, y: -radius * 0.89),
                         CGPoint(x: -9, y: -radius * 0.78), CGPoint(x: 9, y: -radius * 0.78), cyan)
            }
            if let (ref, received) = pointers[bearing2], let toStation = values[ref],
               received.map({ (values[$0] ?? 0) >= 1 }) ?? true {
                var pointer = card
                pointer.rotate(by: .degrees(toStation))
                for x in [-4.0, 4] {
                    line(pointer, CGPoint(x: x, y: -radius * 0.82), CGPoint(x: x, y: -radius * 0.60), width: 2, color: cyan)
                    line(pointer, CGPoint(x: x, y: radius * 0.60), CGPoint(x: x, y: radius * 0.86), width: 2, color: cyan)
                }
                triangle(pointer, CGPoint(x: 0, y: -radius * 0.89),
                         CGPoint(x: -10, y: -radius * 0.79), CGPoint(x: 10, y: -radius * 0.79), cyan)
            }
        }

        // HSI internal annunciations (phase, LOI, OBS/SUSP, XTK when off-scale, VOR/LOC ident, BC)
        if Int(values[.source] ?? 2) == 2 {
            if gpsLOI {
                let loiRect = CGRect(x: 512, y: center.y - 48, width: 48, height: 24)
                fill(hsiCtx, loiRect, .black.opacity(0.9))
                hsiCtx.stroke(Path(loiRect), with: .color(amber), lineWidth: 1.5)
                text(hsiCtx, "LOI", at: CGPoint(x: loiRect.midX, y: loiRect.midY), size: 15, color: amber)
            } else if let g = navigator.guidance {
                text(hsiCtx, g.phase, at: CGPoint(x: 536, y: center.y - 36), size: 16, color: magenta)
                // Pilot's Guide §2.10 (p. 2-38): Display numeric XTK when cross-track exceeds full scale.
                if abs(g.cross) > g.fullScale {
                    text(hsiCtx, String(format: "XTK %.1f", abs(g.cross)),
                         at: CGPoint(x: 600, y: center.y + 42), size: 13, color: magenta)
                }
            }
            if navigator.obsCourse != nil {
                text(hsiCtx, "OBS", at: CGPoint(x: 664, y: center.y - 36), size: 15, color: .white)
            } else if navigator.suspended {
                text(hsiCtx, "SUSP", at: CGPoint(x: 664, y: center.y - 36), size: 15, color: .white)
            }
        } else {
            if let id = activeNavStationIdent {
                text(hsiCtx, id, at: CGPoint(x: 536, y: center.y - 36), size: 15, color: green)
            }
            if Int(values[.backCourseMode] ?? 0) == 2 {
                text(hsiCtx, "BC", at: CGPoint(x: 664, y: center.y - 36), size: 16, color: green)
            }
        }

        // Own aircraft symbol
        line(hsiCtx, CGPoint(x: center.x, y: center.y - 22), CGPoint(x: center.x, y: center.y + 24), width: 4)
        line(hsiCtx, CGPoint(x: center.x - 20, y: center.y - 6), CGPoint(x: center.x + 20, y: center.y - 6), width: 4)
        line(hsiCtx, CGPoint(x: center.x - 10, y: center.y + 20), CGPoint(x: center.x + 10, y: center.y + 20), width: 4)

        // Top heading box, HDG bug box, CRS box
        let headingBox = CGRect(x: 558, y: 350, width: 84, height: 30)
        fill(context, headingBox, .black)
        context.stroke(Path(headingBox), with: .color(.white), lineWidth: 1)
        text(context, degrees(heading), at: CGPoint(x: 600, y: 365), size: 22)
        if !declutter {
            box(context, label: "HDG", value: values[.headingBug].map(degrees) ?? "---",
                in: CGRect(x: 460, y: 352, width: 70, height: 44), color: cyan)
            box(context, label: "CRS", value: displayedCourse.map(degrees) ?? "---",
                in: CGRect(x: 720, y: 352, width: 70, height: 44), color: sourceColor)
        }

        // Bearing Pointer 1 & 2 info boxes (hidden during HSI Map or Extreme Attitude declutter)
        if !showHsiMap && !declutter {
            let brgX: Double = reversionary ? 128 : 16
            let brgW: Double = reversionary ? 76 : 184
            drawBearingInfo(context, pointer: bearing, title: "BRG1", rect: CGRect(x: brgX, y: 556, width: brgW, height: 52))
            drawBearingInfo(context, pointer: bearing2, title: "BRG2", rect: CGRect(x: brgX, y: 616, width: brgW, height: 52))
        }
    }

    private func drawBearingInfo(_ context: GraphicsContext, pointer: Bearing, title: String, rect: CGRect) {
        guard pointer != .off else { return }
        fill(context, rect, .black.opacity(0.85))
        context.stroke(Path(rect), with: .color(cyan.opacity(0.75)), lineWidth: 1)
        let src: String
        let detail: String
        switch pointer {
        case .off: return
        case .nav1:
            src = "NAV1"
            let dme = (values[.nav1HasDme] ?? 0) >= 1 ? values[.nav1DmeDist].map { String(format: "%.1f NM", $0) } : nil
            let freqInt = values[.nav1Active].map { Int($0.rounded()) }
            let ident = freqInt.flatMap { navigator.database.navaidIdent(frequency: $0, near: navigator.position) }
            let freqStr = values[.nav1Active].map { String(format: "%.2f", $0 / 100) } ?? "---"
            detail = [ident, dme ?? freqStr].compactMap { $0 }.joined(separator: " ")
        case .nav2:
            src = "NAV2"
            let dme = (values[.nav2HasDme] ?? 0) >= 1 ? values[.nav2DmeDist].map { String(format: "%.1f NM", $0) } : nil
            let freqInt = values[.nav2Active].map { Int($0.rounded()) }
            let ident = freqInt.flatMap { navigator.database.navaidIdent(frequency: $0, near: navigator.position) }
            let freqStr = values[.nav2Active].map { String(format: "%.2f", $0 / 100) } ?? "---"
            detail = [ident, dme ?? freqStr].compactMap { $0 }.joined(separator: " ")
        case .gps:
            src = "GPS"
            if let g = navigator.guidance {
                detail = "\(g.to.ident)  " + String(format: "%.1f NM", g.distance)
            } else {
                detail = "---"
            }
        }
        text(context, "\(title) \(src)", at: CGPoint(x: rect.midX, y: rect.minY + 15), size: 12, color: cyan)
        text(context, detail, at: CGPoint(x: rect.midX, y: rect.maxY - 15), size: rect.width < 100 ? 11 : 14, color: .white)
    }

    private func drawStrip(_ context: GraphicsContext, _ string: String) {
        fill(context, CGRect(x: 760, y: 676, width: 270, height: 26), .black.opacity(0.9))
        text(context, string, at: CGPoint(x: 895, y: 689), size: 14, color: sourceColor)
    }

    func drawKnobs(_ context: GraphicsContext) {
        fill(context, CGRect(x: 0, y: 708, width: 1180, height: 112), Color(white: 0.09))
        for center in [Self.leftKnob, Self.rightKnob] {
            for (radius, color) in [(42.0, Color(white: 0.18)), (22, Color(white: 0.07))] {
                let shape = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                   width: radius * 2, height: radius * 2))
                context.fill(shape, with: .color(color))
                context.stroke(shape, with: .color(.gray), lineWidth: 2)
            }
        }

        // G500 TXi §1.7.1 Knob Function Indicator / locator bar
        let names = KnobFunction.allCases.map(\.label)
        let bar = CGRect(x: 250, y: 792, width: 680, height: 24)
        fill(context, bar, Color(white: 0.12))
        for (index, name) in names.enumerated() {
            let x = bar.minX + (Double(index) + 0.5) * (bar.width / Double(names.count))
            let active = index == knobFunction.rawValue
            text(context, name, at: CGPoint(x: x, y: bar.midY), size: 13, color: active ? cyan : .gray)
        }

        text(context, "GARMIN  G500 TXi", at: CGPoint(x: 590, y: 748), size: 16, color: Color(white: 0.55))
        text(context, "OUTER: FUNCTION   INNER: ADJUST   PUSH: SYNC/STD",
             at: CGPoint(x: 590, y: 770), size: 11, color: Color(white: 0.45))
    }

    func drawSideButtons(_ context: GraphicsContext, now: Date) {
        func button(_ rect: CGRect, _ title: String, _ value: String, highlight: Color = .white,
                    bg: Color = .black.opacity(0.85), border: Color = .gray) {
            fill(context, rect, bg)
            context.stroke(Path(rect), with: .color(border), lineWidth: border == .gray ? 1 : 2)
            text(context, title, at: CGPoint(x: rect.midX, y: rect.minY + 14), size: 12, color: bg == .black.opacity(0.85) ? .gray : .black)
            text(context, value, at: CGPoint(x: rect.midX, y: rect.maxY - 15), size: 15, color: highlight)
        }
        if showUTC {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = .gmt
            let comps = cal.dateComponents([.hour, .minute, .second], from: now)
            let utc = String(format: "%02d:%02d:%02d", comps.hour ?? 0, comps.minute ?? 0, comps.second ?? 0)
            button(Self.timerArea, "UTC", utc, highlight: cyan)
        } else {
            let seconds = Int(timerStart.map { now.timeIntervalSince($0) } ?? timerElapsed)
            button(Self.timerArea, "Timer", String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60))
        }
        button(Self.bearingArea, "BRG 1", hsiMap ? "---" : ["Off", "NAV1", "NAV2", "GPS"][bearing.rawValue],
               highlight: (bearing == .off || hsiMap) ? .gray : cyan)
        button(Self.bearing2Area, "BRG 2", hsiMap ? "---" : ["Off", "NAV1", "NAV2", "GPS"][bearing2.rawValue],
               highlight: (bearing2 == .off || hsiMap) ? .gray : cyan)
        button(Self.hsiModeArea, "HSI", hsiArc ? "ARC" : hsiMap ? "MAP \(Int(hsiRange))" : "360°", highlight: cyan)
        let isStd = abs((values[.baro] ?? 29.92) - 29.92) < 0.005
        button(Self.standardArea, "Baro", isStd ? "PRE" : "STD", highlight: isStd ? cyan : .white)
        // Pilot's Guide §2.10 (p. 2-39): Flash CDI softkey as a source-switch reminder on ILS/LOC approach!
        let cdiReminder = Int(values[.source] ?? 2) == 2 && !navigator.cdiAutoSwitch
            && navigator.loadedLocalizer != nil && (values[.nav1Received] ?? 0) >= 1
            && navigator.target?.leg?.kind == .approach && (navigator.guidance?.distance ?? 99) < 15
        let cdiFlash = cdiReminder && Int(now.timeIntervalSinceReferenceDate * 2) % 2 == 0
        button(Self.cdiArea, "CDI", sourceName,
               highlight: cdiFlash ? .black : sourceColor,
               bg: cdiFlash ? amber : .black.opacity(0.85),
               border: cdiReminder ? amber : .gray)
        button(Self.obsArea, navigator.suspended ? "SUSP" : "OBS",
               navigator.suspended ? "UNSUSP" : (navigator.obsCourse != nil ? "ON" : "OFF"),
               highlight: navigator.obsCourse != nil || navigator.suspended ? green : .white)
        button(Self.menuArea, "PFD", "MENU", highlight: showMenu ? cyan : .white)
        let blink = navigator.unread && Int(now.timeIntervalSinceReferenceDate * 2) % 2 == 0
        button(Self.advisoriesArea, "ADVISORY", navigator.advisories.isEmpty ? "NONE" : "MSG",
               highlight: blink ? .black : (navigator.unread ? .yellow : .white),
               bg: blink ? .yellow : .black.opacity(0.85),
               border: navigator.unread ? .yellow : .gray)
        button(Self.splitFullArea, "GDU 1060", gduFullPFD ? "FULL" : "SPLIT", highlight: cyan)
    }

    /// Barometric or Radio minimums: cyan (magenta when Temp Comped), white within 100 ft, yellow at/below.
    func drawMinimums(_ context: GraphicsContext) {
        let effMin = effectiveMinimums
        guard effMin > 0, let altitude = values[.altitude] else {
            let rect = CGRect(x: 920, y: 306, width: 112, height: 32)
            fill(context, rect, .black.opacity(0.65))
            context.stroke(Path(rect), with: .color(Color(white: 0.35)), lineWidth: 1)
            text(context, "MIN OFF", at: CGPoint(x: rect.midX, y: rect.midY), size: 14, color: .gray)
            return
        }
        let refAlt = minimumsRA ? (values[.radioAltitude] ?? altitude) : altitude
        let above = refAlt - Double(effMin)
        let color: Color = above <= 0 ? .yellow : (above <= 100 ? .white : (isMinimumsTempComped ? magenta : cyan))
        let rect = CGRect(x: 916, y: 306, width: 120, height: 32)
        fill(context, rect, .black.opacity(0.85))
        context.stroke(Path(rect), with: .color(color), lineWidth: 1)
        let prefix = isMinimumsTempComped ? "❄BARO" : (minimumsRA ? "RA" : "BARO")
        text(context, "\(prefix) \(effMin)", at: CGPoint(x: rect.midX, y: rect.midY), size: 14, color: color)
        if above <= 0 && (values[.groundSpeed] ?? 0) > 30 {
            fill(context, CGRect(x: 525, y: 86, width: 150, height: 30), .yellow)
            text(context, "MINIMUMS", at: CGPoint(x: 600, y: 101), size: 22, color: .black)
        }
    }

    func drawMarkers(_ context: GraphicsContext) {
        let markers: [(DataRef, String, Color)] = [(.outerMarker, "O", cyan), (.middleMarker, "M", .yellow),
                                                   (.innerMarker, "I", .white)]
        for (ref, letter, color) in markers where (values[ref] ?? 0) >= 1 {
            fill(context, CGRect(x: 726, y: 58, width: 34, height: 32), color)
            text(context, letter, at: CGPoint(x: 743, y: 74), size: 22, color: .black)
        }
    }
}
