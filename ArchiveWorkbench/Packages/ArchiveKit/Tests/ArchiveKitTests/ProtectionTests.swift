import XCTest
@testable import ArchiveKit

final class ProtectionTests: EngineTestCase {
    func testSevenZipEncryptedHeaderWithoutEncryptedPayload() async throws {
        let items = try Fixture.folder("items", in: root)
        _ = try Fixture.write(Data("12345678".utf8), named: "中文.txt", in: items)
        _ = try Fixture.write(Data(), named: "zero", in: items)
        _ = try Fixture.folder("empty", in: items)
        let key = SecurePassword("original")
        for name in ["mixed", "zero", "empty"] {
            let url = file(name + ".7z")
            if name == "mixed" {
                let plain = try await SevenZip.run(.init(arguments: ["a", url.path, "items/中文.txt"], directory: root))
                XCTAssertEqual(plain.exitCode, 0)
            }
            let member = name == "empty" ? "items/empty" : "items/zero"
            let update = try await SevenZip.run(.init(arguments: ["a", "-p", "-mhe=on", "--", url.path, member],
                                                      password: key, directory: root))
            XCTAssertEqual(update.exitCode, 0)
            await assertThrows(.passwordRequired) { try await engine.open(url) }
            await assertThrows(.wrongPassword) { try await engine.open(url, password: SecurePassword("wrong")) }
            let archive = try await engine.open(url, password: key)
            XCTAssertTrue(archive.info.hasEncryptedHeaders)
            XCTAssertFalse(archive.info.entries.contains(where: \.isEncrypted))
            try await archive.validatePassword()
            _ = try await extract(archive, to: name)
            XCTAssertTrue(FileManager.default.fileExists(atPath: file(name + "/" + member).path))
            if name == "mixed" {
                XCTAssertEqual(try Data(contentsOf: file("mixed/items/中文.txt")), Data("12345678".utf8))
            } else {
                XCTAssertEqual(archive.protectionCapability, .unavailable(reason: .empty))
                await assertThrows(.editRejected("no protected content")) {
                    try await archive.rebuildProtection(.init(newPassword: SecurePassword("new")))
                }
            }
        }
    }

    func testEncryptedSevenHeaderStillRequiresReadableEncryptedPayload() async throws {
        let url = try await sample(.sevenZip, secret: "original")
        let archive = try await engine.open(url, password: SecurePassword("original"))
        XCTAssertTrue(archive.info.hasEncryptedHeaders)
        XCTAssertTrue(archive.info.entries.contains { $0.isEncrypted && $0.size > 0 })
        try await archive.validatePassword()
        // Listing alone must not pass when a real encrypted stream goes missing.
        try FileManager.default.removeItem(at: url)
        do { try await archive.validatePassword(); XCTFail("Missing encrypted stream was not checked") }
        catch is ArchiveError {}
    }

    func testNestedPrefixIsAnOrdinaryUserDirectory() async throws {
        let dir = try Fixture.folder("nested-project", in: root)
        let file = try await sample(.zip)
        let url = dir.appendingPathComponent("demo.zip")
        try FileManager.default.moveItem(at: file, to: url)
        let archive = try await engine.open(url)
        XCTAssertTrue(archive.info.isEditable)
        XCTAssertEqual(archive.protectionCapability, .inPlace(format: .zip, currentlyEncrypted: false, hasEncryptedHeaders: false))
        let result = try await archive.rebuildProtection(.init(newPassword: SecurePassword("new")))
        XCTAssertTrue(result.replacedOriginal)
    }

    func testPythonWritestrPreservesPermissionsOnCopyAndReplacement() async throws {
        let url = root.appendingPathComponent("python.zip")
        let python = Process()
        python.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        python.arguments = ["-c", "import sys,zipfile; zipfile.ZipFile(sys.argv[1], 'w').writestr('a.txt', 'text')", url.path]
        try python.run()
        python.waitUntilExit()
        XCTAssertEqual(python.terminationStatus, 0)
        XCTAssertEqual(try ZipArchive(url: url).rawEntries.first?.unixMode, 0o600)
        let archive = try await engine.open(url)
        XCTAssertEqual(archive.protectionCapability, .inPlace(format: .zip, currentlyEncrypted: false, hasEncryptedHeaders: false))
        let key = SecurePassword("new")
        for destination: ProtectionRequest.Destination in [
            .saveAs(destinationFolder: root, outputName: "copy", targetFormat: .zip), .replaceOriginal
        ] {
            let result = try await archive.rebuildProtection(.init(newPassword: key, destination: destination))
            let output = try await engine.open(result.url, password: key)
            try await output.validatePassword()
            let data = try await output.read(XCTUnwrap(output.info.entries.first))
            XCTAssertEqual(data, Data("text".utf8))
            XCTAssertEqual(try ZipArchive(url: result.url).rawEntries.first?.unixMode, 0o100600)
        }
    }

    func testSpecialAndConflictingZIPModesAreUnavailable() async throws {
        for mode: UInt32 in [0o010600, 0o004600, 0o100000, 0o104600] {
            var file = Fixture.ZipMember.text("file", "data")
            file.mode = mode
            let archive = try await open(Fixture.zip([file]), "special-\(mode).zip")
            XCTAssertEqual(archive.protectionCapability, .unavailable(reason: .unsafeMembers))
        }
    }

    func testEmptyFolderZIPAndZeroOnlySevenAreUnavailableBeforeWriting() async throws {
        let zero = try Fixture.write(Data(), named: "zero", in: root)
        let seven = try await makeArchive(.sevenZip, inputs: [zero]).archives[0]
        let zip = try Fixture.write(Fixture.zip([.folder("empty")]), named: "empty.zip", in: root)
        for url in [zip, seven] {
            let archive = try await engine.open(url)
            XCTAssertEqual(archive.protectionCapability, .unavailable(reason: .empty))
            for destination: ProtectionRequest.Destination in [
                .saveAs(destinationFolder: root, outputName: "copy", targetFormat: .zip), .replaceOriginal
            ] {
                await assertThrows(.editRejected("no protected content")) {
                    try await archive.rebuildProtection(.init(newPassword: SecurePassword("new"), destination: destination))
                }
            }
            XCTAssertEqual(try FileVersion(url), archive.info.version)
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("copy.zip").path))
        }
    }

    func testOnlyEmptyEncryptedMemberIsNotPasswordEvidence() async throws {
        let file = try Fixture.write(Data(), named: "empty", in: root)
        let zip = try await makeArchive(.zip, inputs: [file], password: "old", encryption: .zipCrypto).archives[0]
        for key in ["wrong", "old"] {
            let archive = try await engine.open(zip, password: SecurePassword(key))
            await assertThrows(.editRejected("no protected content")) { try await archive.validatePassword() }
        }
    }

    func testEmptySelectionRequiresNonemptyPasswordEvidence() async throws {
        let file = try Fixture.write(Data("中文".utf8), named: "text", in: root)
        let zero = try Fixture.write(Data(), named: "zero", in: root)
        let directory = try Fixture.folder("empty", in: root)
        for cipher: FixtureCipher in [.zipCrypto, .aes256] {
            let zip = try await makeArchive(.zip, name: String(describing: cipher), inputs: [zero, directory, file],
                password: "old", encryption: cipher, level: 0).archives[0]
            let wrong = try await engine.open(zip, password: SecurePassword("wrong"))
            let empty = try XCTUnwrap(wrong.info.entries.first { $0.size == 0 && $0.isEncrypted })
            await assertThrows(.wrongPassword) { try await wrong.validatePassword(selection: [empty.id]) }
            let valid = try await wrong.reopened(password: SecurePassword("old"))
            try await valid.validatePassword(selection: [empty.id])
        }
    }

    private func sample(_ format: CreationRequest.Format, secret: String? = nil, hide: Bool = true) async throws -> URL {
        let dir = try Fixture.folder("items", in: root)
        _ = try Fixture.folder("empty", in: dir)
        let script = try Fixture.write(Data("hello".utf8), named: "中文", in: dir)
        XCTAssertEqual(chmod(script.path, 0o751), 0)
        _ = try Fixture.write(Data(), named: "zero", in: dir)
        _ = try Fixture.write(Data("raw".utf8), named: ".DS_Store", in: dir)
        var request = CreationRequest(folder: root, name: "work", format: format, inputs: [dir])
        request.excludeMetadata = false
        request.password = secret.map(SecurePassword.init)
        request.encryptFileNames = hide
        return try await engine.create(request).archives[0]
    }

    private func roundTrip(_ format: CreationRequest.Format) async throws {
        let url = try await sample(format)
        var archive = try await engine.open(url)
        let entries = Set(archive.info.entries.map(\.path))
        XCTAssertTrue(entries.contains("items/.DS_Store"))
        let quarantine = Data("0081;60aabbcc;Test;".utf8)
        Quarantine.set(url.path, quarantine)
        var old: SecurePassword?
        for next: String? in ["first", format == .zip ? "second" : "新密码", nil] {
            let password = next.map(SecurePassword.init)
            let result = try await archive.rebuildProtection(.init(newPassword: password))
            XCTAssertNotEqual(result.version.inode, archive.info.version.inode)
            XCTAssertEqual(Quarantine.value(of: url), quarantine)
            archive = try await engine.open(url, password: password)
            XCTAssertEqual(Set(archive.info.entries.map(\.path)), entries)
            XCTAssertEqual(archive.info.hasEncryptedHeaders, password != nil && format == .sevenZip)
            XCTAssertEqual(archive.info.needsPassword, password != nil)
            let problems = try await archive.verify()
            XCTAssertTrue(problems.isEmpty)
            if let old, next != nil {
                do {
                    let wrong = try await engine.open(url, password: old)
                    try await wrong.validatePassword()
                    XCTFail("old password accepted")
                } catch {}
            }
            old = password
        }
    }

    func testZIPAES256ReplaceRotateRemove() async throws { try await roundTrip(.zip) }
    func testSevenHiddenReplaceRotateRemove() async throws { try await roundTrip(.sevenZip) }

    func testVisibleHeadersAndEmptyFileEdit() async throws {
        let url = try await sample(.sevenZip, secret: "one", hide: false)
        let original = try await engine.open(url, password: SecurePassword("one"))
        let zero = try Fixture.write(Data(), named: "blank", in: root)
        let edited = try await original.apply(.init([.add([zero], to: "")]))
        _ = try await edited.rebuildProtection(.init(newPassword: SecurePassword("two")))
        let opened = try await engine.open(url)
        XCTAssertFalse(opened.info.hasEncryptedHeaders)
        XCTAssertTrue(opened.info.needsPassword)
    }

    func testConvertTarKeepsSourceAndExistingTarget() async throws {
        let url = try await sample(.tarGzip)
        let original = try Data(contentsOf: url)
        let old = try Fixture.write(Data("keep".utf8), named: "work.zip", in: root)
        let archive = try await engine.open(url)
        XCTAssertFalse(archive.info.isEditable)
        let result = try await archive.rebuildProtection(.init(newPassword: SecurePassword("abc"),
            destination: .saveAs(destinationFolder: root, outputName: "work", targetFormat: .zip)))
        XCTAssertNotEqual(result.url, old)
        XCTAssertEqual(try Data(contentsOf: old), Data("keep".utf8))
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testHardlinkAndReadOnlyAreCopyOnly() async throws {
        let url = try await sample(.zip)
        let alias = root.appendingPathComponent("link.zip")
        try FileManager.default.linkItem(at: url, to: alias)
        let archive = try await engine.open(url)
        XCTAssertEqual(archive.protectionCapability, .saveAsCopyOnly(reason: .linked))
        XCTAssertFalse(archive.info.isEditable)
        try FileManager.default.removeItem(at: alias)
        XCTAssertEqual(chmod(url.path, 0o444), 0)
        XCTAssertEqual(archive.protectionCapability, .saveAsCopyOnly(reason: .readOnly))
    }

    func testSplitCopyNeverReplacesParts() async throws {
        let file = try Fixture.write(Data(repeating: 1, count: 1_200_000), named: "big", in: root)
        for format in [CreationRequest.Format.zip, .sevenZip] {
            let parts = try await makeArchive(format, inputs: [file], volumes: 1, level: 0).archives
            let archive = try await engine.open(parts[0])
            XCTAssertFalse(archive.info.isEditable)
            XCTAssertEqual(archive.protectionCapability, .saveAsCopyOnly(reason: .volumes))
            let versions = try parts.map(FileVersion.init)
            do {
                _ = try await archive.rebuildProtection(.init(newPassword: SecurePassword("abc")))
                XCTFail("split replacement")
            } catch {}
            _ = try await archive.rebuildProtection(.init(newPassword: SecurePassword("abc"),
                destination: .saveAs(destinationFolder: root, outputName: "copy", targetFormat: .sevenZip)))
            XCTAssertEqual(try parts.map(FileVersion.init), versions)
        }
    }

    func testCancelBeforeSwap() async throws {
        let url = try await sample(.zip)
        let original = try Data(contentsOf: url)
        let archive = try await engine.open(url)
        let task = Task {
            try await archive.rebuildProtection(.init(newPassword: SecurePassword("cancel"))) { stage in
                if stage == .committing { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do { _ = try await task.value; XCTFail() } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testPasswordPolicy() throws {
        for invalid in ["", "a\r", "a\n", "a\0", String(repeating: "a", count: 4097)] {
            XCTAssertThrowsError(try SecurePassword(invalid).validateForWriting(zip: false))
        }
        XCTAssertThrowsError(try SecurePassword("中文").validateForWriting(zip: true))
        try SecurePassword(String(repeating: "~", count: 4096)).validateForWriting(zip: true)
    }
}

extension ProtectionTests {
    func testJournalRestartBeforeAndAfterExchange() async throws {
        let source = try await sample(.zip)
        let directory = try Fixture.folder("journal", in: root)
        let recovery = ArchiveEngine(configuration: .init(cacheDirectory: nil, journalDirectory: directory))
        let opened = try await engine.open(source)
        for committed in [false, true] {
            do {
                let work = try ProtectionWorkspace(parent: root, journal: directory)
                let copies = try work.snapshot(opened.info)
                let package = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
                recovery.recoverInterruptedEdits()
                XCTAssertTrue(Fixture.exists(package), "live transaction must be skipped")
                if committed {
                    try Data("verified stand-in".utf8).write(to: work.candidate)
                    let version = try work.prepareCandidate(original: source, replace: true)
                    _ = try work.publish(name: source.lastPathComponent, originals: copies, version: version, replace: true, info: opened.info)
                    XCTAssertEqual(try FileVersion(work.candidate), opened.info.version)
                }
                let log = try String(contentsOf: package.appendingPathComponent("state.json"), encoding: .utf8)
                XCTAssertFalse(log.contains(source.lastPathComponent))
                XCTAssertFalse(log.contains(root.path))
                // Drop descriptors without finish(), as if the process had exited.
            }
            let visible = try Data(contentsOf: source)
            recovery.recoverInterruptedEdits()
            recovery.recoverInterruptedEdits()
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
            XCTAssertEqual(try Data(contentsOf: source), visible)
        }
    }

    func testExternalReplacementDuringVerificationIsPreserved() async throws {
        let source = try await sample(.zip)
        let archive = try await engine.open(source)
        let external = Data("external revision".utf8)
        do {
            _ = try await archive.rebuildProtection(.init(newPassword: SecurePassword("change"))) { stage in
                if stage == .verifying { try? external.write(to: source, options: .atomic) }
            }
            XCTFail("replaced the external revision")
        } catch { XCTAssertEqual(error as? ArchiveError, .sourceChanged) }
        XCTAssertEqual(try Data(contentsOf: source), external)
    }

    func testCancellationAfterExchangeCannotUndoSuccess() async throws {
        let source = try await sample(.zip)
        let archive = try await engine.open(source)
        let result = try await Task {
            try await archive.rebuildProtection(.init(newPassword: SecurePassword("keep"))) { stage in
                if stage == .cleaning { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }.value
        XCTAssertEqual(result.version, try FileVersion(source))
        XCTAssertNotEqual(result.version, archive.info.version)
    }

    func testConsumerFailureStopsAndReaps7zz() async throws {
        let file = try Fixture.write(Data(repeating: 2, count: 2 << 20), named: "big", in: root)
        let source = try await makeArchive(.sevenZip, inputs: [file]).archives[0]
        do {
            try await SevenZip.stream(source, entry: "big", password: nil) { _ in throw ArchiveError.cancelled }
            XCTFail("consumer failure ignored")
        } catch { XCTAssertEqual(error as? ArchiveError, .cancelled) }
        let problems = try await SevenZip.test(source, password: nil)
        XCTAssertEqual(problems, [])
    }

    func testUnsafeAndCollidingNamesAreRejected() async throws {
        for name in ["../escape", "A"] {
            let archive = try await open(Fixture.zip([.text("a", "A"), .text(name, "B")]), UUID().uuidString + ".zip")
            XCTAssertEqual(archive.protectionCapability, .unavailable(reason: .unsafeMembers))
            XCTAssertFalse(archive.info.isEditable)
        }
    }

    func testExistingZipCryptoRotatesToAES() async throws {
        let file = try Fixture.write(Data("legacy".utf8), named: "legacy", in: root)
        let url = try await makeArchive(.zip, inputs: [file], password: "old", encryption: .zipCrypto).archives[0]
        let source = try await engine.open(url, password: SecurePassword("old"))
        _ = try await source.rebuildProtection(.init(newPassword: SecurePassword("rotated")))
        try ZipArchive(url: url).validateProtection(encrypted: true)
    }
}

extension ProtectionTests {
    func testTarZstdPreservesRawAppleDoubleMembers() async throws {
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "fixture", withExtension: "tar.zst", subdirectory: "Compressed"))
        let source = try await engine.open(fixture)
        let key = SecurePassword("secret")
        let output = try await source.rebuildProtection(.init(newPassword: key, destination:
            .saveAs(destinationFolder: root, outputName: "mac", targetFormat: .sevenZip)))
        let archive = try await engine.open(output.url, password: key)
        XCTAssertEqual(Set(archive.info.entries.map(\.path)),
                       ["._inner.txt", "inner.txt", "._docs", "docs", "docs/._readme.md", "docs/readme.md"])
    }

    func testNoStreamRequiresAllEvidence() throws {
        for block in ["", "0"] {
            let sample = """
            --
            Type = 7z
            ----------
            Path = bytes
            Size = 1
            Method = 7zAES
            Block = 0
            Encrypted = +

            Path = empty
            Size = 0
            Method = \("")
            Block = \(block)
            Encrypted = -
            """
            let listing = try XCTUnwrap(SevenZipListingParser.parse(Data(sample.utf8)))
            XCTAssertEqual(listing.fullyEncrypted, block.isEmpty)
        }
    }
}
