import SwiftUI
import UIKit

// MARK: - Device class

/// Hardware / posture class used by the panel registry. Layouts stay per device so a
/// Mac Quad cockpit never has to share a picker with a folded Duo cover.
enum DeviceClass: String, Codable, CaseIterable, Sendable, Hashable {
    case mac
    case iPad
    case iPhone
    case duoFolded
    case duoUnfolded

    /// Best-effort class from process and Duo posture. Callers that already have
    /// `CockpitLayoutMetrics` should prefer `from(metrics:)`.
    static func current(
        isMac: Bool = ProcessInfo.processInfo.isiOSAppOnMac,
        isDuoFolded: Bool = false,
        isDuoUnfolded: Bool = false
    ) -> DeviceClass {
        if isMac { return .mac }
        if isDuoFolded { return .duoFolded }
        if isDuoUnfolded { return .duoUnfolded }
        #if canImport(UIKit)
        if UIDevice.current.userInterfaceIdiom == .phone {
            let screen = UIScreen.main
            return phoneClass(
                for: screen.bounds.size,
                nativePixelSize: screen.nativeBounds.size,
                nativeScale: screen.nativeScale
            )
        }
        #endif
        return .iPad
    }

    /// Pure classifier used by tests and by setup when posture flags are unknown.
    static func inferred(
        isMac: Bool,
        idiomIsPhone: Bool,
        screenMinSide: CGFloat,
        screenMaxSide: CGFloat
    ) -> DeviceClass {
        if isMac { return .mac }
        if idiomIsPhone {
            return classifyPhoneCanvas(CGSize(width: screenMinSide, height: screenMaxSide))
        }
        return .iPad
    }

    static func from(
        metrics: CockpitLayoutMetrics,
        idiom: UIUserInterfaceIdiom? = nil
    ) -> DeviceClass {
        if metrics.isMac { return .mac }
        let hardwareIdiom = resolvedIdiom(idiom)
        switch metrics.posture {
        case .compactCover:
            // iPad Split View can be compact and near-square; that is still an iPad window.
            if hardwareIdiom == .pad { return .iPad }
            return metrics.isLikelyDuoHardware(idiom: hardwareIdiom) ? .duoFolded : .iPhone
        case .duoLandscape, .duoPortrait, .flexTabletop:
            if hardwareIdiom == .pad { return .iPad }
            return .duoUnfolded
        case .tabletOrDesktop:
            if hardwareIdiom == .phone { return .iPhone }
            return .iPad
        }
    }

    private static func resolvedIdiom(_ idiom: UIUserInterfaceIdiom?) -> UIUserInterfaceIdiom? {
        idiom ?? UIDevice.current.userInterfaceIdiom
    }

    /// Setup defaults must not treat an iPad Split View as a folded Duo cover.
    static func setupDevice(metrics: CockpitLayoutMetrics) -> DeviceClass {
        if metrics.isMac { return .mac }
        if UIDevice.current.userInterfaceIdiom == .pad { return .iPad }
        if UIDevice.current.userInterfaceIdiom == .phone {
            return phoneClass(for: metrics.size)
        }
        return from(metrics: metrics)
    }

    /// Ordinary iPhones stay `.iPhone` in every orientation. Only Duo-sized canvases use Duo classes.
    /// `nativePixelSize` / `nativeScale` ignore Display Zoom, which can move `bounds` off the Duo point ranges.
    static func phoneClass(
        for size: CGSize,
        nativePixelSize: CGSize? = nil,
        nativeScale: CGFloat = 0
    ) -> DeviceClass {
        if let nativePixelSize, nativeScale > 0 {
            let hardwarePoints = CGSize(
                width: nativePixelSize.width / nativeScale,
                height: nativePixelSize.height / nativeScale
            )
            let nativeClass = classifyPhoneCanvas(hardwarePoints)
            if nativeClass != .iPhone { return nativeClass }
        }
        return classifyPhoneCanvas(size)
    }

    /// Duo canvases are nearly square (~1.42–1.46). Ordinary iPhones are taller (~2.1).
    static func classifyPhoneCanvas(_ size: CGSize) -> DeviceClass {
        let maxSide = max(size.width, size.height)
        let minSide = min(size.width, size.height)
        guard minSide > 0 else { return .iPhone }
        let aspect = maxSide / minSide
        let duoAspect = aspect >= 1.30 && aspect <= 1.60
        if duoAspect && minSide >= 380 && minSide < 560 {
            return .duoFolded
        }
        if duoAspect && minSide >= 560 && minSide <= 720 {
            return .duoUnfolded
        }
        return .iPhone
    }
}

// MARK: - Panel identity

/// Every current free SR22 panel plus reserved slots for future paid packs.
enum AvionicsPanelID: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case g500PFD
    case g500MFD
    case gtn650Xi
    case gfc500
    case gtx345
    case gi275
    case pmaAudio
    case g1000NXi
    case g3xTouch
    case sixPack
    case avidyneIFD
    case aspenEFD

    var id: String { rawValue }

    /// Panels that ship in the free SR22 suite.
    static let freePanels: [AvionicsPanelID] = [
        .g500PFD, .g500MFD, .gtn650Xi, .gfc500, .gtx345, .gi275, .pmaAudio
    ]

    /// Reserved paid panel slots. Views ship in a later phase.
    static let paidPanels: [AvionicsPanelID] = [
        .g1000NXi, .g3xTouch, .sixPack, .avidyneIFD, .aspenEFD
    ]

    var isFreeSuite: Bool { Self.freePanels.contains(self) }
}

// MARK: - Store products

/// Non-consumable StoreKit products. `nil` on a module means the panel is free.
enum PanelProduct: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case g1000NXi = "com.xavionics.app.panel.g1000nxi"
    case g3xTouch = "com.xavionics.app.panel.g3xtouch"
    case sixPack = "com.xavionics.app.panel.sixpack"
    case avidyneAspen = "com.xavionics.app.panel.avidyneaspen"
    case allPanels = "com.xavionics.app.panel.allpanels"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .g1000NXi: return "G1000 NXi Pack"
        case .g3xTouch: return "G3X Touch Pack"
        case .sixPack: return "Classic Six-Pack"
        case .avidyneAspen: return "Avidyne / Aspen Pack"
        case .allPanels: return "All-Panels Bundle"
        }
    }

    var shortDescription: String {
        switch self {
        case .g1000NXi: return "G1000 NXi PFD/MFD and integrated autopilot"
        case .g3xTouch: return "G3X Touch PFD/MFD for experimental aircraft"
        case .sixPack: return "Steam gauges and analog radios"
        case .avidyneAspen: return "IFD navigator and Aspen Evolution displays"
        case .allPanels: return "Every current and future panel pack"
        }
    }

    /// Suggested App Store price in USD. StoreKit supplies the live localized price.
    var suggestedPriceUSD: Decimal {
        switch self {
        case .g1000NXi: return Decimal(string: "14.99")!
        case .g3xTouch: return Decimal(string: "12.99")!
        case .sixPack: return Decimal(string: "7.99")!
        case .avidyneAspen: return Decimal(string: "12.99")!
        case .allPanels: return Decimal(string: "29.99")!
        }
    }

    var suggestedPriceLabel: String {
        String(format: "$%.2f", NSDecimalNumber(decimal: suggestedPriceUSD).doubleValue)
    }

    /// Panels this product unlocks. The bundle unlocks every paid panel, including future ones.
    var unlockedPanels: Set<AvionicsPanelID> {
        switch self {
        case .g1000NXi: return [.g1000NXi]
        case .g3xTouch: return [.g3xTouch]
        case .sixPack: return [.sixPack]
        case .avidyneAspen: return [.avidyneIFD, .aspenEFD]
        case .allPanels: return Set(AvionicsPanelID.paidPanels)
        }
    }

    static var paidPacks: [PanelProduct] {
        [.g1000NXi, .g3xTouch, .sixPack, .avidyneAspen]
    }
}

// MARK: - Module protocol

/// Context passed to a panel's view factory. Free-suite screens still render through
/// `RootView`; paid panels use this for Coming Soon / Demo placeholders until their
/// real views ship.
struct PanelContext {
    var device: DeviceClass
    var isDemo: Bool = false
}

protocol AvionicsPanelModule: Sendable {
    var id: AvionicsPanelID { get }
    var displayName: String { get }
    var shortDescription: String { get }
    /// `nil` means the panel is part of the free SR22 suite.
    var product: PanelProduct? { get }
    var supportedDevices: Set<DeviceClass> { get }
    /// Pilot's Guide chapter that documents this panel. Drift-tested against `manifest.json`.
    var manualChapterID: String { get }
    @MainActor func makeView(context: PanelContext) -> AnyView
}

struct RegisteredPanelModule: AvionicsPanelModule {
    let id: AvionicsPanelID
    let displayName: String
    let shortDescription: String
    let product: PanelProduct?
    let supportedDevices: Set<DeviceClass>
    let manualChapterID: String
    private let factory: @MainActor @Sendable (PanelContext) -> AnyView

    init(
        id: AvionicsPanelID,
        displayName: String,
        shortDescription: String,
        product: PanelProduct?,
        supportedDevices: Set<DeviceClass> = Set(DeviceClass.allCases),
        manualChapterID: String = "02-garmin-panel-reference",
        factory: @escaping @MainActor @Sendable (PanelContext) -> AnyView
    ) {
        self.id = id
        self.displayName = displayName
        self.shortDescription = shortDescription
        self.product = product
        self.supportedDevices = supportedDevices
        self.manualChapterID = manualChapterID
        self.factory = factory
    }

    @MainActor
    func makeView(context: PanelContext) -> AnyView {
        factory(context)
    }
}

// MARK: - Registry

/// Single catalog of avionics panels. Adding a panel later is one module plus one
/// entry here; pickers and entitlement checks read from this list.
enum PanelRegistry {
    static let modules: [any AvionicsPanelModule] = [
        RegisteredPanelModule(
            id: .g500PFD,
            displayName: "G500 TXi PFD",
            shortDescription: "Primary flight display with synthetic vision",
            product: nil,
            manualChapterID: "02-garmin-panel-reference",
            factory: { context in AnyView(FreeSuitePanelMarker(name: "G500 TXi PFD", context: context)) }
        ),
        RegisteredPanelModule(
            id: .g500MFD,
            displayName: "G500 TXi MFD",
            shortDescription: "Moving map, EIS, charts, and terrain",
            product: nil,
            manualChapterID: "02-garmin-panel-reference",
            factory: { context in AnyView(FreeSuitePanelMarker(name: "G500 TXi MFD", context: context)) }
        ),
        RegisteredPanelModule(
            id: .gtn650Xi,
            displayName: "GTN 650Xi",
            shortDescription: "GPS/NAV/COM navigator",
            product: nil,
            manualChapterID: "02-garmin-panel-reference",
            factory: { context in AnyView(FreeSuitePanelMarker(name: "GTN 650Xi", context: context)) }
        ),
        RegisteredPanelModule(
            id: .gfc500,
            displayName: "GFC 500",
            shortDescription: "Autopilot controller",
            product: nil,
            manualChapterID: "02-garmin-panel-reference",
            factory: { context in AnyView(FreeSuitePanelMarker(name: "GFC 500", context: context)) }
        ),
        RegisteredPanelModule(
            id: .gtx345,
            displayName: "GTX 345",
            shortDescription: "ADS-B transponder",
            product: nil,
            manualChapterID: "02-garmin-panel-reference",
            factory: { context in AnyView(FreeSuitePanelMarker(name: "GTX 345", context: context)) }
        ),
        RegisteredPanelModule(
            id: .gi275,
            displayName: "GI 275",
            shortDescription: "Standby attitude and heading",
            product: nil,
            manualChapterID: "02-garmin-panel-reference",
            factory: { context in AnyView(FreeSuitePanelMarker(name: "GI 275", context: context)) }
        ),
        RegisteredPanelModule(
            id: .pmaAudio,
            displayName: "PMA Audio Panel",
            shortDescription: "Audio panel and marker beacons",
            product: nil,
            manualChapterID: "02-garmin-panel-reference",
            factory: { context in AnyView(FreeSuitePanelMarker(name: "PMA Audio Panel", context: context)) }
        ),
        RegisteredPanelModule(
            id: .g1000NXi,
            displayName: "G1000 NXi",
            shortDescription: "G1000 NXi PFD/MFD and integrated autopilot",
            product: .g1000NXi,
            manualChapterID: "02-garmin-panel-reference",
            factory: { context in AnyView(PaidPanelPlaceholderView(panelID: .g1000NXi, context: context)) }
        ),
        RegisteredPanelModule(
            id: .g3xTouch,
            displayName: "G3X Touch",
            shortDescription: "G3X Touch PFD/MFD for experimental aircraft",
            product: .g3xTouch,
            manualChapterID: "02-garmin-panel-reference",
            factory: { context in AnyView(PaidPanelPlaceholderView(panelID: .g3xTouch, context: context)) }
        ),
        RegisteredPanelModule(
            id: .sixPack,
            displayName: "Classic Six-Pack",
            shortDescription: "Steam gauges and analog radios",
            product: .sixPack,
            manualChapterID: "02-garmin-panel-reference",
            factory: { context in AnyView(PaidPanelPlaceholderView(panelID: .sixPack, context: context)) }
        ),
        RegisteredPanelModule(
            id: .avidyneIFD,
            displayName: "Avidyne IFD",
            shortDescription: "Avidyne IFD navigator",
            product: .avidyneAspen,
            manualChapterID: "02-garmin-panel-reference",
            factory: { context in AnyView(PaidPanelPlaceholderView(panelID: .avidyneIFD, context: context)) }
        ),
        RegisteredPanelModule(
            id: .aspenEFD,
            displayName: "Aspen EFD",
            shortDescription: "Aspen Evolution flight displays",
            product: .avidyneAspen,
            manualChapterID: "02-garmin-panel-reference",
            factory: { context in AnyView(PaidPanelPlaceholderView(panelID: .aspenEFD, context: context)) }
        ),
    ]

    private static let modulesByID: [AvionicsPanelID: any AvionicsPanelModule] = {
        Dictionary(uniqueKeysWithValues: modules.map { ($0.id, $0) })
    }()

    static func module(for id: AvionicsPanelID) -> (any AvionicsPanelModule)? {
        modulesByID[id]
    }

    static func modules(for device: DeviceClass) -> [any AvionicsPanelModule] {
        modules.filter { $0.supportedDevices.contains(device) }
    }

    static func modules(for device: DeviceClass, includingPaid: Bool) -> [any AvionicsPanelModule] {
        modules(for: device).filter { includingPaid || $0.product == nil }
    }

    static func isSupported(_ id: AvionicsPanelID, on device: DeviceClass) -> Bool {
        module(for: id)?.supportedDevices.contains(device) ?? false
    }

    static func product(for id: AvionicsPanelID) -> PanelProduct? {
        module(for: id)?.product
    }

    static func displayName(for id: AvionicsPanelID) -> String {
        module(for: id)?.displayName ?? id.rawValue
    }
}

// MARK: - Screen / CoverTab mapping

extension Screen {
    /// Panels this cockpit screen depends on. Layouts combine several free panels.
    var panelIDs: [AvionicsPanelID] {
        switch self {
        case .pfd: return [.g500PFD]
        case .mfd: return [.g500MFD]
        case .gi275: return [.gi275]
        case .controls: return [.gfc500, .gtx345, .pmaAudio]
        case .gtn, .dual: return [.gtn650Xi]
        case .atcCoach: return []
        case .duoStack: return [.gtn650Xi, .gfc500]
        case .duoSplit, .pfdMfd: return [.g500PFD, .g500MFD]
        case .pfdGtn: return [.g500PFD, .gtn650Xi]
        case .quad: return [.g500PFD, .g500MFD, .gfc500, .gtn650Xi]
        case .panel: return [.g500PFD, .g500MFD, .gtn650Xi, .gi275]
        }
    }

    /// Existing picker labels stay on `rawValue` so the free SR22 suite looks unchanged.
    var pickerTitle: String { rawValue }

    @MainActor
    func isAvailable(on device: DeviceClass, entitlements: EntitlementManager, demo: DemoModeManager) -> Bool {
        panelIDs.allSatisfy { id in
            PanelRegistry.isSupported(id, on: device)
                && (entitlements.isUnlocked(id) || demo.isDemoActive(for: id))
        }
    }
}

extension CoverTab {
    var panelID: AvionicsPanelID {
        switch self {
        case .gi275: return .gi275
        case .gfc: return .gfc500
        case .fpl: return .gtn650Xi
        case .pfd: return .g500PFD
        case .mfd: return .g500MFD
        }
    }

    /// Cover tabs keep their short labels; availability still comes from the registry.
    var pickerTitle: String { rawValue }

    @MainActor
    func isAvailable(on device: DeviceClass, entitlements: EntitlementManager, demo: DemoModeManager) -> Bool {
        PanelRegistry.isSupported(panelID, on: device)
            && (entitlements.isUnlocked(panelID) || demo.isDemoActive(for: panelID))
    }
}

extension Screen {
    @MainActor
    static func availableInstruments(
        on device: DeviceClass,
        entitlements: EntitlementManager,
        demo: DemoModeManager
    ) -> [Screen] {
        instruments.filter { $0.isAvailable(on: device, entitlements: entitlements, demo: demo) }
    }

    @MainActor
    static func availableLayouts(
        on device: DeviceClass,
        entitlements: EntitlementManager,
        demo: DemoModeManager
    ) -> [Screen] {
        layouts.filter { $0.isAvailable(on: device, entitlements: entitlements, demo: demo) }
    }
}

// MARK: - Placeholder views used by the registry factory

/// Marker used by free-suite modules. Live cockpit screens still render through RootView.
private struct FreeSuitePanelMarker: View {
    let name: String
    let context: PanelContext

    var body: some View {
        Text(name)
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
            .accessibilityLabel("\(name) on \(context.device.rawValue)")
    }
}

/// Coming Soon / Demo canvas for paid panels whose real views have not shipped.
struct PaidPanelPlaceholderView: View {
    let panelID: AvionicsPanelID
    let context: PanelContext
    var presentedFromStore: Bool = false
    @EnvironmentObject private var entitlements: EntitlementManager
    @EnvironmentObject private var demo: DemoModeManager
    @Environment(\.dismiss) private var dismiss
    @State private var showStore = false

    var body: some View {
        let module = PanelRegistry.module(for: panelID)
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 14) {
                Text(module?.displayName ?? panelID.rawValue)
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                Text(module?.shortDescription ?? "")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Text(context.isDemo || demo.isDemoActive(for: panelID)
                     ? "Demo preview — interactive panel views ship in a later update."
                     : "This panel pack is not installed yet.")
                    .font(.caption)
                    .foregroundStyle(.cyan)
                    .multilineTextAlignment(.center)
                HStack(spacing: 12) {
                    if !presentedFromStore {
                        Button("Avionics Store") { showStore = true }
                            .buttonStyle(.borderedProminent)
                            .tint(.cyan)
                    }
                    Button("Close") { dismiss() }
                        .buttonStyle(.bordered)
                }
            }
            .padding(24)

            if context.isDemo || demo.isDemoActive(for: panelID) {
                DemoWatermarkOverlay(
                    panelName: module?.displayName ?? panelID.rawValue,
                    remaining: demo.remaining(for: panelID),
                    onUpgrade: {
                        if presentedFromStore {
                            dismiss()
                        } else {
                            showStore = true
                        }
                    }
                )
            }
        }
        .sheet(isPresented: $showStore) {
            AvionicsStoreView()
                .environmentObject(entitlements)
                .environmentObject(demo)
        }
    }
}
