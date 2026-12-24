import SwiftUI

/// Interactive Virtual ATC, Real-Frequency ATIS, Radio Phraseology Coach, and Live Cockpit-Step Checklist.
/// Can be docked as a collapsible drawer in Offline Training Mode or opened in its own window (`Screen.atcCoach`).
struct CommsCoachView: View {
    @EnvironmentObject private var link: XPlaneLink
    @EnvironmentObject private var navigator: Navigator
    @EnvironmentObject private var simulator: FlightSimulator
    @EnvironmentObject private var atc: ATCEngine
    var onClose: (() -> Void)? = nil
    var onOpenScenarios: (() -> Void)? = nil

    @State private var peekScript = false
    @State private var showAllSteps = false

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().background(Color(white: 0.25))

            if let scenario = atc.activeScenario {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        statusBanner(scenario)
                        if let step = atc.currentStep {
                            activeStepCard(step)
                        } else if atc.missionComplete {
                            missionCompleteCard(scenario)
                        }
                        if !atc.liveChecks.isEmpty {
                            liveChecksCard
                        }
                        if showAllSteps {
                            allStepsCard
                        }
                        transcriptCard
                    }
                    .padding(10)
                }
            } else {
                emptyState
            }
        }
        .background(Color(white: 0.08))
        .foregroundStyle(.white)
    }

    // MARK: - Header

    private var headerBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "waveform.and.mic")
                    .foregroundStyle(.cyan)
                Text("ATC & RADIO COACH")
                    .font(.caption.bold())
                    .foregroundStyle(.cyan)
                    .lineLimit(1)
                if let s = atc.activeScenario {
                    Text("· \(s.routeBadge) · \(atc.tailNumber)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.gray)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 4)

                Button {
                    showAllSteps.toggle()
                    CockpitHaptics.softkeyTap()
                } label: {
                    Image(systemName: showAllSteps ? "list.bullet.circle.fill" : "list.bullet.circle")
                        .font(.title3)
                        .foregroundStyle(showAllSteps ? .cyan : .gray)
                }
                .buttonStyle(.plain)
                .help("Show all mission steps")

                if let onClose {
                    Button {
                        CockpitHaptics.softkeyTap()
                        onClose()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.gray)
                    }
                    .buttonStyle(.plain)
                }
            }

            // Full-width segmented mode picker (zero truncation of Guided / Prompted / Checkride)
            Picker("Coach", selection: $atc.coachMode) {
                ForEach(RadioCoachMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(white: 0.12))
    }

    // MARK: - Active Step & PTT

    private func statusBanner(_ s: FlightScenario) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("STEP \(min(atc.currentStepIndex + 1, max(1, atc.steps.count)))/\(max(1, atc.steps.count))")
                    .font(.caption2.bold().monospacedDigit())
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Color.cyan.opacity(0.22), in: Capsule())
                    .foregroundStyle(.cyan)

                Text(simulator.phase.rawValue.uppercased())
                    .font(.caption2.bold())
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Color.green.opacity(0.22), in: Capsule())
                    .foregroundStyle(.green)

                if let atis = atc.activeATISStation {
                    Label(atis, systemImage: "speaker.wave.2.fill")
                        .font(.caption2.bold())
                        .foregroundStyle(.yellow)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
            }
            Text(s.weather.metarSummary)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.gray)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func activeStepCard(_ step: ATCStep) -> some View {
        let awaitingReadback = step.initialTransmitted && !step.readbackCompleted && step.pilotReadbackScript != nil
        let showHints = atc.coachMode == .guided || (atc.coachMode == .prompted && peekScript)

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(step.title)
                        .font(.subheadline.bold())
                    HStack(spacing: 6) {
                        if atc.coachMode != .checkride {
                            Text("\(step.facilityName) · \(step.frequencyMHz)")
                                .font(.caption.bold().monospacedDigit())
                                .foregroundStyle(.cyan)
                        } else {
                            Text("\(step.facility.rawValue) · Look up freq on GTN")
                                .font(.caption.bold())
                                .foregroundStyle(.orange)
                        }
                    }
                }
                Spacer()
                if atc.coachMode == .guided {
                    Button("Load STBY") {
                        let mic = Int(link.values[.micSelect] ?? 6)
                        link.set(mic == 7 ? .com2Standby : .com1Standby, to: Double(step.frequencyKhz))
                    }
                    .font(.caption2.bold())
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color.cyan.opacity(0.2), in: Capsule())
                    .foregroundStyle(.cyan)
                    .buttonStyle(.plain)
                }
            }

            // Situation cue
            if atc.coachMode != .checkride {
                Text(step.situationCue)
                    .font(.caption)
                    .foregroundStyle(Color(white: 0.85))
            }

            // Phraseology script box (Guided, or Prompted with Peek)
            if showHints {
                VStack(alignment: .leading, spacing: 4) {
                    Text(awaitingReadback ? "READBACK PHRASEOLOGY:" : "SAY ON \(step.frequencyMHz):")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(awaitingReadback ? .yellow : .green)
                    Text(awaitingReadback ? (step.pilotReadbackScript ?? "") : step.pilotInitialScript)
                        .font(.caption.monospaced())
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                    if awaitingReadback && !step.readbackKeywords.isEmpty {
                        HStack(spacing: 4) {
                            Text("Must include:").font(.caption2).foregroundStyle(.gray)
                            ForEach(step.readbackKeywords, id: \.self) { kw in
                                Text(kw)
                                    .font(.caption2.bold().monospaced())
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Color.yellow.opacity(0.2), in: Capsule())
                                    .foregroundStyle(.yellow)
                            }
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
            } else if atc.coachMode == .prompted {
                Button("Peek Phraseology Script") { peekScript = true }
                    .font(.caption2.bold())
                    .foregroundStyle(.cyan)
            }

            // Frequency / MIC mismatch warning
            if let warn = atc.frequencyWarning {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(warn).font(.caption2).foregroundStyle(.orange)
                }
                .padding(6)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
            }

            // Live microphone transcription preview
            if atc.isListeningMic {
                HStack(spacing: 6) {
                    Circle().fill(.red).frame(width: 8, height: 8)
                    Text(atc.liveSpokenText.isEmpty ? "Listening… speak your radio call, then tap STOP & SEND" : atc.liveSpokenText)
                        .font(.caption.italic())
                        .foregroundStyle(.cyan)
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
            }

            // Voice readback evaluation pills
            if let eval = atc.lastReadbackEvaluation {
                HStack(spacing: 6) {
                    ForEach(eval.matched, id: \.self) { item in
                        Label(item, systemImage: "checkmark.circle.fill")
                            .font(.caption2.bold())
                            .foregroundStyle(.green)
                    }
                    ForEach(eval.missed, id: \.self) { item in
                        Label(item, systemImage: "xmark.circle.fill")
                            .font(.caption2.bold())
                            .foregroundStyle(.orange)
                    }
                }
            }

            // Primary PTT + Auxiliary Buttons
            HStack(spacing: 8) {
                Button {
                    peekScript = false
                    atc.handlePTTPress()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: atc.isListeningMic ? "stop.circle.fill" : (atc.voiceRecognitionEnabled ? "mic.fill" : "dot.radiowaves.left.and.right"))
                        Text(pttLabel(step: step, awaitingReadback: awaitingReadback))
                            .font(.subheadline.bold())
                    }
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(atc.isListeningMic ? Color.red : (awaitingReadback ? Color.orange : Color.green), in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(atc.isListeningMic ? .white : .black)
                }
                .buttonStyle(.plain)

                if atc.voiceRecognitionEnabled {
                    Button {
                        peekScript = false
                        atc.simulateTransmissionNow()
                    } label: {
                        Text("1-Tap")
                            .font(.caption.bold())
                            .padding(.horizontal, 10).frame(minHeight: 38)
                            .background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .help("Complete call silently without speaking into mic")
                }

                Button { atc.sayAgain() } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .frame(width: 36, height: 38)
                        .background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .help("Say Again (Replay ATC audio)")

                Button {
                    peekScript = false
                    atc.skipCurrentStep()
                } label: {
                    Image(systemName: "forward.end.fill")
                        .frame(width: 36, height: 38)
                        .background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .help("Skip to next ATC step")
            }

            // Voice recognition toggle & phase action shortcuts
            HStack(spacing: 10) {
                Toggle("Voice Mic Readback Check", isOn: $atc.voiceRecognitionEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.caption2)

                Spacer()

                if simulator.phase == .ramp {
                    quickSimButton("Taxi → RWY", color: .cyan) { simulator.startTaxi() }
                } else if simulator.phase == .taxi || simulator.phase == .holdShort {
                    quickSimButton("Takeoff Roll", color: .green) { simulator.beginTakeoffRoll() }
                }
            }
        }
        .padding(10)
        .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 10))
    }

    private func pttLabel(step: ATCStep, awaitingReadback: Bool) -> String {
        if atc.isListeningMic { return "STOP & TRANSMIT" }
        if step.facility == .atis { return "COPY ATIS (\(step.frequencyMHz))" }
        if awaitingReadback { return atc.voiceRecognitionEnabled ? "PTT · SPEAK READBACK" : "PTT · READBACK" }
        return atc.voiceRecognitionEnabled ? "PTT · SPEAK CALL" : "PTT · TRANSMIT"
    }

    private func quickSimButton(_ title: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.bold())
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(color.opacity(0.22), in: Capsule())
                .foregroundStyle(color)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Live Cockpit-Action Verification Card

    private var liveChecksCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("LIVE COCKPIT VERIFICATION")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.gray)
            ForEach(atc.liveChecks) { check in
                HStack(spacing: 8) {
                    Image(systemName: check.satisfied ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(check.satisfied ? .green : .gray)
                        .font(.subheadline)
                    Text(check.label)
                        .font(.caption.bold())
                        .foregroundStyle(check.satisfied ? .white : Color(white: 0.78))
                    Spacer(minLength: 4)
                    if !check.satisfied, atc.coachMode == .guided,
                       check.label.localizedCaseInsensitiveContains("Baro"),
                       let targetBaro = atc.activeScenario?.weather.altimeterInHg {
                        Button(String(format: "Set %.2f", targetBaro)) {
                            link.set(.baro, to: targetBaro)
                            atc.refreshLiveChecks()
                            CockpitHaptics.modeEngage()
                        }
                        .font(.caption2.bold().monospacedDigit())
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Color.cyan.opacity(0.22), in: Capsule())
                        .foregroundStyle(.cyan)
                        .buttonStyle(.plain)
                    }
                    Text(check.detail)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(check.satisfied ? .green : .orange)
                }
            }
        }
        .padding(10)
        .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - All Mission Steps (Expandable)

    private var allStepsCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("FLIGHT RADIO SEQUENCE")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.gray)
            ForEach(Array(atc.steps.enumerated()), id: \.element.id) { idx, st in
                HStack(spacing: 6) {
                    Image(systemName: st.completed ? "checkmark.circle.fill" : (idx == atc.currentStepIndex ? "arrow.right.circle.fill" : "circle"))
                        .foregroundStyle(st.completed ? .green : (idx == atc.currentStepIndex ? .cyan : .gray))
                        .font(.caption)
                    Text("\(idx + 1). \(st.title)")
                        .font(.caption2)
                        .foregroundStyle(idx == atc.currentStepIndex ? .white : .gray)
                    Spacer()
                    if atc.coachMode != .checkride {
                        Text(st.frequencyMHz)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.cyan)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { atc.currentStepIndex = idx; atc.refreshLiveChecks() }
            }
        }
        .padding(10)
        .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Radio Transcript Log

    private var transcriptCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("RADIO TRANSCRIPT")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.gray)
            if atc.transcript.isEmpty {
                Text("Tune ATIS or key PTT to begin radio communications.")
                    .font(.caption2).foregroundStyle(.gray)
            } else {
                ForEach(atc.transcript.prefix(12)) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(entry.station)
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(speakerColor(entry.speaker))
                            if let badge = entry.badge {
                                Text(badge)
                                    .font(.system(size: 9, weight: .bold))
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(speakerColor(entry.speaker).opacity(0.2), in: Capsule())
                                    .foregroundStyle(speakerColor(entry.speaker))
                            }
                            Spacer()
                            Text(entry.timestamp.formatted(date: .omitted, time: .shortened))
                                .font(.system(size: 9).monospacedDigit())
                                .foregroundStyle(.gray)
                        }
                        Text(entry.text)
                            .font(.caption2)
                            .foregroundStyle(Color(white: 0.88))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(6)
                    .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
        .padding(10)
        .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    private func missionCompleteCard(_ s: FlightScenario) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Mission Complete: \(s.title)", systemImage: "checkmark.seal.fill")
                .font(.headline)
                .foregroundStyle(.green)
            Text("Open Instructor (🎓) → Debrief to view your combined Radio/Procedure Score and FAA ACS Approach Profile.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let onOpenScenarios {
                Button("Choose Next Scenario", action: onOpenScenarios)
                    .buttonStyle(.borderedProminent)
                    .tint(.cyan)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.green.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "airplane.circle.fill").font(.largeTitle).foregroundStyle(.cyan)
            Text("No Offline Scenario Loaded").font(.headline)
            Text("Pick any of the 22 curated VFR/IFR missions or build a Free Flight between any two US airports.")
                .font(.caption).foregroundStyle(.gray).multilineTextAlignment(.center).padding(.horizontal)
            if let onOpenScenarios {
                Button("Browse 22 Scenarios", action: onOpenScenarios)
                    .buttonStyle(.borderedProminent).tint(.cyan)
            }
            Spacer()
        }
    }

    private func speakerColor(_ s: RadioTranscriptEntry.Speaker) -> Color {
        switch s {
        case .pilot: return .green
        case .atc: return .cyan
        case .atis: return .yellow
        case .coach: return .orange
        }
    }
}
