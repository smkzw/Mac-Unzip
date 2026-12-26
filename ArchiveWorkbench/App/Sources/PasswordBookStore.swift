import ArchiveKit
import Foundation
import LocalAuthentication
import Observation
import Security
import Synchronization

struct PasswordBookEntry: Identifiable, Equatable, Sendable {
    let id: UUID
    var label: String
    let createdAt: Date
    var lastHitAt: Date?
}

enum PasswordBookError: Error {
    case emptyPassword, missingEntry, invalidData, keychain(OSStatus)
}

protocol Redacted: CustomStringConvertible, CustomDebugStringConvertible {}
extension Redacted {
    nonisolated var description: String { "<redacted>" }
    nonisolated var debugDescription: String { "<redacted>" }
}

/// A named pair, since a Swift tuple would print its password when reflected.
struct PasswordCandidate: Sendable, Redacted {
    let entry: PasswordBookEntry
    let password: String
}

enum PasswordBookLoadStatus: Equatable, Sendable {
    case loaded
    case partial(corruptedEntryCount: Int)
    case unavailable
}

struct PasswordBookSnapshot: Sendable {
    let entries: [PasswordBookEntry]
    let status: PasswordBookLoadStatus
}

protocol PasswordStorageBackend: Sendable {
    func load() throws -> PasswordBookSnapshot
    func entries() throws -> [PasswordBookEntry]
    func password(for id: UUID) throws -> String?
    mutating func add(_ entry: PasswordBookEntry, password: String) throws
    mutating func update(_ entry: PasswordBookEntry) throws
    mutating func delete(id: UUID) throws
}

extension PasswordStorageBackend {
    func load() throws -> PasswordBookSnapshot {
        PasswordBookSnapshot(entries: try entries(), status: .loaded)
    }
}

struct InMemoryPasswordStorageBackend: PasswordStorageBackend, Redacted {
    private var records: [UUID: PasswordCandidate] = [:]
    func entries() -> [PasswordBookEntry] { records.values.map(\.entry) }
    func password(for id: UUID) -> String? { records[id]?.password }
    mutating func add(_ entry: PasswordBookEntry, password: String) {
        records[entry.id] = PasswordCandidate(entry: entry, password: password)
    }
    mutating func update(_ entry: PasswordBookEntry) throws {
        guard let value = records[entry.id] else { throw PasswordBookError.missingEntry }
        add(entry, password: value.password)
    }
    mutating func delete(id: UUID) throws {
        guard records.removeValue(forKey: id) != nil else { throw PasswordBookError.missingEntry }
    }
}

struct KeychainStorageBackend: PasswordStorageBackend {
    private struct Dates: Codable {
        let createdAt: Date
        let lastHitAt: Date?
    }

    private func query(_ id: UUID? = nil) -> [CFString: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        var attributes: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "com.smkzw.MacUnzip.password-book",
            kSecAttrSynchronizable: false,
            kSecUseAuthenticationContext: context,
        ]
        if let id { attributes[kSecAttrAccount] = id.uuidString }
        return attributes
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw PasswordBookError.keychain(status) }
    }

    func entries() throws -> [PasswordBookEntry] { try load().entries }

    func load() throws -> PasswordBookSnapshot {
        var request = query()
        request[kSecMatchLimit] = kSecMatchLimitAll
        request[kSecReturnAttributes] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return PasswordBookSnapshot(entries: [], status: .loaded) }
        try check(status)
        guard let rows = result as? [[CFString: Any]] else { throw PasswordBookError.invalidData }
        return Self.decode(rows)
    }

    static func decode(_ rows: [[CFString: Any]]) -> PasswordBookSnapshot {
        let decoder = JSONDecoder()
        let entries = rows.compactMap { row -> PasswordBookEntry? in
            guard let rawID = row[kSecAttrAccount] as? String, let id = UUID(uuidString: rawID),
                  let data = row[kSecAttrGeneric] as? Data,
                  let dates = try? decoder.decode(Dates.self, from: data) else { return nil }
            return PasswordBookEntry(id: id, label: row[kSecAttrLabel] as? String ?? "",
                                     createdAt: dates.createdAt, lastHitAt: dates.lastHitAt)
        }
        let skipped = rows.count - entries.count
        return PasswordBookSnapshot(entries: entries, status: skipped == 0 ? .loaded : .partial(corruptedEntryCount: skipped))
    }

    func password(for id: UUID) throws -> String? {
        var request = query(id)
        request[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let bytes = result as? Data, let text = String(data: bytes, encoding: .utf8) else {
            throw PasswordBookError.invalidData
        }
        return text
    }

    private func metadata(_ entry: PasswordBookEntry) throws -> [CFString: Any] {
        let dates = Dates(createdAt: entry.createdAt, lastHitAt: entry.lastHitAt)
        return [kSecAttrLabel: entry.label, kSecAttrGeneric: try JSONEncoder().encode(dates)]
    }

    func add(_ entry: PasswordBookEntry, password: String) throws {
        var request = query(entry.id)
        request.merge(try metadata(entry)) { _, new in new }
        request[kSecValueData] = Data(password.utf8)
        try check(SecItemAdd(request as CFDictionary, nil))
    }

    func update(_ entry: PasswordBookEntry) throws {
        try check(SecItemUpdate(query(entry.id) as CFDictionary, try metadata(entry) as CFDictionary))
    }

    func delete(id: UUID) throws {
        try check(SecItemDelete(query(id) as CFDictionary))
    }
}

/// Serialize read-modify-write operations, including deduplication. The automatic
/// path calls into Security off the main actor and fetches one secret at a time.
final class PasswordBookStore: Sendable, Observable, Redacted {
    private let backend: Mutex<any PasswordStorageBackend>
    private let registrar = ObservationRegistrar()
    private let changes = Mutex(0)
    var revision: Int { changes.withLock { $0 } }
    var usesMemoryBackend: Bool { backend.withLock { $0 is InMemoryPasswordStorageBackend } }
    let maxCandidates: Int
    let timeBudget: TimeInterval

    init(backend: (any PasswordStorageBackend)? = nil, maxCandidates: Int = 12, timeBudget: TimeInterval = 4) {
        let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
        if testing && (backend == nil || backend is KeychainStorageBackend) {
            self.backend = Mutex(InMemoryPasswordStorageBackend())
        } else {
            self.backend = Mutex(backend ?? KeychainStorageBackend())
        }
        self.maxCandidates = max(0, maxCandidates)
        self.timeBudget = max(0, timeBudget)
    }

    /// Entries and status always describe the same Keychain read.
    var snapshot: PasswordBookSnapshot {
        registrar.access(self, keyPath: \.snapshot)
        let loaded: PasswordBookSnapshot
        do { loaded = try backend.withLock { try $0.load() } }
        catch { return PasswordBookSnapshot(entries: [], status: .unavailable) }
        let sorted = loaded.entries.sorted {
            if $0.lastHitAt != $1.lastHitAt { return ($0.lastHitAt ?? .distantPast) > ($1.lastHitAt ?? .distantPast) }
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return $0.id.uuidString < $1.id.uuidString
        }
        return PasswordBookSnapshot(entries: sorted, status: loaded.status)
    }

    func entries() -> [PasswordBookEntry] { snapshot.entries }

    private func mutate<T>(_ body: (inout any PasswordStorageBackend) throws -> T) rethrows -> T {
        try registrar.withMutation(of: self, keyPath: \.snapshot) {
            let value = try backend.withLock { try body(&$0) }
            changes.withLock { $0 &+= 1 }
            return value
        }
    }

    @discardableResult
    func save(password: String, label: String, preserveExisting: Bool = false) throws -> PasswordBookEntry {
        guard !password.isEmpty else { throw PasswordBookError.emptyPassword }
        return try mutate { storage in
            for var entry in try storage.entries() {
                guard try storage.password(for: entry.id)?.utf8.elementsEqual(password.utf8) == true else { continue }
                if preserveExisting { return entry }
                entry.label = label
                entry.lastHitAt = Date()
                try storage.update(entry)
                return entry
            }
            let entry = PasswordBookEntry(id: UUID(), label: label, createdAt: Date())
            try storage.add(entry, password: password)
            return entry
        }
    }

    private func update(id: UUID, _ change: (inout PasswordBookEntry) -> Void) throws {
        try mutate { storage in
            guard var entry = try storage.entries().first(where: { $0.id == id }) else { throw PasswordBookError.missingEntry }
            change(&entry)
            try storage.update(entry)
        }
    }

    func updateLabel(id: UUID, label: String) throws { try update(id: id) { $0.label = label } }
    func recordHit(id: UUID, at: Date = Date()) throws { try update(id: id) { $0.lastHitAt = at } }
    func delete(id: UUID) throws { try mutate { try $0.delete(id: id) } }
    func password(for id: UUID) throws -> String? { try backend.withLock { try $0.password(for: id) } }

    func orderedCandidates(limit: Int) -> [PasswordCandidate] {
        entries().prefix(max(0, limit)).compactMap { entry in
            guard let password = try? password(for: entry.id) else { return nil }
            return PasswordCandidate(entry: entry, password: password)
        }
    }
}

extension PasswordBookStore {
    private typealias Hit = (archive: OpenArchive, entry: PasswordBookEntry)

    /// Visible names remain browsable after a miss. Hidden names need a
    /// password immediately. Both the queue and a tab use this same decision.
    @concurrent
    func open(_ url: URL, engine: ArchiveEngine, password: SecurePassword?,
              encoding: LegacyEncodingPreference = .automatic, selection: Set<Int>? = nil) async throws -> (archive: OpenArchive, label: String?) {
        let visible: OpenArchive?
        do {
            let archive = try await engine.open(url, password: password, encoding: encoding)
            if password != nil { try await archive.validatePassword(selection: selection) }
            if password != nil || !archive.info.needsPassword { return (archive, nil) }
            visible = archive
        } catch ArchiveError.passwordRequired where password == nil {
            visible = nil
        }
        if let hit = try await tryBook(url, engine: engine, encoding: encoding, selection: selection) {
            if let visible, visible.info.version != hit.archive.info.version { throw ArchiveError.sourceChanged }
            try Task.checkCancellation()
            try? recordHit(id: hit.entry.id)
            return (hit.archive, hit.entry.label)
        }
        try Task.checkCancellation()
        guard let visible else { throw ArchiveError.passwordRequired }
        return (visible, nil)
    }

    private func tryBook(_ url: URL, engine: ArchiveEngine, encoding: LegacyEncodingPreference,
                         selection: Set<Int>?) async throws -> Hit? {
        guard timeBudget > 0, maxCandidates > 0 else { return nil }
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeBudget))
        return try await withThrowingTaskGroup(of: Hit?.self) { group in
            group.addTask { [self] in
                try Task.checkCancellation()
                var attempts = 0
                for entry in entries() {
                    guard attempts < maxCandidates else { return nil }
                    try Task.checkCancellation()
                    guard ContinuousClock.now < deadline else { return nil }
                    guard let text = try? password(for: entry.id),
                          text.utf8.count <= SecurePassword.maximumSevenZipBytes else { continue }
                    attempts += 1
                    try Task.checkCancellation()
                    guard ContinuousClock.now < deadline else { return nil }
                    do {
                        let archive = try await engine.open(url, password: SecurePassword(text), encoding: encoding)
                        guard archive.info.needsPassword else { throw ArchiveError.sourceChanged }
                        try await archive.validatePassword(selection: selection)
                        try Task.checkCancellation()
                        return ContinuousClock.now < deadline ? (archive, entry) : nil
                    } catch ArchiveError.wrongPassword { continue }
                    catch ArchiveError.passwordRequired { continue }
                }
                return nil
            }
            group.addTask {
                try await Task.sleep(until: deadline, clock: .continuous)
                return nil
            }
            defer { group.cancelAll() }
            return try await group.next() ?? nil
        }
    }

    @concurrent
    func saveVerified(_ password: SecurePassword, label: String) async throws {
        try Task.checkCancellation()
        let entry = try password.withBytes { try save(password: String(decoding: $0, as: UTF8.self), label: label) }
        try recordHit(id: entry.id)
    }
}
