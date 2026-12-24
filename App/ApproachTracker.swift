import Foundation

/// Automatically records instrument approaches from FAF to MAP/touchdown and produces
/// an FAA Instrument ACS debrief scorecard with lateral/vertical deviation profiles.
@MainActor
final class ApproachTracker: ObservableObject {
    struct Sample: Identifiable {
        let id = UUID()
        let timeOffset: TimeInterval
        let distanceNM: Double
        let latDots: Double
        let vertDots: Double?
        let ias: Double
        let vs: Double
        let altitudeFt: Double
    }

    struct Report: Identifiable {
        let id = UUID()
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
        let grade: String
        let notes: [String]
    }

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
                let apt = UserDefaults.standard.string(forKey: "destination") ?? navigator.planAirports.last ?? "APPCH"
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
            altitudeFt: v[.altitude] ?? 0
        )
        samples.append(sample)
        liveSampleCount = samples.count
        if samples.count > 900 { finalizeReport() }
    }

    private func finalizeReport() {
        isRecording = false
        guard samples.count >= 8 else { samples = []; liveSampleCount = 0; return }

        let maxLat = samples.map { abs($0.latDots) }.max() ?? 0
        let rmsLat = sqrt(samples.map { $0.latDots * $0.latDots }.reduce(0, +) / Double(samples.count))
        let vertVals = samples.compactMap(\.vertDots)
        let maxVert = vertVals.map { abs($0) }.max()
        let rmsVert = vertVals.isEmpty ? nil : sqrt(vertVals.map { $0 * $0 }.reduce(0, +) / Double(vertVals.count))

        let iasVals = samples.map(\.ias).filter { $0 > 35 }
        let minIAS = iasVals.min() ?? 0
        let maxIAS = iasVals.max() ?? 0
        let maxSink = abs(samples.map(\.vs).min() ?? 0)

        var notes: [String] = []
        if maxLat > 1.0 { notes.append(String(format: "Lateral exceeded 3/4 scale (max %.2f dots)", maxLat)) }
        if let mv = maxVert, mv > 1.0 { notes.append(String(format: "Vertical exceeded 3/4 scale (max %.2f dots)", mv)) }
        if maxSink > 1100 { notes.append(String(format: "High sink rate detected (%.0f fpm)", maxSink)) }
        if notes.isEmpty { notes.append("All parameters within FAA Instrument ACS tolerances!") }

        let grade: String
        if maxLat <= 0.75 && (maxVert ?? 0) <= 0.75 && maxSink <= 1050 {
            grade = "ACS PASS · STABLE"
        } else if maxLat <= 1.25 && (maxVert ?? 0) <= 1.25 {
            grade = "PASS · MARGINAL"
        } else {
            grade = "UNSTABLE · REVIEW"
        }

        let report = Report(
            title: activeTitle,
            completedAt: Date(),
            samples: samples,
            maxLatDots: maxLat,
            rmsLatDots: rmsLat,
            maxVertDots: maxVert,
            rmsVertDots: rmsVert,
            minIAS: minIAS,
            maxIAS: maxIAS,
            maxSinkBelow500: maxSink,
            grade: grade,
            notes: notes
        )
        reports.insert(report, at: 0)
        if reports.count > 10 { reports = Array(reports.prefix(10)) }
        samples = []
        liveSampleCount = 0
    }
}
