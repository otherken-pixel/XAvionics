import Foundation

enum ProcedureKind: String, Codable, CaseIterable {
    case departure = "Departure"
    case arrival = "Arrival"
    case approach = "Approach"

    var record: String {
        switch self {
        case .departure: return "SID"
        case .arrival: return "STAR"
        case .approach: return "APPCH"
        }
    }
}

/// How a waypoint from a procedure is to be flown.
struct LegInfo: Codable, Equatable {
    enum Role: String, Codable { case iaf, faf, map }

    var kind: ProcedureKind
    var name: String
    var role: Role?
    /// Published course into the fix, magnetic.
    var course: Double?
    var direct = false
    var flyOver = false
    var missed = false
    var vectors = false
    /// Climb on course until this altitude, then continue.
    var untilAltitude: Double?
    var holdCourse: Double?
    var holdTurn: String?
    /// A hold-in-lieu of procedure turn, flown once.
    var holdOnce: Bool?
    /// A procedure turn: the published heading of the 45° leg, magnetic.
    var reversal: Double?
    /// "LPV" or "LP" when the approach publishes it.
    var service: String?
    var altitude: Double?
    var altitudeText: String?
    /// "+" at or above, "-" at or below, "B" between `altitude` and `altitude2`.
    var altitudeKind: String?
    var altitude2: Double?
    var glidepath: Double?
    var localizer: Int?
}

/// One airport's departures, arrivals and approaches, read from its CIFP records.
struct AirportProcedures {
    let airport: Waypoint
    /// Fields of each record, by kind.
    private var records: [String: [[String]]] = [:]
    private var runways: [String: GeoPoint] = [:]

    init(airport: Waypoint, text: String) {
        self.airport = airport
        for line in text.split(whereSeparator: \.isNewline) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let kind = String(line[..<colon])
            let fields: [String] = line[line.index(after: colon)...]
                .split(separator: ",", omittingEmptySubsequences: false)
                .enumerated()
                // Field 8 is a four-character code where the position matters.
                .map { $0.offset == 8 ? String($0.element) : $0.element.trimmingCharacters(in: .whitespaces) }
            if kind == "RWY" {
                // RWY:RW02, ..., ;N34584949,W081033227,0000;
                let coordinates = fields.compactMap { Self.degrees($0) }
                if coordinates.count >= 2 {
                    runways[fields[0]] = GeoPoint(lat: coordinates[0], lon: coordinates[1])
                }
            } else {
                records[kind, default: []].append(fields)
            }
        }
    }

    /// N34584949 is 34° 58' 49.49" north.
    private static func degrees(_ text: String) -> Double? {
        let text = text.trimmingCharacters(in: CharacterSet(charactersIn: "; "))
        guard let hemisphere = text.first, "NSEW".contains(hemisphere),
              let value = Int(text.dropFirst()), text.count >= 9 else { return nil }
        let degrees = Double(value / 1_000_000)
        let minutes = Double(value / 10_000 % 100)
        let seconds = Double(value % 10_000) / 100
        let result = degrees + minutes / 60 + seconds / 3600
        return hemisphere == "S" || hemisphere == "W" ? -result : result
    }

    // Record fields: 1 route type, 2 name, 3 transition, 4 fix, 5 region, 8 description,
    // 9 turn, 11 path terminator, 13 navaid, 17 arc radius, 19 distance from navaid,
    // 20 course, 22 altitude kind, 23 and 24 altitudes, 28 vertical angle.

    private enum Part { case runway, common, transition }

    private func part(_ kind: ProcedureKind, _ row: [String]) -> Part {
        let type = row[1]
        switch kind {
        case .approach: return type == "A" ? .transition : .common
        case .departure:
            if ["1", "4", "F", "T"].contains(type) { return .runway }
            return ["3", "6", "S", "V"].contains(type) ? .transition : .common
        case .arrival:
            if ["3", "6", "9", "S"].contains(type) { return .runway }
            return ["1", "4", "7", "F"].contains(type) ? .transition : .common
        }
    }

    private func rows(_ kind: ProcedureKind, _ name: String) -> [[String]] {
        (records[kind.record] ?? []).filter { $0.count > 28 && $0[2] == name }
    }

    func names(_ kind: ProcedureKind) -> [String] {
        Array(Set((records[kind.record] ?? []).filter { $0.count > 28 }.map { $0[2] })).sorted()
    }

    func transitions(_ kind: ProcedureKind, _ name: String) -> [String] {
        Array(Set(rows(kind, name).filter { part(kind, $0) == .transition }.map { $0[3] })).sorted()
    }

    func runwayChoices(_ kind: ProcedureKind, _ name: String) -> [String] {
        // Some common routes also differ by runway.
        Array(Set(rows(kind, name).filter {
            part(kind, $0) == .runway || (kind != .approach && part(kind, $0) == .common && $0[3].hasPrefix("RW"))
        }.map { $0[3] })).sorted()
    }

    /// "R18CY" reads "RNAV Y 18C".
    static func title(_ name: String) -> String {
        let types: [Character: String] = ["I": "ILS", "L": "LOC", "R": "RNAV", "H": "RNAV RNP", "P": "GPS",
                                          "D": "VOR/DME", "V": "VOR", "S": "VOR", "N": "NDB",
                                          "Q": "NDB/DME", "X": "LDA", "B": "LOC BC"]
        guard let first = name.first, let type = types[first], name.count >= 3,
              name.dropFirst().first?.isNumber == true else { return name }
        var rest = name.dropFirst()
        let number = rest.prefix(2)
        rest = rest.dropFirst(2)
        var side = ""
        if let c = rest.first, "LCR".contains(c) { side = String(c); rest = rest.dropFirst() }
        let suffix = rest.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return [type, suffix, String(number) + side].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The waypoints to fly. `variation` is degrees east, for legs that have no fix.
    func legs(_ kind: ProcedureKind, _ name: String, transition: String?, runway: String?,
              database: NavDatabase, variation: Double) -> [Waypoint] {
        let all = rows(kind, name)
        func pick(_ wanted: Part, _ choice: String?) -> [[String]] {
            let found = all.filter {
                guard part(kind, $0) == wanted else { return false }
                if wanted == .transition { return $0[3] == choice }
                // "ALL" or blank suits any runway; "RW18B" suits both 18s.
                if $0[3] == choice || $0[3] == "ALL" || $0[3].isEmpty { return true }
                return $0[3].hasSuffix("B") && choice?.hasPrefix(String($0[3].dropLast())) == true
            }
            // A departure or arrival may list several route types; use one.
            return found.filter { $0[1] == found.first?[1] }
        }
        let selected: [[String]]
        switch kind {
        case .departure:
            selected = pick(.runway, runway) + pick(.common, runway) + pick(.transition, transition)
        case .arrival:
            selected = pick(.transition, transition) + pick(.common, runway) + pick(.runway, runway)
        case .approach:
            selected = pick(.transition, transition) + pick(.common, nil)
        }

        let title = kind == .approach ? Self.title(name) : name
        let isRNAV = name.hasPrefix("R") || name.hasPrefix("P") || name.hasPrefix("H")
        let isLocalizer = name.hasPrefix("I") || name.hasPrefix("L")
        var result: [Waypoint] = []
        var missed = false
        var localizer: Int?

        for row in selected {
            let path = row[11], description = Array(row[8].padding(toLength: 4, withPad: " ", startingAt: 0))
            if description[2] == "M" { missed = true }
            let course = Double(row[20]).map { $0 / 10 }
            var info = LegInfo(kind: kind, name: title)
            info.missed = missed
            if isLocalizer, localizer == nil, !row[13].isEmpty {
                localizer = database.localizerFrequency(row[13], near: airport.point)
            }
            if kind == .approach {
                info.localizer = localizer
                if isRNAV { info.service = database.service(airport.ident, name) }
            }
            let altitude = Double(row[23])
            if let altitude {
                info.altitude = altitude
                info.altitudeKind = row[22].trimmingCharacters(in: .whitespaces)
                info.altitude2 = Double(row[24])
                let word = row[22] == "+" ? "at or above" : row[22] == "-" ? "at or below" : "at"
                info.altitudeText = "\(row[4]) \(word) \(Int(altitude)) ft"
            }

            // Legs with no fix.
            if row[4].isEmpty {
                let from = result.last?.point ?? airport.point
                if ["CA", "VA", "FA"].contains(path), let altitude, let course {
                    info.untilAltitude = altitude
                    info.course = course
                    result.append(made("\(Int(altitude))FT", from.moved(5, course: course + variation), info))
                } else if ["VM", "FM"].contains(path), let course {
                    info.vectors = true
                    info.course = course
                    result.append(made("VECT", from.moved(5, course: course + variation), info))
                }
                continue
            }

            let fix: Waypoint
            if row[4].hasPrefix("RW"), let at = runways[row[4]] ?? runways[row[4] + " "] {
                fix = Waypoint(ident: row[4], type: "F", lat: at.lat, lon: at.lon, region: row[5])
            } else if let found = database.fix(row[4], region: row[5], near: airport.point) {
                fix = found
            } else {
                continue
            }

            if ["HM", "HF", "HA"].contains(path) {
                // HM holds until told otherwise. HF is a course reversal, flown once.
                if path == "HM", let last = result.indices.last, result[last].ident == fix.ident {
                    result[last].leg?.holdCourse = course
                    result[last].leg?.holdTurn = row[9].isEmpty ? "R" : row[9]
                    continue
                }
                if path == "HM" || path == "HF" {
                    info.holdCourse = course
                    info.holdTurn = row[9].isEmpty ? "R" : row[9]
                    if path == "HF" { info.holdOnce = true }
                }
            }

            if path == "CF" { info.course = course }
            if path == "PI" {
                info.reversal = course
                info.holdTurn = row[9].isEmpty ? "R" : row[9]
            }
            info.direct = path == "DF"
            info.flyOver = description[1] == "Y"
            if kind == .approach && !missed {
                if description[3] == "F" { info.role = .faf }
                if "ACD".contains(description[3]) { info.role = .iaf }
                if row[4].hasPrefix("RW") || description[3] == "M" {
                    info.role = .map
                    if isRNAV, let angle = Double(row[28]), angle != 0 { info.glidepath = abs(angle) / 100 }
                    missed = true  // everything after this is the missed approach
                }
            }

            // Arcs become a string of points, so they can be flown as short legs.
            if let start = result.last?.point, path == "AF" || path == "RF" {
                for point in arc(from: start, to: fix.point, row: row, database: database) {
                    var step = LegInfo(kind: kind, name: title)
                    step.missed = missed
                    step.flyOver = true
                    result.append(made("ARC", point, step))
                }
            }

            var waypoint = fix
            waypoint.leg = info
            if let last = result.last, last.ident == fix.ident, last.leg?.untilAltitude == nil {
                var merged = info
                merged.role = info.role ?? last.leg?.role
                merged.course = last.leg?.course ?? info.course
                result[result.count - 1].leg = merged
            } else {
                result.append(waypoint)
            }
        }
        return result
    }

    private func made(_ ident: String, _ point: GeoPoint, _ info: LegInfo) -> Waypoint {
        Waypoint(ident: ident, type: "F", lat: point.lat, lon: point.lon, region: airport.region, leg: info)
    }

    /// Points every 10° between the two ends of a DME arc (AF) or constant radius turn (RF).
    private func arc(from: GeoPoint, to: GeoPoint, row: [String], database: NavDatabase) -> [GeoPoint] {
        let right = row[9] == "R"
        let center: GeoPoint
        if row[11] == "AF", let navaid = database.fix(row[13], region: row[14], near: airport.point) {
            center = navaid.point
        } else if let radius = Double(row[17]).map({ $0 / 1000 }), radius > 0 {
            let chord = from.distance(to: to)
            let middle = from.moved(chord / 2, course: from.bearing(to: to))
            let across = sqrt(max(radius * radius - chord * chord / 4, 0))
            center = middle.moved(across, course: from.bearing(to: to) + (right ? 90 : -90))
        } else {
            return []
        }
        let first = center.bearing(to: from), last = center.bearing(to: to)
        let sweep = normalized(right ? last - first : first - last)
        let radius = center.distance(to: from), end = center.distance(to: to)
        return stride(from: 10.0, to: sweep - 4, by: 10).map { turned in
            center.moved(radius + (end - radius) * turned / sweep,
                         course: first + (right ? turned : -turned))
        }
    }
}
