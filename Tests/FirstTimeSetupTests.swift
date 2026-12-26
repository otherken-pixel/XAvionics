import XCTest
@testable import XAvionics

@MainActor
final class FirstTimeSetupTests: XCTestCase {
    override func setUp() {
        super.setUp()
        FirstTimeSetupStore.resetForTests()
    }

    override func tearDown() {
        FirstTimeSetupStore.resetForTests()
        super.tearDown()
    }

    func testBrandNewInstallPresentsSetup() {
        FirstTimeSetupStore.migrateIfNeeded()
        XCTAssertTrue(FirstTimeSetupStore.shouldPresentSetup())
        XCTAssertFalse(FirstTimeSetupStore.hasCompleted())
        XCTAssertFalse(FirstTimeSetupStore.allowsLocalNetwork())
    }

    func testExistingHostMigratesWithoutForcingSetup() {
        UserDefaults.standard.set("192.168.1.20", forKey: SettingKey.host)
        FirstTimeSetupStore.migrateIfNeeded()
        XCTAssertTrue(FirstTimeSetupStore.hasCompleted())
        XCTAssertFalse(FirstTimeSetupStore.shouldPresentSetup())
        XCTAssertTrue(FirstTimeSetupStore.allowsLocalNetwork())
    }

    func testExistingBenchPreferenceMigratesWithoutForcingSetup() {
        UserDefaults.standard.set(false, forKey: SettingKey.bench)
        FirstTimeSetupStore.migrateIfNeeded()
        XCTAssertTrue(FirstTimeSetupStore.hasCompleted())
        XCTAssertFalse(FirstTimeSetupStore.shouldPresentSetup())
    }

    func testLegacyOnboardingFlagMigratesWithoutForcingSetup() {
        UserDefaults.standard.set(true, forKey: "didCompleteOnboarding")
        FirstTimeSetupStore.migrateIfNeeded()
        XCTAssertTrue(FirstTimeSetupStore.hasCompleted())
        XCTAssertFalse(FirstTimeSetupStore.shouldPresentSetup())
    }

    func testSkippingStepsCanCompleteWithoutAnAPIKey() {
        let setup = FirstTimeSetupController()
        setup.presentIfNeeded(device: .iPad)
        XCTAssertTrue(setup.isPresenting)
        XCTAssertEqual(setup.step, .connect)
        setup.skipStep()
        XCTAssertEqual(setup.step, .aircraft)
        setup.skipStep()
        XCTAssertEqual(setup.step, .aiATC)
        setup.finish()
        XCTAssertFalse(setup.isPresenting)
        XCTAssertTrue(FirstTimeSetupStore.hasCompleted())
        XCTAssertFalse(ProviderKeychain.hasKey(.gemini))
    }

    func testDeferredBeaconDoesNotStartBeforeConnectOrScan() {
        FirstTimeSetupStore.migrateIfNeeded()
        XCTAssertFalse(FirstTimeSetupStore.allowsLocalNetwork())

        let link = XPlaneLink()
        link.startBenchPreview()
        XCTAssertTrue(link.isBench)
        XCTAssertFalse(link.isBeaconListening, "Cold launch during setup must not open the BECN socket")

        FirstTimeSetupStore.unlockLocalNetwork()
        link.beginUserDiscovery(host: "", probeMacLocalhost: false)
        XCTAssertTrue(link.isBeaconListening, "Scan / Connect is what starts BECN discovery")
        link.stop()
    }

    func testDeviceClassDefaultPanels() {
        XCTAssertEqual(FirstTimeSetupStore.factoryDefaultPanel(for: .mac), .quad)
        XCTAssertEqual(FirstTimeSetupStore.factoryDefaultPanel(for: .iPad), .pfd)
        XCTAssertEqual(FirstTimeSetupStore.factoryDefaultPanel(for: .duoUnfolded), .duoStack)
        XCTAssertEqual(FirstTimeSetupStore.factoryDefaultPanel(for: .duoFolded), .gi275)

        FirstTimeSetupStore.saveDefaultPanel(.pfdGtn, for: .iPad)
        FirstTimeSetupStore.saveDefaultPanel(.quad, for: .mac)
        FirstTimeSetupStore.saveDefaultPanel(.duoStack, for: .duoUnfolded)
        FirstTimeSetupStore.saveDefaultPanel(.gi275, for: .duoFolded)

        XCTAssertEqual(FirstTimeSetupStore.resolvedDefaultPanel(for: .iPad), .pfdGtn)
        XCTAssertEqual(FirstTimeSetupStore.resolvedDefaultPanel(for: .mac), .quad)
        XCTAssertEqual(FirstTimeSetupStore.resolvedDefaultPanel(for: .duoUnfolded), .duoStack)
        XCTAssertEqual(FirstTimeSetupStore.resolvedDefaultPanel(for: .duoFolded), .gi275)
        XCTAssertEqual(UserDefaults.standard.string(forKey: SettingKey.defaultPanelIPad), Screen.pfdGtn.rawValue)
        XCTAssertEqual(UserDefaults.standard.string(forKey: SettingKey.coverTab), CoverTab.gi275.rawValue)
    }

    func testStep2AppliesAircraftAndTailNumber() {
        let atc = ATCEngine()
        FirstTimeSetupStore.applyAircraft(.c172S)
        FirstTimeSetupStore.applyTailNumber("n5123a", atc: atc)

        XCTAssertEqual(UserDefaults.standard.string(forKey: SettingKey.aircraftProfile), AircraftProfile.c172S.id)
        XCTAssertEqual(UserDefaults.standard.integer(forKey: SettingKey.vr), AircraftProfile.c172S.vr)
        XCTAssertEqual(atc.tailNumber, "N5123A")
        XCTAssertEqual(
            ATCEngine.phoneticCallsign(atc.tailNumber, aircraftType: AircraftProfile.c172S.atcTelephony),
            "Skyhawk 5 1 2 3 Alpha"
        )
    }

    func testStep3SkipLeavesAIOptional() {
        FirstTimeSetupStore.complete()
        XCTAssertTrue(FirstTimeSetupStore.hasCompleted())
        XCTAssertTrue(FirstTimeSetupStore.allowsLocalNetwork())
        let atc = ATCEngine()
        XCTAssertFalse(atc.hasActiveProviderKey)
    }

    func testConnectionStatusNeverReliesOnColorAlone() {
        XCTAssertEqual(CockpitConnectionStatus.from(isLive: true, isBench: false).rawValue, "LIVE")
        XCTAssertEqual(CockpitConnectionStatus.from(isLive: true, isBench: true).rawValue, "BENCH")
        XCTAssertEqual(CockpitConnectionStatus.from(isLive: false, isBench: false).rawValue, "NO X-PLANE")
    }
}
