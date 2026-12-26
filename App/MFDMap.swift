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
        let floor: String
        let ceiling: String
        let corners: [GeoPoint]
        let south, north, west, east: Double

        var altitudeSummary: String {
            if floor.isEmpty && ceiling.isEmpty { return "" }
            return "\(floor.isEmpty ? "SFC" : floor) – \(ceiling.isEmpty ? "UNL" : ceiling)"
        }

        /// Parses an OpenAir altitude token ("SFC", "GND", "1800 MSL", "2500 AGL", "FL180", "10000 FT", "UNL")
        /// into feet MSL using `fieldElevationFt` for AGL/SFC bounds.
        static func parseAltitudeFt(_ raw: String, fieldElevationFt: Double = 0) -> Double? {
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard !s.isEmpty else { return nil }
            if s == "SFC" || s == "GND" || s == "SURFACE" { return fieldElevationFt }
            if s == "UNL" || s == "UNLIMITED" { return 60_000 }
            if s.hasPrefix("FL") {
                let digits = s.dropFirst(2).trimmingCharacters(in: .whitespaces).prefix(while: \.isNumber)
                if let fl = Double(digits) { return fl * 100.0 }
            }
            let numStr = s.prefix(while: { $0.isNumber || $0 == "." })
            guard let val = Double(numStr) else { return nil }
            if s.contains("AGL") { return fieldElevationFt + val }
            return val
        }

        /// Numeric floor in feet MSL (falls back to standard FAA class floor if legacy 3-field airspaces.txt lacks AL/AH).
        func floorFtMSL(fieldElevationFt: Double = 0) -> Double {
            if let parsed = Self.parseAltitudeFt(floor, fieldElevationFt: fieldElevationFt) {
                return parsed
            }
            return fieldElevationFt
        }

        /// Numeric ceiling in feet MSL (falls back to standard FAA class ceiling if legacy 3-field airspaces.txt lacks AL/AH).
        func ceilingFtMSL(fieldElevationFt: Double = 0) -> Double {
            if let parsed = Self.parseAltitudeFt(ceiling, fieldElevationFt: fieldElevationFt) {
                return parsed
            }
            switch kind.uppercased() {
            case "B": return 10_000
            case "C": return fieldElevationFt + 4_000
            case "D": return fieldElevationFt + 2_500
            default:  return 18_000
            }
        }
    }

    var airways: [Airway] = []
    var airspaces: [Airspace] = []
    private var airspacesByCell: [Int: [Int]] = [:]
    private var airwaysByCell: [Int: [Int]] = [:]

    func airspaces(minLat: Double, maxLat: Double, minLon: Double, maxLon: Double) -> [Airspace] {
        guard !airspaces.isEmpty else { return [] }
        if airspacesByCell.isEmpty {
            return airspaces.filter { !($0.south > maxLat || $0.north < minLat || $0.west > maxLon || $0.east < minLon) }
        }
        let latMin = Int(floor(minLat)), latMax = Int(floor(maxLat))
        let lonMin = Int(floor(minLon)), lonMax = Int(floor(maxLon))
        guard latMin <= latMax, lonMin <= lonMax else { return [] }
        var seen = Set<Int>()
        var result: [Airspace] = []
        for lat in latMin...latMax {
            for lon in lonMin...lonMax {
                guard let indices = airspacesByCell[GeoPoint.squareKey(lat: lat, lon: lon)] else { continue }
                for idx in indices where seen.insert(idx).inserted {
                    let space = airspaces[idx]
                    if space.south > maxLat || space.north < minLat
                        || space.west > maxLon || space.east < minLon { continue }
                    result.append(space)
                }
            }
        }
        return result
    }

    func airways(minLat: Double, maxLat: Double, minLon: Double, maxLon: Double) -> [Airway] {
        guard !airways.isEmpty else { return [] }
        if airwaysByCell.isEmpty {
            return airways.filter { airway in
                let south = min(airway.from.lat, airway.to.lat)
                let north = max(airway.from.lat, airway.to.lat)
                let west = min(airway.from.lon, airway.to.lon)
                let east = max(airway.from.lon, airway.to.lon)
                return !(south > maxLat || north < minLat || west > maxLon || east < minLon)
            }
        }
        let latMin = Int(floor(minLat)), latMax = Int(floor(maxLat))
        let lonMin = Int(floor(minLon)), lonMax = Int(floor(maxLon))
        guard latMin <= latMax, lonMin <= lonMax else { return [] }
        var seen = Set<Int>()
        var result: [Airway] = []
        for lat in latMin...latMax {
            for lon in lonMin...lonMax {
                guard let indices = airwaysByCell[GeoPoint.squareKey(lat: lat, lon: lon)] else { continue }
                for idx in indices where seen.insert(idx).inserted {
                    let airway = airways[idx]
                    let south = min(airway.from.lat, airway.to.lat)
                    let north = max(airway.from.lat, airway.to.lat)
                    let west = min(airway.from.lon, airway.to.lon)
                    let east = max(airway.from.lon, airway.to.lon)
                    if south > maxLat || north < minLat || west > maxLon || east < minLon { continue }
                    result.append(airway)
                }
            }
        }
        return result
    }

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
            let idx = data.airways.count
            let airway = Airway(high: f[0] == "2", from: GeoPoint(lat: a, lon: b),
                                to: GeoPoint(lat: c, lon: d), name: String(f[5]))
            data.airways.append(airway)
            let south = min(a, c), north = max(a, c)
            let west = min(b, d), east = max(b, d)
            if east - west <= 180 {
                for lat in Int(floor(south))...Int(floor(north)) {
                    for lon in Int(floor(west))...Int(floor(east)) {
                        data.airwaysByCell[GeoPoint.squareKey(lat: lat, lon: lon), default: []].append(idx)
                    }
                }
            }
        }
        for line in lines("airspaces") {
            // Backwards-compatible with both 3-field (kind,name,pts) and 5-field (kind,name,floor,ceiling,pts).
            let parts5 = line.split(separator: ",", maxSplits: 4, omittingEmptySubsequences: false)
            let kind: String, name: String, floor: String, ceiling: String, ptsRaw: Substring
            if parts5.count == 5 && parts5[4].contains(":") {
                kind = String(parts5[0]); name = String(parts5[1])
                floor = String(parts5[2]); ceiling = String(parts5[3]); ptsRaw = parts5[4]
            } else {
                let parts3 = line.split(separator: ",", maxSplits: 2)
                guard parts3.count == 3 else { continue }
                kind = String(parts3[0]); name = String(parts3[1])
                floor = ""; ceiling = ""; ptsRaw = parts3[2]
            }
            let corners = ptsRaw.split(separator: " ").compactMap { pair -> GeoPoint? in
                let p = pair.split(separator: ":")
                guard p.count == 2, let lat = Double(p[0]), let lon = Double(p[1]) else { return nil }
                return GeoPoint(lat: lat, lon: lon)
            }
            guard let first = corners.first else { continue }
            let lats = corners.map(\.lat), lons = corners.map(\.lon)
            let south = lats.min() ?? first.lat, north = lats.max() ?? first.lat
            let west = lons.min() ?? first.lon, east = lons.max() ?? first.lon
            let idx = data.airspaces.count
            data.airspaces.append(Airspace(kind: kind, name: name, floor: floor, ceiling: ceiling, corners: corners,
                                           south: south, north: north, west: west, east: east))
            if east - west <= 180 {
                for lat in Int(Foundation.floor(south))...Int(Foundation.floor(north)) {
                    for lon in Int(Foundation.floor(west))...Int(Foundation.floor(east)) {
                        data.airspacesByCell[GeoPoint.squareKey(lat: lat, lon: lon), default: []].append(idx)
                    }
                }
            }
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

/// The moving map page (shared by G500 TXi MFD and GTN 650Xi).
struct MFDMap: View {
    @ObservedObject var navigator: Navigator
    @ObservedObject var computer: EngineComputer
    let values: [DataRef: Double]
    let isLive: Bool
    let data: MapData
    var traffic: [Int: Target] = [:]
    var book: AirportBook = AirportBook()
    var set: ((DataRef, Double) -> Void)? = nil
    var externalMenuOpen: Binding<Bool>? = nil
    var isGTN: Bool = false
    var onDirectTo: ((Waypoint) -> Void)? = nil
    let openInfo: (Waypoint) -> Void

    @AppStorage(SettingKey.mapRange) private var range = 20.0
    @AppStorage("gtnMapCornerTL") private var cornerTL = GTNMapCornerField.dis
    @AppStorage("gtnMapCornerTR") private var cornerTR = GTNMapCornerField.dtk
    @AppStorage("gtnMapCornerBL") private var cornerBL = GTNMapCornerField.ete
    @AppStorage("gtnMapCornerBR") private var cornerBR = GTNMapCornerField.eta
    @AppStorage(SettingKey.navTimeUTC) private var navTimeUTC = true
    @AppStorage("mapOrientation") private var orientation = Orientation.heading
    @AppStorage("mapNorthUpAbove") private var northUpAbove = 0.0   // nm; 0 is off
    @AppStorage("mapAutoZoom") private var autoZoom = false
    @AppStorage("mapDetail") private var detail = 4
    @AppStorage("mapAirways") private var airwaysShown = AirwayShown.off
    @AppStorage("mapAirspaces") private var airspacesShown = true
    @AppStorage("mapTraffic") private var trafficShown = true
    @AppStorage("mapObstacles") private var obstaclesShown = true
    @AppStorage("mapTrackVector") private var trackVector = false
    @AppStorage("mapAltitudeArc") private var altitudeArc = true
    @AppStorage("mapFuelRing") private var fuelRing = false
    @AppStorage("mapConstraints") private var constraints = true
    @AppStorage("mapRunwayExt") private var runwayExt = true
    @AppStorage("mapTopo") private var topo = true
    @AppStorage("mapTerrain") private var terrainShown = false
    @AppStorage("mapNexrad") private var nexradShown = false
    @AppStorage("mapMetars") private var metarsShown = true

    @ObservedObject private var terrain = TerrainStore.shared
    @ObservedObject private var weather = WeatherOverlayStore.shared
    @ObservedObject private var glide = SmartGlide.shared
    @State private var runways = RunwayDatabase.empty
    @State private var terrainOverlay: UIImage?
    @State private var lastTerrainKey = ""

    private enum Flyout { case none, menu, setup }
    @State private var flyout = Flyout.none
    @State private var panned: GeoPoint?
    @State private var dragFrom: GeoPoint?
    @State private var pinchFrom: Double?
    @State private var tapped: [Waypoint] = []
    @State private var choice = 0

    private static let ranges: [Double] = [1, 2, 5, 10, 20, 40, 80, 160, 320]
    private let magenta = Color(red: 1, green: 0.2, blue: 1)

    private var heading: Double { values[.trueHeading] ?? 0 }
    private var track: Double {
        guard (values[.groundSpeed] ?? 0) > 5, let magnetic = values[.groundTrack] else { return heading }
        return normalized(magnetic + navigator.variation)
    }

    /// Auto Zoom dynamically picks a sensible range to keep the active waypoint in view.
    private var activeRange: Double {
        guard autoZoom, panned == nil, let dist = navigator.guidance?.distance else { return range }
        let wanted = max(2.0, min(80.0, dist * 1.4))
        return Self.ranges.first { $0 >= wanted } ?? range
    }

    private var effective: Orientation {
        northUpAbove > 0 && activeRange >= northUpAbove ? .north : orientation
    }

    private func projection(_ size: CGSize) -> Projection? {
        guard let ship = panned ?? navigator.position else { return nil }
        let rotation = effective == .north ? 0 : effective == .heading ? heading : track
        let low = effective != .north && panned == nil
        return Projection(middle: ship,
                          anchor: CGPoint(x: size.width / 2, y: size.height * (low ? 0.7 : 0.5)),
                          scale: size.height / 2 / activeRange, rotation: rotation)
    }

    var body: some View {
        mapSplitView
            .onChange(of: externalMenuOpen?.wrappedValue ?? false) { _, open in
                if open && flyout == .none { flyout = .menu }
                else if !open && flyout != .none { flyout = .none }
            }
            .onChange(of: flyout) { _, newValue in
                externalMenuOpen?.wrappedValue = (newValue != .none)
            }
            .task {
                runways = await NavLibrary.runways()
            }
            .onAppear {
                updateTerrainOverlay()
                if metarsShown, let ship = panned ?? navigator.position { weather.ensureMetars(around: ship, rangeNM: activeRange) }
            }
            .modifier(TerrainRefreshModifier(
                metarsShown: metarsShown,
                terrainShown: terrainShown,
                terrainRevision: terrain.revision,
                activeRange: activeRange,
                effectiveKey: effective.rawValue,
                altBucket: Int((values[.altitude] ?? 0) / 100),
                hdgBucket: Int((values[.trueHeading] ?? 0) / 8),
                onMetarToggle: { on in
                    if on, let ship = panned ?? navigator.position { weather.ensureMetars(around: ship, rangeNM: activeRange) }
                },
                onForceTerrain: { updateTerrainOverlay(force: true) },
                onAltTick: {
                    updateTerrainOverlay()
                    if glide.isActive { glide.update(navigator: navigator, book: book, runways: runways, values: values) }
                },
                onHdgTick: { updateTerrainOverlay() }
            ))
    }

    private var mapSplitView: some View {
        HStack(spacing: 0) {
            GeometryReader { space in
                mapLayer(size: space.size)
            }
            if flyout == .menu { menu }
            if flyout == .setup { setup }
        }
    }

    private func mapLayer(size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            if topo, let map = projection(size) {
                BaseMap(center: map.point(CGPoint(x: size.width / 2, y: size.height / 2)),
                        pointsPerMile: map.scale, heading: map.rotation, height: size.height)
            } else {
                Color.black
            }
            if terrainShown, let img = terrainOverlay {
                Image(uiImage: img)
                    .interpolation(.medium)
                    .resizable()
                    .frame(width: size.width, height: size.height)
                    .allowsHitTesting(false)
            }
            canvas
                .gesture(pan(size))
                .simultaneousGesture(pinch)
                .onTapGesture { tap($0, size) }
            topLeftHud
            topRightHud
            if !tapped.isEmpty { banner }
        }
    }

    private var topLeftHud: some View {
        VStack(alignment: .leading, spacing: 4) {
            if glide.isActive {
                // Pilot's Guide §6 (p. 6-15): Top-left DIS/BRG APT user field during Smart Glide.
                VStack(alignment: .leading, spacing: 1) {
                    Text("DIS / BRG APT").font(.system(size: 9, weight: .bold)).foregroundStyle(.gray)
                    if let target = glide.activeAirport {
                        Text(String(format: "%@  %.1fnm  %03.0f°",
                                    target.airport.ident, target.distanceNM, target.bearingMag))
                            .font(.system(size: 12, weight: .bold).monospacedDigit()).foregroundStyle(magenta)
                    } else {
                        Text("NONE").font(.system(size: 12, weight: .bold)).foregroundStyle(.yellow)
                    }
                }
                .padding(.horizontal, 7).padding(.vertical, 4)
                .background(.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 5))
                .overlay { RoundedRectangle(cornerRadius: 5).stroke(Color.cyan.opacity(0.7), lineWidth: 1) }
            } else if isGTN {
                tappableGTNCorner($cornerTL, align: .leading)
            }
            Text(effective.rawValue + (autoZoom ? " · AUTO" : ""))
                .font(.caption2.bold())
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4))
            if nexradShown {
                HStack(spacing: 4) {
                    Text(weather.radarAgeText()).font(.system(size: 10, weight: .bold).monospacedDigit()).foregroundStyle(.cyan)
                    ForEach([Color.green, .yellow, .red, magenta], id: \.self) { c in
                        Rectangle().fill(c).frame(width: 8, height: 8)
                    }
                }
                .padding(.horizontal, 6).padding(.vertical, 4)
                .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 4))
            }
            if let weatherErr = (nexradShown ? weather.radarError : nil) ?? (metarsShown ? weather.metarError : nil) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10)).foregroundStyle(.yellow)
                    Text(weatherErr)
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(.yellow)
                        .lineLimit(1)
                    Button("Retry") {
                        if let center = panned ?? navigator.position {
                            weather.retryWeather(around: center, rangeNM: activeRange)
                        }
                    }
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.yellow, in: RoundedRectangle(cornerRadius: 4))
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 6).padding(.vertical, 4)
                .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 4))
                .overlay { RoundedRectangle(cornerRadius: 4).stroke(Color.yellow.opacity(0.6), lineWidth: 1) }
            }
            if glide.isActive {
                smartGlideBanner
            }
            Spacer()
            if isGTN && !glide.isActive {
                tappableGTNCorner($cornerBL, align: .leading)
            }
        }
        .padding(6)
    }

    private var smartGlideBanner: some View {
        let isAlert = glide.alertBanner != nil
        let fg: Color = isAlert ? .white : .black
        return VStack(alignment: .leading, spacing: 2) {
            Text(glide.alertBanner ?? "SMART GLIDE · Vg \(glide.vgKtInt) KT")
                .font(.system(size: 11, weight: .heavy))
                .foregroundStyle(fg)
            if let target = glide.activeAirport {
                Text("GLIDE: \(target.airport.ident)  \(String(format: "%.1fnm", target.distanceNM))  \(String(format: "%+.0fft", target.marginFt))")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(fg)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(isAlert ? Color.red : Color.yellow, in: RoundedRectangle(cornerRadius: 6))
    }

    private var topRightHud: some View {
        VStack(alignment: .trailing, spacing: 4) {
            if glide.isActive {
                // Pilot's Guide §6 (p. 6-15): Top-right AGL field during Smart Glide.
                VStack(alignment: .trailing, spacing: 1) {
                    Text("AGL").font(.system(size: 9, weight: .bold)).foregroundStyle(.gray)
                    Text(String(format: "%.0f FT", glide.ownshipAGL))
                        .font(.system(size: 12, weight: .bold).monospacedDigit()).foregroundStyle(.cyan)
                }
                .padding(.horizontal, 7).padding(.vertical, 4)
                .background(.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 5))
                .overlay { RoundedRectangle(cornerRadius: 5).stroke(Color.cyan.opacity(0.7), lineWidth: 1) }
            } else if isGTN {
                tappableGTNCorner($cornerTR, align: .trailing)
            }
            if !isGTN {
                key("Menu") { flyout = flyout == .none ? .menu : .none }.frame(width: 82)
                    .padding(.top, 22)
            }
            if panned != nil {
                key("Back") { panned = nil }.frame(width: 72)
            }
            Spacer()
            if isGTN && !glide.isActive {
                tappableGTNCorner($cornerBR, align: .trailing)
            }
            HStack(spacing: 6) {
                key("Out") { autoZoom = false; step(1) }.frame(width: isGTN ? 54 : 70)
                key("In") { autoZoom = false; step(-1) }.frame(width: isGTN ? 54 : 70)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        .padding(6)
    }

    private func tappableGTNCorner(_ binding: Binding<GTNMapCornerField>, align: HorizontalAlignment) -> some View {
        let field = binding.wrappedValue
        return Button {
            let all = GTNMapCornerField.allCases
            let idx = all.firstIndex(of: field) ?? 0
            binding.wrappedValue = all[(idx + 1) % all.count]
            CockpitHaptics.softkeyTap()
        } label: {
            if field == .off {
                Text("···")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.gray)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
            } else {
                VStack(alignment: align, spacing: 0) {
                    Text(field.rawValue).font(.system(size: 9, weight: .bold)).foregroundStyle(.gray)
                    Text(gtnCornerValue(for: field))
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(field == .gs || field == .trk ? .white : magenta)
                        .lineLimit(1)
                }
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 5))
                .overlay { RoundedRectangle(cornerRadius: 5).stroke(Color(white: 0.35), lineWidth: 1) }
            }
        }
        .buttonStyle(.plain)
    }

    private func gtnCornerValue(for field: GTNMapCornerField) -> String {
        let g = navigator.guidance
        let gs = values[.groundSpeed]
        switch field {
        case .dis: return g.map { String(format: "%.1f nm", $0.distance) } ?? "---"
        case .dtk: return g.map { String(format: "%03.0f°", $0.course == 0 ? 360 : $0.course) } ?? "---°"
        case .ete: return Navigator.formatETE(navigator.activeETESeconds(gsKt: gs))
        case .eta: return Navigator.formatETA(navigator.activeETESeconds(gsKt: gs), useUTC: navTimeUTC)
        case .gs: return gs.map { String(format: "%.0f kt", $0) } ?? "---"
        case .trk:
            guard let gs, gs > 5, let t = values[.groundTrack] else { return "---°" }
            let n = normalized(t)
            return String(format: "%03.0f°", n == 0 ? 360 : n)
        case .disDest: return navigator.remainingDistanceNM.map { String(format: "%.1f nm", $0) } ?? "---"
        case .eteDest: return Navigator.formatETE(navigator.destETESeconds(gsKt: gs))
        case .etaDest: return Navigator.formatETA(navigator.destETESeconds(gsKt: gs), useUTC: navTimeUTC)
        case .brg: return g.map { String(format: "%03.0f°", $0.bearing == 0 ? 360 : $0.bearing) } ?? "---°"
        case .vsr: return navigator.vertical.map { String(format: "%.0f", $0.required) } ?? "---"
        case .fod:
            let rem = computer.remaining ?? values[.fuelLeft].flatMap { l in values[.fuelRight].map { EngineComputer.tankGallons(l + $0) } }
            guard let rem, let flow = EngineComputer.gph(values), flow > 0.5,
                  let sec = navigator.destETESeconds(gsKt: gs) else { return "---" }
            return String(format: "%.1f g", rem - flow * (sec / 3600.0))
        case .off: return ""
        }
    }

    private func updateTerrainOverlay(force: Bool = false) {
        guard terrainShown, let ship = panned ?? navigator.position else {
            if !terrainShown { terrainOverlay = nil }
            return
        }
        terrain.ensureRegion(around: ship, radiusNM: max(25, activeRange * 1.1))
        let altFt = values[.elevation].map { $0 * 3.28084 } ?? (values[.altitude] ?? 0)
        let rot = effective == .north ? 0 : effective == .heading ? heading : track
        let anchorY = (effective != .north && panned == nil) ? 0.7 : 0.5
        let key = "\(Int(ship.lat * 100))_\(Int(ship.lon * 100))_\(Int(altFt / 100))_\(Int(rot / 8))_\(Int(activeRange))_\(terrain.revision)"
        guard force || key != lastTerrainKey else { return }
        lastTerrainKey = key
        let rng = activeRange
        Task.detached(priority: .utility) {
            let res = TerrainStore.shared.renderTAWSRaster(
                center: ship, aircraftAltFt: altFt, rangeNM: rng,
                rotationDegTrue: rot, anchorYFraction: anchorY,
                pixelSize: 140, overlayMode: true
            )
            await MainActor.run { self.terrainOverlay = res.image }
        }
    }

    // MARK: - Gestures

    private func pan(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { drag in
                guard let now = projection(size) else { return }
                if dragFrom == nil {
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
                autoZoom = false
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
        if found.isEmpty {
            // Pilot's Guide §3 (p. 3-129): Tapping open map creates a MAPWPT for Direct-To or User WPT creation.
            found = [Waypoint(ident: "MAPWPT", type: "U", lat: here.lat, lon: here.lon, region: "")]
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
        HStack(spacing: 6) {
            Text(waypoint.ident).font(.headline.bold().monospaced()).foregroundStyle(.cyan)
            if let ship {
                let distance = ship.distance(to: waypoint.point)
                Text(String(format: "%03.0f° %.1fnm", normalized(ship.bearing(to: waypoint.point) - navigator.variation), distance))
                    .font(.subheadline)
            }
            if tapped.count > 1 { key("Next") { choice += 1 }.frame(width: 54) }
            if glide.isActive && waypoint.type == "A" {
                key("Glide To") {
                    glide.selectAirportOnMap(waypoint, navigator: navigator, book: book,
                                             runways: runways, values: values, set: { set?($0, $1) })
                    tapped = []
                }
                .frame(width: 82)
            } else if waypoint.ident == "MAPWPT" {
                if let onDirectTo {
                    key("D→") {
                        onDirectTo(waypoint)
                        tapped = []
                    }
                    .frame(width: 48)
                }
                key("Save WPT") {
                    navigator.addUserWaypoint(name: nil, point: waypoint.point)
                    tapped = []
                }
                .frame(width: 84)
            } else {
                if let onDirectTo {
                    key("D→") {
                        onDirectTo(waypoint)
                        tapped = []
                    }
                    .frame(width: 46)
                }
                key("Info") {
                    openInfo(waypoint)
                    tapped = []
                }
                .frame(width: 56)
            }
            key("✕") { tapped = [] }.frame(width: 36)
        }
        .lineLimit(1).minimumScaleFactor(0.65)
        .monospacedDigit()
        .padding(8)
        .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 10))
        .padding(.leading, 8)
        .padding(.top, 38)
    }

    private var menu: some View {
        ScrollView {
            VStack(spacing: 6) {
                Text("Map Menu").font(.headline)
                key("TOPO", lit: topo) { topo.toggle() }
                key("TRAFFIC", lit: trafficShown) { trafficShown.toggle() }
                key("OBSTACLES", lit: obstaclesShown) { obstaclesShown.toggle() }
                key("AIRWAYS: \(airwaysShown.rawValue)", lit: airwaysShown != .off) {
                    let all = AirwayShown.allCases
                    airwaysShown = all[(all.firstIndex(of: airwaysShown)! + 1) % all.count]
                }
                key("AIRSPACES", lit: airspacesShown) { airspacesShown.toggle() }
                // Pilot's Guide §3 (p. 3-4): Terrain and NEXRAD overlays are mutually exclusive.
                key("TERRAIN", lit: terrainShown) {
                    terrainShown.toggle()
                    if terrainShown { nexradShown = false }
                }
                key("NEXRAD", lit: nexradShown) {
                    nexradShown.toggle()
                    if nexradShown { terrainShown = false }
                }
                key("METAR DOTS", lit: metarsShown) { metarsShown.toggle() }
                key("SMART GLIDE", lit: glide.isActive) {
                    glide.toggle(navigator: navigator, book: book, runways: runways,
                                 values: values, set: { set?($0, $1) })
                }
                Text("Map Detail \(detail)").font(.subheadline)
                Slider(value: Binding(get: { Double(detail) }, set: { detail = Int($0.rounded()) }),
                       in: 1...4, step: 1)
                key("Map Setup") { flyout = .setup }
            }
            .padding(8)
        }
        .frame(width: isGTN ? 175 : 200)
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
                key("Auto Zoom", lit: autoZoom) { autoZoom.toggle() }
                key("Track Vector", lit: trackVector) { trackVector.toggle() }
                key("Fuel Range Ring", lit: fuelRing) { fuelRing.toggle() }
                key("Selected ALT Arc", lit: altitudeArc) { altitudeArc.toggle() }
                key("Altitude Constraints", lit: constraints) { constraints.toggle() }
                key("Runway Centerline", lit: runwayExt) { runwayExt.toggle() }
                key("Restore Defaults") {
                    orientation = .heading
                    northUpAbove = 0
                    autoZoom = false
                    trackVector = false
                    fuelRing = false
                    altitudeArc = true
                    constraints = true
                    runwayExt = true
                    trafficShown = true
                    topo = true
                    airwaysShown = .off
                    airspacesShown = true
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
            let curRange = activeRange
            let visible = CGRect(origin: .zero, size: size).insetBy(dx: -20, dy: -20)
            let reach = curRange * Double(max(size.width, size.height) / size.height) * 2
            let dLat = reach / 60, dLon = dLat / max(cos(map.middle.lat.radians), 0.2)

            // Live CONUS NEXRAD precipitation radar overlay
            if nexradShown {
                let _ = weather.radarRevision
                for tile in weather.activeRadarTiles(around: map.middle, rangeNM: curRange) {
                    let nw = map.screen(tile.nw)
                    let ne = map.screen(GeoPoint(lat: tile.nw.lat, lon: tile.se.lon))
                    let sw = map.screen(GeoPoint(lat: tile.se.lat, lon: tile.nw.lon))
                    let tileW = hypot(ne.x - nw.x, ne.y - nw.y)
                    let tileH = hypot(sw.x - nw.x, sw.y - nw.y)
                    if tileW > 4 && tileH > 4 {
                        let angle = atan2(ne.y - nw.y, ne.x - nw.x)
                        var rc = context
                        rc.translateBy(x: nw.x, y: nw.y)
                        rc.rotate(by: .radians(angle))
                        rc.opacity = 0.68
                        rc.draw(Image(uiImage: tile.image), in: CGRect(x: 0, y: 0, width: tileW, height: tileH))
                    }
                }
            }

            // Live AviationWeather.gov METAR flight-category dots (VFR/MVFR/IFR/LIFR)
            if metarsShown && curRange <= 160 {
                for st in weather.metars {
                    let pt = map.screen(st.point)
                    guard visible.contains(pt) else { continue }
                    let r: Double = 5.5
                    let dot = Path(ellipseIn: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
                    context.fill(dot, with: .color(st.color))
                    context.stroke(dot, with: .color(.black), lineWidth: 1.5)
                }
            }

            // Authentic Garmin Smart Glide map overlay (Pilot's Guide §6 p. 6-15, §1 p. 1-19):
            // Dark beyond-reach shading OUTSIDE the glide ring, bright CYAN glide range ring,
            // and black-backed Arrival AGL callout box next to the active glide airport!
            if glide.isActive && glide.ringPoints.count >= 3 {
                var ring = Path()
                ring.addLines(glide.ringPoints.map(map.screen))
                ring.closeSubpath()

                var beyondReach = Path()
                beyondReach.addRect(CGRect(origin: .zero, size: size))
                beyondReach.addPath(ring)
                context.fill(beyondReach, with: .color(Color.black.opacity(0.45)), style: FillStyle(eoFill: true))

                context.stroke(ring, with: .color(Color.cyan), style: StrokeStyle(lineWidth: 2.4, dash: [8, 4]))

                if let target = glide.activeAirport {
                    let bp = map.screen(target.airport.point)
                    let ringColor: Color = target.meetsMinAGL ? .cyan : target.isReachable ? .yellow : .red
                    let hl = Path(ellipseIn: CGRect(x: bp.x - 14, y: bp.y - 14, width: 28, height: 28))
                    context.stroke(hl, with: .color(ringColor), lineWidth: 3)

                    // Arrival AGL callout box next to target airport
                    let aglLabel = String(format: "%+.0f FT AGL", target.marginFt)
                    let boxRect = CGRect(x: bp.x + 16, y: bp.y - 11, width: 82, height: 20)
                    context.fill(Path(roundedRect: boxRect, cornerRadius: 4), with: .color(.black.opacity(0.88)))
                    context.stroke(Path(roundedRect: boxRect, cornerRadius: 4), with: .color(ringColor), lineWidth: 1)
                    context.draw(Text(aglLabel).font(.system(size: 10, weight: .bold).monospacedDigit()).foregroundStyle(ringColor),
                                 at: CGPoint(x: boxRect.midX, y: boxRect.midY))
                }
            }

            let minLat = map.middle.lat - dLat, maxLat = map.middle.lat + dLat
            let minLon = map.middle.lon - dLon, maxLon = map.middle.lon + dLon

            if airspacesShown && curRange <= 80 {
                for space in data.airspaces(minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon) {
                    if space.south > maxLat || space.north < minLat
                        || space.west > maxLon || space.east < minLon { continue }
                    var path = Path()
                    path.addLines(space.corners.map(map.screen))
                    path.closeSubpath()
                    let color: Color = space.kind == "B" ? .blue : space.kind == "C" ? Color(red: 0.8, green: 0.2, blue: 0.6)
                        : space.kind == "D" ? .cyan : .yellow
                    context.stroke(path, with: .color(color.opacity(0.8)),
                                   style: StrokeStyle(lineWidth: 2, dash: space.kind == "D" ? [7, 5] : []))
                    if curRange <= 40 && !space.altitudeSummary.isEmpty {
                        let mid = map.screen(GeoPoint(lat: (space.north + space.south) / 2,
                                                      lon: (space.east + space.west) / 2))
                        if visible.contains(mid) {
                            context.draw(Text(space.altitudeSummary).font(.system(size: 10)).foregroundStyle(color),
                                         at: mid)
                        }
                    }
                }
            }

            if airwaysShown != .off && curRange <= 160 {
                for airway in data.airways(minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon) {
                    if airwaysShown == .low && airway.high || airwaysShown == .high && !airway.high { continue }
                    if max(airway.from.lat, airway.to.lat) < minLat || min(airway.from.lat, airway.to.lat) > maxLat
                        || max(airway.from.lon, airway.to.lon) < minLon || min(airway.from.lon, airway.to.lon) > maxLon { continue }
                    let a = map.screen(airway.from), b = map.screen(airway.to)
                    if !visible.intersects(CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
                                                  width: abs(a.x - b.x) + 1, height: abs(a.y - b.y) + 1)) { continue }
                    var path = Path()
                    path.move(to: a)
                    path.addLine(to: b)
                    let color: Color = airway.high ? .green : .gray
                    context.stroke(path, with: .color(color.opacity(0.7)), lineWidth: 1)
                    if curRange <= 40 {
                        context.draw(Text(airway.name).font(.caption2).foregroundStyle(color),
                                     at: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2))
                    }
                }
            }

            // Airports and navaids.
            var shortest = curRange <= 10 ? 0 : curRange <= 40 ? 3000 : curRange <= 80 ? 5000 : 8000
            if detail == 2 { shortest = max(shortest, 5000) }
            if detail == 1 { shortest = max(shortest, 8000) }
            for waypoint in navigator.database.nearby(map.middle, radius: reach) {
                let isAirport = waypoint.type == "A"
                if isAirport && (waypoint.runway ?? 0) < shortest { continue }
                if waypoint.type == "N" && (curRange > 40 || detail < 4) { continue }
                if waypoint.type == "V" && (detail == 1 || curRange > 160) { continue }
                let at = map.screen(waypoint.point)
                if !visible.contains(at) { continue }
                let color: Color = isAirport ? .cyan : .green
                let box = CGRect(x: at.x - 5, y: at.y - 5, width: 10, height: 10)
                context.stroke(isAirport ? Path(ellipseIn: box) : Path(box), with: .color(color), lineWidth: 2)
                context.draw(Text(waypoint.ident).font(.caption2).foregroundStyle(color),
                             at: CGPoint(x: at.x, y: at.y + 14))
            }

            drawPlan(context, map)

            // FAA Obstacles overlay on Moving Map (amber within 1000 ft, red within 100 ft / above).
            if obstaclesShown && curRange <= 20 {
                let altFt = values[.elevation].map { $0 * 3.28084 } ?? (values[.altitude] ?? 0)
                for obs in ObstacleDatabase.Store.shared.database.nearby(map.middle, radiusNM: min(curRange, 20), minAGL: 300).prefix(35) {
                    let op = map.screen(obs.point)
                    guard visible.contains(op) else { continue }
                    let relFt = obs.mslFt - altFt
                    let col: Color = relFt >= -100 ? .red : relFt >= -1000 ? .yellow : .gray
                    var tri = Path()
                    tri.move(to: CGPoint(x: op.x, y: op.y - 5))
                    tri.addLine(to: CGPoint(x: op.x + 4, y: op.y + 4))
                    tri.addLine(to: CGPoint(x: op.x - 4, y: op.y + 4))
                    tri.closeSubpath()
                    context.stroke(tri, with: .color(col), lineWidth: 1.4)
                }
            }

            // Traffic Overlay on Moving Map!
            if trafficShown && curRange <= 40 {
                drawTraffic(context, map, ship: ship, visible: visible)
            }

            let own = map.screen(ship)
            drawRings(context, map, own, size, curRange: curRange)

            // Own aircraft.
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

    private func drawTraffic(_ context: GraphicsContext, _ map: Projection, ship: GeoPoint, visible: CGRect) {
        let ownAlt = values[.altitude] ?? 0
        for target in traffic.values {
            let miles = ship.distance(to: target.point)
            guard miles < 25 else { continue }
            let at = map.screen(target.point)
            guard visible.contains(at) else { continue }
            let feet = target.elevation * 3.28084 - ownAlt
            let close = miles < 1.5 && abs(feet) < 800
            let color: Color = close ? .yellow : .cyan
            var shape = Path()
            if close {
                shape.addEllipse(in: CGRect(x: at.x - 6, y: at.y - 6, width: 12, height: 12))
            } else {
                shape.addLines([CGPoint(x: at.x, y: at.y - 6), CGPoint(x: at.x + 6, y: at.y),
                                CGPoint(x: at.x, y: at.y + 6), CGPoint(x: at.x - 6, y: at.y)])
                shape.closeSubpath()
            }
            if miles < 6 && abs(feet) < 1200 { context.fill(shape, with: .color(color)) }
            context.stroke(shape, with: .color(color), lineWidth: 1.5)
            let arrow = target.verticalSpeed >= 500 ? "↑" : target.verticalSpeed <= -500 ? "↓" : ""
            context.draw(Text(String(format: "%+03.0f%@", feet / 100, arrow))
                .font(.system(size: 10, weight: .bold)).foregroundStyle(color),
                         at: CGPoint(x: at.x, y: at.y + (feet < 0 ? 13 : -13)))
        }
    }

    /// Active leg magenta, legs still to fly white, legs behind gray, plus TOD/BOD & extended centerline.
    private func drawPlan(_ context: GraphicsContext, _ map: Projection) {
        let plan = navigator.plan
        let active = navigator.offPlan == nil ? navigator.active : nil

        // Extended runway centerline (5 NM dashed white line) for loaded approach runway!
        if runwayExt, let mapIdx = plan.firstIndex(where: { $0.leg?.role == .map }),
           mapIdx > 0, let course = plan[mapIdx].leg?.course {
            let rwyPt = plan[mapIdx].point
            let extPt = rwyPt.moved(5.0, course: normalized(course + navigator.variation + 180))
            var extPath = Path()
            extPath.move(to: map.screen(rwyPt))
            extPath.addLine(to: map.screen(extPt))
            context.stroke(extPath, with: .color(.white.opacity(0.65)),
                           style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
        }

        if plan.count > 1 {
            for index in 1..<plan.count {
                var path = Path()
                path.move(to: map.screen(plan[index - 1].point))
                path.addLine(to: map.screen(plan[index].point))
                let missed = plan[index].leg?.missed == true
                let color: Color = missed ? .cyan.opacity(0.75) : (active.map { index < $0 } == true ? .gray : .white)
                context.stroke(path, with: .color(color),
                               style: StrokeStyle(lineWidth: 2, dash: missed ? [5, 5] : []))
            }
        }
        if let pattern = navigator.pattern {
            var path = Path()
            path.addLines(pattern.points.map { map.screen($0) })
            context.stroke(path, with: .color(magenta), style: StrokeStyle(lineWidth: 2.5, dash: [8, 5]))
        }
        if let start = navigator.pattern.map({ $0.points[$0.index] }) ?? navigator.legStart,
           let target = navigator.pattern?.end ?? navigator.target?.point {
            let parallelActive = navigator.offsetMiles != 0 && navigator.pattern == nil
                && navigator.offPlan == nil && navigator.obsCourse == nil
                && navigator.target?.leg?.kind != .approach
            if parallelActive {
                // Pilot's Guide §3 (p. 3-101): Draw original course in gray and offset Parallel Track in magenta!
                var origPath = Path()
                origPath.move(to: map.screen(start))
                origPath.addLine(to: map.screen(target))
                context.stroke(origPath, with: .color(.gray.opacity(0.8)), style: StrokeStyle(lineWidth: 2, dash: [5, 5]))

                let courseTrue = start.bearing(to: target)
                let sideBearing = normalized(courseTrue + (navigator.offsetMiles >= 0 ? 90 : -90))
                let dist = abs(navigator.offsetMiles)
                let offStart = start.moved(dist, course: sideBearing)
                let offEnd = target.moved(dist, course: sideBearing)
                var offPath = Path()
                offPath.move(to: map.screen(offStart))
                offPath.addLine(to: map.screen(offEnd))
                context.stroke(offPath, with: .color(magenta), lineWidth: 4)
            } else {
                var path = Path()
                path.move(to: map.screen(start))
                path.addLine(to: map.screen(target))
                context.stroke(path, with: .color(magenta), lineWidth: 4)
            }
        }
        for (index, waypoint) in (plan + (navigator.offPlan.map { [$0] } ?? [])).enumerated() {
            let at = map.screen(waypoint.point)
            let past = active.map { index < $0 } == true
            let color: Color = waypoint == navigator.target ? magenta : past ? .gray : .white
            context.fill(Path(ellipseIn: CGRect(x: at.x - 4, y: at.y - 4, width: 8, height: 8)),
                         with: .color(color))
            var label = waypoint.ident
            if constraints, let c = navigator.shownConstraint(waypoint) { label += " \(Int(c.altitude))" }
            context.draw(Text(label).font(.caption.bold()).foregroundStyle(color),
                         at: CGPoint(x: at.x, y: at.y - 14))
        }

        // Authentic Garmin VNAV TOD & BOD markers on the flight plan line!
        if navigator.vnavOn, let vpath = navigator.vertical {
            if let tod = vpath.todPoint {
                let p = map.screen(tod)
                context.fill(Path(ellipseIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)),
                             with: .color(.white))
                context.stroke(Path(ellipseIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)),
                               with: .color(magenta), lineWidth: 2)
                context.draw(Text("TOD").font(.caption2.bold()).foregroundStyle(.white),
                             at: CGPoint(x: p.x + 22, y: p.y))
            }
            if let bod = vpath.bodPoint {
                let p = map.screen(bod)
                context.stroke(Path(ellipseIn: CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14)),
                               with: .color(magenta), lineWidth: 2)
            }
        }
    }

    private func drawRings(_ context: GraphicsContext, _ map: Projection, _ own: CGPoint, _ size: CGSize, curRange: Double) {
        func circle(_ radius: Double) -> Path {
            Path(ellipseIn: CGRect(x: own.x - radius, y: own.y - radius, width: radius * 2, height: radius * 2))
        }
        let ring = curRange / 2 * map.scale
        context.stroke(circle(ring), with: .color(.gray.opacity(0.6)), lineWidth: 1)
        let north = (-map.rotation).radians
        context.draw(Text("N").font(.headline).foregroundStyle(.white),
                     at: CGPoint(x: own.x + sin(north) * ring, y: own.y - cos(north) * ring))
        context.draw(Text(String(format: "%g nm", curRange / 2)).font(.caption.bold()).foregroundStyle(.cyan),
                     at: CGPoint(x: own.x - ring * 0.707, y: own.y - ring * 0.707))

        let speed = values[.groundSpeed] ?? 0
        let ahead = (track - map.rotation).radians
        if trackVector && speed > 30 {
            let length = speed / 60 * map.scale
            var path = Path()
            path.move(to: own)
            path.addLine(to: CGPoint(x: own.x + sin(ahead) * length, y: own.y - cos(ahead) * length))
            context.stroke(path, with: .color(.cyan), lineWidth: 2)
        }

        if altitudeArc, speed > 30, let selected = values[.selectedAltitude],
           let altitude = values[.altitude], let climb = values[.verticalSpeed],
           abs(climb) > 200, (selected - altitude) / climb > 0, abs(selected - altitude) > 100 {
            let radius = (selected - altitude) / climb * speed / 60 * map.scale
            var path = Path()
            path.addArc(center: own, radius: radius, startAngle: .radians(ahead - .pi / 2 - 0.35),
                        endAngle: .radians(ahead - .pi / 2 + 0.35), clockwise: false)
            context.stroke(path, with: .color(.cyan), lineWidth: 3)
        }

        let tanks = values[.fuelLeft].flatMap { left in values[.fuelRight].map { EngineComputer.tankGallons(left + $0) } }
        if fuelRing, speed > 30, let flow = EngineComputer.gph(values), flow > 0.5,
           let gallons = computer.remaining ?? tanks {
            let miles = gallons / flow * speed
            context.stroke(circle(miles * map.scale), with: .color(.yellow), lineWidth: 2)
            let reserve = max(miles - speed * 0.75, 0)
            context.stroke(circle(reserve * map.scale), with: .color(.green),
                           style: StrokeStyle(lineWidth: 2, dash: [6, 6]))
        }
    }
}

private struct TerrainRefreshModifier: ViewModifier {
    let metarsShown: Bool
    let terrainShown: Bool
    let terrainRevision: Int
    let activeRange: Double
    let effectiveKey: String
    let altBucket: Int
    let hdgBucket: Int
    let onMetarToggle: (Bool) -> Void
    let onForceTerrain: () -> Void
    let onAltTick: () -> Void
    let onHdgTick: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: metarsShown) { _, on in onMetarToggle(on) }
            .onChange(of: terrainShown) { _, _ in onForceTerrain() }
            .onChange(of: terrainRevision) { _, _ in onForceTerrain() }
            .onChange(of: activeRange) { _, _ in onForceTerrain() }
            .onChange(of: effectiveKey) { _, _ in onForceTerrain() }
            .onChange(of: altBucket) { _, _ in onAltTick() }
            .onChange(of: hdgBucket) { _, _ in onHdgTick() }
    }
}
