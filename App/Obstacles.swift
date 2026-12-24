import Foundation

/// FAA Digital Obstacle File (DOF) obstacle database for PFD SVT 3D towers and MFD Terrain/TAWS.
/// Built via `tools/build_obstacles.py` into `App/NavData/obstacles.txt`.
struct Obstacle: Sendable {
    let point: GeoPoint
    let aglFt: Double
    let mslFt: Double
    let kind: String   // TOWER, STACK, BLDG, WIND, etc.
}

struct ObstacleDatabase: Sendable {
    private let squares: [Int: [Obstacle]]
    let count: Int

    static let empty = ObstacleDatabase(squares: [:], count: 0)

    /// Thread-safe lazy async loader so the UI never blocks on first frame.
    @MainActor
    final class Store: ObservableObject {
        static let shared = Store()
        @Published private(set) var database = ObstacleDatabase.empty
        private var started = false

        private init() { loadIfNeeded() }

        func loadIfNeeded() {
            guard !started else { return }
            started = true
            Task.detached(priority: .utility) {
                let loaded = ObstacleDatabase.load()
                await MainActor.run { self.database = loaded }
            }
        }
    }

    static func load() -> ObstacleDatabase {
        guard let url = Bundle.main.url(forResource: "obstacles", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return .empty
        }
        var sq: [Int: [Obstacle]] = [:]
        var total = 0
        for line in text.split(separator: "\n") {
            let f = line.split(separator: ",")
            guard f.count >= 4,
                  let lat = Double(f[0]), let lon = Double(f[1]),
                  let agl = Double(f[2]), let msl = Double(f[3]) else { continue }
            let kind = f.count >= 5 ? String(f[4]) : "TWR"
            let obs = Obstacle(point: GeoPoint(lat: lat, lon: lon), aglFt: agl, mslFt: msl, kind: kind)
            sq[square(Int(floor(lat)), Int(floor(lon))), default: []].append(obs)
            total += 1
        }
        return ObstacleDatabase(squares: sq, count: total)
    }

    private static func square(_ lat: Int, _ lon: Int) -> Int {
        lat * 1000 + (lon + 540) % 360
    }

    func nearby(_ center: GeoPoint, radiusNM: Double = 10, minAGL: Double = 200) -> [Obstacle] {
        guard count > 0 else { return [] }
        let dLat = radiusNM / 60.0
        let dLon = dLat / max(cos(center.lat.radians), 0.25)
        var out: [Obstacle] = []
        for lat in Int(floor(center.lat - dLat))...Int(floor(center.lat + dLat)) {
            for lon in Int(floor(center.lon - dLon))...Int(floor(center.lon + dLon)) {
                for o in squares[Self.square(lat, lon)] ?? [] where o.aglFt >= minAGL {
                    if center.distance(to: o.point) <= radiusNM { out.append(o) }
                }
            }
        }
        return out
    }
}
