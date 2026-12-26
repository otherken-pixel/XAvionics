import SwiftUI

/// Persistent controller for armed timed IFR surprise failures so dismissing and
/// reopening `InstructorView` preserves any armed drill and lets the pilot inspect or cancel it.
@MainActor
final class InstructorSurpriseController: ObservableObject {
    static let shared = InstructorSurpriseController()

    @Published private(set) var isArmed = false
    @Published private(set) var surpriseStatus = ""
    private var surpriseTask: Task<Void, Never>?

    private init() {}

    func armSurpriseFailure(link: XPlaneLink) {
        cancelSurpriseFailure()
        let pool: [DataRef] = [.failAhars, .failPitot, .gpsFailure, .failBus1, .failServo]
        let chosen = pool.randomElement() ?? .failAhars
        let delaySecs = Int.random(in: 120...300)
        isArmed = true
        surpriseStatus = "Armed: random IFR failure will trigger silently in ~\(delaySecs / 60) min…"
        surpriseTask = Task { @MainActor [weak self, weak link] in
            try? await Task.sleep(for: .seconds(delaySecs))
            guard !Task.isCancelled, let self else { return }
            link?.set(chosen, to: 6)
            self.surpriseTask = nil
            self.isArmed = false
            self.surpriseStatus = "Surprise drill triggered! Identify & manage the failure."
        }
    }

    func cancelSurpriseFailure() {
        surpriseTask?.cancel()
        surpriseTask = nil
        isArmed = false
        surpriseStatus = ""
    }
}

/// IFR Instructor, Failure Drills, and Approach Debrief Scorecard.
struct InstructorView: View {
    @EnvironmentObject private var link: XPlaneLink
    @EnvironmentObject private var tracker: ApproachTracker
    @EnvironmentObject private var simulator: FlightSimulator
    @EnvironmentObject private var atc: ATCEngine
    @ObservedObject private var surprise = InstructorSurpriseController.shared
    @Environment(\.dismiss) private var dismiss

    enum Tab: String, CaseIterable {
        case drills = "Failure Drills"
        case debrief = "Approach Debrief"
    }

    @AppStorage("instructorTab") private var tab: Tab = .drills

    private struct FailureItem: Identifiable {
        let id: String
        let name: String
        let detail: String
        let ref: DataRef
    }

    private let failures: [FailureItem] = [
        FailureItem(id: "ahars", name: "AHRS Attitude Fail", detail: "Partial panel — cross-check GI 275 standby", ref: .failAhars),
        FailureItem(id: "hdg", name: "Magnetometer / HDG Fail", detail: "Loss of primary heading source", ref: .failHeading),
        FailureItem(id: "pitot", name: "Pitot Icing / Blockage", detail: "Erroneous / Red-X airspeed tape", ref: .failPitot),
        FailureItem(id: "static", name: "Static Port Blockage", detail: "Red-X altitude & VSI", ref: .failStatic),
        FailureItem(id: "gps", name: "GPS Loss (Dead Reckoning / VLOC)", detail: "Abort LPV / switch to ILS or VOR", ref: .gpsFailure),
        FailureItem(id: "bus1", name: "Alternator 1 / Bus Fail", detail: "SR22 electrical load-shedding drill", ref: .failBus1),
        FailureItem(id: "servo", name: "GFC 500 AP Servo Fail", detail: "Hand-fly IFR approach without AP", ref: .failServo),
        FailureItem(id: "nav1", name: "NAV 1 Receiver Fail", detail: "Switch to NAV 2 / GTN #2", ref: .failNav1),
        FailureItem(id: "com1", name: "COM 1 Transceiver Fail", detail: "Switch audio panel to MIC 2", ref: .failCom1),
        FailureItem(id: "xpndr", name: "Transponder Fail", detail: "GTX 345 failure", ref: .failXpndr),
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Mode", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding()

                switch tab {
                case .drills: drillsTab
                case .debrief: debriefTab
                }
            }
            .navigationTitle("XAVIONICS Instructor")
            .toolbar {
                Button("Done") { dismiss() }
            }
        }
    }

    // MARK: - Tab 1: IFR Failure Drills

    private var drillsTab: some View {
        Form {
            Section("Quick Actions") {
                Button("Clear All Failures", role: .cancel) {
                    surprise.cancelSurpriseFailure()
                    simulator.setEngineFailure(false)
                    for f in failures { link.set(f.ref, to: 0) }
                }
                .foregroundStyle(.green)

                if link.isBench {
                    Button(simulator.engineFailureActive ? "Restore Engine Power (Offline Sim)" : "Trigger Engine Failure (Smart Glide Drill)") {
                        simulator.setEngineFailure(!simulator.engineFailureActive)
                    }
                    .foregroundStyle(simulator.engineFailureActive ? .green : .red)
                }

                Button(surprise.isArmed ? "Cancel Armed Surprise Drill" : "Arm Surprise Timed Failure (2–5 min)") {
                    if surprise.isArmed {
                        surprise.cancelSurpriseFailure()
                    } else {
                        surprise.armSurpriseFailure(link: link)
                    }
                }
                .foregroundStyle(surprise.isArmed ? .red : .orange)

                if !surprise.surpriseStatus.isEmpty {
                    Text(surprise.surpriseStatus).font(.caption).foregroundStyle(.yellow)
                }
            }

            Section(link.isBench ? "Inject Individual Failures (Offline Simulator)" : "Inject Individual Failures (Live X-Plane Datarefs)") {
                ForEach(failures) { item in
                    let isFailed = (link.values[item.ref] ?? 0) >= 6
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).font(.headline)
                            Text(item.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(isFailed ? "FAILED" : "Normal") {
                            link.set(item.ref, to: isFailed ? 0 : 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(isFailed ? .red : .gray)
                    }
                }
            }
        }
    }

    // MARK: - Tab 2: Post-Approach Debrief Scorecard

    private var debriefTab: some View {
        ScrollView {
            VStack(spacing: 12) {
                if tracker.isRecording {
                    HStack {
                        Image(systemName: "record.circle.fill").foregroundStyle(.red)
                        VStack(alignment: .leading) {
                            Text("Recording Approach: \(tracker.activeTitle)").font(.headline)
                            Text("\(tracker.liveSampleCount) samples captured").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Finish & Grade") { tracker.finishNow() }.buttonStyle(.borderedProminent)
                    }
                    .padding()
                    .background(Color.red.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                }

                if let profileID = PilotProfileStore.shared.activeProfileID {
                    let stats = CoachingSessionStore.shared.stats(for: profileID)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Coaching Progress")
                            .font(.headline)
                        Text("Best-grade scenarios: \(stats.completedScenarioCount) · Drill streak: \(stats.currentDrillStreak) (best \(stats.bestDrillStreak)) · Trend: \(stats.recentTrend)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if !stats.weakSpots.isEmpty {
                            Text("Weak spots: \(stats.weakSpots.joined(separator: ", "))")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                    .padding(.top, 4)
                }

                if !atc.debriefReports.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Offline Mission & Radio Comms Scorecards")
                            .font(.headline)
                            .padding(.top, 4)
                        ForEach(atc.debriefReports) { m in
                            missionReportCard(m)
                        }
                    }
                }

                if tracker.reports.isEmpty && atc.debriefReports.isEmpty {
                    ContentUnavailableView(
                        "No Approaches or Missions Recorded Yet",
                        systemImage: "airplane.arrival",
                        description: Text("Fly any ILS, LOC, RNAV/LPV, or Visual approach from FAF to minimums — or complete an Offline Trainer mission — to see your combined Radio & FAA ACS Debrief.")
                    )
                    .padding(.top, 40)
                } else {
                    ForEach(tracker.reports) { report in
                        reportCard(report)
                    }
                }
            }
            .padding()
        }
    }

    private func reportCard(_ report: ApproachTracker.Report) -> some View {
        let badgeColor: Color = switch report.grade {
        case .stable: .green
        case .marginal: .orange
        case .unstable: .red
        }

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(report.title).font(.headline)
                    Text(report.completedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(report.grade.rawValue).font(.caption.bold())
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(badgeColor.opacity(0.22), in: Capsule())
                    .foregroundStyle(badgeColor)
            }

            HStack(spacing: 16) {
                metric("Max LAT", String(format: "%.2f dot", report.maxLatDots))
                metric("RMS LAT", String(format: "%.2f dot", report.rmsLatDots))
                if let mv = report.maxVertDots {
                    metric("Max VERT", String(format: "%.2f dot", mv))
                }
                metric("Final IAS", String(format: "%.0f–%.0f kt", report.minIAS, report.maxIAS))
            }

            // Deviation Profile Graph (Lateral = cyan, Vertical = magenta, 3/4-scale band = green)
            Canvas { ctx, sz in
                let midY = sz.height / 2
                let pxPerDot = (sz.height / 2 - 8) / 2.5
                let bandH = ApproachTracker.threeQuarterScale * pxPerDot * 2
                ctx.fill(Path(CGRect(x: 0, y: midY - bandH / 2, width: sz.width, height: bandH)),
                         with: .color(.green.opacity(0.14)))
                var center = Path()
                center.move(to: CGPoint(x: 0, y: midY)); center.addLine(to: CGPoint(x: sz.width, y: midY))
                ctx.stroke(center, with: .color(.gray.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

                let n = max(1, report.samples.count - 1)
                var latPath = Path()
                var vertPath = Path()
                var hasVert = false
                for (i, s) in report.samples.enumerated() {
                    let x = sz.width * CGFloat(i) / CGFloat(n)
                    let ly = midY - max(-2.5, min(2.5, s.latDots)) * pxPerDot
                    if i == 0 { latPath.move(to: CGPoint(x: x, y: ly)) } else { latPath.addLine(to: CGPoint(x: x, y: ly)) }
                    if let vd = s.vertDots {
                        let vy = midY - max(-2.5, min(2.5, vd)) * pxPerDot
                        if !hasVert { vertPath.move(to: CGPoint(x: x, y: vy)); hasVert = true }
                        else { vertPath.addLine(to: CGPoint(x: x, y: vy)) }
                    }
                }
                ctx.stroke(latPath, with: .color(.cyan), lineWidth: 2)
                if hasVert {
                    ctx.stroke(vertPath, with: .color(Color(red: 1, green: 0.24, blue: 0.94)), lineWidth: 2)
                }
            }
            .frame(height: 110)
            .background(Color.black, in: RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 12) {
                Label("Lateral (LOC/LPV)", systemImage: "line.diagonal").font(.caption2).foregroundStyle(.cyan)
                Label("Vertical (GS/GP)", systemImage: "line.diagonal").font(.caption2).foregroundStyle(Color(red: 1, green: 0.24, blue: 0.94))
                Label("3/4 scale (±1.9 dots)", systemImage: "rectangle.fill").font(.caption2).foregroundStyle(.green)
            }

            ForEach(report.notes, id: \.self) { note in
                Text("• \(note)").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func missionReportCard(_ m: MissionDebriefReport) -> some View {
        let pass = m.grade.contains("SHARP")
        let good = m.grade.contains("GOOD")
        let badgeColor: Color = pass ? .green : good ? .orange : .red
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(m.route) · \(m.scenarioTitle)").font(.headline)
                    Text(m.completedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(m.grade).font(.caption.bold())
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(badgeColor.opacity(0.22), in: Capsule())
                    .foregroundStyle(badgeColor)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 8)], alignment: .leading, spacing: 8) {
                metric("Readbacks", DebriefCategoryScores.formatted(m.categoryScores.readbacksPct))
                metric("Frequency Use", DebriefCategoryScores.formatted(m.categoryScores.frequencyUsePct))
                metric("Alt & Heading", DebriefCategoryScores.formatted(m.categoryScores.altitudeHeadingPct))
                metric("Airspace", DebriefCategoryScores.formatted(m.categoryScores.airspacePct))
                metric("Phraseology", DebriefCategoryScores.formatted(m.categoryScores.phraseologyPct))
                metric("Steps", "\(m.stepsCompleted)/\(m.totalSteps)")
            }
            if !m.deductions.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Deductions (\(m.deductions.count))")
                        .font(.caption.bold())
                        .foregroundStyle(.orange)
                    ForEach(m.deductions) { d in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(d.category.rawValue)
                                    .font(.caption2.bold())
                                    .foregroundStyle(.orange)
                                Spacer()
                                Text(d.timestamp.formatted(date: .omitted, time: .standard))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Text("ATC: \(d.atcSaid)").font(.caption2).foregroundStyle(.secondary)
                            Text("Pilot: \(d.pilotDid)").font(.caption2).foregroundStyle(.red)
                            Text("Correct: \(d.correctResponse)").font(.caption2).foregroundStyle(.green)
                        }
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(uiColor: .tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
            ForEach(m.highlights, id: \.self) { note in
                Text("• \(note)").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.subheadline.bold().monospacedDigit())
        }
    }
}
