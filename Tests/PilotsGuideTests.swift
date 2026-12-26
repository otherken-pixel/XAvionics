import XCTest
@testable import XAvionics

final class PilotsGuideTests: XCTestCase {

    func testManifestChaptersExistInBundleAndParseCleanly() throws {
        let store = ManualStore.shared
        store.reload()
        XCTAssertNil(store.loadError, store.loadError ?? "")
        XCTAssertFalse(store.manifest.chapters.isEmpty)
        XCTAssertEqual(store.chapters.count, store.manifest.chapters.count)

        for index in store.manifest.chapters {
            let url = ManualResource.url(fileName: index.file)
            XCTAssertNotNil(url, "\(index.file) must be bundled")
            let chapter = try XCTUnwrap(store.chapter(id: index.id), "Chapter \(index.id) missing")
            XCTAssertFalse(chapter.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(index.id) is empty")
            XCTAssertFalse(chapter.blocks.isEmpty, "\(index.id) produced no parsed blocks")
            XCTAssertTrue(chapter.blocks.contains { block in
                if case .heading = block { return true }
                return false
            }, "\(index.id) should contain headings")
        }

        XCTAssertNotNil(store.kneeboardPDFURL(), "Kneeboard PDF must be bundled")
        XCTAssertNotNil(ManualResource.url(fileName: "index.html"), "Static web guide should be bundled")
    }

    func testEveryRegisteredPanelManualChapterResolves() {
        let store = ManualStore.shared
        store.reload()
        XCTAssertFalse(PanelRegistry.modules.isEmpty)
        for module in PanelRegistry.modules {
            XCTAssertFalse(module.manualChapterID.isEmpty, "\(module.id) needs a manualChapterID")
            XCTAssertTrue(
                store.containsChapter(module.manualChapterID),
                "\(module.id) manualChapterID \(module.manualChapterID) is not in manifest.json"
            )
        }
    }

    func testOfflineSearchFindsKeyTerms() {
        let store = ManualStore.shared
        store.reload()

        let becn = store.chaptersMatching("BECN")
        XCTAssertTrue(becn.contains { $0.id == "01-quick-start" }, "BECN should hit Quick Start")

        let squawk = store.chaptersMatching("squawk")
        XCTAssertTrue(squawk.contains { $0.id == "02-garmin-panel-reference" || $0.id == "06-cheat-sheets-and-playbooks" })

        let gfc = store.chaptersMatching("GFC 500")
        XCTAssertTrue(gfc.contains { $0.id == "02-garmin-panel-reference" })

        let eleven = store.chaptersMatching("ElevenLabs")
        XCTAssertTrue(eleven.contains { $0.id == "03-ai-atc-and-coaching" })
    }

    func testSearchHitIDsAreUniqueForHeadingQueries() {
        let store = ManualStore.shared
        store.reload()
        for query in ["Bench Mode", "GI 275 standby"] {
            let hits = store.search(query)
            let ids = hits.map(\.id)
            XCTAssertEqual(ids.count, Set(ids).count, "Search hits for \(query) must have unique IDs")
            XCTAssertFalse(hits.isEmpty, "\(query) should return hits")
        }
    }

    func testRepeatedTroubleshootingBulletsKeepTheirOwnSection() {
        let store = ManualStore.shared
        store.reload()
        let hits = store.search("Yes → continue.")
        let sections = Set(hits.compactMap(\.sectionID))
        XCTAssertTrue(sections.contains("x-plane-udp-becn-not-found"))
        XCTAssertTrue(
            sections.contains("ai-atc-api-key-errors"),
            "Later identical bullets must stay in their own troubleshooting section"
        )
    }

    func testTroubleshootingPathReplacesTheOppositeBranch() throws {
        let root = try XCTUnwrap(TroubleshootingTree.nodes["becn-running"])
        var path = TroubleshootingPath()
        path.choose(from: root, yes: true)
        XCTAssertTrue(path.contains("becn-discovered"))
        XCTAssertFalse(path.contains("becn-enable"))

        path.choose(from: root, yes: false)
        XCTAssertTrue(path.contains("becn-enable"))
        XCTAssertFalse(path.contains("becn-discovered"))
        XCTAssertFalse(path.contains("becn-live"))
        XCTAssertFalse(path.contains("becn-manual"))
    }

    func testContextHelpMapsCockpitScreens() {
        XCTAssertEqual(PilotsGuideContext.deepLink(for: .pfd).chapterID, "02-garmin-panel-reference")
        XCTAssertEqual(PilotsGuideContext.deepLink(for: .gtn).sectionID, "gtn-650xi")
        XCTAssertEqual(PilotsGuideContext.deepLink(for: .controls).sectionID, "gfc-500-gmc-507")
        XCTAssertEqual(PilotsGuideContext.deepLink(for: .atcCoach).chapterID, "03-ai-atc-and-coaching")
        XCTAssertEqual(PilotsGuideContext.deepLink(for: .duoStack).chapterID, "04-panel-sync-and-duo")
        XCTAssertEqual(
            PilotsGuideContext.deepLink(for: .pfd, coverTab: .gi275, postureIsCover: true).sectionID,
            "gi-275-standby"
        )
    }
}
