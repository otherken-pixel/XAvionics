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
