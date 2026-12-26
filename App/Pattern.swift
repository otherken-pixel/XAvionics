import Foundation

/// A holding pattern or procedure turn, as a string of smooth points flown in order.
struct Pattern: Codable, Equatable {
    /// The first and last points of each pass are the fix.
    var points: [GeoPoint]
    var fix: GeoPoint
    /// Index of the leg to go back to while holding. nil: flown once.
    var loop: Int?
    var name: String
    /// The leg being flown, from points[index] to points[index + 1].
    var index = 0

    var end: GeoPoint { points[index + 1] }
    /// True course arriving at the end of a leg.
    func course(_ leg: Int) -> Double {
        normalized(points[leg + 1].bearing(to: points[leg]) + 180)
    }

    enum Entry: String { case direct = "Direct", teardrop = "Teardrop", parallel = "Parallel" }

    /// The AIM 5-3-8 sectors, from the heading on arriving at the fix. For right turns:
    /// parallel 70° to 180° past the inbound course, teardrop 180° to 250°,
    /// otherwise direct. Left turns mirror this.
    static func entry(heading: Double, inbound: Double, right: Bool) -> Entry {
        var past = normalized(heading - inbound)
        if !right { past = normalized(-past) }
        if past > 70 && past <= 180 { return .parallel }
        if past > 180 && past < 250 { return .teardrop }
        return .direct
    }

    /// Generates smooth 180° semicircular turn points around `center`.
    private static func halfTurn(center: GeoPoint, radius: Double, startBearing: Double, right: Bool) -> [GeoPoint] {
        let dir = right ? 1.0 : -1.0
        return [30.0, 60, 90, 120, 150, 180].map { step in
            center.moved(radius, course: normalized(startBearing + dir * step))
        }
    }

    /// `inbound` and `heading` are true. `length` and `width` are nautical miles.
    /// `windFrom` (true) and `windSpeed` (kt) optionally compensate outbound length for head/tailwind.
    static func hold(fix: GeoPoint, inbound: Double, right: Bool, length: Double, width: Double,
                     heading: Double, once: Bool, windFrom: Double? = nil, windSpeed: Double = 0,
                     airspeed: Double = 110) -> Pattern {
        let side = right ? 90.0 : -90.0
        let outbound = normalized(inbound + 180)
        let radius = width / 2
        // Wind-adjusted outbound distance so the inbound leg stays close to target time.
        var adjustedLength = length
        if let windFrom, windSpeed > 2, airspeed > 40 {
            let headwindInbound = windSpeed * cos((windFrom - inbound).radians)
            let ratio = max(0.6, min(1.5, (airspeed + headwindInbound) / max(airspeed - headwindInbound, 40)))
            adjustedLength = max(1.0, length * ratio)
        }

        let outboundCenter = fix.moved(radius, course: normalized(inbound + side))
        let farCenter = outboundCenter.moved(adjustedLength, course: outbound)
        let back = fix.moved(adjustedLength, course: outbound)
        let entry = entry(heading: heading, inbound: inbound, right: right)

        var points = [fix]
        switch entry {
        case .direct:
            break
        case .teardrop:
            // Out 30° into the holding side, then curve back onto the inbound course.
            let tearEnd = fix.moved(adjustedLength * 1.1, course: normalized(outbound - (right ? 30 : -30)))
            points += [tearEnd, back, fix]
        case .parallel:
            // Out on the non-holding side, then turn into the holding side to intercept inbound.
            let outside = fix.moved(radius * 0.6, course: normalized(inbound - side))
            let parallelEnd = outside.moved(adjustedLength, course: outbound)
            let intercept = fix.moved(adjustedLength * 0.65, course: outbound)
            points += [parallelEnd, intercept, fix]
        }

        let loop = points.count - 1
        // Smooth outbound 180° turn -> straight outbound -> smooth inbound 180° turn -> straight inbound to fix.
        let outArc = halfTurn(center: outboundCenter, radius: radius,
                              startBearing: normalized(inbound - side), right: right)
        let inArc = halfTurn(center: farCenter, radius: radius,
                             startBearing: normalized(inbound + side), right: right)
        points += outArc + inArc + [fix]
        return Pattern(points: points, fix: fix, loop: once ? nil : loop, name: "\(entry.rawValue) entry")
    }

    /// A 45°/180° procedure turn.
    /// Per ARINC 424 `PI`, `leg` IS the published true heading of the 45° outbound leg,
    /// `inbound` is the published true final/inbound course, and `right` is the 180° turn direction.
    static func procedureTurn(fix: GeoPoint, leg: Double, inbound: Double, right: Bool, speed: Double) -> Pattern {
        let outbound = normalized(inbound + 180)
        let outDist = max(speed / 50, 2.5)
        let barbDist = max(speed / 60, 2.0)
        let turnRadius = max(speed / 377.0, 0.5)  // standard-rate turn radius in NM

        // Fly outbound along reciprocal of inbound, turn 45° onto `leg`, execute 180° turn, rejoin inbound.
        let barbStart = fix.moved(outDist, course: outbound)
        let barbEnd = barbStart.moved(barbDist, course: leg)
        let turnSide = right ? 90.0 : -90.0
        let turnCenter = barbEnd.moved(turnRadius, course: normalized(leg + turnSide))
        let arc = halfTurn(center: turnCenter, radius: turnRadius,
                           startBearing: normalized(leg - turnSide), right: right)
        let rejoin = fix.moved(outDist * 0.85, course: outbound)
        return Pattern(points: [fix, barbStart, barbEnd] + arc + [rejoin, fix],
                       fix: fix, loop: nil, name: "Procedure turn")
    }
}
