import SwiftUI

/// Free-Flight AI IFR Controller view hosted inside `CommsCoachView` when `atc.atcMode == .freeFlightAI`.
/// Supports 1-tap GTN flight filing, Keychain Gemini API key setup, Precision IFR vs Live 1 modes,
/// press-and-hold PTT with live mic meter, active clearance pills, Copy-by-Ear transcript, and VHF DSP settings.
struct FreeFlightAIView: View {
    @Environment(\.cockpitLink) private var link
    @EnvironmentObject private var navigator: Navigator
    @EnvironmentObject private var atc: ATCEngine
    @EnvironmentObject private var keyboard: KeyboardShortcutManager

    @State private var depInput = ""
    @State private var dstInput = ""
    @State private var routeInput = "Direct"
    @State private var cruiseAlt = 6000
    @State private var flightRules: FlightRules = .ifr
    @State private var practiceLoop = false
    @State private var manualCallText = ""
    @State private var showGeminiSettings = false
    @State private var apiKeyDraft = ""
    @State private var elevenLabsDraft = ""
    @State private var vhfFilterOn = CockpitAudio.shared.vhfDSP.vhfFilterEnabled
    @State private var subTab: Int = 0 // 0 = Free-Flight IFR, 1 = Rapid-Fire Readback Drills
    @StateObject private var drillEngine = ReadbackDrillEngine()
    @State private var drillTypedReadback = ""

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    topStatusStrip
                    Picker("AI Mode", selection: $subTab) {
                        Text("Free-Flight IFR").tag(0)
                        Text("Readback Drills").tag(1)
                    }
                    .pickerStyle(.segmented)

                    if showGeminiSettings {
                        geminiSettingsCard
                    }

                    if subTab == 1 {
                        readbackDrillsCard
                    } else if let flight = atc.filedIFRFlight {
                        activeClearanceCard(flight)
                        pttControlCard
                        if let suggestion = atc.aiLastSuggestion, atc.coachMode != .checkride {
                            suggestionCard(suggestion)
                        }
                        if let warning = atc.frequencyWarning {
                            warningBanner(warning)
                        }
                        if !atc.liveChecks.isEmpty {
                            liveChecksCard
                        }
                        transcriptCard
                            .id("transcriptTop")
                    } else {
                        flightFilingCard
                    }
                }
                .padding(10)
            }
            .onChange(of: atc.transcript.last?.id) { _, _ in
                withAnimation {
                    proxy.scrollTo("transcriptTop", anchor: .top)
                }
            }
        }
        .onAppear {
            prefillFromNavigator()
            vhfFilterOn = CockpitAudio.shared.vhfDSP.vhfFilterEnabled
        }
    }

    // MARK: - Top Status & Settings Strip

    private var topStatusStrip: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(atc.aiIsThinking ? Color.yellow : (atc.hasGeminiAPIKey && !atc.aiUsingOfflineFallback ? Color.green : Color.orange))
                .frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 1) {
                Text(atc.aiStatusLine)
                    .font(.caption.bold().monospaced())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let atis = atc.activeATISStation {
                    Text("RX: \(atis)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.cyan)
                }
            }
            Spacer()
            Button {
                showGeminiSettings.toggle()
                CockpitHaptics.softkeyTap()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: atc.hasGeminiAPIKey ? "sparkles" : "key.fill")
                    Text(atc.hasActiveProviderKey ? atc.aiProvider.displayName : "Add Key")
                }
                .font(.caption.bold())
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(showGeminiSettings ? Color.cyan : (atc.hasGeminiAPIKey ? Color(white: 0.22) : Color.orange), in: Capsule())
                .foregroundStyle(showGeminiSettings || !atc.hasGeminiAPIKey ? .black : .white)
            }
            .buttonStyle(.plain)
        }
        .padding(8)
        .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Gemini Settings & Keychain Card

    private var geminiSettingsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("AI ATC SETTINGS")
                .font(.caption2.bold())
                .foregroundStyle(.cyan)
            Text("AI ATC is optional. All avionics panels and the offline ATC trainer work fully without any API key.")
                .font(.caption2)
                .foregroundStyle(.gray)

            Picker("Provider", selection: $atc.aiProvider) {
                ForEach(AIProviderID.allCases) { provider in
                    Text(provider.displayName).tag(provider)
                }
            }
            .pickerStyle(.segmented)

            HStack {
                Text(ProviderKeychain.hasKey(atc.aiProvider.keySlot) ? "Keychain Connected" : "Offline Fallback Active")
                    .font(.caption2)
                    .foregroundStyle(ProviderKeychain.hasKey(atc.aiProvider.keySlot) ? .green : .orange)
                Spacer()
            }

            HStack(spacing: 6) {
                SecureField(atc.aiProvider.keyPlaceholder, text: $apiKeyDraft)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospaced())
                    .foregroundStyle(.primary)
                Button("Save") {
                    atc.saveProviderAPIKey(apiKeyDraft, provider: atc.aiProvider)
                    apiKeyDraft = ""
                    CockpitHaptics.softkeyTap()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button("Test Key") {
                    atc.testSelectedProviderKey()
                    CockpitHaptics.softkeyTap()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!ProviderKeychain.hasKey(atc.aiProvider.keySlot) || atc.aiIsTestingKey)

                if ProviderKeychain.hasKey(atc.aiProvider.keySlot) {
                    Button("Remove Key") {
                        atc.clearProviderAPIKey(atc.aiProvider)
                        CockpitHaptics.softkeyTap()
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .controlSize(.small)
                }
            }

            if ATCRealtimeCapability.supportsRealtimeVoice(atc.aiProvider) {
                Picker("Voice Mode", selection: $atc.aiPipelineMode) {
                    ForEach(GeminiATCPipelineMode.allCases) { mode in
                        Text(mode.transportLabel).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: atc.aiPipelineMode) { _, mode in
                    if mode == .liveRealtime && ProviderKeychain.hasKey(atc.aiProvider.keySlot) && atc.filedIFRFlight != nil {
                        Task { await atc.connectRealtimeSession() }
                    } else {
                        atc.disconnectAllRealtimeSessions()
                    }
                }
            } else {
                Text("Claude is Hybrid PTT only (no API audio).")
                    .font(.caption2)
                    .foregroundStyle(.gray)
            }

            Picker("Controller Voice", selection: $atc.aiVoiceEngine) {
                ForEach(ATCVoiceEngine.allCases) { engine in
                    Text(engine.displayName).tag(engine)
                }
            }
            .pickerStyle(.menu)
            .font(.caption)
            Text("Used when controller responses are generated as text. Live voice sessions use built-in audio.")
                .font(.caption2)
                .foregroundStyle(.gray)

            if atc.aiVoiceEngine == .elevenLabs {
                SecureField("Paste your ElevenLabs API key", text: $elevenLabsDraft)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospaced())
                    .foregroundStyle(.primary)
                HStack {
                    Button("Save ElevenLabs Key") {
                        atc.saveElevenLabsAPIKey(elevenLabsDraft)
                        elevenLabsDraft = ""
                    }
                    .controlSize(.small)
                    Button("Test Key") { atc.testElevenLabsKey() }
                        .controlSize(.small)
                    if atc.hasElevenLabsKey {
                        Button("Remove Key") { atc.clearElevenLabsAPIKey() }
                            .controlSize(.small)
                    }
                }
            }

            Toggle("VHF AM Radio Headset Filter (300–3kHz + Static)", isOn: $vhfFilterOn)
                .font(.caption)
                .onChange(of: vhfFilterOn) { _, on in
                    CockpitAudio.shared.vhfDSP.vhfFilterEnabled = on
                }

            Toggle("Ambient Party-Line Traffic Chatter", isOn: $atc.aiPartyLineEnabled)
                .font(.caption)

            Toggle("Proactive Handoffs & Deviation Callouts", isOn: $atc.proactiveHandoffsEnabled)
                .font(.caption)

            if let testStatus = atc.aiTestStatus {
                Text(testStatus)
                    .font(.caption2.monospaced())
                    .foregroundStyle(testStatus.hasPrefix("✓") ? .green : (testStatus.hasPrefix("✗") ? .red : .yellow))
            }
        }
        .padding(10)
        .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10).stroke(Color.cyan.opacity(0.45), lineWidth: 1)
        }
    }

    // MARK: - 1-Tap IFR Flight Filing Card

    private var flightFilingCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("FILE FREE-FLIGHT IFR PLAN")
                .font(.caption.bold())
                .foregroundStyle(.cyan)

            Text("Fly any airport or approach in X-Plane 12 or Offline Bench Mode with real FAA 7110.65 ATC, live frequency tuning, PTAC vectors-to-final, and compliance monitoring.")
                .font(.caption2)
                .foregroundStyle(.gray)

            Picker("Flight Rules", selection: $flightRules) {
                ForEach(FlightRules.allCases) { rules in
                    Text(rules.rawValue).tag(rules)
                }
            }
            .pickerStyle(.segmented)

            HStack(spacing: 8) {
                Button {
                    atc.fileActiveGTNFlightPlan(flightRules: flightRules, cruiseAltitudeFt: cruiseAlt, practiceLoop: false)
                    CockpitHaptics.modeEngage()
                } label: {
                    Label("File Active GTN Plan", systemImage: "paperplane.fill")
                        .font(.caption.bold())
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(Color.cyan, in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(.black)
                }
                .buttonStyle(.plain)

                Button {
                    atc.fileActiveGTNFlightPlan(flightRules: flightRules, cruiseAltitudeFt: max(3000, min(cruiseAlt, 5000)), practiceLoop: true)
                    CockpitHaptics.modeEngage()
                } label: {
                    Label("Practice Approaches", systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption.bold())
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(Color(white: 0.24), in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }

            Divider().background(Color(white: 0.25))

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("DEP").font(.caption2).foregroundStyle(.gray)
                    TextField("KUZA", text: $depInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption.monospaced())
                        .foregroundStyle(.primary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("DEST").font(.caption2).foregroundStyle(.gray)
                    TextField("KGSP", text: $dstInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption.monospaced())
                        .foregroundStyle(.primary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("CRUISE FT").font(.caption2).foregroundStyle(.gray)
                    Picker("Alt", selection: $cruiseAlt) {
                        ForEach([3000, 4000, 5000, 6000, 7000, 8000, 9000, 10000, 11000, 12000], id: \.self) { alt in
                            Text("\(alt)").tag(alt)
                        }
                    }
                    .pickerStyle(.menu)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("ROUTE").font(.caption2).foregroundStyle(.gray)
                TextField("Direct or V-airways / fixes", text: $routeInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospaced())
                    .foregroundStyle(.primary)
            }

            Button {
                let d = depInput.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                let a = dstInput.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                let dep = d.isEmpty ? "KUZA" : d
                let dst = a.isEmpty ? dep : a
                let flight = FiledIFRFlight(
                    departure: dep,
                    destination: dst,
                    alternate: "",
                    route: routeInput.trimmingCharacters(in: .whitespacesAndNewlines),
                    cruiseAltitudeFt: cruiseAlt,
                    equipmentSuffix: "/G",
                    practiceApproachLoop: dep == dst,
                    flightRules: flightRules
                )
                atc.startFreeFlightIFR(flight: flight)
                CockpitHaptics.modeEngage()
            } label: {
                Text("FILE CUSTOM \(flightRules.rawValue.uppercased()) FLIGHT")
                    .font(.caption.bold())
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background(Color.green.opacity(0.85), in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(.black)
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Active Clearance Pills Card

    private func activeClearanceCard(_ flight: FiledIFRFlight) -> some View {
        let c = atc.activeIFRClearance
        let targetFreqKhz = (c.handoffState == .issued ? c.pendingHandoff?.frequencyKhz : nil) ?? c.activeFacilityFreqKhz
        let targetName = (c.handoffState == .issued ? c.pendingHandoff?.stationName : nil) ?? c.activeFacilityName
        let freqStr = targetFreqKhz > 0 ? String(format: "%.3f", Double(targetFreqKhz) / 1000.0) : "---"
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(flight.routeBadge)
                    .font(.caption.bold().monospaced())
                    .foregroundStyle(.cyan)
                Spacer()
                if atc.coachMode == .guided && targetFreqKhz > 0 {
                    Button("Tune \(freqStr)") {
                        link?.set(.com1Active, to: Double(targetFreqKhz))
                        link?.set(.micSelect, to: 6)
                        link?.set(.listenCom1, to: 1)
                        CockpitHaptics.softkeyTap()
                    }
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.cyan.opacity(0.25), in: Capsule())
                    .foregroundStyle(.cyan)
                    .buttonStyle(.plain)
                }
                Button("End Flight") {
                    atc.endFreeFlightIFR()
                    CockpitHaptics.softkeyTap()
                }
                .font(.caption2.bold())
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.red.opacity(0.25), in: Capsule())
                .foregroundStyle(.red)
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    clearancePill(label: targetName.isEmpty ? "ATC" : targetName, value: freqStr, color: c.handoffState == .issued ? .orange : .cyan)
                    if let alt = c.assignedAltFt {
                        clearancePill(label: "ALT", value: "\(alt)", color: .green)
                    }
                    if let hdg = c.assignedHdgMag {
                        clearancePill(label: "HDG", value: String(format: "%03d°", hdg), color: .green)
                    }
                    if let sqk = c.assignedSquawk {
                        clearancePill(label: "SQK", value: String(format: "%04d", sqk), color: .yellow)
                    }
                    if let app = c.clearedApproach {
                        clearancePill(label: "CLR", value: app, color: .magenta)
                    } else if let fix = c.clearedDirectFix {
                        clearancePill(label: "DCT", value: fix, color: .magenta)
                    }
                }
            }
        }
        .padding(10)
        .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 10))
    }

    private func clearancePill(label: String, value: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.caption2).foregroundStyle(.gray)
            Text(value).font(.caption2.bold().monospaced()).foregroundStyle(color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color(white: 0.19), in: Capsule())
    }

    // MARK: - Hold-to-Talk PTT & Quick Radio Actions

    private var pttControlCard: some View {
        VStack(spacing: 8) {
            // Reliable Tap-to-Talk / Tap-to-Send PTT button (plus Hold-Spacebar hardware PTT!)
            Button {
                CockpitHaptics.softkeyTap()
                atc.handlePTTPress()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: atc.isListeningMic ? "mic.fill" : "mic")
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(atc.isListeningMic ? "TRANSMITTING · TAP TO SEND" : "TAP TO TALK · OR HOLD [\(keyboard.bindingLabel(for: .pttHold))]")
                            .font(.caption.bold())
                        if atc.isListeningMic && !atc.liveSpokenText.isEmpty {
                            Text(atc.liveSpokenText)
                                .font(.caption2)
                                .lineLimit(1)
                                .foregroundStyle(.white.opacity(0.9))
                        } else {
                            Text("Hold \(keyboard.bindingLabel(for: .pttHold)) on keyboard to talk, release to send")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.75))
                        }
                    }
                    Spacer()
                    if atc.isListeningMic {
                        GeometryReader { g in
                            Capsule()
                                .fill(Color.white)
                                .frame(width: max(4, g.size.width * CGFloat(atc.micInputLevel)), height: 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(width: 48, height: 8)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .background(atc.isListeningMic ? Color.red : Color.blue.opacity(0.85), in: RoundedRectangle(cornerRadius: 10))
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)

            // Quick radio chips
            HStack(spacing: 6) {
                quickChip("Say Again") { atc.sayAgain() }
                quickChip("Numbers") { atc.sayAgainNumbers() }
                quickChip("Unable") { atc.sendFreeFlightTextCall("Unable, \(atc.shortCallsign).") }
                quickChip("Req Direct") {
                    if let next = navigator.plan.last?.ident {
                        atc.sendFreeFlightTextCall("\(atc.activeIFRClearance.activeFacilityName), \(atc.shortCallsign), request direct \(next).")
                    }
                }
            }

            // Optional silent/typed radio call bar
            HStack(spacing: 6) {
                TextField("Or type radio call (quiet mode)...", text: $manualCallText)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .onSubmit { submitTypedCall() }
                Button("TX") { submitTypedCall() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(manualCallText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || atc.aiIsThinking)
            }
        }
        .padding(10)
        .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    private func quickChip(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            CockpitHaptics.softkeyTap()
            action()
        } label: {
            Text(title)
                .font(.caption2.bold())
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(Color(white: 0.20), in: RoundedRectangle(cornerRadius: 6))
                .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
    }

    private func submitTypedCall() {
        let text = manualCallText
        manualCallText = ""
        atc.sendFreeFlightTextCall(text)
    }

    // MARK: - Suggestion, Warning, Live Checks & Transcript Cards

    private func suggestionCard(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("SUGGESTED PHRASEOLOGY (\(atc.coachMode.rawValue.uppercased()))")
                .font(.caption2.bold())
                .foregroundStyle(.green)
            Text(text)
                .font(.caption)
                .foregroundStyle(.white)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.green.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
    }

    private func warningBanner(_ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            Text(text).font(.caption2).foregroundStyle(.yellow)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.yellow.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
    }

    private var liveChecksCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("LIVE COCKPIT CHECKS")
                .font(.caption2.bold())
                .foregroundStyle(.gray)
            ForEach(atc.liveChecks) { chk in
                HStack(spacing: 6) {
                    Image(systemName: chk.satisfied ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(chk.satisfied ? .green : .orange)
                        .font(.caption)
                    Text(chk.label).font(.caption2.bold())
                    Spacer()
                    Text(chk.detail).font(.caption2.monospaced()).foregroundStyle(.gray)
                }
            }
        }
        .padding(8)
        .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private var transcriptCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("RADIO TRANSCRIPT")
                .font(.caption2.bold())
                .foregroundStyle(.gray)
            ForEach(atc.transcript.suffix(20).reversed()) { entry in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(entry.station)
                            .font(.caption2.bold().monospaced())
                            .foregroundStyle(entry.speaker == .pilot ? .cyan : (entry.speaker == .atis ? .yellow : .green))
                        if let badge = entry.badge {
                            Text(badge)
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color(white: 0.24), in: Capsule())
                        }
                        Spacer()
                    }
                    if entry.isMasked {
                        Button("Tap to reveal Copy-by-Ear clearance") {
                            atc.revealTranscriptEntry(entry.id)
                        }
                        .font(.caption2.italic())
                        .foregroundStyle(.orange)
                        .buttonStyle(.plain)
                    } else {
                        Text(entry.text).font(.caption).foregroundStyle(.white)
                    }
                }
                .padding(7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 7))
            }
        }
    }

    // MARK: - Rapid-Fire IFR Readback Drills (ATC One Style)

    private var readbackDrillsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("RAPID-FIRE IFR & VFR RADIO DRILLS")
                    .font(.caption.bold())
                    .foregroundStyle(.cyan)
                Spacer()
                if !drillEngine.missedQueue.isEmpty {
                    Text("\(drillEngine.missedQueue.count) to retry")
                        .font(.caption2.bold().monospaced())
                        .foregroundStyle(.orange)
                }
                if drillEngine.drillsCompleted > 0 {
                    Text("Streak \(drillEngine.currentStreak) · Avg \(drillEngine.averageScorePct)%")
                        .font(.caption2.bold().monospaced())
                        .foregroundStyle(.green)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(ReadbackDrillCategory.allCases) { cat in
                        Button(cat.rawValue) {
                            drillEngine.category = cat
                            CockpitHaptics.softkeyTap()
                        }
                        .font(.caption2.bold())
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(drillEngine.category == cat ? Color.cyan : Color(white: 0.20), in: Capsule())
                        .foregroundStyle(drillEngine.category == cat ? .black : .white)
                        .buttonStyle(.plain)
                    }
                }
            }

            if let drill = drillEngine.currentDrill {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(drill.station.uppercased())
                            .font(.caption2.bold().monospaced())
                            .foregroundStyle(.yellow)
                        Spacer()
                        if drillEngine.isRepeatingMissed {
                            Text("REPEAT MISSED")
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.25), in: Capsule())
                                .foregroundStyle(.orange)
                        }
                        Text(drill.category.rawValue)
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.cyan.opacity(0.2), in: Capsule())
                            .foregroundStyle(.cyan)
                    }

                    if drillEngine.isClearanceRevealed {
                        Text(drill.clearanceText)
                            .font(.caption)
                            .foregroundStyle(.white)
                    } else {
                        Button("Copy by ear on EFB · Tap to reveal clearance") {
                            drillEngine.isClearanceRevealed = true
                        }
                        .font(.caption.italic())
                        .foregroundStyle(.orange)
                        .buttonStyle(.plain)
                    }

                    HStack(spacing: 6) {
                        quickChip("Say Again") { drillEngine.replay(atc: atc, numbersOnly: false) }
                        quickChip("Numbers") { drillEngine.replay(atc: atc, numbersOnly: true) }
                        quickChip("Next Drill") { drillEngine.nextDrill(atc: atc) }
                    }
                }
                .padding(9)
                .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 8))

                // Readback input (voice PTT or typed)
                HStack(spacing: 6) {
                    TextField("Type or dictate your readback...", text: $drillTypedReadback)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .onSubmit { submitDrillReadback() }
                    Button("Grade") { submitDrillReadback() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(drillTypedReadback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                // Reliable Tap-to-Speak / Tap-to-Grade voice button for readback drills
                Button {
                    CockpitHaptics.softkeyTap()
                    if atc.isListeningMic {
                        let spoken = atc.liveSpokenText
                        atc.stopVoiceRecognition(evaluate: false)
                        drillEngine.evaluatePilotReadback(spoken, atc: atc)
                    } else {
                        atc.startVoiceRecognition()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: atc.isListeningMic ? "mic.fill" : "mic")
                        Text(atc.isListeningMic ? "RECORDING · TAP TO GRADE READBACK" : "TAP TO SPEAK READBACK")
                            .font(.caption.bold())
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity)
                    .background(atc.isListeningMic ? Color.red : Color.blue.opacity(0.85), in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                if let res = drillEngine.lastResult {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Image(systemName: res.passed ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(res.passed ? .green : .orange)
                            Text(res.passed ? "READBACK CORRECT (\(res.scorePct)%)" : "CHECK READBACK (\(res.scorePct)%)")
                                .font(.caption.bold())
                                .foregroundStyle(res.passed ? .green : .orange)
                        }
                        Text("You: \"\(res.spokenText)\"").font(.caption2).foregroundStyle(.gray)
                        if !res.matched.isEmpty {
                            Text("Matched: \(res.matched.joined(separator: ", "))").font(.caption2).foregroundStyle(.green)
                        }
                        if !res.missed.isEmpty {
                            Text("Missed: \(res.missed.joined(separator: ", "))").font(.caption2).foregroundStyle(.red)
                        }
                        Text("Ideal: \(drill.idealReadback)").font(.caption2).foregroundStyle(.cyan)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 8))
                }
            } else {
                Button {
                    drillEngine.nextDrill(atc: atc)
                    CockpitHaptics.modeEngage()
                } label: {
                    Label("START RAPID-FIRE READBACK DRILL", systemImage: "bolt.fill")
                        .font(.caption.bold())
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background(Color.cyan, in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(.black)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    private func submitDrillReadback() {
        let text = drillTypedReadback
        drillTypedReadback = ""
        drillEngine.evaluatePilotReadback(text, atc: atc)
    }

    private func prefillFromNavigator() {
        if depInput.isEmpty, let first = navigator.plan.first?.ident {
            depInput = first
        }
        if dstInput.isEmpty, let last = navigator.plan.last?.ident {
            dstInput = last
        }
        if navigator.plan.count > 2 {
            routeInput = navigator.plan.dropFirst().dropLast().map(\.ident).joined(separator: " ")
        }
    }
}

private extension Color {
    static let magenta = Color(red: 1.0, green: 0.22, blue: 0.88)
}
