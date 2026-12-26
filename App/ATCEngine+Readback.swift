import Foundation

extension ATCEngine {
    // MARK: - Aviation Readback Normalization & Scoring

    nonisolated static func evaluateReadback(spoken: String, requiredKeywords: [String]) -> (matched: [String], missed: [String]) {
        let norm = normalizeAviationSpeech(spoken)
        let normDigits = digitsOnly(norm)
        var matched: [String] = []
        var missed: [String] = []
        for kw in requiredKeywords {
            let target = normalizeAviationSpeech(kw)
            let targetDigits = digitsOnly(target)
            let hitText = !target.isEmpty && norm.contains(target)
            let hitDigits = !targetDigits.isEmpty && normDigits.contains(targetDigits)
            // Also match frequencies with trailing zero omitted ("120.05" matches "120.050")
            let trimmedTarget = targetDigits.hasSuffix("0") && targetDigits.count >= 5 ? String(targetDigits.dropLast()) : targetDigits
            let hitTrimmedFreq = !trimmedTarget.isEmpty && trimmedTarget.count >= 4 && normDigits.contains(trimmedTarget)
            if hitText || hitDigits || hitTrimmedFreq {
                matched.append(kw)
            } else {
                missed.append(kw)
            }
        }
        return (matched, missed)
    }

    nonisolated static func normalizeAviationSpeech(_ raw: String) -> String {
        let wordMap: [String: String] = [
            "zero": "0", "oh": "0", "one": "1", "two": "2", "to": "2", "too": "2",
            "three": "3", "tree": "3", "four": "4", "for": "4", "five": "5", "fife": "5",
            "six": "6", "seven": "7", "eight": "8", "nine": "9", "niner": "9",
            "thousand": "000", "hundred": "00", "point": ".", "decimal": "."
        ]
        var cleaned = raw.lowercased()
            .replacingOccurrences(of: ",", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        let tokens = cleaned.split(separator: " ").map { tok -> String in
            let s = String(tok)
            return wordMap[s] ?? s
        }
        cleaned = tokens.joined(separator: " ")
        var compact = ""
        let arr = Array(cleaned)
        for i in arr.indices {
            if arr[i] == " ", i > 0, i + 1 < arr.count, arr[i - 1].isNumber, arr[i + 1].isNumber {
                continue
            }
            compact.append(arr[i])
        }
        return compact
    }

    private nonisolated static func digitsOnly(_ s: String) -> String {
        String(s.filter(\.isNumber))
    }
}
