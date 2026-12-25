import Foundation

/// Airport names, frequencies, runways, and taxiways, made by tools/build_airports.py.
/// Backwards-compatible with 3-column (ident|name|radios), 4-column (+|runways), and 5-column (+|taxiways) files.
struct AirportBook: Sendable {
    struct Radio: Hashable, Sendable {
        let code: String   // TWR, GND, ATIS, CLNC, APP, DEP, UNICOM...
        let khz: Int
        let label: String  // Optional descriptive name from apt.dat (e.g. "CLT APP/DEP", "GND NORTH")

        init(code: String, khz: Int, label: String = "") {
            self.code = code
            self.khz = khz
            self.label = label
        }

        /// True if this frequency is in the civil VHF COM band (118.000–136.995 MHz).
        var isVhfCom: Bool { (118000...136995).contains(khz) }

        /// True if this frequency is in the VHF NAV band (108.000–117.950 MHz, e.g. VOR-broadcast ATIS).
        var isVhfNav: Bool { (108000...117950).contains(khz) }

        /// Human-readable station name for Waypoint Info and Frequency Find lists.
        var displayName: String {
            if !label.isEmpty { return label }
            switch code {
            case "ATIS":   return "ATIS / AWOS"
            case "UNICOM": return "UNICOM / CTAF"
            case "CLNC":   return "Clearance"
            case "GND":    return "Ground"
            case "TWR":    return "Tower"
            case "APP":    return "Approach"
            case "DEP":    return "Departure"
            default:       return code
            }
        }
    }

    struct Runway: Hashable, Sendable {
        let ends: String     // e.g. "02/20"
        let lengthFt: Int
        let widthFt: Int
        let surface: String  // "Asphalt", "Concrete", "Turf", etc.
        let lighted: Bool
    }

    struct Entry: Sendable {
        let name: String
        let radios: [Radio]
        let runways: [Runway]
        let taxiways: [String]

        init(name: String, radios: [Radio], runways: [Runway], taxiways: [String] = []) {
            self.name = name
            self.radios = radios
            self.runways = runways
            self.taxiways = taxiways
        }
    }

    var entries: [String: Entry] = [:]

    static func load() -> AirportBook {
        var book = AirportBook()
        guard let url = Bundle.main.url(forResource: "airports", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return book }
        for line in text.split(separator: "\n") {
            let f = line.split(separator: "|", omittingEmptySubsequences: false)
            guard f.count >= 3 else { continue }
            let radios = f[2].split(separator: ",").compactMap { pair -> Radio? in
                let p = pair.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
                guard p.count >= 2, let khz = Int(p[1]) else { return nil }
                let label = p.count >= 3 ? String(p[2]).trimmingCharacters(in: .whitespaces) : ""
                return Radio(code: String(p[0]), khz: khz, label: label)
            }
            var runways: [Runway] = []
            if f.count >= 4 {
                for item in f[3].split(separator: ",") {
                    let r = item.split(separator: ":")
                    guard r.count >= 4, let len = Int(r[1]), let wid = Int(r[2]) else { continue }
                    let lighted = r.count >= 5 ? r[4] == "1" : false
                    runways.append(Runway(ends: String(r[0]), lengthFt: len, widthFt: wid,
                                          surface: String(r[3]), lighted: lighted))
                }
            }
            var taxiways: [String] = []
            if f.count >= 5 {
                taxiways = f[4].split(separator: ",")
                    .map { String($0).trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
            }
            book.entries[String(f[0])] = Entry(name: String(f[1]), radios: radios, runways: runways, taxiways: taxiways)
        }
        return book
    }

    /// "KGSP TWR" for a frequency in use at one of these airports, nearest first.
    func station(_ khz: Int, at airports: [String]) -> String {
        for ident in airports {
            // 8.33 kHz and 25 kHz spellings of one channel differ by a few kHz.
            if let radio = entries[ident]?.radios.first(where: { abs($0.khz - khz) < 6 }) {
                return "\(ident) \(radio.code)"
            }
        }
        return ""
    }

    /// Search airports by name substring (for GTN/MFD Search Name).
    func searchName(_ query: String, limit: Int = 20) -> [(ident: String, name: String)] {
        let q = query.trimmingCharacters(in: .whitespaces).uppercased()
        guard q.count >= 2 else { return [] }
        var found: [(String, String)] = []
        for (ident, entry) in entries where entry.name.uppercased().contains(q) {
            found.append((ident, entry.name))
            if found.count >= limit { break }
        }
        return found.sorted { $0.0 < $1.0 }
    }
}

/// Exact 3D runway threshold geometry for PFD Synthetic Vision (SVT), loaded from App/NavData/runways.txt.
struct RunwayGeo: Sendable {
    let airport: String
    let elevationFt: Double
    let end1: String
    let p1: GeoPoint
    let end2: String
    let p2: GeoPoint
    let widthFt: Double

    var midpoint: GeoPoint {
        GeoPoint(lat: (p1.lat + p2.lat) * 0.5, lon: (p1.lon + p2.lon) * 0.5)
    }
}

struct RunwayDatabase: Sendable {
    private let squares: [Int: [RunwayGeo]]
    let byAirport: [String: [RunwayGeo]]
    let elevations: [String: Double]

    static let empty = RunwayDatabase(squares: [:], byAirport: [:], elevations: [:])

    static func load() -> RunwayDatabase {
        guard let url = Bundle.main.url(forResource: "runways", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return .empty }
        var sq: [Int: [RunwayGeo]] = [:]
        var byApt: [String: [RunwayGeo]] = [:]
        var elevs: [String: Double] = [:]
        for line in text.split(separator: "\n") {
            let f = line.split(separator: "|", omittingEmptySubsequences: false)
            guard f.count >= 3, let elev = Double(f[1]) else { continue }
            let ident = String(f[0])
            elevs[ident] = elev
            var list: [RunwayGeo] = []
            for item in f[2].split(separator: ",") {
                let r = item.split(separator: ":")
                guard r.count >= 7,
                      let lat1 = Double(r[1]), let lon1 = Double(r[2]),
                      let lat2 = Double(r[4]), let lon2 = Double(r[5]),
                      let wid = Double(r[6]) else { continue }
                let geo = RunwayGeo(airport: ident, elevationFt: elev,
                                    end1: String(r[0]), p1: GeoPoint(lat: lat1, lon: lon1),
                                    end2: String(r[3]), p2: GeoPoint(lat: lat2, lon: lon2),
                                    widthFt: max(wid, 40))
                list.append(geo)
                let mid = geo.midpoint
                sq[square(Int(floor(mid.lat)), Int(floor(mid.lon))), default: []].append(geo)
            }
            if !list.isEmpty { byApt[ident] = list }
        }
        return RunwayDatabase(squares: sq, byAirport: byApt, elevations: elevs)
    }

    private static func square(_ lat: Int, _ lon: Int) -> Int {
        lat * 1000 + (lon + 540) % 360
    }

    func nearby(_ center: GeoPoint, radiusNM: Double = 15) -> [RunwayGeo] {
        let dLat = radiusNM / 60
        let dLon = dLat / max(cos(center.lat.radians), 0.2)
        var out: [RunwayGeo] = []
        for lat in Int(floor(center.lat - dLat))...Int(floor(center.lat + dLat)) {
            for lon in Int(floor(center.lon - dLon))...Int(floor(center.lon + dLon)) {
                for r in squares[Self.square(lat, lon)] ?? [] {
                    if center.distance(to: r.midpoint) <= radiusNM { out.append(r) }
                }
            }
        }
        return out
    }
}
