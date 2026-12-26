import Foundation

/// Directed/undirected X-Plane `apt.dat` taxiway network for one airport (nodes 1201 + edges 1202, Spec Phase 5).
struct AirportTaxiNetwork: Sendable {
    struct Node: Sendable {
        let id: Int
        let point: GeoPoint
    }

    struct Edge: Sendable {
        let from: Int
        let to: Int
        let isRunway: Bool
        let name: String
        let oneWay: Bool
    }

    let airport: String
    let nodes: [Int: Node]
    let edges: [Edge]
}

/// Computed connected taxi route from aircraft position to target runway/ramp (Spec Phase 5).
struct ComputedTaxiRoute: Equatable, Sendable {
    let taxiways: [String]           // Ordered unique consecutive taxiway names, e.g. ["A", "B", "D"]
    let crossedRunways: [String]     // Any runways crossed along the path (requiring crossing/hold-short instructions)
    let holdShortRunway: String      // Target runway to hold short of
    let totalDistanceNm: Double

    /// FAA JO 7110.65BB 3-7-2 taxi phraseology using only connected taxiways from the graph.
    func spokenInstruction(callsign: String) -> String {
        let rwyDisplay = ATCSpeechFormatter.spokenRunway(holdShortRunway)
        let spokenTwys = taxiways.compactMap { IFRControllerDirector.spokenTaxiRoute(from: [$0]) }
        let viaClause = spokenTwys.isEmpty ? "taxi to runway \(rwyDisplay)" : "taxi via \(spokenTwys.joined(separator: ", "))"
        let crossClause: String = {
            guard let firstCross = crossedRunways.first else { return "" }
            return ", hold short of runway \(ATCSpeechFormatter.spokenRunway(firstCross))"
        }()
        if !crossClause.isEmpty {
            return "\(callsign), runway \(rwyDisplay), \(viaClause)\(crossClause)."
        }
        return "\(callsign), runway \(rwyDisplay), \(viaClause), hold short of runway \(rwyDisplay)."
    }
}

/// Loads exported X-Plane taxi networks (`App/NavData/taxiways.txt`) and computes shortest connected taxi routes.
struct TaxiRouter: Sendable {
    var networks: [String: AirportTaxiNetwork] = [:]

    static func load() -> TaxiRouter {
        var router = TaxiRouter()
        guard let url = Bundle.main.url(forResource: "taxiways", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return router }
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count >= 3 else { continue }
            let ident = String(parts[0])
            var nodes: [Int: AirportTaxiNetwork.Node] = [:]
            for item in parts[1].split(separator: ",") {
                let f = item.split(separator: ":")
                guard f.count == 3, let id = Int(f[0]), let lat = Double(f[1]), let lon = Double(f[2]) else { continue }
                nodes[id] = AirportTaxiNetwork.Node(id: id, point: GeoPoint(lat: lat, lon: lon))
            }
            var edges: [AirportTaxiNetwork.Edge] = []
            for item in parts[2].split(separator: ",") {
                let f = item.split(separator: ":", maxSplits: 4, omittingEmptySubsequences: false)
                guard f.count >= 4, let from = Int(f[0]), let to = Int(f[1]) else { continue }
                let isRwy = f[2] == "1"
                let oneWay = f.count >= 5 ? f[4] == "1" : false
                edges.append(AirportTaxiNetwork.Edge(from: from, to: to, isRunway: isRwy, name: String(f[3]), oneWay: oneWay))
            }
            if !nodes.isEmpty && !edges.isEmpty {
                router.networks[ident] = AirportTaxiNetwork(airport: ident, nodes: nodes, edges: edges)
            }
        }
        return router
    }

    /// Computes a connected shortest taxi route from `start` to `destination` for `airport` using Dijkstra.
    /// Returns `nil` when no taxi network or connected path exists (so ATC says "taxi to runway X" without a route).
    func route(
        airport: String,
        from start: GeoPoint,
        to destination: GeoPoint,
        targetRunway: String
    ) -> ComputedTaxiRoute? {
        guard let net = networks[airport], !net.nodes.isEmpty, !net.edges.isEmpty else { return nil }

        // Build adjacency list
        var adj: [Int: [(to: Int, edge: AirportTaxiNetwork.Edge, cost: Double)]] = [:]
        for e in net.edges {
            guard let a = net.nodes[e.from], let b = net.nodes[e.to] else { continue }
            let dist = a.point.distance(to: b.point)
            // Slightly penalize runway crossings so routes prefer perimeter taxiways when available
            let cost = dist + (e.isRunway ? 0.15 : 0.0)
            adj[e.from, default: []].append((e.to, e, cost))
            if !e.oneWay {
                adj[e.to, default: []].append((e.from, e, cost))
            }
        }

        guard let startNode = net.nodes.values.min(by: { start.distance(to: $0.point) < start.distance(to: $1.point) })?.id,
              let goalNode = net.nodes.values.min(by: { destination.distance(to: $0.point) < destination.distance(to: $1.point) })?.id else {
            return nil
        }

        // Dijkstra shortest path
        var distTo: [Int: Double] = [startNode: 0]
        var prev: [Int: (node: Int, edge: AirportTaxiNetwork.Edge)] = [:]
        var unvisited = Set(net.nodes.keys)

        while !unvisited.isEmpty {
            guard let cur = unvisited.compactMap({ id in distTo[id].map { (id, $0) } }).min(by: { $0.1 < $1.1 })?.0 else {
                break
            }
            unvisited.remove(cur)
            if cur == goalNode { break }
            let curDist = distTo[cur] ?? .infinity
            for (next, edge, weight) in adj[cur] ?? [] where unvisited.contains(next) {
                let nd = curDist + weight
                if nd < (distTo[next] ?? .infinity) {
                    distTo[next] = nd
                    prev[next] = (cur, edge)
                }
            }
        }

        guard prev[goalNode] != nil || startNode == goalNode else { return nil }

        // Reconstruct ordered edges
        var pathEdges: [AirportTaxiNetwork.Edge] = []
        var cursor = goalNode
        while let step = prev[cursor] {
            pathEdges.append(step.edge)
            cursor = step.node
        }
        pathEdges.reverse()

        var taxiways: [String] = []
        var crossedRunways: [String] = []
        let targetCanon = ReadbackItem.canonicalRunway(targetRunway)
        var totalNm = 0.0

        for e in pathEdges {
            if let a = net.nodes[e.from], let b = net.nodes[e.to] {
                totalNm += a.point.distance(to: b.point)
            }
            let name = e.name.trimmingCharacters(in: .whitespaces).uppercased()
            guard !name.isEmpty else { continue }
            if e.isRunway {
                // Only flag as a crossing runway if it is NOT the target departure runway
                let ends = name.split(separator: "/").map { ReadbackItem.canonicalRunway(String($0)) }
                if !ends.contains(targetCanon) {
                    let crossEnd = ends.first ?? name
                    if !crossedRunways.contains(crossEnd) {
                        crossedRunways.append(crossEnd)
                    }
                }
            } else {
                if taxiways.last != name {
                    taxiways.append(name)
                }
            }
        }

        return ComputedTaxiRoute(
            taxiways: taxiways,
            crossedRunways: crossedRunways,
            holdShortRunway: targetCanon,
            totalDistanceNm: (totalNm * 100).rounded() / 100
        )
    }
}

// MARK: - 5.x Traffic Advisories (JO 7110.65BB 2-1-21)

struct TrafficAdvisoryTarget: Codable, Equatable, Sendable {
    let clockPosition: Int       // 1...12
    let distanceNm: Double
    let altitudeFt: Int          // Rounded to nearest 100 ft
    let directionCardinal: String
    let relativeAltitudeText: String
}

enum TrafficAdvisoryEngine {
    /// Computes nearby traffic targets within `maxRangeNm` and ±`maxAltDiffFt` for controller advisories (JO 7110.65BB 2-1-21).
    static func nearbyAdvisories(
        ownPosition: GeoPoint,
        ownHeadingTrue: Double,
        ownAltFt: Double,
        traffic: [Target],
        maxRangeNm: Double = 10.0,
        maxAltDiffFt: Double = 3000.0
    ) -> [TrafficAdvisoryTarget] {
        var out: [(dist: Double, target: TrafficAdvisoryTarget)] = []
        for t in traffic where t.isThere {
            let pt = t.point
            let dist = ownPosition.distance(to: pt)
            guard dist <= maxRangeNm && dist >= 0.2 else { continue }
            let targetAltFt = t.elevation * 3.28084
            let altDiff = targetAltFt - ownAltFt
            guard abs(altDiff) <= maxAltDiffFt else { continue }

            let brgTrue = ownPosition.bearing(to: pt)
            let relAngle = normalized(brgTrue - ownHeadingTrue)
            var clock = Int(((relAngle + 15.0) / 30.0).rounded(.down)) % 12
            if clock == 0 { clock = 12 }

            let roundedAlt = Int((targetAltFt / 100.0).rounded()) * 100
            let dir = t.track.map { ATCEngine.cardinalDirection(forRadial: Int($0.rounded())) + "bound" } ?? "maneuvering"
            let relText = altDiff >= 300 ? "\(roundedAlt) feet, above"
                : (altDiff <= -300 ? "\(roundedAlt) feet, below" : "same altitude, \(roundedAlt) feet")
            out.append((dist, TrafficAdvisoryTarget(
                clockPosition: clock,
                distanceNm: (dist * 10).rounded() / 10,
                altitudeFt: roundedAlt,
                directionCardinal: dir,
                relativeAltitudeText: relText
            )))
        }
        return out.sorted { $0.dist < $1.dist }.prefix(3).map(\.target)
    }

    /// Formats a standard JO 7110.65BB 2-1-21 traffic advisory.
    static func spokenAdvisory(callsign: String, target: TrafficAdvisoryTarget) -> String {
        let miles = max(1, Int(target.distanceNm.rounded()))
        let mileWord = miles == 1 ? "mile" : "miles"
        return "\(callsign), traffic, \(target.clockPosition) o'clock, \(miles) \(mileWord), \(target.directionCardinal), \(ATCSpeechFormatter.spokenAltitude(target.altitudeFt))."
    }
}
