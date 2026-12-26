import Foundation

/// A position on a spherical earth. Distances are nautical miles, courses degrees true.
struct GeoPoint: Codable, Equatable {
    var lat: Double
    var lon: Double

    private static let radius = 3440.065

    func distance(to other: GeoPoint) -> Double {
        let dLat = (other.lat - lat).radians, dLon = (other.lon - lon).radians
        let a = pow(sin(dLat / 2), 2) + cos(lat.radians) * cos(other.lat.radians) * pow(sin(dLon / 2), 2)
        return 2 * Self.radius * asin(min(1, sqrt(a)))
    }

    func bearing(to other: GeoPoint) -> Double {
        let dLon = (other.lon - lon).radians
        let y = sin(dLon) * cos(other.lat.radians)
        let x = cos(lat.radians) * sin(other.lat.radians)
            - sin(lat.radians) * cos(other.lat.radians) * cos(dLon)
        return normalized(atan2(y, x).degrees)
    }

    func moved(_ miles: Double, course: Double) -> GeoPoint {
        let d = miles / Self.radius, c = course.radians, p = lat.radians
        let q = asin(sin(p) * cos(d) + cos(p) * sin(d) * cos(c))
        let l = lon.radians + atan2(sin(c) * sin(d) * cos(p), cos(d) - sin(p) * sin(q))
        return GeoPoint(lat: q.degrees, lon: l.degrees)
    }

    /// Where this position lies relative to a course line that ends at `to`.
    /// `cross` is positive when right of the line. `remaining` is negative once past `to`.
    /// `course` is the line's direction abeam this position.
    func track(to: GeoPoint, inbound: Double) -> (cross: Double, remaining: Double, course: Double) {
        let distance = to.distance(to: self) / Self.radius
        // Angle at the waypoint between the way back along the line and the way to us.
        let angle = (to.bearing(to: self) - (inbound + 180)).radians
        let cross = -asin(sin(distance) * sin(angle))
        let along = atan2(sin(distance) * cos(angle), cos(distance))
        let abeam = to.moved(abs(along) * Self.radius, course: along >= 0 ? inbound + 180 : inbound)
        let course = abs(along) * Self.radius < 0.05 ? inbound
            : (along > 0 ? abeam.bearing(to: to) : normalized(to.bearing(to: abeam)))
        return (cross * Self.radius, along * Self.radius, course)
    }

    // MARK: - Spatial Grid & Polygon Helpers

    /// One-degree spatial grid bucket key for `(lat, lon)` degree indices.
    static func squareKey(lat: Int, lon: Int) -> Int {
        lat * 1000 + (lon + 540) % 360
    }

    /// One-degree spatial grid bucket key for floating-point coordinates.
    static func squareKey(lat: Double, lon: Double) -> Int {
        squareKey(lat: Int(floor(lat)), lon: Int(floor(lon)))
    }

    /// All one-degree grid keys intersecting a search radius (NM) around `center`.
    static func squareKeys(around center: GeoPoint, radiusNM: Double, minCosLat: Double = 0.2) -> [Int] {
        let dLat = radiusNM / 60.0
        let dLon = dLat / max(cos(center.lat.radians), minCosLat)
        let latMin = Int(floor(center.lat - dLat))
        let latMax = Int(floor(center.lat + dLat))
        let lonMin = Int(floor(center.lon - dLon))
        let lonMax = Int(floor(center.lon + dLon))
        var keys: [Int] = []
        keys.reserveCapacity((latMax - latMin + 1) * (lonMax - lonMin + 1))
        for lat in latMin...latMax {
            for lon in lonMin...lonMax {
                keys.append(squareKey(lat: lat, lon: lon))
            }
        }
        return keys
    }

    /// Ray-casting point-in-polygon test in `(lat, lon)` with `1e-9` guard against horizontal edges.
    func isInside(polygon: [GeoPoint]) -> Bool {
        guard polygon.count >= 3 else { return false }
        var inside = false
        let x = lon
        let y = lat
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let yi = polygon[i].lat, xi = polygon[i].lon
            let yj = polygon[j].lat, xj = polygon[j].lon
            let dy = yj - yi
            let intersect = ((yi > y) != (yj > y)) &&
                (x < (xj - xi) * (y - yi) / (dy == 0 ? 1e-9 : dy) + xi)
            if intersect { inside.toggle() }
            j = i
        }
        return inside
    }

    /// Ray-casting point-in-polygon test for `(lat, lon)` tuple arrays with `1e-9` guard.
    func isInside(polygon: [(Double, Double)]) -> Bool {
        guard polygon.count >= 3 else { return false }
        var inside = false
        let x = lon
        let y = lat
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let yi = polygon[i].0, xi = polygon[i].1
            let yj = polygon[j].0, xj = polygon[j].1
            let dy = yj - yi
            let intersect = ((yi > y) != (yj > y)) &&
                (x < (xj - xi) * (y - yi) / (dy == 0 ? 1e-9 : dy) + xi)
            if intersect { inside.toggle() }
            j = i
        }
        return inside
    }
}

/// Legal civil VHF COM channel validation & stepping for 8.33 kHz and 25 kHz spacing.
enum ComChannel {
    static let range833 = 118_000...136_990
    static let range25  = 118_000...136_975

    /// Legal ICAO 8.33 kHz channel offsets within each 100 kHz block (skips .x20, .x45, .x70, .x95).
    static let offsets833 = [0, 5, 10, 15, 25, 30, 35, 40, 50, 55, 60, 65, 75, 80, 85, 90]
    /// Legal 25 kHz channel offsets within each 100 kHz block.
    static let offsets25  = [0, 25, 50, 75]

    static func isValid(khz: Int, is833: Bool) -> Bool {
        let range = is833 ? range833 : range25
        guard range.contains(khz) else { return false }
        let offsets = is833 ? offsets833 : offsets25
        return offsets.contains(khz % 100)
    }

    /// Steps a VHF COM frequency by `delta` legal channels, wrapping across the civil band.
    static func step(khz: Int, by delta: Int, is833: Bool) -> Int {
        let range = is833 ? range833 : range25
        let offsets = is833 ? offsets833 : offsets25
        let perBlock = offsets.count
        let blocks = 190 // 118.0 ..< 137.0 MHz in 100 kHz blocks
        let total = blocks * perBlock

        let clamped = min(max(khz, range.lowerBound), range.upperBound)
        let block = (clamped - 118_000) / 100
        let rem = clamped % 100
        let offsetIdx = offsets.firstIndex(of: rem)
            ?? offsets.enumerated().min(by: { abs($0.element - rem) < abs($1.element - rem) })!.offset

        let linear = block * perBlock + offsetIdx
        let next = ((linear + delta) % total + total) % total
        return 118_000 + (next / perBlock) * 100 + offsets[next % perBlock]
    }
}

extension Double {
    var radians: Double { self * .pi / 180 }
    var degrees: Double { self * 180 / .pi }
}

/// 0..<360
func normalized(_ degrees: Double) -> Double {
    let d = degrees.truncatingRemainder(dividingBy: 360)
    return d < 0 ? d + 360 : d
}
