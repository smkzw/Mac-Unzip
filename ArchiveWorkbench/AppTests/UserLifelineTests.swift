import AppKit
import ArchiveKit
import XCTest
@testable import MacUnzip

@MainActor
final class UserLifelineTests: XCTestCase {
    private var root: URL!
    private var app: AppModel!
    private var saved: [String: Any?] = [:]
    private let fm = FileManager.default

    override func setUp() async throws {
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for key in ["recent.archives", "extraction.conflict", "extraction.container", "extraction.recent",
                    AppPreferences.Key.skipSystemJunk, AppPreferences.Key.revealAfterExtraction,
                    AppPreferences.Key.createFormat, AppPreferences.Key.createLevel, AppPreferences.Key.createEncryptNames] {
            saved.updateValue(UserDefaults.standard.object(forKey: key), forKey: key)
            UserDefaults.standard.removeObject(forKey: key)
        }
        AppPreferences.defaultConflictPolicy = .keepBoth
        app = AppModel(engine: ArchiveEngine(configuration: .ephemeral),
                       passwordBook: PasswordBookStore(backend: InMemoryPasswordStorageBackend()))
    }

    override func tearDown() async throws {
        app.sessions.forEach { app.close($0) }
        for (key, value) in saved { UserDefaults.standard.set(value, forKey: key) }
        try fm.removeItem(at: root)
    }

    private struct Timeout: Error { let line: UInt }
    private func waitFor(line: UInt = #line, _ condition: () -> Bool) async throws {
        let limit = ContinuousClock.now.advanced(by: .seconds(15))
        while !condition() {
            guard ContinuousClock.now < limit else { throw Timeout(line: line) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func file(_ name: String, _ text: String = "document") throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func archive(_ name: String, _ inputs: [URL], format: CreationRequest.Format = .zip,
                         password: String? = nil, hidden: Bool = false) async throws -> URL {
        var request = CreationRequest(folder: root, name: name, format: format, inputs: inputs)
        request.password = password.map { SecurePassword($0) }
        request.encryptFileNames = hidden
        return try await app.engine.create(request).archives[0]
    }

    private func opened(_ url: URL) async throws -> DocumentSession {
        app.open(url)
        let session = try XCTUnwrap(app.current)
        try await waitFor { session.isReady && !session.rows.isEmpty }
        return session
    }

    func testPasswordBookSilentOpenQueueLimitsAndVerifiedSave() async throws {
        let secret = UUID().uuidString
        let book = app.passwordBook
        let right = try book.save(password: secret, label: "Project")
        let wrong = try book.save(password: UUID().uuidString, label: "Other")
        try book.recordHit(id: wrong.id, at: Date(timeIntervalSince1970: 1))
        XCTAssertEqual(book.entries().first?.id, wrong.id)
        let zip = try await archive("zip", [file("one.txt")], password: secret)
        let hidden = try await archive("hidden", [file("two.txt")], format: .sevenZip, password: secret, hidden: true)
        let visible = try await archive("visible", [file("three.txt")], format: .sevenZip, password: secret)
        for url in [zip, hidden, visible] {
            let session = try await opened(url)
            XCTAssertEqual(session.autoUnlockedLabel, "Project")
            XCTAssertTrue(session.canDragOut)
            XCTAssertNil(session.lock)
            XCTAssertEqual(book.entries().first?.id, right.id)
            XCTAssertNotNil(book.entries().first?.lastHitAt)
            XCTAssertEqual(String(reflecting: session), "<redacted>")
            app.close(session)
        }

        let destination = try folder("batch")
        let before = try XCTUnwrap(book.entries().first?.lastHitAt)
        app.extractAll([zip, hidden, visible], destination: .into(destination))
        guard case let .queue(queue) = app.prompt else { return XCTFail("missing queue") }
        queue.start()
        try await waitFor { !queue.isRunning }
        XCTAssertEqual(queue.doneCount, 3)
        XCTAssertEqual(queue.jobs.compactMap(\.autoUnlockedLabel), Array(repeating: "Project", count: 3))
        XCTAssertGreaterThan(try XCTUnwrap(book.entries().first?.lastHitAt), before)
        for name in ["one.txt", "two.txt", "three.txt"] {
            XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(name)), Data("document".utf8))
        }
        for value: Any in [book, book.orderedCandidates(limit: 2), queue.jobs, SecurePassword(secret), app.toast as Any] {
            XCTAssertFalse(String(describing: value).contains(secret))
            XCTAssertFalse(String(reflecting: value).contains(secret))
        }
        XCTAssertFalse(UserDefaults.standard.dictionaryRepresentation().description.contains(secret))
        app.prompt = nil

        for limited in [PasswordBookStore(backend: InMemoryPasswordStorageBackend(), maxCandidates: 1),
                        PasswordBookStore(backend: InMemoryPasswordStorageBackend(), timeBudget: 0.000001)] {
            try limited.save(password: secret, label: "Second")
            let first = try limited.save(password: UUID().uuidString, label: "First")
            try limited.recordHit(id: first.id)
            let model = AppModel(engine: app.engine, passwordBook: limited)
            model.open(hidden)
            let session = try XCTUnwrap(model.current)
            try await waitFor { session.lock != nil }
            XCTAssertEqual(session.lock?.attempts, 0)
            model.close(session)
        }

        try book.delete(id: right.id)
        for url in [hidden, visible, zip] {
            app.open(url)
            let session = try XCTUnwrap(app.current)
            if url != hidden {
                try await waitFor { session.isReady }
                XCTAssertFalse(session.canDragOut)
                session.extract(to: .folder(try folder("manual")))
            }
            try await waitFor { session.lock != nil }
            session.unlock(password: UUID().uuidString, saveToPasswordBook: true, label: "Bad")
            try await waitFor { session.lock?.attempts == 1 }
            XCTAssertEqual(book.entries().map(\.id), [wrong.id])
            session.unlock(password: secret, saveToPasswordBook: true, label: "Saved")
            try await waitFor { session.canDragOut && (url == hidden || session.lastExtractionReport != nil) }
            XCTAssertFalse(session.passwordSaveFailed)
            app.close(session)
            let again = try await opened(url)
            XCTAssertEqual(again.autoUnlockedLabel, "Saved")
            app.close(again)
            try book.delete(id: XCTUnwrap(book.entries().first?.id))
        }
    }

    func testInspectorUsesLatePasswordOrResumesAfterManualSave() async throws {
        for mode in ["classic", "aes", "visible7z"] {
            let secret = UUID().uuidString
            var request = CreationRequest(folder: root, name: mode, format: mode == "visible7z" ? .sevenZip : .zip,
                                          inputs: [try file(mode + ".txt")])
            request.password = SecurePassword(secret)
            request.encryptFileNames = false
            let url: URL
            if mode == "classic" {
                url = root.appendingPathComponent("classic.zip")
                let process = Process()
                process.executableURL = try XCTUnwrap(Bundle.main.url(forResource: "7zz", withExtension: nil, subdirectory: "Binaries"))
                process.currentDirectoryURL = root
                process.arguments = ["a", "-p", "-mem=ZipCrypto", url.path, request.inputs[0].lastPathComponent]
                let input = Pipe()
                process.standardInput = input
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run()
                input.fileHandleForWriting.write(Data((secret + "\n" + secret + "\n").utf8))
                try input.fileHandleForWriting.close()
                process.waitUntilExit()
                XCTAssertEqual(process.terminationStatus, 0)
            } else {
                url = try await app.engine.create(request).archives[0]
            }
            for automatic in [true, false] {
                let session = try await opened(url)
                let id = try XCTUnwrap(session.rows.first?.id)
                session.selection = [id]
                XCTAssertFalse(session.canDragOut)
                if automatic { try app.passwordBook.save(password: secret, label: "") }
                var files: [URL] = []
                await session.previewFile(for: id) { files.append($0) }
                if automatic {
                    XCTAssertEqual(session.autoUnlockedLabel, "")
                } else {
                    XCTAssertNotNil(session.lock)
                    XCTAssertTrue(files.isEmpty)
                    session.unlock(password: UUID().uuidString, saveToPasswordBook: true, label: "bad")
                    try await waitFor { session.lock?.attempts == 1 }
                    XCTAssertTrue(app.passwordBook.entries().isEmpty)
                    session.unlock(password: secret, saveToPasswordBook: true, label: "saved")
                    try await waitFor { !files.isEmpty || session.lock != nil }
                }
                XCTAssertNil(session.lock)
                XCTAssertTrue(session.canDragOut)
                XCTAssertEqual(files.count, 1)
                XCTAssertEqual(try Data(contentsOf: XCTUnwrap(files.first)), Data("document".utf8))
                let record = try XCTUnwrap(app.passwordBook.entries().first)
                XCTAssertEqual(record.label, automatic ? "" : "saved")
                XCTAssertTrue(try app.passwordBook.password(for: record.id) == secret)
                app.close(session)
                try app.passwordBook.delete(id: record.id)
            }
        }
    }

    func testSelectedZIPMemberUsesItsOwnPasswordForExtractionOpenAndPreview() async throws {
        let one = UUID().uuidString, two = UUID().uuidString
        let url = try await archive("dual", [file("one.txt", "x")], password: one)
        let second = try file("two.txt", "other document")
        let process = Process()
        process.executableURL = try XCTUnwrap(Bundle.main.url(forResource: "7zz", withExtension: nil, subdirectory: "Binaries"))
        process.currentDirectoryURL = root
        process.arguments = ["a", "-p", "-mem=AES256", url.path, second.lastPathComponent]
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        input.fileHandleForWriting.write(Data((two + "\n" + two + "\n").utf8))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)

        let record = try app.passwordBook.save(password: one, label: "first")
        for action in ["extract", "open", "preview", "lateSecond", "automatic"] {
            let session = try await opened(url)
            let id = try XCTUnwrap(session.info?.entries.first { $0.name == "two.txt" }?.id)
            session.selection = [id]
            let out = try folder(action)
            var delivered: URL?
            if action == "lateSecond" || action == "automatic" {
                if action == "lateSecond" {
                    XCTAssertEqual(session.autoUnlockedLabel, "first")
                    try app.passwordBook.save(password: two, label: "second")
                } else {
                    XCTAssertNil(session.autoUnlockedLabel)
                }
                await session.previewFile(for: id) { delivered = $0 }
                XCTAssertEqual(session.autoUnlockedLabel, "second")
            } else {
                XCTAssertEqual(session.autoUnlockedLabel, "first")
                switch action {
                case "extract": session.extract(scope: .selected([id]), to: .folder(out))
                case "open": session.unpack([id], for: .open) { delivered = $0.first }
                default: await session.previewFile(for: id) { delivered = $0 }
                }
                try await waitFor { session.lock != nil }
                XCTAssertNil(session.autoUnlockedLabel)
                session.unlock(password: two)
                try await waitFor { session.lock != nil || delivered != nil || session.lastExtractionReport != nil }
                if action == "extract" {
                    XCTAssertEqual(session.lastExtractionReport?.publishedFiles, 1)
                    delivered = out.appendingPathComponent("two.txt")
                }
            }
            XCTAssertNil(session.lock)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(delivered)), Data("other document".utf8))
            app.close(session)
            if action == "lateSecond" { try app.passwordBook.delete(id: record.id) }
        }
    }

    func testOversizedBookCandidatesAllowLaterHitsAndManualFallback() async throws {
        let secret = UUID().uuidString
        let url = try await archive("hidden", [file("a")], format: .sevenZip, password: secret, hidden: true)
        let book = PasswordBookStore(backend: InMemoryPasswordStorageBackend(), maxCandidates: 1)
        let right = try book.save(password: secret, label: "correct")
        for text in [String(repeating: "x", count: 4097), String(repeating: "字", count: 1366)] {
            let long = try book.save(password: text, label: "long")
            try book.recordHit(id: long.id)
            XCTAssertEqual(book.entries().first?.id, long.id)
            let (_, label) = try await book.open(url, engine: app.engine, password: nil)
            XCTAssertEqual(label, "correct")
        }
        try book.delete(id: right.id)
        let model = AppModel(engine: app.engine, passwordBook: book)
        model.open(url)
        let session = try XCTUnwrap(model.current)
        defer { model.close(session) }
        try await waitFor { session.lock != nil }
        session.unlock(password: secret)
        try await waitFor { session.isReady }
        XCTAssertTrue(session.canDragOut)

        var config = EngineConfiguration.ephemeral
        config.budget = ResourceBudget(maxExpandedBytes: 1, maxEntries: 10, maxDepth: 10, maxRatio: 100, overrideAllowed: false)
        try book.save(password: secret, label: "correct")
        let (limited, _) = try await book.open(url, engine: ArchiveEngine(configuration: config), password: nil)
        do {
            _ = try await limited.extract(to: .into(root))
            XCTFail("A real archive size limit must still stop extraction")
        } catch ArchiveError.resourceLimit("totalBytes") {}
    }

    func testQueueCancellationReleasesSubmittedPasswordBeforeWorkerRuns() async throws {
        let secret = UUID().uuidString
        let url = try await archive("locked", [file("file")], password: secret)
        let queue = ExtractionQueue(urls: [url, url], in: app, destination: .into(try folder("cancel")))
        queue.start()
        try await waitFor { !queue.isRunning }
        XCTAssertEqual(queue.lockedCount, 2)
        queue.unlock(1, with: secret)
        XCTAssertNotNil(queue.jobs[1].password)
        queue.cancel()
        XCTAssertTrue(queue.jobs.allSatisfy { $0.password == nil })
        XCTAssertEqual(queue.cancelledCount, 2)
        try await waitFor { !queue.isRunning }
    }

    func testCreationAndClosedTabReleaseSecretsWhilePromiseRemainsUsable() async throws {
        let secret = UUID().uuidString
        let model = CreateModel(inputs: [try file("safe.txt")], in: app, format: .zip)
        for action in ["disable", "cancel", "create"] {
            model.encrypt = true
            model.password = secret
            model.confirmation = secret
            switch action {
            case "disable": model.encrypt = false
            case "cancel": model.cancel()
            default:
                model.start()
                XCTAssertTrue(model.password.isEmpty && model.confirmation.isEmpty)
                let inputs = model.inputs
                model.remove(inputs[0])
                model.add([root])
                XCTAssertEqual(model.inputs, inputs)
                try await waitFor { !model.isRunning }
            }
            XCTAssertTrue(model.password.isEmpty && model.confirmation.isEmpty)
        }
        try app.passwordBook.save(password: secret, label: "")
        let session = try await opened(XCTUnwrap(model.result?.archives.first))
        XCTAssertTrue(session.canDragOut)
        let provider = try XCTUnwrap(session.promise(for: XCTUnwrap(session.rows.first?.id)))
        app.close(session)
        XCTAssertNil(session.archive)
        XCTAssertNil(session.password)
        XCTAssertFalse(session.canDragOut)
        let output = try folder("drop").appendingPathComponent("safe.txt")
        try await writePromise(provider, to: output)
        XCTAssertEqual(try Data(contentsOf: output), Data("document".utf8))
    }

    private func writePromise(_ provider: NSFilePromiseProvider, to output: URL) async throws {
        let promise = try XCTUnwrap(provider.delegate as? EntryPromise)
        try await promise.filePromiseProvider(NSFilePromiseProvider(fileType: provider.fileType, delegate: promise),
                                              writePromiseTo: output)
    }

    func testExplicitSidecarNamedFilePromisePreservesBytes() async throws {
        let previous = AppPreferences.hideSystemJunkInBrowser
        defer { app.hideSystemJunkInBrowser = previous }
        app.hideSystemJunkInBrowser = false
        var request = CreationRequest(folder: root, name: "sidecar", format: .zip, inputs: [try file("._.hidden")])
        request.excludeMetadata = false
        let session = try await opened(app.engine.create(request).archives[0])
        let provider = try XCTUnwrap(session.promise(for: XCTUnwrap(session.rows.first?.id)))
        let output = try folder("drop").appendingPathComponent("._.hidden")
        try await writePromise(provider, to: output)
        session.endDrag()
        XCTAssertEqual(try Data(contentsOf: output), Data("document".utf8))
    }

    func testOnlyPolicySkipsDoNotOfferToRevealAnOutput() {
        var report = ExtractionReport()
        report.skippedUnsafe = 1
        report.skippedSystemJunkCount = 1
        let toast = AppModel.extractionToast(for: report, destination: root)
        XCTAssertFalse(toast.showsReveal)
        XCTAssertEqual(toast.symbol, "info.circle")
        XCTAssertTrue(toast.text.contains(L("没有可安全解压的项目")))
        XCTAssertTrue(toast.text.contains(L("已跳过 %lld 个系统文件", 1)))
    }

    func testNestedExtractionSurvivesParentScratchCleanup() async throws {
        let child = try await archive("child", [file("notes.txt")])
        let parent = try await opened(archive("outer", [child]))
        let entry = try XCTUnwrap(parent.info?.entries.first)
        let scratch = try await parent.scratchFile(for: entry.id).deletingLastPathComponent()
        XCTAssertTrue(fm.fileExists(atPath: scratch.path))
        parent.openNested(entry)
        try await waitFor { self.app.current?.isNested == true && self.app.current?.isReady == true }
        let session = try XCTUnwrap(app.current)
        let target = try folder("output")
        session.extract(to: .folder(target))
        try await waitFor { session.lastExtractionReport?.publishedFiles == 1 }
        let notes = target.appendingPathComponent("notes.txt")
        XCTAssertEqual(try Data(contentsOf: notes), Data("document".utf8))
        try Data("user edits".utf8).write(to: notes)
        app.close(parent)
        try await waitFor { !self.fm.fileExists(atPath: scratch.path) }
        XCTAssertEqual(try Data(contentsOf: notes), Data("user edits".utf8))
        XCTAssertTrue(fm.fileExists(atPath: session.url.path))
        XCTAssertEqual(session.protectionCapability, .saveAsCopyOnly(reason: .nested))
        XCTAssertFalse(session.isEditable)
        XCTAssertThrowsError(try session.rebuildProtection(.init(newPassword: SecurePassword("new")),
                                                           expectedArchiveVersion: session.archiveVersion))
    }

    @MainActor
    private final class ObservationBox {
        var item: ConflictItem?
        func record(_ item: ConflictItem) { self.item = item }
    }

    func testOverwriteChecksVersionAndRollsBackEarlierPublication() async throws {
        let session = try await opened(archive("race", [file("a.txt"), file("z.txt")]))
        let dest = try folder("dest")
        let existing = try file("dest/z.txt", "original")
        let decisions = AsyncStream<ConflictDecision>.makeStream()
        let conflicts = ObservationBox()
        let policy = ConflictPolicy.ask { item in
            await conflicts.record(item)
            for await decision in decisions.stream { return decision }
            return .cancel
        }
        session.extract(to: .folder(dest), overrides: ExtractionOverrides(conflictPolicy: policy))
        defer { decisions.continuation.finish() }
        try await waitFor { conflicts.item != nil }
        XCTAssertEqual(conflicts.item?.destination.path, existing.path)
        let external = Process()
        external.executableURL = URL(fileURLWithPath: "/bin/cp")
        external.arguments = [try file("new", "external revision").path, existing.path]
        try external.run()
        external.waitUntilExit()
        XCTAssertEqual(external.terminationStatus, 0)
        decisions.continuation.yield(.overwrite)
        try await waitFor { self.app.prompt != nil && !session.busy }
        guard case let .failure(error, _) = app.prompt else { return XCTFail("missing failure") }
        XCTAssertEqual(error, Failure.from(ArchiveError.outputExists))
        XCTAssertEqual(try Data(contentsOf: existing), Data("external revision".utf8))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dest.path), ["z.txt"])
        XCTAssertNil(session.lastExtractionReport)
    }

    func testSafetySummaryCleanPanelSmartFolderAndRawExtraction() async throws {
        let source = root.appendingPathComponent("bundle.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", """
        import io, sys, zipfile
        nested = io.BytesIO()
        with zipfile.ZipFile(nested, 'w') as z: z.writestr('inner.txt', b'nested')
        with zipfile.ZipFile(sys.argv[1], 'w') as z:
            z.writestr('Report/', b'')
            z.writestr('Report/doc.txt', b'content')
            z.writestr('__MACOSX/Report/._doc.txt', b'fork')
            z.writestr('Report/.DS_Store', b'finder')
            z.writestr('Report/Thumbs.db', b'windows')
            z.writestr('../nested.zip', nested.getvalue())
        """, source.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let session = try await opened(source)
        let summary = try XCTUnwrap(session.safetySummary)
        XCTAssertEqual(summary.totalEntries, 6)
        XCTAssertEqual(summary.fileCount, 5)
        XCTAssertEqual(summary.folderCount, 1)
        XCTAssertEqual(summary.nestedArchiveCount, 1)
        XCTAssertEqual(summary.systemJunkCount, 3)
        XCTAssertEqual(summary.unsafePathCount, 1)
        XCTAssertEqual(summary.symlinkCount, 0)
        XCTAssertTrue(AppPreferences.skipSystemJunk)
        let (_, accessory) = app.makeDestinationPanel(for: session, selection: [])
        XCTAssertEqual(accessory.createFolderCheckbox.state, .off)
        XCTAssertEqual(accessory.makeOverrides()?.skipSystemJunk, true)
        accessory.skipSystemJunk = false
        XCTAssertEqual(accessory.createFolderCheckbox.state, .on)
        XCTAssertEqual(accessory.makeOverrides()?.skipSystemJunk, false)
        accessory.skipSystemJunk = true
        XCTAssertEqual(accessory.createFolderCheckbox.state, .off)
        let out = try folder("clean")
        session.extract(to: .folder(out), overrides: accessory.makeOverrides())
        try await waitFor { session.lastExtractionReport != nil }
        XCTAssertEqual(session.lastExtractionReport?.skippedSystemJunkCount, 3)
        XCTAssertEqual(session.lastExtractionReport?.skippedUnsafe, 1)
        XCTAssertEqual(session.lastExtractionReport?.publishedFiles, 1)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: out.path), ["Report"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: out.appendingPathComponent("Report").path), ["doc.txt"])
        let batch = try folder("batch")
        let queue = ExtractionQueue(urls: [source], in: app, destination: .into(batch))
        queue.start()
        try await waitFor { !queue.isRunning }
        XCTAssertEqual(queue.jobs.first?.report?.skippedSystemJunkCount, 3)
        XCTAssertEqual(queue.jobs.first?.report?.publishedFiles, 1)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: batch.appendingPathComponent("Report").path), ["doc.txt"])

        AppPreferences.skipSystemJunk = false
        let raw = try folder("raw")
        session.extractToFolder(raw)
        try await waitFor { session.lastExtractionReport?.publishedFiles == 4 }
        XCTAssertEqual(session.lastExtractionReport?.skippedSystemJunkCount, 0)
        for path in ["Report/doc.txt", "Report/Thumbs.db", "Report/.DS_Store", "__MACOSX/Report/._doc.txt"] {
            XCTAssertTrue(fm.fileExists(atPath: raw.appendingPathComponent("bundle/" + path).path))
        }
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("nested.zip").path))
    }

    func testWindowDropPromiseEditingAndSourceReplacement() async throws {
        let url = try await archive("edit", [file("start.txt")])
        let input = DropInput(batchID: UUID().uuidString, urls: [url], target: .globalBlank)
        XCTAssertTrue(app.receive(input))
        XCTAssertFalse(app.receive(input))
        let session = try XCTUnwrap(app.current)
        try await waitFor { !session.rows.isEmpty }
        let id = try XCTUnwrap(session.rows.first?.id)
        let provider = try XCTUnwrap(session.promise(for: id))
        let promise = try XCTUnwrap(provider.delegate as? EntryPromise)
        XCTAssertNotNil(promise.exportSession)
        let output = try folder("finder").appendingPathComponent("start.txt")
        try await promise.filePromiseProvider(NSFilePromiseProvider(fileType: provider.fileType, delegate: promise), writePromiseTo: output)
        session.endDrag()
        XCTAssertEqual(try Data(contentsOf: output), Data("document".utf8))

        let addition = try file("added.txt", "new")
        XCTAssertTrue(app.receive(DropInput(batchID: UUID().uuidString, urls: [addition],
                                            target: .archiveDirectory(sessionID: session.id, nodeID: nil))))
        try await waitFor { session.info?.entries.count == 2 && !session.busy }
        let added = try XCTUnwrap(session.info?.entries.first { $0.name == "added.txt" })
        session.rename(added.id, to: "renamed.txt")
        try await waitFor { session.info?.entries.contains { $0.name == "renamed.txt" } == true && !session.busy }
        let changed = try await app.engine.open(url)
        let renamed = try XCTUnwrap(changed.info.entries.first { $0.name == "renamed.txt" })
        let data = try await changed.read(renamed)
        XCTAssertEqual(data, Data("new".utf8))
        session.delete([renamed.id])
        guard case let .delete(_, _, confirm) = app.prompt else { return XCTFail("missing confirmation") }
        app.prompt = nil
        confirm()
        try await waitFor { session.info?.entries.count == 1 && !session.busy }
        let final = try await app.engine.open(url)
        XCTAssertEqual(final.info.entries.map(\.name), ["start.txt"])
        let replacement = try await archive("external", [file("external.txt")])
        let bytes = try Data(contentsOf: replacement)
        try bytes.write(to: url, options: .atomic)
        session.rename(0, to: "stale.txt")
        try await waitFor { self.app.prompt != nil && session.info?.entries.first?.name == "external.txt" }
        guard case let .failure(error, _) = app.prompt else { return XCTFail("missing sourceChanged") }
        XCTAssertEqual(error, Failure.from(ArchiveError.sourceChanged))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }
}
