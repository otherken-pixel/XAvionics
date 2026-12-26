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
    static func cycles(at now: Date = Date()) -> [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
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

    static func isValidChartFile(_ name: String) -> Bool {
        let lower = name.lowercased()
        guard !lower.isEmpty,
              lower.hasSuffix(".pdf"),
              !lower.contains(".."),
              !lower.contains("/"),
              !lower.contains("\\"),
              !lower.contains("?"),
              !lower.contains("#") else { return false }
        return lower.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x61 && v <= 0x7A)
                || (v >= 0x30 && v <= 0x39)
                || v == 0x2E || v == 0x5F || v == 0x2D
        }
    }

    private static func fetch(_ path: String) async throws -> URL {
        guard !path.contains(".."), !path.contains("\\"), !path.contains("?"), !path.contains("#") else {
            throw URLError(.badURL)
        }
        let local = folder.appendingPathComponent(path.replacingOccurrences(of: "/", with: "-"))
        let basePath = folder.standardizedFileURL.path
        let basePrefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
        guard local.standardizedFileURL.path.hasPrefix(basePrefix) else {
            throw URLError(.badURL)
        }
        if FileManager.default.fileExists(atPath: local.path) { return local }
        guard let remote = URL(string: "https://aeronav.faa.gov/d-tpp/" + path),
              remote.standardized.path.hasPrefix("/d-tpp/") else { throw URLError(.badURL) }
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
        guard isValidChartFile(chart.file) else { throw URLError(.badURL) }
        return try await fetch("\(cycle)/\(chart.file.lowercased())")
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
            let pdfName = value("pdf_name")
            if value("useraction") != "D", ChartLibrary.isValidChartFile(pdfName) {
                charts.append(Chart(code: value("chart_code"), name: value("chart_name"), file: pdfName))
            }
        }
    }
}

/// Georeferencing affine transform extracted from FAA d-TPP GeoPDF `/VP` dictionaries.
/// Maps geographic `(lat, lon)` to PDF page coordinates `(x, y)` inside the chart's planview/diagram `/BBox`.
struct ChartGeoReference {
    let bbox: CGRect
    // x = ax * lon + bx * lat + cx
    // y = ay * lon + by * lat + cy
    let ax: Double, bx: Double, cx: Double
    let ay: Double, by: Double, cy: Double

    /// Builds an affine georeference from GeoPDF tie points (`gpts`: lat/lon pairs, `lpts`: normalized [0..1] in `bbox`).
    init?(bbox: CGRect, gpts: [(lat: Double, lon: Double)], lpts: [(Double, Double)]) {
        let n = min(gpts.count, lpts.count)
        guard n >= 3, bbox.width > 10, bbox.height > 10 else { return nil }

        // Solve 3x3 normal equations for (lon, lat, 1) -> pdfX and pdfY
        var sLL = 0.0, sLA = 0.0, sL1 = 0.0
        var sAA = 0.0, sA1 = 0.0
        var sLX = 0.0, sAX = 0.0, s1X = 0.0
        var sLY = 0.0, sAY = 0.0, s1Y = 0.0

        for i in 0..<n {
            let lon = gpts[i].lon
            let lat = gpts[i].lat
            let px = Double(bbox.minX) + lpts[i].0 * Double(bbox.width)
            let py = Double(bbox.minY) + lpts[i].1 * Double(bbox.height)
            sLL += lon * lon; sLA += lon * lat; sL1 += lon
            sAA += lat * lat; sA1 += lat
            sLX += lon * px;  sAX += lat * px;  s1X += px
            sLY += lon * py;  sAY += lat * py;  s1Y += py
        }
        let s11 = Double(n)
        guard let solX = Self.solve3x3(
            (sLL, sLA, sL1), (sLA, sAA, sA1), (sL1, sA1, s11), (sLX, sAX, s1X)
        ), let solY = Self.solve3x3(
            (sLL, sLA, sL1), (sLA, sAA, sA1), (sL1, sA1, s11), (sLY, sAY, s1Y)
        ) else { return nil }

        self.bbox = bbox
        self.ax = solX.0; self.bx = solX.1; self.cx = solX.2
        self.ay = solY.0; self.by = solY.1; self.cy = solY.2
    }

    /// Extracts the largest georeferenced `/VP` viewport from a `CGPDFPage`.
    init?(page: CGPDFPage) {
        guard let dict = page.dictionary else { return nil }
        var vpArray: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(dict, "VP", &vpArray), let vpArray else { return nil }

        var best: ChartGeoReference?
        var bestArea: CGFloat = 0
        let count = CGPDFArrayGetCount(vpArray)
        for i in 0..<count {
            var vpDict: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(vpArray, i, &vpDict), let vpDict else { continue }
            guard let bbox = Self.rect(in: vpDict, key: "BBox") else { continue }
            var measure: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(vpDict, "Measure", &measure), let measure else { continue }
            var subtype: UnsafePointer<CChar>?
            if CGPDFDictionaryGetName(measure, "Subtype", &subtype), let subtype {
                guard String(cString: subtype) == "GEO" else { continue }
            }
            let gNums = Self.numbers(in: measure, key: "GPTS")
            guard gNums.count >= 6 else { continue }
            var gpts: [(lat: Double, lon: Double)] = []
            for j in stride(from: 0, to: gNums.count - 1, by: 2) {
                gpts.append((lat: gNums[j], lon: gNums[j + 1]))
            }
            let lNums = Self.numbers(in: measure, key: "LPTS")
            var lpts: [(Double, Double)] = []
            if lNums.count >= gpts.count * 2 {
                for j in stride(from: 0, to: lNums.count - 1, by: 2) {
                    lpts.append((lNums[j], lNums[j + 1]))
                }
            } else {
                lpts = [(0, 0), (0, 1), (1, 1), (1, 0)]
            }
            if let ref = ChartGeoReference(bbox: bbox, gpts: gpts, lpts: lpts) {
                let area = bbox.width * bbox.height
                if area > bestArea {
                    bestArea = area
                    best = ref
                }
            }
        }
        guard let best else { return nil }
        self = best
    }

    /// Converts `(lat, lon)` to a PDF page point if it falls within the georeferenced viewport.
    func pdfPoint(lat: Double, lon: Double) -> CGPoint? {
        let x = ax * lon + bx * lat + cx
        let y = ay * lon + by * lat + cy
        guard x.isFinite, y.isFinite else { return nil }
        let pt = CGPoint(x: x, y: y)
        return bbox.contains(pt) ? pt : nil
    }

    /// Returns the on-page heading angle (radians, 0 = up on screen / +Y in PDF space, clockwise positive).
    func pdfRotation(at point: GeoPoint, trueHeading: Double) -> CGFloat {
        let step = 0.002 // ~0.12 NM step along true heading
        let rad = trueHeading * .pi / 180
        let cosLat = max(0.2, cos(point.lat * .pi / 180))
        let dLat = step * cos(rad)
        let dLon = step * sin(rad) / cosLat
        let dx = ax * dLon + bx * dLat
        let dy = ay * dLon + by * dLat
        // In PDF space (+Y is up), atan2(dx, dy) is clockwise angle from page-up.
        return CGFloat(atan2(dx, dy))
    }

    private static func rect(in dict: CGPDFDictionaryRef, key: String) -> CGRect? {
        let nums = numbers(in: dict, key: key)
        guard nums.count == 4 else { return nil }
        let minX = min(nums[0], nums[2]), maxX = max(nums[0], nums[2])
        let minY = min(nums[1], nums[3]), maxY = max(nums[1], nums[3])
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func numbers(in dict: CGPDFDictionaryRef, key: String) -> [Double] {
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(dict, key, &array), let array else { return [] }
        let count = CGPDFArrayGetCount(array)
        var out: [Double] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            var val: CGPDFReal = 0
            if CGPDFArrayGetNumber(array, i, &val) {
                out.append(Double(val))
            }
        }
        return out
    }

    private static func solve3x3(
        _ r0: (Double, Double, Double),
        _ r1: (Double, Double, Double),
        _ r2: (Double, Double, Double),
        _ b: (Double, Double, Double)
    ) -> (Double, Double, Double)? {
        func det(_ a: (Double, Double, Double), _ c: (Double, Double, Double), _ d: (Double, Double, Double)) -> Double {
            a.0 * (c.1 * d.2 - c.2 * d.1)
            - a.1 * (c.0 * d.2 - c.2 * d.0)
            + a.2 * (c.0 * d.1 - c.1 * d.0)
        }
        let d = det(r0, r1, r2)
        guard abs(d) > 1e-18 else { return nil }
        let dx = det((b.0, r0.1, r0.2), (b.1, r1.1, r1.2), (b.2, r2.1, r2.2))
        let dy = det((r0.0, b.0, r0.2), (r1.0, b.1, r1.2), (r2.0, b.2, r2.2))
        let dz = det((r0.0, r0.1, b.0), (r1.0, r1.1, b.1), (r2.0, r2.1, b.2))
        return (dx / d, dy / d, dz / d)
    }
}

/// Garmin FliteCharts-style chart browser with category tabs (APD/DP/STAR/IAP/MIN),
/// auto-matching of loaded approach or Airport Diagram on ground, GeoPDF ownship overlay, and Night Mode.
struct ChartsView: View {
    let airports: [String]
    var preferredProcedure: String? = nil
    var groundSpeed: Double = 0
    var ownship: GeoPoint? = nil
    var trueHeading: Double? = nil

    private static let categories = ["ALL", "APD", "DP", "STAR", "IAP", "MIN"]

    @State private var airport = ""
    @State private var typed = ""
    @State private var category = "ALL"
    @State private var charts: [Chart] = []
    @State private var cycle = ""
    @State private var chosen: Chart?
    @State private var document: PDFDocument?
    @State private var geoRef: ChartGeoReference?
    @State private var status = ""
    @State private var hasError = false
    @AppStorage("chartsNightMode") private var nightMode = false
    @AppStorage("chartsShowOwnship") private var showOwnship = true

    private var filtered: [Chart] {
        category == "ALL" ? charts : charts.filter { $0.code == category }
    }

    private var suggestedChart: Chart? {
        if groundSpeed < 35, let apd = charts.first(where: { $0.code == "APD" }) {
            return apd
        }
        if let proc = preferredProcedure?.uppercased() {
            let tokens = proc.split(separator: " ").map(String.init)
            if let hit = charts.first(where: { c in
                let upper = c.name.uppercased()
                return tokens.allSatisfy { upper.contains($0) }
            }) {
                return hit
            }
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                if chosen != nil {
                    Button("‹ List") {
                        chosen = nil
                        document = nil
                        geoRef = nil
                        hasError = false
                        status = ""
                    }
                    Text("\(airport)  \(chosen?.name ?? "")").lineLimit(1).minimumScaleFactor(0.6)
                    Spacer()
                    if geoRef != nil {
                        Button(showOwnship ? "GEO ●" : "GEO ○") { showOwnship.toggle() }
                            .foregroundStyle(showOwnship ? .green : .gray)
                    }
                    Button(nightMode ? "Day" : "Night") { nightMode.toggle() }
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

            if chosen == nil && !charts.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Self.categories, id: \.self) { cat in
                        Button(cat) { category = cat }
                            .font(.caption.bold())
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(category == cat ? Color.cyan : Color(white: 0.2), in: RoundedRectangle(cornerRadius: 6))
                            .foregroundStyle(category == cat ? .black : .white)
                    }
                    Spacer()
                    if let suggested = suggestedChart {
                        Button("Auto: \(suggested.name)") { open(suggested) }
                            .font(.caption.bold())
                            .lineLimit(1)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Color.green.opacity(0.3), in: RoundedRectangle(cornerRadius: 6))
                            .foregroundStyle(.green)
                    }
                }
                .buttonStyle(.plain)
            }

            if !status.isEmpty {
                HStack(spacing: 10) {
                    Text(status).foregroundStyle(.yellow).multilineTextAlignment(.center)
                    if hasError {
                        Button("Retry") {
                            if let chosen {
                                open(chosen)
                            } else {
                                Task { await load() }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }
            if let document {
                ChartPage(document: document,
                          geoRef: showOwnship ? geoRef : nil,
                          ownship: ownship,
                          trueHeading: trueHeading,
                          nightMode: nightMode)
            } else {
                ScrollView {
                    VStack(spacing: 5) {
                        ForEach(filtered) { chart in
                            Button { open(chart) } label: {
                                HStack {
                                    Text(chart.code).font(.caption.bold()).foregroundStyle(.cyan).frame(width: 48)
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
        hasError = false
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
            if !Task.isCancelled {
                hasError = true
                status = "Could not get charts. Check the internet connection."
            }
        }
    }

    private func open(_ chart: Chart) {
        chosen = chart
        hasError = false
        status = "Downloading…"
        Task {
            do {
                let file = try await ChartLibrary.pdf(chart, cycle: cycle)
                guard chosen == chart else { return }
                let doc = PDFDocument(url: file)
                document = doc
                if let page = doc?.page(at: 0)?.pageRef {
                    geoRef = ChartGeoReference(page: page)
                } else {
                    geoRef = nil
                }
                if doc == nil {
                    hasError = true
                    status = "Could not read the chart"
                } else {
                    status = ""
                }
            } catch {
                guard chosen == chart else { return }
                hasError = true
                status = "Could not download the chart"
            }
        }
    }
}

private extension View {
    @ViewBuilder
    func colorInvert(enabled: Bool) -> some View {
        if enabled { self.colorInvert() } else { self }
    }
}

private struct ChartPage: View {
    let document: PDFDocument
    let geoRef: ChartGeoReference?
    let ownship: GeoPoint?
    let trueHeading: Double?
    let nightMode: Bool

    @State private var markerPoint: CGPoint?
    @State private var markerRotation: CGFloat = 0

    var body: some View {
        ZStack {
            ChartPDFView(document: document,
                         geoRef: geoRef,
                         ownship: ownship,
                         trueHeading: trueHeading,
                         onMarkerUpdate: { pt, rot in
                             markerPoint = pt
                             markerRotation = rot
                         })
                .colorInvert(enabled: nightMode)

            if let pt = markerPoint {
                Canvas { ctx, _ in
                    ctx.translateBy(x: pt.x, y: pt.y)
                    ctx.rotate(by: .radians(Double(markerRotation)))

                    var track = Path()
                    track.move(to: CGPoint(x: 0, y: -14))
                    track.addLine(to: CGPoint(x: 0, y: -62))
                    ctx.stroke(track,
                               with: .color(Color(red: 1, green: 0.24, blue: 0.94).opacity(0.85)),
                               style: StrokeStyle(lineWidth: 2, dash: [6, 4]))

                    var plane = Path()
                    plane.move(to: CGPoint(x: 0, y: -13))
                    plane.addLine(to: CGPoint(x: 2.5, y: -4))
                    plane.addLine(to: CGPoint(x: 13, y: 2))
                    plane.addLine(to: CGPoint(x: 13, y: 5))
                    plane.addLine(to: CGPoint(x: 2.5, y: 3))
                    plane.addLine(to: CGPoint(x: 2, y: 10))
                    plane.addLine(to: CGPoint(x: 6, y: 13))
                    plane.addLine(to: CGPoint(x: 6, y: 15))
                    plane.addLine(to: CGPoint(x: 0, y: 13.5))
                    plane.addLine(to: CGPoint(x: -6, y: 15))
                    plane.addLine(to: CGPoint(x: -6, y: 13))
                    plane.addLine(to: CGPoint(x: -2, y: 10))
                    plane.addLine(to: CGPoint(x: -2.5, y: 3))
                    plane.addLine(to: CGPoint(x: -13, y: 5))
                    plane.addLine(to: CGPoint(x: -13, y: 2))
                    plane.addLine(to: CGPoint(x: -2.5, y: -4))
                    plane.closeSubpath()

                    ctx.fill(plane, with: .color(Color(red: 1, green: 0.24, blue: 0.94)))
                    ctx.stroke(plane, with: .color(.white), lineWidth: 1.5)
                }
                .allowsHitTesting(false)
            }
        }
    }
}

private struct ChartPDFView: UIViewRepresentable {
    let document: PDFDocument
    let geoRef: ChartGeoReference?
    let ownship: GeoPoint?
    let trueHeading: Double?
    let onMarkerUpdate: (CGPoint?, CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onMarkerUpdate: onMarkerUpdate) }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.backgroundColor = .black
        view.document = document
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        if view.document !== document { view.document = document }
        context.coordinator.onMarkerUpdate = onMarkerUpdate
        context.coordinator.update(geoRef: geoRef, ownship: ownship, trueHeading: trueHeading)
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var onMarkerUpdate: (CGPoint?, CGFloat) -> Void
        private weak var pdfView: PDFView?
        private var observers: [NSObjectProtocol] = []
        private var geoRef: ChartGeoReference?
        private var ownship: GeoPoint?
        private var trueHeading: Double?

        init(onMarkerUpdate: @escaping (CGPoint?, CGFloat) -> Void) {
            self.onMarkerUpdate = onMarkerUpdate
        }

        func attach(to view: PDFView) {
            self.pdfView = view
            let center = NotificationCenter.default
            for name: Notification.Name in [.PDFViewScaleChanged, .PDFViewVisiblePagesChanged, .PDFViewPageChanged] {
                observers.append(center.addObserver(forName: name, object: view, queue: .main) { [weak self] _ in
                    self?.refresh()
                })
            }
            if let scroll = view.subviews.compactMap({ $0 as? UIScrollView }).first {
                scroll.delegate = self
            }
        }

        func update(geoRef: ChartGeoReference?, ownship: GeoPoint?, trueHeading: Double?) {
            self.geoRef = geoRef
            self.ownship = ownship
            self.trueHeading = trueHeading
            refresh()
        }

        func refresh() {
            guard let pdfView, let geoRef, let ownship, let page = pdfView.document?.page(at: 0),
                  let pdfPt = geoRef.pdfPoint(lat: ownship.lat, lon: ownship.lon) else {
                DispatchQueue.main.async { self.onMarkerUpdate(nil, 0) }
                return
            }
            let viewPt = pdfView.convert(pdfPt, from: page)
            let rot = geoRef.pdfRotation(at: ownship, trueHeading: trueHeading ?? 0)
            DispatchQueue.main.async { self.onMarkerUpdate(viewPt, rot) }
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) { refresh() }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { refresh() }

        deinit {
            for token in observers { NotificationCenter.default.removeObserver(token) }
        }
    }
}
