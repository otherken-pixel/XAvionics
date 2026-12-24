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
    /// A procedure turn: the published heading of the 45° outbound leg, magnetic.
    var reversal: Double?
    /// Inbound course to rejoin after a procedure turn, magnetic.
    var reversalInbound: Double?
    /// "LPV", "LP", or "VISUAL" when the approach publishes it.
    var service: String?
    var altitude: Double?
    var altitudeText: String?
    /// "+" at or above, "-" at or below, "B" between `altitude` and `altitude2`.
    var altitudeKind: String?
    var altitude2: Double?
    var glidepath: Double?
    var localizer: Int?
    var localizerIdent: String?
}

/// One airport's departures, arrivals and approaches, read from its CIFP records.
struct AirportProcedures {
    struct RunwayInfo {
        let name: String
        let threshold: GeoPoint
        let elevation: Double   // feet MSL
        let heading: Double     // magnetic (approximated from runway number if missing)
    }

    let airport: Waypoint
    /// Fields of each record, by kind.
    private var records: [String: [[String]]] = [:]
    private var runways: [String: RunwayInfo] = [:]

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
                // RWY:RW02 ,     ,      ,00666, ,    , ,   ;N34584949,W081033227,0000;
                let coordinates = fields.compactMap { Self.degrees($0) }
                if coordinates.count >= 2 {
                    let name = fields[0].trimmingCharacters(in: .whitespaces)
                    let elev = fields.count > 3 ? (Double(fields[3]) ?? 0) : 0
                    let digits = name.dropFirst(2).prefix(2)
                    let magHdg = (Double(digits) ?? 0) * 10
                    runways[name] = RunwayInfo(name: name,
                                               threshold: GeoPoint(lat: coordinates[0], lon: coordinates[1]),
                                               elevation: elev, heading: magHdg)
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
    // 9 turn, 11 path terminator, 13 navaid, 14 navaid region, 17 arc radius, 19 distance from navaid,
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
        var found = Array(Set((records[kind.record] ?? []).filter { $0.count > 28 }.map { $0[2] })).sorted()
        if kind == .approach {
            // Garmin GTN Xi offers Visual Approaches for every published runway.
            let visuals = runways.keys.sorted().map { "VIS-" + $0 }
            found.append(contentsOf: visuals)
        }
        return found
    }

    func transitions(_ kind: ProcedureKind, _ name: String) -> [String] {
        if kind == .approach && name.hasPrefix("VIS-") {
            return ["Straight"]
        }
        return Array(Set(rows(kind, name).filter { part(kind, $0) == .transition }.map { $0[3] })).sorted()
    }

    func runwayChoices(_ kind: ProcedureKind, _ name: String) -> [String] {
        if kind == .approach && name.hasPrefix("VIS-") { return [] }
        // Some common routes also differ by runway.
        return Array(Set(rows(kind, name).filter {
            part(kind, $0) == .runway || (kind != .approach && part(kind, $0) == .common && $0[3].hasPrefix("RW"))
        }.map { $0[3] })).sorted()
    }

    /// "R18CY" reads "RNAV Y 18C"; "VIS-RW02" reads "VISUAL RW02".
    static func title(_ name: String) -> String {
        if name.hasPrefix("VIS-") {
            return "VISUAL " + name.dropFirst(4)
        }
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

    /// Generates a Garmin GTN Xi Visual Approach (3.0° glidepath, 5 NM FINAL fix + 3 NM STRGT + runway).
    private func visualLegs(_ name: String, variation: Double) -> [Waypoint] {
        let rwyKey = String(name.dropFirst(4))
        guard let rwy = runways[rwyKey] else { return [] }
        let title = Self.title(name)
        let inboundTrue = normalized(rwy.heading + variation)
        let outboundTrue = normalized(inboundTrue + 180)
        let tch = rwy.elevation + 50
        let fafPoint = rwy.threshold.moved(5.0, course: outboundTrue)
        let final3Point = rwy.threshold.moved(3.0, course: outboundTrue)
        let missedPoint = rwy.threshold.moved(4.0, course: inboundTrue)
        let fafAlt = ((tch + 5.0 * 6076.12 * tan(3.0.radians)) / 100).rounded() * 100
        let final3Alt = ((tch + 3.0 * 6076.12 * tan(3.0.radians)) / 100).rounded() * 100

        var strgtInfo = LegInfo(kind: .approach, name: title)
        strgtInfo.role = .iaf
        strgtInfo.course = rwy.heading
        strgtInfo.service = "VISUAL"
        strgtInfo.altitude = fafAlt
        strgtInfo.altitudeKind = "+"
        strgtInfo.altitudeText = "STRGT at or above \(Int(fafAlt)) ft"

        var fafInfo = LegInfo(kind: .approach, name: title)
        fafInfo.role = .faf
        fafInfo.course = rwy.heading
        fafInfo.service = "VISUAL"
        fafInfo.altitude = final3Alt
        fafInfo.altitudeKind = "+"
        fafInfo.altitudeText = "FINAL at or above \(Int(final3Alt)) ft"

        var mapInfo = LegInfo(kind: .approach, name: title)
        mapInfo.role = .map
        mapInfo.course = rwy.heading
        mapInfo.service = "VISUAL"
        mapInfo.altitude = tch
        mapInfo.glidepath = 3.0

        var missedInfo = LegInfo(kind: .approach, name: title)
        missedInfo.missed = true
        missedInfo.course = rwy.heading
        missedInfo.untilAltitude = rwy.elevation + 1000

        return [
            made("STRGT", fafPoint, strgtInfo),
            made("FINAL", final3Point, fafInfo),
            made(rwyKey, rwy.threshold, mapInfo),
            made("\(Int(rwy.elevation + 1000))FT", missedPoint, missedInfo),
        ]
    }

    /// The waypoints to fly. `variation` is degrees east, for legs that have no fix.
    func legs(_ kind: ProcedureKind, _ name: String, transition: String?, runway: String?,
              database: NavDatabase, variation: Double) -> [Waypoint] {
        if kind == .approach && name.hasPrefix("VIS-") {
            return visualLegs(name, variation: variation)
        }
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
        let isLocalizer = name.first.map { "ILBXS".contains($0) } ?? false

        // Pre-pass: find the localizer frequency & ident so even transition/IAF legs get it.
        var localizer: Int?
        var localizerIdent: String?
        if kind == .approach && isLocalizer {
            for row in selected where !row[13].isEmpty {
                if let freq = database.localizerFrequency(row[13], near: airport.point) {
                    localizer = freq
                    localizerIdent = row[13]
                    break
                }
            }
        }

        var result: [Waypoint] = []
        var missed = false

        for (rowIndex, row) in selected.enumerated() {
            let path = row[11], description = Array(row[8].padding(toLength: 4, withPad: " ", startingAt: 0))
            if description[2] == "M" { missed = true }
            let course = Double(row[20]).map { $0 / 10 }
            var info = LegInfo(kind: kind, name: title)
            info.missed = missed
            if kind == .approach && !missed {
                info.localizer = localizer
                info.localizerIdent = localizerIdent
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

            // Legs with no fix (ARINC 424 path terminators).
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
                } else if ["VI", "CI"].contains(path), let course {
                    // Heading or course to intercept the next leg.
                    info.course = course
                    let nextPt = nextFixPoint(after: rowIndex, in: selected, database: database)
                    let dist = nextPt.map { min(max(from.distance(to: $0) * 0.45, 2.0), 10.0) } ?? 4.0
                    result.append(made("INTC", from.moved(dist, course: course + variation), info))
                } else if ["CD", "VD", "FD"].contains(path), let course {
                    // Course/heading to DME distance.
                    info.course = course
                    let dme = Double(row[19]).map { $0 / 10 } ?? 5.0
                    let anchor = (!row[13].isEmpty ? database.fix(row[13], region: row[14], near: airport.point)?.point : nil) ?? from
                    let pt = anchor.moved(dme, course: course + variation)
                    result.append(made(String(format: "D%.0f", dme), pt, info))
                } else if ["CR", "VR"].contains(path), let course {
                    // Course/heading to radial termination.
                    info.course = course
                    result.append(made("RADL", from.moved(4, course: course + variation), info))
                }
                continue
            }

            let fix: Waypoint
            if row[4].hasPrefix("RW"), let rwy = runways[row[4]] ?? runways[row[4].trimmingCharacters(in: .whitespaces)] {
                fix = Waypoint(ident: rwy.name, type: "F", lat: rwy.threshold.lat, lon: rwy.threshold.lon, region: row[5])
                if info.altitude == nil && rwy.elevation > 0 {
                    info.altitude = rwy.elevation + 50
                }
            } else if let found = database.fix(row[4], region: row[5], near: airport.point) {
                fix = found
            } else {
                continue
            }

            if ["HM", "HF", "HA"].contains(path) {
                // HM holds until told otherwise. HF is a course reversal, flown once. HA holds until altitude.
                if path == "HM", let last = result.indices.last, result[last].ident == fix.ident {
                    result[last].leg?.holdCourse = course
                    result[last].leg?.holdTurn = row[9].isEmpty ? "R" : row[9]
                    continue
                }
                info.holdCourse = course
                info.holdTurn = row[9].isEmpty ? "R" : row[9]
                if path == "HF" { info.holdOnce = true }
                if path == "HA", let altitude { info.untilAltitude = altitude }
            }

            if path == "CF" { info.course = course }
            if path == "PI" {
                info.reversal = course
                info.holdTurn = row[9].isEmpty ? "R" : row[9]
                // Capture the next leg's published inbound course so the 45°/180° turn rejoins accurately.
                if rowIndex + 1 < selected.count, let nextCourse = Double(selected[rowIndex + 1][20]).map({ $0 / 10 }) {
                    info.reversalInbound = nextCourse
                } else if let c = course {
                    info.reversalInbound = normalized(c + (info.holdTurn == "L" ? -135 : 135))
                }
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

            // Arcs (AF DME arc / RF constant-radius turn) become smooth 5° curve segments with fly-by turn anticipation.
            if let start = result.last?.point, path == "AF" || path == "RF" {
                for point in arc(from: start, to: fix.point, row: row, database: database) {
                    var step = LegInfo(kind: kind, name: title)
                    step.missed = missed
                    step.flyOver = false
                    result.append(made("ARC", point, step))
                }
            }

            var waypoint = fix
            waypoint.leg = info
            if let last = result.last, last.ident == fix.ident, last.leg?.untilAltitude == nil {
                var merged = info
                merged.role = info.role ?? last.leg?.role
                merged.course = last.leg?.course ?? info.course
                merged.holdCourse = info.holdCourse ?? last.leg?.holdCourse
                merged.holdTurn = info.holdTurn ?? last.leg?.holdTurn
                merged.holdOnce = info.holdOnce ?? last.leg?.holdOnce
                merged.reversal = info.reversal ?? last.leg?.reversal
                merged.reversalInbound = info.reversalInbound ?? last.leg?.reversalInbound
                result[result.count - 1].leg = merged
            } else {
                result.append(waypoint)
            }
        }
        return result
    }

    private func nextFixPoint(after index: Int, in rows: [[String]], database: NavDatabase) -> GeoPoint? {
        for i in (index + 1)..<rows.count {
            let ident = rows[i][4]
            guard !ident.isEmpty else { continue }
            if ident.hasPrefix("RW"), let rwy = runways[ident] { return rwy.threshold }
            if let found = database.fix(ident, region: rows[i][5], near: airport.point) { return found.point }
        }
        return nil
    }

    private func made(_ ident: String, _ point: GeoPoint, _ info: LegInfo) -> Waypoint {
        Waypoint(ident: ident, type: "F", lat: point.lat, lon: point.lon, region: airport.region, leg: info)
    }

    /// Points every 5° between the two ends of a DME arc (AF) or constant-radius turn (RF).
    private func arc(from: GeoPoint, to: GeoPoint, row: [String], database: NavDatabase) -> [GeoPoint] {
        let right = row[9] == "R"
        let center: GeoPoint
        if row[11] == "AF", let navaid = database.fix(row[13], region: row[14], near: airport.point) {
            center = navaid.point
        } else if row[11] == "RF", row.count > 31, !row[30].isEmpty,
                  let centerFix = database.fix(row[30], region: row[31], near: airport.point) {
            center = centerFix.point
        } else if let radius = Double(row[17]).map({ $0 / 1000 }), radius > 0 {
            let chord = from.distance(to: to)
            let middle = from.moved(chord / 2, course: from.bearing(to: to))
            let across = sqrt(max(radius * radius - chord * chord / 4, 0))
            center = middle.moved(across, course: from.bearing(to: to) + (right ? 90 : -90))
        } else {
            return []
        }
        return Self.arcPoints(from: from, to: to, center: center, right: right, stepDeg: 5.0)
    }

    /// Generates intermediate points along a circular arc from `from` to `to` around `center`.
    static func arcPoints(from: GeoPoint, to: GeoPoint, center: GeoPoint,
                          right: Bool, stepDeg: Double = 5.0) -> [GeoPoint] {
        let first = center.bearing(to: from), last = center.bearing(to: to)
        let sweep = normalized(right ? last - first : first - last)
        guard sweep > stepDeg && sweep < 355 else { return [] }
        let radius = center.distance(to: from), end = center.distance(to: to)
        return stride(from: stepDeg, to: sweep - stepDeg * 0.4, by: stepDeg).map { turned in
            center.moved(radius + (end - radius) * turned / sweep,
                         course: first + (right ? turned : -turned))
        }
    }
}
