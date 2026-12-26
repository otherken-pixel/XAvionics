import SwiftUI
import UIKit

// MARK: - Tactile Cockpit Haptics

/// Mechanical click feedback for rotary knobs, pitch wheel detents, and bezel keys
/// on handheld devices like iPhone Duo and iPad.
@MainActor
enum CockpitHaptics {
    private static let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private static let rigidImpact = UIImpactFeedbackGenerator(style: .rigid)
    private static let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private static let selection = UISelectionFeedbackGenerator()

    private static var enabled: Bool {
        guard !ProcessInfo.processInfo.isiOSAppOnMac else { return false }
        let defaults = UserDefaults.standard
        return defaults.object(forKey: SettingKey.cockpitHaptics) == nil ? true : defaults.bool(forKey: SettingKey.cockpitHaptics)
    }

    static func knobDetent(coarse: Bool = false) {
        guard enabled else { return }
        if coarse {
            rigidImpact.impactOccurred(intensity: 0.75)
        } else {
            selection.selectionChanged()
        }
    }

    static func softkeyTap() {
        guard enabled else { return }
        lightImpact.impactOccurred(intensity: 0.6)
    }

    static func modeEngage() {
        guard enabled else { return }
        mediumImpact.impactOccurred(intensity: 0.85)
    }
}

// MARK: - Hinge & Posture Geometry (iOS 27.1 ReservedRegion + Size-Class Fallback)

struct HingeDivision: Equatable, Sendable {
    enum Axis: Equatable, Sendable {
        case vertical    // Splits Left | Right (e.g. unfolded landscape / book pose)
        case horizontal  // Splits Top / Bottom (e.g. desk-stand / laptop flex pose)
    }

    let axis: Axis
    let frame: CGRect
    let isActive: Bool

    /// Width (for vertical hinge) or height (for horizontal hinge) reserved for the seam.
    var seamThickness: CGFloat {
        let raw = axis == .vertical ? frame.width : frame.height
        return isActive ? max(8, raw) : max(4, raw)
    }

    /// Leading pane size (Left width for vertical hinge, Top height for horizontal hinge).
    func leadingExtent(in container: CGSize) -> CGFloat {
        switch axis {
        case .vertical:
            let mid = frame.midX
            let halfSeam = seamThickness / 2
            guard mid > 120, mid < container.width - 120 else {
                return (container.width - seamThickness) / 2
            }
            return max(120, mid - halfSeam)
        case .horizontal:
            let mid = frame.midY
            let halfSeam = seamThickness / 2
            guard mid > 120, mid < container.height - 120 else {
                return (container.height - seamThickness) / 2
            }
            return max(120, mid - halfSeam)
        }
    }

    /// Trailing pane size (Right width for vertical hinge, Bottom height for horizontal hinge).
    func trailingExtent(in container: CGSize) -> CGFloat {
        let total = axis == .vertical ? container.width : container.height
        return max(120, total - leadingExtent(in: container) - seamThickness)
    }
}

/// Pure-geometry classification of the current window/display posture.
/// Follows Apple HIG: adapts to size classes, container bounds, and ReservedRegion
/// rather than hardcoding hardware model identifiers.
struct CockpitLayoutMetrics: Equatable, Sendable {
    enum Posture: Equatable, Sendable {
        case compactCover       // Outer cover display (e.g. 466x678 / 678x466) or narrow Split View
        case duoLandscape       // Unfolded landscape inner canvas (~890x626 pt, regular x regular)
        case duoPortrait        // Unfolded portrait inner canvas (~626x890 pt, regular x regular)
        case flexTabletop       // Partially folded with active horizontal hinge (angled top + flat bottom)
        case tabletOrDesktop    // Full-size iPad or Apple Silicon Mac
    }

    let size: CGSize
    let safeAreaInsets: EdgeInsets
    let horizontalCompact: Bool
    let verticalCompact: Bool
    let division: HingeDivision?
    let occlusions: [CGRect]
    let isMac: Bool

    var isLandscape: Bool { size.width >= size.height }

    var hasHardwareHinge: Bool { division != nil }

    var posture: Posture {
        if isMac { return .tabletOrDesktop }

        // Active horizontal hinge (laptop/desk-stand flex pose) takes priority
        if let div = division, div.isActive, div.axis == .horizontal, min(size.width, size.height) >= 480 {
            return .flexTabletop
        }

        // Compact width covers outer folded display (466x678 / 678x466) and narrow 50/50 Split View
        if horizontalCompact || size.width < 560 {
            return .compactCover
        }

        // Unfolded foldable inner canvas (~890x626 landscape or ~626x890 portrait)
        let maxSide = max(size.width, size.height)
        let minSide = min(size.width, size.height)
        if hasHardwareHinge || (maxSide <= 1020 && minSide >= 520) {
            return isLandscape ? .duoLandscape : .duoPortrait
        }

        return .tabletOrDesktop
    }

    /// Duo hardware is identified by a hinge or Duo-sized canvas, not by ordinary iPhone compact width.
    /// iPad Split View panes can match the Duo aspect range, so pad idiom never counts as Duo.
    var isLikelyDuoHardware: Bool {
        isLikelyDuoHardware(idiom: nil)
    }

    func isLikelyDuoHardware(idiom: UIUserInterfaceIdiom?) -> Bool {
        if isMac { return false }
        let resolvedIdiom = idiom ?? UIDevice.current.userInterfaceIdiom
        if resolvedIdiom == .pad { return false }
        if hasHardwareHinge { return true }
        return DeviceClass.classifyPhoneCanvas(size) != .iPhone
    }

    /// True when the container is an iPhone Duo unfolded display (flat or flexed).
    var isDuoUnfolded: Bool {
        switch posture {
        case .duoLandscape, .duoPortrait, .flexTabletop: return true
        default: return false
        }
    }

    /// True when a full-width panel is rendered at compact/Duo scale where touch hitboxes need enlargement.
    var needsEnlargedTouchTargets: Bool {
        !isMac && min(size.width, size.height) < 700
    }

    /// Extra trailing padding for top-trailing floating controls so they never sit under
    /// an asymmetric front camera `.occlusion` region on iPhone Duo.
    var topTrailingOcclusionPadding: EdgeInsets {
        var top: CGFloat = 4
        var trailing: CGFloat = 4
        for rect in occlusions where rect.minY < 96 && rect.maxX > size.width - 220 {
            if rect.maxX >= size.width - 40 {
                // Camera sits near top-trailing edge: shift pill inboard to the left of it
                let neededTrailing = max(4, size.width - rect.minX + 8)
                trailing = max(trailing, neededTrailing)
            } else {
                top = max(top, rect.maxY + 4)
            }
        }
        return EdgeInsets(top: top, leading: 0, bottom: 0, trailing: trailing)
    }

    /// Vertical hinge geometry for hinge-aligned Duo Split (real hardware hinge if present, else exact 50/50).
    var verticalSplitDivision: HingeDivision {
        if let div = division, div.axis == .vertical {
            return div
        }
        return HingeDivision(axis: .vertical,
                             frame: CGRect(x: size.width / 2 - 2, y: 0, width: 4, height: size.height),
                             isActive: false)
    }

    /// Horizontal hinge geometry for Laptop/Tabletop Flex pose (real hardware hinge if present, else 50/50).
    var horizontalSplitDivision: HingeDivision {
        if let div = division, div.axis == .horizontal {
            return div
        }
        return HingeDivision(axis: .horizontal,
                             frame: CGRect(x: 0, y: size.height / 2 - 4, width: size.width, height: 8),
                             isActive: false)
    }

    /// Builds metrics from a live SwiftUI `GeometryProxy`, reading iOS 27.1 `ReservedRegion`s when available.
    static func from(proxy: GeometryProxy,
                     horizontalSizeClass: UserInterfaceSizeClass?,
                     verticalSizeClass: UserInterfaceSizeClass?,
                     isMac: Bool = ProcessInfo.processInfo.isiOSAppOnMac) -> CockpitLayoutMetrics {
        var detectedDivision: HingeDivision?
        var detectedOcclusions: [CGRect] = []

        #if compiler(>=6.4)
        if #available(iOS 27.1, *) {
            // Query with `.includeInactive` so we still know exact hinge coordinates when unfolded flat.
            let divisions = proxy.reservedRegions(kind: .division, options: .includeInactive)
            if let primary = divisions.first(where: { $0.isActive }) ?? divisions.first {
                let rect = primary.frame
                // A vertical hinge is taller than it is wide (or has zero width along vertical midline);
                // a horizontal hinge is wider than it is tall.
                let axis: HingeDivision.Axis
                if rect.height > rect.width {
                    axis = .vertical
                } else if rect.width > rect.height {
                    axis = .horizontal
                } else {
                    // Zero-thickness crease: infer from container orientation (vertical in landscape book layout)
                    axis = proxy.size.width >= proxy.size.height ? .vertical : .horizontal
                }
                detectedDivision = HingeDivision(axis: axis, frame: rect, isActive: primary.isActive)
            }
            detectedOcclusions = proxy.reservedRegions(kind: .occlusion)
                .filter { $0.isActive && !$0.frame.isEmpty }
                .map(\.frame)
        }
        #endif

        return CockpitLayoutMetrics(
            size: proxy.size,
            safeAreaInsets: proxy.safeAreaInsets,
            horizontalCompact: horizontalSizeClass == .compact,
            verticalCompact: verticalSizeClass == .compact,
            division: detectedDivision,
            occlusions: detectedOcclusions,
            isMac: isMac
        )
    }
}
