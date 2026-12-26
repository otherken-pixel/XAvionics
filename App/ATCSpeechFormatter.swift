import Foundation

/// Deterministic FAA Order JO 7110.65BB Paragraph 2-4-17 spoken number & facility name formatter.
/// Applied before TTS in every voice (Gemini TTS and offline AVSpeechSynthesizer, Spec Phase 5).
enum ATCSpeechFormatter {
    private static let digitWord: [Character: String] = [
        "0": "zero", "1": "one", "2": "two", "3": "three", "4": "four",
        "5": "five", "6": "six", "7": "seven", "8": "eight", "9": "niner"
    ]

    /// Formats a 3-digit heading per 2-4-17h: 10 -> "zero one zero", 270 -> "two seven zero".
    static func spokenHeading(_ deg: Int) -> String {
        let h = IFRControllerDirector.normalizeHeading(Double(deg))
        return speakDigits(String(format: "%03d", h))
    }

    /// Formats a VHF frequency in kHz per 2-4-17 (omits trailing hundredths/thousandths zeros):
    /// 120050 -> "one two zero point zero five", 118300 -> "one one eight point three".
    static func spokenFrequency(khz: Int) -> String {
        let whole = khz / 1000
        var frac = String(format: "%03d", khz % 1000)
        while frac.count > 1 && frac.hasSuffix("0") {
            frac.removeLast()
        }
        return "\(speakDigits(String(whole))) point \(speakDigits(frac))"
    }

    /// Formats a runway designator per 2-4-17j (no leading zero on single-digit runways):
    /// "04" -> "four", "18L" -> "one eight left", "36C" -> "three six center".
    static func spokenRunway(_ raw: String) -> String {
        let canon = ReadbackItem.canonicalRunway(raw)
        let digits = String(canon.prefix(while: \.isNumber))
        let side = String(canon.dropFirst(digits.count))
        let num = Int(digits) ?? 0
        let spokenNum = num < 10 ? speakDigits(String(num)) : speakDigits(digits)
        let sideWord: String
        switch side {
        case "L": sideWord = " left"
        case "R": sideWord = " right"
        case "C": sideWord = " center"
        default:  sideWord = ""
        }
        return spokenNum + sideWord
    }

    /// Formats a 4-digit altimeter per 2-4-17: 29.92 -> "two niner niner two".
    static func spokenAltimeter(_ inHg: Double) -> String {
        let hundredths = Int((inHg * 100.0).rounded())
        return speakDigits(String(format: "%04d", hundredths))
    }

    /// Formats a 4-digit squawk code: 421 -> "zero four two one".
    static func spokenSquawk(_ code: Int) -> String {
        speakDigits(String(format: "%04d", code))
    }

    /// Formats an altitude per 2-4-17:
    /// 10000 -> "one zero thousand", 5500 -> "five thousand five hundred", 18000 -> "flight level one eight zero".
    static func spokenAltitude(_ ft: Int) -> String {
        if ft >= 18_000 {
            let fl = ft / 100
            return "flight level \(speakDigits(String(format: "%03d", fl)))"
        }
        let thousands = ft / 1000
        let hundreds = (ft % 1000) / 100
        var parts: [String] = []
        if thousands > 0 {
            parts.append("\(speakDigits(String(thousands))) thousand")
        }
        if hundreds > 0 {
            parts.append("\(speakDigits(String(hundreds))) hundred")
        }
        if parts.isEmpty {
            return speakDigits(String(ft))
        }
        return parts.joined(separator: " ")
    }

    /// Applies 7110.65BB 2-4-17 number pronunciation across a full controller transmission string
    /// for TTS playback without altering display transcript readability.
    static func formatForSpeech(_ text: String) -> String {
        var out = text

        // 1. Headings: "heading 010" / "heading 270"
        out = replaceRegex(in: out, pattern: #"(?i)\bheading\s+(\d{1,3})\b"#) { groups in
            guard let deg = Int(groups[1]) else { return groups[0] }
            return "heading \(spokenHeading(deg))"
        }

        // 2. Frequencies: "120.050" / "118.300" / "120.05"
        out = replaceRegex(in: out, pattern: #"\b(1[123]\d)\.(\d{1,3})\b"#) { groups in
            guard let whole = Int(groups[1]) else { return groups[0] }
            let fracPadded = groups[2].padding(toLength: 3, withPad: "0", startingAt: 0)
            guard let frac = Int(fracPadded) else { return groups[0] }
            let khz = whole * 1000 + frac
            guard (118000...136995).contains(khz) else { return groups[0] }
            return spokenFrequency(khz: khz)
        }

        // 3. Altimeter: "altimeter 29.92" / "altimeter 30.14"
        out = replaceRegex(in: out, pattern: #"(?i)\baltimeter\s+(2[789]|3[01])\.(\d{2})\b"#) { groups in
            let digits = groups[1] + groups[2]
            return "altimeter \(speakDigits(digits))"
        }

        // 4. Squawk: "squawk 4512" / "squawk 0421"
        out = replaceRegex(in: out, pattern: #"(?i)\bsquawk\s+(\d{4})\b"#) { groups in
            return "squawk \(speakDigits(groups[1]))"
        }

        // 5. Runways: "runway 04", "runway 18L", "runway 36C"
        out = replaceRegex(in: out, pattern: #"(?i)\brunway\s+(\d{1,2}[LCRlcr]?)\b"#) { groups in
            return "runway \(spokenRunway(groups[1]))"
        }

        // 6. Altitudes after maintain/expect/at/level/below/above: "maintain 10000" / "maintain 5,500"
        out = replaceRegex(in: out, pattern: #"(?i)\b(maintain|expect|above|below|level|at)\s+(\d{1,2},?\d{3})\b"#) { groups in
            let clean = groups[2].replacingOccurrences(of: ",", with: "")
            guard let alt = Int(clean), alt >= 1000, alt <= 45000, alt % 100 == 0 else { return groups[0] }
            return "\(groups[1]) \(spokenAltitude(alt))"
        }

        return out
    }

    /// Formats a human-readable spoken facility name from `AirportBook.Entry` (Spec Phase 5):
    /// e.g. KGSP + "tower" -> "Greenville-Spartanburg Tower" (never "KGSP TWR").
    static func spokenFacilityName(
        airportIdent: String,
        airportName: String?,
        role: String,
        radioLabel: String = ""
    ) -> String {
        let roleTitle: String
        switch role.lowercased() {
        case "atis":      roleTitle = "ATIS"
        case "clearance": roleTitle = "Clearance"
        case "ground":    roleTitle = "Ground"
        case "tower":     roleTitle = "Tower"
        case "departure": roleTitle = "Departure"
        case "approach":  roleTitle = "Approach"
        case "ctaf":      roleTitle = "Traffic"
        default:          roleTitle = "Center"
        }

        // If the airport name is present, clean boilerplate words ("Intl", "Regional", "Field", etc.)
        if let rawName = airportName, !rawName.trimmingCharacters(in: .whitespaces).isEmpty {
            let cleanName = cleanAirportName(rawName)
            // For TRACON Approach/Departure, prefer real TRACON label if it names a different regional facility (e.g. "Charlotte Approach", "Greer Approach")
            let trimmedLabel = radioLabel.trimmingCharacters(in: .whitespaces)
            if (role == "approach" || role == "departure") && !trimmedLabel.isEmpty {
                let expanded = expandFacilityAbbrev(trimmedLabel, fallbackRole: roleTitle)
                let bareRoles: Set<String> = ["approach", "departure", "tower", "ground", "clearance", "center"]
                if !bareRoles.contains(expanded.lowercased()) && !expanded.uppercased().contains(airportIdent.uppercased()) {
                    return expanded
                }
            }
            return "\(cleanName) \(roleTitle)"
        }

        if !radioLabel.isEmpty {
            return expandFacilityAbbrev(radioLabel, fallbackRole: roleTitle)
        }
        return "\(airportIdent) \(roleTitle)"
    }

    static func cleanAirportName(_ raw: String) -> String {
        // Common airport suffixes stripped for natural FAA radio names
        let dropWords: Set<String> = [
            "INTL", "INTERNATIONAL", "AIRPORT", "REGIONAL", "REGL", "MUNICIPAL", "MUNI",
            "EXECUTIVE", "EXEC", "MEMORIAL", "FIELD", "COUNTY", "CO", "AFB", "NAS"
        ]
        let words = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        var kept: [String] = []
        for w in words {
            if dropWords.contains(w.uppercased()) { continue }
            kept.append(w)
            if kept.count == 2 { break }
        }
        if kept.isEmpty { return raw }
        // Join classic hyphenated regional names like "Greenville Spartanburg" -> "Greenville-Spartanburg"
        if kept.count == 2 && kept[0].caseInsensitiveCompare("Greenville") == .orderedSame && kept[1].caseInsensitiveCompare("Spartanburg") == .orderedSame {
            return "Greenville-Spartanburg"
        }
        return kept.joined(separator: " ")
    }

    private static func expandFacilityAbbrev(_ label: String, fallbackRole: String) -> String {
        var s = label
        let replacements: [(String, String)] = [
            (#"(?i)\bAPP/DEP\b"#, fallbackRole),
            (#"(?i)\bAPCH/DEP\b"#, fallbackRole),
            (#"(?i)\bAPP\b"#, "Approach"),
            (#"(?i)\bAPCH\b"#, "Approach"),
            (#"(?i)\bDEP\b"#, "Departure"),
            (#"(?i)\bTWR\b"#, "Tower"),
            (#"(?i)\bGND\b"#, "Ground"),
            (#"(?i)\bCLNC\b"#, "Clearance"),
            (#"(?i)\bCNTR\b"#, "Center")
        ]
        for (pattern, full) in replacements {
            s = s.replacingOccurrences(of: pattern, with: full, options: .regularExpression)
        }
        // Title-case ALL CAPS labels from apt.dat (e.g. "CHARLOTTE Approach" -> "Charlotte Approach")
        let words = s.split(whereSeparator: \.isWhitespace).map { w -> String in
            let str = String(w)
            if str == str.uppercased() && str.count > 2 && str != "ATIS" && str != "CTAF" && str != "TRACON" {
                return str.capitalized
            }
            return str
        }
        let joined = words.joined(separator: " ")
        if joined.lowercased().contains(fallbackRole.lowercased()) {
            return joined
        }
        return "\(joined) \(fallbackRole)"
    }

    private static func speakDigits(_ s: String) -> String {
        s.map { digitWord[$0] ?? String($0) }.joined(separator: " ")
    }

    private static func replaceRegex(in text: String, pattern: String, transform: ([String]) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var result = text
        for match in matches.reversed() {
            var groups: [String] = []
            for idx in 0..<match.numberOfRanges {
                let r = match.range(at: idx)
                groups.append(r.location != NSNotFound ? ns.substring(with: r) : "")
            }
            let replacement = transform(groups)
            if let swiftRange = Range(match.range, in: result) {
                result.replaceSubrange(swiftRange, with: replacement)
            }
        }
        return result
    }
}
