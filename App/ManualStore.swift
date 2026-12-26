import Foundation

/// Deep-link into a Pilot's Guide chapter and optional section.
struct ManualDeepLink: Equatable, Hashable, Sendable {
    var chapterID: String
    var sectionID: String?

    static let quickStart = ManualDeepLink(chapterID: "01-quick-start", sectionID: nil)
    static let troubleshooting = ManualDeepLink(chapterID: "05-troubleshooting", sectionID: nil)
}

struct ManualSection: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String
    var title: String
    var keywords: [String]
}

struct ManualChapterIndex: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String
    var file: String
    var title: String
    var order: Int
    var keywords: [String]
    var sections: [ManualSection]
}

struct ManualManifest: Codable, Equatable, Sendable {
    var version: Int
    var title: String
    var chapters: [ManualChapterIndex]
}

struct ManualChapter: Equatable, Identifiable, Sendable {
    var index: ManualChapterIndex
    var markdown: String
    var blocks: [ManualBlock]

    var id: String { index.id }
    var title: String { index.title }
}

enum ManualBlock: Equatable, Sendable {
    case heading(level: Int, text: String, id: String)
    case paragraph(String)
    case bullet(String)
    case numbered(String)
    case quote(String)
    case table(headers: [String], rows: [[String]])
    case rule
}

struct ManualSearchHit: Equatable, Identifiable, Sendable {
    var id: String { "\(chapterID)|\(sectionID ?? "")|\(matchedIn)|\(snippet)" }
    var chapterID: String
    var chapterTitle: String
    var sectionID: String?
    var sectionTitle: String?
    var snippet: String
    var matchedIn: String
}

enum ManualMarkdown {
    static func slug(_ text: String) -> String {
        let lowered = text.lowercased()
        let mapped = lowered.map { ch -> Character in
            ch.isLetter || ch.isNumber ? ch : "-"
        }
        let collapsed = String(mapped)
            .replacingOccurrences(of: "-+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return collapsed
    }

    static func parse(_ markdown: String) -> [ManualBlock] {
        let lines = markdown.components(separatedBy: .newlines)
        var blocks: [ManualBlock] = []
        var i = 0
        while i < lines.count {
            let stripped = lines[i].trimmingCharacters(in: .whitespaces)
            if stripped.isEmpty {
                i += 1
                continue
            }
            if stripped == "---" {
                blocks.append(.rule)
                i += 1
                continue
            }
            if stripped.hasPrefix("#") {
                let level = stripped.prefix(while: { $0 == "#" }).count
                let title = stripped.dropFirst(level).trimmingCharacters(in: .whitespaces)
                blocks.append(.heading(level: level, text: title, id: slug(title)))
                i += 1
                continue
            }
            if stripped.hasPrefix("> ") {
                blocks.append(.quote(String(stripped.dropFirst(2))))
                i += 1
                continue
            }
            if stripped.hasPrefix("|"), stripped.hasSuffix("|") {
                var rows: [[String]] = []
                while i < lines.count {
                    let row = lines[i].trimmingCharacters(in: .whitespaces)
                    guard row.hasPrefix("|"), row.hasSuffix("|") else { break }
                    let cells = row.dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                    let isDivider = cells.allSatisfy { cell in
                        cell.replacingOccurrences(of: ":", with: "")
                            .replacingOccurrences(of: "-", with: "")
                            .trimmingCharacters(in: .whitespaces)
                            .isEmpty && cell.contains("-")
                    }
                    if !isDivider { rows.append(cells) }
                    i += 1
                }
                if let headers = rows.first {
                    blocks.append(.table(headers: headers, rows: Array(rows.dropFirst())))
                }
                continue
            }
            if stripped.hasPrefix("- ") || stripped.hasPrefix("* ") {
                blocks.append(.bullet(String(stripped.dropFirst(2))))
                i += 1
                continue
            }
            if let match = stripped.range(of: #"^\d+\.\s+"#, options: .regularExpression) {
                blocks.append(.numbered(String(stripped[match.upperBound...])))
                i += 1
                continue
            }
            blocks.append(.paragraph(stripped))
            i += 1
        }
        return blocks
    }

    static func plainText(_ markdown: String) -> String {
        markdown
            .replacingOccurrences(of: #"[#>*`|]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum ManualResource {
    static func url(fileName: String, bundle: Bundle = .main) -> URL? {
        let ns = fileName as NSString
        let name = ns.deletingPathExtension
        let ext = ns.pathExtension
        let subdirs: [String?] = [nil, "manual", "docs/manual", "Manual", "web"]
        for sub in subdirs {
            if let url = bundle.url(forResource: name, withExtension: ext.isEmpty ? nil : ext, subdirectory: sub) {
                return url
            }
        }
        if let root = bundle.resourceURL,
           let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) {
            while let item = enumerator.nextObject() as? URL {
                if item.lastPathComponent == fileName { return item }
            }
        }
        return nil
    }
}

/// Loads the bundled Pilot's Guide and runs offline full-text search.
final class ManualStore: @unchecked Sendable {
    static let shared = ManualStore()

    let bundle: Bundle
    private(set) var manifest: ManualManifest
    private(set) var chapters: [ManualChapter]
    private(set) var loadError: String?

    init(bundle: Bundle = .main) {
        self.bundle = bundle
        self.manifest = ManualManifest(version: 0, title: "Pilot's Guide", chapters: [])
        self.chapters = []
        reload()
    }

    func reload() {
        loadError = nil
        guard let manifestURL = ManualResource.url(fileName: "manifest.json", bundle: bundle) else {
            loadError = "manifest.json is missing from the app bundle."
            return
        }
        do {
            let data = try Data(contentsOf: manifestURL)
            manifest = try JSONDecoder().decode(ManualManifest.self, from: data)
        } catch {
            loadError = "manifest.json could not be parsed: \(error.localizedDescription)"
            return
        }

        var loaded: [ManualChapter] = []
        for index in manifest.chapters.sorted(by: { $0.order < $1.order }) {
            guard let url = ManualResource.url(fileName: index.file, bundle: bundle) else {
                loadError = "\(index.file) is missing from the app bundle."
                continue
            }
            do {
                let markdown = try String(contentsOf: url, encoding: .utf8)
                loaded.append(ManualChapter(index: index, markdown: markdown, blocks: ManualMarkdown.parse(markdown)))
            } catch {
                loadError = "\(index.file) could not be read: \(error.localizedDescription)"
            }
        }
        chapters = loaded
    }

    var chapterIDs: Set<String> { Set(manifest.chapters.map(\.id)) }

    func chapter(id: String) -> ManualChapter? {
        chapters.first { $0.id == id }
    }

    func containsChapter(_ id: String) -> Bool {
        chapterIDs.contains(id) && chapter(id: id) != nil
    }

    func kneeboardPDFURL() -> URL? {
        ManualResource.url(fileName: "XAVIONICS-Kneeboard-QuickRef.pdf", bundle: bundle)
    }

    func search(_ rawQuery: String) -> [ManualSearchHit] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let needle = query.lowercased()
        var hits: [ManualSearchHit] = []

        for chapter in chapters {
            if chapter.title.lowercased().contains(needle) {
                hits.append(hit(chapter: chapter, section: nil, snippet: chapter.title, matchedIn: "title"))
            }
            for keyword in chapter.index.keywords where keyword.lowercased().contains(needle) {
                hits.append(hit(chapter: chapter, section: nil, snippet: keyword, matchedIn: "keyword"))
            }
            for section in chapter.index.sections {
                if section.title.lowercased().contains(needle) {
                    hits.append(hit(chapter: chapter, section: section, snippet: section.title, matchedIn: "heading"))
                }
                for keyword in section.keywords where keyword.lowercased().contains(needle) {
                    hits.append(hit(chapter: chapter, section: section, snippet: keyword, matchedIn: "keyword"))
                }
            }
            for (index, block) in chapter.blocks.enumerated() {
                let text = blockSearchText(block)
                guard text.lowercased().contains(needle) else { continue }
                let section = enclosingSection(at: index, in: chapter)
                hits.append(hit(chapter: chapter, section: section, snippet: snippet(text, needle: needle), matchedIn: "body"))
            }
        }

        var seen = Set<String>()
        return hits.filter { seen.insert($0.id).inserted }
    }

    func chaptersMatching(_ query: String) -> [ManualChapter] {
        let ids = Set(search(query).map(\.chapterID))
        return chapters.filter { ids.contains($0.id) }
    }

    private func hit(chapter: ManualChapter, section: ManualSection?, snippet: String, matchedIn: String) -> ManualSearchHit {
        ManualSearchHit(
            chapterID: chapter.id,
            chapterTitle: chapter.title,
            sectionID: section?.id,
            sectionTitle: section?.title,
            snippet: snippet,
            matchedIn: matchedIn
        )
    }

    private func blockSearchText(_ block: ManualBlock) -> String {
        switch block {
        case .heading(_, let text, _): return text
        case .paragraph(let text), .bullet(let text), .numbered(let text), .quote(let text): return text
        case .table(let headers, let rows): return (headers + rows.flatMap { $0 }).joined(separator: " ")
        case .rule: return ""
        }
    }

    private func enclosingSection(at index: Int, in chapter: ManualChapter) -> ManualSection? {
        var current: ManualSection?
        guard chapter.blocks.indices.contains(index) else { return nil }
        for item in chapter.blocks[0...index] {
            if case .heading(let level, _, let id) = item, level >= 2 {
                current = chapter.index.sections.first { $0.id == id }
                    ?? ManualSection(id: id, title: headingTitle(item), keywords: [])
            }
        }
        return current
    }

    private func headingTitle(_ block: ManualBlock) -> String {
        if case .heading(_, let text, _) = block { return text }
        return ""
    }

    private func snippet(_ text: String, needle: String) -> String {
        let plain = ManualMarkdown.plainText(text)
        guard let range = plain.lowercased().range(of: needle) else {
            return String(plain.prefix(140))
        }
        let start = plain.index(range.lowerBound, offsetBy: -40, limitedBy: plain.startIndex) ?? plain.startIndex
        let end = plain.index(range.upperBound, offsetBy: 80, limitedBy: plain.endIndex) ?? plain.endIndex
        var snippet = String(plain[start..<end])
        if start != plain.startIndex { snippet = "…" + snippet }
        if end != plain.endIndex { snippet += "…" }
        return snippet
    }
}

enum PilotsGuideContext {
    static func deepLink(for screen: Screen, coverTab: CoverTab? = nil, postureIsCover: Bool = false) -> ManualDeepLink {
        if postureIsCover, let coverTab {
            switch coverTab {
            case .gi275: return ManualDeepLink(chapterID: "02-garmin-panel-reference", sectionID: "gi-275-standby")
            case .gfc: return ManualDeepLink(chapterID: "02-garmin-panel-reference", sectionID: "gfc-500-gmc-507")
            case .fpl: return ManualDeepLink(chapterID: "02-garmin-panel-reference", sectionID: "gtn-650xi")
            case .pfd: return ManualDeepLink(chapterID: "02-garmin-panel-reference", sectionID: "g500-txi-pfd")
            case .mfd: return ManualDeepLink(chapterID: "02-garmin-panel-reference", sectionID: "g500-txi-mfd")
            }
        }
        switch screen {
        case .pfd, .pfdMfd, .pfdGtn, .quad, .panel:
            return ManualDeepLink(chapterID: "02-garmin-panel-reference", sectionID: "g500-txi-pfd")
        case .mfd:
            return ManualDeepLink(chapterID: "02-garmin-panel-reference", sectionID: "g500-txi-mfd")
        case .gi275:
            return ManualDeepLink(chapterID: "02-garmin-panel-reference", sectionID: "gi-275-standby")
        case .gtn, .dual:
            return ManualDeepLink(chapterID: "02-garmin-panel-reference", sectionID: "gtn-650xi")
        case .controls:
            return ManualDeepLink(chapterID: "02-garmin-panel-reference", sectionID: "gfc-500-gmc-507")
        case .atcCoach:
            return ManualDeepLink(chapterID: "03-ai-atc-and-coaching", sectionID: "free-flight")
        case .duoStack, .duoSplit:
            return ManualDeepLink(chapterID: "04-panel-sync-and-duo", sectionID: "cover-screen-and-standby-layouts")
        }
    }

    static func launchRequest(arguments: [String] = ProcessInfo.processInfo.arguments) -> (open: Bool, search: String?, link: ManualDeepLink?) {
        let open = arguments.contains("-ShowPilotsGuide")
        var search: String?
        var link: ManualDeepLink?
        if let idx = arguments.firstIndex(of: "-PilotsGuideSearch"), arguments.indices.contains(idx + 1) {
            search = arguments[idx + 1]
        }
        if let idx = arguments.firstIndex(of: "-PilotsGuideChapter"), arguments.indices.contains(idx + 1) {
            let chapter = arguments[idx + 1]
            var section: String?
            if let sidx = arguments.firstIndex(of: "-PilotsGuideSection"), arguments.indices.contains(sidx + 1) {
                section = arguments[sidx + 1]
            }
            link = ManualDeepLink(chapterID: chapter, sectionID: section)
        }
        return (open || search != nil || link != nil, search, link)
    }
}

struct TroubleshootingNode: Identifiable, Equatable {
    var id: String
    var prompt: String
    var yes: String?
    var no: String?
    var resolution: String?
    var deepLink: ManualDeepLink?
}

/// One active route through the troubleshooting decision tree.
struct TroubleshootingPath: Equatable {
    private(set) var ids: [String] = []

    func contains(_ id: String) -> Bool { ids.contains(id) }

    mutating func choose(from node: TroubleshootingNode, yes: Bool) {
        let chosen = yes ? node.yes : node.no
        let abandoned = yes ? node.no : node.yes
        if let abandoned {
            let drop = Self.subtreeIDs(startingAt: abandoned)
            ids.removeAll { drop.contains($0) }
        }
        if let chosen, !ids.contains(chosen) {
            ids.append(chosen)
        }
    }

    static func subtreeIDs(startingAt id: String) -> Set<String> {
        var collected: Set<String> = [id]
        guard let node = TroubleshootingTree.nodes[id] else { return collected }
        if let yes = node.yes { collected.formUnion(subtreeIDs(startingAt: yes)) }
        if let no = node.no { collected.formUnion(subtreeIDs(startingAt: no)) }
        return collected
    }
}

enum TroubleshootingTree {
    static let roots: [TroubleshootingNode] = [
        TroubleshootingNode(
            id: "becn",
            prompt: "X-Plane UDP / BECN not found?",
            yes: "becn-running",
            resolution: nil,
            deepLink: ManualDeepLink(chapterID: "05-troubleshooting", sectionID: "x-plane-udp-becn-not-found")
        ),
        TroubleshootingNode(
            id: "local-network",
            prompt: "Local Network permission denied?",
            yes: "local-settings",
            deepLink: ManualDeepLink(chapterID: "05-troubleshooting", sectionID: "local-network-permission-denied")
        ),
        TroubleshootingNode(
            id: "audio",
            prompt: "No audio, mic, or VHF radio filter?",
            yes: "audio-mode",
            deepLink: ManualDeepLink(chapterID: "05-troubleshooting", sectionID: "no-audio-mic-or-vhf-radio-filter")
        ),
        TroubleshootingNode(
            id: "keys",
            prompt: "AI ATC API key errors?",
            yes: "keys-saved",
            deepLink: ManualDeepLink(chapterID: "05-troubleshooting", sectionID: "ai-atc-api-key-errors")
        ),
        TroubleshootingNode(
            id: "store",
            prompt: "Need to restore StoreKit purchases?",
            yes: "store-restore",
            deepLink: ManualDeepLink(chapterID: "05-troubleshooting", sectionID: "storekit-restore-purchases")
        ),
    ]

    static let nodes: [String: TroubleshootingNode] = {
        var map: [String: TroubleshootingNode] = [:]
        for node in roots { map[node.id] = node }
        let extras: [TroubleshootingNode] = [
            TroubleshootingNode(id: "becn-running", prompt: "Is X-Plane 12 running with Network UDP 49000 and incoming connections enabled?", yes: "becn-discovered", no: "becn-enable", deepLink: ManualDeepLink(chapterID: "01-quick-start", sectionID: "x-plane-12-udp-and-becn-discovery")),
            TroubleshootingNode(id: "becn-enable", prompt: "Enable UDP 49000 in X-Plane, then retry.", resolution: "Enable UDP 49000 in X-Plane, then retry."),
            TroubleshootingNode(id: "becn-discovered", prompt: "Did BECN discovery offer a host?", yes: "becn-live", no: "becn-manual", deepLink: ManualDeepLink(chapterID: "05-troubleshooting", sectionID: "x-plane-udp-becn-not-found")),
            TroubleshootingNode(id: "becn-live", prompt: "Tap Use discovered X-Plane and confirm LIVE.", resolution: "Tap Use discovered X-Plane and confirm LIVE."),
            TroubleshootingNode(id: "becn-manual", prompt: "Enter the X-Plane IP manually (127.0.0.1 on the same Mac). Check firewall, subnet, and Local Network.", resolution: "Enter the X-Plane IP manually. Check firewall, subnet, and Local Network.", deepLink: ManualDeepLink(chapterID: "01-quick-start", sectionID: "manual-ip")),
            TroubleshootingNode(id: "local-settings", prompt: "Turn on Local Network for XAVIONICS, relaunch, then retry BECN or PanelSync.", resolution: "Turn on Local Network for XAVIONICS, relaunch, then retry.", deepLink: ManualDeepLink(chapterID: "05-troubleshooting", sectionID: "local-network-permission-denied")),
            TroubleshootingNode(id: "audio-mode", prompt: "Are you in Bench Mode or AI IFR, with Microphone allowed?", yes: "audio-filter", no: "audio-enable", deepLink: ManualDeepLink(chapterID: "05-troubleshooting", sectionID: "no-audio-mic-or-vhf-radio-filter")),
            TroubleshootingNode(id: "audio-enable", prompt: "Start Bench Mode or AI IFR and allow Microphone / Speech Recognition if you opted into voice.", resolution: "Start Bench Mode or AI IFR and allow Microphone."),
            TroubleshootingNode(id: "audio-filter", prompt: "Toggle VHF AM Radio Headset Filter. Confirm PTT tap-to-talk / tap-to-send, or hold Spacebar on Mac.", resolution: "Toggle the VHF filter and confirm PTT.", deepLink: ManualDeepLink(chapterID: "03-ai-atc-and-coaching", sectionID: "controller-voice-tts")),
            TroubleshootingNode(id: "keys-saved", prompt: "Is a key saved for the selected provider, with 5.1.2(i) consent granted?", yes: "keys-test", no: "keys-save", deepLink: ManualDeepLink(chapterID: "03-ai-atc-and-coaching", sectionID: "app-store-guideline-5-1-2-i")),
            TroubleshootingNode(id: "keys-save", prompt: "Paste the key, tap Save, and allow the consent prompt. AI ATC stays optional.", resolution: "Paste the key, tap Save, and allow consent."),
            TroubleshootingNode(id: "keys-test", prompt: "Tap Test Key. 401/403 means replace the key. Realtime Voice failures fall back to Hybrid PTT.", resolution: "Tap Test Key and read the status line.", deepLink: ManualDeepLink(chapterID: "05-troubleshooting", sectionID: "ai-atc-api-key-errors")),
            TroubleshootingNode(id: "store-restore", prompt: "Sign in with the purchasing Apple ID and tap Restore Purchases. The free SR22 suite needs no purchase.", resolution: "Tap Restore Purchases and wait for StoreKit to sync.", deepLink: ManualDeepLink(chapterID: "05-troubleshooting", sectionID: "storekit-restore-purchases")),
        ]
        for node in extras { map[node.id] = node }
        return map
    }()
}
