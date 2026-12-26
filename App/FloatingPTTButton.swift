import SwiftUI

private struct CockpitLinkKey: EnvironmentKey {
    static let defaultValue: XPlaneLink? = nil
}

extension EnvironmentValues {
    var cockpitLink: XPlaneLink? {
        get { self[CockpitLinkKey.self] }
        set { self[CockpitLinkKey.self] = newValue }
    }
}

/// Draggable, thumb-sized virtual yoke Push-to-Talk (PTT) button for iPad, Duo, and Offline flying.
/// Tap once to start transmitting, tap again to send. Shows live tuned COM frequency,
/// pulsing red mic-level ring when transmitting, amber indicator while Gemini is thinking,
/// and green waveform while ATC is speaking. Position persists across launches.
struct FloatingPTTButton: View {
    @EnvironmentObject private var atc: ATCEngine
    @Environment(\.cockpitLink) private var link
    let containerSize: CGSize

    @AppStorage("floatingPTTPosX") private var savedX: Double = -1
    @AppStorage("floatingPTTPosY") private var savedY: Double = -1
    @State private var dragOffset: CGSize = .zero
    @State private var isDragging = false

    private let diameter: CGFloat = 58

    private var basePoint: CGPoint {
        let defaultX = max(44, containerSize.width - 44)
        let defaultY = max(90, containerSize.height - 108)
        let x = savedX > 0 ? CGFloat(savedX) : defaultX
        let y = savedY > 0 ? CGFloat(savedY) : defaultY
        return clamped(CGPoint(x: x, y: y))
    }

    private func clamped(_ pt: CGPoint) -> CGPoint {
        let pad: CGFloat = diameter / 2 + 8
        let x = min(max(pad, pt.x), max(pad, containerSize.width - pad))
        let y = min(max(pad + 44, pt.y), max(pad + 44, containerSize.height - pad - 44))
        return CGPoint(x: x, y: y)
    }

    fileprivate static func formatFreqLabel(khz: Int) -> String {
        if khz >= 118000 && khz <= 136995 {
            return String(format: "%.2f", Double(khz) / 1000.0)
        }
        return "PTT"
    }

    private var fillColor: Color {
        if atc.isListeningMic { return Color(red: 0.85, green: 0.12, blue: 0.12) }
        if atc.aiIsThinking { return Color.orange.opacity(0.9) }
        if CockpitAudio.shared.isRadioSpeaking { return Color(red: 0.12, green: 0.62, blue: 0.28) }
        return Color(red: 0.08, green: 0.36, blue: 0.78).opacity(0.92)
    }

    var body: some View {
        let pos = clamped(CGPoint(x: basePoint.x + dragOffset.width, y: basePoint.y + dragOffset.height))

        ZStack {
            // Live mic input level ring when transmitting
            if atc.isListeningMic {
                Circle()
                    .stroke(Color.red.opacity(0.55), lineWidth: 4)
                    .frame(width: diameter + CGFloat(atc.micInputLevel) * 22,
                           height: diameter + CGFloat(atc.micInputLevel) * 22)
                    .animation(.easeOut(duration: 0.08), value: atc.micInputLevel)
            }

            VStack(spacing: 1) {
                Image(systemName: atc.isListeningMic ? "mic.fill"
                      : (atc.aiIsThinking ? "ellipsis" : (CockpitAudio.shared.isRadioSpeaking ? "waveform" : "mic")))
                    .font(.system(size: 18, weight: .bold))
                if atc.isListeningMic {
                    Text("TX")
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        .lineLimit(1)
                } else if let telemetry = link?.panelTelemetry {
                    PTTFrequencyBadge(
                        telemetry: telemetry,
                        fallbackFreqKhz: atc.activeIFRClearance.activeFacilityFreqKhz
                    )
                } else {
                    Text(Self.formatFreqLabel(khz: atc.activeIFRClearance.activeFacilityFreqKhz))
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(.white)
            .frame(width: diameter, height: diameter)
            .background(fillColor, in: Circle())
            .overlay {
                Circle().stroke(Color.white.opacity(atc.isListeningMic ? 0.9 : 0.45), lineWidth: atc.isListeningMic ? 2.5 : 1.5)
            }
            .shadow(color: .black.opacity(0.55), radius: 8, y: 3)
        }
        .position(pos)
        .cockpitTip(HoldToTalkTip(), arrowEdge: .bottom)
        .onTapGesture {
            guard !isDragging else { return }
            CockpitHaptics.modeEngage()
            atc.handlePTTPress()
        }
        .gesture(
            DragGesture(minimumDistance: 8)
                .onChanged { val in
                    isDragging = true
                    dragOffset = val.translation
                }
                .onEnded { val in
                    let finalPt = clamped(CGPoint(x: basePoint.x + val.translation.width,
                                                  y: basePoint.y + val.translation.height))
                    savedX = Double(finalPt.x)
                    savedY = Double(finalPt.y)
                    dragOffset = .zero
                    isDragging = false
                    CockpitHaptics.knobDetent()
                }
        )
        .accessibilityLabel("Floating Push to Talk")
    }
}

private struct PTTFrequencyBadge: View {
    @ObservedObject var telemetry: PanelTelemetry
    let fallbackFreqKhz: Int

    private var label: String {
        let v = telemetry.values
        let mic = Int((v[.micSelect] ?? 6).rounded())
        let khz = Int(((mic == 7 ? v[.com2Active] : v[.com1Active]) ?? Double(fallbackFreqKhz)).rounded())
        return FloatingPTTButton.formatFreqLabel(khz: khz)
    }

    var body: some View {
        Text(label)
            .font(.system(size: 10, weight: .heavy, design: .monospaced))
            .lineLimit(1)
    }
}
