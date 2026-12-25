import Foundation

/// The surface weather a station's ATIS gives, from its METAR or the training scenario.
struct StationWeather: Equatable {
    /// Magnetic, as ATIS and controllers give it. nil when variable or calm.
    var windDirMag: Int?
    var windSpeedKt: Int
    var gustKt: Int?
    var altimeterInHg: Double
    var visibilitySM: String?
    var sky: String?
    var tempC: Int?
    var dewpointC: Int?

    /// Reads a METAR. `variation` is degrees east, to turn its true wind into a magnetic one.
    init?(metar: String, variation: Double) {
        // Remarks repeat some groups with other meanings.
        let body = metar.components(separatedBy: " RMK").first ?? metar
        let groups = body.split(separator: " ").map(String.init)
        guard let altimeter = groups.lazy.compactMap(Self.altimeter).first else { return nil }
        altimeterInHg = altimeter
        windSpeedKt = 0

        var layers: [String] = []
        for (index, group) in groups.enumerated() {
            if group.hasSuffix("KT"), group.count >= 7 {
                let parts = group.dropLast(2).split(separator: "G")
                guard let first = parts.first, let speed = Int(first.dropFirst(3)) else { continue }
                windSpeedKt = speed
                gustKt = parts.count > 1 ? Int(parts[1]) : nil
                if speed > 0, let direction = Double(first.prefix(3)) {
                    // To the nearest ten degrees, as ATIS gives it.
                    let magnetic = Int((normalized(direction - variation) / 10).rounded()) * 10
                    windDirMag = magnetic == 0 ? 360 : magnetic
                }
            } else if group.hasSuffix("SM"), visibilitySM == nil {
                var text = String(group.dropLast(2)).replacingOccurrences(of: "M", with: "less than ")
                // "1 1/2SM" comes as two groups.
                if text.contains("/"), index > 0, groups[index - 1].count == 1, Int(groups[index - 1]) != nil {
                    text = "\(groups[index - 1]) \(text)"
                }
                visibilitySM = text
            } else if let layer = Self.layer(group) {
                layers.append(layer)
            } else if let (temperature, dewpoint) = Self.temperatures(group) {
                tempC = temperature
                dewpointC = dewpoint
            }
        }
        sky = layers.isEmpty ? nil : layers.joined(separator: ", ")
    }

    init(_ weather: SimWeather) {
        windDirMag = weather.windSpeedKt < 1 ? nil : Int(weather.windDirectionMag.rounded())
        windSpeedKt = Int(weather.windSpeedKt.rounded())
        gustKt = weather.windGustKt.map { Int($0.rounded()) }
        altimeterInHg = weather.altimeterInHg
        visibilitySM = weather.visibilitySM >= 10 ? "10" : String(format: "%g", weather.visibilitySM)
        sky = weather.skyCondition
        tempC = weather.tempC
        dewpointC = weather.dewpointC
    }

    /// What the aircraft measures, when there is nothing better. It never falls back to the pilot's own
    /// altimeter setting: reading that back would confirm a wrong one.
    init(windDirMag: Int?, windSpeedKt: Int, altimeterInHg: Double) {
        self.windDirMag = windSpeedKt < 1 ? nil : windDirMag
        self.windSpeedKt = windSpeedKt
        self.altimeterInHg = altimeterInHg
    }

    /// The report of each station in a reply from the weather service, with or without a leading "METAR".
    static func reports(in text: String) -> [String: String] {
        var found: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let groups = line.split(separator: " ").drop { $0 == "METAR" || $0 == "SPECI" || $0 == "COR" }
            guard let ident = groups.first.map(String.init), found[ident] == nil else { continue }
            found[ident] = groups.joined(separator: " ")
        }
        return found
    }

    var windText: String {
        if windSpeedKt == 0 { return "Wind calm" }
        let gust = gustKt.map { ", gusts \($0)" } ?? ""
        return "Wind \(windDirMag.map { String(format: "%03d", $0) } ?? "variable") at \(windSpeedKt)\(gust)"
    }

    func atisText(ident: String, letter: String, runway: String?) -> String {
        var parts = ["\(ident) automated terminal information \(letter)", windText]
        if let visibilitySM { parts.append("Visibility \(visibilitySM)") }
        if let sky { parts.append("Sky condition \(sky)") }
        if let tempC {
            parts.append("Temperature \(tempC)" + (dewpointC.map { ", dewpoint \($0)" } ?? ""))
        }
        parts.append(String(format: "Altimeter %.2f", altimeterInHg))
        if let runway { parts.append("Landing and departing runway \(runway)") }
        parts.append("Advise on initial contact you have information \(letter)")
        return parts.joined(separator: ". ") + "."
    }

    private static func altimeter(_ group: String) -> Double? {
        guard group.count == 5, let value = Double(group.dropFirst()) else { return nil }
        if group.hasPrefix("A") { return value / 100 }
        if group.hasPrefix("Q") { return (value * 0.02953 * 100).rounded() / 100 }
        return nil
    }

    private static func layer(_ group: String) -> String? {
        if ["CLR", "SKC", "NCD", "NSC", "CAVOK"].contains(group) { return "clear" }
        let names = ["FEW": "few clouds at", "SCT": "scattered", "BKN": "broken", "OVC": "overcast"]
        if group.hasPrefix("VV"), let height = Int(group.dropFirst(2).prefix(3)) {
            return "indefinite ceiling \(height * 100)"
        }
        guard let name = names[String(group.prefix(3))], let height = Int(group.dropFirst(3).prefix(3)) else { return nil }
        return group.hasPrefix("FEW") ? "\(name) \(height * 100)" : "\(height * 100) \(name)"
    }

    private static func temperatures(_ group: String) -> (Int, Int?)? {
        let parts = group.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let temperature = signed(parts[0]) else { return nil }
        return (temperature, signed(parts[1]))
    }

    private static func signed(_ text: Substring) -> Int? {
        let digits = text.hasPrefix("M") ? text.dropFirst() : text
        guard digits.count == 2, let value = Int(digits) else { return nil }
        return text.hasPrefix("M") ? -value : value
    }
}
