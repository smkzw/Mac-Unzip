import XCTest
@testable import ArchiveKit

final class CreateAndEditTests: EngineTestCase {
    private var source: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        source = try Fixture.makeTree(in: root.appendingPathComponent("source", isDirectory: true))
    }

    private func made() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: file("made").path).sorted()
    }

    private func id(_ path: String, in archive: OpenArchive) -> Int {
        archive.info.entries.first { $0.path == path }!.id
    }

    // MARK: Creating

    func testBareDotUnderscoreIsContentAndExcludedOnlyInputsFail() async throws {
        _ = try Fixture.folder("made", in: root)
        let data = Data("two chars".utf8)
        let bare = try Fixture.write(data, named: "._", in: root)
        let sidecar = try Fixture.write(data, named: "._x", in: root)
        let normal = try Fixture.write(data, named: "keep.txt", in: root)
        let literal = try Fixture.write(data, named: "keep?.txt", in: root)
        for format: CreationRequest.Format in [.zip, .sevenZip, .tar] {
            let before = try made()
            await assertThrows(.createRejected("all inputs excluded")) {
                _ = try await self.makeArchive(format, inputs: [sidecar])
            }
            XCTAssertEqual(try made(), before)
            for inputs in [[bare], [bare, normal, sidecar], [bare, literal, sidecar]] {
                let url = try await makeArchive(format, inputs: inputs).archives[0]
                let archive = try await engine.open(url)
                XCTAssertEqual(archive.info.entries.map(\.path).sorted(), inputs.filter { $0 != sidecar }.map(\.lastPathComponent).sorted())
                let entry = try XCTUnwrap(archive.info.entries.first { $0.path == "._" })
                let bytes = try await archive.read(entry)
                XCTAssertEqual(bytes, data)
            }
        }
    }

    func testEveryFormatRoundTripsWhatMatters() async throws {
        try Fixture.requireSevenZip()
        for format in CreationRequest.Format.allCases {
            let archive = try await makeArchive(format, inputs: [source]).archives[0]
            XCTAssertEqual(archive.lastPathComponent, "packed.\(format.fileExtension)")

            let opened = try await engine.open(archive)
            XCTAssertEqual(opened.info.fileCount, 3, format.rawValue)
            XCTAssertEqual(opened.info.entries.map(\.path).filter { $0.contains("DS_Store") }, [], format.rawValue)
            let outcome = try await extract(opened, to: "out-\(format.rawValue)")
            let label = format.rawValue
            XCTAssertEqual(outcome.report.problems, [], label)
            XCTAssertEqual(Fixture.contents(outcome.destination), Fixture.treeContents("source"), label)
            let base = outcome.destination.appendingPathComponent("source")
            XCTAssertEqual(Fixture.mode(of: base.appendingPathComponent("tools/run.sh")), 0o755, label)
            XCTAssertEqual(Fixture.linkTarget(of: base.appendingPathComponent("tools/current")), "../report.txt", label)
            XCTAssertEqual(try Fixture.text(at: base.appendingPathComponent("tools/current")), "body", label)
            XCTAssertEqual(try Fixture.text(at: base.appendingPathComponent("图片/风景.txt")), "风景", label)
            if !format.supportsPassword {
                // tar carries extended attributes as pax records; ZIP and 7z have no place for them.
                XCTAssertEqual(Fixture.attribute("com.apple.test.tag", at: base.appendingPathComponent("report.txt")), Fixture.tag, label)
            }
        }
    }

    func testStockMacToolsReadWhatWeCreate() async throws {
        try Fixture.requireSevenZip()
        for format in [CreationRequest.Format.tar, .tarGzip, .tarBzip2, .tarXZ] {
            let archive = try await makeArchive(format, inputs: [source]).archives[0]
            XCTAssertEqual(systemTool("/usr/bin/tar", ["-t", "-f", archive.path]), true, format.rawValue)
        }
        let plain = try await makeArchive(.zip, name: "plain", inputs: [source]).archives[0]
        XCTAssertEqual(systemTool("/usr/bin/unzip", ["-t", plain.path]), true)
        let legacy = try await makeArchive(
            .zip, name: "legacy", inputs: [source], password: "S3cret-pass", encryption: .zipCrypto
        ).archives[0]
        // unzip 6 predates AES: only the compatible cipher is checked here.
        XCTAssertEqual(systemTool("/usr/bin/unzip", ["-t", "-P", "S3cret-pass", legacy.path]), true)
    }

    func testEncryptedArchivesAreCreatedEncrypted() async throws {
        try Fixture.requireSevenZip()
        let aes = try await makeArchive(.zip, name: "aes", inputs: [source], password: "S3cret-pass").archives[0]
        let legacy = try await makeArchive(
            .zip, name: "legacy", inputs: [source], password: "S3cret-pass", encryption: .zipCrypto
        ).archives[0]
        let seven = try await makeArchive(.sevenZip, name: "seven", inputs: [source], password: "秘密-7z").archives[0]

        for (name, archive) in [("aes", aes), ("legacy", legacy)] {
            let locked = try await engine.open(archive)
            // The link is encrypted too, so every entry but the folders counts.
            XCTAssertEqual(locked.info.encryptedCount, locked.info.entries.filter { !$0.isDirectory }.count, name)
            await assertThrows(.passwordRequired) { try await self.extract(locked, to: "out") }
            let unlocked = try await locked.reopened(password: SecurePassword("S3cret-pass"))
            let outcome = try await extract(unlocked, to: "out-\(name)")
            XCTAssertEqual(outcome.report.problems, [])
            XCTAssertEqual(Fixture.contents(outcome.destination), Fixture.treeContents("source"))
        }

        await assertThrows(.passwordRequired) { _ = try await self.engine.open(seven) }
        let opened = try await engine.open(seven, password: SecurePassword("秘密-7z"))
        XCTAssertTrue(opened.info.hasEncryptedHeaders)
        XCTAssertEqual(opened.info.encryptedCount, opened.info.entries.filter { !$0.isDirectory }.count)
    }

    func testVerifyingAnEncryptedSevenZipNeedsThePassword() async throws {
        try Fixture.requireSevenZip()
        let archive = try await makeArchive(.sevenZip, name: "checked", inputs: [source], password: "top-secret").archives[0]
        let locked = try await engine.open(archive, password: SecurePassword("top-secret"))
        let verified = try await locked.verify()
        XCTAssertEqual(verified, [])
    }

    func testAZipPasswordMustBeASCII() async throws {
        try Fixture.requireSevenZip()
        await assertThrows(.createRejected("asciiPassword")) {
            _ = try await self.makeArchive(.zip, inputs: [self.source], password: "密码123")
        }
        // 7z takes any password.
        _ = try await makeArchive(.sevenZip, name: "any", inputs: [source], password: "密码123")
    }

    func testVolumesStayOneArchive() async throws {
        try Fixture.requireSevenZip()
        let payload = file("payload.bin")
        let bytes = Data((0..<2_500_000).map { _ in UInt8.random(in: 0...255) })
        try bytes.write(to: payload)

        for format in [CreationRequest.Format.sevenZip, .zip] {
            let result = try await makeArchive(format, name: "split", inputs: [payload], volumes: 1)
            XCTAssertEqual(result.archives.count, 3, format.rawValue)
            XCTAssertEqual(
                result.archives.map(\.lastPathComponent),
                (1...3).map { "split.\(format.fileExtension).\(String(format: "%03d", $0))" }, format.rawValue
            )
            let opened = try await engine.open(result.archives[0])
            XCTAssertEqual(opened.info.volumeCount, 3, format.rawValue)
            XCTAssertNil(opened.info.warning)
            XCTAssertEqual(opened.compressedSize, result.bytes)
            XCTAssertEqual(opened.info.compressedSize, try result.archives.map { try FileVersion($0).size }.reduce(0, +))
            XCTAssertEqual(opened.info.version, try FileVersion(result.archives[0]))
            XCTAssertEqual(Naming.stem(of: opened.info.fileName), "split")
            let outcome = try await extract(opened, to: "out-\(format.rawValue)")
            XCTAssertEqual(outcome.report.problems, [], format.rawValue)
            XCTAssertEqual(try Data(contentsOf: outcome.destination.appendingPathComponent("payload.bin")), bytes, format.rawValue)
            try FileManager.default.removeItem(at: result.archives[1])
            await assertThrows(.missingVolume("next volume")) { try await self.engine.open(result.archives[0]) }
        }
    }

    func testAnExistingArchiveIsNeverReplaced() async throws {
        try Fixture.requireSevenZip()
        let first = try await makeArchive(.zip, inputs: [source]).archives[0]
        let before = try Data(contentsOf: first)
        let second = try await makeArchive(.zip, inputs: [source]).archives[0]
        XCTAssertEqual(second.lastPathComponent, "packed 2.zip")
        XCTAssertEqual(try Data(contentsOf: first), before)
    }

    func testNothingIsCreatedFromNothing() async throws {
        await assertThrows(.createRejected("nothing to archive")) { _ = try await self.makeArchive(.tar, inputs: []) }
        await assertThrows(.createRejected("missing input ghost")) { _ = try await self.makeArchive(.tar, inputs: [self.file("ghost")]) }
        XCTAssertEqual(try made(), [])
    }

    // MARK: Editing

    private func editableArchive() async throws -> OpenArchive {
        try Fixture.requireSevenZip()
        let folder = try Fixture.folder("edit-source", in: root)
        let docs = try Fixture.folder("docs", in: folder)
        for (path, text) in [("a.txt", "A"), ("b.txt", "B"), ("docs/x.txt", "X"), ("docs/y.txt", "Y")] {
            try Data(text.utf8).write(to: folder.appendingPathComponent(path))
        }
        let archive = try await makeArchive(.zip, name: "edit", inputs: [
            folder.appendingPathComponent("a.txt"), folder.appendingPathComponent("b.txt"), docs,
        ]).archives[0]
        return try await engine.open(archive)
    }

    func testDeletingRenamingAndAdding() async throws {
        var opened = try await editableArchive()
        XCTAssertTrue(opened.info.isEditable)
        let extra = file("new.txt")
        try Data("NEW".utf8).write(to: extra)

        opened = try await opened.apply(EditPlan([
            .delete([id("b.txt", in: opened)]),
            .rename(id: id("docs", in: opened), to: "archive"),
            .add([extra], to: "archive"),
        ]))
        XCTAssertEqual(opened.info.entries.map(\.path).sorted(), ["a.txt", "archive", "archive/new.txt", "archive/x.txt", "archive/y.txt"])

        let outcome = try await extract(opened, to: "out")
        XCTAssertEqual(outcome.report.problems, [])
        XCTAssertEqual(Fixture.contents(outcome.destination), ["a.txt", "archive", "archive/new.txt", "archive/x.txt", "archive/y.txt"])
        XCTAssertEqual(try Fixture.text(at: outcome.destination.appendingPathComponent("archive/new.txt")), "NEW")
        XCTAssertEqual(try Fixture.text(at: outcome.destination.appendingPathComponent("archive/x.txt")), "X")
        XCTAssertEqual(try made(), ["edit.zip"])
    }

    func testEditingAnEncryptedArchiveKeepsItEncrypted() async throws {
        try Fixture.requireSevenZip()
        let archive = try await makeArchive(.sevenZip, name: "vault", inputs: [source], password: "top-secret").archives[0]
        let opened = try await engine.open(archive, password: SecurePassword("top-secret"))
        let extra = file("added.txt")
        try Data("ADDED".utf8).write(to: extra)

        let edited = try await opened.apply(EditPlan([.add([extra], to: "")]))
        XCTAssertTrue(edited.info.hasEncryptedHeaders)
        XCTAssertEqual(edited.info.encryptedCount, edited.info.entries.filter { !$0.isDirectory }.count)
        await assertThrows(.passwordRequired) { _ = try await self.engine.open(archive) }
        XCTAssertEqual(try made(), ["vault.7z"])
    }

    func testRenameAcceptsOnlyALeafAndKeepsOriginalParent() async throws {
        let opened = try await editableArchive()
        let item = id("docs/x.txt", in: opened)
        for name in [" ", "\t", ".", " .. ", "a/b", "a:b", "a\u{7}b"] {
            await assertThrows(.editRejected("invalid name")) {
                _ = try await opened.apply(EditPlan([.rename(id: item, to: name)]))
            }
        }
        let changed = try await opened.apply(EditPlan([.rename(id: item, to: " new.txt ")]))
        XCTAssertTrue(changed.info.entries.contains { $0.path == "docs/new.txt" })
    }

    func testAddingCollidingFilesAndFoldersKeepsWholeBatch() async throws {
        let opened = try await editableArchive()
        let new = try Fixture.write(Data("new".utf8), named: "a.txt", in: root)
        let extra = try Fixture.write(Data("extra".utf8), named: "extra", in: root)
        let docs = try Fixture.folder("docs", in: root)
        _ = try Fixture.write(Data("other".utf8), named: "x.txt", in: docs)
        let changed = try await opened.apply(EditPlan([.add([new, extra, docs], to: "")]))
        let result = try await extract(changed)
        for (path, text) in [("a.txt", "A"), ("a 2.txt", "new"), ("extra", "extra"), ("docs/x.txt", "X"), ("docs 2/x.txt", "other")] {
            XCTAssertEqual(try Fixture.text(at: result.destination.appendingPathComponent(path)), text)
        }
    }

    func testRejectedChangesLeaveTheArchiveUntouched() async throws {
        let opened = try await editableArchive()
        let archive = opened.url
        let before = try Data(contentsOf: archive)

        await assertThrows(.editRejected("invalid name")) {
            _ = try await opened.apply(EditPlan([.rename(id: self.id("a.txt", in: opened), to: "../up.txt")]))
        }
        await assertThrows(.editRejected("name already in use")) {
            _ = try await opened.apply(EditPlan([.rename(id: self.id("a.txt", in: opened), to: "b.txt")]))
        }
        await assertThrows(.editRejected("nothing to change")) { _ = try await opened.apply(EditPlan([])) }
        await assertThrows(.editRejected("invalid name")) {
            _ = try await opened.apply(EditPlan([.rename(id: self.id("docs", in: opened), to: "docs/inner")]))
        }
        XCTAssertEqual(try Data(contentsOf: archive), before)
        XCTAssertEqual(try made(), ["edit.zip"])
    }

    func testArchivesThatCannotBeAddressedAreNotEdited() async throws {
        try Fixture.requireSevenZip()
        let unsafe = try await open(Fixture.zip([.text("../escape.txt", "no"), .text("ok.txt", "yes")]), "unsafe.zip")
        XCTAssertFalse(unsafe.info.isEditable)
        await assertThrows(.editRejected("this archive cannot be edited")) {
            _ = try await unsafe.apply(EditPlan([.delete([1])]))
        }
        let tar = try await makeArchive(.tar, name: "flat", inputs: [source]).archives[0]
        let plain = try await engine.open(tar)
        XCTAssertFalse(plain.info.isEditable)
        await assertThrows(.editRejected("this archive cannot be edited")) { _ = try await plain.apply(EditPlan([.delete([0])])) }
    }

    func testRecoveryRemovesWhatAnInterruptedEditLeft() throws {
        let journal = try Fixture.folder("journal", in: root)
        let temporary = file(".victim.zip.macunzip-edit")
        try Data("half done".utf8).write(to: temporary)
        try Data("{\"temporary\":\"\(temporary.path)\"}".utf8).write(to: journal.appendingPathComponent("edit-journal.json"))

        ArchiveEngine(configuration: EngineConfiguration(cacheDirectory: nil, journalDirectory: journal)).recoverInterruptedEdits()
        XCTAssertFalse(Fixture.exists(temporary))
        XCTAssertFalse(Fixture.exists(journal.appendingPathComponent("edit-journal.json")))
    }

    func testDataOnlyEncryptedSevenZipSurvivesRenameAndAddition() async throws {
        let a = try Fixture.write(Data("a".utf8), named: "first", in: root)
        let b = try Fixture.write(Data("b".utf8), named: "second", in: root)
        let c = try Fixture.write(Data("c".utf8), named: "third", in: root)
        let url = try await makeArchive(.sevenZip, inputs: [a, b], password: "test", hidesNames: false).archives[0]
        let opened = try await engine.open(url, password: SecurePassword("test"))
        XCTAssertFalse(opened.info.hasEncryptedHeaders)
        let renamed = try await opened.apply(EditPlan([.rename(id: id("first", in: opened), to: "renamed")]))
        XCTAssertFalse(renamed.info.hasEncryptedHeaders)
        XCTAssertEqual(renamed.info.encryptedCount, 2)
        let added = try await renamed.apply(EditPlan([.add([c], to: "")]))
        XCTAssertFalse(added.info.hasEncryptedHeaders)
        let locked = try await engine.open(url)
        XCTAssertEqual(Set(locked.info.entries.map(\.path)), ["renamed", "second", "third"])
        XCTAssertEqual(locked.info.encryptedCount, 3)
        await assertThrows(.passwordRequired) { try await locked.read(locked.info.entries[0]) }
        let problems = try await added.verify()
        XCTAssertTrue(problems.isEmpty)
    }

    func testAddingIntoNestedImpliedZipDirectories() async throws {
        try Fixture.requireSevenZip()
        let opened = try await open(Fixture.zip([.text("a/b/old", "old")]), "implicit.zip")
        let extra = try Fixture.write(Data("new".utf8), named: "new", in: root)
        let added = try await opened.apply(EditPlan([.add([extra], to: "a/b")]))
        XCTAssertEqual(Set(added.info.entries.map(\.path)), ["a", "a/b", "a/b/old", "a/b/new"])
        let bytes = try await added.read(added.info.entries[id("a/b/new", in: added)])
        XCTAssertEqual(bytes, Data("new".utf8))
    }

    func testInvalidArchiveStemsNeverReachWriter() async throws {
        let input = try Fixture.write(Data(), named: "input", in: root)
        for name in ["", "  ", " . ", "..", "a:b", "a/b", "a\n", "x\u{0}y"] {
            await assertThrows(.createRejected("invalid name")) {
                try await self.engine.create(.init(folder: self.root, name: name, format: .zip, inputs: [input]))
            }
        }
        XCTAssertEqual(Fixture.contents(root).filter { $0.hasSuffix(".zip") }, [])
    }
}
