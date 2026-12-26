import Foundation

/// Automatically records instrument approaches from FAF to MAP/touchdown and produces
/// a debrief scorecard with lateral/vertical deviation profiles, based on the Instrument Rating ACS tolerances.
@MainActor
final class ApproachTracker: ObservableObject {
    struct Sample: Identifiable, Codable, Equatable {
        var id = UUID()
        let timeOffset: TimeInterval
        let distanceNM: Double
        let latDots: Double
        let vertDots: Double?
        let ias: Double
        let vs: Double
        let altitudeFt: Double
        let aglFt: Double
    }

    /// How the approach compares with the tolerances of the Instrument Rating ACS: needles within three
    /// quarters of full scale and airspeed within 10 knots.
    enum Grade: String, Codable {
        case stable = "WITHIN TOLERANCES"
        case marginal = "MARGINAL"
        case unstable = "OUTSIDE · REVIEW"
    }

    struct Report: Identifiable, Codable, Equatable {
        var id = UUID()
        let title: String
        let completedAt: Date
        let samples: [Sample]
        let maxLatDots: Double
        let rmsLatDots: Double
        let maxVertDots: Double?
        let rmsVertDots: Double?
        let minIAS: Double
        let maxIAS: Double
        let maxSinkBelow500: Double
        let grade: Grade
        let notes: [String]
    }

    /// Full scale is 2.5 dots.
    nonisolated static let threeQuarterScale = 2.5 * 0.75
    nonisolated static let halfScale = 2.5 * 0.5
    nonisolated static let maxSink = 1000.0
    nonisolated static let speedTolerance = 10.0

    @Published private(set) var isRecording = false
    @Published private(set) var activeTitle = ""
    @Published private(set) var liveSampleCount = 0
    @Published private(set) var reports: [Report] = []

    private var samples: [Sample] = []
    private var startedAt = Date()
    private var timer: Timer?
    private weak var link: XPlaneLink?
    private weak var navigator: Navigator?

    func start(link: XPlaneLink, navigator: Navigator) {
        self.link = link
        self.navigator = navigator
        load()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func finishNow() {
        guard isRecording else { return }
        finalizeReport()
    }

    private func tick() {
        guard let link, let navigator, link.isLive else { return }
        let v = link.values
        let gs = v[.groundSpeed] ?? 0
        let agl = v[.radioAltitude] ?? 9999
        let leg = navigator.target?.leg
        let onFinal = (leg?.kind == .approach && leg?.missed != true && (leg?.role == .faf || leg?.role == .map))
            || ((v[.hasLateral] ?? 0) >= 1 && (v[.hasVertical] ?? 0) >= 1 && agl < 3500)

        if !isRecording {
            if onFinal && gs > 45 && agl > 120 {
                isRecording = true
                startedAt = Date()
                samples = []
                let apt = UserDefaults.standard.string(forKey: SettingKey.destination) ?? navigator.planAirports.last ?? "APPCH"
                let proc = navigator.loadedProcedureName ?? (Int(v[.source] ?? 2) == 2 ? "GPS Approach" : "ILS / LOC")
                activeTitle = "\(apt) · \(proc)"
                liveSampleCount = 0
            }
            return
        }

        // Stop & score on landing, missed approach, or flying away
        let missed = leg?.missed == true || (v[.togaStatus] ?? 0) >= 2
        if gs < 32 || agl < 40 || missed || (!onFinal && samples.count > 12) {
            finalizeReport()
            return
        }

        let latDots = v[.lateralDots] ?? 0
        let vertDots: Double? = (v[.hasVertical] ?? 0) >= 1 ? v[.verticalDots] : nil
        let dist = navigator.guidance?.distance ?? v[.distance] ?? 0
        let sample = Sample(
            timeOffset: Date().timeIntervalSince(startedAt),
            distanceNM: dist,
            latDots: latDots,
            vertDots: vertDots,
            ias: v[.airspeed] ?? 0,
            vs: v[.verticalSpeed] ?? 0,
            altitudeFt: v[.altitude] ?? 0,
            aglFt: agl
        )
        samples.append(sample)
        liveSampleCount = samples.count
        if samples.count > 900 { finalizeReport() }
    }

    private func finalizeReport() {
        isRecording = false
        guard samples.count >= 8 else { samples = []; liveSampleCount = 0; return }

        let report = Self.report(title: activeTitle, samples: samples)
        reports.insert(report, at: 0)
        if reports.count > 10 { reports = Array(reports.prefix(10)) }
        save()
        if let profileID = PilotProfileStore.shared.activeProfileID {
            CoachingSessionStore.shared.bootstrap(profileID: profileID)
            CoachingSessionStore.shared.append(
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
        samples = []
        liveSampleCount = 0
    }

    nonisolated static func report(title: String, samples: [Sample], completedAt: Date = Date()) -> Report {
        func rms(_ values: [Double]) -> Double {
            values.isEmpty ? 0 : sqrt(values.map { $0 * $0 }.reduce(0, +) / Double(values.count))
        }
        let lat = samples.map(\.latDots)
        let vert = samples.compactMap(\.vertDots)
        let maxLat = lat.map(abs).max() ?? 0
        let maxVert = vert.map(abs).max()
        let speeds = samples.map(\.ias).filter { $0 > 35 }
        // Above 500 feet a steep descent may be what the approach asks for.
        let sink = max(0, -(samples.filter { $0.aglFt <= 500 }.map(\.vs).min() ?? 0))

        // The approach speed is the pilot's choice, so compare with the one flown most. Slowing down to
        // land below 500 feet is not a deviation.
        let onApproach = samples.filter { $0.aglFt > 500 && $0.ias > 35 }.map(\.ias).sorted()
        let target = onApproach.isEmpty ? nil : onApproach[onApproach.count / 2]
        let offSpeed = target.map { target in
            Double(onApproach.filter { abs($0 - target) > speedTolerance }.count) / Double(onApproach.count)
        } ?? 0

        var notes: [String] = []
        if maxLat > threeQuarterScale {
            notes.append(String(format: "Lateral exceeded 3/4 scale (max %.2f of 2.5 dots)", maxLat))
        }
        if let maxVert, maxVert > threeQuarterScale {
            notes.append(String(format: "Vertical exceeded 3/4 scale (max %.2f of 2.5 dots)", maxVert))
        }
        if sink > maxSink { notes.append(String(format: "High sink rate below 500 ft (%.0f fpm)", sink)) }
        if let target, offSpeed > 0.1 {
            notes.append(String(format: "Airspeed more than 10 kt from %.0f kt for %.0f%% of the approach", target, offSpeed * 100))
        }
        if notes.isEmpty { notes.append("Needles, airspeed and sink rate stayed within tolerances.") }

        let grade: Grade
        if maxLat > threeQuarterScale || (maxVert ?? 0) > threeQuarterScale {
            grade = .unstable
        } else if maxLat <= halfScale, (maxVert ?? 0) <= halfScale, sink <= maxSink, offSpeed <= 0.1 {
            grade = .stable
        } else {
            grade = .marginal
        }

        return Report(title: title, completedAt: completedAt, samples: samples,
                      maxLatDots: maxLat, rmsLatDots: rms(lat),
                      maxVertDots: maxVert, rmsVertDots: vert.isEmpty ? nil : rms(vert),
                      minIAS: speeds.min() ?? 0, maxIAS: speeds.max() ?? 0,
                      maxSinkBelow500: sink, grade: grade, notes: notes)
    }

    // MARK: - Keeping the reports

    /// One at a time and in order, so that an older list never replaces a newer one.
    private static let fileQueue = DispatchQueue(label: "com.xavionics.reports", qos: .utility)

    private static var file: URL? {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        return folder?.appendingPathComponent("ApproachReports.json")
    }

    private func load() {
        guard reports.isEmpty, let file = Self.file, let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode([Report].self, from: data) else { return }
        reports = saved
    }

    private func save() {
        guard let file = Self.file else { return }
        let reports = reports
        Self.fileQueue.async {
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(reports).write(to: file, options: .atomic)
            } catch {
                Log.data.error("Approach reports not saved: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
