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

    /// Cached parsed adjacency index from `airways.txt`, built once on first use.
    private static let cachedIndex: (links: [String: [Fix: [Fix]]], byFix: [Fix: [String]]) = {
        guard let url = Bundle.main.url(forResource: "airways", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return ([:], [:]) }
        var allLinks: [String: [Fix: [Fix]]] = [:]
        var fixToNames: [Fix: Set<String>] = [:]
        for line in text.split(separator: "\n") {
            let f = line.split(separator: ",")
            guard f.count == 7 else { continue }
            let name = String(f[0])
            let a = Fix(ident: String(f[1]), region: String(f[2]))
            let b = Fix(ident: String(f[3]), region: String(f[4]))
            // N both ways, F forward only, B backward only.
            if f[5] != "B" {
                allLinks[name, default: [:]][a, default: []].append(b)
                fixToNames[a, default: []].insert(name)
            }
            if f[5] != "F" {
                allLinks[name, default: [:]][b, default: []].append(a)
                fixToNames[b, default: []].insert(name)
            }
        }
        return (allLinks, fixToNames.mapValues(Array.init))
    }()

    static func through(_ waypoint: Waypoint) -> Airways {
        let start = Fix(ident: waypoint.ident, region: waypoint.region)
        let index = cachedIndex
        guard let names = index.byFix[start] else { return Airways(links: [:]) }
        var result: [String: [Fix: [Fix]]] = [:]
        result.reserveCapacity(names.count)
        for name in names {
            if let graph = index.links[name], graph[start] != nil {
                result[name] = graph
            }
        }
        return Airways(links: result)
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
    /// Thread-safe bounded LRU cache for decoded `AirportProcedures`.
    private final class ProcedureCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: AirportProcedures] = [:]
        private var order: [String] = []
        private let capacity = 64

        func get(_ ident: String) -> AirportProcedures? {
            lock.lock()
            defer { lock.unlock() }
            guard let value = entries[ident] else { return nil }
            if let idx = order.firstIndex(of: ident) {
                order.remove(at: idx)
                order.append(ident)
            }
            return value
        }

        func set(_ ident: String, _ value: AirportProcedures) {
            lock.lock()
            defer { lock.unlock() }
            entries[ident] = value
            if let idx = order.firstIndex(of: ident) {
                order.remove(at: idx)
            }
            order.append(ident)
            while order.count > capacity {
                let oldest = order.removeFirst()
                entries.removeValue(forKey: oldest)
            }
        }
    }

    private let byIdent: [String: [Waypoint]]
    /// All idents in order, to find those with a prefix without looking at each.
    private let sortedIdents: [String]
    /// Airports and navaids by one-degree square, for drawing the map.
    private let squares: [Int: [Waypoint]]
    /// Fixes are far denser, so they are kept apart from what the map draws.
    private let fixSquares: [Int: [Waypoint]]
    /// Localizers indexed by frequency (tens of kHz, e.g. 11090) for O(1) offline ILS simulation.
    private let localizersByFreq: [Int: [Waypoint]]
    /// VORs indexed by frequency (tens of kHz, e.g. 11500) for O(1) frequency lookup.
    private let vorsByFreq: [Int: [Waypoint]]
    /// Pre-parsed `procindex.txt` mapping airport ICAO ident -> byte offset & length in `procedures.txt`.
    private let procIndex: [String: (offset: UInt64, length: Int)]
    private let procCache = ProcedureCache()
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
         localizersByFreq: [Int: [Waypoint]], vorsByFreq: [Int: [Waypoint]] = [:],
         procIndex: [String: (offset: UInt64, length: Int)] = [:]) {
        self.byIdent = byIdent
        self.squares = squares
        self.fixSquares = fixSquares
        self.localizersByFreq = localizersByFreq
        self.vorsByFreq = vorsByFreq
        self.procIndex = procIndex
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
        var vorByFreq: [Int: [Waypoint]] = [:]
        for line in text.split(separator: "\n") {
            let f = line.split(separator: ",", omittingEmptySubsequences: false)
            guard f.count >= 5, let lat = Double(f[2]), let lon = Double(f[3]) else { continue }
            let ident = String(f[0])
            let waypoint = Waypoint(ident: ident, type: String(f[1]), lat: lat, lon: lon,
                                    region: String(f[4]), runway: f.count > 5 ? Int(f[5]) : nil)
            index[ident, default: []].append(waypoint)
            if waypoint.type != "F" && waypoint.type != "L" {
                squares[GeoPoint.squareKey(lat: lat, lon: lon), default: []].append(waypoint)
                if waypoint.type == "V", let freq = waypoint.runway {
                    vorByFreq[freq, default: []].append(waypoint)
                }
            } else if waypoint.type == "F" {
                fixSquares[GeoPoint.squareKey(lat: lat, lon: lon), default: []].append(waypoint)
            } else if waypoint.type == "L", let freq = waypoint.runway {
                locByFreq[freq, default: []].append(waypoint)
            }
        }
        var parsedProcIndex: [String: (offset: UInt64, length: Int)] = [:]
        for line in lines("procindex") {
            let f = line.split(separator: ",")
            if f.count == 3, let offset = UInt64(f[1]), let length = Int(f[2]) {
                parsedProcIndex[String(f[0])] = (offset, length)
            }
        }
        var database = NavDatabase(byIdent: index, squares: squares, fixSquares: fixSquares,
                                   localizersByFreq: locByFreq, vorsByFreq: vorByFreq,
                                   procIndex: parsedProcIndex)
        for line in lines("sbas") {
            let f = line.split(separator: ",")
            if f.count == 3 { database.sbas["\(f[0]),\(f[1])"] = String(f[2]) }
        }
        database.cycle = String(lines("cycle").first ?? "")
        return database
    }

    /// An airport's procedures, read from the big file on cache miss using the pre-parsed index.
    func procedures(for airport: Waypoint) -> AirportProcedures? {
        if let cached = procCache.get(airport.ident) { return cached }
        guard let entry = procIndex[airport.ident],
              let url = Bundle.main.url(forResource: "procedures", withExtension: "txt"),
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard (try? file.seek(toOffset: entry.offset)) != nil,
              let data = try? file.read(upToCount: entry.length) else { return nil }
        let decoded = AirportProcedures(airport: airport, text: String(decoding: data, as: UTF8.self))
        procCache.set(airport.ident, decoded)
        return decoded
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

    /// Nearest VOR matching a tuned NAV frequency (in tens of kHz, e.g. 11500) within `radius` NM.
    func nearestVOR(frequency: Int, near position: GeoPoint, radius: Double = 130) -> Waypoint? {
        (vorsByFreq[frequency] ?? [])
            .filter { position.distance(to: $0.point) <= radius }
            .min { position.distance(to: $0.point) < position.distance(to: $1.point) }
    }

    /// Nearest Localizer or VOR matching a tuned NAV frequency (in tens of kHz, e.g. 11090 = 110.90 MHz).
    func navaidIdent(frequency: Int, near: GeoPoint?) -> String? {
        guard let near else { return nil }
        if let loc = nearestLocalizer(frequency: frequency, near: near, radius: 35.0) {
            return "\(loc.ident) LOC"
        }
        if let vor = nearestVOR(frequency: frequency, near: near, radius: 130) {
            return vor.ident
        }
        return nil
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
        var found: [Waypoint] = []
        for key in GeoPoint.squareKeys(around: center, radiusNM: radius) {
            found += squares[key] ?? []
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
