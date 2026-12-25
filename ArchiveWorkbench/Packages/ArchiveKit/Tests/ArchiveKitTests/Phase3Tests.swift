import XCTest
import Security
@testable import ArchiveKit

final class Phase3Tests: EngineTestCase {
    func testZIP64LocatorBeyondFourGiBAndInvalidOffsets() throws {
        let original = Fixture.zip([.text("a.txt", "a")])
        let bytes = [UInt8](original)
        let eocd = bytes.count - 22
        let central = Int(bytes.u32(eocd + 16))
        let url = file("sparse.zip")
        try original.prefix(central).write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        let directoryOffset: UInt64 = (1 << 32) + 4096
        try handle.seek(toOffset: directoryOffset)
        try handle.write(contentsOf: original[central..<eocd])
        let recordOffset = directoryOffset + UInt64(eocd - central)
        func little<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        var record = little(UInt32(0x06064B50)) + little(UInt64(44))
        record += little(UInt16(45)) + little(UInt16(45)) + little(UInt32(0)) + little(UInt32(0))
        record += little(UInt64(1)) + little(UInt64(1)) + little(UInt64(eocd - central)) + little(directoryOffset)
        try handle.write(contentsOf: record)
        let locatorOffset = try handle.offset()
        try handle.write(contentsOf: little(UInt32(0x07064B50)) + little(UInt32(0)) + little(recordOffset) + little(UInt32(1)))
        var end = Data(original.suffix(22))
        end.replaceSubrange(16..<20, with: little(UInt32.max))
        try handle.write(contentsOf: end)
        XCTAssertEqual(try ZipArchive(url: url, version: FileVersion(url)).rawEntries.count, 1)
        for invalid in [UInt64.max, recordOffset + 1000] {
            try handle.seek(toOffset: locatorOffset + 8)
            try handle.write(contentsOf: little(invalid))
            XCTAssertThrowsError(try ZipArchive(url: url, version: FileVersion(url)))
        }
    }

    func testNativeOnlySevenZipListingAndEncryptedFallback() async throws {
        try Fixture.requireSevenZip()
        let input = try Fixture.write(Data("preview".utf8), named: "sample.txt", in: root)
        var config = EngineConfiguration.ephemeral
        config.allowsExternalTools = false
        let native = ArchiveEngine(configuration: config)
        let plain = try await makeArchive(.sevenZip, inputs: [input]).archives[0]
        let opened = try await native.open(plain)
        XCTAssertEqual(opened.info.entries.map(\.path), ["sample.txt"])
        for hidesNames in [true, false] {
            let encrypted = try await makeArchive(.sevenZip, name: "encrypted-\(hidesNames)", inputs: [input], password: "test", hidesNames: hidesNames).archives[0]
            if hidesNames {
                do { _ = try await native.open(encrypted); XCTFail("Hidden names must stay private") }
                catch { XCTAssertTrue(error is ArchiveError) }
            } else {
                let visible = try await native.open(encrypted)
                XCTAssertEqual(visible.info.entries.map(\.path), ["sample.txt"])
                XCTAssertTrue(visible.info.needsPassword)
            }
        }
    }

    func testNativeOnlyRARFixture() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "native-preview", withExtension: "rar", subdirectory: "Compressed"))
        var config = EngineConfiguration.ephemeral
        config.allowsExternalTools = false
        let opened = try await ArchiveEngine(configuration: config).open(url)
        XCTAssertFalse(opened.info.entries.isEmpty)
        print("Native-only RAR listing: \(opened.info.entries.map(\.path))")
    }

    func testStreamBudgetStopsChildAndConcurrentRunners() async throws {
        try Fixture.requireSevenZip()
        let payload = try Fixture.write(Data(repeating: 65, count: 16 << 20), named: "large.txt", in: root)
        let archive = try await makeArchive(.sevenZip, inputs: [payload]).archives[0]
        let start = ContinuousClock.now
        await assertThrows(.resourceLimit("test budget")) {
            try await SevenZip.stream(archive, entry: "large.txt", password: nil) { _ in
                throw ArchiveError.resourceLimit("test budget")
            }
        }
        XCTAssertLessThan(start.duration(to: .now), .seconds(5))
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<20 { group.addTask {
                let result = try await SevenZip.run(.init(arguments: ["i"]))
                XCTAssertEqual(result.exitCode, 0)
            } }
            try await group.waitForAll()
        }
    }

    func testDeveloperSignaturePolicy() {
        let valid: [String: Any] = [kSecCodeInfoTeamIdentifier as String: "TEAM", kSecCodeInfoFlags as String: NSNumber(value: 0x10000)]
        XCTAssertTrue(SevenZip.acceptsValidatedSignature(valid, team: "TEAM"))
        XCTAssertFalse(SevenZip.acceptsValidatedSignature(valid, team: "OTHER"))
        XCTAssertFalse(SevenZip.acceptsValidatedSignature(valid, team: ""))
        XCTAssertFalse(SevenZip.acceptsValidatedSignature(nil, team: "TEAM"))
        XCTAssertFalse(SevenZip.acceptsValidatedSignature([kSecCodeInfoTeamIdentifier as String: "TEAM", kSecCodeInfoFlags as String: 0], team: "TEAM"))
    }

    func testAdHocHostDoesNotSelectDeveloperIDMode() throws {
        XCTAssertNil(SevenZip.developerTeam(at: Bundle.main.bundleURL))
        XCTAssertNil(SevenZip.developerTeam(at: file("missing")))
        try Fixture.requireSevenZip()
        let executable = try SevenZip.executable()
        XCTAssertTrue(SevenZip.verify(executable))
        let modified = file("modified-7zz")
        var bytes = try Data(contentsOf: executable)
        bytes.append(0)
        try bytes.write(to: modified)
        XCTAssertFalse(SevenZip.verify(modified))
    }

    func testEncryptedMixedDamageReportsCorruption() async throws {
        let inputs = try (0..<4).map { try Fixture.write(Data(repeating: UInt8(65 + $0), count: 1024), named: "\($0).txt", in: root) }
        let url = try await makeArchive(.zip, inputs: inputs, password: "test", encryption: .zipCrypto, level: 0).archives[0]
        let zip = try ZipArchive(url: url, version: FileVersion(url))
        var bytes = [UInt8](try Data(contentsOf: url))
        let offset = Int(zip.rawEntries[0].localHeaderOffset)
        let payload = offset + 30 + Int(bytes.u16(offset + 26)) + Int(bytes.u16(offset + 28))
        bytes[payload + 100] ^= 1
        try Data(bytes).write(to: url)
        let opened = try await engine.open(url, password: SecurePassword("test"))
        let problems = try await opened.verify()
        XCTAssertEqual(problems.count, 1)
    }
}
