import Foundation
import Combine

enum CoachingSessionKind: String, Codable, CaseIterable, Sendable {
    case scenario
    case debrief
    case readbackDrill
    case approach
}

/// Immutable append-only coaching result. Devices union-merge by `sessionID`.
struct CoachingSessionRecord: Codable, Identifiable, Equatable, Sendable {
    var sessionID: UUID
    var profileID: UUID
    var timestamp: Date
    var scenarioID: String
    var kind: CoachingSessionKind
    var overallScore: Int?
    var grade: String
    var categoryScores: [String: Int]
    var readbackAccuracy: Int?
    var mistakes: [String]
    var deviceClass: DeviceClass
    /// Display helpers reconstructed into Instructor debrief cards. Not used for merge identity.
    var title: String?
    var route: String?
    var stepsCompleted: Int?
    var totalSteps: Int?
    var wrongFreqAttempts: Int?
    var cockpitChecksPassed: Int?
    var cockpitChecksTotal: Int?
    var highlights: [String]?
    var deductions: [DebriefDeduction]?

    var id: UUID { sessionID }

    init(
        sessionID: UUID,
        profileID: UUID,
        timestamp: Date,
        scenarioID: String,
        kind: CoachingSessionKind,
        overallScore: Int?,
        grade: String,
        categoryScores: [String: Int],
        readbackAccuracy: Int?,
        mistakes: [String],
        deviceClass: DeviceClass,
        title: String?,
        route: String?,
        stepsCompleted: Int? = nil,
        totalSteps: Int? = nil,
        wrongFreqAttempts: Int? = nil,
        cockpitChecksPassed: Int? = nil,
        cockpitChecksTotal: Int? = nil,
        highlights: [String]? = nil,
        deductions: [DebriefDeduction]? = nil
    ) {
        self.sessionID = sessionID
        self.profileID = profileID
        self.timestamp = timestamp
        self.scenarioID = scenarioID
        self.kind = kind
        self.overallScore = overallScore
        self.grade = grade
        self.categoryScores = categoryScores
        self.readbackAccuracy = readbackAccuracy
        self.mistakes = mistakes
        self.deviceClass = deviceClass
        self.title = title
        self.route = route
        self.stepsCompleted = stepsCompleted
        self.totalSteps = totalSteps
        self.wrongFreqAttempts = wrongFreqAttempts
        self.cockpitChecksPassed = cockpitChecksPassed
        self.cockpitChecksTotal = cockpitChecksTotal
        self.highlights = highlights
        self.deductions = deductions
    }
}

struct CoachingStats: Equatable, Sendable {
    var bestGrades: [String: String]
    var completedScenarioCount: Int
    var currentDrillStreak: Int
    var bestDrillStreak: Int
    var drillCount: Int
    var averageDrillScore: Int
    var recentTrend: String
    var weakSpots: [String]
}

/// Append-only local coaching history. Never overwrites an earlier session.
@MainActor
final class CoachingSessionStore: ObservableObject {
    static let shared = CoachingSessionStore()
    static let importedDefaultsKey = "coachingHistoryImported"

    @Published private(set) var sessions: [CoachingSessionRecord] = []

    private let defaults: UserDefaults
    private let fileURL: URL
    private let approachReportsURL: URL
    private var didBootstrap = false

    init(
        defaults: UserDefaults = .standard,
        fileURL: URL? = nil,
        approachReportsURL: URL? = nil
    ) {
        self.defaults = defaults
        self.fileURL = fileURL ?? Self.defaultFileURL(name: "CoachingSessions.json")
        self.approachReportsURL = approachReportsURL ?? Self.legacyApproachReportsURL()
    }

    static func testing(defaults: UserDefaults, directory: URL) -> CoachingSessionStore {
        CoachingSessionStore(
            defaults: defaults,
            fileURL: directory.appendingPathComponent("CoachingSessions.json"),
            approachReportsURL: directory.appendingPathComponent("ApproachReports.json")
        )
    }

    func bootstrap(profileID: UUID) {
        guard !didBootstrap else { return }
        didBootstrap = true
        loadFromDisk()
        importLegacyHistoryIfNeeded(profileID: profileID)
    }

    /// Append-only. Duplicate `sessionID`s are ignored so a second device cannot clobber a score.
    @discardableResult
    func append(_ record: CoachingSessionRecord) -> Bool {
        if sessions.contains(where: { $0.sessionID == record.sessionID }) {
            return false
        }
        sessions.append(record)
        sessions.sort { $0.timestamp < $1.timestamp }
        persist()
        return true
    }

    /// Union merge by `sessionID`. Local and remote sessions are both kept.
    func unionMerge(_ remote: [CoachingSessionRecord]) {
        var byID = Dictionary(uniqueKeysWithValues: sessions.map { ($0.sessionID, $0) })
        for incoming in remote where byID[incoming.sessionID] == nil {
            byID[incoming.sessionID] = incoming
        }
        sessions = byID.values.sorted { $0.timestamp < $1.timestamp }
        persist()
    }

    func sessions(for profileID: UUID) -> [CoachingSessionRecord] {
        sessions.filter { $0.profileID == profileID }
    }

    func stats(for profileID: UUID) -> CoachingStats {
        Self.computeStats(from: sessions(for: profileID))
    }

    static func computeStats(from sessions: [CoachingSessionRecord]) -> CoachingStats {
        var best: [String: String] = [:]
        for session in sessions where session.kind == .scenario || session.kind == .debrief {
            let current = best[session.scenarioID]
            if current == nil || gradeRank(session.grade) > gradeRank(current!) {
                best[session.scenarioID] = session.grade
            } else if gradeRank(session.grade) == gradeRank(current!),
                      (session.overallScore ?? 0) > 0 {
                best[session.scenarioID] = session.grade
            }
        }

        let drills = sessions.filter { $0.kind == .readbackDrill }.sorted { $0.timestamp < $1.timestamp }
        var streak = 0
        var bestStreak = 0
        var running = 0
        var scoreSum = 0
        for drill in drills {
            let passed = (drill.overallScore ?? 0) >= 100 || drill.grade.uppercased().contains("PASS")
            if passed {
                running += 1
                bestStreak = max(bestStreak, running)
            } else {
                running = 0
            }
            scoreSum += drill.overallScore ?? 0
        }
        streak = running

        let recent = sessions.suffix(8)
        let earlier = sessions.dropLast(min(8, sessions.count)).suffix(8)
        let recentAvg = averageScore(Array(recent))
        let earlierAvg = averageScore(Array(earlier))
        let trend: String
        if sessions.count < 2 {
            trend = "Not enough sessions yet"
        } else if recentAvg > earlierAvg + 2 {
            trend = "Improving"
        } else if recentAvg + 2 < earlierAvg {
            trend = "Needs review"
        } else {
            trend = "Steady"
        }

        var missCounts: [String: Int] = [:]
        let debriefScenarioIDs = Set(sessions.filter { $0.kind == .debrief }.map(\.scenarioID))
        for session in sessions {
            // Scenario + debrief pairs describe the same flight; count mistakes once.
            if session.kind == .scenario && debriefScenarioIDs.contains(session.scenarioID) {
                continue
            }
            for mistake in session.mistakes {
                missCounts[mistake, default: 0] += 1
            }
            for (category, score) in session.categoryScores where score < 80 {
                missCounts[category, default: 0] += 1
            }
        }
        let weak = missCounts.sorted { lhs, rhs in
            if lhs.value == rhs.value { return lhs.key < rhs.key }
            return lhs.value > rhs.value
        }.prefix(5).map(\.key)

        return CoachingStats(
            bestGrades: best,
            completedScenarioCount: best.count,
            currentDrillStreak: streak,
            bestDrillStreak: bestStreak,
            drillCount: drills.count,
            averageDrillScore: drills.isEmpty ? 0 : Int((Double(scoreSum) / Double(drills.count)).rounded()),
            recentTrend: trend,
            weakSpots: Array(weak)
        )
    }

    static func gradeRank(_ grade: String) -> Int {
        let upper = grade.uppercased()
        if upper.contains("SHARP") { return 4 }
        if upper.contains("PASS") { return 3 }
        if upper.contains("COMPLETED") { return 2 }
        if upper.contains("WITHIN") || upper.contains("STABLE") { return 3 }
        if upper.contains("MARGINAL") { return 2 }
        if upper.contains("PRACTICE") || upper.contains("OUTSIDE") { return 1 }
        return 0
    }

    func debriefReports(for profileID: UUID) -> [MissionDebriefReport] {
        let profileSessions = sessions(for: profileID)
        let debriefs = profileSessions.filter { $0.kind == .debrief }
        let debriefKeys = Set(debriefs.map { "\($0.scenarioID)|\($0.timestamp.timeIntervalSince1970)" })
        let scenarioOnly = profileSessions.filter { session in
            session.kind == .scenario
                && !debriefs.contains(where: { $0.scenarioID == session.scenarioID && abs($0.timestamp.timeIntervalSince(session.timestamp)) < 2 })
                && !debriefKeys.contains("\(session.scenarioID)|\(session.timestamp.timeIntervalSince1970)")
        }
        return (debriefs + scenarioOnly)
            .sorted { $0.timestamp > $1.timestamp }
            .map { session in
                MissionDebriefReport(
                    scenarioTitle: session.title ?? session.scenarioID,
                    route: session.route ?? "",
                    completedAt: session.timestamp,
                    stepsCompleted: session.stepsCompleted ?? 0,
                    totalSteps: session.totalSteps ?? 0,
                    wrongFreqAttempts: session.wrongFreqAttempts ?? 0,
                    readbackScorePct: session.readbackAccuracy,
                    cockpitChecksPassed: session.cockpitChecksPassed ?? 0,
                    cockpitChecksTotal: session.cockpitChecksTotal ?? 0,
                    grade: session.grade,
                    highlights: session.highlights ?? session.mistakes,
                    categoryScores: DebriefCategoryScores(
                        readbacksPct: session.categoryScores["readbacks"],
                        frequencyUsePct: session.categoryScores["frequencyUse"],
                        altitudeHeadingPct: session.categoryScores["altitudeHeading"],
                        airspacePct: session.categoryScores["airspace"],
                        phraseologyPct: session.categoryScores["phraseology"]
                    ),
                    deductions: session.deductions ?? []
                )
            }
    }

    func replaceForTests(_ records: [CoachingSessionRecord]) {
        sessions = records.sorted { $0.timestamp < $1.timestamp }
        persist()
    }

    // MARK: - Import

    private func importLegacyHistoryIfNeeded(profileID: UUID) {
        guard !defaults.bool(forKey: Self.importedDefaultsKey) else { return }
        if let grades = defaults.dictionary(forKey: "completedScenarioGrades") as? [String: String] {
            for (scenarioID, grade) in grades {
                append(
                    CoachingSessionRecord(
                        sessionID: UUID(),
                        profileID: profileID,
                        timestamp: Date(timeIntervalSince1970: 0),
                        scenarioID: scenarioID,
                        kind: .scenario,
                        overallScore: nil,
                        grade: grade,
                        categoryScores: [:],
                        readbackAccuracy: nil,
                        mistakes: [],
                        deviceClass: DeviceClass.current(),
                        title: scenarioID,
                        route: nil
                    )
                )
            }
        }
        if let data = try? Data(contentsOf: approachReportsURL),
           let reports = try? JSONDecoder().decode([ApproachTracker.Report].self, from: data) {
            for report in reports {
                append(
                    CoachingSessionRecord(
                        sessionID: report.id,
                        profileID: profileID,
                        timestamp: report.completedAt,
                        scenarioID: report.title,
                        kind: .approach,
                        overallScore: nil,
                        grade: report.grade.rawValue,
                        categoryScores: [:],
                        readbackAccuracy: nil,
                        mistakes: report.notes,
                        deviceClass: DeviceClass.current(),
                        title: report.title,
                        route: nil
                    )
                )
            }
        }
        defaults.set(true, forKey: Self.importedDefaultsKey)
    }

    // MARK: - Disk

    private func persist() {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(sessions).write(to: fileURL, options: .atomic)
        } catch {
            Log.data.error("Coaching sessions not saved: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let saved = try? decoder.decode([CoachingSessionRecord].self, from: data) {
            sessions = saved.sorted { $0.timestamp < $1.timestamp }
        }
    }

    private static func averageScore(_ sessions: [CoachingSessionRecord]) -> Double {
        let scores = sessions.compactMap(\.overallScore)
        guard !scores.isEmpty else { return 0 }
        return Double(scores.reduce(0, +)) / Double(scores.count)
    }

    private static func defaultFileURL(name: String) -> URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return folder.appendingPathComponent("XAvionics", isDirectory: true).appendingPathComponent(name)
    }

    private static func legacyApproachReportsURL() -> URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return folder.appendingPathComponent("ApproachReports.json")
    }
}
