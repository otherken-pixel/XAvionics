import Foundation

/// Airport names and frequencies, made by tools/build_airports.py.
struct AirportBook: Sendable {
    struct Radio: Hashable, Sendable {
        let code: String   // TWR, GND, ATIS...
        let khz: Int
    }

    struct Entry: Sendable {
        let name: String
        let radios: [Radio]
    }

    var entries: [String: Entry] = [:]

    static func load() -> AirportBook {
        var book = AirportBook()
        guard let url = Bundle.main.url(forResource: "airports", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return book }
        for line in text.split(separator: "\n") {
            let f = line.split(separator: "|", omittingEmptySubsequences: false)
            guard f.count == 3 else { continue }
            let radios = f[2].split(separator: ",").compactMap { pair -> Radio? in
                let p = pair.split(separator: ":")
                guard p.count == 2, let khz = Int(p[1]) else { return nil }
                return Radio(code: String(p[0]), khz: khz)
            }
            book.entries[String(f[0])] = Entry(name: String(f[1]), radios: radios)
        }
        return book
    }

    /// "KGSP TWR" for a frequency in use at one of these airports, nearest first.
    func station(_ khz: Int, at airports: [String]) -> String {
        for ident in airports {
            // 8.33 kHz and 25 kHz spellings of one channel differ by a few kHz.
            if let radio = entries[ident]?.radios.first(where: { abs($0.khz - khz) < 6 }) {
                return "\(ident) \(radio.code)"
            }
        }
        return ""
    }
}
