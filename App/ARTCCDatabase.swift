import Foundation

/// Embedded US FAA Air Route Traffic Control Center (ARTCC) boundary & sector frequency database.
/// Covers all 20 CONUS ARTCCs plus Anchorage (ZAN) and Honolulu (ZHN) with realistic FAA low/high
/// VHF sector frequencies and polygon boundary lookup + nearest-center fallback.
struct ARTCCSector: Equatable, Codable, Sendable {
    let id: String              // e.g. "ZTL"
    let name: String            // e.g. "Atlanta Center"
    let centerLat: Double
    let centerLon: Double
    let lowSectorFreqKhz: [Int] // Real FAA low-altitude (< FL240) VHF frequencies in kHz
    let highSectorFreqKhz: [Int]
    let polygon: [(Double, Double)] // (lat, lon) boundary vertices

    enum CodingKeys: String, CodingKey {
        case id, name, centerLat, centerLon, lowSectorFreqKhz, highSectorFreqKhz
    }

    init(
        id: String,
        name: String,
        centerLat: Double,
        centerLon: Double,
        lowSectorFreqKhz: [Int],
        highSectorFreqKhz: [Int],
        polygon: [(Double, Double)]
    ) {
        self.id = id
        self.name = name
        self.centerLat = centerLat
        self.centerLon = centerLon
        self.lowSectorFreqKhz = lowSectorFreqKhz
        self.highSectorFreqKhz = highSectorFreqKhz
        self.polygon = polygon
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        centerLat = try c.decode(Double.self, forKey: .centerLat)
        centerLon = try c.decode(Double.self, forKey: .centerLon)
        lowSectorFreqKhz = try c.decode([Int].self, forKey: .lowSectorFreqKhz)
        highSectorFreqKhz = try c.decode([Int].self, forKey: .highSectorFreqKhz)
        polygon = []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(centerLat, forKey: .centerLat)
        try c.encode(centerLon, forKey: .centerLon)
        try c.encode(lowSectorFreqKhz, forKey: .lowSectorFreqKhz)
        try c.encode(highSectorFreqKhz, forKey: .highSectorFreqKhz)
    }

    static func == (lhs: ARTCCSector, rhs: ARTCCSector) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name
    }

    /// Selects a deterministic, position-consistent FAA sector frequency for this ARTCC.
    func frequencyKhz(at point: GeoPoint, altitudeFt: Double) -> Int {
        let list = altitudeFt >= 24_000 ? highSectorFreqKhz : lowSectorFreqKhz
        guard !list.isEmpty else { return 132_450 }
        // Partition into sub-sectors by lat/lon grid (~1.5° cells) so crossing sectors changes freq realistically
        let bucket = abs(Int(floor(point.lat * 0.7)) * 31 + Int(floor(point.lon * 0.7)))
        return list[bucket % list.count]
    }
}

enum ARTCCDatabase {
    /// Returns the FAA ARTCC Center and realistic sector frequency for any US coordinate & altitude.
    static func lookup(at point: GeoPoint, altitudeFt: Double) -> (sector: ARTCCSector, frequencyKhz: Int) {
        for artcc in all {
            if contains(point: point, polygon: artcc.polygon) {
                return (artcc, artcc.frequencyKhz(at: point, altitudeFt: altitudeFt))
            }
        }
        // Nearest ARTCC centroid fallback (handles offshore coastal buffers & border gaps)
        let nearest = all.min {
            point.distance(to: GeoPoint(lat: $0.centerLat, lon: $0.centerLon)) <
            point.distance(to: GeoPoint(lat: $1.centerLat, lon: $1.centerLon))
        } ?? all[0]
        return (nearest, nearest.frequencyKhz(at: point, altitudeFt: altitudeFt))
    }

    /// Standard ray-casting point-in-polygon test in (lat, lon).
    private static func contains(point: GeoPoint, polygon: [(Double, Double)]) -> Bool {
        guard polygon.count >= 3 else { return false }
        var inside = false
        let x = point.lon
        let y = point.lat
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let yi = polygon[i].0, xi = polygon[i].1
            let yj = polygon[j].0, xj = polygon[j].1
            let intersect = ((yi > y) != (yj > y)) &&
                (x < (xj - xi) * (y - yi) / ((yj - yi) == 0 ? 1e-9 : (yj - yi)) + xi)
            if intersect { inside.toggle() }
            j = i
        }
        return inside
    }

    // All 20 CONUS FAA ARTCCs + Anchorage (ZAN) & Honolulu (ZHN)
    static let all: [ARTCCSector] = [
        // East Coast & Southeast
        ARTCCSector(
            id: "ZTL", name: "Atlanta Center",
            centerLat: 34.1, centerLon: -83.4,
            lowSectorFreqKhz: [132_975, 134_550, 127_550, 128_725, 133_175, 125_150],
            highSectorFreqKhz: [132_625, 133_650, 128_025, 135_350],
            polygon: [(36.5, -84.6), (36.4, -81.0), (35.2, -79.8), (33.5, -80.8), (32.4, -82.0), (32.0, -86.6), (34.4, -86.8)]
        ),
        ARTCCSector(
            id: "ZDC", name: "Washington Center",
            centerLat: 37.6, centerLon: -77.6,
            lowSectorFreqKhz: [133_725, 132_050, 127_750, 135_400, 124_025, 132_550],
            highSectorFreqKhz: [133_975, 134_375, 128_525, 135_200],
            polygon: [(39.8, -79.2), (39.6, -74.5), (34.4, -74.8), (34.4, -78.2), (35.2, -79.8), (36.4, -81.0), (38.0, -80.4)]
        ),
        ARTCCSector(
            id: "ZJX", name: "Jacksonville Center",
            centerLat: 30.8, centerLon: -82.0,
            lowSectorFreqKhz: [127_075, 132_425, 124_700, 133_325, 127_850, 134_200],
            highSectorFreqKhz: [133_750, 135_925, 127_775, 132_925],
            polygon: [(34.4, -78.2), (34.4, -75.0), (28.5, -79.5), (28.5, -84.8), (30.5, -87.4), (32.0, -86.6), (32.4, -82.0), (33.5, -80.8)]
        ),
        ARTCCSector(
            id: "ZMA", name: "Miami Center",
            centerLat: 26.2, centerLon: -80.8,
            lowSectorFreqKhz: [132_150, 134_800, 127_200, 133_850, 126_325],
            highSectorFreqKhz: [132_350, 135_175, 133_400, 128_625],
            polygon: [(28.5, -84.8), (28.5, -78.5), (23.8, -78.5), (23.8, -84.8)]
        ),
        ARTCCSector(
            id: "ZNY", name: "New York Center",
            centerLat: 40.9, centerLon: -75.0,
            lowSectorFreqKhz: [132_175, 133_500, 128_575, 132_600, 125_325],
            highSectorFreqKhz: [134_325, 135_450, 127_175, 133_050],
            polygon: [(42.1, -78.6), (42.0, -73.4), (40.5, -71.5), (39.6, -74.5), (39.8, -78.6)]
        ),
        ARTCCSector(
            id: "ZBW", name: "Boston Center",
            centerLat: 43.2, centerLon: -71.5,
            lowSectorFreqKhz: [128_200, 134_700, 124_250, 133_450, 123_875],
            highSectorFreqKhz: [132_300, 135_325, 128_050, 134_950],
            polygon: [(47.5, -76.0), (47.5, -66.5), (40.5, -66.5), (40.5, -71.5), (42.0, -73.4), (42.1, -76.0)]
        ),

        // Midwest & Great Lakes
        ARTCCSector(
            id: "ZOB", name: "Cleveland Center",
            centerLat: 41.3, centerLon: -81.8,
            lowSectorFreqKhz: [126_550, 132_725, 128_625, 134_900, 125_425],
            highSectorFreqKhz: [133_875, 135_875, 127_875, 134_125],
            polygon: [(43.8, -85.0), (43.8, -78.6), (39.8, -78.6), (39.8, -83.8), (41.4, -85.0)]
        ),
        ARTCCSector(
            id: "ZID", name: "Indianapolis Center",
            centerLat: 38.6, centerLon: -84.6,
            lowSectorFreqKhz: [124_625, 132_225, 126_375, 134_625, 128_375],
            highSectorFreqKhz: [133_050, 135_575, 127_425, 134_475],
            polygon: [(40.4, -87.5), (40.4, -83.8), (39.8, -80.4), (36.5, -81.0), (36.5, -87.5)]
        ),
        ARTCCSector(
            id: "ZAU", name: "Chicago Center",
            centerLat: 41.8, centerLon: -88.8,
            lowSectorFreqKhz: [127_025, 133_200, 125_225, 134_875, 128_775],
            highSectorFreqKhz: [132_950, 135_150, 126_125, 134_225],
            polygon: [(43.8, -92.5), (43.8, -85.0), (40.4, -85.0), (40.4, -87.5), (40.0, -92.5)]
        ),
        ARTCCSector(
            id: "ZMP", name: "Minneapolis Center",
            centerLat: 45.8, centerLon: -95.2,
            lowSectorFreqKhz: [127_100, 133_700, 125_750, 134_750, 128_450],
            highSectorFreqKhz: [132_150, 134_550, 127_900, 135_250],
            polygon: [(49.0, -104.0), (49.0, -84.5), (43.8, -84.5), (43.8, -92.5), (42.5, -96.5), (43.0, -104.0)]
        ),
        ARTCCSector(
            id: "ZME", name: "Memphis Center",
            centerLat: 35.0, centerLon: -89.8,
            lowSectorFreqKhz: [124_275, 132_500, 127_350, 134_650, 126_450],
            highSectorFreqKhz: [133_625, 135_300, 128_150, 132_850],
            polygon: [(36.5, -94.2), (36.5, -86.8), (32.0, -86.6), (32.0, -94.2)]
        ),
        ARTCCSector(
            id: "ZKC", name: "Kansas City Center",
            centerLat: 38.4, centerLon: -94.8,
            lowSectorFreqKhz: [127_725, 133_800, 125_550, 134_300, 126_825],
            highSectorFreqKhz: [132_200, 135_025, 128_350, 133_400],
            polygon: [(40.8, -100.5), (40.8, -92.5), (40.0, -87.5), (36.5, -87.5), (36.5, -100.5)]
        ),

        // South & Southwest
        ARTCCSector(
            id: "ZFW", name: "Fort Worth Center",
            centerLat: 33.4, centerLon: -97.6,
            lowSectorFreqKhz: [127_050, 133_300, 126_325, 134_850, 128_325],
            highSectorFreqKhz: [132_825, 135_250, 127_625, 134_150],
            polygon: [(36.5, -102.0), (36.5, -94.2), (31.0, -94.2), (31.0, -102.0)]
        ),
        ARTCCSector(
            id: "ZHU", name: "Houston Center",
            centerLat: 29.4, centerLon: -95.2,
            lowSectorFreqKhz: [128_075, 134_750, 125_825, 133_550, 126_675],
            highSectorFreqKhz: [132_175, 135_725, 127_950, 134_425],
            polygon: [(32.0, -94.2), (32.0, -86.6), (26.0, -86.6), (25.5, -100.5), (31.0, -100.5), (31.0, -94.2)]
        ),
        ARTCCSector(
            id: "ZAB", name: "Albuquerque Center",
            centerLat: 34.4, centerLon: -107.6,
            lowSectorFreqKhz: [128_125, 132_800, 124_325, 134_600, 127_650],
            highSectorFreqKhz: [133_650, 135_150, 126_450, 134_325],
            polygon: [(37.0, -113.5), (37.0, -102.0), (31.0, -102.0), (31.0, -113.5)]
        ),

        // Mountain & West Coast
        ARTCCSector(
            id: "ZDV", name: "Denver Center",
            centerLat: 40.2, centerLon: -104.8,
            lowSectorFreqKhz: [128_650, 133_400, 125_925, 134_500, 127_575],
            highSectorFreqKhz: [132_175, 135_225, 126_875, 133_950],
            polygon: [(43.0, -109.5), (43.0, -100.5), (37.0, -100.5), (37.0, -109.5)]
        ),
        ARTCCSector(
            id: "ZLC", name: "Salt Lake Center",
            centerLat: 42.8, centerLon: -113.0,
            lowSectorFreqKhz: [127_950, 133_900, 125_650, 132_450, 128_550],
            highSectorFreqKhz: [132_800, 135_650, 127_725, 134_100],
            polygon: [(49.0, -117.5), (49.0, -104.0), (43.0, -104.0), (43.0, -109.5), (37.0, -109.5), (37.0, -117.5)]
        ),
        ARTCCSector(
            id: "ZSE", name: "Seattle Center",
            centerLat: 45.6, centerLon: -121.5,
            lowSectorFreqKhz: [124_200, 132_400, 128_150, 134_250, 126_600],
            highSectorFreqKhz: [133_600, 135_450, 127_650, 132_925],
            polygon: [(49.0, -125.5), (49.0, -117.5), (42.0, -117.5), (42.0, -125.5)]
        ),
        ARTCCSector(
            id: "ZOA", name: "Oakland Center",
            centerLat: 38.6, centerLon: -121.4,
            lowSectorFreqKhz: [127_800, 132_200, 125_450, 134_550, 128_350],
            highSectorFreqKhz: [133_150, 135_750, 127_950, 134_900],
            polygon: [(42.0, -125.5), (42.0, -117.5), (36.2, -117.5), (36.2, -125.5)]
        ),
        ARTCCSector(
            id: "ZLA", name: "Los Angeles Center",
            centerLat: 34.4, centerLon: -116.8,
            lowSectorFreqKhz: [126_350, 132_600, 128_600, 134_650, 125_250],
            highSectorFreqKhz: [133_550, 135_500, 127_525, 134_450],
            polygon: [(36.2, -122.0), (36.2, -113.5), (32.0, -113.5), (32.0, -122.0)]
        ),

        // Alaska & Hawaii
        ARTCCSector(
            id: "ZAN", name: "Anchorage Center",
            centerLat: 61.5, centerLon: -150.0,
            lowSectorFreqKhz: [125_700, 133_300, 128_200, 135_100],
            highSectorFreqKhz: [132_500, 134_300, 127_500],
            polygon: [(72.0, -172.0), (72.0, -130.0), (54.0, -130.0), (54.0, -172.0)]
        ),
        ARTCCSector(
            id: "ZHN", name: "Honolulu Center",
            centerLat: 21.0, centerLon: -157.5,
            lowSectorFreqKhz: [124_100, 126_500, 119_300, 127_600],
            highSectorFreqKhz: [132_100, 133_500, 128_400],
            polygon: [(24.0, -162.0), (24.0, -153.0), (18.0, -153.0), (18.0, -162.0)]
        ),
    ]
}
