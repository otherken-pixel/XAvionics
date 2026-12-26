import Foundation

/// Typed aviation readback requirement (FAA JO 7110.65BB 2-4-3, 3-7-2, AIM 4-4-7).
enum ReadbackItem: Equatable, Hashable, Codable {
    case altitude(Int)
    case expectAltitude(Int)
    case heading(Int)
    case runway(String)       // Canonical: "04", "18L", "20", "36C"
    case holdShort(String)    // Canonical runway designator: "18R", "20"
    case squawk(Int)          // 0...7777
    case frequency(Int)       // kHz: 118000...136995
    case altimeter(Int)       // hundredths inHg: 2992 -> 29.92
    case fix(String)
    case approach(String)
    case keyword(String)

    var displayLabel: String {
        switch self {
        case .altitude(let ft):       return "altitude \(ft)"
        case .expectAltitude(let ft): return "expect \(ft)"
        case .heading(let deg):       return String(format: "heading %03d", deg)
        case .runway(let rwy):        return "runway \(Self.displayRunway(rwy))"
        case .holdShort(let rwy):     return "hold short runway \(Self.displayRunway(rwy))"
        case .squawk(let code):       return String(format: "squawk %04d", code)
        case .frequency(let khz):     return String(format: "%.3f", Double(khz) / 1000.0)
        case .altimeter(let inhg):    return String(format: "altimeter %.2f", Double(inhg) / 100.0)
        case .fix(let ident):         return ident
        case .approach(let name):     return name
        case .keyword(let word):      return word
        }
    }

    /// Canonicalizes "4" -> "04", "RW04" -> "04", "18 left" -> "18L", "04R" -> "04R".
    nonisolated static func canonicalRunway(_ raw: String) -> String {
        var s = raw.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("RUNWAY") { s = String(s.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
        if s.hasPrefix("RWY") { s = String(s.dropFirst(3)).trimmingCharacters(in: .whitespaces) }
        if s.hasPrefix("RW") { s = String(s.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
        s = s.replacingOccurrences(of: "LEFT", with: "L")
            .replacingOccurrences(of: "RIGHT", with: "R")
            .replacingOccurrences(of: "CENTER", with: "C")
            .replacingOccurrences(of: "CENTRE", with: "C")
            .replacingOccurrences(of: " ", with: "")
        let digits = String(s.prefix(while: \.isNumber))
        let rest = String(s.dropFirst(digits.count))
        guard let num = Int(digits), (1...36).contains(num) else { return s }
        let side = rest.first.flatMap { "LCR".contains($0) ? String($0) : nil } ?? ""
        return String(format: "%02d%@", num, side)
    }

    nonisolated static func displayRunway(_ canonical: String) -> String {
        let c = canonicalRunway(canonical)
        if c.hasPrefix("0") { return String(c.dropFirst()) }
        return c
    }
}

/// Extracted typed values from a pilot's spoken/transcribed transmission.
struct ParsedAviationReadback: Equatable {
    var assignedAltitudes: [Int] = []
    var expectedAltitudes: [Int] = []
    var genericAltitudes: [Int] = []
    var headings: [Int] = []
    var runways: [String] = []
    var holdShortRunways: [String] = []
    var squawks: [Int] = []
    var frequenciesKhz: [Int] = []
    var altimetersHundredths: [Int] = []
    var normalizedWords: String = ""
}

extension ATCEngine {
    // MARK: - Typed Aviation Readback Evaluation (Phase 1.6)

    nonisolated static func evaluateTypedReadback(
        spoken: String,
        expected: [ReadbackItem]
    ) -> (matched: [ReadbackItem], missed: [ReadbackItem]) {
        let parsed = parseAviationReadback(spoken)
        let hasBothAltKinds = expected.contains { if case .altitude = $0 { return true }; return false }
            && expected.contains { if case .expectAltitude = $0 { return true }; return false }
        let hasExplicitLabels = !parsed.assignedAltitudes.isEmpty || !parsed.expectedAltitudes.isEmpty

        var matched: [ReadbackItem] = []
        var missed: [ReadbackItem] = []

        for item in expected {
            let ok: Bool
            switch item {
            case .altitude(let ft):
                if hasBothAltKinds && hasExplicitLabels {
                    // When both assigned and expected altitudes are expected and labeled,
                    // an altitude stated after "expect" MUST NOT satisfy the assigned altitude.
                    ok = parsed.assignedAltitudes.contains(ft)
                        || (parsed.assignedAltitudes.isEmpty && parsed.genericAltitudes.contains(ft))
                } else {
                    ok = parsed.assignedAltitudes.contains(ft)
                        || parsed.genericAltitudes.contains(ft)
                        || (!hasBothAltKinds && parsed.expectedAltitudes.contains(ft))
                }

            case .expectAltitude(let ft):
                if hasBothAltKinds && hasExplicitLabels {
                    ok = parsed.expectedAltitudes.contains(ft)
                        || (parsed.expectedAltitudes.isEmpty && parsed.genericAltitudes.contains(ft))
                } else {
                    ok = parsed.expectedAltitudes.contains(ft)
                        || parsed.genericAltitudes.contains(ft)
                }

            case .heading(let deg):
                let target = ((deg % 360) + 360) % 360
                let normalizedTarget = target == 0 ? 360 : target
                ok = parsed.headings.contains { h in
                    let nh = h == 0 ? 360 : h
                    return nh == normalizedTarget
                }

            case .runway(let raw):
                let canon = ReadbackItem.canonicalRunway(raw)
                ok = parsed.runways.contains(canon) || parsed.holdShortRunways.contains(canon)

            case .holdShort(let raw):
                let canon = ReadbackItem.canonicalRunway(raw)
                ok = parsed.holdShortRunways.contains(canon)

            case .squawk(let code):
                ok = parsed.squawks.contains(code)

            case .frequency(let khz):
                // Allow 5 kHz tolerance for 25 kHz / 8.33 kHz rounding (e.g. 132.97 vs 132.975)
                ok = parsed.frequenciesKhz.contains { abs($0 - khz) <= 5 }

            case .altimeter(let hundredths):
                ok = parsed.altimetersHundredths.contains(hundredths)

            case .fix(let ident):
                let needle = ident.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                ok = containsWholePhrase(parsed.normalizedWords, phrase: needle)

            case .approach(let name):
                let needle = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                ok = containsWholePhrase(parsed.normalizedWords, phrase: needle)

            case .keyword(let kw):
                let needle = kw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                ok = containsWholePhrase(parsed.normalizedWords, phrase: needle)
            }

            if ok {
                matched.append(item)
            } else {
                missed.append(item)
            }
        }
        return (matched, missed)
    }

    /// Backwards-compatible keyword entry point backed by the typed parser.
    /// Infers item types from keyword format so "heading 120" cannot satisfy runway "20",
    /// "18L" cannot satisfy "18R", and swapped altitudes are caught.
    nonisolated static func evaluateReadback(
        spoken: String,
        requiredKeywords: [String]
    ) -> (matched: [String], missed: [String]) {
        let items = inferReadbackItems(from: requiredKeywords)
        let eval = evaluateTypedReadback(spoken: spoken, expected: items)

        var remainingMatched = eval.matched
        var matchedStrings: [String] = []
        var missedStrings: [String] = []
        for (kw, item) in zip(requiredKeywords, items) {
            if let idx = remainingMatched.firstIndex(of: item) {
                remainingMatched.remove(at: idx)
                matchedStrings.append(kw)
            } else {
                missedStrings.append(kw)
            }
        }
        return (matchedStrings, missedStrings)
    }

    /// Infers typed `ReadbackItem`s from string keywords used by scenarios and drills.
    nonisolated static func inferReadbackItems(from keywords: [String]) -> [ReadbackItem] {
        var sawAssignedAlt = false
        return keywords.map { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let upper = trimmed.uppercased()

            // Frequency: "120.050", "118.3", "132.97"
            if let dot = trimmed.firstIndex(of: "."),
               let mhz = Double(trimmed),
               (118.0...137.0).contains(mhz),
               trimmed[trimmed.startIndex..<dot].count == 3 {
                return .frequency(Int((mhz * 1000.0).rounded()))
            }

            // Altimeter: "29.92", "30.14"
            if let dot = trimmed.firstIndex(of: "."),
               let inhg = Double(trimmed),
               (27.5...31.5).contains(inhg),
               trimmed[trimmed.startIndex..<dot].count == 2 {
                return .altimeter(Int((inhg * 100.0).rounded()))
            }

            // Runway with optional side: "04", "4", "20", "18L", "36C", "RW04"
            let strippedRwy = upper.hasPrefix("RWY") ? String(upper.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                : (upper.hasPrefix("RW") ? String(upper.dropFirst(2)) : upper)
            if isRunwayToken(strippedRwy) {
                return .runway(ReadbackItem.canonicalRunway(strippedRwy))
            }

            // Heading: exactly 3 digits in 001...360 (e.g. "030", "270", "360")
            if trimmed.count == 3, trimmed.allSatisfy(\.isNumber),
               let val = Int(trimmed), (1...360).contains(val) {
                return .heading(val)
            }

            // 4-digit squawk vs altitude
            if trimmed.allSatisfy(\.isNumber), let val = Int(trimmed) {
                // Leading zero 4-digit number (e.g. "0421", "0527") is always a squawk
                if trimmed.count == 4 && trimmed.hasPrefix("0") {
                    return .squawk(val)
                }
                // Altitude: >= 1000 and multiple of 100 (e.g. 1500, 3000, 6000, 10000, 14000)
                if val >= 1000 && val <= 45000 && val % 100 == 0 {
                    if !sawAssignedAlt {
                        sawAssignedAlt = true
                        return .altitude(val)
                    } else {
                        return .expectAltitude(val)
                    }
                }
                // 4-digit octal squawk (e.g. "4512", "7600")
                if trimmed.count == 4 && trimmed.allSatisfy({ "01234567".contains($0) }) {
                    return .squawk(val)
                }
            }

            return .keyword(trimmed)
        }
    }

    // MARK: - Aviation Speech Parser

    nonisolated static func parseAviationReadback(_ raw: String) -> ParsedAviationReadback {
        var result = ParsedAviationReadback()
        let tokens = tokenize(raw)
        result.normalizedWords = tokens.joined(separator: " ")

        var i = 0
        while i < tokens.count {
            let tok = tokens[i]

            // 1. "hold short [of] [runway] <rwy>"
            if tok == "hold", i + 1 < tokens.count, tokens[i + 1] == "short" {
                var j = i + 2
                if j < tokens.count && tokens[j] == "of" { j += 1 }
                if j < tokens.count && (tokens[j] == "runway" || tokens[j] == "rwy") { j += 1 }
                if let (rwy, consumed) = parseRunway(tokens, startingAt: j) {
                    result.holdShortRunways.append(rwy)
                    result.runways.append(rwy)
                    i = j + consumed
                    continue
                }
                i += 2
                continue
            }

            // 2. "runway <rwy>" / "rwy <rwy>"
            if tok == "runway" || tok == "rwy" {
                if let (rwy, consumed) = parseRunway(tokens, startingAt: i + 1) {
                    result.runways.append(rwy)
                    i = i + 1 + consumed
                    continue
                }
                i += 1
                continue
            }

            // 3. "heading <hdg>" / "hdg <hdg>" / "turn [left|right] [heading] <hdg>"
            if tok == "heading" || tok == "hdg" {
                if let (hdg, consumed) = parseHeading(tokens, startingAt: i + 1) {
                    result.headings.append(hdg)
                    i = i + 1 + consumed
                    continue
                }
                i += 1
                continue
            }
            if tok == "turn", i + 1 < tokens.count {
                var j = i + 1
                if j < tokens.count && (tokens[j] == "left" || tokens[j] == "right") { j += 1 }
                if j < tokens.count && tokens[j] == "to" { j += 1 }
                if j < tokens.count && (tokens[j] == "heading" || tokens[j] == "hdg") { j += 1 }
                if j > i + 1, let (hdg, consumed) = parseHeading(tokens, startingAt: j) {
                    result.headings.append(hdg)
                    i = j + consumed
                    continue
                }
            }

            // 4. "squawk / squawking / transponder / beacon <code4>"
            if tok == "squawk" || tok == "squawking" || tok == "transponder" || tok == "beacon" {
                var j = i + 1
                if j < tokens.count && tokens[j] == "code" { j += 1 }
                if let (code, consumed) = parseSquawk(tokens, startingAt: j) {
                    result.squawks.append(code)
                    i = j + consumed
                    continue
                }
                i += 1
                continue
            }

            // 5. "altimeter <29.92>"
            if tok == "altimeter" || tok == "baro" {
                if let (altim, consumed) = parseAltimeter(tokens, startingAt: i + 1) {
                    result.altimetersHundredths.append(altim)
                    i = i + 1 + consumed
                    continue
                }
                i += 1
                continue
            }

            // 6. "flight level <FL>" (e.g. "flight level one eight zero" -> 18000)
            if tok == "flight", i + 1 < tokens.count, tokens[i + 1] == "level" {
                if let (fl, consumed) = parseFlightLevel(tokens, startingAt: i + 2) {
                    let prev = previousCue(tokens, before: i)
                    if prev == .expect {
                        result.expectedAltitudes.append(fl)
                    } else if prev == .assigned {
                        result.assignedAltitudes.append(fl)
                    } else {
                        result.genericAltitudes.append(fl)
                    }
                    i = i + 2 + consumed
                    continue
                }
            }

            // 7. VHF Frequency (explicit cue or decimal/point pattern 118.0..136.995)
            if let (freqKhz, consumed) = parseFrequency(tokens, startingAt: i) {
                result.frequenciesKhz.append(freqKhz)
                i += consumed
                continue
            }

            // 8. Bare Altimeter decimal (e.g. "29.92", "30.14" without the word "altimeter")
            if let (altim, consumed) = parseBareAltimeterDecimal(tokens, startingAt: i) {
                result.altimetersHundredths.append(altim)
                i += consumed
                continue
            }

            // 9. Explicit altitude cue ("expect ...", "maintain ...", "climb ...", "descend ...", "level ...")
            if tok == "expect" {
                if let (alt, consumed) = parseAltitudeAfterCue(tokens, startingAt: i + 1) {
                    result.expectedAltitudes.append(alt)
                    i = i + 1 + consumed
                    continue
                }
            }
            if ["maintain", "climb", "climbing", "descend", "descending", "level", "altitude"].contains(tok) {
                var j = i + 1
                while j < tokens.count && ["and", "to", "at", "maintain", "through", "for"].contains(tokens[j]) {
                    j += 1
                }
                if let (alt, consumed) = parseAltitude(tokens, startingAt: j) {
                    result.assignedAltitudes.append(alt)
                    i = j + consumed
                    continue
                }
            }

            // 10. Standalone compound altitude ("one thousand five hundred", "one zero thousand", "3000")
            if let (alt, consumed) = parseAltitude(tokens, startingAt: i) {
                result.genericAltitudes.append(alt)
                i += consumed
                continue
            }

            // 11. Standalone 4-digit octal squawk (not matched above)
            if let (sqk, consumed) = parseStandaloneSquawk(tokens, startingAt: i) {
                result.squawks.append(sqk)
                i += consumed
                continue
            }

            // 12. Standalone 3-digit radial/heading after "radial" or "on"
            if tok == "radial", i > 0 {
                // radial precedes the word "radial" ("240 radial")
            }

            i += 1
        }

        // Also capture "<3-digit> radial" as heading/radial value
        for idx in 1..<tokens.count where tokens[idx] == "radial" {
            let start = max(0, idx - 3)
            for s in start..<idx {
                if let (hdg, consumed) = parseHeading(tokens, startingAt: s), s + consumed == idx {
                    result.headings.append(hdg)
                    break
                }
            }
        }

        return result
    }

    // MARK: - Aviation Text Normalization (Preserves Prepositions "to" / "for")

    /// Normalizes punctuation and phonetic number words without turning "to" or "for" into digits.
    nonisolated static func normalizeAviationSpeech(_ raw: String) -> String {
        tokenize(raw).joined(separator: " ")
    }

    // MARK: - Tokenization & Numeric Parsers

    private enum AltitudeCue { case none, assigned, expect }

    private nonisolated static let singleDigitWords: [String: Int] = [
        "zero": 0, "oh": 0,
        "one": 1,
        "two": 2,
        "three": 3, "tree": 3,
        "four": 4, "fower": 4,
        "five": 5, "fife": 5,
        "six": 6,
        "seven": 7,
        "eight": 8, "ait": 8,
        "nine": 9, "niner": 9
    ]

    private nonisolated static let teenAndTensWords: [String: Int] = [
        "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14,
        "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19,
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50,
        "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90
    ]

    private nonisolated static func tokenize(_ raw: String) -> [String] {
        // Strip thousands commas inside numbers ("3,000" -> "3000") before splitting
        var s = raw.lowercased()
        let chars = Array(s)
        var cleaned = ""
        cleaned.reserveCapacity(chars.count)
        for idx in chars.indices {
            let c = chars[idx]
            if c == ",", idx > 0, idx + 1 < chars.count, chars[idx - 1].isNumber, chars[idx + 1].isNumber {
                continue
            }
            if c == "-" || c == "/" || c == "," || c == ";" || c == ":" || c == "?" || c == "!" {
                cleaned.append(" ")
            } else if c == "." {
                // Keep decimal points between digits ("120.05", "29.92"), strip sentence periods
                if idx > 0, idx + 1 < chars.count, chars[idx - 1].isNumber, chars[idx + 1].isNumber {
                    cleaned.append(".")
                } else {
                    cleaned.append(" ")
                }
            } else {
                cleaned.append(c)
            }
        }
        return cleaned.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private nonisolated static func digitValue(_ token: String) -> Int? {
        if let v = singleDigitWords[token] { return v }
        if token.count == 1, let v = Int(token) { return v }
        return nil
    }

    /// Reads 1..maxDigits single digits (spoken words or numeric characters) as a digit string.
    private nonisolated static func readDigitRun(
        _ tokens: [String],
        startingAt idx: Int,
        maxDigits: Int
    ) -> (digits: String, consumed: Int)? {
        var digits = ""
        var i = idx
        while i < tokens.count && digits.count < maxDigits {
            let t = tokens[i]
            if let d = singleDigitWords[t] {
                digits.append(String(d))
                i += 1
            } else if t.allSatisfy(\.isNumber) && !t.isEmpty && digits.count + t.count <= maxDigits {
                digits.append(t)
                i += 1
            } else {
                break
            }
        }
        guard !digits.isEmpty else { return nil }
        return (digits, i - idx)
    }

    /// Parses a small number (1..99) such as "three", "one zero" (10), "twelve", "twenty five".
    private nonisolated static func parseSmallCount(_ tokens: [String], startingAt idx: Int) -> (value: Int, consumed: Int)? {
        guard idx < tokens.count else { return nil }
        let t = tokens[idx]

        // Numeric literal "10", "3", "15"
        if t.allSatisfy(\.isNumber), let v = Int(t), (1...99).contains(v) {
            return (v, 1)
        }
        // Teens & tens: "ten", "twelve", "twenty [five]"
        if let v = teenAndTensWords[t] {
            if v >= 20 && v % 10 == 0, idx + 1 < tokens.count, let ones = singleDigitWords[tokens[idx + 1]], ones > 0 {
                return (v + ones, 2)
            }
            return (v, 1)
        }
        // Spoken two-digit count before "thousand" / "hundred": "one zero" -> 10, "one two" -> 12
        if let d1 = singleDigitWords[t] {
            if idx + 1 < tokens.count, let d2 = singleDigitWords[tokens[idx + 1]], d1 >= 1 && d1 <= 4 {
                // Only combine into 2 digits when followed by "thousand" or "hundred"
                if idx + 2 < tokens.count && (tokens[idx + 2] == "thousand" || tokens[idx + 2] == "hundred") {
                    return (d1 * 10 + d2, 2)
                }
            }
            return (d1, 1)
        }
        return nil
    }

    /// Parses aviation altitudes:
    /// "one thousand five hundred" -> 1500
    /// "one zero thousand" -> 10000
    /// "fifteen hundred" -> 1500
    /// "3000" -> 3000
    private nonisolated static func parseAltitude(_ tokens: [String], startingAt idx: Int) -> (value: Int, consumed: Int)? {
        guard idx < tokens.count else { return nil }
        let t = tokens[idx]

        // Direct numeric altitude: 500...45000 multiple of 100
        if t.allSatisfy(\.isNumber), !t.hasPrefix("0"), let v = Int(t),
           v >= 500, v <= 45000, v % 100 == 0 {
            return (v, 1)
        }

        // Compound spoken: "<count> thousand [<count> hundred]" or "<count> hundred"
        guard let (first, c1) = parseSmallCount(tokens, startingAt: idx) else { return nil }
        let afterFirst = idx + c1
        guard afterFirst < tokens.count else { return nil }

        if tokens[afterFirst] == "thousand" {
            var total = first * 1000
            var consumed = c1 + 1
            // Optional "<d> hundred" (e.g. "one thousand five hundred" -> 1500)
            let hStart = idx + consumed
            if hStart + 1 < tokens.count,
               let (hCount, hc) = parseSmallCount(tokens, startingAt: hStart),
               hCount >= 1 && hCount <= 9,
               hStart + hc < tokens.count && tokens[hStart + hc] == "hundred" {
                total += hCount * 100
                consumed += hc + 1
            }
            if total >= 500 && total <= 45000 {
                return (total, consumed)
            }
        } else if tokens[afterFirst] == "hundred" {
            let total = first * 100
            if total >= 500 && total <= 9900 {
                return (total, c1 + 1)
            }
        }
        return nil
    }

    private nonisolated static func parseAltitudeAfterCue(_ tokens: [String], startingAt idx: Int) -> (value: Int, consumed: Int)? {
        var j = idx
        while j < tokens.count && ["to", "climb", "descend", "maintain", "altitude", "at"].contains(tokens[j]) {
            j += 1
        }
        if j + 1 < tokens.count && tokens[j] == "flight" && tokens[j + 1] == "level" {
            if let (fl, c) = parseFlightLevel(tokens, startingAt: j + 2) {
                return (fl, (j - idx) + 2 + c)
            }
        }
        guard let (alt, c) = parseAltitude(tokens, startingAt: j) else { return nil }
        return (alt, (j - idx) + c)
    }

    private nonisolated static func parseFlightLevel(_ tokens: [String], startingAt idx: Int) -> (value: Int, consumed: Int)? {
        guard let (digits, consumed) = readDigitRun(tokens, startingAt: idx, maxDigits: 3),
              digits.count == 3, let fl = Int(digits), (180...600).contains(fl) else {
            return nil
        }
        return (fl * 100, consumed)
    }

    private nonisolated static func parseHeading(_ tokens: [String], startingAt idx: Int) -> (value: Int, consumed: Int)? {
        guard idx < tokens.count else { return nil }
        let t = tokens[idx]
        if t.allSatisfy(\.isNumber), let v = Int(t), (0...360).contains(v) {
            return (v == 0 ? 360 : v, 1)
        }
        guard let (digits, consumed) = readDigitRun(tokens, startingAt: idx, maxDigits: 3),
              digits.count == 3, let v = Int(digits), (0...360).contains(v) else {
            return nil
        }
        return (v == 0 ? 360 : v, consumed)
    }

    private nonisolated static func parseRunway(_ tokens: [String], startingAt idx: Int) -> (value: String, consumed: Int)? {
        guard idx < tokens.count else { return nil }
        let t = tokens[idx].uppercased()

        // Single token like "18L", "04", "4", "36C"
        if isRunwayToken(t) {
            var consumed = 1
            var suffix = ""
            if !t.last!.isLetter, idx + 1 < tokens.count {
                if let side = runwaySide(tokens[idx + 1]) {
                    suffix = side
                    consumed += 1
                }
            }
            return (ReadbackItem.canonicalRunway(t + suffix), consumed)
        }

        // Spoken digits: "four", "zero four", "one eight left", "three six center"
        guard let (digits, dConsumed) = readDigitRun(tokens, startingAt: idx, maxDigits: 2),
              let num = Int(digits), (1...36).contains(num) else {
            return nil
        }
        var consumed = dConsumed
        var side = ""
        if idx + consumed < tokens.count, let s = runwaySide(tokens[idx + consumed]) {
            side = s
            consumed += 1
        }
        return (String(format: "%02d%@", num, side), consumed)
    }

    private nonisolated static func runwaySide(_ token: String) -> String? {
        switch token.lowercased() {
        case "left", "l":            return "L"
        case "right", "r":           return "R"
        case "center", "centre", "c": return "C"
        default:                     return nil
        }
    }

    private nonisolated static func parseSquawk(_ tokens: [String], startingAt idx: Int) -> (value: Int, consumed: Int)? {
        guard let (digits, consumed) = readDigitRun(tokens, startingAt: idx, maxDigits: 4),
              digits.count == 4, digits.allSatisfy({ "01234567".contains($0) }),
              let code = Int(digits) else {
            return nil
        }
        return (code, consumed)
    }

    private nonisolated static func parseStandaloneSquawk(_ tokens: [String], startingAt idx: Int) -> (value: Int, consumed: Int)? {
        guard idx < tokens.count else { return nil }
        let t = tokens[idx]
        // Single 4-digit octal token not an altitude multiple of 100 (unless leading 0)
        if t.count == 4, t.allSatisfy({ "01234567".contains($0) }), let code = Int(t) {
            if t.hasPrefix("0") || code % 100 != 0 {
                return (code, 1)
            }
        }
        // Spoken 4 single octal digit words not followed by "point"/"thousand"/"hundred"
        if singleDigitWords[t] != nil,
           let (digits, consumed) = readDigitRun(tokens, startingAt: idx, maxDigits: 4),
           consumed >= 2, digits.count == 4,
           digits.allSatisfy({ "01234567".contains($0) }),
           let code = Int(digits) {
            let nextTok = (idx + consumed < tokens.count) ? tokens[idx + consumed] : ""
            if nextTok != "point" && nextTok != "decimal" && nextTok != "thousand" && nextTok != "hundred" {
                return (code, consumed)
            }
        }
        return nil
    }

    private nonisolated static func parseFrequency(_ tokens: [String], startingAt idx: Int) -> (khz: Int, consumed: Int)? {
        guard idx < tokens.count else { return nil }
        let t = tokens[idx]

        // Literal decimal: "120.05", "120.050", "118.3"
        if t.contains("."), let mhz = Double(t), (118.0...136.995).contains(mhz) {
            return (Int((mhz * 1000.0).rounded()), 1)
        }

        // Spoken decimal: "one two zero point zero five [zero]" or "120 point 05"
        guard let (whole, wConsumed) = readDigitRun(tokens, startingAt: idx, maxDigits: 3),
              whole.count == 3, let wholeNum = Int(whole), (118...136).contains(wholeNum) else {
            return nil
        }
        let pointIdx = idx + wConsumed
        guard pointIdx < tokens.count,
              tokens[pointIdx] == "point" || tokens[pointIdx] == "decimal" else {
            return nil
        }
        guard let (frac, fConsumed) = readDigitRun(tokens, startingAt: pointIdx + 1, maxDigits: 3),
              !frac.isEmpty else {
            return nil
        }
        let paddedFrac = frac.padding(toLength: 3, withPad: "0", startingAt: 0)
        guard let fracKhz = Int(paddedFrac) else { return nil }
        let khz = wholeNum * 1000 + fracKhz
        guard (118000...136995).contains(khz) else { return nil }
        return (khz, wConsumed + 1 + fConsumed)
    }

    private nonisolated static func parseAltimeter(_ tokens: [String], startingAt idx: Int) -> (hundredths: Int, consumed: Int)? {
        guard idx < tokens.count else { return nil }
        if let (val, c) = parseBareAltimeterDecimal(tokens, startingAt: idx) {
            return (val, c)
        }
        // Spoken 4 digits without point: "two niner niner two" -> 2992
        if let (digits, consumed) = readDigitRun(tokens, startingAt: idx, maxDigits: 4),
           digits.count == 4, let v = Int(digits), (2750...3150).contains(v) {
            return (v, consumed)
        }
        // Spoken with point: "two niner point niner two"
        if let (whole, wC) = readDigitRun(tokens, startingAt: idx, maxDigits: 2),
           whole.count == 2, let w = Int(whole), (27...31).contains(w),
           idx + wC < tokens.count,
           tokens[idx + wC] == "point" || tokens[idx + wC] == "decimal",
           let (frac, fC) = readDigitRun(tokens, startingAt: idx + wC + 1, maxDigits: 2),
           frac.count == 2, let f = Int(frac) {
            let v = w * 100 + f
            if (2750...3150).contains(v) {
                return (v, wC + 1 + fC)
            }
        }
        return nil
    }

    private nonisolated static func parseBareAltimeterDecimal(_ tokens: [String], startingAt idx: Int) -> (hundredths: Int, consumed: Int)? {
        guard idx < tokens.count else { return nil }
        let t = tokens[idx]
        if t.contains("."), let val = Double(t), (27.50...31.50).contains(val) {
            return (Int((val * 100.0).rounded()), 1)
        }
        return nil
    }

    private nonisolated static func previousCue(_ tokens: [String], before idx: Int) -> AltitudeCue {
        let lo = max(0, idx - 3)
        for j in stride(from: idx - 1, through: lo, by: -1) {
            if tokens[j] == "expect" { return .expect }
            if ["maintain", "climb", "climbing", "descend", "descending", "level"].contains(tokens[j]) {
                return .assigned
            }
        }
        return .none
    }

    private nonisolated static func isRunwayToken(_ upper: String) -> Bool {
        guard !upper.isEmpty, upper.count <= 3 else { return false }
        let digits = String(upper.prefix(while: \.isNumber))
        let rest = String(upper.dropFirst(digits.count))
        guard (1...2).contains(digits.count), let num = Int(digits), (1...36).contains(num) else {
            return false
        }
        return rest.isEmpty || (rest.count == 1 && "LCR".contains(rest))
    }

    private nonisolated static func containsWholePhrase(_ normalized: String, phrase: String) -> Bool {
        guard !phrase.isEmpty else { return false }
        let hay = " \(normalized) "
        let needle = " \(phrase) "
        if hay.contains(needle) { return true }
        // Allow prefix-stem match for common aviation verbs ("land"/"landing", "cleared")
        if !phrase.contains(" "), phrase.count >= 4 {
            return normalized.split(separator: " ").contains { $0.hasPrefix(phrase) }
        }
        return false
    }
}
