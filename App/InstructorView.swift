import SwiftUI

/// IFR Instructor, Failure Drills, Approach Debrief Scorecard, CoreMIDI Hardware Knobs,
/// and Mac <-> iPad Multi-Device Panel Sync console.
struct InstructorView: View {
    @EnvironmentObject private var link: XPlaneLink
    @EnvironmentObject private var navigator: Navigator
    @EnvironmentObject private var tracker: ApproachTracker
    @EnvironmentObject private var midi: MIDIKnobController
    @EnvironmentObject private var rsg: RealSimGearGFC500
    @EnvironmentObject private var panelSync: PanelSync
    @EnvironmentObject private var simulator: FlightSimulator
    @EnvironmentObject private var atc: ATCEngine
    @ObservedObject private var audio = CockpitAudio.shared
    @Environment(\.dismiss) private var dismiss

    enum Tab: String, CaseIterable {
        case drills = "Failure Drills"
        case debrief = "Approach Debrief"
        case hardware = "Hardware & Sync"
    }

    @State private var tab = Tab.drills
    @State private var surpriseTask: Task<Void, Never>?
    @State private var surpriseStatus = ""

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
                case .hardware: hardwareTab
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
                    surpriseTask?.cancel()
                    surpriseStatus = ""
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

                Button(surpriseTask == nil ? "Arm Surprise Timed Failure (2–5 min)" : "Cancel Armed Surprise Drill") {
                    if let t = surpriseTask {
                        t.cancel()
                        surpriseTask = nil
                        surpriseStatus = ""
                    } else {
                        armSurpriseFailure()
                    }
                }
                .foregroundStyle(surpriseTask == nil ? .orange : .red)

                if !surpriseStatus.isEmpty {
                    Text(surpriseStatus).font(.caption).foregroundStyle(.yellow)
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

    private func armSurpriseFailure() {
        let pool: [DataRef] = [.failAhars, .failPitot, .gpsFailure, .failBus1, .failServo]
        let chosen = pool.randomElement() ?? .failAhars
        let delaySecs = Int.random(in: 120...300)
        surpriseStatus = "Armed: random IFR failure will trigger silently in ~\(delaySecs / 60) min…"
        surpriseTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(delaySecs) * 1_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                link.set(chosen, to: 6)
                surpriseTask = nil
                surpriseStatus = "Surprise drill triggered! Identify & manage the failure."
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

    // MARK: - Tab 3: CoreMIDI Physical Knobs & Multi-Device Panel Sync

    private var hardwareTab: some View {
        Form {
            Section("RealSimGear GFC 500 (Native USB-Serial · Zero Plugins)") {
                Toggle("Auto-Connect RealSimGear GFC 500", isOn: $rsg.enabled)
                Toggle("Physical GFC 500 Mode (Show GI 275 Standby on Screen)", isOn: $rsg.physicalReplacesOnScreen)
                HStack {
                    Circle().fill(rsg.isConnected ? Color.green : Color.orange).frame(width: 10, height: 10)
                    Text(rsg.statusText).font(.subheadline)
                    Spacer()
                    if rsg.isConnected {
                        Button("Disconnect") { rsg.disconnect() }
                    } else {
                        Button("Scan USB") { rsg.scanAndConnect() }
                    }
                }
                if !rsg.availablePorts.isEmpty {
                    Picker("USB Serial Port", selection: Binding(
                        get: { rsg.selectedPort },
                        set: { rsg.connect(port: $0) }
                    )) {
                        Text("None").tag("")
                        ForEach(rsg.availablePorts, id: \.self) { port in
                            Text(URL(fileURLWithPath: port).lastPathComponent).tag(port)
                        }
                    }
                }
                if !rsg.deviceBanner.isEmpty {
                    LabeledContent("Firmware", value: rsg.deviceBanner).font(.caption.monospaced())
                }
                LabeledContent("Last Serial Token", value: rsg.lastRawToken).font(.caption.monospaced())
                DisclosureGroup("Customize / Learn GFC 500 Tokens") {
                    ForEach(RealSimGearGFC500.GFCAction.allCases) { action in
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(action.rawValue).font(.subheadline)
                                Text(rsg.customBindings[action] ?? "Default RSG mapping")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if rsg.learningAction == action {
                                Button("Press / Turn…") { rsg.learningAction = nil }
                                    .buttonStyle(.borderedProminent).tint(.orange)
                            } else {
                                Button("Learn") { rsg.learningAction = action }
                                    .buttonStyle(.bordered)
                            }
                            if rsg.customBindings[action] != nil {
                                Button(role: .destructive) { rsg.clearCustomBinding(for: action) } label: {
                                    Image(systemName: "xmark.circle")
                                }
                                .accessibilityLabel("Clear binding for \(action.rawValue)")
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    if !rsg.customBindings.isEmpty {
                        Button("Reset All to RSG Defaults", role: .destructive) { rsg.clearAllCustomBindings() }
                    }
                }
            }

            Section("Multi-Device Mac ↔ iPad Live Panel Sync") {
                Picker("Sync Role", selection: $panelSync.role) {
                    ForEach(PanelSync.Role.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                LabeledContent("Status", value: panelSync.status)
                Text("Run Mac as Master (PFD + MFD driving X-Plane) and your iPad as Companion (touchscreen GTN 650Xi) on the same Wi-Fi — flight plans, OBS, VNAV, and ForeFlight imports stay 100% synced.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Garmin Cockpit Audio & Voice Callouts") {
                Toggle("Master Cockpit Audio (Cavalry Charge, C-Chord)", isOn: $audio.enabled)
                Toggle("Voice Callouts (Minimums, 500, Traffic, Terrain)", isOn: $audio.voiceEnabled)
                    .disabled(!audio.enabled)
                HStack {
                    Button("Test Cavalry Charge") { audio.playAutopilotDisconnect() }
                    Spacer()
                    Button("Test Minimums") { audio.callMinimums() }
                }
            }

            Section("CoreMIDI Physical Rotary Knobs (X-Touch Mini / Encoders)") {
                HStack {
                    Text(midi.connectedSources.isEmpty ? "No MIDI devices connected" : midi.connectedSources.joined(separator: ", "))
                        .font(.caption).foregroundStyle(midi.connectedSources.isEmpty ? Color.secondary : Color.green)
                    Spacer()
                    Button("Rescan") { midi.refreshSources() }
                }
                Toggle("Relative Endless Encoders (e.g. X-Touch MC Mode)", isOn: $midi.relativeEncoders)
                LabeledContent("Last MIDI Event", value: midi.lastEventDescription)
                    .font(.caption.monospaced())

                ForEach(MIDIKnobController.Action.allCases) { action in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(action.rawValue).font(.subheadline)
                            Text(midi.bindings[action]?.label ?? "Not bound")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if midi.learningAction == action {
                            Button("Twist / Press…") { midi.learningAction = nil }
                                .buttonStyle(.borderedProminent).tint(.orange)
                        } else {
                            Button("Learn") { midi.learningAction = action }
                                .buttonStyle(.bordered)
                        }
                        if midi.bindings[action] != nil {
                            Button(role: .destructive) { midi.clearBinding(for: action) } label: {
                                Image(systemName: "xmark.circle")
                            }
                            .accessibilityLabel("Clear binding for \(action.rawValue)")
                            .buttonStyle(.plain)
                        }
                    }
                }
                if !midi.bindings.isEmpty {
                    Button("Clear All MIDI Bindings", role: .destructive) { midi.clearAllBindings() }
                }
            }
        }
    }
}
