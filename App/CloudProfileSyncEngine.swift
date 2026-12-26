import Foundation
import CloudKit
import Combine

enum CloudProfileSyncStatus: String, Equatable, Sendable {
    case idle
    case syncing
    case synced
    case unavailable
    case offline
}

/// Testable CloudKit private-database transport. Production uses CloudKit; tests use a mock.
protocol CloudProfileTransport: AnyObject {
    var isAvailable: Bool { get async }
    func fetchProfiles() async throws -> [PilotProfile]
    func saveProfiles(_ profiles: [PilotProfile]) async throws
    func fetchPresets() async throws -> [PanelPresetRecord]
    func savePresets(_ presets: [PanelPresetRecord]) async throws
    func fetchSessions() async throws -> [CoachingSessionRecord]
    func saveSessions(_ sessions: [CoachingSessionRecord]) async throws
    func fetchTombstones() async throws -> [SyncTombstone]
    func saveTombstones(_ tombstones: [SyncTombstone]) async throws
    func deleteProfiles(_ ids: [UUID]) async throws
    func deletePresets(_ ids: [UUID]) async throws
}

/// In-memory CloudKit stand-in so CI and simulator tests never need an iCloud account.
final class MockCloudProfileTransport: CloudProfileTransport {
    var available = true
    var failNext = false
    var profiles: [PilotProfile] = []
    var presets: [PanelPresetRecord] = []
    var sessions: [CoachingSessionRecord] = []
    var tombstones: [SyncTombstone] = []
    var failSaves = false
    var inFlightSaves = 0
    var maxConcurrentSaves = 0

    var isAvailable: Bool { get async { available } }

    func fetchProfiles() async throws -> [PilotProfile] {
        try throwIfNeeded()
        return profiles
    }

    func saveProfiles(_ profiles: [PilotProfile]) async throws {
        try throwIfNeeded()
        if failSaves { throw CloudProfileSyncError.recordFailed("mock save failed") }
        inFlightSaves += 1
        maxConcurrentSaves = max(maxConcurrentSaves, inFlightSaves)
        defer { inFlightSaves -= 1 }
        var byID = Dictionary(uniqueKeysWithValues: self.profiles.map { ($0.id, $0) })
        for profile in profiles {
            if let existing = byID[profile.id], existing.updatedAt > profile.updatedAt { continue }
            byID[profile.id] = profile
        }
        self.profiles = Array(byID.values)
    }

    func fetchPresets() async throws -> [PanelPresetRecord] {
        try throwIfNeeded()
        return presets
    }

    func savePresets(_ presets: [PanelPresetRecord]) async throws {
        try throwIfNeeded()
        var byID = Dictionary(uniqueKeysWithValues: self.presets.map { ($0.id, $0) })
        for preset in presets {
            if let existing = byID[preset.id], existing.updatedAt > preset.updatedAt { continue }
            byID[preset.id] = preset
        }
        self.presets = Array(byID.values)
    }

    func fetchSessions() async throws -> [CoachingSessionRecord] {
        try throwIfNeeded()
        return sessions
    }

    func saveSessions(_ sessions: [CoachingSessionRecord]) async throws {
        try throwIfNeeded()
        var byID = Dictionary(uniqueKeysWithValues: self.sessions.map { ($0.sessionID, $0) })
        for session in sessions where byID[session.sessionID] == nil {
            byID[session.sessionID] = session
        }
        self.sessions = Array(byID.values)
    }

    func fetchTombstones() async throws -> [SyncTombstone] {
        try throwIfNeeded()
        return tombstones
    }

    func saveTombstones(_ tombstones: [SyncTombstone]) async throws {
        try throwIfNeeded()
        var byKey = Dictionary(uniqueKeysWithValues: self.tombstones.map { ("\($0.kind.rawValue).\($0.id.uuidString)", $0) })
        for stone in tombstones {
            byKey["\(stone.kind.rawValue).\(stone.id.uuidString)"] = stone
        }
        self.tombstones = Array(byKey.values)
    }

    func deleteProfiles(_ ids: [UUID]) async throws {
        try throwIfNeeded()
        profiles.removeAll { ids.contains($0.id) }
    }

    func deletePresets(_ ids: [UUID]) async throws {
        try throwIfNeeded()
        presets.removeAll { ids.contains($0.id) }
    }

    private func throwIfNeeded() throws {
        if failNext {
            failNext = false
            throw URLError(.notConnectedToInternet)
        }
        if !available {
            throw URLError(.notConnectedToInternet)
        }
    }
}

/// Detects whether this process can talk to CloudKit without throwing `CKException`.
/// Unsigned CI / simulator builds omit iCloud entitlements, so CloudKit must stay unused.
enum CloudKitRuntime {
    static var isUnitTest: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// Unit tests stay offline. Production asks CloudKit only after a safe container lookup.
    static var canUseCloudKit: Bool { !isUnitTest }
}

/// No-op transport used when iCloud is missing, the user is signed out, or tests are running.
final class UnavailableCloudProfileTransport: CloudProfileTransport {
    var isAvailable: Bool { get async { false } }
    func fetchProfiles() async throws -> [PilotProfile] { [] }
    func saveProfiles(_ profiles: [PilotProfile]) async throws {}
    func fetchPresets() async throws -> [PanelPresetRecord] { [] }
    func savePresets(_ presets: [PanelPresetRecord]) async throws {}
    func fetchSessions() async throws -> [CoachingSessionRecord] { [] }
    func saveSessions(_ sessions: [CoachingSessionRecord]) async throws {}
    func fetchTombstones() async throws -> [SyncTombstone] { [] }
    func saveTombstones(_ tombstones: [SyncTombstone]) async throws {}
    func deleteProfiles(_ ids: [UUID]) async throws {}
    func deletePresets(_ ids: [UUID]) async throws {}
}

enum CloudProfileSyncError: Error {
    case recordFailed(String)
    case conflict
}

/// CloudKit private database transport. Every call degrades when the user is signed out or offline.
final class CloudKitPrivateTransport: CloudProfileTransport {
    private let container: CKContainer
    private var database: CKDatabase { container.privateCloudDatabase }
    /// Last fetched server records, including change tags, keyed by `recordType/recordName`.
    private var cachedRecords: [String: CKRecord] = [:]

    init(container: CKContainer) {
        self.container = container
    }

    /// Returns a live CloudKit transport only when the process is entitled. Never throws.
    static func makeIfAvailable() -> CloudProfileTransport {
        guard CloudKitRuntime.canUseCloudKit, let container = XAVDefaultCloudKitContainer() else {
            return UnavailableCloudProfileTransport()
        }
        return CloudKitPrivateTransport(container: container)
    }

    var isAvailable: Bool {
        get async {
            await withCheckedContinuation { continuation in
                container.accountStatus { status, _ in
                    continuation.resume(returning: status == .available)
                }
            }
        }
    }

    func fetchProfiles() async throws -> [PilotProfile] {
        try await fetch("PilotProfile")
    }

    func saveProfiles(_ profiles: [PilotProfile]) async throws {
        try await save(profiles, recordType: "PilotProfile", name: { $0.id.uuidString })
    }

    func fetchPresets() async throws -> [PanelPresetRecord] {
        try await fetch("PanelPresetRecord")
    }

    func savePresets(_ presets: [PanelPresetRecord]) async throws {
        try await save(presets, recordType: "PanelPresetRecord", name: { $0.id.uuidString })
    }

    func fetchSessions() async throws -> [CoachingSessionRecord] {
        try await fetch("CoachingSessionRecord")
    }

    func saveSessions(_ sessions: [CoachingSessionRecord]) async throws {
        // Append-only: never delete remote sessions that this device has not seen.
        try await save(sessions, recordType: "CoachingSessionRecord", name: { $0.sessionID.uuidString })
    }

    func fetchTombstones() async throws -> [SyncTombstone] {
        try await fetch("SyncTombstone")
    }

    func saveTombstones(_ tombstones: [SyncTombstone]) async throws {
        try await save(tombstones, recordType: "SyncTombstone", name: { "\($0.kind.rawValue).\($0.id.uuidString)" })
    }

    func deleteProfiles(_ ids: [UUID]) async throws {
        try await delete(ids.map(\.uuidString))
    }

    func deletePresets(_ ids: [UUID]) async throws {
        try await delete(ids.map(\.uuidString))
    }

    private func fetch<T: Decodable>(_ recordType: String) async throws -> [T] {
        let query = CKQuery(recordType: recordType, predicate: NSPredicate(value: true))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var items: [T] = []
        var returnedNames = Set<String>()
        var failedNames = Set<String>()
        do {
            var cursor: CKQueryOperation.Cursor?
            var page = try await database.records(matching: query)
            while true {
                for (recordID, result) in page.0 {
                    switch result {
                    case .success(let record):
                        returnedNames.insert(record.recordID.recordName)
                        cachedRecords[cacheKey(recordType, record.recordID.recordName)] = record
                        guard let data = record["payload"] as? Data,
                              let item = try? decoder.decode(T.self, from: data) else { continue }
                        items.append(item)
                    case .failure:
                        // Keep the last cached change tag. A skipped record is not a deletion.
                        failedNames.insert(recordID.recordName)
                    }
                }
                cursor = page.1
                guard let cursor else { break }
                page = try await database.records(continuingMatchFrom: cursor)
            }
        } catch let error as CKError where Self.isMissingSchema(error) {
            // First sync: the record type does not exist until the first save creates it.
            pruneCache(recordType: recordType, keeping: [])
            return []
        }
        pruneCache(recordType: recordType, keeping: returnedNames.union(failedNames))
        return items
    }

    private func save<T: Encodable>(_ items: [T], recordType: String, name: (T) -> String) async throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var records: [CKRecord] = []
        for item in items {
            let recordName = name(item)
            let record = cachedRecords[cacheKey(recordType, recordName)]
                ?? CKRecord(recordType: recordType, recordID: CKRecord.ID(recordName: recordName))
            record["payload"] = try encoder.encode(item) as CKRecordValue
            records.append(record)
        }
        guard !records.isEmpty else { return }
        try await saveRecords(records, recordType: recordType, allowRecreate: true)
    }

    private func saveRecords(_ records: [CKRecord], recordType: String, allowRecreate: Bool) async throws {
        let batchSize = 350
        var index = 0
        while index < records.count {
            let end = min(index + batchSize, records.count)
            let batch = Array(records[index..<end])
            let result = try await database.modifyRecords(
                saving: batch,
                deleting: [],
                savePolicy: .ifServerRecordUnchanged
            )
            let missing = unknownItemIDs(in: result.saveResults)
            if allowRecreate, !missing.isEmpty {
                for id in missing {
                    cachedRecords.removeValue(forKey: cacheKey(recordType, id.recordName))
                }
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                var fresh: [CKRecord] = []
                for old in batch where missing.contains(old.recordID) {
                    let record = CKRecord(recordType: recordType, recordID: old.recordID)
                    record["payload"] = old["payload"]
                    fresh.append(record)
                }
                try await saveRecords(fresh, recordType: recordType, allowRecreate: false)
                let remaining = result.saveResults.filter { !missing.contains($0.key) }
                try inspectSaveResults(remaining)
            } else {
                try inspectSaveResults(result.saveResults)
            }
            index = end
        }
    }

    private func unknownItemIDs(in results: [CKRecord.ID: Result<CKRecord, Error>]) -> Set<CKRecord.ID> {
        var ids = Set<CKRecord.ID>()
        for (id, result) in results {
            if case .failure(let error) = result, let ck = error as? CKError, ck.code == .unknownItem {
                ids.insert(id)
            }
        }
        return ids
    }

    private func delete(_ recordNames: [String]) async throws {
        guard !recordNames.isEmpty else { return }
        let ids = recordNames.map { CKRecord.ID(recordName: $0) }
        let batchSize = 350
        var index = 0
        while index < ids.count {
            let end = min(index + batchSize, ids.count)
            let result = try await database.modifyRecords(
                saving: [],
                deleting: Array(ids[index..<end]),
                savePolicy: .ifServerRecordUnchanged
            )
            try inspectDeleteResults(result.deleteResults)
            for id in ids[index..<end] {
                cachedRecords = cachedRecords.filter { !$0.key.hasSuffix("/\(id.recordName)") }
            }
            index = end
        }
    }

    private func inspectSaveResults(_ results: [CKRecord.ID: Result<CKRecord, Error>]) throws {
        for (id, result) in results {
            switch result {
            case .success(let record):
                cachedRecords[cacheKey(record.recordType, id.recordName)] = record
            case .failure(let error):
                if let ck = error as? CKError, ck.code == .serverRecordChanged {
                    throw CloudProfileSyncError.conflict
                }
                throw CloudProfileSyncError.recordFailed(error.localizedDescription)
            }
        }
    }

    private func inspectDeleteResults(_ results: [CKRecord.ID: Result<Void, Error>]) throws {
        for (_, result) in results {
            if case .failure(let error) = result {
                if let ck = error as? CKError, ck.code == .unknownItem { continue }
                throw CloudProfileSyncError.recordFailed(error.localizedDescription)
            }
        }
    }

    private func cacheKey(_ recordType: String, _ recordName: String) -> String {
        "\(recordType)/\(recordName)"
    }

    private func pruneCache(recordType: String, keeping returnedNames: Set<String>) {
        let prefix = "\(recordType)/"
        cachedRecords = cachedRecords.filter { key, _ in
            guard key.hasPrefix(prefix) else { return true }
            let name = String(key.dropFirst(prefix.count))
            return returnedNames.contains(name)
        }
    }

    /// Test helper: drop cached IDs the server no longer returns for one record type.
    /// Failed per-record fetches stay cached so a later save can reuse the last change tag.
    static func prunedCacheKeys(
        existing: [String],
        recordType: String,
        returnedNames: Set<String>,
        failedNames: Set<String> = []
    ) -> [String] {
        let prefix = "\(recordType)/"
        let keeping = returnedNames.union(failedNames)
        return existing.filter { key in
            guard key.hasPrefix(prefix) else { return true }
            return keeping.contains(String(key.dropFirst(prefix.count)))
        }
    }

    static func isMissingSchema(_ error: CKError) -> Bool {
        if error.code == .unknownItem { return true }
        let message = error.localizedDescription.lowercased()
        return message.contains("record type") || message.contains("unknown item")
    }
}

/// Offline-first CloudKit sync. Local stores stay authoritative when iCloud is missing.
@MainActor
final class CloudProfileSyncEngine: ObservableObject {
    static let shared = CloudProfileSyncEngine()

    @Published private(set) var status: CloudProfileSyncStatus = .idle
    @Published private(set) var lastError: String?

    private let profiles: PilotProfileStore
    private let coaching: CoachingSessionStore
    private let transport: CloudProfileTransport
    private var started = false
    private var syncInFlight = false
    private var syncQueued = false

    init(
        profiles: PilotProfileStore = .shared,
        coaching: CoachingSessionStore = .shared,
        transport: CloudProfileTransport = CloudKitPrivateTransport.makeIfAvailable()
    ) {
        self.profiles = profiles
        self.coaching = coaching
        self.transport = transport
    }

    static func testing(
        profiles: PilotProfileStore,
        coaching: CoachingSessionStore,
        transport: CloudProfileTransport
    ) -> CloudProfileSyncEngine {
        CloudProfileSyncEngine(profiles: profiles, coaching: coaching, transport: transport)
    }

    func start() {
        guard !started else { return }
        started = true
        Task { await sync() }
    }

    /// Pull, merge, and push. Never throws to the UI and never asks the user to sign in.
    func sync() async {
        if syncInFlight {
            syncQueued = true
            return
        }
        syncInFlight = true
        defer { syncInFlight = false }
        repeat {
            syncQueued = false
            await performSync()
        } while syncQueued
    }

    private func performSync() async {
        lastError = nil
        let available = await transport.isAvailable
        guard available else {
            status = .unavailable
            return
        }
        status = .syncing
        do {
            try await pullMergePush()
            status = .synced
        } catch CloudProfileSyncError.conflict {
            do {
                try await pullMergePush()
                status = .synced
            } catch {
                status = .offline
                lastError = nil
            }
        } catch {
            status = .offline
            lastError = nil
        }
    }

    private func pullMergePush() async throws {
        profiles.captureActiveProfileFromRuntime()
        let remoteTombstones = try await transport.fetchTombstones()
        let remoteProfiles = try await transport.fetchProfiles()
        let remotePresets = try await transport.fetchPresets()
        let remoteSessions = try await transport.fetchSessions()
        profiles.mergeRemoteTombstones(remoteTombstones)
        profiles.mergeRemoteProfiles(remoteProfiles, reloadATC: false)
        profiles.mergeRemotePresets(remotePresets)
        coaching.unionMerge(remoteSessions)
        profiles.applyActiveProfileToRuntime(atc: profiles.atcEngine)
        try await transport.deleteProfiles(profiles.tombstonedProfileIDs())
        try await transport.deletePresets(profiles.tombstonedPresetIDs())
        try await transport.saveTombstones(profiles.tombstones)
        try await transport.saveProfiles(profiles.profiles)
        try await transport.savePresets(profiles.presets)
        try await transport.saveSessions(coaching.sessions)
    }
}
