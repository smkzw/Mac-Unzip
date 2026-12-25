import XCTest
@testable import ArchiveKit

final class CacheAndBudgetTests: EngineTestCase {
    private var cacheDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        cacheDirectory = try Fixture.folder("cache", in: root)
        engine = ArchiveEngine(configuration: EngineConfiguration(cacheDirectory: cacheDirectory, journalDirectory: nil))
    }

    private func records() -> [URL] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey]
        let enumerator = FileManager.default.enumerator(at: cacheDirectory, includingPropertiesForKeys: Array(keys))
        return (enumerator?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "idx" }
    }

    private func makeCompressedTar() async throws -> (archive: URL, expected: [String: String]) {
        let source = try Fixture.folder("source", in: root)
        let expected = try Fixture.makeManyFiles(in: source, count: 50, folders: 3)
        return (try await makeArchive(.tarGzip, inputs: [source]).archives[0], expected)
    }

    func testACompressedTarIsListedOnce() async throws {
        let (archive, expected) = try await makeCompressedTar()
        let first = try await engine.open(archive)
        XCTAssertFalse(first.info.fromCache)
        XCTAssertEqual(records().count, 1)

        let second = try await engine.open(archive)
        XCTAssertTrue(second.info.fromCache)
        XCTAssertEqual(second.info.formatName, first.info.formatName)
        XCTAssertEqual(second.info.maximumDepth, first.info.maximumDepth)
        XCTAssertEqual(second.info.entries, first.info.entries)
        // The remembered listing still finds every byte.
        let outcome = try await extract(second)
        XCTAssertEqual(outcome.report.problems, [])
        Fixture.assertTree(expected, in: outcome.destination, under: "source")
        let document = first.info.entries.first { $0.isRegularFile }!
        let fromMemory = try await first.read(document)
        let fromCache = try await second.read(second.info.entries[document.id])
        XCTAssertEqual(fromCache, fromMemory)
    }

    func testASevenZIsListedOnce() async throws {
        try Fixture.requireSevenZip()
        let source = try Fixture.folder("source", in: root)
        let expected = try Fixture.makeManyFiles(in: source, count: 50, folders: 3)
        let archive = try await makeArchive(.sevenZip, inputs: [source]).archives[0]

        let first = try await engine.open(archive)
        let second = try await engine.open(archive)
        XCTAssertTrue(second.info.fromCache)
        XCTAssertEqual(second.info.format, .sevenZip)
        XCTAssertEqual(second.info.entries, first.info.entries)
        Fixture.assertTree(expected, in: try await extract(second).destination, under: "source")
    }

    func testAChangedArchiveIsListedAgain() async throws {
        let (archive, _) = try await makeCompressedTar()
        let before = try await engine.open(archive)
        XCTAssertFalse(before.info.fromCache)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: archive.path)
        let after = try await engine.open(archive)
        XCTAssertFalse(after.info.fromCache)
    }

    func testADamagedRecordIsDiscarded() async throws {
        let (archive, _) = try await makeCompressedTar()
        let first = try await engine.open(archive)
        guard let record = records().first else { return XCTFail("nothing was cached") }
        var bytes = [UInt8](try Data(contentsOf: record))
        bytes[bytes.count / 2] ^= 0xFF
        try Data(bytes).write(to: record)

        let again = try await engine.open(archive)
        XCTAssertFalse(again.info.fromCache)
        XCTAssertEqual(again.info.entries, first.info.entries)
    }

    func testEncryptedFileNamesAreNeverWrittenToDisk() async throws {
        try Fixture.requireSevenZip()
        let source = try Fixture.folder("secret", in: root)
        _ = try Fixture.makeManyFiles(in: source, count: 5, folders: 1)
        let archive = try await makeArchive(.sevenZip, inputs: [source], password: "hidden").archives[0]
        _ = try await engine.open(archive, password: SecurePassword("hidden"))
        XCTAssertEqual(records(), [])
    }

    func testAHighlyCompressedArchiveWaitsForConsent() async throws {
        let zeros = file("zeros.bin")
        try Data(count: 8 << 20).write(to: zeros)
        let archive = try await makeArchive(.tarGzip, inputs: [zeros]).archives[0]
        XCTAssertLessThan(try FileVersion(archive).size, 1 << 20)
        let opened = try await engine.open(archive)

        await assertThrows(.resourceLimit("compressionRatio")) { try await self.extract(opened) }
        XCTAssertEqual(leftovers(), [])
        var options = ExtractOptions()
        options.overrideLimits = true
        let outcome = try await extract(opened, options: options)
        XCTAssertEqual(outcome.report.files, 1)
        XCTAssertEqual(try Data(contentsOf: outcome.destination.appendingPathComponent("zeros.bin")).count, 8 << 20)
    }

    func testCachedTruncatedZipKeepsDamage() async throws {
        try Fixture.requireSevenZip()
        let whole = Fixture.zip([.text("a.txt", "abcdef"), .text("b.txt", "ghijkl")])
        let opened = try await open(whole.prefix(70), "cut.zip")
        XCTAssertEqual(opened.info.warning, "Unexpected end of archive")
        let cached = try await engine.open(opened.url)
        XCTAssertTrue(cached.info.fromCache)
        XCTAssertEqual(cached.info.warning, opened.info.warning)
    }
}
