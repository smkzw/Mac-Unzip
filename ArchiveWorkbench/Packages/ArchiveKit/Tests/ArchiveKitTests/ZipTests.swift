import XCTest
@testable import ArchiveKit

/// A private folder and an engine that writes nothing outside it.
class EngineTestCase: XCTestCase {
    var root: URL!
    var engine: ArchiveEngine!

    override func setUpWithError() throws {
        (root, engine) = try Fixture.workspace()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// Writes `data` into the workspace and opens it.
    func open(_ data: Data, _ name: String, password: SecurePassword? = nil) async throws -> OpenArchive {
        try await engine.open(Fixture.write(data, named: name, in: root), password: password)
    }

    func extract(
        _ archive: OpenArchive, to name: String = "out", selection: Set<Int>? = nil, options: ExtractOptions = ExtractOptions()
    ) async throws -> ExtractionOutcome {
        try await archive.extract(
            to: .folder(root.appendingPathComponent(name, isDirectory: true)), selection: selection, options: options
        )
    }

    /// Whatever a failed or cancelled extraction may have left in the workspace.
    func leftovers() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { $0.contains("macunzip") }
    }

    func file(_ path: String) -> URL { root.appendingPathComponent(path) }

    /// Whether a system tool (`tar`, `unzip`) accepts what was created.
    /// Nil when the tool is not on this machine: nothing is then claimed.
    func systemTool(_ launch: String, _ arguments: [String]) -> Bool? {
        guard FileManager.default.isExecutableFile(atPath: launch) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launch)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return false
        }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    enum FixtureCipher { case aes256, zipCrypto }

    /// Creates an archive through the engine into `made/`. ZIP and 7z need the 7-Zip binary.
    func makeArchive(
        _ format: CreationRequest.Format, name: String = "packed", inputs: [URL], password: String? = nil,
        encryption: FixtureCipher = .aes256, hidesNames: Bool = true, volumes: Int? = nil, level: Int = 5
    ) async throws -> CreationResult {
        if format.supportsPassword { try Fixture.requireSevenZip() }
        var request = CreationRequest(folder: try Fixture.folder("made", in: root), name: name, format: format, inputs: inputs)
        request.password = password.map(SecurePassword.init)
        // Legacy input compatibility is tested independently of the AES-only writer.
        if encryption == .zipCrypto {
            let output = request.folder.appendingPathComponent(name + ".zip")
            let result = try await SevenZip.run(.init(
                arguments: ["a", "-tzip", "-snl", "-mx=\(level)", "-mem=ZipCrypto", "-xr!.DS_Store", "-p", "--", output.path] + inputs.map(\.lastPathComponent),
                password: request.password, directory: inputs[0].deletingLastPathComponent()))
            _ = try SevenZip.outcome(result, password: request.password, allowPartial: false)
            return CreationResult(archives: [output], bytes: try FileVersion(output).size)
        }
        request.encryptFileNames = hidesNames
        request.volumeMegabytes = volumes
        request.level = level
        return try await engine.create(request)
    }

    func assertThrows<T>(
        _ expected: ArchiveError, file: StaticString = #filePath, line: UInt = #line, _ body: () async throws -> T
    ) async {
        do {
            _ = try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch let error as ArchiveError {
            XCTAssertEqual(error, expected, file: file, line: line)
        } catch {
            XCTFail("unexpected error \(error)", file: file, line: line)
        }
    }
}

final class ZipTests: EngineTestCase {
    func testListsAndExtractsANestedArchive() async throws {
        let opened = try await open(Fixture.zip([
            .text("docs/报告.txt", "季度报告"), .text("docs/a/deep/file.bin", "\u{0}\u{1}binary"), .folder("empty"),
        ]), "nested.zip")
        XCTAssertEqual(opened.info.format, .zip)
        XCTAssertEqual(opened.info.formatName, "ZIP")
        XCTAssertEqual(opened.info.fileCount, 2)
        XCTAssertEqual(opened.info.directoryCount, 1)
        XCTAssertEqual(opened.info.totalSize, 20)
        XCTAssertEqual(opened.info.maximumDepth, 4)
        XCTAssertEqual(opened.info.entries.map(\.path), ["docs/报告.txt", "docs/a/deep/file.bin", "empty"])

        let outcome = try await extract(opened)
        XCTAssertEqual(Fixture.contents(outcome.destination), ["docs", "docs/a", "docs/a/deep", "docs/a/deep/file.bin", "docs/报告.txt", "empty"])
        XCTAssertEqual(try Fixture.text(at: outcome.destination.appendingPathComponent("docs/报告.txt")), "季度报告")
        let binary = try await opened.read(opened.info.entries[1])
        XCTAssertEqual(binary, Data([0, 1]) + Data("binary".utf8))
        XCTAssertEqual(outcome.report.files, 2)
        XCTAssertEqual(outcome.report.problems, [])
    }

    func testParentTraversalIsSkippedAndAbsolutePathsAreMadeRelative() async throws {
        let opened = try await open(Fixture.zip([
            .text("../escape.txt", "no"), .text("a/../../up.txt", "no"), .text("ok/../../up2.txt", "no"),
            .text("/absolute.txt", "relative"), .text("-dash.txt", "legal"), .text("good.txt", "yes"),
        ]), "traversal.zip")
        XCTAssertEqual(opened.info.unsafeCount, 3)
        XCTAssertEqual(opened.info.entries.map(\.path), [
            "../escape.txt", "a/../../up.txt", "ok/../../up2.txt", "absolute.txt", "-dash.txt", "good.txt",
        ])
        XCTAssertFalse(opened.info.isEditable)

        let outcome = try await extract(opened)
        XCTAssertEqual(Fixture.files(outcome.destination), ["-dash.txt", "absolute.txt", "good.txt"])
        XCTAssertEqual(outcome.report.skippedUnsafe, 3)
        XCTAssertFalse(Fixture.exists(file("escape.txt")))
    }

    func testCaseInsensitiveCollisionsGetAlternativeNames() async throws {
        let opened = try await open(Fixture.zip([.text("A.txt", "upper"), .text("a.txt", "lower")]), "case.zip")
        let outcome = try await extract(opened)
        let names = Fixture.files(outcome.destination)
        XCTAssertEqual(names.count, 2)
        XCTAssertTrue(names.allSatisfy { ["A.txt", "a.txt", "A 2.txt", "a 2.txt"].contains($0) }, "\(names)")
        XCTAssertEqual(outcome.report.renamed, 1)
        let bodies: [String] = names.map { (try? Fixture.text(at: outcome.destination.appendingPathComponent($0))) ?? "" }
        XCTAssertEqual(Set(bodies), ["upper", "lower"])
    }

    func testNamesStoredAsGBKAreDecodedOnceForTheWholeArchive() async throws {
        // GBK: 目 = C4BF, 录 = C2BC, 文 = CEC4, 件 = BCFE.
        let directory: [UInt8] = [0xC4, 0xBF, 0xC2, 0xBC]
        let document = directory + [0x2F, 0xCE, 0xC4, 0xBC, 0xFE, 0x2E, 0x74, 0x78, 0x74]
        let opened = try await open(Fixture.zip([
            Fixture.ZipMember(name: directory, mode: 0o040755), Fixture.ZipMember(name: document, data: Data("内容".utf8)),
        ]), "gbk.zip")
        XCTAssertEqual(opened.info.entries.map(\.path), ["目录", "目录/文件.txt"])
        XCTAssertEqual(opened.info.repairedNameCount, 2)
        XCTAssertFalse(opened.info.isEditable)

        let outcome = try await extract(opened)
        XCTAssertEqual(try Fixture.text(at: outcome.destination.appendingPathComponent("目录/文件.txt")), "内容")
        XCTAssertEqual(outcome.report.problems, [])
    }

    func testDataPrependedByASelfExtractorStillLists() async throws {
        var sfx = Data(repeating: 0x90, count: 4_096)
        sfx.append(Fixture.zip([.text("inner.txt", "payload")]))
        let opened = try await open(sfx, "sfx.zip")
        XCTAssertEqual(opened.info.entries.map(\.path), ["inner.txt"])
        let bytes = try await opened.read(opened.info.entries[0])
        XCTAssertEqual(bytes, Data("payload".utf8))
        let outcome = try await extract(opened)
        XCTAssertEqual(outcome.report.files, 1)
        XCTAssertEqual(try Fixture.text(at: outcome.destination.appendingPathComponent("inner.txt")), "payload")
    }

    func testSymlinksAreMadeOnlyWhenTheyStayInside() async throws {
        let opened = try await open(Fixture.zip([
            .link("link-ok", to: "target.txt"), .link("deep/link-up", to: "../target.txt"),
            .link("link-out", to: "../../elsewhere"), .link("link-abs", to: "/etc/hosts"), .text("target.txt", "here"),
        ]), "links.zip")
        XCTAssertEqual(opened.info.symlinkCount, 4)

        let outcome = try await extract(opened)
        XCTAssertEqual(outcome.report.skippedLinks, 2)
        XCTAssertEqual(outcome.report.files, 1)
        XCTAssertEqual(Fixture.linkTarget(of: outcome.destination.appendingPathComponent("link-ok")), "target.txt")
        XCTAssertEqual(Fixture.linkTarget(of: outcome.destination.appendingPathComponent("deep/link-up")), "../target.txt")
        XCTAssertEqual(try Fixture.text(at: outcome.destination.appendingPathComponent("deep/link-up")), "here")
        XCTAssertFalse(Fixture.exists(outcome.destination.appendingPathComponent("link-out")))
        XCTAssertFalse(Fixture.exists(outcome.destination.appendingPathComponent("link-abs")))
    }

    func testExtractionNeverMergesIntoAnExistingFolder() async throws {
        let archive = try Fixture.write(Fixture.zip([.text("a.txt", "new")]), named: "same.zip", in: root)
        _ = try Fixture.folder("out", in: root)
        try Data("old".utf8).write(to: file("out/a.txt"))
        let outcome = try await extract(try await engine.open(archive))
        XCTAssertEqual(outcome.destination.lastPathComponent, "out 2")
        XCTAssertEqual(try Fixture.text(at: file("out/a.txt")), "old")
        XCTAssertEqual(try Fixture.text(at: outcome.destination.appendingPathComponent("a.txt")), "new")
    }

    func testFinderSidecarsAreAppliedToTheirFiles() async throws {
        let document = file("doc.txt")
        try Data("body".utf8).write(to: document)
        let tag = Data("<plist>tags</plist>".utf8)
        try Fixture.setAttribute("com.apple.test.tag", to: tag, at: document)
        XCTAssertEqual(copyfile(document.path, file(".__doc.txt").path, nil, copyfile_flags_t(COPYFILE_PACK | COPYFILE_XATTR)), 0)
        let sidecar = try Data(contentsOf: file(".__doc.txt"))

        let members = [
            Fixture.ZipMember.text("doc.txt", "body"), Fixture.ZipMember(name: Array("__MACOSX/._doc.txt".utf8), data: sidecar),
            // Even a genuine sidecar must survive if its host is missing.
            Fixture.ZipMember(name: Array("__MACOSX/._.DS_Store".utf8), data: sidecar),
            .text(".hidden", "host"), .text("._.hidden", "ordinary"), .text("._.missing", "orphan"),
        ]
        let outcome = try await extract(try await open(Fixture.zip(members), "mac.zip"))
        XCTAssertEqual(try Data(contentsOf: outcome.destination.appendingPathComponent("__MACOSX/._.DS_Store")), sidecar)
        for (name, text) in [(".hidden", "host"), ("._.hidden", "ordinary"), ("._.missing", "orphan")] {
            XCTAssertEqual(try Fixture.text(at: outcome.destination.appendingPathComponent(name)), text)
        }
        XCTAssertFalse(Fixture.exists(outcome.destination.appendingPathComponent("__MACOSX/._doc.txt")))
        XCTAssertEqual(Fixture.attribute("com.apple.test.tag", at: outcome.destination.appendingPathComponent("doc.txt")), tag)
        XCTAssertEqual(outcome.report.unpackedMetadata, 1)

        // Taken out on its own, the file keeps what Finder kept for it.
        let opened = try await open(Fixture.zip(members), "one.zip")
        let entry = try XCTUnwrap(opened.info.entries.first { $0.path == "doc.txt" })
        let picked = try await extract(opened, to: "picked", selection: [entry.id])
        XCTAssertEqual(Fixture.contents(picked.destination), ["doc.txt"])
        XCTAssertEqual(Fixture.attribute("com.apple.test.tag", at: picked.destination.appendingPathComponent("doc.txt")), tag)
    }

    func testQuarantineIsInheritedFromTheArchive() async throws {
        let archive = try Fixture.write(Fixture.zip([.text("a.txt", "x")]), named: "q.zip", in: root)
        let record = Data("0083;70000000;Safari;abcdef01".utf8)
        try Fixture.setAttribute("com.apple.quarantine", to: record, at: archive)
        let opened = try await engine.open(archive)
        let quarantined = try await extract(opened, to: "out1")
        XCTAssertEqual(Fixture.attribute("com.apple.quarantine", at: quarantined.destination.appendingPathComponent("a.txt")), record)
        // Dragged out one by one is still out of the download.
        try await opened.write(opened.info.entries[0], to: file("dragged.txt"))
        XCTAssertEqual(Fixture.attribute("com.apple.quarantine", at: file("dragged.txt")), record)

        let clean = try Fixture.write(Fixture.zip([.text("a.txt", "x")]), named: "clean.zip", in: root)
        let outcome = try await extract(try await engine.open(clean), to: "out2")
        XCTAssertNil(Fixture.attribute("com.apple.quarantine", at: outcome.destination.appendingPathComponent("a.txt")))
    }

    func testADamagedMemberIsReportedAndNotLeftOnDisk() async throws {
        var bytes = [UInt8](Fixture.zip([.text("a.txt", "abcdef"), .text("b.txt", "ghijkl"), .text("c.txt", "mnopqr")]))
        bytes[35] ^= 0xFF  // first data byte of a.txt: 30-byte header, 5-byte name
        let outcome = try await extract(try await open(Data(bytes), "damaged.zip"))
        XCTAssertEqual(outcome.report.files, 2)
        XCTAssertEqual(outcome.report.problems, [EntryProblem(path: "a.txt", reason: "corrupted data")])
        XCTAssertFalse(outcome.report.isComplete)
        XCTAssertEqual(Fixture.contents(outcome.destination), ["b.txt", "c.txt"])
    }

    func testAnArchiveWithNothingIntactLeavesNoFolderBehind() async throws {
        var bytes = [UInt8](Fixture.zip([.text("a.txt", "abcdef")]))
        bytes[35] ^= 0xFF
        let opened = try await open(Data(bytes), "broken.zip")
        do {
            _ = try await extract(opened)
            XCTFail("expected the damaged archive to be refused")
        } catch ArchiveError.corrupted {
            XCTAssertEqual(leftovers(), [])
        }
    }

    func testDeeplyNestedArchivesWaitForTheUserToInsist() async throws {
        let path = String(repeating: "a/", count: 200) + "f.txt"
        let opened = try await open(Fixture.zip([.text(path, "deep")]), "deep.zip")
        XCTAssertEqual(opened.info.maximumDepth, 201)
        do {
            _ = try await extract(opened)
            XCTFail("expected the depth budget to block")
        } catch ArchiveError.resourceLimit(let reason) {
            XCTAssertEqual(reason, "depth")
        }
        XCTAssertEqual(leftovers(), [])
        var options = ExtractOptions()
        options.overrideLimits = true
        _ = try await extract(opened, options: options)
        XCTAssertTrue(Fixture.exists(file("out/" + path)))
    }

    /// "Complete" has to mean it: whatever is reported complete holds every listed file, whole.
    private func assertCompleteMeansComplete(_ archive: URL, to name: String) async throws {
        let outcome: ExtractionOutcome
        do {
            outcome = try await extract(try await engine.open(archive), to: name)
        } catch ArchiveError.corrupted {
            // Refused with nothing intact: no folder, nothing half-done.
            XCTAssertEqual(leftovers(), [])
            return
        }
        guard outcome.report.isComplete else { return }
        for entry in outcome.report.problems.map({ $0.path }) { XCTFail("complete, yet \(entry) is listed as a problem") }
        let opened = try await engine.open(archive)
        for entry in opened.info.entries where entry.isRegularFile {
            let data = try Data(contentsOf: outcome.destination.appendingPathComponent(entry.path))
            XCTAssertEqual(data.count, Int(entry.size), entry.path)
        }
    }

    func testADownloadCutShortIsNeverShownAsComplete() async throws {
        // Only 7-Zip still reads a ZIP without its closing record.
        try Fixture.requireSevenZip()
        let whole = Fixture.zip([.text("a.txt", "abcdef"), .text("b.txt", "ghijkl")])
        // Cut inside the file data.
        let cut = try Fixture.write(whole.prefix(70), named: "cut.zip", in: root)
        let opened = try await engine.open(cut)
        XCTAssertNotNil(opened.info.warning)
        let outcome = try await extract(opened)
        XCTAssertFalse(outcome.report.isComplete, "a half download came out looking complete")
        XCTAssertEqual(outcome.report.problems.map(\.reason), ["Unexpected end of archive"])
        // What was before the cut is whole.
        XCTAssertEqual(Fixture.contents(outcome.destination), ["a.txt"])
        XCTAssertEqual(try Fixture.text(at: outcome.destination.appendingPathComponent("a.txt")), "abcdef")

        // Cut inside the closing record only: the data is all there and may come out whole.
        try await assertCompleteMeansComplete(try Fixture.write(whole.prefix(whole.count - 20), named: "trimmed.zip", in: root), to: "trimmed")
        try await assertCompleteMeansComplete(try Fixture.write(whole.prefix(whole.count / 3), named: "third.zip", in: root), to: "third")
    }

    func testVerifyingReadsEverythingAndNamesWhatIsDamaged() async throws {
        var bytes = [UInt8](Fixture.zip([.text("a.txt", "abcdef"), .text("b.txt", "ghijkl")]))
        bytes[35] ^= 0xFF
        let damaged = try await open(Data(bytes), "damaged.zip")
        let problems = try await damaged.verify()
        XCTAssertEqual(problems, [EntryProblem(path: "a.txt", reason: "corrupted data")])

        let whole = try await open(Fixture.zip([.text("a.txt", "abcdef"), .folder("d"), .text("d/b.txt", "x")]), "whole.zip")
        let verified = try await whole.verify()
        XCTAssertEqual(verified, [])
        let tar = try await open(Fixture.tar([.text("x.txt", "hello"), .link("l", to: "x.txt")]), "x.tar")
        let tarProblems = try await tar.verify()
        XCTAssertEqual(tarProblems, [])
        // Nothing was written anywhere: testing is reading.
        XCTAssertEqual(Fixture.contents(root).sorted(), ["damaged.zip", "whole.zip", "x.tar"])
    }

    func testWritingOneEntryOut() async throws {
        let opened = try await open(Fixture.zip([.text("notes.txt", "drag me")]), "drag.zip")
        let target = file("dropped.txt")
        try await opened.write(opened.info.entries[0], to: target)
        XCTAssertEqual(try Fixture.text(at: target), "drag me")
        do {
            try await opened.write(opened.info.entries[0], to: target)
            XCTFail("expected the existing file to be kept")
        } catch ArchiveError.io { }
        XCTAssertEqual(try Fixture.text(at: target), "drag me")
    }

    func testCancellingLeavesNothingBehind() async throws {
        var members: [Fixture.ZipMember] = []
        for i in 0..<30_000 { members.append(.text("f/\(i).txt", String(repeating: "x", count: 200))) }
        let opened = try await open(Fixture.zip(members), "many.zip")

        let started = ProgressFlag()
        let destination = root.appendingPathComponent("out", isDirectory: true)
        let task = Task {
            try await opened.extract(to: .folder(destination)) { _ in started.raise() }
        }
        // Cancelled from a thread of its own, as soon as the extraction says it has begun. Waited for from here,
        // in the pool its workers run in, it would be a race for a turn: a machine of four cores or fewer has
        // a worker for every permit to create a file, none of them ever waits for one, and the first turn this
        // test gets is after they are done (seen on the build server; not on a machine with more cores).
        Thread.detachNewThread {
            for _ in 0..<60_000 {
                if started.isRaised {
                    task.cancel()
                    return
                }
                usleep(1_000)
            }
        }
        do {
            _ = try await task.value
            XCTFail("expected the cancelled extraction to fail")
        } catch ArchiveError.cancelled { }
        XCTAssertFalse(Fixture.exists(destination))
        XCTAssertEqual(leftovers(), [])
    }

    func testStem() {
        XCTAssertEqual(Naming.stem(of: "Backup.7z.001"), "Backup")
        XCTAssertEqual(Naming.stem(of: "photos.tar.gz"), "photos")
        XCTAssertEqual(Naming.stem(of: "Report.zip"), "Report")
        XCTAssertEqual(Naming.stem(of: "no-extension"), "no-extension")
        XCTAssertEqual(Naming.stem(of: "archive.tgz"), "archive")
        XCTAssertEqual(Naming.stem(of: "release.2026"), "release")
    }
}

/// Tells the test that the extraction has started reporting.
private final class ProgressFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false

    var isRaised: Bool {
        lock.lock()
        defer { lock.unlock() }
        return raised
    }

    func raise() {
        lock.lock()
        raised = true
        lock.unlock()
    }
}
