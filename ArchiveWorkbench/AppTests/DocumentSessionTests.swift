import AppKit
import ArchiveKit
import UniformTypeIdentifiers
import XCTest
@testable import MacUnzip

/// A step that did not finish in time, named.
private struct TimedOut: Error {
    let step: String
}

/// The app's own logic on real archives: what a session does with one, and
/// what it says about it. No window is involved.
@MainActor
final class DocumentSessionTests: XCTestCase {
    private var root: URL!
    private var app: AppModel!
    /// What the test host's settings held before: the app's own, not a copy.
    private var saved: [String: Any?] = [:]

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MacUnzipTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let keys = [
            AppPreferences.Key.extractionDestination, AppPreferences.Key.revealAfterExtraction, AppPreferences.Key.createFormat,
            AppPreferences.Key.createLevel, AppPreferences.Key.createEncryptNames, AppPreferences.Key.showPreview,
            AppPreferences.Key.viewMode, AppPreferences.Key.sort, "recent.archives",
            "extraction.conflict", "extraction.container", "extraction.recent",
        ]
        for key in keys {
            saved[key] = UserDefaults.standard.object(forKey: key)
            UserDefaults.standard.removeObject(forKey: key)
        }
        AppPreferences.defaultConflictPolicy = .keepBoth // These model tests do not drive a conflict sheet.
        let engine = ArchiveEngine(configuration: EngineConfiguration(
            cacheDirectory: root.appendingPathComponent("index", isDirectory: true),
            journalDirectory: root.appendingPathComponent("journal", isDirectory: true)
        ))
        app = AppModel(engine: engine)
    }

    override func tearDown() async throws {
        for (key, value) in saved {
            if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        try? FileManager.default.removeItem(at: root)
    }

    /// Work is done a moment after it is asked for: wait for its result.
    private func settle(_ step: String = "the work", timeout: TimeInterval = 30, until done: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
        while !done() {
            if ContinuousClock.now > deadline {
                XCTFail("\(step) did not finish in \(timeout) s")
                throw TimedOut(step: step)
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testCreateCancellationAndUnsupportedFormatReset() async throws {
        let input = root.appendingPathComponent("input.txt")
        try Data(repeating: 65, count: 1 << 20).write(to: input)
        let model = CreateModel(inputs: [input], in: app, format: .zip)
        model.encrypt = true
        model.split = true
        model.password = "mismatch"
        model.format = .tar
        XCTAssertFalse(model.encrypt)
        XCTAssertFalse(model.split)
        XCTAssertEqual(model.password, "")
        XCTAssertNil(model.problem)
        model.start()
        model.cancel()
        try await settle("create cancellation") { !model.isRunning }
        XCTAssertNil(model.failure)
    }

    func testDeletePromptKeepsActualCountBeyondNamePreview() async throws {
        let source = root.appendingPathComponent("ten")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        for n in 0..<10 { try Data("x".utf8).write(to: source.appendingPathComponent("\(n).txt")) }
        let request = CreationRequest(folder: root, name: "ten", format: .zip, inputs: [source])
        let archive = try await app.engine.create(request)
        let session = try await opened(archive.archives[0])
        let ids = session.info!.entries.filter { $0.isRegularFile }.map(\.id)
        session.delete(ids)
        guard case let .delete(names, totalCount, _) = app.prompt else { return XCTFail("Missing prompt") }
        XCTAssertEqual(names.count, 4)
        XCTAssertEqual(totalCount, 10)
    }

    /// A folder (`README.md`, `docs/guide.pdf`, `docs/notes.txt`) archived under its own name.
    private func fixture(_ name: String, password: String? = nil, format: CreationRequest.Format = .zip) async throws -> URL {
        let source = root.appendingPathComponent(name, isDirectory: true)
        let docs = source.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try Data("readme".utf8).write(to: source.appendingPathComponent("README.md"))
        // Bytes that do not compress: a run of one byte would trip the zip-bomb guard.
        try Self.noise(count: 50_000).write(to: docs.appendingPathComponent("guide.pdf"))
        try Self.noise(count: 900).write(to: docs.appendingPathComponent("notes.txt"))
        var request = CreationRequest(folder: root, name: name, format: format, inputs: [source])
        request.password = password.map(SecurePassword.init)
        return try await app.engine.create(request).archives[0]
    }

    private func opened(_ archive: URL) async throws -> DocumentSession {
        let session = DocumentSession(url: archive, in: app)
        try await settle("opening", until: { session.isReady && !session.rows.isEmpty })
        return session
    }

    /// Pseudo-random bytes, the same on every run (SplitMix64).
    private static func noise(count: Int) -> Data {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        var bytes = [UInt8]()
        bytes.reserveCapacity(count)
        while bytes.count < count {
            state &+= 0x9E37_79B9_7F4A_7C15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
            mixed ^= mixed >> 31
            withUnsafeBytes(of: mixed) { bytes.append(contentsOf: $0) }
        }
        return Data(bytes.prefix(count))
    }

    private func names(_ session: DocumentSession) -> [String] { session.rows.map(\.name) }

    /// What the app said once it was done: a toast, or a failure it is showing.
    /// What it should have said is written L("…") here as in the app: the system
    /// may be in any language, and so are both.
    private var said: String {
        "\(app.toast?.text ?? "no toast") | \(app.prompt.map { String(describing: $0) } ?? "no prompt")"
    }

    /// Waits for the session to finish and report; fails with what it said if that was a failure.
    private func finished(_ session: DocumentSession, _ step: String) async throws {
        try await settle(step, until: { !session.busy && (app.toast != nil || app.prompt != nil || session.lock != nil) })
        if app.prompt != nil || session.lock != nil { XCTFail("\(step): \(said) · lock attempts \(session.lock?.attempts ?? -1)") }
    }

    // MARK: Browsing

    func testOpeningShowsTheTopLevelAndFoldersOpenInPlace() async throws {
        let session = try await opened(try await fixture("项目"))
        XCTAssertEqual(names(session), ["项目"])
        XCTAssertEqual(session.info?.formatName, "ZIP")
        XCTAssertEqual(session.tree?.breadcrumb(to: nil).map(\.name), [""])
        XCTAssertFalse(session.canGoBack)

        let folder = session.rows[0].id
        session.enter(folder)
        try await settle("entering", until: { session.rows.count == 2 })
        XCTAssertEqual(names(session), ["docs", "README.md"])
        XCTAssertEqual(session.tree?.breadcrumb(to: session.folder).map(\.name), ["", "项目"])
        XCTAssertTrue(session.canGoBack)
        XCTAssertFalse(session.canGoForward)

        XCTAssertTrue(session.goUp())
        try await settle("going up", until: { session.folder == nil && names(session) == ["项目"] })
        // Going up is a new place, not a step back: there is nothing to go forward to.
        XCTAssertFalse(session.canGoForward)

        XCTAssertTrue(session.goBack())
        try await settle("going back", until: { session.folder == folder && session.rows.count == 2 })
        XCTAssertTrue(session.goForward())
        try await settle("going forward", until: { session.folder == nil && names(session) == ["项目"] })
        XCTAssertFalse(session.goForward())
        // Already at the top: the caller reveals the archive instead.
        XCTAssertFalse(session.goUp())
    }

    func testSortingChangesTheOrderAndIsRemembered() async throws {
        let session = try await opened(try await fixture("排序"))
        session.enter(session.rows[0].id)
        try await settle("entering", until: { session.rows.count == 2 })
        session.enter(session.rows.first { $0.name == "docs" }!.id)
        try await settle("entering docs", until: { session.rows.count == 2 && session.rows.allSatisfy { !$0.isDirectory } })
        XCTAssertEqual(names(session), ["guide.pdf", "notes.txt"])

        var version = session.rowsVersion
        session.sort = SortRule(key: .name, ascending: false)
        try await settle("descending", until: { session.rowsVersion > version })
        XCTAssertEqual(names(session), ["notes.txt", "guide.pdf"])

        version = session.rowsVersion
        session.sort = SortRule(key: .size, ascending: false)
        try await settle("by size", until: { session.rowsVersion > version })
        XCTAssertEqual(names(session), ["guide.pdf", "notes.txt"])
        XCTAssertEqual(AppPreferences.sort, SortRule(key: .size, ascending: false))
    }

    func testSearchNarrowsTheWholeArchiveAndClearingRestoresTheFolder() async throws {
        let session = try await opened(try await fixture("搜索"))
        session.searchText = "txt"
        try await settle("searching", until: { session.matches != nil })
        XCTAssertEqual(names(session), ["notes.txt"])
        XCTAssertEqual(session.matches, 1)
        XCTAssertTrue(session.isSearching)

        session.searchText = ""
        try await settle("clearing", until: { session.matches == nil && names(session) == ["搜索"] })
        XCTAssertEqual(session.folder, nil)
        XCTAssertEqual(session.searchText, "")
    }

    func testASelectionSurvivesResortingAndLeavingTheSearch() async throws {
        let session = try await opened(try await fixture("选择"))
        session.enter(session.rows[0].id)
        try await settle("entering", until: { session.rows.count == 2 })
        let readme = session.rows.first { $0.name == "README.md" }!.id
        session.selection = [readme]
        var version = session.rowsVersion
        session.sort = SortRule(key: .name, ascending: false)
        try await settle("sorting", until: { session.rowsVersion > version })
        XCTAssertEqual(names(session), ["docs", "README.md"])
        XCTAssertEqual(session.selection, [readme])

        version = session.rowsVersion
        session.enter(session.rows.first { $0.name == "docs" }!.id)
        try await settle("entering docs", until: { session.rowsVersion > version && session.rows.allSatisfy { !$0.isDirectory } })
        XCTAssertEqual(session.selection, [])
    }

    // MARK: Dragging out

    /// What the Finder is handed when an item is dragged out of the list: a
    /// file under its own name, a folder as itself, with nothing of what lies
    /// above it in the archive, whichever way the Finder names the place.
    func testADraggedOutFileAndFolderLandInTheFinderAsThemselves() async throws {
        // How the Finder names where a promised item goes: exactly, or only by its folder.
        let places: [(file: (URL) -> URL, folder: (URL) -> URL)] = (0..<3).map { _ in
            ({ $0.appendingPathComponent("README.md") }, { $0.appendingPathComponent("docs", isDirectory: true) })
        }
        for (format, place) in zip([CreationRequest.Format.zip, .sevenZip, .tarGzip], places) {
            let kind = format.rawValue
            let session = try await opened(try await fixture("项目-\(kind)", format: format))
            guard let project = session.rows.first else { return XCTFail("nothing listed") }
            session.enter(project.id)
            try await settle("entering", until: { session.rows.count == 2 })
            let delivered = root.appendingPathComponent("Delivered-\(kind)", isDirectory: true)
            try FileManager.default.createDirectory(at: delivered, withIntermediateDirectories: true)

            let readme = try XCTUnwrap(session.rows.first { $0.name == "README.md" }, kind)
            let file = try XCTUnwrap(session.promise(for: readme.id), kind)
            let writeFile = try XCTUnwrap(file.delegate as? EntryPromise, kind)
            XCTAssertEqual(writeFile.filePromiseProvider(file, fileNameForType: file.fileType), "README.md")
            try await writeFile.filePromiseProvider(NSFilePromiseProvider(fileType: file.fileType, delegate: writeFile), writePromiseTo: place.file(delivered))
            XCTAssertEqual(try Data(contentsOf: delivered.appendingPathComponent("README.md")), Data("readme".utf8), kind)

            let docs = try XCTUnwrap(session.rows.first { $0.name == "docs" }, kind)
            let promised = try XCTUnwrap(session.promise(for: docs.id), kind)
            XCTAssertEqual(promised.fileType, UTType.folder.identifier)
            let writeFolder = try XCTUnwrap(promised.delegate as? EntryPromise, kind)
            try await writeFolder.filePromiseProvider(NSFilePromiseProvider(fileType: promised.fileType, delegate: writeFolder), writePromiseTo: place.folder(delivered))
            XCTAssertEqual(try names(in: delivered.appendingPathComponent("docs")), ["guide.pdf", "notes.txt"], kind)
            // Nothing else is left where it landed.
            XCTAssertEqual(try names(in: delivered), ["README.md", "docs"], kind)
        }
    }

    /// A folder with nothing below it comes out as that: an empty folder, never
    /// the whole archive.
    func testAnEmptyFolderIsDraggedOutAsAnEmptyFolder() async throws {
        let source = root.appendingPathComponent("空", isDirectory: true)
        try FileManager.default.createDirectory(at: source.appendingPathComponent("空文件夹"), withIntermediateDirectories: true)
        let archive = try await app.engine.create(CreationRequest(folder: root, name: "空", format: .zip, inputs: [source])).archives[0]
        let session = try await opened(archive)
        guard let top = session.rows.first else { return XCTFail("nothing listed") }
        session.enter(top.id)
        try await settle("entering", until: { session.rows.contains { $0.name == "空文件夹" } })
        let delivered = root.appendingPathComponent("Delivered", isDirectory: true)
        try FileManager.default.createDirectory(at: delivered, withIntermediateDirectories: true)

        let empty = try XCTUnwrap(session.rows.first { $0.name == "空文件夹" })
        let promised = try XCTUnwrap(session.promise(for: empty.id))
        XCTAssertEqual(promised.fileType, UTType.folder.identifier)
        let write = try XCTUnwrap(promised.delegate as? EntryPromise)
        try await write.filePromiseProvider(NSFilePromiseProvider(fileType: promised.fileType, delegate: write), writePromiseTo: delivered.appendingPathComponent("空文件夹", isDirectory: true))
        let landed = delivered.appendingPathComponent("空文件夹")
        XCTAssertTrue(FileManager.default.fileExists(atPath: landed.path), "the folder was not written")
        XCTAssertEqual(try names(in: landed), [])
        XCTAssertEqual(try names(in: delivered), ["空文件夹"])
    }

    func testNothingIsDraggedOutOfAnArchiveWaitingForItsPassword() async throws {
        let session = try await opened(try await fixture("加密", password: "test123"))
        XCTAssertNil(session.lock, "the fixture asked before anything was taken out")
        XCTAssertNil(session.promise(for: session.rows[0].id))
    }

    private func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    func testScratchFilesAreIsolatedAcrossSessionsAndVersions() async throws {
        let url = try await fixture("isolated")
        let first = DocumentSession(url: url, in: app)
        let second = DocumentSession(url: url, in: app)
        try await settle(until: { first.isReady && second.isReady })
        let id = try XCTUnwrap(first.info?.entries.first { !$0.isDirectory }?.id)
        let a = try await first.scratchFile(for: id)
        let b = try await second.scratchFile(for: id)
        XCTAssertNotEqual(a, b)
        XCTAssertTrue(a.path.contains("session-\(first.id.uuidString)/v"))
        XCTAssertEqual(try Data(contentsOf: a), try Data(contentsOf: b))
        first.close()
        try await settle(until: { !FileManager.default.fileExists(atPath: a.path) })
        XCTAssertTrue(FileManager.default.fileExists(atPath: b.path))
        second.close()
    }

    func testReopenSupersedesExtractionWithoutLeavingOldActivity() async throws {
        let session = try await opened(try await fixture("generation"))
        let destination = root.appendingPathComponent("generation-output", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let version = session.archiveVersion
        session.extract(to: .folder(destination))
        await Task.yield()
        let previous = session.operationID
        session.reopen(encoding: .automatic)
        XCTAssertNotEqual(session.operationID, previous)
        try await settle(until: { session.isReady && session.archiveVersion > version })
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(session.busy)
        XCTAssertFalse(session.isEditing)
    }

    func testInvalidNonemptySelectionDoesNotExtractEverything() async throws {
        let session = try await opened(try await fixture("selection"))
        let destination = root.appendingPathComponent("empty-output", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        session.extract(selection: [Int.max], to: .folder(destination))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(try names(in: destination), [])
        XCTAssertFalse(session.busy)
    }

    func testControlledOldAdoptionCannotOverwriteNewOperation() async throws {
        let session = try await opened(try await fixture("ordered"))
        var continuation: CheckedContinuation<Void, Never>?
        var oldToken: UUID?
        var finishedTokens = Set<UUID>()
        session.adoptionDidFinish = { finishedTokens.insert($0) }
        session.beforeAdoption = { token in
            if oldToken == nil {
                oldToken = token
                await withCheckedContinuation { continuation = $0 }
            }
        }
        session.reopen(encoding: .automatic)
        try await settle(until: { continuation != nil })
        let version = session.archiveVersion
        session.reopen(encoding: .automatic)
        let newest = session.operationID
        try await settle(until: { session.archiveVersion > version && session.isReady })
        let committedVersion = session.archiveVersion
        let committedRows = session.rows
        let resume = continuation
        continuation = nil
        resume?.resume()
        try await settle(until: { oldToken.map { finishedTokens.contains($0) } == true })
        XCTAssertNotEqual(oldToken, newest)
        XCTAssertEqual(session.operationID, newest)
        XCTAssertEqual(session.archiveVersion, committedVersion)
        XCTAssertEqual(session.rows, committedRows)
        XCTAssertFalse(session.busy)
    }

    func testGalleryFilteringDoesNotClaimSearchWasTruncated() async throws {
        let session = try await opened(try await fixture("search"))
        session.viewMode = .gallery
        session.searchText = "docs"
        try await settle(until: { session.matches != nil })
        XCTAssertGreaterThan(session.matches ?? 0, session.rows.count)
        XCTAssertFalse(session.isSearchTruncated)
    }

    func testOptionMixedBatchKeepsBothPromptsInOrder() async throws {
        let zip = try await fixture("mixed")
        let file = root.appendingPathComponent("input.txt")
        try Data("input".utf8).write(to: file)
        XCTAssertTrue(app.receive(DropInput(batchID: "mixed", urls: [zip, file], target: .welcome, modifiers: .option)))
        guard case .queue = app.prompt else { return XCTFail("extraction queue must appear first") }
        app.prompt = nil
        try await settle(until: { if case .create = app.prompt { return true }; return false })
    }

    func testMultiPromiseNormalizationSurvivesTabCloseAndPublishesEmptyFolders() async throws {
        let source = root.appendingPathComponent("payload")
        for dir in ["a/deep", "b", "empty"] {
            try FileManager.default.createDirectory(at: source.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        try Data("first".utf8).write(to: source.appendingPathComponent("a/deep/same.txt"))
        try Data("second".utf8).write(to: source.appendingPathComponent("b/same.txt"))
        let zip = try await app.engine.create(CreationRequest(folder: root, name: "promises", format: .sevenZip, inputs: [source])).archives[0]
        let session = try await opened(zip)
        let tree = try XCTUnwrap(session.tree)
        let parent = try XCTUnwrap(tree.nodes.indices.first { tree.nodes[$0].path.hasSuffix("/a") })
        let child = try XCTUnwrap(tree.nodes.indices.first { tree.nodes[$0].path.hasSuffix("a/deep/same.txt") })
        let other = try XCTUnwrap(tree.nodes.indices.first { tree.nodes[$0].path.hasSuffix("b/same.txt") })
        let empty = try XCTUnwrap(tree.nodes.indices.first { tree.nodes[$0].path.hasSuffix("/empty") })
        session.selection = [parent, child, other, empty]
        XCTAssertNil(session.promise(for: child))
        let providers = try [parent, other, empty].map { try XCTUnwrap(session.promise(for: $0)) }
        let task = try XCTUnwrap(app.dragExports.last)
        session.close()
        let output = root.appendingPathComponent("delivered", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (index, name) in ["a", "same.txt", "empty"].enumerated() {
            let delegate = try XCTUnwrap(providers[index].delegate as? EntryPromise)
            try await delegate.filePromiseProvider(NSFilePromiseProvider(fileType: providers[index].fileType, delegate: delegate), writePromiseTo: output.appendingPathComponent(name))
        }
        XCTAssertEqual(try String(contentsOf: output.appendingPathComponent("a/deep/same.txt"), encoding: .utf8), "first")
        XCTAssertEqual(try String(contentsOf: output.appendingPathComponent("same.txt"), encoding: .utf8), "second")
        XCTAssertEqual(try names(in: output.appendingPathComponent("empty")), [])
        XCTAssertEqual(try names(in: output), ["a", "empty", "same.txt"])
        try await settle(until: { task.state == .completed })
        XCTAssertEqual(task.fraction, 1)
        XCTAssertFalse(task.isCancellable)
    }

    func testDuplicateNamesUseExactlyTheReceiversFinalNames() async throws {
        let source = root.appendingPathComponent("duplicates")
        for name in ["a", "b"] {
            let folder = source.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(name.utf8).write(to: folder.appendingPathComponent("same.txt"))
        }
        let zip = try await app.engine.create(CreationRequest(folder: root, name: "duplicates", format: .zip, inputs: [source])).archives[0]
        let session = try await opened(zip)
        let entries = try XCTUnwrap(session.info).entries.filter { $0.name == "same.txt" }.sorted { $0.path < $1.path }
        session.selection = Set(entries.map(\.id))
        let output = root.appendingPathComponent("duplicate-output")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (index, entry) in entries.enumerated() {
            let provider = try XCTUnwrap(session.promise(for: entry.id))
            let delegate = try XCTUnwrap(provider.delegate as? EntryPromise)
            let finalName = index == 0 ? "same.txt" : "same 2.txt"
            try await delegate.filePromiseProvider(NSFilePromiseProvider(fileType: provider.fileType, delegate: delegate), writePromiseTo: output.appendingPathComponent(finalName))
        }
        XCTAssertEqual(try String(contentsOf: output.appendingPathComponent("same.txt"), encoding: .utf8), "a")
        XCTAssertEqual(try String(contentsOf: output.appendingPathComponent("same 2.txt"), encoding: .utf8), "b")
        XCTAssertEqual(try names(in: output), ["same 2.txt", "same.txt"])
    }

    func testLockedDragUnlocksAndCancellationPublishesNothing() async throws {
        let session = try await opened(try await fixture("locked-drag", password: "test123"))
        let node = try XCTUnwrap(session.rows.first)
        XCTAssertNil(session.promise(for: node.id))
        let version = session.archiveVersion
        session.unlock(with: "test123")
        try await settle(until: { session.archiveVersion > version && session.canDragOut })
        let provider = try XCTUnwrap(session.promise(for: node.id))
        let delegate = try XCTUnwrap(provider.delegate as? EntryPromise)
        let export = try XCTUnwrap(delegate.exportSession)
        let delivered = root.appendingPathComponent("unlocked")
        try await delegate.filePromiseProvider(NSFilePromiseProvider(fileType: provider.fileType, delegate: delegate), writePromiseTo: delivered)
        XCTAssertTrue(FileManager.default.fileExists(atPath: delivered.appendingPathComponent("README.md").path))
        session.endDrag()
        let cancelled = try XCTUnwrap(session.promise(for: node.id))
        let cancelledDelegate = try XCTUnwrap(cancelled.delegate as? EntryPromise)
        await cancelledDelegate.exportSession?.cancel()
        let missing = root.appendingPathComponent("cancelled")
        do { try await cancelledDelegate.filePromiseProvider(NSFilePromiseProvider(fileType: cancelled.fileType, delegate: cancelledDelegate), writePromiseTo: missing); XCTFail("cancel must fail") }
        catch { XCTAssertEqual(error as? ArchiveError, .cancelled) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
        let snapshot = await export.snapshot()
        XCTAssertEqual(snapshot.state, .completed)
    }

    func testCorruptFolderPromiseDoesNotPublishPartialDirectory() async throws {
        let zip = try await fixture("broken")
        var bytes = try Data(contentsOf: zip)
        for index in 0..<(bytes.count - 46) where Array(bytes[index..<index+4]) == [0x50, 0x4b, 0x01, 0x02] {
            let size = UInt32(bytes[index+24]) | UInt32(bytes[index+25]) << 8 | UInt32(bytes[index+26]) << 16 | UInt32(bytes[index+27]) << 24
            if size > 0 { bytes[index+16] ^= 0xff; break }
        }
        try bytes.write(to: zip)
        let session = try await opened(zip)
        let node = try XCTUnwrap(session.rows.first)
        let provider = try XCTUnwrap(session.promise(for: node.id))
        let delegate = try XCTUnwrap(provider.delegate as? EntryPromise)
        let output = root.appendingPathComponent("must-not-exist")
        do { try await delegate.filePromiseProvider(NSFilePromiseProvider(fileType: provider.fileType, delegate: delegate), writePromiseTo: output); XCTFail("partial folder must not publish") }
        catch { XCTAssertFalse(FileManager.default.fileExists(atPath: output.path)) }
        let direct = EntryPromise(archive: try XCTUnwrap(session.archive), ids: session.entryIDs(for: [node.id]), name: node.name, folder: true, path: node.path)
        let directOutput = root.appendingPathComponent("direct-must-not-exist")
        do {
            try await direct.filePromiseProvider(NSFilePromiseProvider(fileType: UTType.folder.identifier, delegate: direct), writePromiseTo: directOutput)
            XCTFail("direct folder delegate must not publish partial data")
        } catch { XCTAssertFalse(FileManager.default.fileExists(atPath: directOutput.path)) }
        XCTAssertFalse(try names(in: root).contains { $0.hasPrefix(".macunzip-") })
    }

    // MARK: Extracting

    func testExtractingWritesTheArchiveIntoTheFolderChosen() async throws {
        let session = try await opened(try await fixture("解压"))
        let destination = root.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        session.extract(to: .folder(destination))
        try await finished(session, "extracting")
        XCTAssertFalse(session.busy)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), ["解压"], "\(app.toast?.text ?? "") · \(String(describing: app.prompt))")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.appendingPathComponent("解压").path).sorted(), ["README.md", "docs"])
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("解压/docs/notes.txt")).count, 900)
        XCTAssertEqual(app.toast?.text, L("已解压 %lld 个项目到“%@”", 3, "out"), said)
    }

    func testExtractingASelectionTakesOnlyThat() async throws {
        let session = try await opened(try await fixture("选中"))
        session.enter(session.rows[0].id)
        try await settle("entering", until: { session.rows.count == 2 })
        let docs = session.rows.first { $0.name == "docs" }!
        let destination = root.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        session.extract(selection: [docs.id], to: .folder(destination))
        try await finished(session, "extracting")
        // A selection keeps the folders it is stored in.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), ["选中"])
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: destination.appendingPathComponent("选中/docs").path)), ["guide.pdf", "notes.txt"])
    }

    func testVerifyingAnIntactArchivePasses() async throws {
        let session = try await opened(try await fixture("校验"))
        session.verify()
        try await finished(session, "verifying")
        XCTAssertEqual(app.toast?.text, L("校验通过，所有项目完好"), said)
    }

    // MARK: Password

    func testAnArchiveWithHiddenNamesWaitsCountsWrongPasswordsAndResumes() async throws {
        let archive = try await fixture("秘密", password: "test123", format: .sevenZip)
        let session = DocumentSession(url: archive, in: app)
        try await settle("asking", until: { session.lock != nil })
        XCTAssertEqual(session.phase, .loading)
        XCTAssertTrue(session.rows.isEmpty)
        XCTAssertFalse(session.canDragOut)

        session.unlock(with: "wrong")
        try await settle("rejecting", until: { session.lock?.attempts == 1 })
        session.unlock(with: "also wrong")
        try await settle("rejecting again", until: { session.lock?.attempts == 2 })

        session.unlock(with: "test123")
        try await settle("unlocking", until: { session.isReady && !session.rows.isEmpty })
        XCTAssertNil(session.lock)
        XCTAssertTrue(session.canDragOut)
        XCTAssertEqual(names(session), ["秘密"])

        // What follows needs no second password.
        let destination = root.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        session.extract(to: .folder(destination))
        try await finished(session, "extracting")
        XCTAssertNil(session.lock)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.appendingPathComponent("秘密").path).count, 2)
    }

    func testAnEncryptedZipOpensAndAsksWhenSomethingIsTakenOut() async throws {
        let session = try await opened(try await fixture("加密包", password: "test123"))
        XCTAssertNil(session.lock)
        XCTAssertTrue(session.info?.needsPassword == true)
        XCTAssertEqual(names(session), ["加密包"])

        let destination = root.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        session.extract(to: .folder(destination))
        try await settle("asking", until: { session.lock != nil })
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(session.lock?.attempts, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("加密包").path))

        session.unlock(with: "nope")
        try await settle("rejecting", until: { session.lock?.attempts == 1 })
        session.unlock(with: "test123")
        try await finished(session, "extracting")
        XCTAssertNil(session.lock)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("加密包/docs/notes.txt")).count, 900)
    }

    func testGivingUpOnThePasswordEndsTheTabWithAWord() async throws {
        let archive = try await fixture("放弃", password: "test123", format: .sevenZip)
        let session = DocumentSession(url: archive, in: app)
        try await settle("asking", until: { session.lock != nil })
        session.dismissLock()
        XCTAssertNil(session.lock)
        guard case let .failed(failure) = session.phase else { return XCTFail("\(session.phase)") }
        XCTAssertEqual(failure.title, L("需要密码"))
    }

    // MARK: Changing the archive

    func testDeletingAsksFirstThenRewritesTheArchive() async throws {
        let archive = try await fixture("删除")
        let session = try await opened(archive)
        XCTAssertTrue(session.isEditable)
        session.enter(session.rows[0].id)
        try await settle("entering", until: { session.rows.count == 2 })
        let readme = session.rows.first { $0.name == "README.md" }!.id
        session.delete([readme])
        guard case let .delete(listed, _, confirm) = app.prompt else { return XCTFail("\(String(describing: app.prompt))") }
        XCTAssertEqual(listed, ["README.md"])
        // Nothing happened yet.
        XCTAssertEqual(names(session).count, 2)
        confirm()
        app.prompt = nil
        try await finished(session, "deleting")
        app.prompt.map { XCTFail("deleting: \(String(describing: $0))") }
        XCTAssertEqual(names(session), ["docs"])
        let onDisk = try await app.engine.open(archive)
        XCTAssertEqual(onDisk.info.entries.map(\.path).sorted(), ["删除", "删除/docs", "删除/docs/guide.pdf", "删除/docs/notes.txt"])
    }

    func testRenamingMovesTheEntry() async throws {
        let archive = try await fixture("改名")
        let session = try await opened(archive)
        session.enter(session.rows[0].id)
        try await settle("entering", until: { session.rows.count == 2 })
        let readme = session.rows.first { $0.name == "README.md" }!.id
        session.rename(readme, to: "说明.md")
        try await settle("renaming", until: { !session.busy && names(session).contains("说明.md") })
        XCTAssertEqual(names(session), ["docs", "说明.md"])
        let onDisk = try await app.engine.open(archive)
        XCTAssertTrue(onDisk.info.entries.contains { $0.path == "改名/说明.md" })
    }

    func testAddingPutsTheFileInTheOpenFolder() async throws {
        let archive = try await fixture("添加")
        let session = try await opened(archive)
        session.enter(session.rows[0].id)
        try await settle("entering", until: { session.rows.count == 2 })
        let extra = root.appendingPathComponent("extra.txt")
        try Data("extra".utf8).write(to: extra)
        session.add([extra], to: session.folder)
        try await settle("adding", until: { !session.busy && names(session).contains("extra.txt") })
        let onDisk = try await app.engine.open(archive)
        XCTAssertTrue(onDisk.info.entries.contains { $0.path == "添加/extra.txt" })
    }

    /// The `zip` command stores UTF-8 names without saying so: they are read as
    /// they are, not called repaired, and the archive can still be changed.
    func testAnArchiveFromTheZipCommandReadsAsStoredAndCanBeChanged() async throws {
        let source = root.appendingPathComponent("命令行", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: source.appendingPathComponent("说明.txt"))
        let archive = root.appendingPathComponent("命令行.zip")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-q", "-r", archive.path, "."]
        zip.currentDirectoryURL = source
        try zip.run()
        zip.waitUntilExit()
        XCTAssertEqual(zip.terminationStatus, 0)

        let session = try await opened(archive)
        XCTAssertEqual(names(session), ["说明.txt"])
        XCTAssertFalse(session.info?.entries.contains { $0.encodingRepaired } ?? true)
        XCTAssertTrue(session.isEditable)
        session.rename(session.rows[0].id, to: "改名.txt")
        try await settle("renaming", until: { !session.busy && names(session) == ["改名.txt"] })
        let onDisk = try await app.engine.open(archive)
        XCTAssertEqual(onDisk.info.entries.map(\.path), ["改名.txt"])
    }

    // MARK: The queue

    func testTheQueueExtractsEachArchiveInTurn() async throws {
        let first = try await fixture("一")
        let second = try await fixture("二")
        let queue = ExtractionQueue(urls: [first, second], in: app)
        XCTAssertTrue(queue.isRunning)
        try await settle("the queue", until: { queue.canClose && queue.doneCount == 2 })
        XCTAssertTrue(queue.jobs.allSatisfy { $0.problems == 0 })
        // Each came out into the folder of the same name, beside its archive.
        for name in ["一", "二"] {
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(name).path).sorted(), ["README.md", "docs"], name)
        }
    }

    func testTheQueueWaitsForAPasswordAndCountsAWrongOne() async throws {
        let plain = try await fixture("明文")
        let locked = try await fixture("加密", password: "test123", format: .sevenZip)
        let queue = ExtractionQueue(urls: [plain, locked], in: app)
        try await settle("reaching the locked one", until: { queue.needsAttention == [1] && !queue.isRunning })
        XCTAssertEqual(queue.doneCount, 1)

        queue.unlock(1, with: "nope")
        try await settle("rejecting", until: { queue.needsAttention == [1] && !queue.isRunning && queue.jobs[1].state == .locked(attempts: 1) })
        queue.unlock(1, with: "test123")
        try await settle("finishing", until: { queue.canClose && queue.doneCount == 2 })
        // The folder of the same name is the archive's own source, so this one came out beside it.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("加密 2").path).sorted(), ["README.md", "docs"])
    }

    func testSkippingALockedArchiveEndsTheQueue() async throws {
        let locked = try await fixture("跳过", password: "test123", format: .sevenZip)
        let queue = ExtractionQueue(urls: [locked], in: app)
        try await settle("reaching the locked one", until: { queue.needsAttention == [0] && !queue.isRunning })
        queue.skip(0)
        try await settle("closing", until: { queue.canClose })
        XCTAssertEqual(queue.doneCount, 0)
        guard case let .failed(reason) = queue.jobs[0].state else { return XCTFail("\(queue.jobs[0].state)") }
        XCTAssertEqual(reason, L("已跳过"))
    }

    // MARK: What is said

    func testFailuresAreWordedAndPasswordsAndCancellingAreNotFailures() {
        XCTAssertNil(Failure.from(ArchiveError.passwordRequired))
        XCTAssertNil(Failure.from(ArchiveError.wrongPassword))
        XCTAssertNil(Failure.from(ArchiveError.cancelled))
        XCTAssertEqual(Failure.from(ArchiveError.resourceLimit("too many"))?.recovery, .overrideLimits)
        XCTAssertNotNil(Failure.from(ArchiveError.corrupted("truncated")))
        XCTAssertNil(Failure.from(ArchiveError.corrupted("truncated"))?.recovery)
    }

    func testCreateModelSaysWhatIsMissing() async throws {
        let source = root.appendingPathComponent("东西", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: source.appendingPathComponent("a.txt"))
        try Data("y".utf8).write(to: source.appendingPathComponent("b.txt"))
        let single = CreateModel(inputs: [source.appendingPathComponent("a.txt")], in: app)
        XCTAssertEqual(single.name, "a")
        XCTAssertEqual(single.problem, nil)
        XCTAssertTrue(single.canCreate)

        let empty = CreateModel(inputs: [], in: app)
        XCTAssertNotNil(empty.problem)

        let several = CreateModel(inputs: [source.appendingPathComponent("a.txt"), source.appendingPathComponent("b.txt")], in: app)
        XCTAssertEqual(several.name, "东西")
        several.encrypt = true
        XCTAssertNotEqual(several.problem, nil)
        several.password = "abc"
        several.confirmation = "abd"
        XCTAssertEqual(several.problem, L("两次输入的密码不一致。"))
        several.confirmation = "abc"
        XCTAssertEqual(several.problem, nil)
        several.split = true
        XCTAssertEqual(several.fileName, "东西.zip.001")

        let started = CreateModel(inputs: [source.appendingPathComponent("a.txt")], in: app)
        started.folder = root
        started.start()
        XCTAssertFalse(started.canCreate)
        try await settle("creating", until: { started.result != nil || started.failure != nil })
        XCTAssertNotNil(started.result)
        XCTAssertNil(started.failure)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("a.zip").path))
    }

    func testResolveOpenActionHandlesFolderFilesNestedAndMixed() async throws {
        let source = root.appendingPathComponent("bundle", isDirectory: true)
        let sub = source.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: source.appendingPathComponent("note.txt"))
        try Data("nested".utf8).write(to: sub.appendingPathComponent("inner.txt"))
        let nestedZip = try await app.engine.create(CreationRequest(folder: source, name: "child", format: .zip, inputs: [sub])).archives[0]
        XCTAssertTrue(FileManager.default.fileExists(atPath: nestedZip.path))
        let archive = try await app.engine.create(CreationRequest(folder: root, name: "bundle", format: .zip, inputs: [source])).archives[0]

        let session = try await opened(archive)
        let topFolder = try XCTUnwrap(session.rows.first { $0.name == "bundle" }?.id)
        XCTAssertEqual(session.resolveOpenAction(for: []), .none)
        XCTAssertEqual(session.resolveOpenAction(for: [topFolder]), .enterFolder(topFolder))

        session.enter(topFolder)
        try await settle("entering bundle", until: { session.rows.count == 3 })
        let subID = try XCTUnwrap(session.rows.first { $0.name == "sub" }?.id)
        let noteID = try XCTUnwrap(session.rows.first { $0.name == "note.txt" }?.id)
        let childZipID = try XCTUnwrap(session.rows.first { $0.name == "child.zip" }?.id)

        XCTAssertEqual(session.resolveOpenAction(for: [subID]), .enterFolder(subID))
        XCTAssertEqual(session.resolveOpenAction(for: [noteID]), .unpackFiles([noteID]))
        XCTAssertEqual(session.resolveOpenAction(for: [childZipID]), .openNested(childZipID))
        XCTAssertEqual(session.resolveOpenAction(for: [subID, noteID]), .unpackFiles([noteID]))
        XCTAssertEqual(session.resolveOpenAction(for: [topFolder, subID]), .none)
    }

    func testRightPaneResizeDragDirectionAndClamping() async throws {
        let session = try await opened(try await fixture("resize"))
        XCTAssertEqual(session.paneWidth, 340)
        session.resizePane(byDragDelta: -60) // drag left widens right pane
        XCTAssertEqual(session.paneWidth, 400)
        session.resizePane(byDragDelta: 50) // drag right narrows right pane
        XCTAssertEqual(session.paneWidth, 350)
        session.resizePane(byDragDelta: -500)
        XCTAssertEqual(session.paneWidth, 520)
        session.resizePane(byDragDelta: 500)
        XCTAssertEqual(session.paneWidth, 280)
    }

    func testResetAllPreferencesRestoresDefaults() {
        AppPreferences.Destination.set(.folder(URL(fileURLWithPath: "/tmp/custom-out", isDirectory: true)))
        AppPreferences.revealAfterExtraction = true
        UserDefaults.standard.set(CreationRequest.Format.sevenZip.rawValue, forKey: AppPreferences.Key.createFormat)
        AppPreferences.showPreview = true
        AppPreferences.viewMode = .gallery
        AppPreferences.sort = SortRule(key: .size, ascending: false)

        AppPreferences.resetAll()

        XCTAssertEqual(AppPreferences.Destination.current, .ask)
        XCTAssertFalse(AppPreferences.revealAfterExtraction)
        XCTAssertEqual(CreationRequest.Format.current, .zip)
        XCTAssertFalse(AppPreferences.showPreview)
        XCTAssertEqual(AppPreferences.viewMode, .list)
        XCTAssertEqual(AppPreferences.sort, SortRule())
    }
}
