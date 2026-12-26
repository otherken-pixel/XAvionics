import XCTest
import CloudKit
import SwiftUI
import UIKit
@testable import XAvionics

@MainActor
final class PilotProfileCloudSyncTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var directory: URL!
    private var profiles: PilotProfileStore!
    private var coaching: CoachingSessionStore!

    override func setUp() {
        super.setUp()
        suiteName = "xavionics.phase4.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        profiles = PilotProfileStore.testing(defaults: defaults, directory: directory)
        coaching = CoachingSessionStore.testing(defaults: defaults, directory: directory)
        ProviderKeychain.resetForTests()
    }

    override func tearDown() {
        ProviderKeychain.resetForTests()
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    func testFirstLaunchMigratesFlatUserDefaultsIntoDefaultProfile() {
        defaults.set("c172s", forKey: SettingKey.aircraftProfile)
        defaults.set("N737ER", forKey: "practiceTailNumber")
        defaults.set("192.168.1.20", forKey: SettingKey.host)
        defaults.set(true, forKey: SettingKey.bench)
        defaults.set(RadioCoachMode.prompted.rawValue, forKey: "radioCoachMode")
        defaults.set(ControllerPace.slow.rawValue, forKey: "atcControllerPace")
        defaults.set(true, forKey: "atcCopyByEar")
        defaults.set(false, forKey: "atcPartyLineEnabled")
        defaults.set(AIProviderID.openai.rawValue, forKey: "atcAIProvider")
        defaults.set(GeminiATCPipelineMode.liveRealtime.rawValue, forKey: "atcGeminiPipelineMode")
        defaults.set(ATCVoiceEngine.openai.rawValue, forKey: "atcVoiceEngine")
        defaults.set(62, forKey: SettingKey.vx)
        defaults.set("Skyhawk", forKey: SettingKey.customATCAircraftType)

        let profile = profiles.migrateFromUserDefaultsIfNeeded()

        XCTAssertEqual(profile.tailNumber, "N737ER")
        XCTAssertEqual(profile.aircraftProfileID, "c172s")
        XCTAssertEqual(profile.xplane.host, "192.168.1.20")
        XCTAssertTrue(profile.xplane.benchMode)
        XCTAssertEqual(profile.customATCCallsign, "Skyhawk")
        XCTAssertEqual(profile.vSpeeds.vx, 62)
        XCTAssertEqual(profile.atc.coachMode, RadioCoachMode.prompted.rawValue)
        XCTAssertEqual(profile.atc.pace, ControllerPace.slow.rawValue)
        XCTAssertTrue(profile.atc.copyByEar)
        XCTAssertFalse(profile.atc.partyLine)
        XCTAssertEqual(profile.atc.activeProvider, .openai)
        XCTAssertEqual(profile.atc.transportMode, GeminiATCPipelineMode.liveRealtime.rawValue)
        XCTAssertEqual(profile.atc.ttsVoiceEngine, .openai)
        XCTAssertTrue(profile.name.contains("C172") || profile.name.contains("Default"))
        XCTAssertEqual(profiles.profiles.count, 1)
    }

    func testProfileSwitchAppliesAircraftTailHostAndATCPreferences() {
        var first = PilotProfile.makeDefault(name: "SR22 Home", from: defaults)
        first.tailNumber = "N224SR"
        first.aircraftProfileID = "sr22g1"
        first.xplane.host = "10.0.0.2"
        first.atc.activeProvider = .gemini
        first.atc.coachMode = RadioCoachMode.guided.rawValue

        var second = PilotProfile.makeDefault(name: "Skyhawk Trip", from: defaults)
        second.tailNumber = "N172SP"
        second.aircraftProfileID = "c172s"
        second.xplane.host = "127.0.0.1"
        second.atc.activeProvider = .claude
        second.atc.coachMode = RadioCoachMode.checkride.rawValue
        second.vSpeeds.vr = 55

        profiles.replaceForTests(profiles: [first, second], active: first.id)
        profiles.applyActiveProfileToRuntime()
        XCTAssertEqual(defaults.string(forKey: "practiceTailNumber"), "N224SR")
        XCTAssertEqual(defaults.string(forKey: SettingKey.host), "10.0.0.2")

        profiles.switchTo(second.id)
        XCTAssertEqual(defaults.string(forKey: "practiceTailNumber"), "N172SP")
        XCTAssertEqual(defaults.string(forKey: SettingKey.aircraftProfile), "c172s")
        XCTAssertEqual(defaults.string(forKey: SettingKey.host), "127.0.0.1")
        XCTAssertEqual(defaults.string(forKey: "atcAIProvider"), AIProviderID.claude.rawValue)
        XCTAssertEqual(defaults.string(forKey: "radioCoachMode"), RadioCoachMode.checkride.rawValue)
        XCTAssertEqual(defaults.integer(forKey: SettingKey.vr), 55)
        XCTAssertEqual(profiles.activeProfileID, second.id)
    }

    func testPerProfileKeychainIsolationAndLegacyFallback() {
        let profileA = UUID()
        let profileB = UUID()
        ProviderKeychain.activeProfileID = nil
        _ = ProviderKeychain.save("legacy-gemini", slot: .gemini)
        XCTAssertEqual(ProviderKeychain.load(.gemini, profileID: profileA), "legacy-gemini")

        _ = ProviderKeychain.save("key-a", slot: .gemini, profileID: profileA)
        _ = ProviderKeychain.save("key-b", slot: .gemini, profileID: profileB)
        XCTAssertEqual(ProviderKeychain.load(.gemini, profileID: profileA), "key-a")
        XCTAssertEqual(ProviderKeychain.load(.gemini, profileID: profileB), "key-b")
        XCTAssertNotEqual(
            ProviderKeychain.load(.gemini, profileID: profileA),
            ProviderKeychain.load(.gemini, profileID: profileB)
        )

        let encoded = try! JSONEncoder().encode(PilotProfile.makeDefault(from: defaults))
        let json = String(data: encoded, encoding: .utf8) ?? ""
        XCTAssertFalse(json.contains("key-a"))
        XCTAssertFalse(json.contains("legacy-gemini"))
        XCTAssertFalse(json.lowercased().contains("apikey"))
    }

    func testPerDeviceDefaultPanelIsolation() {
        var profile = PilotProfile.makeDefault(from: defaults)
        var mac = profile.layout(for: .mac)
        mac.defaultPanelOnOpen = Screen.quad.rawValue
        profile.setLayout(mac, for: .mac)
        var duo = profile.layout(for: .duoUnfolded)
        duo.defaultPanelOnOpen = Screen.duoStack.rawValue
        profile.setLayout(duo, for: .duoUnfolded)
        var folded = profile.layout(for: .duoFolded)
        folded.defaultPanelOnOpen = Screen.gi275.rawValue
        profile.setLayout(folded, for: .duoFolded)

        profiles.replaceForTests(profiles: [profile], active: profile.id)
        profiles.setDefaultPanelOnOpen(.quad, device: .mac)
        profiles.setDefaultPanelOnOpen(.duoStack, device: .duoUnfolded)

        let stored = profiles.activeProfile!
        XCTAssertEqual(stored.layout(for: .mac).defaultPanelOnOpen, Screen.quad.rawValue)
        XCTAssertEqual(stored.layout(for: .duoUnfolded).defaultPanelOnOpen, Screen.duoStack.rawValue)
        XCTAssertEqual(stored.layout(for: .duoFolded).defaultPanelOnOpen, Screen.gi275.rawValue)
        XCTAssertNotEqual(
            stored.layout(for: .mac).defaultPanelOnOpen,
            stored.layout(for: .duoUnfolded).defaultPanelOnOpen
        )
        XCTAssertEqual(profiles.launchScreen(for: .mac), .quad)
        XCTAssertEqual(profiles.launchScreen(for: .duoUnfolded), .duoStack)
    }

    func testAppendOnlyCoachingUnionMergeKeepsBestGradeAndPersistsAcrossReload() async {
        let profileID = UUID()
        defaults.set(true, forKey: CoachingSessionStore.importedDefaultsKey)
        coaching.bootstrap(profileID: profileID)

        let macSession = CoachingSessionRecord(
            sessionID: UUID(),
            profileID: profileID,
            timestamp: Date(timeIntervalSince1970: 100),
            scenarioID: "kjqf-kclt",
            kind: .scenario,
            overallScore: 72,
            grade: "PASS · GOOD COMMS",
            categoryScores: ["readbacks": 72],
            readbackAccuracy: 72,
            mistakes: ["frequency"],
            deviceClass: .mac,
            title: "Charlotte hop",
            route: "KJQF-KCLT"
        )
        let duoSession = CoachingSessionRecord(
            sessionID: UUID(),
            profileID: profileID,
            timestamp: Date(timeIntervalSince1970: 200),
            scenarioID: "kjqf-kclt",
            kind: .scenario,
            overallScore: 94,
            grade: "CHECKRIDE PASS · SHARP",
            categoryScores: ["readbacks": 94],
            readbackAccuracy: 94,
            mistakes: [],
            deviceClass: .duoUnfolded,
            title: "Charlotte hop",
            route: "KJQF-KCLT"
        )
        let laterWorse = CoachingSessionRecord(
            sessionID: UUID(),
            profileID: profileID,
            timestamp: Date(timeIntervalSince1970: 300),
            scenarioID: "kjqf-kclt",
            kind: .scenario,
            overallScore: 60,
            grade: "PRACTICE AGAIN",
            categoryScores: ["readbacks": 60],
            readbackAccuracy: 60,
            mistakes: ["readbacks"],
            deviceClass: .iPad,
            title: "Charlotte hop",
            route: "KJQF-KCLT"
        )
        let drillPass = CoachingSessionRecord(
            sessionID: UUID(),
            profileID: profileID,
            timestamp: Date(timeIntervalSince1970: 400),
            scenarioID: "CRAFT",
            kind: .readbackDrill,
            overallScore: 100,
            grade: "PASS",
            categoryScores: ["readbacks": 100],
            readbackAccuracy: 100,
            mistakes: [],
            deviceClass: .iPad,
            title: "Clearance",
            route: nil
        )
        let debrief = CoachingSessionRecord(
            sessionID: UUID(),
            profileID: profileID,
            timestamp: Date(timeIntervalSince1970: 500),
            scenarioID: "kjqf-kclt",
            kind: .debrief,
            overallScore: 94,
            grade: "CHECKRIDE PASS · SHARP",
            categoryScores: ["readbacks": 94, "frequencyUse": 100],
            readbackAccuracy: 94,
            mistakes: [],
            deviceClass: .mac,
            title: "Charlotte hop",
            route: "KJQF-KCLT"
        )

        XCTAssertTrue(coaching.append(macSession))
        XCTAssertFalse(coaching.append(macSession), "append-only store must ignore duplicate sessionIDs")
        coaching.unionMerge([duoSession, laterWorse, drillPass, debrief])
        coaching.unionMerge([macSession, duoSession])

        XCTAssertEqual(Set(coaching.sessions.map(\.sessionID)).count, 5)
        let stats = coaching.stats(for: profileID)
        XCTAssertEqual(stats.bestGrades["kjqf-kclt"], "CHECKRIDE PASS · SHARP")
        XCTAssertEqual(stats.currentDrillStreak, 1)
        XCTAssertFalse(coaching.debriefReports(for: profileID).isEmpty)

        let reloaded = CoachingSessionStore.testing(defaults: defaults, directory: directory)
        reloaded.bootstrap(profileID: profileID)
        XCTAssertEqual(reloaded.sessions.count, 5)
        XCTAssertEqual(reloaded.stats(for: profileID).bestGrades["kjqf-kclt"], "CHECKRIDE PASS · SHARP")
        XCTAssertEqual(reloaded.stats(for: profileID).currentDrillStreak, 1)
        XCTAssertEqual(reloaded.debriefReports(for: profileID).first?.grade, "CHECKRIDE PASS · SHARP")
    }

    func testLegacyGradeAndApproachImportIsNonDestructive() {
        let profileID = UUID()
        defaults.set(["demo-scenario": "PASS · GOOD COMMS"], forKey: "completedScenarioGrades")
        let report = ApproachTracker.Report(
            title: "KCLT ILS 18C",
            completedAt: Date(timeIntervalSince1970: 50),
            samples: [],
            maxLatDots: 0.2,
            rmsLatDots: 0.1,
            maxVertDots: 0.2,
            rmsVertDots: 0.1,
            minIAS: 80,
            maxIAS: 90,
            maxSinkBelow500: 400,
            grade: .stable,
            notes: ["Needles stayed inside."]
        )
        let reportsURL = directory.appendingPathComponent("ApproachReports.json")
        try! JSONEncoder().encode([report]).write(to: reportsURL)

        coaching.bootstrap(profileID: profileID)
        XCTAssertEqual(defaults.dictionary(forKey: "completedScenarioGrades")?["demo-scenario"] as? String, "PASS · GOOD COMMS")
        XCTAssertTrue(coaching.sessions.contains { $0.scenarioID == "demo-scenario" && $0.kind == .scenario })
        XCTAssertTrue(coaching.sessions.contains { $0.sessionID == report.id && $0.kind == .approach })
        XCTAssertTrue(FileManager.default.fileExists(atPath: reportsURL.path))
    }

    func testOfflineCloudKitFallbackKeepsLocalPersistence() async {
        let profile = profiles.migrateFromUserDefaultsIfNeeded()
        let mock = MockCloudProfileTransport()
        mock.available = false
        let sync = CloudProfileSyncEngine.testing(profiles: profiles, coaching: coaching, transport: mock)

        await sync.sync()

        XCTAssertEqual(sync.status, .unavailable)
        XCTAssertEqual(profiles.activeProfile?.id, profile.id)
        XCTAssertEqual(profiles.profiles.count, 1)

        mock.available = true
        mock.failNext = true
        await sync.sync()
        XCTAssertEqual(sync.status, .offline)
        XCTAssertEqual(profiles.profiles.count, 1)

        mock.failNext = false
        let remote = PilotProfile.makeDefault(name: "iPad Copy", from: defaults, id: profile.id, now: Date().addingTimeInterval(60))
        mock.profiles = [remote]
        let remoteSession = CoachingSessionRecord(
            sessionID: UUID(),
            profileID: profile.id,
            timestamp: Date(),
            scenarioID: "remote",
            kind: .readbackDrill,
            overallScore: 100,
            grade: "PASS",
            categoryScores: [:],
            readbackAccuracy: 100,
            mistakes: [],
            deviceClass: .iPad,
            title: nil,
            route: nil
        )
        mock.sessions = [remoteSession]
        defaults.set(true, forKey: CoachingSessionStore.importedDefaultsKey)
        coaching.bootstrap(profileID: profile.id)
        await sync.sync()
        XCTAssertEqual(sync.status, .synced)
        XCTAssertEqual(profiles.activeProfile?.name, "iPad Copy")
        XCTAssertTrue(coaching.sessions.contains { $0.sessionID == remoteSession.sessionID })
        XCTAssertFalse(CloudKitRuntime.canUseCloudKit, "Unit tests must never require an iCloud account")
    }

    func testNamedPanelPresetSaveAndSwitch() {
        let profile = profiles.migrateFromUserDefaultsIfNeeded()
        profiles.replaceForTests(profiles: [profile], active: profile.id)
        let preset = profiles.savePreset(name: "Night Dual", screen: .pfdGtn, device: .iPad)
        XCTAssertEqual(preset?.name, "Night Dual")
        XCTAssertEqual(profiles.presets(for: .iPad).count, 1)
        XCTAssertEqual(profiles.applyPreset(preset!.id), .pfdGtn)
        XCTAssertEqual(defaults.string(forKey: SettingKey.screen), Screen.pfdGtn.rawValue)
    }

    func testIsSessionOnlyDoesNotDeadlockWhenProfileIsActive() {
        let profileID = UUID()
        ProviderKeychain.activeProfileID = profileID
        _ = ProviderKeychain.save("session-or-keychain", slot: .gemini, profileID: profileID)
        XCTAssertFalse(ProviderKeychain.isSessionOnly(.grok) && ProviderKeychain.load(.grok) != nil)
        _ = ProviderKeychain.isSessionOnly(.gemini)
        XCTAssertEqual(ProviderKeychain.load(.gemini, profileID: profileID), "session-or-keychain")
    }

    func testDeletingOneProfileKeyKeepsLegacyFallbackForOtherProfiles() {
        let profileA = UUID()
        let profileB = UUID()
        ProviderKeychain.rememberProfileIDs([profileA, profileB])
        ProviderKeychain.activeProfileID = nil
        _ = ProviderKeychain.save("legacy-shared", slot: .gemini)
        _ = ProviderKeychain.save("key-a", slot: .gemini, profileID: profileA)
        ProviderKeychain.delete(.gemini, profileID: profileA)
        XCTAssertEqual(ProviderKeychain.load(.gemini, profileID: profileB), "legacy-shared")
        XCTAssertEqual(ProviderKeychain.loadUnscoped(.gemini), "legacy-shared")
    }

    func testDuoDeviceClassIsNotClassifiedAsIPadWhenFlagsAreSet() {
        XCTAssertEqual(DeviceClass.current(isMac: false, isDuoFolded: true, isDuoUnfolded: false), .duoFolded)
        XCTAssertEqual(DeviceClass.current(isMac: false, isDuoFolded: false, isDuoUnfolded: true), .duoUnfolded)
        profiles.replaceForTests(profiles: [PilotProfile.makeDefault(from: defaults)], active: profiles.activeProfileID ?? UUID())
        let profile = profiles.migrateFromUserDefaultsIfNeeded()
        profiles.replaceForTests(profiles: [profile], active: profile.id)
        profiles.noteLastScreen(.duoStack, device: .duoUnfolded)
        profiles.noteLastScreen(.pfd, device: .iPad)
        XCTAssertEqual(profiles.activeProfile?.layout(for: .duoUnfolded).lastScreen, Screen.duoStack.rawValue)
        XCTAssertEqual(profiles.activeProfile?.layout(for: .iPad).lastScreen, Screen.pfd.rawValue)
    }

    func testDeletedProfilesAndPresetsStayDeletedAfterRemoteMerge() {
        var first = PilotProfile.makeDefault(name: "Keep", from: defaults)
        var second = PilotProfile.makeDefault(name: "Delete Me", from: defaults)
        profiles.replaceForTests(profiles: [first, second], active: first.id)
        let preset = profiles.savePreset(name: "Gone", screen: .mfd, device: .iPad)!
        profiles.deletePreset(preset.id)
        profiles.deleteProfile(second.id)
        XCTAssertEqual(profiles.profiles.map(\.name), ["Keep"])

        profiles.mergeRemoteTombstones([])
        profiles.mergeRemoteProfiles([first, second])
        profiles.mergeRemotePresets([preset])
        XCTAssertFalse(profiles.profiles.contains { $0.id == second.id })
        XCTAssertFalse(profiles.presets.contains { $0.id == preset.id })
    }

    func testRestoredDebriefsAreDeduplicatedAndKeepFlightDetails() {
        let profileID = UUID()
        defaults.set(true, forKey: CoachingSessionStore.importedDefaultsKey)
        coaching.bootstrap(profileID: profileID)
        let stamp = Date(timeIntervalSince1970: 1_000)
        let deduction = DebriefDeduction(
            category: .readbacks,
            atcSaid: "Cleared ILS",
            pilotDid: "Roger",
            correctResponse: "Cleared ILS 18C"
        )
        coaching.append(CoachingSessionRecord(
            sessionID: UUID(), profileID: profileID, timestamp: stamp, scenarioID: "kjqf",
            kind: .scenario, overallScore: 90, grade: "PASS · GOOD COMMS",
            categoryScores: ["readbacks": 90], readbackAccuracy: 90, mistakes: ["readbacks"],
            deviceClass: .iPad, title: "Hop", route: "A-B",
            stepsCompleted: 8, totalSteps: 10, deductions: [deduction]
        ))
        coaching.append(CoachingSessionRecord(
            sessionID: UUID(), profileID: profileID, timestamp: stamp, scenarioID: "kjqf",
            kind: .debrief, overallScore: 90, grade: "PASS · GOOD COMMS",
            categoryScores: ["readbacks": 90], readbackAccuracy: 90, mistakes: ["readbacks"],
            deviceClass: .iPad, title: "Hop", route: "A-B",
            stepsCompleted: 8, totalSteps: 10, highlights: ["Completed 8/10"], deductions: [deduction]
        ))
        let reports = coaching.debriefReports(for: profileID)
        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(reports.first?.stepsCompleted, 8)
        XCTAssertEqual(reports.first?.totalSteps, 10)
        XCTAssertEqual(reports.first?.deductions.count, 1)
        XCTAssertEqual(coaching.stats(for: profileID).weakSpots.filter { $0 == "readbacks" }.count, 1)
    }

    func testSwitchingToEmptyProfileClearsPreviousCoachingHistory() {
        let first = PilotProfile.makeDefault(name: "Has History", from: defaults)
        let second = PilotProfile.makeDefault(name: "Empty", from: defaults)
        profiles.replaceForTests(profiles: [first, second], active: first.id)
        defaults.set(true, forKey: CoachingSessionStore.importedDefaultsKey)
        CoachingSessionStore.shared.replaceForTests([
            CoachingSessionRecord(
                sessionID: UUID(), profileID: first.id, timestamp: Date(), scenarioID: "demo",
                kind: .debrief, overallScore: 80, grade: "PASS · GOOD COMMS",
                categoryScores: [:], readbackAccuracy: 80, mistakes: [],
                deviceClass: .iPad, title: "Demo", route: nil
            )
        ])
        coaching.append(CoachingSessionRecord(
            sessionID: UUID(), profileID: first.id, timestamp: Date(), scenarioID: "demo",
            kind: .debrief, overallScore: 80, grade: "PASS · GOOD COMMS",
            categoryScores: [:], readbackAccuracy: 80, mistakes: [],
            deviceClass: .iPad, title: "Demo", route: nil
        ))
        let atc = ATCEngine()
        atc.restoreCoachingHistory(from: coaching, profileID: first.id)
        XCTAssertFalse(atc.debriefReports.isEmpty)
        XCTAssertEqual(atc.completedScenarioGrades["demo"], "PASS · GOOD COMMS")

        atc.restoreCoachingHistory(from: coaching, profileID: second.id)
        XCTAssertTrue(atc.debriefReports.isEmpty)
        XCTAssertTrue(atc.completedScenarioGrades.isEmpty)
    }

    func testCaptureBumpsUpdatedAtAndLaunchKeepsUncommittedDefaults() {
        var profile = PilotProfile.makeDefault(name: "Local", from: defaults, now: Date(timeIntervalSince1970: 10))
        profiles.replaceForTests(profiles: [profile], active: profile.id)
        defaults.set("N999ZZ", forKey: "practiceTailNumber")
        defaults.set("10.0.0.9", forKey: SettingKey.host)
        profiles.captureActiveProfileFromRuntime()
        XCTAssertEqual(profiles.activeProfile?.tailNumber, "N999ZZ")
        XCTAssertGreaterThan(profiles.activeProfile!.updatedAt, Date(timeIntervalSince1970: 10))

        let captured = profiles.activeProfile!
        var remote = captured
        remote.tailNumber = "NOLD"
        remote.updatedAt = Date(timeIntervalSince1970: 11)
        defaults.set("N999ZZ", forKey: "practiceTailNumber")
        profiles.mergeRemoteProfiles([remote])
        XCTAssertEqual(profiles.activeProfile?.tailNumber, "N999ZZ")
    }

    func testPanelChangeDoesNotBumpProfileTimestamp() {
        let profile = PilotProfile.makeDefault(name: "Layout", from: defaults, now: Date(timeIntervalSince1970: 50))
        profiles.replaceForTests(profiles: [profile], active: profile.id)
        let before = profiles.activeProfile!.updatedAt
        profiles.noteLastScreen(.mfd, device: .iPad)
        profiles.notePaneChoice("duoSplitRightPane", value: "ATC", device: .duoUnfolded)
        profiles.noteSplitOrFull("full", device: .iPad)
        XCTAssertEqual(profiles.activeProfile?.updatedAt, before)
        XCTAssertEqual(profiles.activeProfile?.layout(for: .iPad).lastScreen, Screen.mfd.rawValue)
        XCTAssertEqual(profiles.activeProfile?.layout(for: .duoUnfolded).paneChoices["duoSplitRightPane"], "ATC")
        XCTAssertEqual(profiles.activeProfile?.layout(for: .iPad).splitOrFull, "full")
    }

    func testMissingCloudKitSchemaIsTreatedAsEmptyRemote() {
        XCTAssertTrue(CloudKitPrivateTransport.isMissingSchema(CKError(.unknownItem)))
    }

    func testDefaultPanelAndPresetBumpLayoutTimestamp() {
        let profile = PilotProfile.makeDefault(name: "Layout", from: defaults)
        profiles.replaceForTests(profiles: [profile], active: profile.id)
        let before = profiles.activeProfile!.layout(for: .iPad).updatedAt
        profiles.setDefaultPanelOnOpen(.mfd, device: .iPad)
        XCTAssertGreaterThan(profiles.activeProfile!.layout(for: .iPad).updatedAt, before)
        let preset = profiles.savePreset(name: "Night", screen: .pfdGtn, device: .iPad)!
        let mid = profiles.activeProfile!.layout(for: .iPad).updatedAt
        _ = profiles.applyPreset(preset.id)
        XCTAssertGreaterThanOrEqual(profiles.activeProfile!.layout(for: .iPad).updatedAt, mid)
        XCTAssertEqual(profiles.activeProfile?.layout(for: .iPad).lastScreen, Screen.pfdGtn.rawValue)
    }

    func testApplyingProfileDoesNotRewriteLayoutsFromObservers() {
        var profile = PilotProfile.makeDefault(from: defaults)
        var duo = profile.layout(for: .duoUnfolded)
        duo.paneChoices["duoSplitRightPane"] = "ATC"
        duo.updatedAt = Date(timeIntervalSince1970: 10)
        profile.setLayout(duo, for: .duoUnfolded)
        var ipad = profile.layout(for: .iPad)
        ipad.splitOrFull = "full"
        ipad.updatedAt = Date(timeIntervalSince1970: 11)
        profile.setLayout(ipad, for: .iPad)
        profiles.replaceForTests(profiles: [profile], active: profile.id)
        profiles.applyActiveProfileToRuntime()
        XCTAssertEqual(profiles.activeProfile?.layout(for: .duoUnfolded).paneChoices["duoSplitRightPane"], "ATC")
        XCTAssertEqual(profiles.activeProfile?.layout(for: .iPad).splitOrFull, "full")
        XCTAssertEqual(profiles.activeProfile?.layout(for: .duoUnfolded).updatedAt, Date(timeIntervalSince1970: 10))
    }

    func testDeletedProfileKeyDoesNotFallBackToLegacy() {
        let profileA = UUID()
        let profileB = UUID()
        ProviderKeychain.rememberProfileIDs([profileA, profileB])
        ProviderKeychain.activeProfileID = nil
        _ = ProviderKeychain.save("legacy-shared", slot: .gemini)
        _ = ProviderKeychain.save("key-a", slot: .gemini, profileID: profileA)
        ProviderKeychain.delete(.gemini, profileID: profileA)
        XCTAssertNil(ProviderKeychain.load(.gemini, profileID: profileA))
        XCTAssertEqual(ProviderKeychain.load(.gemini, profileID: profileB), "legacy-shared")
        ProviderKeychain.forgetProfileID(profileA)
        XCTAssertEqual(ProviderKeychain.load(.gemini, profileID: profileB), "legacy-shared")
    }

    func testSyncUnionsRemoteCoachingBeforeReloadingATC() async {
        let profile = profiles.migrateFromUserDefaultsIfNeeded()
        defaults.set(true, forKey: CoachingSessionStore.importedDefaultsKey)
        coaching.bootstrap(profileID: profile.id)
        let mock = MockCloudProfileTransport()
        let remoteSession = CoachingSessionRecord(
            sessionID: UUID(),
            profileID: profile.id,
            timestamp: Date(),
            scenarioID: "remote-flight",
            kind: .debrief,
            overallScore: 91,
            grade: "CHECKRIDE PASS · SHARP",
            categoryScores: ["readbacks": 91],
            readbackAccuracy: 91,
            mistakes: [],
            deviceClass: .iPad,
            title: "Remote hop",
            route: "A-B",
            stepsCompleted: 9,
            totalSteps: 10
        )
        mock.sessions = [remoteSession]
        let atc = ATCEngine()
        profiles.attach(atc: atc)
        let sync = CloudProfileSyncEngine.testing(profiles: profiles, coaching: coaching, transport: mock)
        await sync.sync()
        XCTAssertEqual(sync.status, .synced)
        XCTAssertTrue(coaching.sessions.contains { $0.sessionID == remoteSession.sessionID })
        atc.restoreCoachingHistory(from: coaching, profileID: profile.id)
        XCTAssertEqual(atc.completedScenarioGrades["remote-flight"], "CHECKRIDE PASS · SHARP")
        XCTAssertEqual(atc.debriefReports.first?.scenarioTitle, "Remote hop")
        XCTAssertEqual(atc.debriefReports.first?.totalSteps, 10)
    }

    func testOrdinaryIPhoneSizesAreNotClassifiedAsDuo() {
        XCTAssertEqual(DeviceClass.phoneClass(for: CGSize(width: 393, height: 852)), .iPhone)
        XCTAssertEqual(DeviceClass.phoneClass(for: CGSize(width: 852, height: 393)), .iPhone)
        XCTAssertEqual(DeviceClass.phoneClass(for: CGSize(width: 430, height: 932)), .iPhone)
        XCTAssertEqual(DeviceClass.phoneClass(for: CGSize(width: 466, height: 678)), .duoFolded)
        XCTAssertEqual(DeviceClass.phoneClass(for: CGSize(width: 890, height: 626)), .duoUnfolded)
        XCTAssertNotEqual(DeviceClass.phoneClass(for: CGSize(width: 393, height: 852)), .duoFolded)
        // Display Zoom shrinks point bounds; native pixels still identify the Duo canvas.
        XCTAssertEqual(
            DeviceClass.phoneClass(
                for: CGSize(width: 420, height: 610),
                nativePixelSize: CGSize(width: 1398, height: 2034),
                nativeScale: 3
            ),
            .duoFolded
        )
        XCTAssertEqual(DeviceClass.phoneClass(for: CGSize(width: 420, height: 610)), .duoFolded)
        XCTAssertEqual(DeviceClass.phoneClass(for: CGSize(width: 800, height: 564)), .duoUnfolded)
        XCTAssertEqual(DeviceClass.phoneClass(for: CGSize(width: 375, height: 812)), .iPhone)
    }

    func testCloudKitCacheDropsRecordsTheServerNoLongerReturns() {
        let pruned = CloudKitPrivateTransport.prunedCacheKeys(
            existing: ["PilotProfile/aaa", "PilotProfile/bbb", "PanelPresetRecord/ccc"],
            recordType: "PilotProfile",
            returnedNames: ["aaa"]
        )
        XCTAssertEqual(Set(pruned), ["PilotProfile/aaa", "PanelPresetRecord/ccc"])
        let emptied = CloudKitPrivateTransport.prunedCacheKeys(
            existing: ["PilotProfile/aaa"],
            recordType: "PilotProfile",
            returnedNames: []
        )
        XCTAssertTrue(emptied.isEmpty)
    }

    func testCloudKitCacheKeepsRecordsThatFailedToFetch() {
        let pruned = CloudKitPrivateTransport.prunedCacheKeys(
            existing: ["PilotProfile/aaa", "PilotProfile/bbb", "PilotProfile/ccc", "PanelPresetRecord/ddd"],
            recordType: "PilotProfile",
            returnedNames: ["aaa"],
            failedNames: ["bbb"]
        )
        XCTAssertEqual(Set(pruned), ["PilotProfile/aaa", "PilotProfile/bbb", "PanelPresetRecord/ddd"])
        XCTAssertFalse(pruned.contains("PilotProfile/ccc"), "A clean fetch may still drop records the server no longer returns")
    }

    func testCompactIPadSplitViewIsNotClassifiedAsDuo() {
        let splitView = CockpitLayoutMetrics(
            size: CGSize(width: 500, height: 744),
            safeAreaInsets: EdgeInsets(),
            horizontalCompact: true,
            verticalCompact: false,
            division: nil,
            occlusions: [],
            isMac: false
        )
        XCTAssertEqual(splitView.posture, .compactCover)
        XCTAssertEqual(DeviceClass.classifyPhoneCanvas(splitView.size), .duoFolded)
        XCTAssertFalse(splitView.isLikelyDuoHardware(idiom: .pad))
        XCTAssertEqual(DeviceClass.from(metrics: splitView, idiom: .pad), .iPad)
        XCTAssertEqual(DeviceClass.from(metrics: splitView), .iPad)

        let duoCover = CockpitLayoutMetrics(
            size: CGSize(width: 466, height: 678),
            safeAreaInsets: EdgeInsets(),
            horizontalCompact: true,
            verticalCompact: false,
            division: nil,
            occlusions: [],
            isMac: false
        )
        XCTAssertTrue(duoCover.isLikelyDuoHardware(idiom: .phone))
        XCTAssertEqual(DeviceClass.from(metrics: duoCover, idiom: .phone), .duoFolded)
        XCTAssertEqual(DeviceClass.from(metrics: duoCover, idiom: .pad), .iPad)

        let ordinaryPhone = CockpitLayoutMetrics(
            size: CGSize(width: 393, height: 852),
            safeAreaInsets: EdgeInsets(),
            horizontalCompact: true,
            verticalCompact: false,
            division: nil,
            occlusions: [],
            isMac: false
        )
        XCTAssertEqual(DeviceClass.from(metrics: ordinaryPhone, idiom: .phone), .iPhone)
    }

    func testSettingsSaveCapturesHostAfterDefaultsAreWritten() {
        let profile = profiles.migrateFromUserDefaultsIfNeeded()
        profiles.replaceForTests(profiles: [profile], active: profile.id)
        defaults.set("10.0.0.4", forKey: SettingKey.host)
        defaults.set(true, forKey: SettingKey.bench)
        profiles.captureActiveProfileFromRuntime()
        XCTAssertEqual(profiles.activeProfile?.xplane.host, "10.0.0.4")
        XCTAssertEqual(profiles.activeProfile?.xplane.benchMode, true)
    }

    func testResurrectedRemoteProfileDropsStaleTombstone() {
        var first = PilotProfile.makeDefault(name: "Keep", from: defaults)
        var second = PilotProfile.makeDefault(name: "Gone", from: defaults, now: Date(timeIntervalSince1970: 10))
        profiles.replaceForTests(profiles: [first, second], active: first.id)
        profiles.deleteProfile(second.id)
        XCTAssertTrue(profiles.tombstonedProfileIDs().contains(second.id))
        second.updatedAt = Date().addingTimeInterval(60)
        second.name = "Restored"
        profiles.mergeRemoteProfiles([second], reloadATC: false)
        XCTAssertTrue(profiles.profiles.contains { $0.id == second.id })
        XCTAssertFalse(profiles.tombstonedProfileIDs().contains(second.id))
    }

    func testPartialMockSaveFailureIsNotReportedSynced() async {
        _ = profiles.migrateFromUserDefaultsIfNeeded()
        let mock = MockCloudProfileTransport()
        mock.failSaves = true
        let sync = CloudProfileSyncEngine.testing(profiles: profiles, coaching: coaching, transport: mock)
        await sync.sync()
        XCTAssertEqual(sync.status, .offline)
    }

    func testOverlappingSyncCallsDoNotRunConcurrentSaves() async {
        _ = profiles.migrateFromUserDefaultsIfNeeded()
        let mock = MockCloudProfileTransport()
        let sync = CloudProfileSyncEngine.testing(profiles: profiles, coaching: coaching, transport: mock)
        async let first: Void = sync.sync()
        async let second: Void = sync.sync()
        _ = await (first, second)
        XCTAssertEqual(mock.maxConcurrentSaves, 1)
        XCTAssertEqual(sync.status, .synced)
    }

    func testLegacyGeminiFallbackIsNotConsumedByOneProfile() {
        let profileA = UUID()
        let profileB = UUID()
        ProviderKeychain.resetForTests()
        ProviderKeychain.saveLegacyGeminiKeyForTests("shared-legacy")
        XCTAssertEqual(ProviderKeychain.load(.gemini, profileID: profileA), "shared-legacy")
        XCTAssertEqual(ProviderKeychain.load(.gemini, profileID: profileB), "shared-legacy")
        ProviderKeychain.saveLegacyGeminiKeyForTests("shared-legacy")
        XCTAssertEqual(ProviderKeychain.loadUnscoped(.gemini), "shared-legacy")
    }

    func testUnchangedDefaultPanelDoesNotNeedANewLayoutWrite() {
        let profile = PilotProfile.makeDefault(from: defaults)
        profiles.replaceForTests(profiles: [profile], active: profile.id)
        let before = profiles.activeProfile!.layout(for: .iPad).updatedAt
        let stored = profiles.activeProfile!.layout(for: .iPad).defaultPanelOnOpen
        XCTAssertEqual(stored, Screen.pfd.rawValue)
        XCTAssertEqual(profiles.activeProfile!.layout(for: .iPad).updatedAt, before)
    }
}
