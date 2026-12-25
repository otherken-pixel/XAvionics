import Foundation

/// The bundled databases that several screens need, each read once and shared.
enum NavLibrary {
    private static let runwayTask = Task.detached(priority: .userInitiated) { RunwayDatabase.load() }
    private static let airportTask = Task.detached(priority: .userInitiated) { AirportBook.load() }
    private static let mapTask = Task.detached(priority: .userInitiated) { MapData.load() }

    static func runways() async -> RunwayDatabase { await runwayTask.value }
    static func airports() async -> AirportBook { await airportTask.value }
    static func map() async -> MapData { await mapTask.value }
}
