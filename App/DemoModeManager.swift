import Foundation

/// Session-scoped interactive preview for a locked panel. Demo does not grant a
/// permanent entitlement; it expires after a few minutes or when the session ends.
@MainActor
final class DemoModeManager: ObservableObject {
    nonisolated static let sessionDuration: TimeInterval = 5 * 60

    @Published private(set) var activePanel: AvionicsPanelID?
    @Published private(set) var startedAt: Date?
    @Published private(set) var expiresAt: Date?

    private var expiryTask: Task<Void, Never>?
    private let duration: TimeInterval
    private let now: () -> Date

    init(duration: TimeInterval = DemoModeManager.sessionDuration, now: @escaping () -> Date = { Date() }) {
        self.duration = duration
        self.now = now
    }

    var isActive: Bool {
        guard let panel = activePanel else { return false }
        return isDemoActive(for: panel)
    }

    func startDemo(for panelID: AvionicsPanelID) {
        startDemo(for: panelID, at: now())
    }

    func startDemo(for panelID: AvionicsPanelID, at date: Date) {
        expiryTask?.cancel()
        activePanel = panelID
        startedAt = date
        expiresAt = date.addingTimeInterval(duration)
        scheduleExpiry()
    }

    func isDemoActive(for panelID: AvionicsPanelID) -> Bool {
        isDemoActive(for: panelID, at: now())
    }

    func isDemoActive(for panelID: AvionicsPanelID, at date: Date) -> Bool {
        expireIfNeeded(at: date)
        return activePanel == panelID && (expiresAt.map { date < $0 } ?? false)
    }

    func remaining(for panelID: AvionicsPanelID) -> TimeInterval {
        remaining(for: panelID, at: now())
    }

    func remaining(for panelID: AvionicsPanelID, at date: Date) -> TimeInterval {
        guard isDemoActive(for: panelID, at: date), let expiresAt else { return 0 }
        return max(0, expiresAt.timeIntervalSince(date))
    }

    func expireIfNeeded() {
        expireIfNeeded(at: now())
    }

    func expireIfNeeded(at date: Date) {
        guard let expiresAt, date >= expiresAt else { return }
        endDemo()
    }

    func endDemo() {
        expiryTask?.cancel()
        expiryTask = nil
        activePanel = nil
        startedAt = nil
        expiresAt = nil
    }

    /// Access used by pickers: owned, free, or currently in demo.
    func canAccess(_ panelID: AvionicsPanelID, entitlements: EntitlementManager) -> Bool {
        entitlements.isUnlocked(panelID) || isDemoActive(for: panelID)
    }

    private func scheduleExpiry() {
        guard let expiresAt else { return }
        let delay = max(0, expiresAt.timeIntervalSince(now()))
        expiryTask = Task { [weak self] in
            let nanos = UInt64(delay * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            self?.expireIfNeeded()
        }
    }
}
