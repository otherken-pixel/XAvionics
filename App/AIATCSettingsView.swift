import SwiftUI

/// Shared AI ATC settings: provider picker, BYOK keys, hybrid TTS, and 5.1.2(i) consent controls.
struct AIATCSettingsFormSections: View {
    @EnvironmentObject private var atc: ATCEngine
    @EnvironmentObject private var panelSync: PanelSync
    @State private var keyDrafts: [AIProviderID: String] = [:]
    @State private var elevenLabsDraft = ""

    var body: some View {
        Section("AI ATC (Optional · BYOK)") {
            Text("AI ATC is optional. All avionics panels and the offline ATC trainer work fully without any API key.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("Provider", selection: $atc.aiProvider) {
                ForEach(AIProviderID.allCases) { provider in
                    Text(provider.displayName).tag(provider)
                }
            }

            ForEach(AIProviderID.allCases) { provider in
                providerKeyBlock(provider)
            }

            pipelineTransportBlock

            Picker("Hybrid Voice / TTS", selection: $atc.aiVoiceEngine) {
                ForEach(ATCVoiceEngine.allCases) { engine in
                    Text(engine.displayName).tag(engine)
                }
            }
            Text("The voice picker applies to hybrid mode. Realtime voice sessions already return native audio.")
                .font(.caption2)
                .foregroundStyle(.secondary)

            if atc.aiVoiceEngine == .gemini {
                Picker("Gemini Voice Quality", selection: $atc.aiTTSQuality) {
                    ForEach(GeminiTTSQuality.allCases) { q in
                        Text(q.rawValue).tag(q)
                    }
                }
            }

            if atc.aiVoiceEngine == .elevenLabs {
                elevenLabsBlock
            }

            consentBlock

            if atc.hasActiveProviderKey && panelSync.peerCount > 0 {
                Button {
                    if panelSync.shareActiveProviderKeysWithPeers() {
                        atc.aiTestStatus = "✓ Sent API key to \(panelSync.peerCount) connected PanelSync device(s)"
                    }
                    CockpitHaptics.softkeyTap()
                } label: {
                    Label("Send Key to Connected PanelSync Devices (\(panelSync.peerCount))", systemImage: "iphone.and.arrow.forward")
                }
            }

            Text("Saved keys sync automatically across your Mac, iPad, and Duo via iCloud Keychain (same Apple ID). Keys stay in the Keychain and are never stored in UserDefaults.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var pipelineTransportBlock: some View {
        if ATCRealtimeCapability.supportsRealtimeVoice(atc.aiProvider) {
            Picker("Voice Transport", selection: $atc.aiPipelineMode) {
                ForEach(GeminiATCPipelineMode.allCases) { mode in
                    Text(mode.transportLabel).tag(mode)
                }
            }
            .onChange(of: atc.aiPipelineMode) { _, mode in
                if mode == .liveRealtime,
                   ATCRealtimeCapability.supportsRealtimeVoice(atc.aiProvider),
                   ProviderKeychain.hasKey(atc.aiProvider.keySlot),
                   atc.filedIFRFlight != nil {
                    Task { await atc.connectRealtimeSession() }
                } else {
                    atc.disconnectAllRealtimeSessions()
                }
            }
            if atc.aiProvider == .openai && atc.aiPipelineMode == .liveRealtime {
                Picker("OpenAI Realtime Model", selection: $atc.openaiRealtimeModel) {
                    ForEach(OpenAIRealtimeModel.allCases) { model in
                        Text(model.displayName).tag(model)
                    }
                }
            }
            Text("Realtime Voice streams PTT audio to \(atc.aiProvider.displayName). Hybrid PTT uses local or provider STT, text ATC, then optional TTS.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        } else if let explanation = ATCRealtimeCapability.hybridOnlyExplanation(for: atc.aiProvider) {
            Text(explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func providerKeyBlock(_ provider: AIProviderID) -> some View {
        let hasKey = ProviderKeychain.hasKey(provider.keySlot)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(provider.displayName) Key")
                Spacer()
                Text(hasKey ? (ProviderKeychain.isSessionOnly(provider.keySlot) ? "Until You Quit" : "Keychain Connected") : "Not Set")
                    .font(.caption.bold())
                    .foregroundStyle(hasKey ? .green : .orange)
            }
            SecureField(provider.keyPlaceholder, text: binding(for: provider))
                .autocorrectionDisabled()
            HStack {
                Button("Save") {
                    atc.saveProviderAPIKey(keyDrafts[provider] ?? "", provider: provider)
                    keyDrafts[provider] = ""
                    CockpitHaptics.softkeyTap()
                }
                .disabled((keyDrafts[provider] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Test Key") {
                    atc.testProviderKey(provider)
                    CockpitHaptics.softkeyTap()
                }
                .disabled(!hasKey || atc.aiIsTestingKey)
                if hasKey {
                    Button("Remove Key", role: .destructive) {
                        atc.clearProviderAPIKey(provider)
                        CockpitHaptics.softkeyTap()
                    }
                }
            }
            .buttonStyle(.bordered)
        }
        if let status = atc.aiTestStatus {
            Text(status)
                .font(.caption.monospaced())
                .foregroundStyle(status.hasPrefix("✓") ? .green : (status.hasPrefix("✗") ? .red : .orange))
        }
    }

    private var elevenLabsBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("ElevenLabs Key")
                Spacer()
                Text(atc.hasElevenLabsKey ? "Keychain Connected" : "Not Set")
                    .font(.caption.bold())
                    .foregroundStyle(atc.hasElevenLabsKey ? .green : .orange)
            }
            SecureField("Paste ELEVENLABS_API_KEY", text: $elevenLabsDraft)
                .autocorrectionDisabled()
            Picker("ElevenLabs Quality", selection: $atc.elevenLabsQuality) {
                ForEach(ElevenLabsQuality.allCases) { q in
                    Text(q.displayName).tag(q)
                }
            }
            HStack {
                Button("Save") {
                    atc.saveElevenLabsAPIKey(elevenLabsDraft)
                    elevenLabsDraft = ""
                    CockpitHaptics.softkeyTap()
                }
                .disabled(elevenLabsDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Test Key") {
                    atc.testElevenLabsKey()
                    CockpitHaptics.softkeyTap()
                }
                .disabled(!atc.hasElevenLabsKey || atc.aiIsTestingKey)
                if atc.hasElevenLabsKey {
                    Button("Remove Key", role: .destructive) {
                        atc.clearElevenLabsAPIKey()
                        CockpitHaptics.softkeyTap()
                    }
                }
            }
            .buttonStyle(.bordered)
        }
    }

    private var consentBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Third-Party AI Consent")
                .font(.subheadline.bold())
            ForEach(AIProviderID.allCases) { provider in
                HStack {
                    Text(provider.displayName)
                    Spacer()
                    if AIThirdPartyConsent.hasConsented(provider) {
                        Button("Revoke") {
                            AIThirdPartyConsent.revoke(provider)
                            CockpitHaptics.softkeyTap()
                        }
                        .font(.caption)
                    } else {
                        Text("Not granted")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            HStack {
                Text("ElevenLabs TTS")
                Spacer()
                if AIThirdPartyConsent.hasElevenLabsConsent() {
                    Button("Revoke") {
                        AIThirdPartyConsent.revokeElevenLabs()
                        CockpitHaptics.softkeyTap()
                    }
                    .font(.caption)
                } else {
                    Text("Not granted")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func binding(for provider: AIProviderID) -> Binding<String> {
        Binding(
            get: { keyDrafts[provider] ?? "" },
            set: { keyDrafts[provider] = $0 }
        )
    }
}

struct AIATCConsentAlerts: ViewModifier {
    @ObservedObject var atc: ATCEngine

    func body(content: Content) -> some View {
        content
            .onChange(of: atc.aiProvider) { _, _ in
                atc.disconnectAllRealtimeSessions()
            }
            .alert(
                "Third-Party AI Consent",
                isPresented: Binding(
                    get: { atc.pendingAIConsentProvider != nil },
                    set: { presented in
                        guard !presented else { return }
                        // SwiftUI can clear isPresented before the Allow action runs.
                        DispatchQueue.main.async {
                            if atc.pendingAIConsentProvider != nil {
                                atc.resolveAIConsent(granted: false)
                            }
                        }
                    }
                )
            ) {
                Button("Don't Allow", role: .cancel) {
                    atc.resolveAIConsent(granted: false)
                }
                Button("Allow") {
                    atc.resolveAIConsent(granted: true)
                }
            } message: {
                Text(AIThirdPartyConsent.disclosure(for: atc.pendingAIConsentProvider ?? atc.aiProvider))
            }
            .alert(
                "ElevenLabs Consent",
                isPresented: Binding(
                    get: { atc.pendingElevenLabsConsent },
                    set: { presented in
                        guard !presented else { return }
                        DispatchQueue.main.async {
                            if atc.pendingElevenLabsConsent {
                                atc.resolveElevenLabsConsent(granted: false)
                            }
                        }
                    }
                )
            ) {
                Button("Don't Allow", role: .cancel) {
                    atc.resolveElevenLabsConsent(granted: false)
                }
                Button("Allow") {
                    atc.resolveElevenLabsConsent(granted: true)
                }
            } message: {
                Text(AIThirdPartyConsent.elevenLabsDisclosure)
            }
    }
}

extension View {
    func aiATCConsentAlerts(atc: ATCEngine) -> some View {
        modifier(AIATCConsentAlerts(atc: atc))
    }
}
