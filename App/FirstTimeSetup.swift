import Foundation
import SwiftUI

/// Persisted first-launch gating, existing-user migration, per-device default panel,
/// and deferred Local Network / BECN discovery.
enum FirstTimeSetupStore {
    static let defaultTailNumber = "N224SR"
    static let discoveryTimeout: TimeInterval = 6

    /// Existing installs that already saved a host or a bench preference skip the card.
    static func migrateIfNeeded(defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: SettingKey.hasCompletedFirstTimeSetup) == nil else { return }
        let host = (defaults.string(forKey: SettingKey.host) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let hasSavedHost = !host.isEmpty
        let hasBenchPreference = defaults.object(forKey: SettingKey.bench) != nil
        let completedLegacyOnboarding = defaults.bool(forKey: "didCompleteOnboarding")
        if hasSavedHost || hasBenchPreference || completedLegacyOnboarding {
            defaults.set(true, forKey: SettingKey.hasCompletedFirstTimeSetup)
            defaults.set(true, forKey: SettingKey.localNetworkDiscoveryUnlocked)
        } else {
            defaults.set(false, forKey: SettingKey.hasCompletedFirstTimeSetup)
        }
    }

    static func hasCompleted(defaults: UserDefaults = .standard) -> Bool {
        migrateIfNeeded(defaults: defaults)
        return defaults.bool(forKey: SettingKey.hasCompletedFirstTimeSetup)
    }

    static func shouldPresentSetup(defaults: UserDefaults = .standard) -> Bool {
        !hasCompleted(defaults: defaults)
    }

    /// Local Network (BECN, FMS UDP, PanelSync pairing) stays off until setup finishes
    /// or the pilot explicitly taps Connect, Scan, or Pair.
    static func allowsLocalNetwork(defaults: UserDefaults = .standard) -> Bool {
        migrateIfNeeded(defaults: defaults)
        if defaults.bool(forKey: SettingKey.hasCompletedFirstTimeSetup) { return true }
        return defaults.bool(forKey: SettingKey.localNetworkDiscoveryUnlocked)
    }

    static func unlockLocalNetwork(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: SettingKey.localNetworkDiscoveryUnlocked)
    }

    static func complete(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: SettingKey.hasCompletedFirstTimeSetup)
        defaults.set(true, forKey: SettingKey.localNetworkDiscoveryUnlocked)
        recordLaunchOnce(defaults: defaults)
    }

    /// Called when setup is rerun so PanelSync and the FMS bridge stop before the next Connect / Scan / Pair.
    static var onRerun: (() -> Void)?

    static func resetForRerun(defaults: UserDefaults = .standard) {
        defaults.set(false, forKey: SettingKey.hasCompletedFirstTimeSetup)
        defaults.set(false, forKey: SettingKey.localNetworkDiscoveryUnlocked)
        onRerun?()
    }

    /// Scene reactivation must not cancel a beacon that is still listening or an already-live X-Plane session.
    /// `isScanning` is UI state and can stay true after timeout or Connect, so it is not proof the link is running.
    static func shouldPreserveLinkOnSceneActivation(
        setupPresenting: Bool,
        isScanning: Bool,
        beaconListening: Bool,
        isLive: Bool,
        isBench: Bool
    ) -> Bool {
        guard setupPresenting else { return false }
        _ = isScanning
        if beaconListening { return true }
        if isLive && !isBench { return true }
        return false
    }

    /// Exact host match after stripping an optional `:port`. Prefix matches such as
    /// `192.168.1.2` against `192.168.1.20:49000` must not count as the same computer.
    static func hostsMatch(endpoint: String, chosen: String) -> Bool {
        let endpointHost = XPlaneLink.parseHostPort(endpoint).host
        let chosenHost = XPlaneLink.parseHostPort(chosen).host
        guard !chosenHost.isEmpty, !endpointHost.isEmpty else { return false }
        return endpointHost.caseInsensitiveCompare(chosenHost) == .orderedSame
    }

    static func recordLaunch(defaults: UserDefaults = .standard) {
        let next = defaults.integer(forKey: SettingKey.cockpitLaunchCount) + 1
        defaults.set(next, forKey: SettingKey.cockpitLaunchCount)
    }

    /// Records one cockpit launch for this process. Later windows must not increment again.
    static func recordLaunchOnce(defaults: UserDefaults = .standard) {
        guard !didRecordLaunchThisProcess else { return }
        didRecordLaunchThisProcess = true
        recordLaunch(defaults: defaults)
    }

    static func resetProcessFlagsForTests() {
        didRecordLaunchThisProcess = false
    }

    private static var didRecordLaunchThisProcess = false

    static func launchCount(defaults: UserDefaults = .standard) -> Int {
        defaults.integer(forKey: SettingKey.cockpitLaunchCount)
    }

    static func cockpitTipsEnabled(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: SettingKey.showCockpitTips) == nil { return true }
        return defaults.bool(forKey: SettingKey.showCockpitTips)
    }

    static func defaultPanelKey(for device: DeviceClass) -> String {
        switch device {
        case .mac: return SettingKey.defaultPanelMac
        case .iPad: return SettingKey.defaultPanelIPad
        case .iPhone: return SettingKey.defaultPanelIPhone
        case .duoUnfolded: return SettingKey.defaultPanelDuoUnfolded
        case .duoFolded: return SettingKey.defaultPanelDuoFolded
        }
    }

    static func factoryDefaultPanel(for device: DeviceClass) -> Screen {
        switch device {
        case .mac: return .quad
        case .iPad: return .pfd
        case .iPhone: return .pfd
        case .duoUnfolded: return .duoStack
        case .duoFolded: return .gi275
        }
    }

    static func panelChoices(for device: DeviceClass) -> [Screen] {
        switch device {
        case .mac: return [.quad, .pfd, .pfdGtn, .pfdMfd, .panel]
        case .iPad: return [.pfd, .pfdGtn, .pfdMfd, .quad]
        case .iPhone: return [.pfd, .pfdGtn, .gi275]
        case .duoUnfolded: return [.duoStack, .duoSplit, .pfd, .pfdGtn]
        case .duoFolded: return [.gi275]
        }
    }

    static func storedDefaultPanel(for device: DeviceClass, defaults: UserDefaults = .standard) -> Screen? {
        guard let raw = defaults.string(forKey: defaultPanelKey(for: device)),
              let screen = Screen(rawValue: raw) else { return nil }
        return screen
    }

    static func resolvedDefaultPanel(for device: DeviceClass, defaults: UserDefaults = .standard) -> Screen {
        storedDefaultPanel(for: device, defaults: defaults) ?? factoryDefaultPanel(for: device)
    }

    static func saveDefaultPanel(_ screen: Screen, for device: DeviceClass, defaults: UserDefaults = .standard) {
        defaults.set(screen.rawValue, forKey: defaultPanelKey(for: device))
        defaults.set(screen.rawValue, forKey: SettingKey.screen)
        if device == .duoFolded {
            defaults.set(CoverTab.gi275.rawValue, forKey: SettingKey.coverTab)
        }
    }

    /// Cold-launch screen: per-device default when saved, otherwise the previous last-screen restore.
    static func launchScreen(defaults: UserDefaults = .standard, device: DeviceClass = DeviceClass.current()) -> Screen {
        if let stored = storedDefaultPanel(for: device, defaults: defaults) {
            return stored
        }
        if let saved = defaults.string(forKey: SettingKey.screen),
           let screen = Screen(rawValue: saved) {
            return screen
        }
        return factoryDefaultPanel(for: device)
    }

    static func applyAircraft(_ profile: AircraftProfile, defaults: UserDefaults = .standard) {
        profile.apply()
        defaults.set(profile.id, forKey: SettingKey.aircraftProfile)
    }

    @MainActor
    static func applyTailNumber(_ raw: String, atc: ATCEngine) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        atc.tailNumber = trimmed.isEmpty ? defaultTailNumber : trimmed
    }

    static func resetForTests(defaults: UserDefaults = .standard) {
        for key in [
            SettingKey.hasCompletedFirstTimeSetup,
            SettingKey.localNetworkDiscoveryUnlocked,
            SettingKey.showCockpitTips,
            SettingKey.cockpitLaunchCount,
            SettingKey.defaultPanelMac,
            SettingKey.defaultPanelIPad,
            SettingKey.defaultPanelIPhone,
            SettingKey.defaultPanelDuoUnfolded,
            SettingKey.defaultPanelDuoFolded,
            SettingKey.host,
            SettingKey.bench,
            SettingKey.screen,
            SettingKey.aircraftProfile,
            SettingKey.coverTab,
            "practiceTailNumber",
            "didCompleteOnboarding",
        ] {
            defaults.removeObject(forKey: key)
        }
        resetProcessFlagsForTests()
    }
}

enum FirstTimeSetupStep: Int, CaseIterable, Identifiable {
    case connect = 1
    case aircraft = 2
    case aiATC = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .connect: return "Connect to X-Plane 12"
        case .aircraft: return "Aircraft & Default Panel"
        case .aiATC: return "AI ATC & Radio Voice"
        }
    }

    var announcement: String {
        "Step \(rawValue) of 3, \(title)"
    }
}

enum CockpitConnectionStatus: String, Equatable {
    case live = "LIVE"
    case bench = "BENCH"
    case none = "NO X-PLANE"

    static func from(isLive: Bool, isBench: Bool) -> CockpitConnectionStatus {
        if isBench { return .bench }
        if isLive { return .live }
        return .none
    }

    var accessibilityLabel: String {
        switch self {
        case .live: return "Live, connected to X-Plane"
        case .bench: return "Bench Mode, offline trainer"
        case .none: return "No X-Plane connected"
        }
    }

    var dotColor: Color {
        switch self {
        case .live: return .green
        case .bench: return .cyan
        case .none: return .orange
        }
    }
}

/// Shared UI state for the first-launch card and the status-pill connection re-entry.
@MainActor
final class FirstTimeSetupController: ObservableObject {
    @Published var isPresenting = false
    @Published var connectionOnly = false
    @Published var step: FirstTimeSetupStep = .connect
    @Published var choseBench = false
    @Published var choseLiveConnection = false
    @Published var choseCompanionPairing = false
    @Published var selectedProfileID = AircraftProfile.sr22G1.id
    @Published var tailNumber = FirstTimeSetupStore.defaultTailNumber
    @Published var defaultPanel: Screen = .pfd
    @Published var showAISetup = false
    @Published var isScanning = false
    @Published var scanStartedAt: Date?
    @Published var manualHost = ""
    @Published var pairingExpanded = false
    @Published var radioCheckStatus: String?
    @Published var scanGeneration = 0
    /// Connection-only Scan temporarily leaves Bench Mode; restore it if the card is dismissed without connecting.
    var restoreBenchAfterConnectionOnlyScan = false
    /// Connection-only card opened over a live X-Plane session; restore that session if the card is dismissed without a new choice.
    var restoreLiveAfterConnectionOnly = false
    /// A connection-only Scan can go live to a probe host; dismissing without Connect must restore the original session.
    var connectionOnlyScanStarted = false
    /// Host that was live when the connection-only card opened.
    var liveHostBeforeConnectionOnly = ""
    private var didSeedPresentation = false
    private(set) var activeDevice: DeviceClass = .iPad
    private var pausedTrainerForReduceMotion = false

    func presentIfNeeded(device: DeviceClass) {
        FirstTimeSetupStore.migrateIfNeeded()
        activeDevice = device
        if isPresenting, !connectionOnly {
            refreshDefaultPanelIfNeeded(for: device)
            return
        }
        defaultPanel = FirstTimeSetupStore.resolvedDefaultPanel(for: device)
        selectedProfileID = UserDefaults.standard.string(forKey: SettingKey.aircraftProfile) ?? AircraftProfile.sr22G1.id
        tailNumber = UserDefaults.standard.string(forKey: "practiceTailNumber") ?? FirstTimeSetupStore.defaultTailNumber
        if FirstTimeSetupStore.shouldPresentSetup() {
            connectionOnly = false
            if !didSeedPresentation {
                step = .connect
                didSeedPresentation = true
            }
            isPresenting = true
        } else if FirstTimeSetupStore.hasCompleted() {
            FirstTimeSetupStore.recordLaunchOnce()
        }
    }

    func updateDeviceClass(_ device: DeviceClass) {
        activeDevice = device
        guard isPresenting else { return }
        refreshDefaultPanelIfNeeded(for: device)
    }

    func presentConnectionStep() {
        connectionOnly = true
        step = .connect
        isPresenting = true
        pairingExpanded = false
        isScanning = false
        scanStartedAt = nil
        choseLiveConnection = false
        choseCompanionPairing = false
        choseBench = false
        restoreBenchAfterConnectionOnlyScan = false
        restoreLiveAfterConnectionOnly = false
        connectionOnlyScanStarted = false
        liveHostBeforeConnectionOnly = ""
    }

    /// A fresh Scan must not inherit an earlier Connect or Pair from this card.
    func noteScanStarted() {
        choseLiveConnection = false
        choseCompanionPairing = false
        choseBench = false
        isScanning = true
        scanStartedAt = Date()
        if connectionOnly {
            connectionOnlyScanStarted = true
        }
    }

    func noteScanTimedOut() {
        isScanning = false
    }

    /// Backgrounding stopped discovery; give the restarted scan a new generation and a full timeout window.
    func noteScanRestartedAfterInterruption() {
        isScanning = true
        scanStartedAt = Date()
        scanGeneration += 1
    }

    func noteLiveConnectionChosen() {
        choseLiveConnection = true
        choseCompanionPairing = false
        choseBench = false
        isScanning = false
        restoreBenchAfterConnectionOnlyScan = false
        restoreLiveAfterConnectionOnly = false
    }

    /// Remember Bench Mode across repeated connection-only scans until the card is dismissed or a live choice is made.
    func rememberBenchRestoreIfNeeded(persistedBench: Bool, liveBenchSession: Bool) {
        guard connectionOnly else { return }
        if persistedBench || liveBenchSession {
            restoreBenchAfterConnectionOnlyScan = true
        }
    }

    func shouldRestoreBenchAfterConnectionOnlyDismiss() -> Bool {
        restoreBenchAfterConnectionOnlyScan && !choseLiveConnection && !choseCompanionPairing
    }

    func shouldRestoreLiveAfterConnectionOnlyDismiss() -> Bool {
        restoreLiveAfterConnectionOnly
            && !restoreBenchAfterConnectionOnlyScan
            && !choseLiveConnection
            && !choseCompanionPairing
            && !choseBench
    }

    func presentFullAssistant(device: DeviceClass) {
        FirstTimeSetupStore.resetForRerun()
        connectionOnly = false
        step = .connect
        choseBench = false
        choseLiveConnection = false
        choseCompanionPairing = false
        isScanning = false
        scanStartedAt = nil
        showAISetup = false
        didSeedPresentation = true
        activeDevice = device
        defaultPanel = FirstTimeSetupStore.resolvedDefaultPanel(for: device)
        selectedProfileID = UserDefaults.standard.string(forKey: SettingKey.aircraftProfile) ?? AircraftProfile.sr22G1.id
        tailNumber = UserDefaults.standard.string(forKey: "practiceTailNumber") ?? FirstTimeSetupStore.defaultTailNumber
        isPresenting = true
    }

    func advance() {
        if connectionOnly {
            dismissConnectionOnly()
            return
        }
        switch step {
        case .connect: step = .aircraft
        case .aircraft: step = .aiATC
        case .aiATC: finish()
        }
    }

    func notePausedTrainerForReduceMotion() {
        pausedTrainerForReduceMotion = true
    }

    func consumePausedTrainerForReduceMotion() -> Bool {
        let paused = pausedTrainerForReduceMotion
        pausedTrainerForReduceMotion = false
        return paused
    }

    func nextScanGeneration() -> Int {
        scanGeneration += 1
        return scanGeneration
    }

    var chosenHost: String {
        manualHost.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func refreshDefaultPanelIfNeeded(for device: DeviceClass) {
        let choices = FirstTimeSetupStore.panelChoices(for: device)
        if !choices.contains(defaultPanel) {
            defaultPanel = FirstTimeSetupStore.resolvedDefaultPanel(for: device)
        }
    }

    func skipStep() {
        if connectionOnly {
            dismissConnectionOnly()
            return
        }
        if step != .aiATC {
            advance()
        }
    }

    func finish() {
        FirstTimeSetupStore.complete()
        isPresenting = false
        connectionOnly = false
        isScanning = false
        scanStartedAt = nil
        showAISetup = false
        didSeedPresentation = false
    }

    func dismissConnectionOnly() {
        isPresenting = false
        connectionOnly = false
        isScanning = false
        scanStartedAt = nil
        step = .connect
    }

    func consumeBenchRestoreAfterConnectionOnlyScan() -> Bool {
        let restore = restoreBenchAfterConnectionOnlyScan
        restoreBenchAfterConnectionOnlyScan = false
        return restore
    }

    var scanTimedOut: Bool {
        guard let scanStartedAt else { return false }
        return Date().timeIntervalSince(scanStartedAt) >= FirstTimeSetupStore.discoveryTimeout
    }
}
