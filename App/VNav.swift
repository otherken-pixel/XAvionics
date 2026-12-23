import Foundation

enum ConstraintKind: String, Codable, CaseIterable {
    case at = "At", above = "At or Above", below = "At or Below", between = "Between"
}

/// An altitude constraint as shown on the flight plan.
struct Constraint {
    var kind: ConstraintKind
    var altitude: Double
    var floor: Double?

    var label: String {
        switch kind {
        case .at: return "\(Int(altitude)) ft"
        case .above: return "≥\(Int(altitude)) ft"
        case .below: return "≤\(Int(altitude)) ft"
        case .between: return "\(Int(floor ?? altitude))–\(Int(altitude)) ft"
        }
    }
}

/// The advisory vertical profile down to the next altitude ahead.
struct VerticalPath {
    var ident: String
    var altitude: Double        // feet to be at
    var distance: Double        // nm to run
    /// Seconds to the top of descent; nil once past it.
    var toTop: Double?
    /// Feet above (+) or below the path, once past the top of descent.
    var deviation: Double?
    var required: Double        // feet per minute to reach it from here
    var target: Double          // feet per minute on the planned angle
}

extension Navigator {
    /// The altitude wanted at a waypoint: the pilot's, or else an arrival's published one.
    func constraint(_ waypoint: Waypoint) -> Double? {
        waypoint.target ?? (waypoint.leg?.kind == .arrival ? waypoint.leg?.altitude : nil)
    }

    /// The same with its kind, for any waypoint that has an altitude to show.
    func shownConstraint(_ waypoint: Waypoint) -> Constraint? {
        if let target = waypoint.target {
            return Constraint(kind: waypoint.targetKind ?? .at, altitude: target, floor: waypoint.floor)
        }
        guard let altitude = waypoint.leg?.altitude else { return nil }
        switch waypoint.leg?.altitudeKind {
        case "+", "J", "H", "V": return Constraint(kind: .above, altitude: altitude)
        case "-": return Constraint(kind: .below, altitude: altitude)
        case "B": return Constraint(kind: .between, altitude: altitude, floor: waypoint.leg?.altitude2)
        default: return Constraint(kind: .at, altitude: altitude)
        }
    }

    func setConstraint(_ altitude: Double?, at index: Int, kind: ConstraintKind = .at, floor: Double? = nil) {
        guard plan.indices.contains(index) else { return }
        edit(index) {
            $0.target = altitude
            $0.targetKind = altitude == nil ? nil : kind
            $0.floor = altitude == nil ? nil : floor
        }
    }

    func setSpeed(_ speed: Int?, at index: Int) {
        guard plan.indices.contains(index) else { return }
        edit(index) { $0.speed = speed }
    }

    /// The first waypoint ahead with an altitude, and how far off it is.
    var vnavWaypoint: (index: Int, distance: Double)? {
        guard offPlan == nil, let active, plan.indices.contains(active), var distance = guidance?.distance
        else { return nil }
        for index in active..<plan.count {
            if index > active { distance += plan[index - 1].point.distance(to: plan[index].point) }
            // Vertical guidance ends where the approach's own begins.
            if plan[index].leg?.role == .map || plan[index].leg?.missed == true { return nil }
            if constraint(plan[index]) != nil { return (index, distance) }
        }
        return nil
    }

    func verticalPath(altitude: Double, speed: Double, angle: Double) -> VerticalPath? {
        guard speed > 40, let found = vnavWaypoint, let wanted = constraint(plan[found.index]),
              found.distance > 0.1 else { return nil }
        let perMile = tan(angle.radians) * 6076.12
        let minutes = found.distance / speed * 60
        // Where a descent at this angle has to start, short of the waypoint.
        let top = (altitude - wanted) / perMile
        let before = found.distance - top
        return VerticalPath(ident: plan[found.index].ident, altitude: wanted, distance: found.distance,
                            toTop: before > 0 && top > 0 ? before / speed * 3600 : nil,
                            deviation: before <= 0 ? altitude - (wanted + found.distance * perMile) : nil,
                            required: (wanted - altitude) / minutes,
                            target: -speed * perMile / 60)
    }
}
