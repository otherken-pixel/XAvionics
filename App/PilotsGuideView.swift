import SwiftUI
import UIKit

/// Offline Pilot's Guide reader: split view on iPad/Mac, stack on iPhone/Duo.
struct PilotsGuideView: View {
    var initialLink: ManualDeepLink? = nil
    var initialSearch: String = ""
    var store: ManualStore = .shared

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var query = ""
    @State private var selectedChapterID: String?
    @State private var selectedSectionID: String?
    @State private var compactPath: [String] = []
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @State private var sharePDF = false

    private var useSplit: Bool {
        if isPhoneIdiom { return false }
        return horizontalSizeClass != .compact
    }

    private var isPhoneIdiom: Bool {
        UIDevice.current.userInterfaceIdiom == .phone
    }

    var body: some View {
        Group {
            if useSplit {
                NavigationSplitView(columnVisibility: $columnVisibility) {
                    sidebar
                } detail: {
                    detail
                }
            } else {
                NavigationStack(path: $compactPath) {
                    sidebar
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(cyan)
        .onAppear(perform: applyInitialState)
        .sheet(isPresented: $sharePDF) {
            if let url = store.kneeboardPDFURL() {
                KneeboardShareSheet(url: url)
            } else {
                Text("Kneeboard PDF is missing from this build.")
                    .padding()
            }
        }
    }

    private var sidebar: some View {
        List(selection: $selectedChapterID) {
            if let error = store.loadError {
                Text(error).foregroundStyle(.orange).font(.caption)
            }
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ForEach(store.chapters) { chapter in
                    NavigationLink(value: chapter.id) {
                        chapterRow(chapter)
                    }
                    .listRowBackground(Color(white: 0.10))
                }
            } else {
                let hits = store.search(query)
                if hits.isEmpty {
                    Text("No matches for “\(query)”")
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color(white: 0.10))
                } else {
                    ForEach(hits) { hit in
                        Button {
                            openChapter(hit.chapterID, sectionID: hit.sectionID)
                        } label: {
                            searchRow(hit)
                        }
                        .listRowBackground(Color(white: 0.10))
                    }
                }
            }
        }
        .navigationTitle("Pilot's Guide")
        .searchable(text: $query, prompt: "Search BECN, squawk, GFC 500…")
        .scrollContentBackground(.hidden)
        .background(Color.black)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") { dismiss() }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    sharePDF = true
                } label: {
                    Label("Kneeboard PDF", systemImage: "square.and.arrow.up")
                }
                .accessibilityLabel("Share or print kneeboard PDF")
            }
        }
        .navigationDestination(for: String.self) { chapterID in
            chapterDetail(chapterID)
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let selectedChapterID {
            chapterDetail(selectedChapterID)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "book.closed.fill")
                    .font(.largeTitle)
                    .foregroundStyle(cyan)
                Text("XAVIONICS Pilot's Guide")
                    .font(.title2.bold())
                Text("Search or pick a chapter. Works offline.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
        }
    }

    private func chapterDetail(_ chapterID: String) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if chapterID == "02-garmin-panel-reference" {
                        controlMaps
                    }
                    if chapterID == "05-troubleshooting" {
                        TroubleshootingTreeView { link in
                            openChapter(link.chapterID, sectionID: link.sectionID)
                        }
                    }
                    if let chapter = store.chapter(id: chapterID) {
                        ForEach(Array(chapter.blocks.enumerated()), id: \.offset) { _, block in
                            blockView(block)
                        }
                    } else {
                        Text("Chapter \(chapterID) is missing.")
                            .foregroundStyle(.orange)
                    }
                }
                .padding(20)
            }
            .background(Color.black)
            .navigationTitle(store.chapter(id: chapterID)?.title ?? "Pilot's Guide")
            .onAppear { scrollToSection(proxy) }
            .onChange(of: selectedSectionID) { _, _ in scrollToSection(proxy) }
        }
    }

    private func chapterRow(_ chapter: ManualChapter) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(chapter.title)
                .font(.headline)
                .foregroundStyle(.white)
            Text(chapter.index.keywords.prefix(4).joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 4)
    }

    private func searchRow(_ hit: ManualSearchHit) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(hit.chapterTitle)
                .font(.subheadline.bold())
                .foregroundStyle(cyan)
            if let section = hit.sectionTitle {
                Text(section).font(.caption).foregroundStyle(.white)
            }
            highlighted(hit.snippet, query: query)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(hit.matchedIn.uppercased())
                .font(.caption2.bold())
                .foregroundStyle(.gray)
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private func blockView(_ block: ManualBlock) -> some View {
        switch block {
        case .heading(let level, let text, let id):
            highlighted(text, query: query)
                .font(level == 1 ? .title.bold() : (level == 2 ? .title3.bold() : .headline))
                .foregroundStyle(level == 1 ? .white : cyan)
                .id(id)
                .padding(.top, level == 1 ? 0 : 8)
        case .paragraph(let text):
            highlighted(text, query: query)
                .foregroundStyle(.white)
        case .bullet(let text):
            HStack(alignment: .top, spacing: 8) {
                Text("•").foregroundStyle(cyan)
                highlighted(text, query: query).foregroundStyle(.white)
            }
        case .numbered(let text):
            HStack(alignment: .top, spacing: 8) {
                Text("›").foregroundStyle(cyan)
                highlighted(text, query: query).foregroundStyle(.white)
            }
        case .quote(let text):
            highlighted(text, query: query)
                .italic()
                .foregroundStyle(.secondary)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(white: 0.10), in: RoundedRectangle(cornerRadius: 8))
        case .table(let headers, let rows):
            VStack(alignment: .leading, spacing: 0) {
                tableRow(headers, header: true)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    tableRow(row, header: false)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(white: 0.22), lineWidth: 1))
        case .rule:
            Divider().overlay(Color(white: 0.25))
        }
    }

    private func tableRow(_ cells: [String], header: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                highlighted(cell, query: query)
                    .font(header ? .caption.bold() : .caption)
                    .foregroundStyle(header ? cyan : .white)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(8)
        .background(header ? Color(white: 0.12) : Color(white: 0.07))
    }

    private var controlMaps: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Interactive control maps")
                .font(.headline)
                .foregroundStyle(.white)
            calloutCard(
                title: "GFC 500 / GMC 507",
                section: "gfc-500-gmc-507",
                items: ["AP", "FD", "HDG", "NAV", "APR", "LVL", "ALT", "VS", "IAS", "VNAV", "YD", "AP DISC", "ESP"]
            )
            calloutCard(
                title: "GTN 650Xi",
                section: "gtn-650xi",
                items: ["HOME", "D→", "VOL/SQ", "PAGE", "COM", "NAV", "Direct-To", "OBS"]
            )
            calloutCard(
                title: "GTX 345",
                section: "gtx-345-transponder",
                items: ["0–7", "VFR", "IDNT", "CLR", "FUNC", "OFF", "SBY", "ON", "ALT"]
            )
        }
        .padding(12)
        .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    private func calloutCard(title: String, section: String, items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                selectedSectionID = section
            } label: {
                Text(title).font(.subheadline.bold()).foregroundStyle(cyan)
            }
            .buttonStyle(.plain)
            FlexibleCalloutWrap(items: items)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    private func highlighted(_ text: String, query: String) -> Text {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        guard !needle.isEmpty else { return Text(cleaned) }
        var attributed = AttributedString(cleaned)
        var searchStart = attributed.startIndex
        while searchStart < attributed.endIndex,
              let range = attributed[searchStart...].range(of: needle, options: .caseInsensitive) {
            attributed[range].backgroundColor = Color.yellow
            attributed[range].foregroundColor = Color.black
            searchStart = range.upperBound
        }
        return Text(attributed)
    }

    private func applyInitialState() {
        if query.isEmpty { query = initialSearch }
        if let initialLink {
            openChapter(initialLink.chapterID, sectionID: initialLink.sectionID)
        } else if selectedChapterID == nil {
            selectedChapterID = store.chapters.first?.id
        }
    }

    private func openChapter(_ chapterID: String, sectionID: String?) {
        selectedChapterID = chapterID
        selectedSectionID = sectionID
        if !useSplit {
            compactPath = [chapterID]
        }
    }

    private func scrollToSection(_ proxy: ScrollViewProxy) {
        guard let selectedSectionID else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            withAnimation { proxy.scrollTo(selectedSectionID, anchor: .top) }
        }
    }
}

private struct FlexibleCalloutWrap: View {
    let items: [String]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 6)], alignment: .leading, spacing: 6) {
            ForEach(items, id: \.self) { item in
                Text(item)
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color(white: 0.20), in: Capsule())
                    .foregroundStyle(.white)
            }
        }
    }
}

struct TroubleshootingTreeView: View {
    var onOpen: (ManualDeepLink) -> Void
    @State private var expanded: Set<String> = ["becn"]
    @State private var path = TroubleshootingPath()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Decision tree")
                .font(.headline)
                .foregroundStyle(.white)
            ForEach(TroubleshootingTree.roots) { root in
                DisclosureGroup(isExpanded: binding(for: root.id)) {
                    branch(root, isRoot: true)
                } label: {
                    Text(root.prompt).font(.subheadline.bold()).foregroundStyle(cyan)
                }
            }
        }
        .padding(12)
        .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    private func binding(for id: String) -> Binding<Bool> {
        Binding(
            get: { expanded.contains(id) },
            set: { on in
                if on { expanded.insert(id) } else { expanded.remove(id) }
            }
        )
    }

    private func branch(_ node: TroubleshootingNode, isRoot: Bool = false) -> AnyView {
        AnyView(
            VStack(alignment: .leading, spacing: 8) {
                if !isRoot {
                    Text(node.prompt)
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                }
                if let resolution = node.resolution {
                    Text(resolution).font(.caption).foregroundStyle(.white)
                }
                if let link = node.deepLink {
                    Button("Open related section") { onOpen(link) }
                        .font(.caption.bold())
                }
                if let yes = node.yes, let next = TroubleshootingTree.nodes[yes] {
                    Button("Yes") { path.choose(from: node, yes: true) }
                        .buttonStyle(.borderedProminent)
                        .tint(.cyan)
                    if path.contains(yes) {
                        branch(next).padding(.leading, 10)
                    }
                }
                if let no = node.no, let next = TroubleshootingTree.nodes[no] {
                    Button("No") { path.choose(from: node, yes: false) }
                        .buttonStyle(.bordered)
                    if path.contains(no) {
                        branch(next).padding(.leading, 10)
                    }
                }
            }
            .padding(.vertical, 4)
        )
    }
}

private struct KneeboardShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Cockpit `?` help button used on the floating pill and trainer bar.
struct PilotsGuideHelpButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "questionmark.circle.fill")
                .font(.body)
                .padding(6)
        }
        .accessibilityLabel("Pilot's Guide")
    }
}
