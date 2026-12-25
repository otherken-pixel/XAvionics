import Foundation
import SwiftUI

enum ReadbackDrillCategory: String, CaseIterable, Identifiable {
    case all = "All IFR"
    case craft = "CRAFT"
    case ptac = "PTAC Vectors"
    case holds = "Holds"
    case taxi = "Taxi & Hold-Short"
    case amendments = "Crossing & Amend"

    var id: String { rawValue }
}

struct ReadbackDrillPrompt: Identifiable, Equatable {
    let id = UUID()
    let category: ReadbackDrillCategory
    let station: String
    let facilityRole: String
    let clearanceText: String
    let segments: [String]
    let numbersSummary: String
    let requiredTokens: [String]
    let idealReadback: String
}

struct ReadbackDrillResult: Equatable {
    let spokenText: String
    let matched: [String]
    let missed: [String]
    let scorePct: Int
    let passed: Bool
    let controllerReply: String
}

/// Rapid-fire IFR Readback Drill trainer (inspired by ATC One) powered by Gemini TTS +
/// `VHFRadioAudioDSP` and `gemini-transcribe-1` (with 100% offline fallback).
@MainActor
final class ReadbackDrillEngine: ObservableObject {
    @Published var category: ReadbackDrillCategory = .all
    @Published var currentDrill: ReadbackDrillPrompt? = nil
    @Published var lastResult: ReadbackDrillResult? = nil
    @Published var isClearanceRevealed: Bool = false
    @Published var isBusy: Bool = false
    @Published var drillsCompleted: Int = 0
    @Published var currentStreak: Int = 0
    @Published var totalScoreSum: Int = 0

    var averageScorePct: Int {
        drillsCompleted == 0 ? 0 : Int((Double(totalScoreSum) / Double(drillsCompleted)).rounded())
    }

    private var cachedAudio: Data? = nil

    func nextDrill(atc: ATCEngine) {
        lastResult = nil
        cachedAudio = nil
        isClearanceRevealed = !atc.copyByEarEnabled
        let drill = generateDrill(category: category, callsign: atc.tailNumber, book: atc.book)
        currentDrill = drill
        speakDrill(drill, atc: atc, numbersOnly: false)
    }

    func replay(atc: ATCEngine, numbersOnly: Bool = false) {
        guard let drill = currentDrill else { return }
        if !numbersOnly, let audio = cachedAudio {
            CockpitAudio.shared.playRadioAudioData(audio, distanceFactor: 0.14)
            return
        }
        speakDrill(drill, atc: atc, numbersOnly: numbersOnly)
    }

    func evaluatePilotReadback(_ spoken: String, atc: ATCEngine) {
        guard let drill = currentDrill else { return }
        let trimmed = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let eval = ATCEngine.evaluateReadback(spoken: trimmed, requiredKeywords: drill.requiredTokens)
        let total = max(1, drill.requiredTokens.count)
        let pct = Int((Double(eval.matched.count) / Double(total) * 100.0).rounded())
        let passed = eval.missed.isEmpty

        drillsCompleted += 1
        totalScoreSum += pct
        currentStreak = passed ? (currentStreak + 1) : 0
        isClearanceRevealed = true

        let reply: String
        if passed {
            reply = "\(atc.shortCallsign), readback correct."
        } else {
            reply = "\(atc.shortCallsign), check readback — verify \(eval.missed.prefix(3).joined(separator: ", "))."
        }

        lastResult = ReadbackDrillResult(
            spokenText: trimmed,
            matched: eval.matched,
            missed: eval.missed,
            scorePct: pct,
            passed: passed,
            controllerReply: reply
        )

        Task { @MainActor in
            if atc.hasGeminiAPIKey && !atc.aiUsingOfflineFallback,
               let wav = try? await atc.geminiClient.synthesizeSpeech(
                text: reply,
                facilityRole: drill.facilityRole,
                pace: atc.controllerPace,
                quality: atc.aiTTSQuality
               ) {
                CockpitAudio.shared.playRadioAudioData(wav, distanceFactor: 0.12)
            } else {
                CockpitAudio.shared.speakRadio(reply, pitch: 1.0, rate: atc.controllerPace.speechRate)
            }
        }
    }

    private func speakDrill(_ drill: ReadbackDrillPrompt, atc: ATCEngine, numbersOnly: Bool) {
        let text = numbersOnly ? drill.numbersSummary : drill.clearanceText
        isBusy = true
        Task { @MainActor in
            defer { isBusy = false }
            if atc.hasGeminiAPIKey && !atc.aiUsingOfflineFallback {
                if let wav = try? await atc.geminiClient.synthesizeSpeech(
                    text: text,
                    facilityRole: drill.facilityRole,
                    pace: numbersOnly ? .slow : atc.controllerPace,
                    quality: atc.aiTTSQuality
                ) {
                    if !numbersOnly { cachedAudio = wav }
                    CockpitAudio.shared.playRadioAudioData(wav, distanceFactor: 0.14)
                    return
                }
            }
            let segs = numbersOnly ? [text] : drill.segments
            CockpitAudio.shared.speakRadioSegments(
                segs,
                pitch: 1.0,
                rate: numbersOnly ? ControllerPace.slow.speechRate : atc.controllerPace.speechRate,
                pauseSeconds: atc.controllerPace.segmentPauseSeconds
            )
        }
    }

    // MARK: - Randomized FAA 7110.65 Drill Generator

    private func generateDrill(category: ReadbackDrillCategory, callsign: String, book: AirportBook) -> ReadbackDrillPrompt {
        let chosen: ReadbackDrillCategory = (category == .all)
            ? [.craft, .ptac, .holds, .taxi, .amendments].randomElement() ?? .craft
            : category

        let airports = ["KCLT", "KGSP", "KAVL", "KRDU", "KCHS", "KATL", "KPDK", "KTEB", "KBED", "KSNA", "KVNY", "KAPA"]
        let fixes = ["BARMY", "SUG", "SPA", "BYJAC", "CHSLY", "JOKER", "RALEI", "WAVES", "HOKES", "ZIGGY", "DARBY", "KUBBS"]
        let apt = airports.randomElement() ?? "KGSP"
        let fix = fixes.randomElement() ?? "BARMY"
        let rwy = ["02", "04", "18", "20", "22", "27", "36"].randomElement() ?? "20"
        let sqk = String(format: "%04d", [4512, 3241, 5126, 2364, 6215, 1743, 4127].randomElement() ?? 4512)
        let alt = [3000, 4000, 5000, 6000, 7000, 8000].randomElement() ?? 4000
        let cruise = alt + [2000, 3000, 4000].randomElement()!
        let freq = ["120.05", "124.35", "128.32", "132.97", "119.40", "126.15"].randomElement() ?? "120.05"
        let hdg = String(format: "%03d", [030, 060, 110, 150, 210, 240, 270, 310, 330].randomElement() ?? 270)

        switch chosen {
        case .craft, .all:
            let text = "\(callsign), cleared to \(apt) airport via radar vectors \(fix), then as filed. Climb and maintain \(alt), expect \(cruise) one zero minutes after departure. Departure frequency \(freq), squawk \(sqk)."
            return ReadbackDrillPrompt(
                category: .craft,
                station: "Clearance Delivery",
                facilityRole: "clearance",
                clearanceText: text,
                segments: [
                    "\(callsign), cleared to \(apt) airport,",
                    "via radar vectors \(fix), then as filed,",
                    "climb and maintain \(alt), expect \(cruise) ten minutes after departure,",
                    "departure frequency \(freq),",
                    "squawk \(sqk)."
                ],
                numbersSummary: "Maintain \(alt), expect \(cruise), departure \(freq), squawk \(sqk).",
                requiredTokens: [apt, fix, "\(alt)", "\(cruise)", freq, sqk],
                idealReadback: "Cleared to \(apt) via radar vectors \(fix) as filed, maintain \(alt), expect \(cruise) in 10 minutes, departure \(freq), squawk \(sqk), \(callsign)."
            )

        case .ptac:
            let app = ["ILS", "RNAV"].randomElement() ?? "ILS"
            let turn = ["left", "right"].randomElement() ?? "left"
            let miles = [5, 6, 7, 8].randomElement() ?? 6
            let text = "\(callsign), \(miles) miles from \(fix), turn \(turn) heading \(hdg), maintain \(alt) until established on the \(app == "ILS" ? "localizer" : "final approach course"), cleared \(app) runway \(rwy) approach."
            return ReadbackDrillPrompt(
                category: .ptac,
                station: "Approach Control",
                facilityRole: "approach",
                clearanceText: text,
                segments: [
                    "\(callsign), \(miles) miles from \(fix),",
                    "turn \(turn) heading \(hdg),",
                    "maintain \(alt) until established,",
                    "cleared \(app) runway \(rwy) approach."
                ],
                numbersSummary: "Heading \(hdg), maintain \(alt) until established, \(app) runway \(rwy).",
                requiredTokens: [hdg, "\(alt)", app, rwy],
                idealReadback: "Heading \(hdg), maintain \(alt) until established, cleared \(app) runway \(rwy) approach, \(callsign)."
            )

        case .holds:
            let dir = ["north", "south", "east", "west", "northeast", "southwest"].randomElement() ?? "west"
            let turn = ["left", "right"].randomElement() ?? "right"
            let efc = ["1830", "1915", "2045", "1420"].randomElement() ?? "1830"
            let text = "\(callsign), hold \(dir) of \(fix) on the \(hdg) radial, \(turn) turns, maintain \(alt), expect further clearance at \(efc) Zulu."
            return ReadbackDrillPrompt(
                category: .holds,
                station: ARTCCDatabase.all.randomElement()?.name ?? "Atlanta Center",
                facilityRole: "center",
                clearanceText: text,
                segments: [
                    "\(callsign), hold \(dir) of \(fix) on the \(hdg) radial,",
                    "\(turn) turns, maintain \(alt),",
                    "expect further clearance at \(efc) Zulu."
                ],
                numbersSummary: "Hold \(dir) of \(fix), \(hdg) radial, \(turn) turns, \(alt), EFC \(efc).",
                requiredTokens: [dir, fix, hdg, turn, "\(alt)", efc],
                idealReadback: "Hold \(dir) of \(fix) on the \(hdg) radial, \(turn) turns, maintain \(alt), EFC \(efc) Zulu, \(callsign)."
            )

        case .taxi:
            let twys = book.entries[apt]?.taxiways.prefix(2).map { $0 } ?? ["Alpha", "Bravo"]
            let twyStr = twys.isEmpty ? "Alpha, Bravo" : twys.joined(separator: ", ")
            let crossRwy = rwy == "20" ? "27" : "09"
            let text = "\(callsign), runway \(rwy), taxi via \(twyStr), hold short of runway \(crossRwy)."
            return ReadbackDrillPrompt(
                category: .taxi,
                station: "\(apt) Ground",
                facilityRole: "ground",
                clearanceText: text,
                segments: [text],
                numbersSummary: "Runway \(rwy), via \(twyStr), hold short runway \(crossRwy).",
                requiredTokens: [rwy, "hold short", crossRwy],
                idealReadback: "Runway \(rwy), taxi via \(twyStr), hold short of runway \(crossRwy), \(callsign)."
            )

        case .amendments:
            let center = ARTCCDatabase.all.randomElement()?.name ?? "Washington Center"
            let text = "\(callsign), cleared direct \(fix), cross \(fix) at or above \(alt), contact \(center) on \(freq)."
            return ReadbackDrillPrompt(
                category: .amendments,
                station: center,
                facilityRole: "center",
                clearanceText: text,
                segments: [
                    "\(callsign), cleared direct \(fix),",
                    "cross \(fix) at or above \(alt),",
                    "contact \(center) on \(freq)."
                ],
                numbersSummary: "Direct \(fix), cross at or above \(alt), frequency \(freq).",
                requiredTokens: [fix, "\(alt)", freq],
                idealReadback: "Direct \(fix), cross \(fix) at or above \(alt), over to \(center) \(freq), \(callsign)."
            )
        }
    }
}
