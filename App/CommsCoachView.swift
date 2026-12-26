import SwiftUI

/// Interactive Virtual ATC, Real-Frequency ATIS, External-EFB Copy-by-Ear Clearance Trainer,
/// Yoke-Style Press-and-Hold PTT, and Live Cockpit-Step Checklist.
struct CommsCoachView: View {
    @EnvironmentObject private var link: XPlaneLink
    @EnvironmentObject private var navigator: Navigator
    @EnvironmentObject private var simulator: FlightSimulator
    @EnvironmentObject private var atc: ATCEngine
    var onClose: (() -> Void)? = nil
    var onOpenScenarios: (() -> Void)? = nil

    @State private var peekScript = false
    @State private var showAllSteps = false
    @State private var showPaceSettings = false
    @State private var isHoldingPTT = false

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().background(Color(white: 0.25))

            if atc.atcMode == .freeFlightAI {
                FreeFlightAIView()
            } else if let scenario = atc.activeScenario {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        statusBanner(scenario)
                        if showPaceSettings {
                            efbSettingsCard
                        }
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
        .onAppear { atc.markATCRead() }
        .onChange(of: atc.hasUnreadATC) { _, _ in atc.markATCRead() }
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
                    showPaceSettings.toggle()
                    CockpitHaptics.softkeyTap()
                } label: {
                    Image(systemName: showPaceSettings ? "slider.horizontal.2.square.on.square" : "slider.horizontal.3")
                        .font(.body)
                        .foregroundStyle(showPaceSettings ? .cyan : .gray)
                }
                .accessibilityLabel("Copy-by-ear and pace settings")
                .buttonStyle(.plain)
                .help("EFB Copy-by-Ear & Controller Pace settings")

                Button {
                    showAllSteps.toggle()
                    CockpitHaptics.softkeyTap()
                } label: {
                    Image(systemName: showAllSteps ? "list.bullet.circle.fill" : "list.bullet.circle")
                        .font(.title3)
                        .foregroundStyle(showAllSteps ? .cyan : .gray)
                }
                .accessibilityLabel("Show all mission steps")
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
                    .accessibilityLabel("Close")
                    .buttonStyle(.plain)
                }
            }

            // Operating Mode (Scripted Scenarios vs Free-Flight AI IFR) + Coach Mode
            HStack(spacing: 8) {
                Picker("Mode", selection: $atc.atcMode) {
                    ForEach(ATCMode.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 168)

                Picker("Coach", selection: $atc.coachMode) {
                    ForEach(RadioCoachMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(white: 0.12))
    }

    // MARK: - EFB Scratchpad & Controller Pace Settings Card

    private var efbSettingsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("EXTERNAL EFB SCRATCHPAD & ATC PACING")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.cyan)

            HStack {
                Text("Controller Pace").font(.caption2).foregroundStyle(.gray)
                Spacer()
                Picker("Pace", selection: $atc.controllerPace) {
                    ForEach(ControllerPace.allCases) { p in
                        Text(p.rawValue).tag(p)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 195)
            }

            Toggle("Copy-by-Ear (Mask Clearance Text Until Read Back)", isOn: $atc.copyByEarEnabled)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.caption2)

            Toggle("Auto-Pause Sim When Copying Airborne Clearances", isOn: $atc.autoPauseWhileCopying)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.caption2)

            Toggle("Proactive ATC Handoffs (Climb / Arrival / Final)", isOn: $atc.proactiveHandoffsEnabled)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.caption2)
        }
        .padding(10)
        .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Status Banner (Phase, IMC/Breakout, ATIS)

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

                // Live IMC / Breakout visibility badge
                Text(simulator.visibilityBanner)
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background((simulator.isInIMC ? Color.purple : Color.green).opacity(0.22), in: Capsule())
                    .foregroundStyle(simulator.isInIMC ? .purple : .green)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                Spacer(minLength: 0)
            }

            if let atis = atc.activeATISStation {
                Label(atis, systemImage: "speaker.wave.2.fill")
                    .font(.caption2.bold())
                    .foregroundStyle(.yellow)
            }

            if !atc.copyByEarEnabled || atc.copiedDepartureATIS || atc.copiedDestinationATIS {
                Text(s.weather.metarSummary)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.gray)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Tune ATIS/AWOS to copy weather onto your EFB scratchpad.")
                    .font(.caption2.italic())
                    .foregroundStyle(.gray)
            }
        }
    }

    // MARK: - Active Step Card & PTT

    private func activeStepCard(_ step: ATCStep) -> some View {
        let awaitingReadback = step.initialTransmitted && !step.readbackCompleted && step.pilotReadbackScript != nil
        let maskReadbackHint = atc.copyByEarEnabled && step.maskClearanceText && awaitingReadback && !peekScript
        let showHints = (atc.coachMode == .guided && !maskReadbackHint) || (atc.coachMode == .prompted && peekScript) || (atc.coachMode == .guided && !awaitingReadback)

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
                        CockpitHaptics.softkeyTap()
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

            // Phraseology script box OR EFB Copy-by-Ear prompt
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
                        ScrollView(.horizontal, showsIndicators: false) {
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
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
            } else if awaitingReadback && atc.copyByEarEnabled {
                HStack(spacing: 8) {
                    Image(systemName: "pencil.and.outline").foregroundStyle(.yellow)
                    Text("Read back from your EFB scratchpad notes.")
                        .font(.caption.bold())
                        .foregroundStyle(.yellow)
                    Spacer()
                    if atc.coachMode != .checkride {
                        Button("Peek") { peekScript = true }
                            .font(.caption2.bold())
                            .foregroundStyle(.cyan)
                            .buttonStyle(.plain)
                    }
                }
                .padding(8)
                .background(Color.yellow.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            } else if atc.coachMode == .prompted {
                Button("Peek Phraseology Script") { peekScript = true }
                    .font(.caption2.bold())
                    .foregroundStyle(.cyan)
            }

            // Targeted "Say Again" bar while awaiting readback (copying onto EFB scratchpad!)
            if awaitingReadback {
                HStack(spacing: 6) {
                    repeatChip("Say Again All", icon: "arrow.counterclockwise") { atc.sayAgain() }
                    repeatChip("Slower", icon: "tortoise.fill") { atc.sayAgainSlower() }
                    if step.numbersSummary != nil {
                        repeatChip("Numbers", icon: "number") { atc.sayAgainNumbers() }
                    }
                    if !simulator.phase.isOnGround {
                        repeatChip(simulator.isPaused ? "Resume" : "Pause", icon: simulator.isPaused ? "play.fill" : "pause.fill") {
                            simulator.togglePause()
                        }
                    }
                }
            }

            // Silent EFB Scratchpad Self-Check Card (when Voice Mic is OFF + Copy-by-Ear is ON)
            if atc.awaitingScratchpadSelfCheck {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Compare With Your EFB Scratchpad", systemImage: "checkmark.rectangle.stack.fill")
                        .font(.caption.bold())
                        .foregroundStyle(.cyan)
                    Text(step.atcResponse)
                        .font(.caption.monospaced())
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button {
                            peekScript = false
                            atc.confirmScratchpadSelfCheck()
                            CockpitHaptics.modeEngage()
                        } label: {
                            Text("Matches My Notes · Continue")
                                .font(.caption.bold())
                                .frame(maxWidth: .infinity, minHeight: 34)
                                .background(Color.green, in: RoundedRectangle(cornerRadius: 7))
                                .foregroundStyle(.black)
                        }
                        .buttonStyle(.plain)

                        Button {
                            atc.sayAgainSlower()
                        } label: {
                            Text("Replay Slower")
                                .font(.caption.bold())
                                .padding(.horizontal, 10).frame(minHeight: 34)
                                .background(Color(white: 0.24), in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(8)
                .background(Color.cyan.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            }

            // Real ATC "Negative — Verify" Readback Correction Banner (with 1-tap Accept escape hatch)
            if atc.needsReadbackCorrection {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.bubble.fill").foregroundStyle(.orange)
                        Text("ATC requested corrected readback — check your EFB notes and read back again.")
                            .font(.caption2.bold())
                            .foregroundStyle(.orange)
                    }
                    Button("Accept & Continue (Dictation Misheard)") {
                        peekScript = false
                        atc.acceptReadbackOverride()
                    }
                    .font(.caption2.bold())
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color.orange.opacity(0.22), in: Capsule())
                    .foregroundStyle(.orange)
                    .buttonStyle(.plain)
                }
                .padding(8)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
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

            // Live microphone transcription + audio level meter
            if atc.isListeningMic {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Circle().fill(.red).frame(width: 8, height: 8)
                        Text(atc.liveSpokenText.isEmpty ? "Listening… speak from your EFB notes, release or tap STOP" : atc.liveSpokenText)
                            .font(.caption.italic())
                            .foregroundStyle(.cyan)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color(white: 0.22))
                            Capsule().fill(Color.green)
                                .frame(width: max(6, geo.size.width * CGFloat(atc.micInputLevel)))
                        }
                    }
                    .frame(height: 4)
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
            }

            // Voice readback evaluation pills
            if let eval = atc.lastReadbackEvaluation {
                ScrollView(.horizontal, showsIndicators: false) {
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
            }

            // Primary PTT (supports both Tap-to-Toggle AND Yoke Press-and-Hold when Voice Mic is ON!)
            HStack(spacing: 8) {
                pttButton(step: step, awaitingReadback: awaitingReadback)

                if atc.voiceRecognitionEnabled {
                    Button {
                        peekScript = false
                        atc.simulateTransmissionNow()
                    } label: {
                        Text("1-Tap")
                            .font(.caption.bold())
                            .padding(.horizontal, 10).frame(minHeight: 40)
                            .background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .help("Complete call silently without speaking into mic")
                }

                Button { atc.sayAgain() } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .frame(width: 36, height: 40)
                        .background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 8))
                }
                .accessibilityLabel("Say again")
                .buttonStyle(.plain)
                .help("Say Again (Replay ATC audio)")

                Button {
                    peekScript = false
                    atc.skipCurrentStep()
                } label: {
                    Image(systemName: "forward.end.fill")
                        .frame(width: 36, height: 40)
                        .background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 8))
                }
                .accessibilityLabel("Skip to next step")
                .buttonStyle(.plain)
                .help("Skip to next ATC step")
            }

            // Voice recognition toggle & ground-phase shortcuts
            HStack(spacing: 10) {
                Toggle("Voice Mic Readback", isOn: $atc.voiceRecognitionEnabled)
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

    @ViewBuilder
    private func pttButton(step: ATCStep, awaitingReadback: Bool) -> some View {
        let label = HStack(spacing: 6) {
            Image(systemName: atc.isListeningMic ? "stop.circle.fill" : (atc.voiceRecognitionEnabled ? "mic.fill" : "dot.radiowaves.left.and.right"))
            Text(pttLabel(step: step, awaitingReadback: awaitingReadback))
                .font(.subheadline.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, minHeight: 40)
        .background(atc.isListeningMic ? Color.red : (awaitingReadback ? Color.orange : Color.green), in: RoundedRectangle(cornerRadius: 8))
        .foregroundStyle(atc.isListeningMic ? .white : .black)
        .cockpitTip(HoldToTalkTip(), arrowEdge: .top)

        if atc.voiceRecognitionEnabled {
            // Supports both quick tap-toggle AND press-and-hold (hold >= 0.35s then release to transmit)
            label
                .contentShape(Rectangle())
                .onTapGesture {
                    peekScript = false
                    atc.handlePTTPress()
                    CockpitHaptics.modeEngage()
                }
                .onLongPressGesture(minimumDuration: 0.30, maximumDistance: 40, pressing: { pressing in
                    if pressing && !atc.isListeningMic {
                        isHoldingPTT = true
                        peekScript = false
                        atc.beginHoldPTT()
                        CockpitHaptics.modeEngage()
                    } else if !pressing && isHoldingPTT {
                        isHoldingPTT = false
                        atc.endHoldPTT()
                    }
                }, perform: {})
        } else {
            Button {
                peekScript = false
                atc.handlePTTPress()
                CockpitHaptics.modeEngage()
            } label: {
                label
            }
            .buttonStyle(.plain)
        }
    }

    private func repeatChip(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            CockpitHaptics.softkeyTap()
            action()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.caption2)
                Text(title).font(.caption2.bold())
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(Color(white: 0.22), in: Capsule())
            .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
    }

    private func pttLabel(step: ATCStep, awaitingReadback: Bool) -> String {
        if atc.isListeningMic { return isHoldingPTT ? "RELEASE TO TRANSMIT" : "STOP & TRANSMIT" }
        if step.facility == .atis { return "COPY ATIS (\(step.frequencyMHz))" }
        if awaitingReadback {
            if atc.needsReadbackCorrection { return atc.voiceRecognitionEnabled ? "HOLD / TAP · RE-READ" : "RE-READBACK" }
            if atc.voiceRecognitionEnabled { return "HOLD / TAP · READBACK" }
            return atc.copyByEarEnabled && step.maskClearanceText ? "READY · CHECK EFB NOTES" : "PTT · READBACK"
        }
        return atc.voiceRecognitionEnabled ? "HOLD / TAP · SPEAK CALL" : "PTT · TRANSMIT"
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
                    Spacer()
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

    // MARK: - Radio Transcript Log (With Copy-by-Ear Masking)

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
                        if entry.isMasked {
                            Button {
                                atc.revealTranscriptEntry(entry.id)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "eye.slash.fill").font(.caption2)
                                    Text("Copy by ear on your EFB · Tap to reveal text")
                                        .font(.caption2.italic())
                                }
                                .foregroundStyle(.yellow)
                                .padding(.vertical, 3)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(entry.text)
                                .font(.caption2)
                                .foregroundStyle(Color(white: 0.88))
                                .fixedSize(horizontal: false, vertical: true)
                        }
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
            HStack(spacing: 8) {
                Button("Repeat Approach") {
                    atc.repositionAndSync(to: .finalApproach)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)

                if let onOpenScenarios {
                    Button("Next Scenario", action: onOpenScenarios)
                        .buttonStyle(.borderedProminent)
                        .tint(.cyan)
                }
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
