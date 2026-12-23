import SwiftUI

/// Airway lines and airspace outlines for the map, made by tools/build_navdata.py.
struct MapData: Sendable {
    struct Airway: Sendable {
        let high: Bool
        let from: GeoPoint
        let to: GeoPoint
        let name: String
    }

    struct Airspace: Sendable {
        let kind: String
        let name: String
        let corners: [GeoPoint]
        let south, north, west, east: Double
    }

    var airways: [Airway] = []
    var airspaces: [Airspace] = []

    static func load() -> MapData {
        func lines(_ name: String) -> [Substring] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "txt"),
                  let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
            return text.split(separator: "\n")
        }
        var data = MapData()
        for line in lines("airmap") {
            let f = line.split(separator: ",")
            guard f.count == 6, let a = Double(f[1]), let b = Double(f[2]),
                  let c = Double(f[3]), let d = Double(f[4]) else { continue }
            data.airways.append(Airway(high: f[0] == "2", from: GeoPoint(lat: a, lon: b),
                                       to: GeoPoint(lat: c, lon: d), name: String(f[5])))
        }
        for line in lines("airspaces") {
            let parts = line.split(separator: ",", maxSplits: 2)
            guard parts.count == 3 else { continue }
            let corners = parts[2].split(separator: " ").compactMap { pair -> GeoPoint? in
                let p = pair.split(separator: ":")
                guard p.count == 2, let lat = Double(p[0]), let lon = Double(p[1]) else { return nil }
                return GeoPoint(lat: lat, lon: lon)
            }
            guard let first = corners.first else { continue }
            let lats = corners.map(\.lat), lons = corners.map(\.lon)
            data.airspaces.append(Airspace(kind: String(parts[0]), name: String(parts[1]), corners: corners,
                                           south: lats.min() ?? first.lat, north: lats.max() ?? first.lat,
                                           west: lons.min() ?? first.lon, east: lons.max() ?? first.lon))
        }
        return data
    }
}

enum Orientation: String, CaseIterable {
    case north = "North Up"
    case heading = "Heading Up"
    case track = "Track Up"
}

enum AirwayShown: String, CaseIterable {
    case off = "Off", low = "Low", high = "High", all = "All"
}

/// Turns positions into points on the screen and back.
struct Projection {
    let middle: GeoPoint      // drawn at `anchor`
    let anchor: CGPoint
    let scale: Double         // points per nautical mile
    let rotation: Double      // degrees true at the top of the screen

    func screen(_ point: GeoPoint) -> CGPoint {
        var dLon = point.lon - middle.lon
        if dLon > 180 { dLon -= 360 } else if dLon < -180 { dLon += 360 }
        let east = dLon * 60 * cos(middle.lat.radians), north = (point.lat - middle.lat) * 60
        let a = rotation.radians
        return CGPoint(x: anchor.x + (east * cos(a) - north * sin(a)) * scale,
                       y: anchor.y - (north * cos(a) + east * sin(a)) * scale)
    }

    func point(_ screen: CGPoint) -> GeoPoint {
        let x = Double(screen.x - anchor.x) / scale, y = Double(anchor.y - screen.y) / scale
        let a = rotation.radians
        let east = x * cos(a) + y * sin(a), north = y * cos(a) - x * sin(a)
        return GeoPoint(lat: middle.lat + north / 60,
                        lon: middle.lon + east / 60 / max(cos(middle.lat.radians), 0.2))
    }
}

/// The moving map page.
struct MFDMap: View {
    @ObservedObject var navigator: Navigator
    @ObservedObject var computer: EngineComputer
    let values: [DataRef: Double]
    let isLive: Bool
    let data: MapData
    let openInfo: (Waypoint) -> Void

    @AppStorage("mapRange") private var range = 20.0
    @AppStorage("mapOrientation") private var orientation = Orientation.heading
    @AppStorage("mapNorthUpAbove") private var northUpAbove = 0.0   // nm; 0 is off
    @AppStorage("mapDetail") private var detail = 4
    @AppStorage("mapAirways") private var airwaysShown = AirwayShown.off
    @AppStorage("mapAirspaces") private var airspacesShown = true
    @AppStorage("mapTrackVector") private var trackVector = false
    @AppStorage("mapAltitudeArc") private var altitudeArc = true
    @AppStorage("mapFuelRing") private var fuelRing = false
    @AppStorage("mapConstraints") private var constraints = true
    @AppStorage("mapTopo") private var topo = true

    private enum Flyout { case none, menu, setup }
    @State private var flyout = Flyout.none
    /// Set while the map is panned away from the aircraft.
    @State private var panned: GeoPoint?
    @State private var dragFrom: GeoPoint?
    @State private var pinchFrom: Double?
    @State private var tapped: [Waypoint] = []
    @State private var choice = 0

    private static let ranges: [Double] = [1, 2, 5, 10, 20, 40, 80, 160, 320]
    private let magenta = Color(red: 1, green: 0.2, blue: 1)

    private var heading: Double { values[.trueHeading] ?? 0 }
    private var track: Double {
        // The dataref is magnetic; the map is drawn in true degrees.
        guard (values[.groundSpeed] ?? 0) > 5, let magnetic = values[.groundTrack] else { return heading }
        return normalized(magnetic + navigator.variation)
    }

    private var effective: Orientation {
        northUpAbove > 0 && range >= northUpAbove ? .north : orientation
    }

    private func projection(_ size: CGSize) -> Projection? {
        guard let ship = panned ?? navigator.position else { return nil }
        let rotation = effective == .north ? 0 : effective == .heading ? heading : track
        // Track and heading up put the aircraft low, to show what is ahead.
        let low = effective != .north && panned == nil
        return Projection(middle: ship,
                          anchor: CGPoint(x: size.width / 2, y: size.height * (low ? 0.7 : 0.5)),
                          scale: size.height / 2 / range, rotation: rotation)
    }

    var body: some View {
        HStack(spacing: 0) {
            GeometryReader { space in
                ZStack(alignment: .topLeading) {
                    if topo, let map = projection(space.size) {
                        BaseMap(center: map.point(CGPoint(x: space.size.width / 2, y: space.size.height / 2)),
                                pointsPerMile: map.scale, heading: map.rotation, height: space.size.height)
                    } else {
                        Color.black
                    }
                    canvas
                        .gesture(pan(space.size))
                        .simultaneousGesture(pinch)
                        .onTapGesture { tap($0, space.size) }
                    Text(effective.rawValue).font(.caption.bold()).padding(6)
                        .background(.black.opacity(0.7)).padding(8)
                    VStack(alignment: .trailing) {
                        key("Menu") { flyout = flyout == .none ? .menu : .none }.frame(width: 90)
                        if panned != nil {
                            key("Back") { panned = nil }.frame(width: 90)
                        }
                        Spacer()
                        HStack(spacing: 6) {
                            key("Out") { step(1) }.frame(width: 70)
                            key("In") { step(-1) }.frame(width: 70)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .padding(8)
                    if !tapped.isEmpty { banner }
                }
            }
            if flyout == .menu { menu }
            if flyout == .setup { setup }
        }
    }

    // MARK: - Gestures

    private func pan(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { drag in
                guard let now = projection(size) else { return }
                if dragFrom == nil {
                    // Start from what is in the middle of the screen.
                    dragFrom = now.point(CGPoint(x: size.width / 2, y: size.height / 2))
                }
                guard let from = dragFrom else { return }
                let still = Projection(middle: from, anchor: CGPoint(x: size.width / 2, y: size.height / 2),
                                       scale: now.scale, rotation: now.rotation)
                panned = still.point(CGPoint(x: size.width / 2 - drag.translation.width,
                                             y: size.height / 2 - drag.translation.height))
            }
            .onEnded { _ in dragFrom = nil }
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let start = pinchFrom ?? range
                pinchFrom = start
                let wanted = start / Double(value.magnification)
                range = Self.ranges.min { abs(log($0 / wanted)) < abs(log($1 / wanted)) } ?? range
            }
            .onEnded { _ in pinchFrom = nil }
    }

    private func tap(_ at: CGPoint, _ size: CGSize) {
        guard let map = projection(size) else { return }
        let here = map.point(at)
        let near = navigator.database.nearby(here, radius: 30 / map.scale + 1) + navigator.plan
        var found: [Waypoint] = []
        for waypoint in near {
            let p = map.screen(waypoint.point)
            if hypot(p.x - at.x, p.y - at.y) < 30 && !found.contains(where: { $0.ident == waypoint.ident }) {
                found.append(waypoint)
            }
        }
        tapped = found.sorted { here.distance(to: $0.point) < here.distance(to: $1.point) }
        choice = 0
    }

    private func step(_ direction: Int) {
        let index = Self.ranges.firstIndex(of: range) ?? 4
        range = Self.ranges[min(max(index + direction, 0), Self.ranges.count - 1)]
    }

    // MARK: - Panels

    @ViewBuilder
    private var banner: some View {
        let waypoint = tapped[choice % tapped.count]
        let ship = navigator.position
        let speed = values[.groundSpeed] ?? 0
        HStack(spacing: 14) {
            Text(waypoint.ident).font(.title2.bold().monospaced()).foregroundStyle(.cyan)
            Text(waypoint.kind).foregroundStyle(.gray)
            if let ship {
                let distance = ship.distance(to: waypoint.point)
                Text(String(format: "BRG %03.0f°", normalized(ship.bearing(to: waypoint.point) - navigator.variation)))
                Text(String(format: "DIS %.1f nm", distance))
                if speed > 30 {
                    let seconds = Int(distance / speed * 3600)
                    Text(String(format: "ETE %d:%02d", seconds / 60, seconds % 60))
                }
            }
            if tapped.count > 1 { key("Next") { choice += 1 }.frame(width: 80) }
            key("Info") {
                openInfo(waypoint)
                tapped = []
            }
            .frame(width: 80)
            key("✕") { tapped = [] }.frame(width: 50)
        }
        .monospacedDigit()
        .padding(10)
        .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 10))
        .padding(.leading, 8)
        .padding(.top, 40)
    }

    private var menu: some View {
        ScrollView {
            VStack(spacing: 6) {
                Text("Map Menu").font(.headline)
                key("TOPO", lit: topo) { topo.toggle() }
                key("TERRAIN", enabled: false) {}
                key("AIRWAYS: \(airwaysShown.rawValue)", lit: airwaysShown != .off) {
                    let all = AirwayShown.allCases
                    airwaysShown = all[(all.firstIndex(of: airwaysShown)! + 1) % all.count]
                }
                key("AIRSPACES", lit: airspacesShown) { airspacesShown.toggle() }
                key("CHARTS", enabled: false) {}
                key("TRAFFIC", enabled: false) {}
                key("RADAR", enabled: false) {}
                key("NEXRAD", enabled: false) {}
                Text("Map Detail \(detail)").font(.subheadline)
                Slider(value: Binding(get: { Double(detail) }, set: { detail = Int($0.rounded()) }),
                       in: 1...4, step: 1)
                key("Map Setup") { flyout = .setup }
            }
            .padding(8)
        }
        .frame(width: 200)
        .background(Color(white: 0.08))
    }

    private var setup: some View {
        ScrollView {
            VStack(spacing: 6) {
                Text("Map Setup").font(.headline)
                key("Orientation: \(orientation.rawValue)") {
                    let all = Orientation.allCases
                    orientation = all[(all.firstIndex(of: orientation)! + 1) % all.count]
                }
                key("North Up Above: \(northUpAbove == 0 ? "Off" : "\(Int(northUpAbove)) nm")") {
                    let choices: [Double] = [0, 20, 40, 80, 160]
                    northUpAbove = choices[((choices.firstIndex(of: northUpAbove) ?? 0) + 1) % choices.count]
                }
                key("Auto Zoom", enabled: false) {}
                key("Track Vector", lit: trackVector) { trackVector.toggle() }
                key("Fuel Range Ring", lit: fuelRing) { fuelRing.toggle() }
                key("Selected ALT Range Arc", lit: altitudeArc) { altitudeArc.toggle() }
                key("Altitude Constraints", lit: constraints) { constraints.toggle() }
                key("Restore Defaults") {
                    orientation = .heading
                    northUpAbove = 0
                    trackVector = false
                    fuelRing = false
                    altitudeArc = true
                    constraints = true
                    detail = 4
                }
                key("Back") { flyout = .menu }
            }
            .padding(8)
        }
        .frame(width: 220)
        .background(Color(white: 0.08))
    }

    private func key(_ title: String, lit: Bool = false, enabled: Bool = true,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .bottom) {
                    if lit { Capsule().fill(.green).frame(height: 4).padding(.horizontal, 14).padding(.bottom, 3) }
                }
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }

    // MARK: - Drawing

    private var canvas: some View {
        Canvas { context, size in
            guard let map = projection(size), let ship = navigator.position else { return }
            let visible = CGRect(origin: .zero, size: size).insetBy(dx: -20, dy: -20)
            let reach = range * Double(max(size.width, size.height) / size.height) * 2
            let dLat = reach / 60, dLon = dLat / max(cos(map.middle.lat.radians), 0.2)

            if airspacesShown && range <= 80 {
                for space in data.airspaces {
                    if space.south > map.middle.lat + dLat || space.north < map.middle.lat - dLat
                        || space.west > map.middle.lon + dLon || space.east < map.middle.lon - dLon { continue }
                    var path = Path()
                    path.addLines(space.corners.map(map.screen))
                    path.closeSubpath()
                    let color: Color = space.kind == "B" ? .blue : space.kind == "C" ? Color(red: 0.8, green: 0.2, blue: 0.6)
                        : space.kind == "D" ? .cyan : .yellow
                    context.stroke(path, with: .color(color.opacity(0.8)),
                                   style: StrokeStyle(lineWidth: 2, dash: space.kind == "D" ? [7, 5] : []))
                }
            }

            if airwaysShown != .off && range <= 160 {
                for airway in data.airways {
                    if airwaysShown == .low && airway.high || airwaysShown == .high && !airway.high { continue }
                    let a = map.screen(airway.from), b = map.screen(airway.to)
                    if !visible.intersects(CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
                                                  width: abs(a.x - b.x) + 1, height: abs(a.y - b.y) + 1)) { continue }
                    var path = Path()
                    path.move(to: a)
                    path.addLine(to: b)
                    let color: Color = airway.high ? .green : .gray
                    context.stroke(path, with: .color(color.opacity(0.7)), lineWidth: 1)
                    if range <= 40 {
                        context.draw(Text(airway.name).font(.caption2).foregroundColor(color),
                                     at: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2))
                    }
                }
            }

            // Airports and navaids. Map Detail and range thin them out.
            var shortest = range <= 10 ? 0 : range <= 40 ? 3000 : range <= 80 ? 5000 : 8000
            if detail == 2 { shortest = max(shortest, 5000) }
            if detail == 1 { shortest = max(shortest, 8000) }
            for waypoint in navigator.database.nearby(map.middle, radius: reach) {
                let isAirport = waypoint.type == "A"
                if isAirport && (waypoint.runway ?? 0) < shortest { continue }
                if waypoint.type == "N" && (range > 40 || detail < 4) { continue }
                if waypoint.type == "V" && (detail == 1 || range > 160) { continue }
                let at = map.screen(waypoint.point)
                if !visible.contains(at) { continue }
                let color: Color = isAirport ? .cyan : .green
                let box = CGRect(x: at.x - 5, y: at.y - 5, width: 10, height: 10)
                context.stroke(isAirport ? Path(ellipseIn: box) : Path(box), with: .color(color), lineWidth: 2)
                context.draw(Text(waypoint.ident).font(.caption2).foregroundColor(color),
                             at: CGPoint(x: at.x, y: at.y + 14))
            }

            drawPlan(context, map)

            let own = map.screen(ship)
            drawRings(context, map, own, size)

            // The aircraft.
            var plane = context
            plane.translateBy(x: own.x, y: own.y)
            plane.rotate(by: .degrees(heading - map.rotation))
            var shape = Path()
            shape.addLines([CGPoint(x: 0, y: -18), CGPoint(x: 3, y: -5), CGPoint(x: 18, y: 2),
                            CGPoint(x: 18, y: 6), CGPoint(x: 3, y: 3), CGPoint(x: 2, y: 12),
                            CGPoint(x: 8, y: 16), CGPoint(x: -8, y: 16), CGPoint(x: -2, y: 12),
                            CGPoint(x: -3, y: 3), CGPoint(x: -18, y: 6), CGPoint(x: -18, y: 2),
                            CGPoint(x: -3, y: -5)])
            shape.closeSubpath()
            plane.fill(shape, with: .color(.white))
        }
        .clipped()
        .contentShape(Rectangle())
    }

    /// Active leg magenta, legs still to fly white, legs behind gray.
    private func drawPlan(_ context: GraphicsContext, _ map: Projection) {
        let plan = navigator.plan
        let active = navigator.offPlan == nil ? navigator.active : nil
        if plan.count > 1 {
            for index in 1..<plan.count {
                var path = Path()
                path.move(to: map.screen(plan[index - 1].point))
                path.addLine(to: map.screen(plan[index].point))
                context.stroke(path, with: .color(active.map { index < $0 } == true ? .gray : .white), lineWidth: 2)
            }
        }
        if let pattern = navigator.pattern {
            var path = Path()
            path.addLines(pattern.points.map { map.screen($0) })
            context.stroke(path, with: .color(magenta), style: StrokeStyle(lineWidth: 2.5, dash: [8, 5]))
        }
        if let start = navigator.pattern.map({ $0.points[$0.index] }) ?? navigator.legStart,
           let target = navigator.pattern?.end ?? navigator.target?.point {
            var path = Path()
            path.move(to: map.screen(start))
            path.addLine(to: map.screen(target))
            context.stroke(path, with: .color(magenta), lineWidth: 4)
        }
        for (index, waypoint) in (plan + (navigator.offPlan.map { [$0] } ?? [])).enumerated() {
            let at = map.screen(waypoint.point)
            let past = active.map { index < $0 } == true
            let color: Color = waypoint == navigator.target ? magenta : past ? .gray : .white
            context.fill(Path(ellipseIn: CGRect(x: at.x - 4, y: at.y - 4, width: 8, height: 8)),
                         with: .color(color))
            var label = waypoint.ident
            if constraints, let altitude = waypoint.leg?.altitude { label += " \(Int(altitude))" }
            context.draw(Text(label).font(.caption.bold()).foregroundColor(color),
                         at: CGPoint(x: at.x, y: at.y - 14))
        }
    }

    private func drawRings(_ context: GraphicsContext, _ map: Projection, _ own: CGPoint, _ size: CGSize) {
        func circle(_ radius: Double) -> Path {
            Path(ellipseIn: CGRect(x: own.x - radius, y: own.y - radius, width: radius * 2, height: radius * 2))
        }
        // NAV range ring: the range shown is its radius.
        let ring = range / 2 * map.scale
        context.stroke(circle(ring), with: .color(.gray.opacity(0.6)), lineWidth: 1)
        let north = (-map.rotation).radians
        context.draw(Text("N").font(.headline).foregroundColor(.white),
                     at: CGPoint(x: own.x + sin(north) * ring, y: own.y - cos(north) * ring))
        context.draw(Text(String(format: "%g nm", range / 2)).font(.caption.bold()).foregroundColor(.cyan),
                     at: CGPoint(x: own.x - ring * 0.707, y: own.y - ring * 0.707))

        let speed = values[.groundSpeed] ?? 0
        let ahead = (track - map.rotation).radians
        if trackVector && speed > 30 {
            let length = speed / 60 * map.scale  // one minute ahead
            var path = Path()
            path.move(to: own)
            path.addLine(to: CGPoint(x: own.x + sin(ahead) * length, y: own.y - cos(ahead) * length))
            context.stroke(path, with: .color(.cyan), lineWidth: 2)
        }

        // Where the selected altitude will be reached.
        if altitudeArc, speed > 30, let selected = values[.selectedAltitude],
           let altitude = values[.altitude], let climb = values[.verticalSpeed],
           abs(climb) > 200, (selected - altitude) / climb > 0, abs(selected - altitude) > 100 {
            let radius = (selected - altitude) / climb * speed / 60 * map.scale
            var path = Path()
            path.addArc(center: own, radius: radius, startAngle: .radians(ahead - .pi / 2 - 0.35),
                        endAngle: .radians(ahead - .pi / 2 + 0.35), clockwise: false)
            context.stroke(path, with: .color(.cyan), lineWidth: 3)
        }

        // How far the fuel will go: the fuel computer's figure, or the tanks until one is entered.
        let tanks = values[.fuelLeft].flatMap { left in values[.fuelRight].map { (left + $0) / 2.72 } }
        if fuelRing, speed > 30, let flow = EngineComputer.gph(values), flow > 0.5,
           let gallons = computer.remaining ?? tanks {
            let miles = gallons / flow * speed
            context.stroke(circle(miles * map.scale), with: .color(.yellow), lineWidth: 2)
            let reserve = max(miles - speed * 0.75, 0)   // 45 minutes left
            context.stroke(circle(reserve * map.scale), with: .color(.green),
                           style: StrokeStyle(lineWidth: 2, dash: [6, 6]))
        }
    }
}
