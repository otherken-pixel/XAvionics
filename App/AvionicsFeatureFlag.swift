import Foundation

/// Phase 1 store UI stays in Coming Soon until paid panel views ship.
/// Flip `feature.avionicsStoreEnabled` in UserDefaults to exercise the purchase path.
enum AvionicsFeatureFlag {
    static let storeEnabledKey = "feature.avionicsStoreEnabled"

    static var isStoreEnabled: Bool {
        UserDefaults.standard.bool(forKey: storeEnabledKey)
    }
}
