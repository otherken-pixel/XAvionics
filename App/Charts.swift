import PDFKit
import SwiftUI

/// One FAA terminal chart.
struct Chart: Identifiable, Equatable {
    var code: String      // IAP, DP, STAR, APD, MIN
    var name: String
    var file: String
    var id: String { file + name }
}

/// US terminal charts from the FAA's free d-TPP, kept on the iPad once downloaded.
enum ChartLibrary {
    /// The 28-day cycle in effect, and the one before it.
    static func cycles(at now: Date = Date()) -> [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        // Cycle 2601 took effect at 0901Z on 22 January 2026.
        let epoch = calendar.date(from: DateComponents(year: 2026, month: 1, day: 22, hour: 9, minute: 1))!
        let period: TimeInterval = 28 * 86400
        let current = (now.timeIntervalSince(epoch) / period).rounded(.down)
        return [current, current - 1].map { step in
            let date = epoch.addingTimeInterval(step * period)
            let year = calendar.component(.year, from: date) % 100
            let day = calendar.ordinality(of: .day, in: .year, for: date) ?? 1
            return String(format: "%02d%02d", year, (day - 1) / 28 + 1)
        }
    }

    private static var folder: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("charts", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The file from the iPad if it is there, otherwise from the FAA.
    private static func fetch(_ path: String) async throws -> URL {
        let local = folder.appendingPathComponent(path.replacingOccurrences(of: "/", with: "-"))
        if FileManager.default.fileExists(atPath: local.path) { return local }
        guard let remote = URL(string: "https://aeronav.faa.gov/d-tpp/" + path) else { throw URLError(.badURL) }
        let (temporary, response) = try await URLSession.shared.download(from: remote)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.fileDoesNotExist) }
        try? FileManager.default.removeItem(at: local)
        try FileManager.default.moveItem(at: temporary, to: local)
        return local
    }

    static func charts(_ airport: String) async throws -> (cycle: String, charts: [Chart]) {
        var failure: Error = URLError(.unknown)
        for cycle in cycles() {
            do {
                let index = try await fetch("\(cycle)/xml_data/d-tpp_Metafile.xml")
                let found = await Task.detached { MetafileReader.read(index, airport: airport) }.value
                return (cycle, found)
            } catch {
                failure = error
            }
        }
        throw failure
    }

    static func pdf(_ chart: Chart, cycle: String) async throws -> URL {
        try await fetch("\(cycle)/\(chart.file.lowercased())")
    }
}

/// Picks one airport's records out of the FAA's index of every chart.
private final class MetafileReader: NSObject, XMLParserDelegate {
    private let airport: String
    private var inside = false
    private var fields: [String: String] = [:]
    private var element = ""
    private var charts: [Chart] = []

    private init(airport: String) { self.airport = airport }

    static func read(_ url: URL, airport: String) -> [Chart] {
        guard let parser = XMLParser(contentsOf: url) else { return [] }
        let reader = MetafileReader(airport: airport)
        parser.delegate = reader
        parser.parse()
        return reader.charts
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        element = name
        if name == "airport_name" {
            inside = attributes["icao_ident"] == airport || attributes["apt_ident"] == airport
        } else if name == "record" {
            fields = [:]
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inside { fields[element, default: ""] += string }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?,
                qualifiedName: String?) {
        element = ""
        if name == "airport_name" && inside {
            parser.abortParsing()
        } else if name == "record" && inside {
            func value(_ key: String) -> String {
                (fields[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            // "D" marks a chart deleted in this cycle.
            if value("useraction") != "D", !value("pdf_name").isEmpty {
                charts.append(Chart(code: value("chart_code"), name: value("chart_name"), file: value("pdf_name")))
            }
        }
    }
}

/// Airport, chart list and the chart itself.
struct ChartsView: View {
    let airports: [String]

    @State private var airport = ""
    @State private var typed = ""
    @State private var charts: [Chart] = []
    @State private var cycle = ""
    @State private var chosen: Chart?
    @State private var document: PDFDocument?
    @State private var status = ""

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                if chosen != nil {
                    Button("‹ List") {
                        chosen = nil
                        document = nil
                    }
                    Text("\(airport)  \(chosen?.name ?? "")").lineLimit(1).minimumScaleFactor(0.6)
                    Spacer()
                } else {
                    ForEach(airports, id: \.self) { ident in
                        Button(ident) { airport = ident }
                            .foregroundStyle(airport == ident ? .cyan : .white)
                    }
                    Spacer()
                    TextField("Ident", text: $typed)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .frame(width: 90)
                        .onSubmit { airport = typed.uppercased() }
                }
            }
            .font(.headline)
            .buttonStyle(.bordered)

            if !status.isEmpty {
                Text(status).foregroundStyle(.yellow).multilineTextAlignment(.center)
            }
            if let document {
                ChartPage(document: document)
            } else {
                ScrollView {
                    VStack(spacing: 5) {
                        ForEach(charts) { chart in
                            Button { open(chart) } label: {
                                HStack {
                                    Text(chart.code).font(.caption.bold()).frame(width: 44)
                                    Text(chart.name)
                                    Spacer()
                                }
                                .padding(8)
                                .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .foregroundStyle(.white)
        .onAppear { if airport.isEmpty { airport = airports.last ?? "" } }
        .task(id: airport) { await load() }
    }

    private func load() async {
        charts = []
        chosen = nil
        document = nil
        guard !airport.isEmpty else {
            status = "Choose an airport"
            return
        }
        status = "Getting the FAA chart index…"
        do {
            let found = try await ChartLibrary.charts(airport)
            cycle = found.cycle
            charts = found.charts
            status = found.charts.isEmpty ? "No FAA charts for \(airport)" : ""
        } catch {
            if !Task.isCancelled { status = "Could not get charts. Check the internet connection." }
        }
    }

    private func open(_ chart: Chart) {
        chosen = chart
        status = "Downloading…"
        Task {
            do {
                let file = try await ChartLibrary.pdf(chart, cycle: cycle)
                guard chosen == chart else { return }
                document = PDFDocument(url: file)
                status = document == nil ? "Could not read the chart" : ""
            } catch {
                status = "Could not download the chart"
            }
        }
    }
}

private struct ChartPage: UIViewRepresentable {
    let document: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.backgroundColor = .black
        view.document = document
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        if view.document !== document { view.document = document }
    }
}
