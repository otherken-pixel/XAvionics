import SwiftUI

/// Three-step dark-glass setup card that floats over a live, dimmed PFD.
struct FirstTimeSetupOverlay: View {
    @ObservedObject var setup: FirstTimeSetupController
    @ObservedObject var session: CockpitSessionState
    let metrics: CockpitLayoutMetrics
    let device: DeviceClass
    let discoveredHost: String?
    let localNetworkDeniedHint: Bool
    let onScan: () -> Void
    let onConnect: (String) -> Void
    let onBench: () -> Void
    let onPairCompanion: () -> Void
    let onApplyAircraft: () -> Void
    let onStartFlying: () -> Void
    let onRadioCheck: () -> Void

    @EnvironmentObject private var atc: ATCEngine
    @EnvironmentObject private var panelSync: PanelSync
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @FocusState private var focusedField: Field?
    @State private var keyDraft = ""
    @State private var elevenLabsDraft = ""

    private enum Field { case host, tail, key, pairing }

    var body: some View {
        ZStack {
            Color.black.opacity(0.40)
                .ignoresSafeArea()
                .accessibilityHidden(true)

            card
                .padding(metrics.safeAreaInsets)
                .padding(.horizontal, horizontalInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: cardAlignment)
        }
        .onAppear {
            announceStep()
            if setup.step == .connect { focusedField = .host }
        }
        .onChange(of: setup.step) { _, _ in announceStep() }
        .onChange(of: discoveredHost) { _, host in
            if host != nil {
                UIAccessibility.post(notification: .announcement, argument: "X-Plane found")
            }
        }
        .onKeyPress(.return) {
            handleReturn()
            return .handled
        }
        .onKeyPress(.escape) {
            if setup.step == .aiATC {
                onStartFlying()
            } else {
                setup.skipStep()
            }
            return .handled
        }
    }

    private var horizontalInset: CGFloat {
        switch metrics.posture {
        case .compactCover: return 12
        case .duoLandscape, .duoPortrait, .flexTabletop: return 10
        default: return 24
        }
    }

    private var cardAlignment: Alignment {
        if metrics.isDuoUnfolded { return .leading }
        return .center
    }

    private var cardWidth: CGFloat {
        if metrics.posture == .compactCover { return min(metrics.size.width - 24, 420) }
        if metrics.isDuoUnfolded {
            return max(280, metrics.verticalSplitDivision.leadingExtent(in: metrics.size) - 16)
        }
        if metrics.isMac { return 500 }
        return min(560, metrics.size.width - 48)
    }

    private var cardBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Group {
                switch setup.step {
                case .connect: connectStep
                case .aircraft: aircraftStep
                case .aiATC: aiStep
                }
            }
            .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                                              removal: .move(edge: .leading).combined(with: .opacity)))
        }
        .padding(metrics.posture == .compactCover ? 14 : 20)
    }

    private var card: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                ScrollView { cardBody }
                    .frame(maxHeight: min(metrics.size.height - 36, 680))
            } else {
                cardBody
            }
        }
        .frame(width: cardWidth)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.white.opacity(0.16), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.55), radius: 24, y: 10)
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(setup.connectionOnly ? "CONNECTION" : "SETUP  \(setup.step.rawValue) OF 3")
                    .font(.caption.bold())
                    .foregroundStyle(.cyan)
                Spacer()
                if !setup.connectionOnly {
                    pageDots
                }
            }
            Text(setup.step == .connect && setup.connectionOnly ? "Connect to X-Plane 12" : setup.step.title)
                .font(.title2.bold())
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var pageDots: some View {
        HStack(spacing: 6) {
            ForEach(FirstTimeSetupStep.allCases) { step in
                Capsule()
                    .fill(step == setup.step ? Color.cyan : Color.white.opacity(0.25))
                    .frame(width: step == setup.step ? 16 : 7, height: 7)
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: - Step 1

    private var connectStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("XAVIONICS finds X-Plane and paired devices on your Wi-Fi.")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.9))

            discoveryCard

            if showManualEntry {
                manualEntry
            }

            if localNetworkDeniedHint {
                Text("If discovery stays empty, allow Local Network in Settings → Privacy → Local Network, then scan again.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            Button(action: onBench) {
                labelButton("Explore in Bench Mode", filled: true, tint: .cyan)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Starts the offline trainer with a default scenario")

            Button {
                setup.pairingExpanded.toggle()
                CockpitHaptics.softkeyTap()
            } label: {
                Text("Pair with another XAVIONICS device")
                    .font(.subheadline.bold())
                    .foregroundStyle(.cyan)
            }
            .buttonStyle(.plain)

            if setup.pairingExpanded {
                pairingBlock
            }

            HStack {
                Button("Skip") { setup.skipStep() }
                    .foregroundStyle(.white.opacity(0.8))
                Spacer()
                if discoveredHost != nil || !setup.manualHost.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button("Continue") {
                        let typed = setup.manualHost.trimmingCharacters(in: .whitespacesAndNewlines)
                        let chosen = discoveredHost ?? typed
                        if !chosen.isEmpty {
                            onConnect(chosen)
                        } else if setup.connectionOnly {
                            setup.dismissConnectionOnly()
                        }
                    }
                    .font(.headline)
                    .foregroundStyle(.cyan)
                }
            }
        }
    }

    private var discoveryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let host = discoveredHost {
                HStack(spacing: 8) {
                    Circle().fill(Color.green).frame(width: 9, height: 9)
                    Text("X-Plane found at \(host)")
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                }
                .accessibilityElement(children: .combine)
                Button("Connect") { onConnect(host) }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
            } else if setup.isScanning && !setup.scanTimedOut {
                HStack(spacing: 8) {
                    ProgressView().tint(.cyan)
                    Text(metrics.isMac ? "Scanning Wi-Fi and this Mac (127.0.0.1)…" : "Searching for X-Plane on your Wi-Fi…")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.9))
                }
            } else {
                Text(setup.scanTimedOut ? "No beacon yet. You can enter the X-Plane IP or keep flying in Bench Mode." : "Scan when you are ready. Local Network is requested only after you tap Scan or Connect.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.8))
            }

            HStack(spacing: 8) {
                Button(setup.isScanning && !setup.scanTimedOut ? "Scanning…" : "Scan") { onScan() }
                    .buttonStyle(.borderedProminent)
                    .tint(.cyan)
                    .disabled(setup.isScanning && !setup.scanTimedOut && discoveredHost == nil)
                Button("Connect") {
                    let typed = setup.manualHost.trimmingCharacters(in: .whitespacesAndNewlines)
                    onConnect(discoveredHost ?? typed)
                }
                .buttonStyle(.bordered)
                .disabled((discoveredHost ?? setup.manualHost).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    private var showManualEntry: Bool {
        discoveredHost == nil && (setup.scanTimedOut || localNetworkDeniedHint)
    }

    private var manualEntry: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Enter X-Plane IP manually")
                .font(.subheadline.bold())
                .foregroundStyle(.white)
            TextField("e.g. 192.168.1.20 or 127.0.0.1", text: $setup.manualHost)
                .textFieldStyle(.roundedBorder)
                .keyboardType(.numbersAndPunctuation)
                .autocorrectionDisabled()
                .focused($focusedField, equals: .host)
            VStack(alignment: .leading, spacing: 3) {
                Text("1. X-Plane Settings → Network")
                Text("2. UDP port 49000, incoming connections on")
            }
            .font(.caption)
            .foregroundStyle(.white.opacity(0.75))
        }
    }

    private var pairingBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Enter the pairing code shown on the Master device.")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.8))
            TextField("Pairing code", text: $panelSync.companionCode)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .font(.body.monospaced())
                .focused($focusedField, equals: .pairing)
            TextField("Optional Mac IP (leave blank for Bonjour)", text: $panelSync.manualMasterHost)
                .textFieldStyle(.roundedBorder)
                .keyboardType(.numbersAndPunctuation)
                .autocorrectionDisabled()
            Button("Pair") { onPairCompanion() }
                .buttonStyle(.borderedProminent)
                .tint(.cyan)
                .disabled(!PairingCode.isComplete(panelSync.companionCode))
        }
        .padding(10)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Step 2

    private var aircraftStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Aircraft")
                .font(.subheadline.bold())
                .foregroundStyle(.white)
            chipRow

            VStack(alignment: .leading, spacing: 6) {
                Text("Tail number")
                    .font(.subheadline.bold())
                    .foregroundStyle(.white)
                TextField("N224SR", text: $setup.tailNumber)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .tail)
                Text(ATCEngine.phoneticCallsign(setup.tailNumber, aircraftType: AircraftProfile.forID(setup.selectedProfileID).atcTelephony))
                    .font(.caption.monospaced())
                    .foregroundStyle(.cyan)
                    .accessibilityLabel("Callsign preview")
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Default Panel on Open")
                    .font(.subheadline.bold())
                    .foregroundStyle(.white)
                Picker("Default Panel on Open", selection: $setup.defaultPanel) {
                    ForEach(FirstTimeSetupStore.panelChoices(for: device), id: \.self) { screen in
                        Text(screen.rawValue).tag(screen)
                    }
                }
                .pickerStyle(.menu)
                Text("Each device keeps its own default layout.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
            }

            HStack {
                Button("Skip") { setup.skipStep() }
                    .foregroundStyle(.white.opacity(0.8))
                Spacer()
                Button("Continue") {
                    onApplyAircraft()
                    setup.advance()
                }
                .font(.headline)
                .foregroundStyle(.black)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.cyan, in: Capsule())
            }
        }
    }

    private var chipRow: some View {
        let chips: [(String, String)] = [
            (AircraftProfile.sr22G1.id, "SR22 G1"),
            (AircraftProfile.sr22T.id, "SR22T"),
            (AircraftProfile.c172S.id, "C172S"),
            (AircraftProfile.da40NG.id, "DA40 NG"),
            (AircraftProfile.bonanzaA36.id, "A36"),
        ]
        return FlexibleChipWrap(chips: chips, selectedID: setup.selectedProfileID) { id in
            setup.selectedProfileID = id
            FirstTimeSetupStore.applyAircraft(AircraftProfile.forID(id))
            CockpitHaptics.softkeyTap()
        }
    }

    // MARK: - Step 3

    private var aiStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Optional — All avionics and the Offline ATC Coach work free without a key.")
                .font(.caption.bold())
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.cyan.opacity(0.18), in: Capsule())
                .foregroundStyle(.cyan)

            Button(action: onStartFlying) {
                labelButton("Start Flying", filled: true, tint: .cyan)
            }
            .buttonStyle(.plain)

            Button {
                setup.showAISetup.toggle()
            } label: {
                Text(setup.showAISetup ? "Hide AI ATC setup" : "Set up AI ATC")
                    .font(.subheadline.bold())
                    .foregroundStyle(.cyan)
            }
            .buttonStyle(.plain)

            if setup.showAISetup {
                aiSetupBlock
            }

            Button("Skip") { onStartFlying() }
                .foregroundStyle(.white.opacity(0.8))
        }
    }

    private var aiSetupBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Provider", selection: $atc.aiProvider) {
                ForEach(AIProviderID.allCases) { provider in
                    Text(provider.displayName).tag(provider)
                }
            }
            .pickerStyle(.segmented)

            SecureField(atc.aiProvider.keyPlaceholder, text: $keyDraft)
                .textFieldStyle(.roundedBorder)
                .focused($focusedField, equals: .key)
            HStack {
                Button("Save Key") {
                    atc.saveProviderAPIKey(keyDraft, provider: atc.aiProvider)
                    keyDraft = ""
                    Task { _ = await atc.ensureProviderConsent(atc.aiProvider) }
                    CockpitHaptics.softkeyTap()
                }
                .disabled(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if ProviderKeychain.hasKey(atc.aiProvider.keySlot) {
                    Text("Keychain Connected")
                        .font(.caption.bold())
                        .foregroundStyle(.green)
                }
            }

            Picker("Voice", selection: $atc.aiVoiceEngine) {
                Text(ATCVoiceEngine.appleOnDevice.displayName).tag(ATCVoiceEngine.appleOnDevice)
                if atc.aiProvider == .gemini {
                    Text(ATCVoiceEngine.gemini.displayName).tag(ATCVoiceEngine.gemini)
                }
                if atc.aiProvider == .openai {
                    Text(ATCVoiceEngine.openai.displayName).tag(ATCVoiceEngine.openai)
                }
                if atc.aiProvider == .grok {
                    Text(ATCVoiceEngine.grok.displayName).tag(ATCVoiceEngine.grok)
                }
                Text(ATCVoiceEngine.elevenLabs.displayName).tag(ATCVoiceEngine.elevenLabs)
            }

            if atc.aiVoiceEngine == .elevenLabs {
                SecureField("Paste ELEVENLABS_API_KEY", text: $elevenLabsDraft)
                    .textFieldStyle(.roundedBorder)
                Button("Save ElevenLabs Key") {
                    atc.saveElevenLabsAPIKey(elevenLabsDraft)
                    elevenLabsDraft = ""
                    Task { _ = await atc.ensureElevenLabsConsent() }
                }
                .disabled(elevenLabsDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Button("Radio Check") { onRadioCheck() }
                .buttonStyle(.borderedProminent)
                .tint(.cyan)
            if let status = setup.radioCheckStatus {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.85))
            }
            Text("A key is optional. This step never asks you to buy API credits.")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.65))
        }
    }

    private func labelButton(_ title: String, filled: Bool, tint: Color) -> some View {
        Text(title)
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(filled ? tint : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            .foregroundStyle(filled ? .black : .white)
    }

    private func handleReturn() {
        switch setup.step {
        case .connect:
            if let host = discoveredHost {
                onConnect(host)
            } else if !setup.manualHost.trimmingCharacters(in: .whitespaces).isEmpty {
                onConnect(setup.manualHost)
            } else {
                onScan()
            }
        case .aircraft:
            onApplyAircraft()
            setup.advance()
        case .aiATC:
            onStartFlying()
        }
    }

    private func announceStep() {
        UIAccessibility.post(notification: .announcement, argument: setup.connectionOnly ? "Connection setup" : setup.step.announcement)
    }
}

/// Simple wrapping chip row that stays usable with Dynamic Type.
private struct FlexibleChipWrap: View {
    let chips: [(String, String)]
    let selectedID: String
    let onSelect: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(chips.chunked(into: 3).enumerated()), id: \.offset) { _, row in
                HStack(spacing: 8) {
                    ForEach(row, id: \.0) { chip in
                        let selected = chip.0 == selectedID
                        Button {
                            onSelect(chip.0)
                        } label: {
                            Text(chip.1)
                                .font(.caption.bold())
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(selected ? Color.cyan : Color.white.opacity(0.1), in: Capsule())
                                .foregroundStyle(selected ? .black : .white)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
    }
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
