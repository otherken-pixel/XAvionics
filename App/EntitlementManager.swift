import Foundation
import StoreKit

enum EntitlementError: LocalizedError {
    case productUnavailable
    case cancelled
    case pending
    case unverified
    case storeKit(String)

    var errorDescription: String? {
        switch self {
        case .productUnavailable: return "This panel pack is not available from the App Store yet."
        case .cancelled: return "Purchase cancelled."
        case .pending: return "Purchase is pending approval."
        case .unverified: return "The App Store could not verify this purchase."
        case .storeKit(let message): return message
        }
    }
}

/// StoreKit 2 façade so unit tests can inject owned product IDs without the App Store.
protocol EntitlementStore: Sendable {
    func loadProducts() async throws -> [Product]
    func currentOwnedProductIDs() async -> Set<String>
    func purchase(_ product: Product) async throws -> EntitlementPurchaseResult
    func restore() async throws
    func listenForUpdates(_ handler: @escaping @Sendable (String) async -> Void) -> Task<Void, Never>
}

enum EntitlementPurchaseResult: Sendable {
    case purchased(productID: String)
    case cancelled
    case pending
}

struct StoreKitEntitlementStore: EntitlementStore {
    func loadProducts() async throws -> [Product] {
        try await Product.products(for: PanelProduct.allCases.map(\.rawValue))
    }

    func currentOwnedProductIDs() async -> Set<String> {
        var owned: Set<String> = []
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result else { continue }
            if transaction.revocationDate == nil {
                owned.insert(transaction.productID)
            }
        }
        return owned
    }

    func purchase(_ product: Product) async throws -> EntitlementPurchaseResult {
        let result = try await product.purchase()
        switch result {
        case .success(let verification):
            guard case .verified(let transaction) = verification else {
                throw EntitlementError.unverified
            }
            await transaction.finish()
            return .purchased(productID: transaction.productID)
        case .userCancelled:
            return .cancelled
        case .pending:
            return .pending
        @unknown default:
            throw EntitlementError.storeKit("Unknown purchase result.")
        }
    }

    func restore() async throws {
        try await AppStore.sync()
    }

    func listenForUpdates(_ handler: @escaping @Sendable (String) async -> Void) -> Task<Void, Never> {
        Task {
            for await result in Transaction.updates {
                guard case .verified(let transaction) = result else { continue }
                await transaction.finish()
                await handler(transaction.productID)
            }
        }
    }
}

/// In-memory store used by unit tests and by the Coming Soon preview when StoreKit
/// products are not configured.
final class InMemoryEntitlementStore: EntitlementStore, @unchecked Sendable {
    var owned: Set<String>
    var products: [Product] = []

    init(owned: Set<String> = []) {
        self.owned = owned
    }

    func loadProducts() async throws -> [Product] { products }

    func currentOwnedProductIDs() async -> Set<String> { owned }

    func purchase(_ product: Product) async throws -> EntitlementPurchaseResult {
        owned.insert(product.id)
        return .purchased(productID: product.id)
    }

    func restore() async throws {}

    func listenForUpdates(_ handler: @escaping @Sendable (String) async -> Void) -> Task<Void, Never> {
        Task {}
    }
}

/// Direct StoreKit 2 entitlements for panel packs. Free SR22 panels always unlock.
@MainActor
final class EntitlementManager: ObservableObject {
    static let cacheKey = "entitlements.ownedProductIDs"

    @Published private(set) var ownedProductIDs: Set<String>
    @Published private(set) var storeProducts: [Product] = []
    @Published private(set) var lastError: String?
    @Published private(set) var isRefreshing = false

    private let store: any EntitlementStore
    private let defaults: UserDefaults
    private var updatesTask: Task<Void, Never>?
    private let usesStoreKit: Bool

    init(
        store: any EntitlementStore = StoreKitEntitlementStore(),
        defaults: UserDefaults = .standard,
        startListening: Bool = true
    ) {
        self.store = store
        self.defaults = defaults
        self.usesStoreKit = startListening
        self.ownedProductIDs = Self.loadCache(from: defaults)
        if startListening {
            start()
        }
    }

    /// Test helper: no StoreKit, optional owned IDs, isolated defaults.
    static func testing(
        ownedProductIDs: Set<String> = [],
        defaults: UserDefaults = UserDefaults(suiteName: "entitlements.tests.\(UUID().uuidString)") ?? .standard
    ) -> EntitlementManager {
        defaults.set(Array(ownedProductIDs), forKey: cacheKey)
        return EntitlementManager(
            store: InMemoryEntitlementStore(owned: ownedProductIDs),
            defaults: defaults,
            startListening: false
        )
    }

    var ownedProducts: Set<PanelProduct> {
        Set(ownedProductIDs.compactMap(PanelProduct.init(rawValue:)))
    }

    func start() {
        updatesTask?.cancel()
        updatesTask = store.listenForUpdates { [weak self] _ in
            await self?.refresh()
        }
        Task { await refresh() }
    }

    func refresh() async {
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            storeProducts = try await store.loadProducts()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        let live = await store.currentOwnedProductIDs()
        if usesStoreKit {
            // Prefer live StoreKit entitlements when the listener is running.
            // Keep the offline cache if StoreKit returns nothing and we already
            // had a cached grant (unsigned CI / first launch with no products).
            if live.isEmpty && storeProducts.isEmpty && !ownedProductIDs.isEmpty {
                return
            }
            applyOwned(live)
        } else {
            applyOwned(live.isEmpty ? ownedProductIDs : live)
        }
    }

    func purchase(_ product: PanelProduct) async throws {
        lastError = nil
        let match = storeProducts.first(where: { $0.id == product.rawValue })
        let resolved: Product
        if let match {
            resolved = match
        } else {
            let loaded = try await store.loadProducts()
            storeProducts = loaded
            guard let found = loaded.first(where: { $0.id == product.rawValue }) else {
                throw EntitlementError.productUnavailable
            }
            resolved = found
        }
        switch try await store.purchase(resolved) {
        case .purchased:
            await refresh()
        case .cancelled:
            throw EntitlementError.cancelled
        case .pending:
            throw EntitlementError.pending
        }
    }

    func restore() async throws {
        lastError = nil
        try await store.restore()
        await refresh()
    }

    /// Free panels always return true. Paid panels unlock with their pack or All-Panels.
    func isUnlocked(_ panelID: AvionicsPanelID) -> Bool {
        Self.isUnlocked(panelID, ownedProductIDs: ownedProductIDs)
    }

    /// Pure entitlement rule used by tests and the manager.
    static func isUnlocked(_ panelID: AvionicsPanelID, ownedProductIDs: Set<String>) -> Bool {
        guard let product = PanelRegistry.product(for: panelID) else { return true }
        if ownedProductIDs.contains(PanelProduct.allPanels.rawValue) { return true }
        return ownedProductIDs.contains(product.rawValue)
    }

    func localizedPrice(for product: PanelProduct) -> String {
        storeProducts.first(where: { $0.id == product.rawValue })?.displayPrice
            ?? product.suggestedPriceLabel
    }

    /// Test / Demo hook: replace owned IDs without talking to StoreKit.
    func replaceOwnedProductIDsForTesting(_ ids: Set<String>) {
        applyOwned(ids)
    }

    private func applyOwned(_ ids: Set<String>) {
        ownedProductIDs = ids
        defaults.set(Array(ids).sorted(), forKey: Self.cacheKey)
    }

    private static func loadCache(from defaults: UserDefaults) -> Set<String> {
        Set(defaults.stringArray(forKey: cacheKey) ?? [])
    }
}
