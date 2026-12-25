import XCTest
@testable import ArchiveKit

/// Everything that goes through the external 7-Zip engine: 7z, and ZIP with a
/// method the native reader lacks.
final class SevenZipTests: EngineTestCase {
    private func sevenZip(_ arguments: [String], in directory: URL? = nil) async throws {
        let result = try await SevenZip.run(.init(arguments: arguments, directory: directory))
        XCTAssertEqual(result.exitCode, 0, (arguments.joined(separator: " ") + "\n" + result.stderr))
    }

    /// 1.3.1 could not extract any 7z that holds folders or a password.
    func testSevenZWithFoldersExtractsCompletely() async throws {
        try Fixture.requireSevenZip()
        let source = try Fixture.folder("source", in: root)
        let expected = try Fixture.makeManyFiles(in: source, count: 300, folders: 12)

        let opened = try await engine.open(try await makeArchive(.sevenZip, inputs: [source]).archives[0])
        XCTAssertEqual(opened.info.format, .sevenZip)
        XCTAssertEqual(opened.info.fileCount, expected.count)
        // The folder the archive was made from is an entry of its own.
        XCTAssertEqual(opened.info.directoryCount, 12)
        XCTAssertTrue(opened.info.isEditable)

        let outcome = try await extract(opened)
        XCTAssertEqual(outcome.report.files, expected.count)
        XCTAssertEqual(outcome.report.problems, [])
        Fixture.assertTree(expected, in: outcome.destination, under: "source")
        XCTAssertEqual(Fixture.contents(outcome.destination).filter { !$0.contains("file-") }.count, 12)
    }

    func testEncryptedSevenZHidesItsNamesUntilUnlocked() async throws {
        try Fixture.requireSevenZip()
        let source = try Fixture.folder("secret", in: root)
        let expected = try Fixture.makeManyFiles(in: source, count: 20, folders: 2)
        let archive = try await makeArchive(.sevenZip, inputs: [source], password: "秘密-7z").archives[0]

        await assertThrows(.passwordRequired) { try await self.engine.open(archive) }
        await assertThrows(.wrongPassword) { try await self.engine.open(archive, password: SecurePassword("not-it")) }

        let unlocked = try await engine.open(archive, password: SecurePassword("秘密-7z"))
        XCTAssertTrue(unlocked.info.hasEncryptedHeaders)
        XCTAssertEqual(unlocked.info.encryptedCount, expected.count)
        XCTAssertEqual(unlocked.info.entries.count, expected.count + 2)
        let outcome = try await extract(unlocked)
        XCTAssertEqual(outcome.report.problems, [])
        Fixture.assertTree(expected, in: outcome.destination, under: "secret")

        // Ids are the same before and after unlocking, so a selection survives it.
        let listed = try await unlocked.reopened(password: SecurePassword("秘密-7z"))
        XCTAssertEqual(listed.info.entries.map(\.id), unlocked.info.entries.map(\.id))
    }

    func testAnEscapingNameNeverLeavesTheDestination() async throws {
        try Fixture.requireSevenZip()
        let source = try Fixture.folder("source", in: root)
        let expected = try Fixture.makeManyFiles(in: source, count: 6, folders: 2)
        // 7-Zip renames an entry to any name, `..` included.
        let archive = root.appendingPathComponent("evil.7z")
        try await sevenZip(["a", "-bso0", "-bsp0", archive.path, "."], in: source)
        try await sevenZip(["rn", "-bso0", "-bsp0", archive.path, "file-0.txt", "../escape.txt"])

        let opened = try await engine.open(archive)
        XCTAssertEqual(opened.info.unsafeCount, 1)
        let outcome = try await extract(opened)
        XCTAssertEqual(outcome.report.skippedUnsafe, 1)
        XCTAssertEqual(outcome.report.problems, [])
        XCTAssertEqual(outcome.report.files, expected.count - 1)
        XCTAssertFalse(Fixture.exists(file("escape.txt")), "7-Zip writes `..` names next to its output folder unless told to skip them")
        XCTAssertEqual(leftovers(), [])
        Fixture.assertTree(expected.filter { !$0.key.hasPrefix("file-0") }, in: outcome.destination)
    }

    func testLinksAreMadeOnlyWhenTheyStayInside() async throws {
        try Fixture.requireSevenZip()
        let source = try Fixture.folder("links", in: root)
        try Data("here".utf8).write(to: source.appendingPathComponent("target.txt"))
        _ = try Fixture.folder("sub", in: source)
        for (name, target) in [("link-in", "target.txt"), ("sub/link-up", "../target.txt"), ("link-out", "../../elsewhere"), ("link-abs", "/etc/hosts")] {
            try FileManager.default.createSymbolicLink(atPath: source.appendingPathComponent(name).path, withDestinationPath: target)
        }
        let opened = try await engine.open(try await makeArchive(.sevenZip, inputs: [source]).archives[0])
        XCTAssertEqual(opened.info.symlinkCount, 4)

        let outcome = try await extract(opened)
        let base = outcome.destination.appendingPathComponent("links")
        XCTAssertEqual(outcome.report.skippedLinks, 2)
        XCTAssertEqual(outcome.report.files, 1)
        XCTAssertEqual(Fixture.linkTarget(of: base.appendingPathComponent("link-in")), "target.txt")
        XCTAssertEqual(Fixture.linkTarget(of: base.appendingPathComponent("sub/link-up")), "../target.txt")
        XCTAssertEqual(try Fixture.text(at: base.appendingPathComponent("link-in")), "here")
        XCTAssertFalse(Fixture.exists(base.appendingPathComponent("link-out")))
        XCTAssertFalse(Fixture.exists(base.appendingPathComponent("link-abs")))
    }

    func testCaseCollisionsThroughSevenZipAreNeverLost() async throws {
        try Fixture.requireSevenZip()
        let first = try Fixture.folder("first", in: root)
        let second = try Fixture.folder("second", in: root)
        try Data("upper".utf8).write(to: first.appendingPathComponent("A.txt"))
        try Data("lower".utf8).write(to: second.appendingPathComponent("a.txt"))
        let archive = try await makeArchive(.sevenZip, inputs: [first, second]).archives[0]
        try await sevenZip(["rn", "-bso0", "-bsp0", archive.path, "second/a.txt", "first/a.txt"])

        let outcome = try await extract(try await engine.open(archive))
        XCTAssertEqual(outcome.report.problems, [])
        XCTAssertEqual(outcome.report.files, 2)
        let names = Fixture.files(outcome.destination.appendingPathComponent("first"))
        XCTAssertEqual(names.count, 2)
        XCTAssertEqual(Set(names.map { try? Fixture.text(at: outcome.destination.appendingPathComponent("first").appendingPathComponent($0)) }), ["upper", "lower"])
    }

    func testASelectionExtractsExactlyThoseEntries() async throws {
        try Fixture.requireSevenZip()
        let source = try Fixture.folder("source", in: root)
        let expected = try Fixture.makeManyFiles(in: source, count: 20, folders: 3)
        let opened = try await engine.open(try await makeArchive(.sevenZip, inputs: [source]).archives[0])
        // The archive keeps the folder it was made from, so every name sits below `source`.
        let wanted = ["file-3.txt", "dir-1/file-4.txt", "dir-2/file-5.txt"].map { "source/" + $0 }
        let selection = Set(wanted.map { name in opened.info.entries.first { $0.path == name }!.id })

        let outcome = try await extract(opened, selection: selection)
        XCTAssertEqual(Fixture.files(outcome.destination), wanted.sorted())
        XCTAssertEqual(outcome.report.files, 3)
        for name in wanted {
            XCTAssertEqual(try Fixture.text(at: outcome.destination.appendingPathComponent(name)), expected[String(name.dropFirst("source/".count))])
        }
    }

    func testADamagedMemberIsReportedNotPassedOver() async throws {
        try Fixture.requireSevenZip()
        let source = try Fixture.folder("source", in: root)
        let first = Data((0..<200_000).map { _ in UInt8.random(in: 0...255) })
        let second = Data((0..<2_000).map { _ in UInt8.random(in: 0...255) })
        try first.write(to: source.appendingPathComponent("a.bin"))
        try second.write(to: source.appendingPathComponent("b.bin"))
        let archive = root.appendingPathComponent("stored.7z")
        try await sevenZip(["a", "-mx=0", "-bso0", "-bsp0", archive.path, "a.bin", "b.bin"], in: source)
        var bytes = [UInt8](try Data(contentsOf: archive))
        bytes[32 + 1_000] ^= 0xFF  // `-mx=0` keeps the first file's bytes right behind the 32-byte start header
        try Data(bytes).write(to: archive)

        let outcome = try await extract(try await engine.open(archive))
        XCTAssertFalse(outcome.report.isComplete)
        XCTAssertEqual(outcome.report.problems.map(\.path), ["a.bin"])
        XCTAssertEqual(try Data(contentsOf: outcome.destination.appendingPathComponent("b.bin")), second)
    }

    func testUnsupportedRetryPreservesAlreadyExtractedCaseCollision() async throws {
        try Fixture.requireSevenZip()
        let data = Data("fallback".utf8)
        let opened = try await open(Fixture.zip([
            .text("A.txt", "native"),
            Fixture.ZipMember(name: Array("a.txt".utf8), data: data, method: 9, packed: Fixture.storedDeflate(data)),
        ]), "mixed-case.zip")
        let outcome = try await extract(opened)
        XCTAssertEqual(outcome.report.files, 2)
        XCTAssertEqual(outcome.report.problems, [])
        let contents = try Fixture.files(outcome.destination).map { try Fixture.text(at: outcome.destination.appendingPathComponent($0)) }
        XCTAssertEqual(Set(contents), ["native", "fallback"])
    }

    func testAMethodTheNativeReaderLacksIsReadThroughSevenZip() async throws {
        try Fixture.requireSevenZip()
        let payload = Data("deflate64 payload\n".utf8)
        let opened = try await open(Fixture.zip([
            Fixture.ZipMember(name: Array("payload.txt".utf8), data: payload, method: 9, packed: Fixture.storedDeflate(payload)),
            .text("plain.txt", "stored"),
            Fixture.ZipMember(name: Array("../escape.txt".utf8), data: Data("no".utf8), method: 9, packed: Fixture.storedDeflate(Data("no".utf8))),
        ]), "d64.zip")

        let target = opened.info.entries.first { $0.path == "payload.txt" }!
        try await opened.write(target, to: file("written.txt"))
        XCTAssertEqual(try Data(contentsOf: file("written.txt")), payload)
        let selected = try await extract(opened, to: "selected", selection: [target.id])
        XCTAssertEqual(Fixture.files(selected.destination), ["payload.txt"])
        let outcome = try await extract(opened)
        XCTAssertEqual(outcome.report.problems, [])
        XCTAssertEqual(outcome.report.files, 2)
        XCTAssertEqual(Fixture.files(outcome.destination), ["payload.txt", "plain.txt"])
        XCTAssertEqual(try Fixture.text(at: outcome.destination.appendingPathComponent("payload.txt")), "deflate64 payload\n")
        XCTAssertEqual(try Fixture.text(at: outcome.destination.appendingPathComponent("plain.txt")), "stored")
        XCTAssertFalse(Fixture.exists(file("escape.txt")))
    }

    func testOnlyExplicitListingDiagnosticsCountAsDamage() throws {
        func parse(_ lines: String) throws -> SevenZipListing {
            try XCTUnwrap(SevenZipListingParser.parse(Data("--\n\(lines)\n----------\n".utf8)))
        }
        XCTAssertNil(try parse("Type = Dmg\nComment = \n{\nAPFS\n}\n----").damage)
        XCTAssertEqual(try parse("Type = zip\nWarnings:\nThere are data after the end of archive").damage,
                       "There are data after the end of archive")
        let rar = try parse("Type = Rar5\nPhysical Size = 112640\nTotal Physical Size = 200697\nVolumes = 2")
        XCTAssertEqual(rar.totalPhysicalSize, 200697)
        XCTAssertNil(rar.damage)
        XCTAssertEqual(try parse("Type = Rar5\nERROR = Missing volume : x.part2.rar").missingVolume, "x.part2.rar")
    }

    func testFakeArchiveAndMissingVolumeHaveDistinctErrors() async throws {
        try Fixture.requireSevenZip()
        await assertThrows(.unsupportedFormat) { try await self.open(Data("not an archive".utf8), "fake.zip") }
        await assertThrows(.io("file not found")) { try await self.engine.open(self.file("missing.zip")) }
        XCTAssertEqual(SevenZip.problemLines("ERROR: /tmp/f.zip : /tmp/f.zip\nIs not archive"), ["Is not archive"])
        for name in ["set.part01.rar", "set.7z.001"] {
            for reason in ["Unexpected end of archive", "Cannot find the next file"] {
                let result = SevenZip.Result(exitCode: 2, stdout: Data(), stderr: "Cannot open the file as [7z] archive\n" + reason)
                XCTAssertThrowsError(try SevenZip.outcome(result, password: nil, url: file(name), allowPartial: true)) {
                    XCTAssertEqual($0 as? ArchiveError, .missingVolume("next volume"))
                }
            }
        }
    }
}
