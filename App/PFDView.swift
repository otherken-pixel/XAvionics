import SwiftUI

private let cyan = Color(red: 0, green: 0.90, blue: 1)
private let magenta = Color(red: 1, green: 0.24, blue: 0.94)
private let green = Color(red: 0.18, green: 0.90, blue: 0.42)

/// Primary flight display, drawn on a 1180 x 820 canvas and scaled to fit.
/// The top 708 points are the screen; the strip below holds two knobs.
struct PFDView: View {
    @ObservedObject var navigator: Navigator
    let apDisconnected: Date?
    let values: [DataRef: Double]
    let isLive: Bool
    let set: (DataRef, Double) -> Void

    @AppStorage("vr") private var vr = 0
    @AppStorage("vx") private var vx = 0
    @AppStorage("vy") private var vy = 0
    @AppStorage("vg") private var vg = 0
    @State private var bearing2 = Bearing.off

    private static let size = CGSize(width: 1180, height: 820)
    private static let leftKnob = CGPoint(x: 90, y: 756)
    private static let rightKnob = CGPoint(x: 1090, y: 756)

    @State private var leftSetsCourse = false
    @State private var rightMode = RightKnob.baro
    @AppStorage("minimums") private var minimums = 0
    @State private var bearing = Bearing.off
    @State private var timerStart: Date?
    @State private var timerElapsed: TimeInterval = 0

    private enum RightKnob: Int { case baro, altitude, minimums }
    private enum Bearing: Int { case off, nav1, nav2, gps }
    private static let timerArea = CGRect(x: 322, y: 556, width: 104, height: 50)
    private static let bearingArea = CGRect(x: 322, y: 620, width: 104, height: 50)
    private static let cdiArea = CGRect(x: 776, y: 620, width: 104, height: 50)
    private static let bearing2Area = CGRect(x: 210, y: 620, width: 104, height: 50)
    private static let standardArea = CGRect(x: 776, y: 556, width: 104, height: 50)
    @State private var turned = 0

    var body: some View {
        GeometryReader { geometry in
            let scale = min(geometry.size.width / Self.size.width, geometry.size.height / Self.size.height)
            let origin = CGPoint(x: (geometry.size.width - Self.size.width * scale) / 2,
                                 y: (geometry.size.height - Self.size.height * scale) / 2)
            TimelineView(.periodic(from: .now, by: 0.25)) { timeline in
                Canvas { context, _ in
                    context.translateBy(x: origin.x, y: origin.y)
                    context.scaleBy(x: scale, y: scale)
                    context.clip(to: Path(CGRect(origin: .zero, size: Self.size)))
                    draw(context, now: timeline.date)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    turn(start: canvasPoint(drag.startLocation, origin, scale),
                         travel: drag.translation.height / scale)
                }
                .onEnded { drag in
                    if turned == 0 && abs(drag.translation.height / scale) < 8 {
                        tap(canvasPoint(drag.startLocation, origin, scale))
                    }
                    turned = 0
                })
        }
    }

    // MARK: - Touch

    private func canvasPoint(_ point: CGPoint, _ origin: CGPoint, _ scale: Double) -> CGPoint {
        CGPoint(x: (point.x - origin.x) / scale, y: (point.y - origin.y) / scale)
    }

    private func hit(_ point: CGPoint, _ center: CGPoint) -> Bool {
        hypot(point.x - center.x, point.y - center.y) < 60
    }

    /// Dragging up on a knob raises its value, one click for every 12 points.
    private func turn(start: CGPoint, travel: Double) {
        let total = Int(-travel / 12)
        let clicks = total - turned
        guard clicks != 0 else { return }
        turned = total
        let amount = Double(clicks)

        if hit(start, Self.leftKnob) {
            let ref: DataRef = leftSetsCourse ? .course : .headingBug
            guard let value = values[ref] else { return }
            set(ref, wrapped(value.rounded() + amount))
        } else if hit(start, Self.rightKnob) {
            if rightMode == .minimums {
                // Minimums live in the app: X-Plane only has a radio altimeter value.
                minimums = max(0, (minimums == 0 ? Int((values[.altitude] ?? 0) / 10) * 10 : minimums) + clicks * 10)
            } else if rightMode == .altitude {
                guard let value = values[.selectedAltitude] else { return }
                set(.selectedAltitude, max(0, (value / 100).rounded() * 100 + amount * 100))
            } else {
                guard let value = values[.baro] else { return }
                set(.baro, ((value * 100).rounded() + amount) / 100)
            }
        }
    }

    private func tap(_ point: CGPoint) {
        if hit(point, Self.leftKnob) {
            leftSetsCourse.toggle()
        } else if hit(point, Self.rightKnob) {
            rightMode = RightKnob(rawValue: (rightMode.rawValue + 1) % 3) ?? .baro
        } else if Self.timerArea.contains(point) {
            // Start, stop, then reset.
            if let start = timerStart {
                timerElapsed = Date().timeIntervalSince(start)
                timerStart = nil
            } else if timerElapsed > 0 {
                timerElapsed = 0
            } else {
                timerStart = Date()
            }
        } else if Self.bearingArea.contains(point) {
            bearing = Bearing(rawValue: (bearing.rawValue + 1) % 4) ?? .off
        } else if Self.bearing2Area.contains(point) {
            bearing2 = Bearing(rawValue: (bearing2.rawValue + 1) % 4) ?? .off
        } else if Self.standardArea.contains(point) {
            set(.baro, 29.92)
        } else if Self.cdiArea.contains(point)
                    || CGRect(x: 468, y: 308, width: 264, height: 46).contains(point) {
            // Cycle the navigation source: NAV1, NAV2, GPS.
            guard let source = values[.source] else { return }
            set(.source, Double((Int(source) + 1) % 3))
        }
    }

    // MARK: - Drawing

    private func draw(_ context: GraphicsContext, now: Date) {
        fill(context, CGRect(origin: .zero, size: Self.size), .black)
        // Never leave old numbers on screen when the feed stops.
        guard isLive else {
            line(context, CGPoint(x: 60, y: 60), CGPoint(x: 1120, y: 648), width: 6, color: .red)
            line(context, CGPoint(x: 60, y: 648), CGPoint(x: 1120, y: 60), width: 6, color: .red)
            flag(context, "NO DATA FROM X-PLANE", at: CGPoint(x: 590, y: 354))
            return
        }
        var screen = context
        screen.clip(to: Path(CGRect(x: 0, y: 0, width: 1180, height: 708)))
        drawAttitude(screen)
        drawAnnunciators(screen, now: now)
        drawNextWaypoint(screen)
        drawAirspeed(screen)
        drawAirData(screen)
        drawAltitude(screen)
        drawVerticalSpeed(screen)
        drawDeviationBar(screen)
        drawVNAV(screen)
        drawHSI(screen)
        drawSideButtons(screen)
        drawMinimums(screen)
        drawMarkers(screen)
        drawSpeedAlerts(screen)
        drawKnobs(context)
    }

    private func drawAttitude(_ context: GraphicsContext) {
        let center = CGPoint(x: 600, y: 204)
        guard let pitch = values[.pitch], let roll = values[.roll] else {
            flag(context, "ATTITUDE", at: center)
            return
        }
        let pixelsPerDegree = 10.0

        var world = context
        world.translateBy(x: center.x, y: center.y)
        world.rotate(by: .degrees(-roll))

        var ladder = world
        ladder.translateBy(x: 0, y: pitch * pixelsPerDegree)
        fill(ladder, CGRect(x: -2000, y: -2000, width: 4000, height: 2000),
             Color(red: 0.11, green: 0.25, blue: 0.69))
        fill(ladder, CGRect(x: -2000, y: 0, width: 4000, height: 2000),
             Color(red: 0.45, green: 0.29, blue: 0.13))
        line(ladder, CGPoint(x: -2000, y: 0), CGPoint(x: 2000, y: 0), width: 2)

        var marks = ladder
        marks.clip(to: Path(CGRect(x: -150, y: -pitch * pixelsPerDegree - 112,
                                   width: 300, height: 225)))
        for tenth in -36...36 where tenth != 0 {
            let degrees = Double(tenth) * 2.5
            let y = -degrees * pixelsPerDegree
            let half: Double = tenth % 4 == 0 ? 60 : (tenth % 2 == 0 ? 34 : 17)
            line(marks, CGPoint(x: -half, y: y), CGPoint(x: half, y: y), width: 2)
            if tenth % 2 == 0 {
                let number = "\(Int(abs(degrees)))"
                text(marks, number, at: CGPoint(x: -half - 17, y: y), size: 16)
                text(marks, number, at: CGPoint(x: half + 17, y: y), size: 16)
            }
        }

        // Bank scale turns with the horizon.
        for angle in [-60.0, -45, -30, -20, -10, 0, 10, 20, 30, 45, 60] {
            var tick = world
            tick.rotate(by: .degrees(angle))
            let length: Double = angle.truncatingRemainder(dividingBy: 30) == 0 ? 20 : 11
            line(tick, CGPoint(x: 0, y: -132), CGPoint(x: 0, y: -132 - length), width: 2)
        }

        var fixed = context
        fixed.translateBy(x: center.x, y: center.y)
        triangle(fixed, CGPoint(x: 0, y: -131), CGPoint(x: -11, y: -113), CGPoint(x: 11, y: -113), .white)
        if let slip = values[.slip] {
            let offset = max(-36, min(36, slip * 4))
            fill(fixed, CGRect(x: offset - 12, y: -109, width: 24, height: 6), .white)
        }

        // Flight director bars.
        if (values[.director] ?? 0) >= 1,
           let commandPitch = values[.directorPitch], let commandRoll = values[.directorRoll] {
            var bars = fixed
            bars.translateBy(x: 0, y: -(commandPitch - pitch) * pixelsPerDegree)
            bars.rotate(by: .degrees(commandRoll - roll))
            line(bars, CGPoint(x: 0, y: 0), CGPoint(x: -92, y: 26), width: 7, color: magenta)
            line(bars, CGPoint(x: 0, y: 0), CGPoint(x: 92, y: 26), width: 7, color: magenta)
        }

        // Aircraft symbol.
        var symbol = Path()
        symbol.move(to: CGPoint(x: 0, y: 3))
        symbol.addLine(to: CGPoint(x: -95, y: 37))
        symbol.addLine(to: CGPoint(x: -61, y: 37))
        symbol.addLine(to: CGPoint(x: 0, y: 17))
        symbol.addLine(to: CGPoint(x: 61, y: 37))
        symbol.addLine(to: CGPoint(x: 95, y: 37))
        symbol.closeSubpath()
        fixed.fill(symbol, with: .color(.yellow))
        fixed.stroke(symbol, with: .color(.black), lineWidth: 1)
    }

    private var localizerTuned: Bool {
        guard let source = values[.source], source != 2,
              let khz = values[source == 1 ? .nav2Active : .nav1Active] else { return false }
        // Localizers are the odd tenths below 112 MHz.
        return khz < 11200 && (Int(khz) / 10) % 2 == 1
    }

    private func drawAnnunciators(_ context: GraphicsContext, now: Date) {
        for (x, width) in [(322.0, 100.0), (430, 340), (780, 100)] {
            fill(context, CGRect(x: x, y: 0, width: width, height: 48), .black.opacity(0.55))
        }
        let gps = Int(values[.source] ?? 2) == 2
        let radio = localizerTuned ? "LOC" : "VOR"
        func mode(_ choices: [(DataRef, String)], _ status: Int) -> String? {
            choices.first { Int(values[$0.0] ?? 0) == status }?.1
        }
        let lateral: [(DataRef, String)] = [
            (.togaStatus, "TO/GA"), (.approachMode, gps ? "GPS" : localizerTuned ? "LOC" : "VAPP"),
            (.gpsMode, "GPS"), (.navMode, gps ? "GPS" : radio), (.headingMode, "HDG"), (.rollMode, "ROL")]
        let vertical: [(DataRef, String)] = [
            (.glideslopeMode, gps ? "GP" : "GS"), (.altitudeMode, "ALT"), (.vsMode, "VS"),
            (.speedMode, "IAS"), (.togaStatus, "TO/GA"), (.pitchMode, "PIT")]

        // Status 2 is captured (green, top line); 1 is armed (white, underneath).
        if let active = mode(lateral, 2) {
            text(context, active, at: CGPoint(x: 372, y: 17), size: 21, color: green)
        }
        if let armed = mode(lateral, 1) {
            text(context, armed, at: CGPoint(x: 372, y: 37), size: 14)
        }
        var active = mode(vertical, 2)
        var label = active ?? ""
        switch active {
        case "ALT": label += " \(Int(values[.selectedAltitude] ?? 0))"
        case "VS": label += " \(Int(values[.selectedVerticalSpeed] ?? 0))"
        case "IAS": label += " \(Int(values[.selectedAirspeed] ?? 0))KT"
        default: break
        }
        if navigator.vnavCoupled { active = "VNAV"; label = "VNAV \(Int(values[.selectedVerticalSpeed] ?? 0))" }
        if active != nil {
            text(context, label, at: CGPoint(x: 830, y: 17), size: 14, color: green)
        }
        var armed: [String] = []
        // Altitude capture arms by itself with any climbing or descending mode.
        let climbing = ["VS", "IAS", "TO/GA", "PIT", "VNAV"].contains(active ?? "")
        if Int(values[.altitudeMode] ?? 0) == 1 || climbing { armed.append("ALTS") }
        if navigator.vnavArmed && !navigator.vnavCoupled { armed.append("VNAV") }
        if Int(values[.glideslopeMode] ?? 0) == 1 { armed.append(gps ? "GP" : "GS") }
        text(context, armed.joined(separator: " "), at: CGPoint(x: 830, y: 37), size: 12)

        // Disconnected: flashes yellow for five seconds.
        if let off = apDisconnected, now.timeIntervalSince(off) < 5 {
            if Int(now.timeIntervalSince(off) * 4) % 2 == 0 {
                fill(context, CGRect(x: 535, y: 10, width: 40, height: 28), .yellow)
                text(context, "AP", at: CGPoint(x: 555, y: 24), size: 21, color: .black)
            }
        } else if (values[.autopilot] ?? 0) >= 1 {
            text(context, "AP", at: CGPoint(x: 555, y: 24), size: 21, color: green)
        } else if (values[.director] ?? 0) >= 1 {
            text(context, "FD", at: CGPoint(x: 555, y: 24), size: 21, color: green)
        }
        if (values[.yawDamper] ?? 0) >= 1 {
            text(context, "YD", at: CGPoint(x: 645, y: 24), size: 21, color: green)
        }
    }

    /// Where the GPS is taking you: from, to, course and distance.
    private func drawNextWaypoint(_ context: GraphicsContext) {
        guard let guidance = navigator.guidance else { return }
        let area = CGRect(x: 16, y: 16, width: 292, height: 64)
        fill(context, area, .black.opacity(0.75))
        var from = ""
        if navigator.offPlan == nil, let active = navigator.active, active > 0,
           navigator.plan.indices.contains(active - 1) {
            from = navigator.plan[active - 1].ident + " "
        }
        text(context, "\(from)→ \(guidance.to.ident)", at: CGPoint(x: area.midX, y: 34), size: 20, color: magenta)
        text(context, "DTK \(degrees(guidance.course))  " + String(format: "%.1f NM", guidance.distance),
             at: CGPoint(x: area.midX, y: 62), size: 16)
        if navigator.offsetMiles != 0 {
            text(context, String(format: "OFFSET %@ %.0f NM", navigator.offsetMiles > 0 ? "R" : "L",
                                 abs(navigator.offsetMiles)),
                 at: CGPoint(x: area.midX, y: 94), size: 15, color: .yellow)
        }
    }

    /// The VNAV path, where a glidepath would sit when there is none.
    private func drawVNAV(_ context: GraphicsContext) {
        guard navigator.vnavOn, (values[.hasVertical] ?? 0) < 1, let path = navigator.vertical else { return }
        if let top = path.toTop, top <= 60 {
            text(context, "TOD \(Int(top))s", at: CGPoint(x: 745, y: 100), size: 14, color: magenta)
        }
        guard let deviation = path.deviation else { return }
        fill(context, CGRect(x: 760, y: 112, width: 20, height: 174), .black.opacity(0.55))
        for offset in [-60.0, -30, 30, 60] {
            circle(context, CGPoint(x: 770, y: 199 + offset), radius: 4)
        }
        line(context, CGPoint(x: 762, y: 199), CGPoint(x: 778, y: 199), width: 2)
        // Full scale is 500 feet. Above the path puts the pointer below.
        let y = 199 + max(-75, min(75, deviation * 0.15))
        line(context, CGPoint(x: 762, y: y - 9), CGPoint(x: 776, y: y), width: 4, color: magenta)
        line(context, CGPoint(x: 776, y: y), CGPoint(x: 762, y: y + 9), width: 4, color: magenta)
        text(context, "V", at: CGPoint(x: 770, y: 100), size: 14, color: magenta)
    }

    /// Practice cues only: the limits here are not the GFC 500's own.
    private func drawSpeedAlerts(_ context: GraphicsContext) {
        guard (values[.autopilot] ?? 0) >= 1, (values[.groundSpeed] ?? 0) > 40,
              let speed = values[.airspeed] else { return }
        var alert: String?
        if let stall = values[.vs1], stall > 0, speed < stall * 1.2 { alert = "MINSPD" }
        if let never = values[.vne], never > 0, speed > never - 5 { alert = "MAXSPD" }
        guard let alert else { return }
        fill(context, CGRect(x: 550, y: 54, width: 100, height: 28), .yellow)
        text(context, alert, at: CGPoint(x: 600, y: 68), size: 18, color: .black)
    }

    private func drawAirspeed(_ context: GraphicsContext) {
        let box = CGRect(x: 322, y: 56, width: 100, height: 248)
        fill(context, box, .black.opacity(0.55))
        let middle = 199.0
        guard let speed = values[.airspeed] else {
            flag(context, "IAS", at: CGPoint(x: box.midX, y: middle))
            return
        }
        let pixelsPerKnot = 3.9
        func y(_ knots: Double) -> Double { middle - (knots - speed) * pixelsPerKnot }

        var scale = context
        scale.clip(to: Path(box))

        // Color bands use the speeds of the aircraft loaded in X-Plane.
        func band(_ from: DataRef, _ to: DataRef, _ color: Color, x: Double, width: Double) {
            guard let low = values[from], let high = values[to], high > low, low > 0 else { return }
            fill(scale, CGRect(x: x, y: y(high), width: width, height: y(low) - y(high)), color)
        }
        band(.vs1, .vno, .green, x: 415, width: 7)
        band(.vno, .vne, .yellow, x: 415, width: 7)
        band(.vso, .vfe, .white, x: 412, width: 3)
        if let limit = values[.vne], limit > 0 {
            fill(scale, CGRect(x: 415, y: box.minY, width: 7, height: max(0, y(limit) - box.minY)), .red)
        }

        let first = Int((speed / 10).rounded()) * 10
        for mark in stride(from: first - 40, through: first + 40, by: 10) where mark >= 0 {
            line(scale, CGPoint(x: 402, y: y(Double(mark))), CGPoint(x: 412, y: y(Double(mark))), width: 2)
            text(scale, "\(mark)", at: CGPoint(x: 375, y: y(Double(mark))), size: 21)
        }
        for (name, knots) in [("R", vr), ("X", vx), ("Y", vy), ("G", vg)] where knots > 0 {
            let at = y(Double(knots))
            var flag = context
            flag.clip(to: Path(CGRect(x: 424, y: box.minY, width: 24, height: box.height)))
            fill(flag, CGRect(x: 424, y: at - 9, width: 20, height: 18), .black)
            text(flag, name, at: CGPoint(x: 434, y: at), size: 14, color: cyan)
        }
        // The speed the autopilot is holding.
        if Int(values[.speedMode] ?? 0) == 2, let selected = values[.selectedAirspeed] {
            fill(scale, CGRect(x: 414, y: max(box.minY, min(box.maxY, y(selected))) - 12, width: 8, height: 24), cyan)
        }
        let over = (values[.vne] ?? 0) > 0 && speed > (values[.vne] ?? 0)
        readout(context, "\(Int(speed.rounded()))", tip: CGPoint(x: 422, y: middle), width: 100,
                pointsRight: true, background: over ? .red : .black)
    }

    private func drawAirData(_ context: GraphicsContext) {
        fill(context, CGRect(x: 322, y: 308, width: 100, height: 48), .black.opacity(0.85))
        for (label, ref, y) in [("TAS", DataRef.trueAirspeed, 320.0), ("GS", .groundSpeed, 343)] {
            text(context, label, at: CGPoint(x: 342, y: y), size: 15, color: .gray)
            text(context, whole(values[ref]), at: CGPoint(x: 398, y: y), size: 17)
        }
        fill(context, CGRect(x: 322, y: 360, width: 100, height: 26), .black.opacity(0.85))
        text(context, "SAT", at: CGPoint(x: 342, y: 373), size: 15, color: .gray)
        text(context, whole(values[.airTemp]) + "°C", at: CGPoint(x: 394, y: 373), size: 17)

        guard let from = values[.windFrom], let speed = values[.windSpeed],
              let heading = values[.heading] else { return }
        fill(context, CGRect(x: 322, y: 390, width: 100, height: 58), .black.opacity(0.85))
        if speed >= 1 {
            // The arrow shows where the wind is blowing, relative to the nose.
            var arrow = context
            arrow.translateBy(x: 345, y: 414)
            arrow.rotate(by: .degrees(from + 180 - heading))
            line(arrow, CGPoint(x: 0, y: 17), CGPoint(x: 0, y: -12), width: 4)
            triangle(arrow, CGPoint(x: 0, y: -19), CGPoint(x: -8, y: -6), CGPoint(x: 8, y: -6), .white)
        }
        text(context, "\(Int(speed.rounded())) KT", at: CGPoint(x: 392, y: 405), size: 16)
        text(context, degrees(from), at: CGPoint(x: 388, y: 434), size: 15)
    }

    private func drawAltitude(_ context: GraphicsContext) {
        let box = CGRect(x: 784, y: 86, width: 94, height: 218)
        fill(context, box, .black.opacity(0.55))
        let middle = 199.0
        fill(context, CGRect(x: 784, y: 54, width: 94, height: 30), .black.opacity(0.8))
        if let selected = values[.selectedAltitude] {
            text(context, "\(Int(selected.rounded()))", at: CGPoint(x: 831, y: 69), size: 21, color: cyan)
        }
        if let baro = values[.baro] {
            fill(context, CGRect(x: 784, y: 306, width: 94, height: 30), .black.opacity(0.85))
            text(context, String(format: "%.2f IN", baro), at: CGPoint(x: 831, y: 321), size: 17, color: cyan)
        }

        // Glidepath or glideslope.
        if (values[.hasVertical] ?? 0) >= 1, let dots = values[.verticalDots] {
            fill(context, CGRect(x: 760, y: 112, width: 20, height: 174), .black.opacity(0.55))
            for offset in [-60.0, -30, 30, 60] {
                circle(context, CGPoint(x: 770, y: middle + offset), radius: 4)
            }
            line(context, CGPoint(x: 762, y: middle), CGPoint(x: 778, y: middle), width: 2)
            let y = middle + max(-2.5, min(2.5, dots)) * 30
            triangle(context, CGPoint(x: 770, y: y - 11), CGPoint(x: 778, y: y), CGPoint(x: 762, y: y), sourceColor)
            triangle(context, CGPoint(x: 770, y: y + 11), CGPoint(x: 778, y: y), CGPoint(x: 762, y: y), sourceColor)
        }

        guard let altitude = values[.altitude] else {
            flag(context, "ALT", at: CGPoint(x: box.midX, y: middle))
            return
        }
        var scale = context
        scale.clip(to: Path(box))
        let pixelsPerFoot = 0.39
        if let selected = values[.selectedAltitude] {
            // Selected altitude bug, parked at the edge when off the tape.
            let y = max(box.minY, min(box.maxY, middle - (selected - altitude) * pixelsPerFoot))
            fill(scale, CGRect(x: 784, y: y - 14, width: 8, height: 28), cyan)
        }
        let first = Int((altitude / 100).rounded()) * 100
        for mark in stride(from: first - 400, through: first + 400, by: 100) {
            let y = middle - (Double(mark) - altitude) * pixelsPerFoot
            line(scale, CGPoint(x: 784, y: y), CGPoint(x: 794, y: y), width: 2)
            text(scale, "\(mark)", at: CGPoint(x: 838, y: y), size: 19)
        }
        readout(context, "\(Int(altitude.rounded()))", tip: CGPoint(x: 784, y: middle), width: 96,
                pointsRight: false, background: .black)
    }

    private func drawVerticalSpeed(_ context: GraphicsContext) {
        fill(context, CGRect(x: 880, y: 100, width: 30, height: 198), .black.opacity(0.45))
        guard let rate = values[.verticalSpeed] else { return }
        for thousand in [-2, -1, 1, 2] {
            text(context, "\(abs(thousand))", at: CGPoint(x: 897, y: 199 - Double(thousand) * 45), size: 14)
        }
        if Int(values[.vsMode] ?? 0) == 2 || navigator.vnavCoupled, let selected = values[.selectedVerticalSpeed] {
            let bug = 199 - max(-2000, min(2000, selected)) * 0.045
            fill(context, CGRect(x: 880, y: bug - 5, width: 8, height: 10), cyan)
        }
        let y = 199 - max(-2000, min(2000, rate)) * 0.045
        triangle(context, CGPoint(x: 880, y: y), CGPoint(x: 894, y: y - 9), CGPoint(x: 894, y: y + 9), .white)
        box(context, label: "VS", value: "\(Int((rate / 50).rounded()) * 50)",
            in: CGRect(x: 812, y: 354, width: 72, height: 44), color: cyan)
    }

    // MARK: - Navigation

    private var sourceColor: Color {
        Int(values[.source] ?? 2) == 2 ? magenta : green
    }

    private var sourceName: String {
        switch Int(values[.source] ?? -1) {
        case 0: return "NAV1"
        case 1: return "NAV2"
        case 2: return "GPS"
        default: return "---"
        }
    }

    private func drawDeviationBar(_ context: GraphicsContext) {
        fill(context, CGRect(x: 468, y: 318, width: 264, height: 28), .black.opacity(0.75))
        text(context, sourceName, at: CGPoint(x: 500, y: 332), size: 16, color: sourceColor)
        let flags = [1: "TO", 2: "FROM"]
        text(context, flags[Int(values[.fromTo] ?? 0)] ?? "", at: CGPoint(x: 700, y: 332),
             size: 15, color: sourceColor)
        for x in [545.0, 572, 628, 655] {
            circle(context, CGPoint(x: x, y: 332), radius: 4)
        }
        if (values[.hasLateral] ?? 0) >= 1, let dots = values[.lateralDots] {
            let x = 600 + max(-2.5, min(2.5, dots)) * 27.5
            triangle(context, CGPoint(x: x, y: 321), CGPoint(x: x + 9, y: 343), CGPoint(x: x - 9, y: 343), sourceColor)
        }
    }

    private func drawHSI(_ context: GraphicsContext) {
        let center = CGPoint(x: 600, y: 536)
        let radius = 166.0
        let rose = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                          width: radius * 2, height: radius * 2))
        context.fill(rose, with: .color(.black.opacity(0.62)))
        context.stroke(rose, with: .color(.white), lineWidth: 2)

        if (values[.hasDistance] ?? 0) >= 1, let distance = values[.distance] {
            let time = values[.minutes].map { minutes -> String in
                let seconds = Int(max(0, min(minutes, 5999)) * 60)
                return String(format: "%02d:%02d", seconds / 60, seconds % 60)
            } ?? "--:--"
            drawStrip(context, String(format: "DIS %.1f NM   ETE ", distance) + time)
        }

        guard let heading = values[.heading] else {
            flag(context, "HDG", at: center)
            return
        }

        var card = context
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

        if let bug = values[.headingBug] {
            var marker = card
            marker.rotate(by: .degrees(bug))
            fill(marker, CGRect(x: -15, y: -radius - 3, width: 11, height: 12), cyan)
            fill(marker, CGRect(x: 4, y: -radius - 3, width: 11, height: 12), cyan)
        }

        if let course = values[.course] {
            var needle = card
            needle.rotate(by: .degrees(course))
            line(needle, CGPoint(x: 0, y: -124), CGPoint(x: 0, y: -66), width: 6, color: sourceColor)
            line(needle, CGPoint(x: 0, y: 66), CGPoint(x: 0, y: 124), width: 6, color: sourceColor)
            triangle(needle, CGPoint(x: 0, y: -146), CGPoint(x: -14, y: -118), CGPoint(x: 14, y: -118), sourceColor)
            for x in [-56.0, -28, 28, 56] {
                circle(needle, CGPoint(x: x, y: 0), radius: 4)
            }
            if (values[.hasLateral] ?? 0) >= 1, let dots = values[.lateralDots] {
                let x = max(-2.5, min(2.5, dots)) * 28
                line(needle, CGPoint(x: x, y: -60), CGPoint(x: x, y: 60), width: 6, color: sourceColor)
            }
        }

        // Bearing pointer: a thin needle to the chosen station.
        let pointers: [Bearing: (DataRef, DataRef?)] = [.nav1: (.nav1Bearing, .nav1Received),
                                                        .nav2: (.nav2Bearing, .nav2Received),
                                                        .gps: (.gpsBearing, nil)]
        if let (ref, received) = pointers[bearing], let toStation = values[ref],
           received.map({ (values[$0] ?? 0) >= 1 }) ?? true {
            var pointer = card
            pointer.rotate(by: .degrees(toStation))
            line(pointer, CGPoint(x: 0, y: -144), CGPoint(x: 0, y: -100), width: 3, color: cyan)
            line(pointer, CGPoint(x: 0, y: 100), CGPoint(x: 0, y: 144), width: 3, color: cyan)
            triangle(pointer, CGPoint(x: 0, y: -148), CGPoint(x: -9, y: -130), CGPoint(x: 9, y: -130), cyan)
        }

        // The second pointer is drawn hollow, with two lines.
        if let (ref, received) = pointers[bearing2], let toStation = values[ref],
           received.map({ (values[$0] ?? 0) >= 1 }) ?? true {
            var pointer = card
            pointer.rotate(by: .degrees(toStation))
            for x in [-4.0, 4] {
                line(pointer, CGPoint(x: x, y: -136), CGPoint(x: x, y: -100), width: 2, color: cyan)
                line(pointer, CGPoint(x: x, y: 100), CGPoint(x: x, y: 144), width: 2, color: cyan)
            }
            triangle(pointer, CGPoint(x: 0, y: -148), CGPoint(x: -10, y: -132), CGPoint(x: 10, y: -132), cyan)
        }
        if let phase = navigator.guidance?.phase {
            text(context, phase, at: CGPoint(x: 540, y: 500), size: 17, color: magenta)
        }

        // Own aircraft.
        line(context, CGPoint(x: 600, y: 514), CGPoint(x: 600, y: 560), width: 4)
        line(context, CGPoint(x: 580, y: 530), CGPoint(x: 620, y: 530), width: 4)
        line(context, CGPoint(x: 590, y: 556), CGPoint(x: 610, y: 556), width: 4)

        let headingBox = CGRect(x: 558, y: 350, width: 84, height: 30)
        fill(context, headingBox, .black)
        context.stroke(Path(headingBox), with: .color(.white), lineWidth: 1)
        text(context, degrees(heading), at: CGPoint(x: 600, y: 365), size: 22)
        box(context, label: "HDG", value: values[.headingBug].map(degrees) ?? "---",
            in: CGRect(x: 462, y: 354, width: 66, height: 44), color: cyan)
        box(context, label: "CRS", value: values[.course].map(degrees) ?? "---",
            in: CGRect(x: 722, y: 354, width: 66, height: 44), color: sourceColor)
    }

    private func drawStrip(_ context: GraphicsContext, _ string: String) {
        // Sits below the compass so it never covers the card.
        fill(context, CGRect(x: 760, y: 668, width: 270, height: 30), .black.opacity(0.9))
        text(context, string, at: CGPoint(x: 895, y: 683), size: 15, color: sourceColor)
    }

    private func drawKnobs(_ context: GraphicsContext) {
        fill(context, CGRect(x: 0, y: 708, width: 1180, height: 112), Color(white: 0.09))
        let knobs = [(Self.leftKnob, ["HDG", "CRS"], leftSetsCourse ? 1 : 0),
                     (Self.rightKnob, ["BARO", "ALT", "MIN"], rightMode.rawValue)]
        for (center, names, active) in knobs {
            for (radius, color) in [(40.0, Color(white: 0.17)), (20, Color(white: 0.07))] {
                let shape = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                   width: radius * 2, height: radius * 2))
                context.fill(shape, with: .color(color))
                context.stroke(shape, with: .color(.gray), lineWidth: 2)
            }
            for (index, name) in names.enumerated() {
                text(context, name, at: CGPoint(x: center.x + (Double(index) - Double(names.count - 1) / 2) * 48, y: 809),
                     size: 15, color: index == active ? cyan : .gray)
            }
        }
    }

    private func drawSideButtons(_ context: GraphicsContext) {
        func button(_ rect: CGRect, _ title: String, _ value: String) {
            fill(context, rect, .black.opacity(0.85))
            context.stroke(Path(rect), with: .color(.gray), lineWidth: 1)
            text(context, title, at: CGPoint(x: rect.midX, y: rect.minY + 14), size: 13, color: .gray)
            text(context, value, at: CGPoint(x: rect.midX, y: rect.maxY - 15), size: 17)
        }
        // The canvas redraws with each X-Plane update, which keeps the timer moving.
        let seconds = Int(timerStart.map { Date().timeIntervalSince($0) } ?? timerElapsed)
        button(Self.timerArea, "Timer", String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60))
        button(Self.bearingArea, "Bearing", ["Off", "NAV1", "NAV2", "GPS"][bearing.rawValue])
        button(Self.cdiArea, "CDI", sourceName)
        button(Self.bearing2Area, "Bearing 2", ["Off", "NAV1", "NAV2", "GPS"][bearing2.rawValue])
        button(Self.standardArea, "Baro", "STD")
    }

    /// Barometric minimums: cyan, then white within 100 feet, then yellow at or below.
    private func drawMinimums(_ context: GraphicsContext) {
        guard minimums > 0, let altitude = values[.altitude] else { return }
        let above = altitude - Double(minimums)
        let color: Color = above <= 0 ? .yellow : (above <= 100 ? .white : cyan)
        let y = max(86, min(304, 199 + above * 0.39))
        fill(context, CGRect(x: 776, y: y - 3, width: 16, height: 6), color)
        fill(context, CGRect(x: 920, y: 306, width: 112, height: 30), .black.opacity(0.85))
        text(context, "MIN \(minimums)", at: CGPoint(x: 976, y: 321), size: 16, color: color)
        if above <= 0 {
            text(context, "MINIMUMS", at: CGPoint(x: 600, y: 100), size: 24, color: .yellow)
        }
    }

    private func drawMarkers(_ context: GraphicsContext) {
        let markers: [(DataRef, String, Color)] = [(.outerMarker, "O", cyan), (.middleMarker, "M", .yellow),
                                                   (.innerMarker, "I", .white)]
        for (ref, letter, color) in markers where (values[ref] ?? 0) >= 1 {
            fill(context, CGRect(x: 730, y: 60, width: 36, height: 32), color)
            text(context, letter, at: CGPoint(x: 748, y: 76), size: 22, color: .black)
        }
    }

    // MARK: - Helpers

    private func wrapped(_ degrees: Double) -> Double {
        (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
    }

    private func degrees(_ value: Double) -> String {
        let whole = Int(wrapped(value).rounded()) % 360
        return String(format: "%03d°", whole == 0 ? 360 : whole)
    }

    private func whole(_ value: Double?) -> String {
        value.map { "\(Int($0.rounded()))" } ?? "---"
    }

    private func box(_ context: GraphicsContext, label: String, value: String,
                     in rect: CGRect, color: Color) {
        fill(context, rect, .black)
        context.stroke(Path(rect), with: .color(color), lineWidth: 1)
        text(context, label, at: CGPoint(x: rect.midX, y: rect.minY + 12), size: 14, color: color)
        text(context, value, at: CGPoint(x: rect.midX, y: rect.maxY - 13), size: 18, color: color)
    }

    /// The pointed window showing the current speed or altitude.
    private func readout(_ context: GraphicsContext, _ string: String, tip: CGPoint, width: Double,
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
        text(context, string, at: CGPoint(x: tip.x + step * (width + 16) / 2, y: tip.y), size: 27)
    }

    private func flag(_ context: GraphicsContext, _ string: String, at point: CGPoint) {
        let resolved = context.resolve(Text(string).font(.system(size: 26, weight: .bold))
            .foregroundColor(.white))
        let measured = resolved.measure(in: Self.size)
        fill(context, CGRect(x: point.x - measured.width / 2 - 8, y: point.y - measured.height / 2 - 4,
                             width: measured.width + 16, height: measured.height + 8), .red)
        context.draw(resolved, at: point)
    }

    private func fill(_ context: GraphicsContext, _ rect: CGRect, _ color: Color) {
        context.fill(Path(rect), with: .color(color))
    }

    private func circle(_ context: GraphicsContext, _ center: CGPoint, radius: Double) {
        context.stroke(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                              width: radius * 2, height: radius * 2)),
                       with: .color(.white), lineWidth: 2)
    }

    private func triangle(_ context: GraphicsContext, _ a: CGPoint, _ b: CGPoint, _ c: CGPoint,
                          _ color: Color) {
        var path = Path()
        path.move(to: a)
        path.addLine(to: b)
        path.addLine(to: c)
        path.closeSubpath()
        context.fill(path, with: .color(color))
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
