import XCTest
@testable import ArchiveKit

/// The ZIP fixtures were written by Info-ZIP and carry real ZipCrypto
/// entries. `legacy-…` is the awkward one: its check byte accepts `wrong-87`,
/// which then decrypts to garbage.
final class EncryptionTests: EngineTestCase {
    private func fixture(_ name: String, _ ext: String) throws -> URL {
        guard let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "ZipCrypto") else {
            throw XCTSkip("fixture \(name).\(ext) is missing from the test bundle")
        }
        return url
    }

    private func expected(_ name: String) throws -> Data {
        try Data(contentsOf: fixture(name, "txt"))
    }

    private func checkZipCrypto(_ archive: String, password: String, expectation: String) async throws {
        let url = try fixture(archive, "zip")
        let locked = try await engine.open(url)
        XCTAssertEqual(locked.info.encryptedCount, 1)
        XCTAssertFalse(locked.info.hasEncryptedHeaders)
        await assertThrows(.passwordRequired) { try await locked.read(locked.info.entries[0]) }
        await assertThrows(.passwordRequired) { try await self.extract(locked) }

        let wrong = try await locked.reopened(password: SecurePassword("not-the-password"))
        await assertThrows(.wrongPassword) { try await wrong.read(wrong.info.entries[0]) }
        await assertThrows(.wrongPassword) { try await self.extract(wrong) }
        XCTAssertFalse(Fixture.exists(self.file("out")))

        let right = try await locked.reopened(password: SecurePassword(password))
        let entry = right.info.entries[0]
        let read = try await right.read(entry)
        XCTAssertEqual(read, try expected(expectation))
        let outcome = try await extract(right)
        XCTAssertEqual(outcome.report.problems, [])
        XCTAssertEqual(try Data(contentsOf: outcome.destination.appendingPathComponent(entry.path)), try expected(expectation))
    }

    func testZipCryptoDeflate() async throws {
        try await checkZipCrypto("infozip-password-macunzip-test-123", password: "macunzip-test-123", expectation: "EXPECTED_secret")
    }

    func testZipCryptoStore() async throws {
        try await checkZipCrypto("infozip-store-password-macunzip-test-123", password: "macunzip-test-123", expectation: "EXPECTED_store_secret")
    }

    func testAWrongPasswordThatPassesTheCheckByteIsStillCaught() async throws {
        try await checkZipCrypto("legacy-macunzip-verify1-last-byte", password: "legacy-pass", expectation: "EXPECTED_legacy")

        // Deterministic: this password clears the one-byte check and used to yield a garbage file.
        let archive = try fixture("legacy-macunzip-verify1-last-byte", "zip")
        let opened = try await engine.open(archive, password: SecurePassword("wrong-87"))
        await assertThrows(.wrongPassword) { try await opened.read(opened.info.entries[0]) }
        await assertThrows(.wrongPassword) { try await opened.write(opened.info.entries[0], to: self.file("wrong.txt")) }
        XCTAssertFalse(Fixture.exists(file("wrong.txt")))
        await assertThrows(.wrongPassword) { try await self.extract(opened, to: "never") }
        XCTAssertFalse(Fixture.exists(file("never")))
        XCTAssertEqual(leftovers(), [])
    }
}
