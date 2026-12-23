import Foundation

/// A holding pattern or procedure turn, as a string of points flown in order.
struct Pattern {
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

    /// The AIM sectors, from the heading on arriving at the fix. For right turns:
    /// parallel 70° to 180° past the inbound course, teardrop 180° to 250°,
    /// otherwise direct. Left turns mirror this.
    static func entry(heading: Double, inbound: Double, right: Bool) -> Entry {
        var past = normalized(heading - inbound)
        if !right { past = normalized(-past) }
        if past > 70 && past <= 180 { return .parallel }
        if past > 180 && past < 250 { return .teardrop }
        return .direct
    }

    /// `inbound` and `heading` are true. `length` and `width` are nautical miles.
    static func hold(fix: GeoPoint, inbound: Double, right: Bool, length: Double, width: Double,
                     heading: Double, once: Bool) -> Pattern {
        let side = right ? 90.0 : -90.0
        let outbound = normalized(inbound + 180)
        let beside = fix.moved(width, course: normalized(inbound + side))
        let far = beside.moved(length, course: outbound)
        let back = fix.moved(length, course: outbound)
        let entry = entry(heading: heading, inbound: inbound, right: right)
        var points = [fix]
        switch entry {
        case .direct:
            break
        case .teardrop:
            // Out 30° into the holding side, then turn back to the inbound course.
            points += [fix.moved(length * 1.15, course: normalized(outbound - (right ? 30 : -30))), back, fix]
        case .parallel:
            // Out on the other side, then turn toward the holding side and come back.
            let outside = fix.moved(width / 2, course: normalized(inbound - side))
            points += [outside.moved(length, course: outbound), fix.moved(length / 2, course: outbound), fix]
        }
        let loop = points.count - 1
        points += [beside, far, back, fix]
        return Pattern(points: points, fix: fix, loop: once ? nil : loop, name: "\(entry.rawValue) entry")
    }

    /// A 45°/180° procedure turn. `leg` is the published true heading of the 45° leg
    /// flown outbound, and `right` the direction of the 180° turn that follows it.
    static func procedureTurn(fix: GeoPoint, leg: Double, right: Bool, speed: Double) -> Pattern {
        let outbound = normalized(leg + (right ? 45 : -45))
        let out = fix.moved(max(speed / 40, 3), course: outbound)
        let turn = out.moved(max(speed / 60, 1.5), course: leg)
        // Rejoin the inbound course closer in, leaving room to get established.
        let join = fix.moved(max(speed / 40, 3) * 0.8, course: outbound)
        return Pattern(points: [fix, out, turn, join, fix], fix: fix, loop: nil, name: "Procedure turn")
    }
}
