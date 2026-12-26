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
    var waypointIndex: Int
    var altitude: Double        // feet to be at
    var kind: ConstraintKind
    var distance: Double        // nm to run
    /// Seconds to the top of descent; nil once past it.
    var toTop: Double?
    /// Feet above (+) or below the path, once past the top of descent.
    var deviation: Double?
    var required: Double        // feet per minute to reach it from here
    var target: Double          // feet per minute on the planned angle
    /// Geographic locations of TOD and BOD along the flight plan for moving-map markers.
    var todPoint: GeoPoint?
    var bodPoint: GeoPoint?
}

extension Navigator {
    /// Active destination airport identifier (en route destination or loaded approach airport).
    var destinationIdent: String {
        let saved = UserDefaults.standard.string(forKey: SettingKey.destination) ?? ""
        if hasApproach && !saved.isEmpty { return saved }
        if let lastApt = plan.last(where: { $0.type == "A" && $0.leg == nil }) { return lastApt.ident }
        return saved
    }

    /// Destination airport field elevation in feet MSL (for accurate ICAO Cold Temp Compensation).
    var destinationElevationFt: Double {
        let dest = destinationIdent
        if !dest.isEmpty, let elev = runwayElevations[dest] { return elev }
        // Fallback: loaded approach runway threshold (TCH - 50 ft)
        if let mapLeg = plan.first(where: { $0.leg?.role == .map }), let alt = mapLeg.leg?.altitude {
            return max(0, alt - 50)
        }
        // Fallback: DEM terrain elevation at destination airport
        if let apt = plan.last(where: { $0.type == "A" }),
           let m = TerrainStore.shared.elevationMeters(lat: apt.lat, lon: apt.lon) {
            return max(0, Double(m) * 3.28084)
        }
        return 0
    }

    /// ICAO cold-temperature altitude correction (feet added above field elevation when OAT < 0°C).
    func compensatedAltitude(_ published: Double, fieldElevation: Double = 0) -> Double {
        guard tempCompEnabled, let tempC = destTempC, tempC < 0 else { return published }
        let heightAboveAirport = max(published - fieldElevation, 0)
        // Standard ICAO linear approximation: ~4% per 10°C below ISA (15°C), simplified for sub-zero ops.
        let correction = heightAboveAirport * (15.0 - tempC) / (273.15 + tempC)
        return ((published + correction) / 10).rounded() * 10
    }

    /// The active VNAV constraint at a waypoint: pilot-entered, or published on a STAR or Approach (up to FAF).
    func activeConstraint(_ waypoint: Waypoint) -> Constraint? {
        let fieldElev = destinationElevationFt
        if let target = waypoint.target {
            let alt = compensatedAltitude(target, fieldElevation: fieldElev)
            let flr = waypoint.floor.map { compensatedAltitude($0, fieldElevation: fieldElev) }
            return Constraint(kind: waypoint.targetKind ?? .at, altitude: alt, floor: flr)
        }
        guard let leg = waypoint.leg,
              leg.kind == .arrival || (leg.kind == .approach && leg.role != .map && !leg.missed),
              let rawAlt = leg.altitude else { return nil }
        let alt = compensatedAltitude(rawAlt, fieldElevation: fieldElev)
        let alt2 = leg.altitude2.map { compensatedAltitude($0, fieldElevation: fieldElev) }
        switch leg.altitudeKind {
        case "+", "J", "H", "V": return Constraint(kind: .above, altitude: alt)
        case "-": return Constraint(kind: .below, altitude: alt)
        case "B": return Constraint(kind: .between, altitude: alt, floor: alt2)
        default: return Constraint(kind: .at, altitude: alt)
        }
    }

    /// Legacy convenience returning the target altitude number.
    func constraint(_ waypoint: Waypoint) -> Double? {
        activeConstraint(waypoint)?.altitude
    }

    /// The same with its kind, for any waypoint that has an altitude to show.
    func shownConstraint(_ waypoint: Waypoint) -> Constraint? {
        let fieldElev = destinationElevationFt
        if let target = waypoint.target {
            let alt = compensatedAltitude(target, fieldElevation: fieldElev)
            let flr = waypoint.floor.map { compensatedAltitude($0, fieldElevation: fieldElev) }
            return Constraint(kind: waypoint.targetKind ?? .at, altitude: alt, floor: flr)
        }
        guard let rawAlt = waypoint.leg?.altitude else { return nil }
        let alt = compensatedAltitude(rawAlt, fieldElevation: fieldElev)
        let alt2 = waypoint.leg?.altitude2.map { compensatedAltitude($0, fieldElevation: fieldElev) }
        switch waypoint.leg?.altitudeKind {
        case "+", "J", "H", "V": return Constraint(kind: .above, altitude: alt)
        case "-": return Constraint(kind: .below, altitude: alt)
        case "B": return Constraint(kind: .between, altitude: alt, floor: alt2)
        default: return Constraint(kind: .at, altitude: alt)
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

    /// Starts a VNAV Direct-To descent from present altitude immediately to the chosen waypoint.
    func vnavDirect(to index: Int) {
        guard plan.indices.contains(index),
              let constraint = activeConstraint(plan[index]),
              let altitude = liveValues[.altitude],
              let active, offPlan == nil, index >= active,
              var distance = guidance?.distance else { return }
        // `stride` runs zero times when the chosen waypoint is the active one; a range would trap.
        for i in stride(from: active + 1, through: index, by: 1) where plan.indices.contains(i) {
            distance += plan[i - 1].point.distance(to: plan[i].point)
        }
        guard distance > 0.2, altitude > constraint.altitude + 50 else { return }
        let angle = atan2(altitude - constraint.altitude, distance * 6076.12).degrees
        vnavDirectTargetIndex = index
        vnavDirectAngle = min(max(angle, 1.0), 6.0)
        vnavOn = true
    }

    /// The first waypoint ahead with an active descent constraint, and how far off it is.
    var vnavWaypoint: (index: Int, distance: Double, constraint: Constraint)? {
        guard offPlan == nil, let active, plan.indices.contains(active), var distance = guidance?.distance
        else { return nil }
        let currentAlt = liveValues[.altitude] ?? 0
        for index in active..<plan.count {
            if index > active { distance += plan[index - 1].point.distance(to: plan[index].point) }
            // Vertical guidance ends where the approach's own glidepath begins.
            if plan[index].leg?.role == .map || plan[index].leg?.missed == true { return nil }
            if let directIdx = vnavDirectTargetIndex, index < directIdx { continue }
            if let c = activeConstraint(plan[index]) {
                // If already satisfying an "At or Below" constraint, skip to the next constraint.
                if c.kind == .below && currentAlt <= c.altitude + 50 { continue }
                return (index, distance, c)
            }
        }
        return nil
    }

    /// Finds a geographic point `milesBefore` ahead of `targetIndex` along the active flight plan.
    private func pointAlongPlan(before targetIndex: Int, miles: Double) -> GeoPoint? {
        guard miles >= 0, let active, plan.indices.contains(targetIndex), targetIndex >= active else { return nil }
        if miles < 0.05 { return plan[targetIndex].point }
        var remaining = miles
        var currentIndex = targetIndex
        while currentIndex > active {
            let from = plan[currentIndex - 1].point
            let to = plan[currentIndex].point
            let seg = from.distance(to: to)
            if remaining <= seg {
                return to.moved(remaining, course: to.bearing(to: from))
            }
            remaining -= seg
            currentIndex -= 1
        }
        if let ship = position {
            let to = plan[active].point
            let seg = ship.distance(to: to)
            if remaining <= seg {
                return to.moved(remaining, course: to.bearing(to: ship))
            }
        }
        return nil
    }

    func verticalPath(altitude: Double, speed: Double, angle: Double) -> VerticalPath? {
        guard speed > 40, let found = vnavWaypoint, found.distance > 0.1 else {
            if !isCompanionSlave {
                vnavDirectTargetIndex = nil
                vnavDirectAngle = nil
            }
            return nil
        }
        let c = found.constraint
        // Determine effective descent target altitude based on constraint kind.
        let wanted: Double
        switch c.kind {
        case .at: wanted = c.altitude
        case .above: wanted = c.altitude
        case .below: wanted = c.altitude
        case .between:
            let low = c.floor ?? c.altitude
            wanted = altitude > c.altitude ? c.altitude : max(low, min(altitude, c.altitude))
        }
        // VNAV is a descent profile: do not generate a VNAV descent path if already below target.
        if altitude < wanted - 50 && c.kind == .above { return nil }

        let activeAngle = (vnavDirectTargetIndex == found.index ? vnavDirectAngle : nil) ?? angle
        let perMile = tan(activeAngle.radians) * 6076.12
        let minutes = found.distance / speed * 60
        let topDistance = max((altitude - wanted) / perMile, 0)
        let before = found.distance - topDistance
        let todPoint = before > 0.05 ? pointAlongPlan(before: found.index, miles: topDistance) : nil
        let bodPoint = plan[found.index].point
        return VerticalPath(ident: plan[found.index].ident, waypointIndex: found.index,
                            altitude: wanted, kind: c.kind, distance: found.distance,
                            toTop: before > 0 && topDistance > 0 ? before / speed * 3600 : nil,
                            deviation: before <= 0 ? altitude - (wanted + found.distance * perMile) : nil,
                            required: (wanted - altitude) / minutes,
                            target: -speed * perMile / 60,
                            todPoint: todPoint, bodPoint: bodPoint)
    }
}
