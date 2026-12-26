import Foundation

struct HoldSpec: Codable, Equatable {
    var course: Double      // inbound, magnetic
    var right = true
    /// Leg length: minutes, or miles when set.
    var minutes = 1.0
    var miles: Double?
}

/// The airways through one waypoint, read from the airway file.
struct Airways: Sendable {
    struct Fix: Hashable, Sendable {
        let ident: String
        let region: String
    }

    /// Airway name, then each fix and where it leads.
    let links: [String: [Fix: [Fix]]]

    static func through(_ waypoint: Waypoint) -> Airways {
        guard let url = Bundle.main.url(forResource: "airways", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return Airways(links: [:]) }
        let start = Fix(ident: waypoint.ident, region: waypoint.region)
        let marker = ",\(start.ident),\(start.region),"
        var lines: [Substring] = []
        var names = Set<Substring>()
        for line in text.split(separator: "\n") {
            lines.append(line)
            if (line + ",").contains(marker), let name = line.split(separator: ",").first { names.insert(name) }
        }
        var links: [String: [Fix: [Fix]]] = [:]
        for line in lines {
            let f = line.split(separator: ",")
            guard f.count == 7, names.contains(f[0]) else { continue }
            let a = Fix(ident: String(f[1]), region: String(f[2]))
            let b = Fix(ident: String(f[3]), region: String(f[4]))
            // N both ways, F forward only, B backward only.
            if f[5] != "B" { links[String(f[0]), default: [:]][a, default: []].append(b) }
            if f[5] != "F" { links[String(f[0]), default: [:]][b, default: []].append(a) }
        }
        return Airways(links: links.filter { $0.value[start] != nil })
    }

    /// Every exit that can be reached, with the fixes flown to get there.
    func exits(_ name: String, from waypoint: Waypoint) -> [[Fix]] {
        let start = Fix(ident: waypoint.ident, region: waypoint.region)
        var paths: [Fix: [Fix]] = [start: []]
        var queue = [start], next = 0
        while next < queue.count {
            let fix = queue[next]
            next += 1
            for neighbor in links[name]?[fix] ?? [] where paths[neighbor] == nil {
                paths[neighbor] = paths[fix]! + [neighbor]
                queue.append(neighbor)
            }
        }
        return queue.dropFirst().compactMap { paths[$0] }
    }
}

struct Waypoint: Codable, Equatable {
    let ident: String
    /// A airport, V VOR, N NDB, F fix.
    let type: String
    let lat: Double
    let lon: Double
    let region: String
    /// Longest runway in feet, for airports.
    /// For a localizer (type L) this holds the frequency instead.
    var runway: Int?
    /// Set on waypoints that come from a departure, arrival or approach.
    var leg: LegInfo?
    /// A holding pattern loaded at this waypoint.
    var hold: HoldSpec?
    /// Set on waypoints loaded as part of an airway.
    var airway: String?
    /// A VNAV altitude entered by the pilot, feet.
    var target: Double?
    /// How the pilot's altitude applies; nil means "at". `floor` is the lower one of a pair.
    var targetKind: ConstraintKind?
    var floor: Double?
    /// A speed limit at this waypoint, knots.
    var speed: Int?

    var point: GeoPoint { GeoPoint(lat: lat, lon: lon) }

    var kind: String {
        switch type {
        case "A": return "Airport"
        case "V": return "VOR"
        case "N": return "NDB"
        default: return "Fix"
        }
    }
}

/// The waypoint list made by tools/build_navdata.py.
struct NavDatabase: Sendable {
    private let byIdent: [String: [Waypoint]]
    /// All idents in order, to find those with a prefix without looking at each.
    private let sortedIdents: [String]
    /// Airports and navaids by one-degree square, for drawing the map.
    private let squares: [Int: [Waypoint]]
    /// Fixes are far denser, so they are kept apart from what the map draws.
    private let fixSquares: [Int: [Waypoint]]
    /// Localizers indexed by frequency (tens of kHz, e.g. 11090) for O(1) offline ILS simulation.
    private let localizersByFreq: [Int: [Waypoint]]
    /// "KUZA,R02" to "LPV" or "LP".
    private var sbas: [String: String] = [:]
    /// The AIRAC cycle of the data, such as "2406".
    private(set) var cycle = ""

    func service(_ airport: String, _ approach: String) -> String? {
        sbas["\(airport),\(approach)"]
    }

    private static func lines(_ name: String) -> [Substring] {
        guard let url = Bundle.main.url(forResource: name, withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n")
    }

    var isEmpty: Bool { byIdent.isEmpty }

    init(byIdent: [String: [Waypoint]], squares: [Int: [Waypoint]], fixSquares: [Int: [Waypoint]],
         localizersByFreq: [Int: [Waypoint]]) {
        self.byIdent = byIdent
        self.squares = squares
        self.fixSquares = fixSquares
        self.localizersByFreq = localizersByFreq
        // By bytes, which is much faster than Unicode order for these many idents.
        sortedIdents = byIdent.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    private func idents(from prefix: String) -> ArraySlice<String> {
        var low = 0, high = sortedIdents.count
        while low < high {
            let middle = (low + high) / 2
            if sortedIdents[middle].utf8.lexicographicallyPrecedes(prefix.utf8) { low = middle + 1 } else { high = middle }
        }
        return sortedIdents[low...].prefix { $0.hasPrefix(prefix) }
    }

    static let none = NavDatabase(byIdent: [:], squares: [:], fixSquares: [:], localizersByFreq: [:])

    static func load() -> NavDatabase {
        guard let url = Bundle.main.url(forResource: "navpoints", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return .none }
        var index: [String: [Waypoint]] = [:]
        var squares: [Int: [Waypoint]] = [:]
        var fixSquares: [Int: [Waypoint]] = [:]
        var locByFreq: [Int: [Waypoint]] = [:]
        for line in text.split(separator: "\n") {
            let f = line.split(separator: ",", omittingEmptySubsequences: false)
            guard f.count >= 5, let lat = Double(f[2]), let lon = Double(f[3]) else { continue }
            let ident = String(f[0])
            let waypoint = Waypoint(ident: ident, type: String(f[1]), lat: lat, lon: lon,
                                    region: String(f[4]), runway: f.count > 5 ? Int(f[5]) : nil)
            index[ident, default: []].append(waypoint)
            if waypoint.type != "F" && waypoint.type != "L" {
                squares[square(Int(floor(lat)), Int(floor(lon))), default: []].append(waypoint)
            } else if waypoint.type == "F" {
                fixSquares[square(Int(floor(lat)), Int(floor(lon))), default: []].append(waypoint)
            } else if waypoint.type == "L", let freq = waypoint.runway {
                locByFreq[freq, default: []].append(waypoint)
            }
        }
        var database = NavDatabase(byIdent: index, squares: squares, fixSquares: fixSquares, localizersByFreq: locByFreq)
        for line in lines("sbas") {
            let f = line.split(separator: ",")
            if f.count == 3 { database.sbas["\(f[0]),\(f[1])"] = String(f[2]) }
        }
        database.cycle = String(lines("cycle").first ?? "")
        return database
    }

    private static func square(_ lat: Int, _ lon: Int) -> Int {
        lat * 1000 + (lon + 540) % 360
    }

    /// An airport's procedures, read from the big file only when asked for.
    func procedures(for airport: Waypoint) -> AirportProcedures? {
        guard let index = Bundle.main.url(forResource: "procindex", withExtension: "txt"),
              let list = try? String(contentsOf: index, encoding: .utf8),
              let line = list.split(separator: "\n").first(where: { $0.hasPrefix(airport.ident + ",") }),
              let url = Bundle.main.url(forResource: "procedures", withExtension: "txt"),
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        let f = line.split(separator: ",")
        guard f.count == 3, let offset = UInt64(f[1]), let length = Int(f[2]),
              (try? file.seek(toOffset: offset)) != nil,
              let data = try? file.read(upToCount: length) else { return nil }
        return AirportProcedures(airport: airport, text: String(decoding: data, as: UTF8.self))
    }

    /// The fix a procedure names: same region, nearest to the airport.
    func fix(_ ident: String, region: String, near: GeoPoint) -> Waypoint? {
        let all = find(ident, near: near)
        return all.first { $0.region == region } ?? all.first
    }

    func localizerFrequency(_ ident: String, near: GeoPoint) -> Int? {
        (byIdent[ident] ?? []).filter { $0.type == "L" }
            .min { near.distance(to: $0.point) < near.distance(to: $1.point) }?.runway
    }

    /// Nearest localizer matching a tuned NAV frequency (in tens of kHz, e.g. 11090) within `radius` NM.
    func nearestLocalizer(frequency: Int, near: GeoPoint, radius: Double = 28.0) -> Waypoint? {
        (localizersByFreq[frequency] ?? [])
            .filter { near.distance(to: $0.point) <= radius }
            .min { near.distance(to: $0.point) < near.distance(to: $1.point) }
    }

    /// Nearest Localizer or VOR matching a tuned NAV frequency (in tens of kHz, e.g. 11090 = 110.90 MHz).
    func navaidIdent(frequency: Int, near: GeoPoint?) -> String? {
        guard let near else { return nil }
        if let loc = nearestLocalizer(frequency: frequency, near: near, radius: 35.0) {
            return "\(loc.ident) LOC"
        }
        let candidates = (nearby(near, radius: 130).filter { $0.type == "V" && $0.runway == frequency })
        if let vor = candidates.min(by: { near.distance(to: $0.point) < near.distance(to: $1.point) }) {
            return vor.ident
        }
        return nil
    }

    /// Nearest localizers with a published frequency, sorted by distance.
    func nearestLocalizers(near: GeoPoint, radius: Double = 60, limit: Int = 12) -> [Waypoint] {
        var found: [Waypoint] = []
        for (_, list) in localizersByFreq {
            for loc in list where near.distance(to: loc.point) <= radius {
                found.append(loc)
            }
        }
        return Array(found.sorted { near.distance(to: $0.point) < near.distance(to: $1.point) }.prefix(limit))
    }

    /// Nearest VORs that have a published frequency, sorted by distance (for GTN NAV Find).
    func nearestVORs(near: GeoPoint, radius: Double = 120, limit: Int = 12) -> [Waypoint] {
        Array(nearby(near, radius: radius)
            .filter { $0.type == "V" && ($0.runway ?? 0) >= 10800 && ($0.runway ?? 0) <= 11795 }
            .sorted { near.distance(to: $0.point) < near.distance(to: $1.point) }
            .prefix(limit))
    }

    /// Airports and navaids within about `radius` nautical miles.
    func nearby(_ center: GeoPoint, radius: Double) -> [Waypoint] {
        search(squares, center, radius)
    }

    func nearbyFixes(_ center: GeoPoint, radius: Double) -> [Waypoint] {
        search(fixSquares, center, radius)
    }

    private func search(_ squares: [Int: [Waypoint]], _ center: GeoPoint, _ radius: Double) -> [Waypoint] {
        let dLat = radius / 60
        let dLon = dLat / max(cos(center.lat.radians), 0.2)
        var found: [Waypoint] = []
        for lat in Int(floor(center.lat - dLat))...Int(floor(center.lat + dLat)) {
            for lon in Int(floor(center.lon - dLon))...Int(floor(center.lon + dLon)) {
                found += squares[Self.square(lat, lon)] ?? []
            }
        }
        return found
    }

    /// Exact idents, nearest first. Many idents repeat around the world.
    func find(_ ident: String, near: GeoPoint?) -> [Waypoint] {
        let found = (byIdent[ident.uppercased()] ?? []).filter { $0.type != "L" }
        guard let near else { return found }
        return found.sorted { near.distance(to: $0.point) < near.distance(to: $1.point) }
    }

    /// Garmin FastFind prefix autocomplete: exact matches first, then nearest prefix matches.
    func findPrefix(_ prefix: String, near: GeoPoint?, typeFilter: String? = nil, limit: Int = 12) -> [Waypoint] {
        let upper = prefix.uppercased()
        guard !upper.isEmpty else { return [] }
        var exact = find(upper, near: near).filter { typeFilter == nil || $0.type == typeFilter }
        if exact.count >= limit { return Array(exact.prefix(limit)) }
        var partial: [Waypoint] = []
        for ident in idents(from: upper) where ident != upper {
            for wp in byIdent[ident] ?? [] where wp.type != "L" && (typeFilter == nil || wp.type == typeFilter) {
                partial.append(wp)
            }
        }
        if let near {
            partial.sort { near.distance(to: $0.point) < near.distance(to: $1.point) }
        } else {
            partial.sort { $0.ident < $1.ident }
        }
        exact.append(contentsOf: partial.prefix(max(0, limit - exact.count)))
        return exact
    }
}
