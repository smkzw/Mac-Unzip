import ArchiveKit
import Observation
import Synchronization
import XCTest
@testable import MacUnzip

final class PasswordBookTests: XCTestCase {
    func testDefaultsCRUDOrderingObservationAndRedaction() throws {
        let book = PasswordBookStore()
        guard book.usesMemoryBackend else { return XCTFail("XCTest must never access the Keychain") }
        XCTAssertEqual(book.maxCandidates, 12)
        XCTAssertEqual(book.timeBudget, 4)
        XCTAssertThrowsError(try book.save(password: "", label: "invalid"))
        let secret = UUID().uuidString
        let a = try book.save(password: secret, label: "a")
        let b = try book.save(password: UUID().uuidString, label: "b")
        XCTAssertEqual(book.entries().map(\.id), [b.id, a.id])
        let changed = Mutex(false)
        withObservationTracking { _ = book.entries() } onChange: { changed.withLock { $0 = true } }
        let date = Date(timeIntervalSince1970: 1234)
        try book.recordHit(id: a.id, at: date)
        XCTAssertTrue(changed.withLock { $0 })
        XCTAssertEqual(book.entries().first?.lastHitAt, date)
        let duplicate = try book.save(password: secret, label: "merged")
        XCTAssertEqual(duplicate.id, a.id)
        XCTAssertEqual(duplicate.createdAt, a.createdAt)
        XCTAssertEqual(book.entries().count, 2)
        XCTAssertEqual(book.entries().first?.label, "merged")
        try book.updateLabel(id: a.id, label: "renamed")
        XCTAssertTrue(try book.password(for: a.id) == secret)
        let candidates = book.orderedCandidates(limit: 1)
        XCTAssertEqual(candidates.map(\.entry.label), ["renamed"])
        XCTAssertEqual(String(reflecting: candidates), "[<redacted>]")
        XCTAssertTrue(book.orderedCandidates(limit: -1).isEmpty)
        try book.delete(id: a.id)
        XCTAssertNil(try book.password(for: a.id))
        XCTAssertThrowsError(try book.updateLabel(id: a.id, label: "deleted"))
        XCTAssertEqual(book.entries(), [b])
    }

    /// Counts actual reads without ever retaining a test secret in diagnostics.
    private struct CountingBackend: PasswordStorageBackend, Redacted {
        let reads: AtomicReads
        var memory = InMemoryPasswordStorageBackend()
        func entries() -> [PasswordBookEntry] { memory.entries() }
        func password(for id: UUID) -> String? {
            reads.count.withLock { $0 += 1 }
            return memory.password(for: id)
        }
        mutating func add(_ entry: PasswordBookEntry, password: String) { memory.add(entry, password: password) }
        mutating func update(_ entry: PasswordBookEntry) throws { try memory.update(entry) }
        mutating func delete(id: UUID) throws { try memory.delete(id: id) }
    }

    private final class AtomicReads: Sendable {
        let count = Mutex(0)
        var value: Int { count.withLock { $0 } }
    }

    @MainActor
    func testCancelDuringKDFAndStopOnDamagedZIP() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = ArchiveEngine(configuration: .ephemeral)
        let file = root.appendingPathComponent("sample")
        try Data("data".utf8).write(to: file)
        let reads = AtomicReads()
        var backend = CountingBackend(reads: reads)
        for _ in 0..<12 {
            backend.add(PasswordBookEntry(id: UUID(), label: "", createdAt: Date()), password: UUID().uuidString)
        }
        let book = PasswordBookStore(backend: backend)
        let app = AppModel(engine: engine, passwordBook: book)
        var request = CreationRequest(folder: root, name: "protected", format: .sevenZip, inputs: [file])
        request.password = SecurePassword(UUID().uuidString)
        let hidden = try await engine.create(request).archives[0]
        let queue = ExtractionQueue(urls: [hidden], in: app)
        queue.start()
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while reads.value == 0 && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        queue.cancel()
        while queue.isRunning && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertEqual(queue.jobs.first?.state, .cancelled)
        XCTAssertEqual(reads.value, 1)
        XCTAssertTrue(book.entries().allSatisfy { $0.lastHitAt == nil })

        let session = DocumentSession(url: hidden, in: app)
        while reads.value < 2 && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertTrue(session.busy)
        session.cancel()
        if case .failed = session.phase { } else { XCTFail("cancelled tab must leave loading") }
        XCTAssertFalse(session.busy)
        session.close()

        request.format = .zip
        let zip = try await engine.create(request).archives[0]
        var bytes = try Data(contentsOf: zip)
        bytes[0] = 0 // Keep the central directory, invalidate the local header.
        try bytes.write(to: zip)
        do {
            _ = try await book.open(zip, engine: engine, password: nil)
            XCTFail("damaged content must stop automatic unlocking")
        } catch ArchiveError.corrupted { }
        XCTAssertEqual(reads.value, 3)
    }

    @MainActor
    func testPasswordAddedAfterListingUnlocksFirstExtraction() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppModel(engine: ArchiveEngine(configuration: .ephemeral))
        let input = root.appendingPathComponent("file")
        try Data([1, 2]).write(to: input)
        var request = CreationRequest(folder: root, name: "archive", format: .zip, inputs: [input])
        let secret = UUID().uuidString
        request.password = SecurePassword(secret)
        let url = try await app.engine.create(request).archives[0]
        let session = DocumentSession(url: url, in: app)
        defer { session.close() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !session.isReady && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(session.canDragOut)
        try app.passwordBook.save(password: secret, label: "added")
        let dest = root.appendingPathComponent("out")
        session.extract(to: .newFolder(dest), overrides: ExtractionOverrides(folderPolicy: .automaticSmart, revealAfterExtraction: false))
        while session.lastExtractionReport == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(session.lock)
        XCTAssertEqual(session.autoUnlockedLabel, "added")
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("file")), Data([1, 2]))
    }
}
