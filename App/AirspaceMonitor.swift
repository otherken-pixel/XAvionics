import Foundation

// MARK: - 3.2 Airspace Containment & Permission Monitor (14 CFR 91.129–91.131, JO 7110.65BB 7-8-2 / 7-9-2)

struct AirspaceViolation: Codable, Equatable, Sendable {
    let timestamp: Date
    let airspaceClass: String   // "B", "C", "D"
    let airspaceName: String
    let requiredPermission: String
    let altitudeFt: Int
}

enum AirspaceMonitor {
    /// Returns all Class B, C, or D airspaces that horizontally and vertically contain `position` at `altitudeFt`.
    static func containingAirspaces(
        at position: GeoPoint,
        altitudeFt: Double,
        fieldElevationFt: Double = 0,
        in airspaces: [MapData.Airspace]
    ) -> [MapData.Airspace] {
        airspaces.filter { space in
            let cls = space.kind.uppercased()
            guard cls == "B" || cls == "C" || cls == "D" else { return false }
            guard position.lat >= space.south, position.lat <= space.north,
                  position.lon >= space.west, position.lon <= space.east else { return false }
            let floor = space.floorFtMSL(fieldElevationFt: fieldElevationFt)
            let ceiling = space.ceilingFtMSL(fieldElevationFt: fieldElevationFt)
            guard altitudeFt >= floor && altitudeFt <= ceiling else { return false }
            return contains(point: position, polygon: space.corners)
        }
    }

    /// Evaluates whether the aircraft's current `permission` legally authorizes entry into each containing airspace.
    /// - Class B: requires explicit `.clearedClassBravo` ("cleared into the Class Bravo airspace").
    /// - Class C: requires `.twoWayEstablished` (or `.clearedClassBravo`); `.remainOutside` denies entry.
    /// - Class D: requires `.twoWayEstablished` (or `.clearedClassBravo`) with Tower; `.remainOutside` denies entry.
    static func unauthorizedEntries(
        at position: GeoPoint,
        altitudeFt: Double,
        fieldElevationFt: Double = 0,
        permission: AirspacePermission,
        activeFacilityRole: String,
        in airspaces: [MapData.Airspace]
    ) -> [AirspaceViolation] {
        let active = containingAirspaces(at: position, altitudeFt: altitudeFt, fieldElevationFt: fieldElevationFt, in: airspaces)
        var violations: [AirspaceViolation] = []
        for space in active {
            let cls = space.kind.uppercased()
            switch cls {
            case "B":
                if permission != .clearedClassBravo {
                    violations.append(AirspaceViolation(
                        timestamp: Date(),
                        airspaceClass: "B",
                        airspaceName: space.name,
                        requiredPermission: "Explicit 'Cleared into Class Bravo airspace' clearance required (14 CFR 91.131).",
                        altitudeFt: Int(altitudeFt.rounded())
                    ))
                }
            case "C":
                let authorized = permission == .twoWayEstablished || permission == .clearedClassBravo
                if !authorized || permission == .remainOutside {
                    violations.append(AirspaceViolation(
                        timestamp: Date(),
                        airspaceClass: "C",
                        airspaceName: space.name,
                        requiredPermission: permission == .remainOutside
                            ? "ATC instructed 'Remain outside Charlie airspace' (JO 7110.65BB 7-8-2)."
                            : "Two-way radio communication with callsign required prior to Class C entry (14 CFR 91.130).",
                        altitudeFt: Int(altitudeFt.rounded())
                    ))
                }
            case "D":
                let authorized = (permission == .twoWayEstablished || permission == .clearedClassBravo)
                    && (activeFacilityRole == "tower" || activeFacilityRole == "approach" || activeFacilityRole == "ground")
                if !authorized || permission == .remainOutside {
                    violations.append(AirspaceViolation(
                        timestamp: Date(),
                        airspaceClass: "D",
                        airspaceName: space.name,
                        requiredPermission: "Two-way radio communication with Tower required prior to Class D entry (14 CFR 91.129).",
                        altitudeFt: Int(altitudeFt.rounded())
                    ))
                }
            default:
                break
            }
        }
        return violations
    }

    static func contains(point: GeoPoint, polygon: [GeoPoint]) -> Bool {
        guard polygon.count >= 3 else { return false }
        var inside = false
        let x = point.lon
        let y = point.lat
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let yi = polygon[i].lat, xi = polygon[i].lon
            let yj = polygon[j].lat, xj = polygon[j].lon
            let intersect = ((yi > y) != (yj > y)) &&
                (x < (xj - xi) * (y - yi) / ((yj - yi) == 0 ? 1e-9 : (yj - yi)) + xi)
            if intersect { inside.toggle() }
            j = i
        }
        return inside
    }
}

// MARK: - 3.3 VFR Flight Following State Machine (JO 7110.65BB 7-6-1, 5-3-7, 5-1-9)

enum FlightFollowingState: String, Codable, Equatable, Sendable {
    case none
    case requested
    case squawkAssigned
    case radarContact
    case terminated
}

// MARK: - 3.5 Untowered CTAF Call Grader (AIM 4-1-9)

struct CTAFCallGrade: Equatable, Sendable {
    let hasAirportAtStart: Bool
    let hasAirportAtEnd: Bool
    let hasPosition: Bool
    let hasRunway: Bool
    let hasIntentions: Bool
    let matchedElements: [String]
    let missedElements: [String]

    var scorePct: Int {
        let total = matchedElements.count + missedElements.count
        guard total > 0 else { return 0 }
        return Int((Double(matchedElements.count) / Double(total) * 100.0).rounded())
    }

    var passed: Bool { missedElements.isEmpty }
}

enum CTAFCallGrader {
    private static let positionTokens = [
        "ramp", "fbo", "holding short", "departing", "taking off", "taking the active",
        "upwind", "crosswind", "downwind", "base", "final", "midfield", "45", "forty five",
        "miles", "north", "south", "east", "west", "overhead", "clear of", "taxiing", "taxi"
    ]

    private static let intentionTokens = [
        "taxiing", "taxi", "departing", "remaining in the pattern", "closed traffic",
        "full stop", "touch and go", "touch-and-go", "stop and go", "stop-and-go",
        "low approach", "landing", "entering", "turning", "clear of", "to the", "toward", "outbound"
    ]

    /// Grades a pilot's CTAF self-announcement per AIM 4-1-9:
    /// Airport name at start AND end, position, runway, and intentions (Spec 3.5).
    static func grade(
        spoken: String,
        airportName: String,
        airportIdent: String = "",
        expectedRunway: String? = nil
    ) -> CTAFCallGrade {
        let low = spoken.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = low.replacingOccurrences(of: ",", with: " ")
            .replacingOccurrences(of: ".", with: " ")
        let words = cleaned.split(whereSeparator: \.isWhitespace).map(String.init)

        // Match first meaningful word of airport name (e.g. "Rock Hill" -> "rock") or ident
        let nameTokens = airportName.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { $0.count >= 3 && !["intl", "regional", "municipal", "county", "airport", "field", "memorial"].contains($0) }
        let keyWord = nameTokens.first ?? airportIdent.lowercased()

        let startWindow = words.prefix(4).joined(separator: " ")
        let endCount = min(8, max(4, words.count / 2))
        let endWindow = words.suffix(endCount).joined(separator: " ")
        let hasStart = !keyWord.isEmpty && (startWindow.contains(keyWord) || (!airportIdent.isEmpty && startWindow.contains(airportIdent.lowercased())))
        let hasEnd = words.count >= 4 && !keyWord.isEmpty && (endWindow.contains(keyWord) || (!airportIdent.isEmpty && endWindow.contains(airportIdent.lowercased())))

        let hasPosition = positionTokens.contains { low.contains($0) }
        let parsed = ATCEngine.parseAviationReadback(spoken)
        let hasRunway: Bool = {
            if let exp = expectedRunway, !exp.isEmpty {
                return parsed.runways.contains(ReadbackItem.canonicalRunway(exp))
            }
            return !parsed.runways.isEmpty
        }()
        let hasIntentions = intentionTokens.contains { low.contains($0) }

        var matched: [String] = []
        var missed: [String] = []
        if hasStart { matched.append("Airport name at start") } else { missed.append("Airport name at start") }
        if hasPosition { matched.append("Position") } else { missed.append("Position") }
        if hasRunway { matched.append("Runway") } else { missed.append("Runway") }
        if hasIntentions { matched.append("Intentions") } else { missed.append("Intentions") }
        if hasEnd { matched.append("Airport name at end") } else { missed.append("Airport name at end") }

        return CTAFCallGrade(
            hasAirportAtStart: hasStart,
            hasAirportAtEnd: hasEnd,
            hasPosition: hasPosition,
            hasRunway: hasRunway,
            hasIntentions: hasIntentions,
            matchedElements: matched,
            missedElements: missed
        )
    }

    /// Generates an optional simulated CTAF traffic announcement (clearly NOT a controller, Spec 3.5).
    static func simulatedTrafficCall(airportName: String, runway: String) -> String {
        let rwy = ReadbackItem.displayRunway(runway)
        let samples = [
            "\(airportName) traffic, Skyhawk 514 Juliet Bravo, left downwind runway \(rwy), full stop, \(airportName).",
            "\(airportName) traffic, Warrior 829 Mike Tango, turning left base runway \(rwy), touch-and-go, \(airportName).",
            "\(airportName) traffic, Bonanza 312 Victor Alpha, clear of runway \(rwy), taxiing to the ramp, \(airportName)."
        ]
        return samples.randomElement() ?? samples[0]
    }
}

// MARK: - 3.6 Light Gun Signals After Radio Failure (FAA JO 7110.65BB 3-2-1, 14 CFR 91.125)

enum LightGunSignal: String, Codable, Equatable, CaseIterable, Sendable {
    case steadyGreen = "Steady Green"
    case flashingGreen = "Flashing Green"
    case steadyRed = "Steady Red"
    case flashingRed = "Flashing Red"
    case flashingWhite = "Flashing White"
    case alternatingRedGreen = "Alternating Red and Green"

    func meaning(onGround: Bool) -> String {
        switch (self, onGround) {
        case (.steadyGreen, true):        return "Cleared for takeoff"
        case (.steadyGreen, false):       return "Cleared to land"
        case (.flashingGreen, true):      return "Cleared to taxi"
        case (.flashingGreen, false):     return "Return for landing (to be followed by steady green at proper time)"
        case (.steadyRed, true):          return "Stop"
        case (.steadyRed, false):         return "Give way to other aircraft and continue circling"
        case (.flashingRed, true):        return "Taxi clear of the runway in use"
        case (.flashingRed, false):       return "Airport unsafe — do not land"
        case (.flashingWhite, true):      return "Return to starting point on airport"
        case (.flashingWhite, false):     return "Not applicable in flight"
        case (.alternatingRedGreen, _):   return "Exercise extreme caution"
        }
    }
}
