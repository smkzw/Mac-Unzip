import XCTest
@testable import ArchiveKit

final class PublicationRegressionTests: EngineTestCase {
    func testStaleEditsLeaveExternalReplacementIntact() async throws {
        let opened = try await open(Fixture.zip([.text("a", "A"), .text("b", "B")]), "edit.zip")
        let revised = Fixture.zip([.text("a", "X"), .text("b", "B")])
        try revised.write(to: opened.url, options: .atomic)
        let addition = try Fixture.write(Data(), named: "added", in: root)
        for plan in [EditPlan([.delete([0])]), EditPlan([.rename(id: 0, to: "x")]), EditPlan([.add([addition], to: "")])] {
            do { _ = try await opened.apply(plan); XCTFail("stale edit") }
            catch { XCTAssertEqual(error as? ArchiveError, .sourceChanged) }
            XCTAssertEqual(try Data(contentsOf: opened.url), revised)
        }
        XCTAssertEqual(leftovers(), [])
    }

    func testCompetingEditsOnlyCommitOneVersion() async throws {
        try Fixture.requireSevenZip()
        let archive = try await open(Fixture.zip([.text("a", "A"), .text("b", "B")]), "edit.zip")
        let edits = [0, 1].map { id in Task { try await archive.apply(EditPlan([.delete([id])])) } }
        var changed = 0
        for edit in edits {
            do { _ = try await edit.value }
            catch { XCTAssertEqual(error as? ArchiveError, .sourceChanged); changed += 1 }
        }
        XCTAssertEqual(changed, 1)
        let latest = try await engine.open(archive.url)
        XCTAssertEqual(latest.info.fileCount, 1)
        XCTAssertEqual(leftovers(), [])
    }

    func testOverwriteCannotReplaceArchiveOrAliasEvenWhenAppliedToRemaining() async throws {
        let bytes = Fixture.zip([.text("a", "new"), .text("alias", "alias-body"), .text("self.zip", "inner")])
        let opened = try await open(bytes, "self.zip")
        try FileManager.default.linkItem(at: opened.url, to: file("alias"))
        try Data("old".utf8).write(to: file("a"))
        var options = ExtractOptions()
        options.conflictPolicy = .ask { _ in .init(.overwrite, applyToRemaining: true) }
        let outcome = try await opened.extract(to: .looseBesideArchive, options: options)
        XCTAssertEqual(outcome.report.publishedFiles, 3)
        for name in ["self.zip", "alias"] { XCTAssertEqual(try Data(contentsOf: file(name)), bytes) }
        XCTAssertEqual(try Fixture.text(at: file("a")), "new")
        XCTAssertEqual(try Fixture.text(at: file("self 2.zip")), "inner")
        XCTAssertEqual(try Fixture.text(at: file("alias 2")), "alias-body")
    }

    func testSplitOverwriteProtectsOtherVolumes() async throws {
        try Fixture.requireSevenZip()
        let input = try Fixture.folder("inputs", in: root)
        let source = try Fixture.write(Data(repeating: 7, count: 1_100_000), named: "set.7z.002", in: input)
        var request = CreationRequest(folder: root, name: "set", format: .sevenZip, inputs: [source])
        request.level = 0
        request.volumeMegabytes = 1
        let volumes = try await engine.create(request).archives
        XCTAssertEqual(volumes.count, 2)
        let original = try Data(contentsOf: volumes[1])
        let opened = try await engine.open(volumes[0])
        var options = ExtractOptions()
        options.conflictPolicy = .overwrite
        let result = try await opened.extract(options: options)
        XCTAssertNotEqual(result.destination, volumes[1])
        XCTAssertEqual(try Data(contentsOf: volumes[1]), original)
        XCTAssertEqual(try Data(contentsOf: result.destination), try Data(contentsOf: source))
    }

    func testDuplicatesPublishBothPhysicalFiles() async throws {
        let archive = try await open(Fixture.zip([.text("item.txt", "ONE"), .text("item.txt", "TWO")]), "both.zip")
        for policy in [ConflictPolicy.keepBoth, .ask { _ in .keepBoth }] {
            var options = ExtractOptions()
            options.conflictPolicy = policy
            let outcome = try await archive.extract(options: options)
            let files = try FileManager.default.contentsOfDirectory(at: outcome.destination, includingPropertiesForKeys: nil)
            XCTAssertEqual(Set(try files.map { try Fixture.text(at: $0) }), ["ONE", "TWO"])
            XCTAssertEqual(outcome.report.publishedFiles, 2)
            XCTAssertEqual(outcome.report.renamedPaths.count, 1)
            XCTAssertTrue(outcome.report.isComplete)
        }
    }

    func testLateCancellationAndActualKeepBothURL() async throws {
        let opened = try await open(Fixture.zip([.text("a", "A"), .text("b", "B")]), "cancel.zip")
        for name in ["a", "b"] { try Data("old".utf8).write(to: file(name)) }
        var options = ExtractOptions()
        options.conflictPolicy = .ask { $0.sourceName == "a" ? .overwrite : .cancel }
        do { _ = try await opened.extract(to: .into(root), options: options); XCTFail("cancel expected") }
        catch { XCTAssertEqual(error as? ArchiveError, .cancelled) }
        for name in ["a", "b"] { XCTAssertEqual(try Fixture.text(at: file(name)), "old") }
        let single = try await open(Fixture.zip([.text("known.txt", "new")]), "known.zip")
        try Data("old".utf8).write(to: file("known.txt"))
        options.conflictPolicy = .ask { _ in .keepBoth }
        let outcome = try await single.extract(options: options)
        XCTAssertEqual(outcome.destination.lastPathComponent, "known 2.txt")
        XCTAssertEqual(try Fixture.text(at: outcome.destination), "new")
    }

    func testCommitFailureRestoresPriorOverwrite() throws {
        let source = try Fixture.write(Data("new".utf8), named: "source", in: root)
        let target = try Fixture.write(Data("old".utf8), named: "target", in: root)
        let resolver = ConflictResolver(policy: .overwrite)
        XCTAssertThrowsError(try resolver.commit([
            .init(source: source, target: target, action: .overwrite, expected: try FileVersion(target)),
            .init(source: file("missing"), target: file("other"), action: .keepBoth),
        ]))
        XCTAssertEqual(try Fixture.text(at: target), "old")
        XCTAssertEqual(try Fixture.text(at: source), "new")
    }

    func testSingleItemCannotOverwriteSource() async throws {
        let data = Fixture.zip([.text("self.zip", "inner")])
        let archive = try await open(data, "self.zip")
        var options = ExtractOptions()
        options.conflictPolicy = .overwrite
        let outcome = try await archive.extract(options: options)
        XCTAssertEqual(try Data(contentsOf: archive.url), data)
        XCTAssertEqual(outcome.destination.lastPathComponent, "self 2.zip")
        XCTAssertEqual(try Fixture.text(at: outcome.destination), "inner")
    }

    func testInvalidFolderDoesNotExtractLoose() async throws {
        let opened = try await open(Fixture.zip([.text("item", "new")]), "test.zip")
        for name in ["", "  ", ".", " .. ", "a/b", "a\u{1}b", "a\n"] {
            var options = ExtractOptions()
            options.folderPolicy = .alwaysCreate(named: name)
            do { _ = try await opened.extract(options: options); XCTFail("invalid name accepted") }
            catch { XCTAssertEqual(error as? ArchiveError, .unsafePath(name)) }
        }
        XCTAssertFalse(Fixture.exists(file("item")))
    }

    func testLiteralInputsAndPrivateCreationDirectory() async throws {
        try Fixture.requireSevenZip()
        let side = try Fixture.write(Data("keep".utf8), named: ".my.macunzip-tmp.old", in: root)
        let tree = try Fixture.folder("tree", in: root)
        for name in ["plain", ".DS_Store", "._side", "__MACOSX"] { try Data().write(to: tree.appendingPathComponent(name)) }
        for name in ["budget?.txt", "budget1.txt", "file*", "file2"] { try Data().write(to: file(name)) }
        let request = CreationRequest(folder: root, name: "my", format: .zip, inputs: [file("budget?.txt"), file("file*"), tree])
        let made = try await engine.create(request)
        XCTAssertEqual(made.archives.map(\.lastPathComponent), ["my.zip"])
        XCTAssertEqual(try Fixture.text(at: side), "keep")
        let archive = try await engine.open(made.archives[0])
        XCTAssertEqual(Set(archive.info.entries.map(\.path)), ["budget?.txt", "file*", "tree", "tree/plain"])
    }

    func testTarCancellationCleansOnlyOwnDirectory() async throws {
        let source = try Fixture.write(Data(repeating: 1, count: 1024), named: "payload", in: root)
        let side = try Fixture.write(Data("old".utf8), named: ".cancel.macunzip-tmp.old", in: root)
        let request = CreationRequest(folder: root, name: "cancel", format: .tar, inputs: [source])
        let engine = try XCTUnwrap(engine)
        let task = Task {
            try await engine.create(request) { _ in withUnsafeCurrentTask { $0?.cancel() } }
        }
        do { _ = try await task.value; XCTFail("expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError || error as? ArchiveError == .cancelled) }
        XCTAssertEqual(leftovers(), [side.lastPathComponent])
        XCTAssertFalse(Fixture.exists(file("cancel.tar")))
    }

    func testNumericVolumeOrderAcrossThousandAndGapRejection() throws {
        let base = file("large.7z")
        let expected = (1...1001).map { base.appendingPathExtension(String(format: "%03d", $0)) }
        let files = expected.sorted { $0.path < $1.path }
        XCTAssertEqual(try ArchiveCreator.orderedVolumes(files, base: base), expected)
        XCTAssertThrowsError(try ArchiveCreator.orderedVolumes(Array(files.dropFirst()), base: base))
    }

    func testSparseTailAndOrdinaryTruncation() async throws {
        let pax = "25 GNU.sparse.size=65536\n26 GNU.sparse.numblocks=1\n22 GNU.sparse.map=0,4\n"
        let tar = Fixture.tar([.init(name: "pax", data: Data(pax.utf8), type: "x"), .text("sample", "test")])
        let archive = try await open(tar, "sparse.tar")
        let entry = try XCTUnwrap(archive.info.entries.first)
        XCTAssertEqual(entry.size, 65536)
        let expected = Data("test".utf8) + Data(repeating: 0, count: 65532)
        let data = try await archive.read(entry)
        XCTAssertEqual(data, expected)
        let result = try await archive.extract()
        XCTAssertEqual(try Data(contentsOf: result.destination), expected)
        XCTAssertTrue(result.report.isComplete)
        let ordinary = Fixture.tar([.text("plain", "test")])
        do {
            let truncated = try await open(ordinary.prefix(514), "short.tar")
            _ = try await truncated.read(XCTUnwrap(truncated.info.entries.first))
            XCTFail("truncation hidden")
        } catch { XCTAssertTrue(error is ArchiveError) }
    }

    func testDirectoryLimit() async throws {
        let archive = try await open(Fixture.zip((0..<600).map { .text("dir\($0)/f", "x") }), "dirs.zip")
        var old = rlimit()
        XCTAssertEqual(getrlimit(RLIMIT_NOFILE, &old), 0)
        var limit = old
        limit.rlim_cur = min(old.rlim_cur, 256)
        XCTAssertEqual(setrlimit(RLIMIT_NOFILE, &limit), 0)
        defer { XCTAssertEqual(setrlimit(RLIMIT_NOFILE, &old), 0) }
        let result = try await archive.extract()
        XCTAssertEqual(result.report.publishedFiles, 600)
        XCTAssertTrue(result.report.isComplete)
    }

    func testSpawnFailuresReturnPipeDescriptors() async throws {
        try Fixture.requireSevenZip()
        func descriptors() -> Int { (0..<1024).filter { fcntl(Int32($0), F_GETFD) >= 0 }.count }
        let before = descriptors()
        for _ in 0..<6 {
            do {
                _ = try await SevenZip.run(.init(arguments: ["i"], password: SecurePassword("x"), directory: file("gone")))
                XCTFail("spawn must fail")
            } catch ArchiveError.engineUnavailable { }
        }
        XCTAssertEqual(descriptors(), before)
    }

    func testEastAsianNameTies() async throws {
        for (encoding, names) in [(LegacyEncodingPreference.eucKR, ["대한민국", "한국어", "자료실"]),
                                  (.gbk, ["中文文件", "测试报告", "项目资料"]), (.shiftJIS, ["こんにちは", "カタカナ"])] {
            let members = try names.map { name in
                Fixture.ZipMember(name: Array(try XCTUnwrap(name.data(using: XCTUnwrap(encoding.stringEncoding)))))
            }
            let archive = try await open(Fixture.zip(members), encoding.rawValue + ".zip")
            XCTAssertEqual(archive.info.entries.map(\.path), names)
        }
    }

    func testOverwriteRechecksEachVersionAfterLaterPromptsAndRestoresPreviousSwap() async throws {
        let archive = try await open(Fixture.zip(["a", "b", "c"].map { .text($0, "new") }), "save.zip")
        for atomic in [true, false] {
            for name in ["a", "b", "c"] { try Data("old".utf8).write(to: file(name)) }
            let changed = file("b")
            let before = try FileVersion(changed)
            var options = ExtractOptions()
            options.conflictPolicy = .ask { conflict in
                if conflict.sourceName == "c" {
                    do {
                        try Data("ext".utf8).write(to: changed, options: atomic ? .atomic : [])
                        // Isolate one version field at a time: inode or subsecond mtime.
                        let nanos = atomic ? Int(before.mtimeNanoseconds) : (before.mtimeNanoseconds == 1 ? 2 : 1)
                        var times = [timespec(), timespec(tv_sec: Int(before.mtimeSeconds), tv_nsec: nanos)]
                        XCTAssertEqual(utimensat(AT_FDCWD, changed.path, &times, 0), 0)
                    } catch { XCTFail("\(error)") }
                }
                return .overwrite
            }
            await assertThrows(.outputExists) { try await archive.extract(to: .looseBesideArchive, options: options) }
            let after = try FileVersion(changed)
            XCTAssertEqual(after.inode == before.inode, !atomic)
            XCTAssertEqual(after.size, before.size)
            XCTAssertEqual(after.mtimeSeconds, before.mtimeSeconds)
            XCTAssertEqual(after.mtimeNanoseconds == before.mtimeNanoseconds, atomic)
            XCTAssertEqual(try ["a", "b", "c"].map { try Fixture.text(at: file($0)) }, ["old", "ext", "old"])
            XCTAssertTrue(leftovers().isEmpty)
        }
    }

    func testKeepBothFitsFullLengthNamesOnAllPublicationPaths() async throws {
        for (i, policy) in [ConflictPolicy.keepBoth, .ask { _ in .keepBoth }].enumerated() {
            let stem = String(repeating: i == 0 ? "z" : "界", count: 251)
            let name = stem + ".txt"
            let original = try Fixture.write(Data("old".utf8), named: name, in: root)
            let archive = try await open(Fixture.zip([.text(name, "new")]), "long\(i).zip")
            var options = ExtractOptions()
            options.conflictPolicy = policy
            _ = try await archive.extract(to: i == 0 ? .looseBesideArchive : .besideArchive, options: options)
            XCTAssertEqual(try Fixture.text(at: original), "old")
            XCTAssertEqual(try Fixture.text(at: file(String(stem.prefix(249)) + " 2.txt")), "new")
        }
        XCTAssertTrue(leftovers().isEmpty)
    }

    func testLooseKeepBothRollsBackMergedChildrenOnLateFailure() async throws {
        let source = try Fixture.folder("staged", in: root)
        let existing = try Fixture.folder("existing", in: root)
        let first = try Fixture.write(Data("new".utf8), named: "a", in: source)
        let old = try Fixture.write(Data("old".utf8), named: "a", in: existing)
        let last = try Fixture.write(Data(), named: "z", in: source)
        var resolver = ConflictResolver(policy: .keepBoth, mergeKeepBothFolders: true)
        var plans: [ConflictResolver.Placement] = []
        try await resolver.plan(source, at: existing, into: &plans)
        XCTAssertEqual(plans.count, 2)
        try FileManager.default.removeItem(at: last)
        XCTAssertThrowsError(try resolver.commit(plans))
        XCTAssertEqual(Fixture.contents(existing), ["a"])
        XCTAssertEqual(try Fixture.text(at: old), "old")
        XCTAssertEqual(try Fixture.text(at: first), "new")
    }
}
