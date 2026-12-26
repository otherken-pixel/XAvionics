import SwiftUI

/// Compact top-bar connection status. Color is never the only indicator: a dot plus LIVE / BENCH / NO X-PLANE.
struct CockpitStatusPill: View {
    let status: CockpitConnectionStatus
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Circle()
                    .fill(status.dotColor)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(status.rawValue)
                    .font(.caption2.bold().monospaced())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.black.opacity(0.55), in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.22), lineWidth: 1))
            .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(status.accessibilityLabel)
        .accessibilityHint("Opens X-Plane connection setup")
        .cockpitTip(ConnectFromStatusPillTip(), arrowEdge: .top)
    }
}
