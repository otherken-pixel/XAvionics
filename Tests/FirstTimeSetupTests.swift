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

    func testConnectionOnlyContinueDoesNotAdvanceIntoFullSetup() {
        FirstTimeSetupStore.complete()
        let setup = FirstTimeSetupController()
        setup.presentConnectionStep()
        setup.manualHost = "192.168.1.20"
        setup.advance()
        XCTAssertFalse(setup.isPresenting)
        XCTAssertFalse(setup.connectionOnly)
        XCTAssertEqual(setup.step, .connect)
        XCTAssertTrue(FirstTimeSetupStore.hasCompleted())
    }

    func testTypedHostIsRetainedForFinish() {
        let setup = FirstTimeSetupController()
        setup.presentIfNeeded(device: .iPad)
        setup.manualHost = " 192.168.1.44 "
        XCTAssertEqual(setup.chosenHost, "192.168.1.44")
        setup.advance()
        XCTAssertEqual(setup.step, .aircraft)
        XCTAssertEqual(setup.chosenHost, "192.168.1.44")
    }

    func testScanExitsPersistedBenchModeBeforeDiscovery() {
        UserDefaults.standard.set(true, forKey: SettingKey.bench)
        FirstTimeSetupStore.unlockLocalNetwork()
        let link = XPlaneLink()
        link.start(host: "")
        XCTAssertTrue(link.isBench)
        link.beginUserDiscovery(host: "192.168.1.20", probeMacLocalhost: false)
        XCTAssertFalse(UserDefaults.standard.bool(forKey: SettingKey.bench))
        XCTAssertFalse(link.isBench)
        XCTAssertTrue(link.isBeaconListening)
        link.stop()
    }

    func testDuoDeviceClassInferenceAndDefaults() {
        XCTAssertEqual(
            DeviceClass.inferred(isMac: false, idiomIsPhone: true, screenMinSide: 466, screenMaxSide: 678),
            .duoFolded
        )
        XCTAssertEqual(
            DeviceClass.inferred(isMac: false, idiomIsPhone: true, screenMinSide: 626, screenMaxSide: 890),
            .duoUnfolded
        )
        XCTAssertEqual(
            DeviceClass.inferred(isMac: false, idiomIsPhone: false, screenMinSide: 820, screenMaxSide: 1180),
            .iPad
        )
        XCTAssertEqual(
            DeviceClass.inferred(isMac: false, idiomIsPhone: true, screenMinSide: 390, screenMaxSide: 844),
            .iPhone,
            "Ordinary iPhones must not be classified as a folded Duo"
        )
        XCTAssertEqual(
            DeviceClass.inferred(isMac: false, idiomIsPhone: true, screenMinSide: 430, screenMaxSide: 932),
            .iPhone
        )
        XCTAssertEqual(FirstTimeSetupStore.factoryDefaultPanel(for: .iPhone), .pfd)
        XCTAssertEqual(FirstTimeSetupStore.factoryDefaultPanel(for: .duoFolded), .gi275)
        XCTAssertEqual(FirstTimeSetupStore.panelChoices(for: .duoFolded), [.gi275])

        let setup = FirstTimeSetupController()
        setup.presentIfNeeded(device: .duoFolded)
        XCTAssertEqual(setup.defaultPanel, .gi275)
        setup.updateDeviceClass(.duoUnfolded)
        XCTAssertEqual(setup.defaultPanel, .duoStack)
    }

    func testSecondWindowDoesNotResetInProgressSetup() {
        let setup = FirstTimeSetupController()
        setup.presentIfNeeded(device: .iPad)
        setup.skipStep()
        setup.tailNumber = "N99ZZ"
        setup.selectedProfileID = AircraftProfile.c172S.id
        setup.presentIfNeeded(device: .iPad)
        XCTAssertEqual(setup.step, .aircraft)
        XCTAssertEqual(setup.tailNumber, "N99ZZ")
        XCTAssertEqual(setup.selectedProfileID, AircraftProfile.c172S.id)
        XCTAssertTrue(setup.isPresenting)
    }

    func testLaunchCountIncrementsOncePerProcess() {
        FirstTimeSetupStore.complete()
        XCTAssertEqual(FirstTimeSetupStore.launchCount(), 1)
        let setup = FirstTimeSetupController()
        setup.presentIfNeeded(device: .iPad)
        setup.presentIfNeeded(device: .iPad)
        XCTAssertEqual(FirstTimeSetupStore.launchCount(), 1)
    }

    func testRerunClearsLocalNetworkUnlock() {
        FirstTimeSetupStore.complete()
        XCTAssertTrue(FirstTimeSetupStore.allowsLocalNetwork())
        FirstTimeSetupStore.resetForRerun()
        XCTAssertFalse(FirstTimeSetupStore.hasCompleted())
        XCTAssertFalse(FirstTimeSetupStore.allowsLocalNetwork())
    }

    func testRerunClearsPreviousScanTimeout() {
        let setup = FirstTimeSetupController()
        setup.presentIfNeeded(device: .iPad)
        setup.noteScanStarted()
        setup.scanStartedAt = Date().addingTimeInterval(-(FirstTimeSetupStore.discoveryTimeout + 1))
        XCTAssertTrue(setup.scanTimedOut)
        setup.finish()
        XCTAssertNil(setup.scanStartedAt)
        XCTAssertFalse(setup.scanTimedOut)

        setup.noteScanStarted()
        setup.scanStartedAt = Date().addingTimeInterval(-(FirstTimeSetupStore.discoveryTimeout + 1))
        setup.presentFullAssistant(device: .iPad)
        XCTAssertNil(setup.scanStartedAt)
        XCTAssertFalse(setup.scanTimedOut)
        XCTAssertFalse(setup.isScanning)
    }

    func testRestartedScanGetsANewGeneration() {
        let setup = FirstTimeSetupController()
        setup.noteScanStarted()
        let first = setup.nextScanGeneration()
        setup.noteScanRestartedAfterInterruption()
        XCTAssertTrue(setup.isScanning)
        XCTAssertNotEqual(setup.scanGeneration, first)
        XCTAssertNotNil(setup.scanStartedAt)
    }

    func testConnectionOnlyDismissRestoresInterruptedLiveSession() {
        let setup = FirstTimeSetupController()
        setup.presentConnectionStep()
        setup.restoreLiveAfterConnectionOnly = true
        XCTAssertTrue(setup.shouldRestoreLiveAfterConnectionOnlyDismiss())
        setup.choseCompanionPairing = true
        XCTAssertFalse(setup.shouldRestoreLiveAfterConnectionOnlyDismiss())
    }

    func testSuspendingCompanionForSetupKeepsPersistedRole() {
        UserDefaults.standard.set(PanelSync.Role.companion.rawValue, forKey: "panelSyncRole")
        let link = XPlaneLink()
        let navigator = Navigator()
        let sync = PanelSync()
        sync.start(navigator: navigator, link: link)
        XCTAssertEqual(sync.role, .companion)
        link.isCompanionRelayed = true
        sync.suspendCompanionForLocalSetup()
        XCTAssertTrue(sync.isCompanionSuspendedForSetup)
        XCTAssertEqual(sync.role, .companion)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "panelSyncRole"), PanelSync.Role.companion.rawValue)
        XCTAssertFalse(link.isCompanionRelayed)
        link.start(host: "")
        XCTAssertFalse(link.isCompanionRelayed, "Suspended Companion must not block a later local start")
        link.stop()
        sync.persistSoloLeavingCompanion()
        XCTAssertEqual(sync.role, .solo)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "panelSyncRole"), PanelSync.Role.solo.rawValue)
    }

    func testBenchOrConnectLeavesCompanionEvenWithoutSuspensionFlag() {
        UserDefaults.standard.set(PanelSync.Role.companion.rawValue, forKey: "panelSyncRole")
        let sync = PanelSync()
        XCTAssertEqual(sync.role, .companion)
        XCTAssertFalse(sync.isCompanionSuspendedForSetup)
        sync.persistSoloLeavingCompanion()
        XCTAssertEqual(sync.role, .solo)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "panelSyncRole"), PanelSync.Role.solo.rawValue)
    }

    func testSuspendedCompanionRestartDoesNotStartCompanionNetworking() {
        UserDefaults.standard.set(PanelSync.Role.companion.rawValue, forKey: "panelSyncRole")
        let link = XPlaneLink()
        let navigator = Navigator()
        let sync = PanelSync()
        sync.start(navigator: navigator, link: link)
        sync.suspendCompanionForLocalSetup()
        sync.restart()
        XCTAssertTrue(sync.isCompanionSuspendedForSetup)
        XCTAssertEqual(sync.role, .companion)
        XCTAssertFalse(link.isCompanionRelayed)
        XCTAssertEqual(sync.status, "Off (Solo)")
        UserDefaults.standard.set(PanelSync.Role.solo.rawValue, forKey: "panelSyncRole")
    }

    func testConnectionOnlyScanIsRememberedUntilDismiss() {
        let setup = FirstTimeSetupController()
        setup.presentConnectionStep()
        setup.restoreLiveAfterConnectionOnly = true
        setup.liveHostBeforeConnectionOnly = "192.168.1.20"
        XCTAssertFalse(setup.connectionOnlyScanStarted)
        setup.noteScanStarted()
        XCTAssertTrue(setup.connectionOnlyScanStarted)
        XCTAssertTrue(setup.shouldRestoreLiveAfterConnectionOnlyDismiss())
        setup.presentConnectionStep()
        XCTAssertFalse(setup.connectionOnlyScanStarted)
        XCTAssertEqual(setup.liveHostBeforeConnectionOnly, "")
    }

    func testSceneActivationPreservesScanAndLiveSession() {
        XCTAssertTrue(
            FirstTimeSetupStore.shouldPreserveLinkOnSceneActivation(
                setupPresenting: true,
                isScanning: true,
                beaconListening: true,
                isLive: false,
                isBench: false
            )
        )
        XCTAssertTrue(
            FirstTimeSetupStore.shouldPreserveLinkOnSceneActivation(
                setupPresenting: true,
                isScanning: false,
                beaconListening: false,
                isLive: true,
                isBench: false
            )
        )
        XCTAssertFalse(
            FirstTimeSetupStore.shouldPreserveLinkOnSceneActivation(
                setupPresenting: true,
                isScanning: false,
                beaconListening: false,
                isLive: true,
                isBench: true
            )
        )
        XCTAssertFalse(
            FirstTimeSetupStore.shouldPreserveLinkOnSceneActivation(
                setupPresenting: true,
                isScanning: true,
                beaconListening: false,
                isLive: false,
                isBench: false
            ),
            "A stale scan flag must not preserve a link that backgrounding already stopped"
        )
    }

    func testScanTimeoutAndConnectClearScanningFlag() {
        let setup = FirstTimeSetupController()
        setup.presentIfNeeded(device: .iPad)
        setup.noteScanStarted()
        XCTAssertTrue(setup.isScanning)
        setup.noteScanTimedOut()
        XCTAssertFalse(setup.isScanning)
        XCTAssertNotNil(setup.scanStartedAt)

        setup.noteScanStarted()
        setup.noteLiveConnectionChosen()
        XCTAssertFalse(setup.isScanning)
        XCTAssertTrue(setup.choseLiveConnection)
    }

    func testConnectionOnlyScanRemembersBenchRestore() {
        let setup = FirstTimeSetupController()
        setup.presentConnectionStep()
        setup.restoreBenchAfterConnectionOnlyScan = true
        setup.dismissConnectionOnly()
        XCTAssertTrue(setup.consumeBenchRestoreAfterConnectionOnlyScan())
        XCTAssertFalse(setup.consumeBenchRestoreAfterConnectionOnlyScan())
    }

    func testConnectionOnlyCardResetsEarlierConnectAndPairChoices() {
        let setup = FirstTimeSetupController()
        setup.choseLiveConnection = true
        setup.choseCompanionPairing = true
        setup.choseBench = true
        setup.presentConnectionStep()
        XCTAssertFalse(setup.choseLiveConnection)
        XCTAssertFalse(setup.choseCompanionPairing)
        XCTAssertFalse(setup.choseBench)
        XCTAssertFalse(setup.restoreBenchAfterConnectionOnlyScan)
        setup.restoreLiveAfterConnectionOnly = true
        XCTAssertTrue(setup.shouldRestoreLiveAfterConnectionOnlyDismiss())
    }

    func testSecondConnectionOnlyScanKeepsBenchRestore() {
        let setup = FirstTimeSetupController()
        setup.presentConnectionStep()
        setup.rememberBenchRestoreIfNeeded(persistedBench: true, liveBenchSession: false)
        XCTAssertTrue(setup.restoreBenchAfterConnectionOnlyScan)

        setup.noteScanStarted()
        setup.noteScanTimedOut()
        setup.rememberBenchRestoreIfNeeded(persistedBench: false, liveBenchSession: false)
        XCTAssertTrue(
            setup.restoreBenchAfterConnectionOnlyScan,
            "A second Scan must keep the original Bench restore until dismiss or Connect"
        )
        XCTAssertTrue(setup.shouldRestoreBenchAfterConnectionOnlyDismiss())
    }

    func testPairingAfterScanDoesNotRestoreBench() {
        let setup = FirstTimeSetupController()
        setup.presentConnectionStep()
        setup.rememberBenchRestoreIfNeeded(persistedBench: true, liveBenchSession: true)
        setup.choseCompanionPairing = true
        XCTAssertFalse(setup.shouldRestoreBenchAfterConnectionOnlyDismiss())
    }

    func testHostMatchRequiresExactAddress() {
        XCTAssertTrue(FirstTimeSetupStore.hostsMatch(endpoint: "192.168.1.20:49000", chosen: "192.168.1.20"))
        XCTAssertTrue(FirstTimeSetupStore.hostsMatch(endpoint: "192.168.1.20:49000", chosen: "192.168.1.20:49000"))
        XCTAssertFalse(FirstTimeSetupStore.hostsMatch(endpoint: "192.168.1.20:49000", chosen: "192.168.1.2"))
        XCTAssertFalse(FirstTimeSetupStore.hostsMatch(endpoint: "192.168.1.2:49000", chosen: "192.168.1.20"))
    }

    func testStoppingCompanionSyncClearsRelayFlag() {
        UserDefaults.standard.set(PanelSync.Role.solo.rawValue, forKey: "panelSyncRole")
        let link = XPlaneLink()
        let navigator = Navigator()
        let sync = PanelSync()
        sync.start(navigator: navigator, link: link)
        link.isCompanionRelayed = true
        XCTAssertTrue(link.isCompanionRelayed)
        sync.stop()
        XCTAssertFalse(link.isCompanionRelayed)
        link.start(host: "")
        XCTAssertFalse(link.isCompanionRelayed)
        link.stop()
    }

    func testFinishDoesNotNeedToRestartAnAlreadyChosenHost() {
        let link = XPlaneLink()
        XCTAssertFalse(link.isLive && !link.isBench)
        // The live-session guard is endpoint based; an idle link must still be eligible to connect.
        XCTAssertTrue(link.session.connectedEndpoint.isEmpty)
    }

    func testRerunInvokesLocalNetworkStopHandler() {
        let previous = FirstTimeSetupStore.onRerun
        var stopped = false
        FirstTimeSetupStore.onRerun = { stopped = true }
        FirstTimeSetupStore.complete()
        FirstTimeSetupStore.resetForRerun()
        XCTAssertTrue(stopped)
        XCTAssertFalse(FirstTimeSetupStore.allowsLocalNetwork())
        FirstTimeSetupStore.onRerun = previous
    }

    func testBenchPreviewStopsAPreviousLiveDiscoverySocket() {
        FirstTimeSetupStore.unlockLocalNetwork()
        let link = XPlaneLink()
        link.beginUserDiscovery(host: "", probeMacLocalhost: false)
        XCTAssertTrue(link.isBeaconListening)
        link.startBenchPreview()
        XCTAssertTrue(link.isBench)
        XCTAssertTrue(link.isBenchPreview)
        XCTAssertFalse(link.isBeaconListening)
        link.stop()
    }
}
