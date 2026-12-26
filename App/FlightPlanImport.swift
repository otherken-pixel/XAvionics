import Foundation

/// A flight plan received from ForeFlight (Wi-Fi, Universal Clipboard, or .fpl/.gpx AirDrop).
struct ImportedFlightPlan: Identifiable, Codable, Equatable {
    let id: UUID
    let name: String
    let source: String
    let receivedAt: Date
    let rawRoute: String
    let waypoints: [Waypoint]
    let warnings: [String]

    init(id: UUID = UUID(), name: String, source: String, receivedAt: Date = Date(),
         rawRoute: String, waypoints: [Waypoint], warnings: [String] = []) {
        self.id = id
        self.name = name
        self.source = source
        self.receivedAt = receivedAt
        self.rawRoute = rawRoute
        self.waypoints = waypoints
        self.warnings = warnings
    }

    var totalDistanceNM: Double {
        guard waypoints.count >= 2 else { return 0 }
        var total = 0.0
        for i in 1..<waypoints.count {
            total += waypoints[i - 1].point.distance(to: waypoints[i].point)
        }
        return total
    }

    var summaryRoute: String {
        waypoints.map(\.ident).joined(separator: " ")
    }
}

/// Parses ForeFlight route strings, `foreflightmobile://` links, Garmin `.fpl` XML, and `.gpx` files
/// against our X-Plane AIRAC NavDatabase, Airways, and CIFP Procedures.
enum FlightPlanImport {
    static let maxInputBytes = 256_000
    static let maxTokens = 250
    static let maxWaypoints = 200

    // MARK: - Unified Entry Points

    static func parse(text: String, source: String, database: NavDatabase,
                      near: GeoPoint?, variation: Double) -> ImportedFlightPlan? {
        guard text.utf8.count <= maxInputBytes else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. X-Plane .fms format (v3 or v1100)
        if trimmed.hasPrefix("I\n") || trimmed.hasPrefix("I\r\n") || trimmed.hasPrefix("A\n") || trimmed.contains("1100 Version") || trimmed.contains("3 version") {
            if let fms = parseXPlaneFMS(trimmed, source: source, database: database, near: near) {
                return fms
            }
        }

        // 2. XML formats (.fpl or .gpx)
        if trimmed.hasPrefix("<?xml") || trimmed.contains("<flight-plan") || trimmed.contains("<gpx") {
            if let data = trimmed.data(using: .utf8) {
                return parseXML(data: data, source: source, database: database, near: near)
            }
        }

        // 2. ForeFlight deep link (foreflightmobile://maps/search?q=KUZA+CLT+V20+RDU)
        if trimmed.lowercased().hasPrefix("foreflightmobile://"),
           let comps = URLComponents(string: trimmed),
           let q = comps.queryItems?.first(where: { $0.name == "q" })?.value {
            return parseRouteString(q, source: source, database: database, near: near, variation: variation)
        }

        // 3. Plain ForeFlight / ATC route string
        return parseRouteString(trimmed, source: source, database: database, near: near, variation: variation)
    }

    static func parse(fileURL: URL, database: NavDatabase,
                      near: GeoPoint?, variation: Double) -> ImportedFlightPlan? {
        let accessed = fileURL.startAccessingSecurityScopedResource()
        defer { if accessed { fileURL.stopAccessingSecurityScopedResource() } }
        if let fileSize = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           fileSize > maxInputBytes {
            return nil
        }
        guard let data = try? Data(contentsOf: fileURL), data.count <= maxInputBytes else { return nil }
        let ext = fileURL.pathExtension.lowercased()
        let label = ext == "fpl" ? "Garmin .fpl" : ext == "gpx" ? "ForeFlight GPX" : ext == "fms" ? "X-Plane .fms" : fileURL.lastPathComponent
        if ext == "fms" {
            let text = String(decoding: data, as: UTF8.self)
            return parseXPlaneFMS(text, source: label, database: database, near: near)
        }
        if ext == "fpl" || ext == "gpx" || ext == "xml" {
            return parseXML(data: data, source: label, database: database, near: near)
        }
        let text = String(decoding: data, as: UTF8.self)
        return parse(text: text, source: label, database: database, near: near, variation: variation)
    }

    // MARK: - Smart Clipboard Heuristic

    /// Returns true only when clipboard text looks unmistakably like an aviation flight plan
    /// (prevents false-positive popups when copying normal emails, URLs, or code).
    static func looksLikeFlightPlan(_ raw: String, database: NavDatabase) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 4000 else { return false }

        if trimmed.contains("<flight-plan") || trimmed.contains("<gpx") { return true }
        if trimmed.lowercased().hasPrefix("foreflightmobile://maps/search") { return true }

        // Route strings are short, single-line (or 2-line ForeFlight copy), no sentence punctuation.
        guard trimmed.count <= 320 else { return false }
        let clean = stripRoutePrefix(trimmed)
        let rawTokens = clean.split { $0.isWhitespace || $0 == "," || $0 == ">" }.map(String.init)
        guard rawTokens.count >= 2, rawTokens.count <= 40 else { return false }

        // Reject prose containing lowercase words (except explicit "dct" or "direct").
        for tok in rawTokens {
            let hasLower = tok.contains { $0.isLowercase }
            if hasLower && tok.lowercased() != "dct" && tok.lowercased() != "direct" {
                return false
            }
        }

        var resolvedCount = 0
        var airportCount = 0
        for (idx, tok) in rawTokens.enumerated() {
            let (base, _) = splitAltitudeTag(tok.uppercased())
            if base == "DCT" || base == "DIRECT" || isAirwayName(base) { continue }
            if base.contains(".") {
                // SID.TRANS / TRANS.STAR syntax
                let parts = base.split(separator: ".")
                if parts.count == 2 && parts.allSatisfy({ $0.count >= 2 && $0.count <= 7 }) {
                    resolvedCount += 1
                    continue
                }
            }
            if parseLatLon(base) != nil {
                resolvedCount += 1
                continue
            }
            let isEndpoint = idx == 0 || idx == rawTokens.count - 1
            if let wp = resolveIdent(base, isEndpoint: isEndpoint, database: database, near: nil) {
                resolvedCount += 1
                if wp.type == "A" { airportCount += 1 }
            } else {
                // Allow at most 1 unknown token if route has multiple known fixes; reject prose/garbage.
                if base.count > 10 || base.contains("HTTP") || base.contains("WWW") { return false }
            }
        }

        // Must resolve at least 2 real waypoints and at least half of all non-keyword tokens.
        let nonKeywords = rawTokens.filter {
            let b = splitAltitudeTag($0.uppercased()).0
            return b != "DCT" && b != "DIRECT" && !isAirwayName(b)
        }.count
        guard nonKeywords >= 2 else { return false }
        return resolvedCount >= 2 && (airportCount >= 1 || resolvedCount >= 3)
            && Double(resolvedCount) / Double(nonKeywords) >= 0.65
    }

    // MARK: - Route String Parser

    static func parseRouteString(_ raw: String, source: String, database: NavDatabase,
                                 near: GeoPoint?, variation: Double) -> ImportedFlightPlan? {
        guard raw.utf8.count <= maxInputBytes else { return nil }
        let cleaned = stripRoutePrefix(raw)
        let allTokens = cleaned
            .split { $0.isWhitespace || $0 == "," || $0 == ">" }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ";|")) }
            .filter { !$0.isEmpty }
        guard !allTokens.isEmpty else { return nil }

        var warnings: [String] = []
        let tokens: [String]
        if allTokens.count > maxTokens {
            tokens = Array(allTokens.prefix(maxTokens))
            warnings.append("Route truncated to \(maxTokens) tokens")
        } else {
            tokens = allTokens
        }

        // Pre-resolve destination airport if the last token is an airport (helps STAR & proximity lookup).
        let firstAirport = tokens.first.flatMap {
            resolveIdent(splitAltitudeTag($0.uppercased()).0, isEndpoint: true, database: database, near: near)
        }
        let lastAirport = tokens.count > 1 ? tokens.last.flatMap {
            resolveIdent(splitAltitudeTag($0.uppercased()).0, isEndpoint: true, database: database, near: firstAirport?.point ?? near)
        } : nil

        var result: [Waypoint] = []
        var index = 0

        while index < tokens.count && result.count < maxWaypoints {
            let rawToken = tokens[index].uppercased()
            let (token, altFt) = splitAltitudeTag(rawToken)
            let isFirst = index == 0
            let isLast = index == tokens.count - 1
            let anchor = result.last?.point ?? firstAirport?.point ?? near

            if token == "DCT" || token == "DIRECT" {
                index += 1
                continue
            }

            // 1. Airway expansion: <prev> <AIRWAY> <exit>
            if isAirwayName(token), let entry = result.last, index + 1 < tokens.count {
                let (nextIdent, nextAlt) = splitAltitudeTag(tokens[index + 1].uppercased())
                if let expanded = expandAirway(token, from: entry, toIdent: nextIdent, database: database) {
                    var chain = expanded
                    if let nextAlt, !chain.isEmpty {
                        chain[chain.count - 1].target = nextAlt
                    }
                    result.append(contentsOf: chain)
                    index += 2
                    continue
                } else {
                    warnings.append("Airway \(token) → \(nextIdent) could not be expanded; using direct")
                    index += 1
                    continue
                }
            }

            // 2. SID / STAR notation: NAME.TRANS or TRANS.NAME (or bare SID/STAR right after/before airport)
            if token.contains(".") {
                let parts = token.split(separator: ".").map(String.init)
                if parts.count == 2 {
                    if let dep = firstAirport, dep.type == "A", index <= 2,
                       let sidLegs = resolveProcedure(kind: .departure, a: parts[0], b: parts[1],
                                                      airport: dep, database: database, variation: variation) {
                        appendUnique(&result, sidLegs)
                        index += 1
                        continue
                    }
                    if let dest = lastAirport, dest.type == "A", index >= tokens.count - 3,
                       let starLegs = resolveProcedure(kind: .arrival, a: parts[0], b: parts[1],
                                                       airport: dest, database: database, variation: variation) {
                        appendUnique(&result, starLegs)
                        index += 1
                        continue
                    }
                }
            } else if !isFirst && !isLast {
                // Bare SID or STAR name (e.g. `KCLT KILNS4 SPA ...` or `... SPA JONZE2 KCLT`)
                if index == 1, let dep = firstAirport, dep.type == "A",
                   let nextTok = tokens.indices.contains(index + 1) ? splitAltitudeTag(tokens[index + 1].uppercased()).0 : nil,
                   let sidLegs = resolveProcedure(kind: .departure, a: token, b: nextTok,
                                                  airport: dep, database: database, variation: variation) {
                    appendUnique(&result, sidLegs)
                    index += 2
                    continue
                }
                if index == tokens.count - 2, let dest = lastAirport, dest.type == "A",
                   let prevIdent = result.last?.ident,
                   let starLegs = resolveProcedure(kind: .arrival, a: prevIdent, b: token,
                                                   airport: dest, database: database, variation: variation) {
                    appendUnique(&result, starLegs)
                    index += 1
                    continue
                }
            }

            // 3. Lat / Lon coordinate waypoint
            if let coord = parseLatLon(token) {
                var wp = Waypoint(ident: shortCoordIdent(coord), type: "U", lat: coord.lat, lon: coord.lon, region: "")
                wp.target = altFt
                result.append(wp)
                index += 1
                continue
            }

            // 4. Fix / Radial / Distance (FRD), e.g., CLT090015 (VOR CLT, 090° mag, 15 NM)
            if let frd = parseFRD(token, database: database, near: anchor, variation: variation) {
                var wp = frd
                wp.target = altFt
                result.append(wp)
                index += 1
                continue
            }

            // 5. Standard waypoint lookup (Airport, VOR, NDB, Fix)
            if var wp = resolveIdent(token, isEndpoint: isFirst || isLast, database: database, near: anchor) {
                wp.target = altFt
                if result.last?.ident != wp.ident || (result.last?.point.distance(to: wp.point) ?? 99) > 0.5 {
                    result.append(wp)
                }
            } else {
                warnings.append("Unrecognized token: \(rawToken)")
            }
            index += 1
        }

        if result.count > maxWaypoints {
            result = Array(result.prefix(maxWaypoints))
            warnings.append("Route truncated to \(maxWaypoints) waypoints")
        }
        guard !result.isEmpty else { return nil }
        let title = makeTitle(waypoints: result, fallback: cleaned)
        return ImportedFlightPlan(name: title, source: source, rawRoute: cleaned,
                                  waypoints: result, warnings: warnings)
    }

    // MARK: - Garmin .fpl & GPX XML Parser

    static func parseXML(data: Data, source: String, database: NavDatabase, near: GeoPoint?) -> ImportedFlightPlan? {
        guard data.count <= maxInputBytes else { return nil }
        let delegate = FlightPlanXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else { return nil }

        var waypoints: [Waypoint] = []
        var warnings: [String] = []
        var anchor = near

        // Prefer explicit route points; fall back to standalone waypoints/table.
        let rawPoints = delegate.routePoints.isEmpty ? delegate.tablePoints : delegate.routePoints
        for pt in rawPoints {
            if waypoints.count >= maxWaypoints {
                warnings.append("Route truncated to \(maxWaypoints) waypoints")
                break
            }
            let ident = pt.ident.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let coord = (pt.lat != nil && pt.lon != nil) ? GeoPoint(lat: pt.lat!, lon: pt.lon!) : nil

            if !ident.isEmpty,
               let match = database.find(ident, near: coord ?? anchor).first,
               (coord == nil || match.point.distance(to: coord!) < 5.0) {
                var wp = match
                if let alt = pt.altFt, alt > 0 { wp.target = alt }
                waypoints.append(wp)
                anchor = wp.point
            } else if let coord {
                let name = ident.isEmpty ? shortCoordIdent(coord) : String(ident.prefix(8))
                let type = pt.typeCode ?? "U"
                var wp = Waypoint(ident: name, type: type, lat: coord.lat, lon: coord.lon, region: "")
                if let alt = pt.altFt, alt > 0 { wp.target = alt }
                waypoints.append(wp)
                anchor = coord
            } else if !ident.isEmpty {
                warnings.append("Waypoint \(ident) not found in database")
            }
        }

        guard !waypoints.isEmpty else { return nil }
        let name = delegate.routeName?.isEmpty == false
            ? delegate.routeName!
            : makeTitle(waypoints: waypoints, fallback: source)
        let routeStr = foreflightRouteString(from: waypoints)
        return ImportedFlightPlan(name: name, source: source, rawRoute: routeStr,
                                  waypoints: waypoints, warnings: warnings)
    }

    // MARK: - Reverse Sync (Panel -> ForeFlight)

    /// Formats a clean ForeFlight route string, collapsing airway fixes back into `ENTRY AIRWAY EXIT`.
    static func foreflightRouteString(from plan: [Waypoint]) -> String {
        let enroute = plan.filter { !($0.leg?.missed ?? false) && !($0.leg?.vectors ?? false) }
        guard !enroute.isEmpty else { return "" }

        var tokens: [String] = []
        var i = 0
        while i < enroute.count {
            let wp = enroute[i]
            if let airway = wp.airway, !airway.isEmpty {
                // Skip intermediate fixes on the same airway and emit `AIRWAY EXIT`.
                var j = i
                while j + 1 < enroute.count && enroute[j + 1].airway == airway {
                    j += 1
                }
                tokens.append(airway)
                tokens.append(enroute[j].ident)
                i = j + 1
            } else {
                var tok = wp.type == "U"
                    ? String(format: "%.4f/%.4f", wp.lat, wp.lon)
                    : wp.ident
                if let target = wp.target, wp.leg == nil {
                    tok += String(format: "/A%03d", Int((target / 100).rounded()))
                }
                if tokens.last != tok { tokens.append(tok) }
                i += 1
            }
        }
        return tokens.joined(separator: " ")
    }

    /// Deep-link URL that opens the route directly inside ForeFlight on iPhone/iPad.
    static func foreflightURL(from plan: [Waypoint]) -> String? {
        let route = foreflightRouteString(from: plan)
        guard !route.isEmpty else { return nil }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=")
        let encoded = route.addingPercentEncoding(withAllowedCharacters: allowed) ?? route
        return "foreflightmobile://maps/search?q=\(encoded)"
    }

    // MARK: - Private Helpers

    private static func stripRoutePrefix(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["FF:", "FPL:", "ROUTE:"] {
            if s.uppercased().hasPrefix(prefix) {
                s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        return s
    }

    private static func splitAltitudeTag(_ token: String) -> (String, Double?) {
        // Supports: CLT/A060, CLT/F080, CLT/060, CLT@6000
        if let at = token.firstIndex(of: "@") {
            let base = String(token[..<at])
            let rhs = String(token[token.index(after: at)...])
            return (base, parseAltitudeFeet(rhs))
        }
        if let slash = token.firstIndex(of: "/") {
            let lhs = String(token[..<slash])
            let rhs = String(token[token.index(after: slash)...])
            // Do not split lat/lon like 3500N/08100W or 35.21/-80.94
            if lhs.last == "N" || lhs.last == "S" || Double(lhs) != nil {
                return (token, nil)
            }
            if let alt = parseAltitudeFeet(rhs) {
                return (lhs, alt)
            }
        }
        return (token, nil)
    }

    private static func parseAltitudeFeet(_ raw: String) -> Double? {
        var s = raw.uppercased()
        if s.hasPrefix("F") || s.hasPrefix("A") || s.hasPrefix("FL") {
            while s.first == "F" || s.first == "L" || s.first == "A" { s.removeFirst() }
            if let val = Double(s), val > 0 { return val * 100 }
            return nil
        }
        if let val = Double(s), val > 0 {
            return val < 600 ? val * 100 : val
        }
        return nil
    }

    private static func isAirwayName(_ token: String) -> Bool {
        guard token.count >= 2, token.count <= 6 else { return false }
        let prefixes = ["V", "J", "T", "Q", "A", "B", "G", "R", "M", "L", "N", "P", "Y", "Z", "UL", "UM", "UN", "UP", "UT", "UZ"]
        for p in prefixes where token.hasPrefix(p) {
            let rest = token.dropFirst(p.count)
            if !rest.isEmpty && rest.allSatisfy(\.isNumber) { return true }
        }
        return false
    }

    private static func expandAirway(_ name: String, from entry: Waypoint, toIdent: String,
                                     database: NavDatabase) -> [Waypoint]? {
        let graph = Airways.through(entry)
        let exits = graph.exits(name, from: entry)
        guard let path = exits.first(where: { $0.last?.ident == toIdent }) else { return nil }
        var out: [Waypoint] = []
        var anchor = entry.point
        for fix in path {
            guard var wp = database.fix(fix.ident, region: fix.region, near: anchor) else { return nil }
            wp.airway = name
            out.append(wp)
            anchor = wp.point
        }
        return out
    }

    private static func resolveProcedure(kind: ProcedureKind, a: String, b: String,
                                         airport: Waypoint, database: NavDatabase,
                                         variation: Double) -> [Waypoint]? {
        guard let procs = database.procedures(for: airport) else { return nil }
        let names = Set(procs.names(kind))

        let procName: String
        let transName: String?
        if names.contains(a) {
            procName = a
            transName = procs.transitions(kind, a).contains(b) ? b : nil
        } else if names.contains(b) {
            procName = b
            transName = procs.transitions(kind, b).contains(a) ? a : nil
        } else {
            return nil
        }

        let runway = procs.runwayChoices(kind, procName).first
        let legs = procs.legs(kind, procName, transition: transName, runway: runway,
                              database: database, variation: variation)
        return legs.isEmpty ? nil : legs
    }

    private static func resolveIdent(_ token: String, isEndpoint: Bool,
                                     database: NavDatabase, near: GeoPoint?) -> Waypoint? {
        let exact = database.find(token, near: near)
        if isEndpoint {
            if let apt = exact.first(where: { $0.type == "A" }) { return apt }
            // ForeFlight allows 3-letter US FAA airport IDs (e.g. UZA -> KUZA, CLT -> KCLT).
            if token.count == 3 {
                let kMatches = database.find("K" + token, near: near)
                if let apt = kMatches.first(where: { $0.type == "A" }) { return apt }
            }
        }
        if let best = exact.first { return best }
        if token.count == 3 {
            let kMatches = database.find("K" + token, near: near)
            if let apt = kMatches.first(where: { $0.type == "A" }) { return apt }
        }
        return nil
    }

    /// Parses ForeFlight coordinate tokens: `3500N/08100W`, `351230N/0805615W`, `35.21/-80.94`.
    private static func parseLatLon(_ token: String) -> GeoPoint? {
        let parts = token.split(separator: "/").map(String.init)
        guard parts.count == 2 else { return nil }
        if let lat = Double(parts[0]), let lon = Double(parts[1]),
           abs(lat) <= 90, abs(lon) <= 180 {
            return GeoPoint(lat: lat, lon: lon)
        }
        guard let lat = parseDMS(parts[0], positive: "N", negative: "S"),
              let lon = parseDMS(parts[1], positive: "E", negative: "W"),
              abs(lat) <= 90, abs(lon) <= 180 else { return nil }
        return GeoPoint(lat: lat, lon: lon)
    }

    private static func parseDMS(_ raw: String, positive: Character, negative: Character) -> Double? {
        var s = raw
        var sign = 1.0
        if let last = s.last, last == positive || last == negative {
            sign = last == negative ? -1.0 : 1.0
            s.removeLast()
        } else if let first = s.first, first == positive || first == negative {
            sign = first == negative ? -1.0 : 1.0
            s.removeFirst()
        } else {
            return nil
        }
        if let decimal = Double(s), s.contains(".") { return sign * decimal }
        guard s.allSatisfy(\.isNumber) else { return nil }
        let degDigits = (positive == "N") ? 2 : 3
        guard s.count >= degDigits + 2 else { return nil }
        let d = Double(s.prefix(degDigits)) ?? 0
        let rest = s.dropFirst(degDigits)
        let m = Double(rest.prefix(2)) ?? 0
        let secStr = rest.dropFirst(2)
        let sec = secStr.isEmpty ? 0 : (Double(secStr) ?? 0)
        return sign * (d + m / 60.0 + sec / 3600.0)
    }

    /// Parses Fix/Radial/Distance (e.g. `CLT090015` = CLT 090°M at 15 NM).
    private static func parseFRD(_ token: String, database: NavDatabase,
                                 near: GeoPoint?, variation: Double) -> Waypoint? {
        guard token.count >= 8, token.count <= 11 else { return nil }
        let suffix = token.suffix(6)
        guard suffix.allSatisfy(\.isNumber) else { return nil }
        let ident = String(token.dropLast(6))
        guard ident.count >= 2, ident.count <= 5,
              let radial = Double(suffix.prefix(3)),
              let dist = Double(suffix.suffix(3)),
              radial <= 360, dist > 0, dist <= 500,
              let ref = database.find(ident, near: near).first else { return nil }
        let pt = ref.point.moved(dist, course: normalized(radial + variation))
        return Waypoint(ident: String(token.prefix(9)), type: "U", lat: pt.lat, lon: pt.lon, region: "")
    }

    private static func shortCoordIdent(_ point: GeoPoint) -> String {
        let ns = point.lat >= 0 ? "N" : "S"
        let ew = point.lon >= 0 ? "E" : "W"
        return String(format: "%02d%@%03d%@", Int(abs(point.lat).rounded()), ns, Int(abs(point.lon).rounded()), ew)
    }

    private static func appendUnique(_ target: inout [Waypoint], _ legs: [Waypoint]) {
        for wp in legs {
            if target.last?.ident == wp.ident && (target.last?.point.distance(to: wp.point) ?? 99) < 0.5 {
                continue
            }
            target.append(wp)
        }
    }

    private static func makeTitle(waypoints: [Waypoint], fallback: String) -> String {
        if let first = waypoints.first?.ident, let last = waypoints.last?.ident, waypoints.count >= 2 {
            return "\(first) – \(last)"
        }
        return String(fallback.prefix(24))
    }

    // MARK: - X-Plane v1100 .fms Export & Import

    /// Exports a flight plan in X-Plane 12 v1100 `.fms` format (`Output/FMS plans/*.fms`).
    static func xplaneFMSString(from waypoints: [Waypoint], cycle: String = "2601") -> String {
        let enroute = waypoints.filter { $0.leg?.missed != true }
        var lines: [String] = [
            "I",
            "1100 Version",
            "CYCLE \(cycle)"
        ]
        if let dep = enroute.first, dep.type == "A" {
            lines.append("ADEP \(dep.ident)")
        }
        if let dest = enroute.last, dest.type == "A", enroute.count > 1 {
            lines.append("ADES \(dest.ident)")
        }
        lines.append("NUMENR \(enroute.count)")
        for (idx, wp) in enroute.enumerated() {
            let xpType: Int
            switch wp.type {
            case "A": xpType = 1
            case "N": xpType = 2
            case "V": xpType = 3
            case "F": xpType = 11
            default:  xpType = 28
            }
            let special: String
            if idx == 0 && wp.type == "A" {
                special = "ADEP"
            } else if idx == enroute.count - 1 && wp.type == "A" {
                special = "ADES"
            } else {
                special = "DRCT"
            }
            let alt = wp.target ?? wp.leg?.altitude ?? 0
            lines.append(String(format: "%d %@ %@ %.6f %.6f %.6f",
                                xpType, wp.ident, special, alt, wp.lat, wp.lon))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Parses an X-Plane v3 or v1100 `.fms` flight plan string.
    static func parseXPlaneFMS(_ text: String, source: String, database: NavDatabase,
                               near: GeoPoint?) -> ImportedFlightPlan? {
        guard text.utf8.count <= maxInputBytes else { return nil }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        var waypoints: [Waypoint] = []

        for line in lines {
            if waypoints.count >= maxWaypoints { break }
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count >= 5, let xpType = Int(parts[0]),
                  [1, 2, 3, 11, 28].contains(xpType) else { continue }
            let ident = parts[1].uppercased()
            // v1100: type ident special alt lat lon (6 fields); v3: type ident alt lat lon (5 fields)
            let (altStr, latStr, lonStr): (String, String, String)
            if parts.count >= 6, Double(parts[3]) != nil, Double(parts[4]) != nil, Double(parts[5]) != nil {
                (altStr, latStr, lonStr) = (parts[3], parts[4], parts[5])
            } else if Double(parts[2]) != nil, Double(parts[3]) != nil, Double(parts[4]) != nil {
                (altStr, latStr, lonStr) = (parts[2], parts[3], parts[4])
            } else {
                continue
            }
            guard let lat = Double(latStr), let lon = Double(lonStr),
                  abs(lat) <= 90, abs(lon) <= 180, (lat != 0 || lon != 0) else { continue }
            let alt = Double(altStr) ?? 0
            let coord = GeoPoint(lat: lat, lon: lon)
            let typeCode: String = switch xpType {
            case 1: "A"
            case 2: "N"
            case 3: "V"
            case 11: "F"
            default: "U"
            }

            if !ident.isEmpty && ident != "----",
               let match = database.find(ident, near: coord).first,
               match.point.distance(to: coord) < 5.0 {
                var wp = match
                if alt > 0 { wp.target = alt }
                waypoints.append(wp)
            } else {
                var wp = Waypoint(ident: ident.isEmpty ? shortCoordIdent(coord) : ident,
                                  type: typeCode, lat: lat, lon: lon, region: "")
                if alt > 0 { wp.target = alt }
                waypoints.append(wp)
            }
        }

        guard !waypoints.isEmpty else { return nil }
        let routeStr = waypoints.map(\.ident).joined(separator: " ")
        return ImportedFlightPlan(name: makeTitle(waypoints: waypoints, fallback: routeStr),
                                  source: source, rawRoute: routeStr, waypoints: waypoints)
    }
}

// MARK: - XML Delegate (Garmin .fpl & ForeFlight .gpx)

private final class FlightPlanXMLDelegate: NSObject, XMLParserDelegate {
    struct RawPoint {
        var ident = ""
        var lat: Double?
        var lon: Double?
        var altFt: Double?
        var typeCode: String?
    }

    var routeName: String?
    var tablePoints: [RawPoint] = []
    var routePoints: [RawPoint] = []

    private var waypointTable: [String: RawPoint] = [:]
    private var currentPoint: RawPoint?
    private var currentText = ""
    private var inRoute = false
    private var inWaypointTable = false

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        let el = elementName.lowercased()
        currentText = ""

        switch el {
        case "waypoint-table":
            inWaypointTable = true
        case "route", "rte":
            inRoute = true
        case "waypoint":
            if inWaypointTable { currentPoint = RawPoint() }
        case "route-point":
            if inRoute { currentPoint = RawPoint() }
        case "rtept", "wpt":
            var pt = RawPoint()
            pt.lat = attributeDict["lat"].flatMap(Double.init)
            pt.lon = attributeDict["lon"].flatMap(Double.init)
            currentPoint = pt
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        let el = elementName.lowercased()
        let val = currentText.trimmingCharacters(in: .whitespacesAndNewlines)

        if var pt = currentPoint {
            switch el {
            case "identifier", "waypoint-identifier", "name":
                if !val.isEmpty { pt.ident = val }
            case "lat":
                pt.lat = Double(val)
            case "lon":
                pt.lon = Double(val)
            case "ele", "elevation":
                // GPX <ele> is meters; convert to feet.
                if let m = Double(val) { pt.altFt = m * 3.28084 }
            case "type":
                switch val.uppercased() {
                case "AIRPORT": pt.typeCode = "A"
                case "VOR": pt.typeCode = "V"
                case "NDB": pt.typeCode = "N"
                case "INT", "INTERSECTION": pt.typeCode = "F"
                default: pt.typeCode = "U"
                }
            default:
                break
            }
            currentPoint = pt
        } else if el == "route-name" || (inRoute && el == "name") {
            if !val.isEmpty { routeName = val }
        }

        switch el {
        case "waypoint":
            if let pt = currentPoint {
                if !pt.ident.isEmpty, waypointTable.count < FlightPlanImport.maxWaypoints {
                    waypointTable[pt.ident.uppercased()] = pt
                }
                if tablePoints.count < FlightPlanImport.maxWaypoints {
                    tablePoints.append(pt)
                }
            }
            currentPoint = nil
        case "route-point":
            if var pt = currentPoint {
                if let looked = waypointTable[pt.ident.uppercased()] {
                    pt.lat = pt.lat ?? looked.lat
                    pt.lon = pt.lon ?? looked.lon
                    pt.typeCode = pt.typeCode ?? looked.typeCode
                }
                if routePoints.count < FlightPlanImport.maxWaypoints {
                    routePoints.append(pt)
                }
            }
            currentPoint = nil
        case "rtept":
            if let pt = currentPoint, routePoints.count < FlightPlanImport.maxWaypoints {
                routePoints.append(pt)
            }
            currentPoint = nil
        case "wpt":
            if let pt = currentPoint, tablePoints.count < FlightPlanImport.maxWaypoints {
                tablePoints.append(pt)
            }
            currentPoint = nil
        case "waypoint-table":
            inWaypointTable = false
        case "route", "rte":
            inRoute = false
        default:
            break
        }
    }
}
