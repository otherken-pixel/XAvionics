import SwiftUI

/// Watermark and upgrade CTA shown over a locked panel that is running in Demo mode.
struct DemoWatermarkOverlay: View {
    let panelName: String
    let remaining: TimeInterval
    let onUpgrade: () -> Void

    var body: some View {
        VStack {
            HStack {
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text("DEMO")
                        .font(.caption.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.orange.opacity(0.9), in: Capsule())
                        .foregroundStyle(.black)
                    Text(panelName)
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                    Text(remainingLabel)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.orange)
                    Button("Upgrade", action: onUpgrade)
                        .font(.caption.bold())
                        .buttonStyle(.borderedProminent)
                        .tint(.cyan)
                }
                .padding(10)
                .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 10))
            }
            Spacer()
            Text("DEMO MODE — \(panelName)")
                .font(.system(size: 28, weight: .heavy))
                .foregroundStyle(.white.opacity(0.18))
                .rotationEffect(.degrees(-18))
                .allowsHitTesting(false)
            Spacer()
        }
        .padding(16)
        .allowsHitTesting(true)
    }

    private var remainingLabel: String {
        let seconds = max(0, Int(remaining.rounded()))
        return String(format: "%d:%02d left", seconds / 60, seconds % 60)
    }
}

/// Avionics Store / Upgrades sheet. Defaults to a Coming Soon preview until paid
/// panel views ship; Restore Purchases and Demo mode stay available for testing.
struct AvionicsStoreView: View {
    @EnvironmentObject private var entitlements: EntitlementManager
    @EnvironmentObject private var demo: DemoModeManager
    @Environment(\.dismiss) private var dismiss

    @State private var busyProduct: PanelProduct?
    @State private var statusMessage: String?
    @State private var demoPanel: AvionicsPanelID?

    private var storeLive: Bool { AvionicsFeatureFlag.isStoreEnabled }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("The full SR22 suite stays free: G500 TXi PFD + MFD, GTN 650Xi, GFC 500, GTX 345, GI 275, PMA audio, PanelSync, offline trainer, ATC Coach, and BYOK AI ATC.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !storeLive {
                        Text("Coming Soon — extra panel packs are not on sale yet. Restore Purchases and Demo preview are ready for when they ship.")
                            .font(.caption.bold())
                            .foregroundStyle(.cyan)
                    }
                }

                Section("Panel Packs") {
                    ForEach(PanelProduct.paidPacks) { product in
                        packRow(product)
                    }
                }

                Section("Bundle") {
                    packRow(.allPanels)
                }

                Section("Purchases") {
                    Button {
                        Task { await restore() }
                    } label: {
                        Label("Restore Purchases", systemImage: "arrow.clockwise")
                    }
                    .disabled(busyProduct != nil)

                    if let statusMessage {
                        Text(statusMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let error = entitlements.lastError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle("Avionics Store")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { await entitlements.refresh() }
            .sheet(item: $demoPanel) { panel in
                PaidPanelPlaceholderView(
                    panelID: panel,
                    context: PanelContext(device: DeviceClass.current(), isDemo: true),
                    presentedFromStore: true
                )
                .environmentObject(entitlements)
                .environmentObject(demo)
            }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private func packRow(_ product: PanelProduct) -> some View {
        let owned = entitlements.ownedProductIDs.contains(product.rawValue)
            || entitlements.ownedProductIDs.contains(PanelProduct.allPanels.rawValue) && product != .allPanels
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(product.displayName).font(.headline)
                    Text(product.shortDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(owned ? "Owned" : entitlements.localizedPrice(for: product))
                    .font(.subheadline.bold())
                    .foregroundStyle(owned ? .green : .cyan)
            }

            HStack(spacing: 8) {
                if storeLive && !owned {
                    Button(busyProduct == product ? "Purchasing…" : "Buy") {
                        Task { await buy(product) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(busyProduct != nil)
                } else if !storeLive && !owned {
                    Text("Coming Soon")
                        .font(.caption.bold())
                        .foregroundStyle(.orange)
                }

                if storeLive, product != .allPanels, let panel = product.unlockedPanels.sorted(by: { $0.rawValue < $1.rawValue }).first {
                    Button(demo.isDemoActive(for: panel) ? "Demo Running" : "Try Demo") {
                        demo.startDemo(for: panel)
                        demoPanel = panel
                    }
                    .buttonStyle(.bordered)
                    .disabled(owned)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func buy(_ product: PanelProduct) async {
        busyProduct = product
        defer { busyProduct = nil }
        do {
            try await entitlements.purchase(product)
            statusMessage = "Unlocked \(product.displayName)."
        } catch EntitlementError.cancelled {
            statusMessage = "Purchase cancelled."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func restore() async {
        busyProduct = .allPanels
        defer { busyProduct = nil }
        do {
            try await entitlements.restore()
            statusMessage = entitlements.ownedProductIDs.isEmpty
                ? "No previous panel purchases found."
                : "Purchases restored."
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}
