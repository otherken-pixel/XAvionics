import XCTest
@testable import XAvionics

@MainActor
final class PanelEntitlementTests: XCTestCase {

    // MARK: - Free SR22 suite

    func testCurrentSR22PanelsAreFreeAndUnlockedWithEmptyEntitlements() {
        let entitlements = EntitlementManager.testing(ownedProductIDs: [])
        for panel in AvionicsPanelID.freePanels {
            XCTAssertNil(PanelRegistry.product(for: panel), "\(panel) should be free")
            XCTAssertTrue(entitlements.isUnlocked(panel), "\(panel) must stay unlocked with empty entitlements")
            XCTAssertTrue(EntitlementManager.isUnlocked(panel, ownedProductIDs: []))
        }
        XCTAssertEqual(Set(AvionicsPanelID.freePanels), [
            .g500PFD, .g500MFD, .gtn650Xi, .gfc500, .gtx345, .gi275, .pmaAudio
        ])
    }

    // MARK: - Paid packs

    func testFuturePaidPanelsAreLockedByDefault() {
        let entitlements = EntitlementManager.testing(ownedProductIDs: [])
        for panel in AvionicsPanelID.paidPanels {
            XCTAssertNotNil(PanelRegistry.product(for: panel), "\(panel) should map to a pack")
            XCTAssertFalse(entitlements.isUnlocked(panel), "\(panel) must be locked with empty entitlements")
        }
    }

    func testIndividualPackUnlocksOnlyItsPanels() {
        let cases: [(PanelProduct, Set<AvionicsPanelID>)] = [
            (.g1000NXi, [.g1000NXi]),
            (.g3xTouch, [.g3xTouch]),
            (.sixPack, [.sixPack]),
            (.avidyneAspen, [.avidyneIFD, .aspenEFD]),
        ]
        for (pack, unlocked) in cases {
            let entitlements = EntitlementManager.testing(ownedProductIDs: [pack.rawValue])
            for panel in AvionicsPanelID.paidPanels {
                XCTAssertEqual(
                    entitlements.isUnlocked(panel),
                    unlocked.contains(panel),
                    "\(pack) ownership should unlock \(unlocked) but not other paid panels; checked \(panel)"
                )
            }
            for panel in AvionicsPanelID.freePanels {
                XCTAssertTrue(entitlements.isUnlocked(panel))
            }
        }
    }

    func testAllPanelsBundleUnlocksEveryPaidPanel() {
        let entitlements = EntitlementManager.testing(ownedProductIDs: [PanelProduct.allPanels.rawValue])
        for panel in AvionicsPanelID.allCases {
            XCTAssertTrue(entitlements.isUnlocked(panel), "All-Panels must unlock \(panel)")
        }
    }

    func testProductIDsAndSuggestedPricesMatchTheApprovedPlan() {
        XCTAssertEqual(PanelProduct.g1000NXi.rawValue, "com.xavionics.app.panel.g1000nxi")
        XCTAssertEqual(PanelProduct.g3xTouch.rawValue, "com.xavionics.app.panel.g3xtouch")
        XCTAssertEqual(PanelProduct.sixPack.rawValue, "com.xavionics.app.panel.sixpack")
        XCTAssertEqual(PanelProduct.avidyneAspen.rawValue, "com.xavionics.app.panel.avidyneaspen")
        XCTAssertEqual(PanelProduct.allPanels.rawValue, "com.xavionics.app.panel.allpanels")
        XCTAssertEqual(PanelProduct.g1000NXi.suggestedPriceUSD, Decimal(string: "14.99"))
        XCTAssertEqual(PanelProduct.g3xTouch.suggestedPriceUSD, Decimal(string: "12.99"))
        XCTAssertEqual(PanelProduct.sixPack.suggestedPriceUSD, Decimal(string: "7.99"))
        XCTAssertEqual(PanelProduct.avidyneAspen.suggestedPriceUSD, Decimal(string: "12.99"))
        XCTAssertEqual(PanelProduct.allPanels.suggestedPriceUSD, Decimal(string: "29.99"))
    }

    func testOfflineCacheRestoresOwnedPacks() {
        let defaults = UserDefaults(suiteName: "entitlements.cache.\(UUID().uuidString)")!
        defaults.set([PanelProduct.sixPack.rawValue], forKey: EntitlementManager.cacheKey)
        let entitlements = EntitlementManager(
            store: InMemoryEntitlementStore(owned: []),
            defaults: defaults,
            startListening: false
        )
        XCTAssertTrue(entitlements.isUnlocked(.sixPack))
        XCTAssertFalse(entitlements.isUnlocked(.g1000NXi))
        XCTAssertTrue(entitlements.isUnlocked(.g500PFD))
    }

    // MARK: - Registry lookup

    func testRegistryLookupByPanelID() {
        for panel in AvionicsPanelID.allCases {
            let module = PanelRegistry.module(for: panel)
            XCTAssertNotNil(module, "Registry must contain \(panel)")
            XCTAssertEqual(module?.id, panel)
            XCTAssertFalse(module?.displayName.isEmpty ?? true)
            XCTAssertFalse(module?.shortDescription.isEmpty ?? true)
        }
        XCTAssertEqual(PanelRegistry.modules.count, AvionicsPanelID.allCases.count)
    }

    func testRegistryLookupByDeviceClassForMacIPadAndDuo() {
        for device in DeviceClass.allCases {
            let available = PanelRegistry.modules(for: device)
            XCTAssertEqual(Set(available.map(\.id)), Set(AvionicsPanelID.allCases),
                           "Every current panel slot should be registered for \(device)")
            for panel in AvionicsPanelID.freePanels {
                XCTAssertTrue(PanelRegistry.isSupported(panel, on: device))
            }
        }

        XCTAssertEqual(DeviceClass.current(isMac: true), .mac)
        XCTAssertEqual(DeviceClass.current(isMac: false, isDuoFolded: true), .duoFolded)
        XCTAssertEqual(DeviceClass.current(isMac: false, isDuoUnfolded: true), .duoUnfolded)
        XCTAssertEqual(DeviceClass.current(isMac: false), .iPad)
    }

    func testScreenAndCoverPickersStayAvailableForTheFreeSuite() {
        let entitlements = EntitlementManager.testing(ownedProductIDs: [])
        let demo = DemoModeManager()
        for device in DeviceClass.allCases {
            XCTAssertEqual(
                Screen.availableInstruments(on: device, entitlements: entitlements, demo: demo),
                Screen.instruments
            )
            XCTAssertEqual(
                Screen.availableLayouts(on: device, entitlements: entitlements, demo: demo),
                Screen.layouts
            )
            for tab in CoverTab.allCases {
                XCTAssertTrue(tab.isAvailable(on: device, entitlements: entitlements, demo: demo))
            }
        }
    }

    // MARK: - Demo mode

    func testDemoModeActivationAndExpiration() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let demo = DemoModeManager(duration: 300, now: { start })

        XCTAssertFalse(demo.isDemoActive(for: .g1000NXi, at: start))
        demo.startDemo(for: .g1000NXi, at: start)
        XCTAssertTrue(demo.isDemoActive(for: .g1000NXi, at: start))
        XCTAssertEqual(demo.activePanel, .g1000NXi)
        XCTAssertEqual(demo.remaining(for: .g1000NXi, at: start), 300, accuracy: 0.001)

        let mid = start.addingTimeInterval(120)
        XCTAssertTrue(demo.isDemoActive(for: .g1000NXi, at: mid))
        XCTAssertEqual(demo.remaining(for: .g1000NXi, at: mid), 180, accuracy: 0.001)
        XCTAssertFalse(demo.isDemoActive(for: .g3xTouch, at: mid), "Demo is scoped to the started panel")

        let expired = start.addingTimeInterval(300)
        XCTAssertFalse(demo.isDemoActive(for: .g1000NXi, at: expired))
        XCTAssertNil(demo.activePanel)
        XCTAssertEqual(demo.remaining(for: .g1000NXi, at: expired), 0)
    }

    func testDemoModeLetsALockedPanelPassAvailabilityWithoutUnlockingIt() {
        let entitlements = EntitlementManager.testing(ownedProductIDs: [])
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let demo = DemoModeManager(duration: 60, now: { start })
        XCTAssertFalse(entitlements.isUnlocked(.sixPack))
        demo.startDemo(for: .sixPack, at: start)
        XCTAssertTrue(demo.canAccess(.sixPack, entitlements: entitlements))
        XCTAssertFalse(entitlements.isUnlocked(.sixPack), "Demo must not write a permanent entitlement")
        demo.endDemo()
        XCTAssertFalse(demo.canAccess(.sixPack, entitlements: entitlements))
    }

    func testStoreFeatureFlagDefaultsToOff() {
        let key = AvionicsFeatureFlag.storeEnabledKey
        let previous = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.removeObject(forKey: key)
        XCTAssertFalse(AvionicsFeatureFlag.isStoreEnabled)
        if let previous {
            UserDefaults.standard.set(previous, forKey: key)
        }
    }
}
