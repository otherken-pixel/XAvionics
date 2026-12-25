import Foundation

/// What VoiceOver says for the drawn instruments, which have no text of their own.
enum PanelDescription {
    static func flight(_ values: [DataRef: Double], isLive: Bool) -> String {
        guard isLive else { return "No data" }
        func number(_ ref: DataRef) -> Int? { values[ref].map { Int($0.rounded()) } }
        var parts: [String] = []
        if let speed = number(.airspeed) { parts.append("airspeed \(speed) knots") }
        if let altitude = number(.altitude) { parts.append("altitude \(altitude) feet") }
        if let heading = number(.heading) { parts.append("heading \((heading + 359) % 360 + 1)") }
        if let climb = values[.verticalSpeed] {
            let rounded = Int((climb / 100).rounded()) * 100
            parts.append(rounded == 0 ? "level" : "\(rounded > 0 ? "climbing" : "descending") \(abs(rounded)) feet per minute")
        }
        if let roll = number(.roll), abs(roll) >= 5 { parts.append("bank \(abs(roll)) degrees \(roll > 0 ? "right" : "left")") }
        parts.append((values[.autopilot] ?? 0) >= 1 ? "autopilot on" : "autopilot off")
        return parts.joined(separator: ", ")
    }
}
