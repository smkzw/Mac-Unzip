import AppKit
import ArchiveKit
import UniformTypeIdentifiers
import SwiftUI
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
            AppPreferences.Key.appearance, AppPreferences.Key.hideSystemJunk, AppPreferences.Key.extractionDestination, AppPreferences.Key.skipSystemJunk, AppPreferences.Key.revealAfterExtraction, AppPreferences.Key.createFormat,
            AppPreferences.Key.createLevel, AppPreferences.Key.createEncryptNames, AppPreferences.Key.showPreview,
            AppPreferences.Key.viewMode, AppPreferences.Key.sort, AppPreferences.Key.kindColumnVisibility, "recent.archives",
            FinderExtensionStatus.lastRequestKey, "extraction.conflict", "extraction.container", "extraction.recent",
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

    private func pluginRecord(_ marker: String, _ appPath: String, version: String = "3.3.0") -> String {
        "\(marker)    \(FinderExtensionStatus.extensionID)(\(version))\tUUID\t2026-12-26 03:01:06 +0000\t\(appPath)/Contents/PlugIns/MacUnzipFinderExtension.appex"
    }

    func testFinderCurrentPlusOverridesFalseAndHistoryOnlyChangesDetail() {
        let path = "/Applications/MacUnzip.app"
        var status = FinderExtensionStatus(appURL: URL(fileURLWithPath: path))
        let records = [
            pluginRecord("+", "/tmp/MacUnzip.app", version: "2.0.1"),
            pluginRecord("+", path),
            pluginRecord("-", "/Users/me/AI Products/MacUnzip.app"),
            " (3 plug-ins)"
        ].joined(separator: "\n")
        status.resolve(systemEnabled: false, output: records)
        XCTAssertTrue(status.isInstalledInApplications)
        XCTAssertTrue(status.isExtensionEnabled)
        XCTAssertEqual(status.state, .awaitingFirstRequest)
        status.lastFinderRequestAt = Date()
        XCTAssertEqual(status.state, .enabled)
        status.resolve(systemEnabled: false, output: pluginRecord("-", path))
        XCTAssertEqual(status.registration, .disabled)
        XCTAssertEqual(status.state, .disabled)
        status.resolve(systemEnabled: true, output: pluginRecord("-", path))
        XCTAssertEqual(status.state, .enabled)
        status.resolve(systemEnabled: false, output: pluginRecord(" ", path))
        XCTAssertEqual(status.registration, .unselected)
        XCTAssertFalse(status.isExtensionEnabled)
    }

    func testFinderRejectsOtherBuildsAndWrongIdentifiers() {
        let path = "/Applications/MacUnzip.app"
        var status = FinderExtensionStatus(appURL: URL(fileURLWithPath: path))
        for oldPath in ["/tmp/MacUnzip.app", "/Users/me/AI Products/build/MacUnzip.app", "/tmp" + path] {
            let old = pluginRecord("+", oldPath, version: "2.1.0")
            status.resolve(systemEnabled: false, output: old)
            XCTAssertEqual(status.registration, .notRegistered)
            XCTAssertEqual(status.state, .otherCopyEnabled)
            status.resolve(systemEnabled: false, output: old + "\n" + pluginRecord("-", path))
            XCTAssertFalse(status.isExtensionEnabled)
            XCTAssertEqual(status.registration, .disabled)
            XCTAssertEqual(status.state, .otherCopyEnabled)
        }
        let wrong = pluginRecord("+", path).replacingOccurrences(of: "finder-extension", with: "finder-extension.extra")
        status.resolve(systemEnabled: false, output: wrong)
        XCTAssertEqual(status.state, .disabled)
        XCTAssertEqual(status.registration, .notRegistered)
    }

    func testFinderCanonicalPathOutsideApplications() throws {
        let real = root.appendingPathComponent("AI Products/MacUnzip.app")
        try FileManager.default.createDirectory(at: real.appendingPathComponent("Contents/PlugIns/MacUnzipFinderExtension.appex"), withIntermediateDirectories: true)
        let link = root.appendingPathComponent("Alias.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        var status = FinderExtensionStatus(appURL: link)
        status.resolve(systemEnabled: false, output: pluginRecord("+", real.path))
        XCTAssertFalse(status.isInstalledInApplications)
        XCTAssertEqual(status.state, .awaitingFirstRequest)
    }

    func testFinderFailureAndTimeoutFallBackToSystem() async {
        let start = ContinuousClock.now
        let results = await Task.detached {
            [FinderExtensionStatus.run(URL(fileURLWithPath: "/usr/bin/false"), arguments: []),
             FinderExtensionStatus.run(URL(fileURLWithPath: "/bin/sleep"), arguments: ["5"], timeout: 0.05)]
        }.value
        XCTAssertLessThan(start.duration(to: .now), .seconds(3))
        var status = FinderExtensionStatus()
        for output in results {
            XCTAssertNil(output)
            for enabled in [true, false] {
                status.resolve(systemEnabled: enabled, output: output)
                XCTAssertEqual(status.registration, .unavailable)
                XCTAssertEqual(status.isExtensionEnabled, enabled)
            }
        }
    }

    func testFinderRefreshReadsAgainOffMainThread() async throws {
        for marker in ["+", "-", "+"] {
            let record = pluginRecord(marker, Bundle.main.bundleURL.path)
            app.refreshFinderExtensionStatus {
                XCTAssertFalse(Thread.isMainThread)
                return (false, record)
            }
            XCTAssertEqual(app.finderExtensionStatus.state, .checking)
            try await settle { !self.app.finderExtensionStatus.isChecking }
            XCTAssertEqual(app.finderExtensionStatus.isExtensionEnabled, marker == "+")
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

    func testReopenAndVerificationCannotReplaceExtraction() async throws {
        let session = try await opened(try await fixture("generation"))
        let destination = root.appendingPathComponent("generation-output", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let version = session.archiveVersion
        session.extract(to: .folder(destination))
        XCTAssertTrue(session.busy)
        let previous = session.operationID
        session.reopen(encoding: .automatic)
        session.verify()
        session.extract(scope: .all, to: .besideArchive)
        session.delete([0])
        XCTAssertNil(app.prompt)
        XCTAssertEqual(session.operationID, previous)
        try await finished(session, "extract")
        XCTAssertEqual(session.archiveVersion, version)
        XCTAssertEqual(session.lastExtractionReport?.publishedFiles, 3)
        XCTAssertFalse(session.busy)
        XCTAssertFalse(session.isEditing)
    }

    func testInvalidNonemptySelectionDoesNotExtractEverything() async throws {
        let session = try await opened(try await fixture("selection"))
        let destination = root.appendingPathComponent("empty-output", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        session.extract(scope: .selected([Int.max]), to: .folder(destination))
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

    func testGridPreservesRowsSelectionAndExtractionScope() async throws {
        UserDefaults.standard.set("gallery", forKey: AppPreferences.Key.viewMode)
        let session = try await opened(try await fixture("grid"))
        XCTAssertEqual(session.viewMode, .grid)
        session.enter(session.rows[0].id)
        try await settle { session.rows.count == 2 }
        let rows = session.rows, version = session.rowsVersion
        let text = try XCTUnwrap(rows.first { $0.name == "README.md" })
        session.select(text.id)
        for _ in 0..<20 {
            session.viewMode = .list
            session.viewMode = .grid
            await Task.yield()
        }
        XCTAssertEqual(session.rowsVersion, version)
        XCTAssertEqual(session.rows, rows)
        XCTAssertEqual(session.selection, [text.id])
        XCTAssertEqual(session.selectionAnchorID, text.id)
        let destination = root.appendingPathComponent("grid-out")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        session.extract(scope: .selected([]), to: .folder(destination))
        session.extract(scope: .selected([Int.max, text.id]), to: .folder(destination))
        XCTAssertFalse(session.busy)
        XCTAssertEqual(app.toast?.text, L("项目已变更，请重新选择。"))
        XCTAssertEqual(try names(in: destination), [])
        session.extractToFolder(destination)
        try await finished(session, "selected only")
        XCTAssertEqual(session.lastExtractionReport?.publishedFiles, 1)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("grid/README.md")), Data("readme".utf8))
        session.select(rows[0].id, modifiers: .shift)
        XCTAssertEqual(session.selection, Set(rows.map(\.id)))
        session.select(text.id, modifiers: .command)
        XCTAssertEqual(session.selection, [rows[0].id])
        let cell = GalleryDragSourceView()
        cell.session = session
        XCTAssertTrue(cell.handleKey(keyCode: 0, modifiers: .command))
        XCTAssertEqual(session.selection.count, 2)
        session.selection = [rows[0].id, try XCTUnwrap(session.tree?.children(of: rows[0].id).first)]
        XCTAssertEqual(session.selectedSize, rows[0].rawSize)
    }

    func testAllJunkCanBeShownAndFilteringNeverExpandsScope() async throws {
        let junk = root.appendingPathComponent("junk.zip")
        let unsafe = root.appendingPathComponent("unsafe.zip")
        try runPython("""
        import sys, zipfile
        with zipfile.ZipFile(sys.argv[1], "w") as z:
            for name in [".DS_Store", "__MACOSX/sub/._file", "._notes", "Thumbs.db", "desktop.ini"]:
                z.writestr(name, b"metadata")
        with zipfile.ZipFile(sys.argv[2], "w") as z:
            z.writestr("../outside", b"danger")
        """, arguments: [junk.path, unsafe.path])
        XCTAssertTrue(app.hideSystemJunkInBrowser)
        app.open(junk)
        let session = try XCTUnwrap(app.current)
        try await settle { session.isReady }
        XCTAssertEqual(session.hiddenSystemJunkCount, 5)
        XCTAssertTrue(session.rows.isEmpty)
        let summary = try XCTUnwrap(session.safetySummary)
        XCTAssertFalse(SafetySummaryPresentation(summary: summary, skipSystemJunk: true).hasBottomBadge)
        app.hideSystemJunkInBrowser = false
        try await settle { session.rows.count == 5 }
        session.selectAll()
        app.hideSystemJunkInBrowser = true
        try await settle { session.rows.isEmpty }
        XCTAssertTrue(session.selection.isEmpty)
        XCTAssertEqual(session.extractionScope, .selected([]))
        session.reopen(encoding: .utf8)
        try await settle { session.canOperate }
        XCTAssertEqual(session.extractionScope, .selected([]))
        session.extractBesideArchive()
        XCTAssertFalse(session.busy)
        XCTAssertEqual(app.toast?.text, L("项目已变更，请重新选择。"))
        session.selection = []
        XCTAssertEqual(session.extractionScope, .all)
        let queue = ExtractionQueue(urls: [junk, unsafe], in: app)
        queue.start()
        AppPreferences.skipSystemJunk = false
        try await settle { !queue.isRunning }
        XCTAssertEqual(queue.jobs.map(\.state), [.skipped, .skipped])
        XCTAssertEqual(queue.doneCount, 0)
        XCTAssertEqual(queue.jobs.first?.report?.skippedSystemJunkCount, 5)
        XCTAssertEqual(queue.jobs.last?.report?.skippedUnsafe, 1)
    }

    func testFilteredSelectionStillRequiresReselectionAfterReopen() async throws {
        let zip = root.appendingPathComponent("filtered.zip")
        try runPython("""
        import sys, zipfile
        with zipfile.ZipFile(sys.argv[1], 'w') as z:
            for name in ['a.txt', 'b.txt', 'c.txt', '.DS_Store', 'd.txt']:
                z.writestr(name, name)
        """, arguments: [zip.path])
        let destination = root.appendingPathComponent("output")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        AppPreferences.Destination.set(.folder(destination))
        let session = try await opened(zip)
        XCTAssertEqual(session.hiddenSystemJunkCount, 1)
        session.select(0)
        session.searchText = "b.txt"
        try await settle { self.names(session) == ["b.txt"] }
        XCTAssertEqual(session.extractionScope, .selected([]))
        session.viewMode = .grid
        session.reopen(encoding: .utf8)
        try await settle { session.canOperate }
        session.viewMode = .list
        XCTAssertEqual(names(session), ["b.txt"])
        XCTAssertEqual(session.extractionScope, .selected([]))

        let trigger = SplitExtractMenuButton.MenuTriggerView(frame: .zero)
        let menu = trigger.buildMenu(session: session, model: app)
        let quick = try XCTUnwrap(menu.items.firstIndex { $0.keyEquivalent == "e" })
        let before = try names(in: root)
        let actions: [() -> Void] = [
            { session.extractToFolder(destination) },
            { session.extract() },
            { session.extractBesideArchive() },
            { session.extractElsewhere() },
            { menu.performActionForItem(at: quick) },
        ]
        for action in actions {
            app.toast = nil
            action()
            try await settle { !session.busy }
            XCTAssertEqual(app.toast?.text, L("项目已变更，请重新选择。"))
            XCTAssertNil(session.lastExtractionReport)
            XCTAssertEqual(try names(in: destination), [])
            XCTAssertEqual(try names(in: root), before)
        }
        session.searchText = ""
        try await settle { session.matches == nil }
        XCTAssertEqual(session.extractionScope, .selected([]))
        session.select(1)
        XCTAssertEqual(session.extractionScope, .selected([1]))
        session.extract()
        try await finished(session, "reselected file")
        XCTAssertEqual(try names(in: destination), ["b.txt"])
    }

    private func duplicateArchive() throws -> URL {
        let zip = root.appendingPathComponent("duplicates.zip")
        try runPython("""
        import sys, zipfile
        with zipfile.ZipFile(sys.argv[1], 'w') as z:
            z.writestr('a.txt', b'one')
            z.writestr('a.txt', b'two')
            z.writestr('b.txt', b'three')
        """, arguments: [zip.path])
        return zip
    }

    func testDuplicatePathsKeepExactMembersAfterReopen() async throws {
        let zip = try duplicateArchive()
        let selections: [Set<Int>] = [[0], [1], [0, 1]]
        for encoding in [LegacyEncodingPreference.automatic, .utf8] {
            for ids in selections {
                let session = try await opened(zip)
                session.selection = ids
                let version = session.archiveVersion
                session.reopen(encoding: encoding)
                try await settle { session.canOperate && session.archiveVersion > version }
                XCTAssertEqual(session.selection, ids)
                XCTAssertEqual(session.extractionScope, .selected(ids))
                let destination = root.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
                session.extractToFolder(destination)
                try await finished(session, "duplicate paths")
                XCTAssertEqual(session.lastExtractionReport?.publishedFiles, ids.count)
                let files = try names(in: destination)
                XCTAssertEqual(files.count, ids.count)
                let contents = try files.map { try Data(contentsOf: destination.appendingPathComponent($0)) }
                XCTAssertEqual(Set(contents), Set(ids.map { Data(($0 == 0 ? "one" : "two").utf8) }))
            }
        }
    }

    func testReplacedArchiveRequiresReselection() async throws {
        let zip = try duplicateArchive()
        let session = try await opened(zip)
        session.select(1)
        try Data(contentsOf: zip).write(to: zip, options: .atomic)
        session.reopen(encoding: .automatic)
        try await settle { session.canOperate }
        XCTAssertEqual(session.extractionScope, .selected([]))
        session.extractBesideArchive()
        XCTAssertFalse(session.busy)
        XCTAssertEqual(app.toast?.text, L("项目已变更，请重新选择。"))
        session.selectAll()
        XCTAssertEqual(session.extractionScope, .selected([0, 1, 2]))
    }

    func testOldConfirmationsAndDestinationSnapshotCannotEditNewVersion() async throws {
        let url = try await fixture("stale")
        let session = try await opened(url)
        let id = try XCTUnwrap(session.rows.first?.id)
        session.delete([id])
        guard case let .delete(_, _, confirm) = app.prompt else { return XCTFail() }
        app.prompt = nil
        session.askRename(id)
        guard case let .rename(_, _, rename) = app.prompt else { return XCTFail() }
        app.prompt = nil
        let target = session.snapshot([id])
        session.reopen(encoding: .automatic)
        try await settle { !session.busy }
        XCTAssertNotEqual(session.archiveVersion, target.archiveVersion)
        XCTAssertFalse(session.validate(target))
        let token = session.operationID
        confirm()
        rename("unexpected")
        XCTAssertEqual(app.toast?.text, L("项目已变更，请重新选择。"))
        XCTAssertEqual(session.operationID, token)
        XCTAssertFalse(session.busy)
        XCTAssertEqual(session.rows.first?.name, "stale")
        session.rename(id, to: "allowed")
        let edit = session.operationID
        XCTAssertTrue(session.isEditing)
        session.rename(id, to: "forbidden")
        session.delete([id])
        session.verify()
        XCTAssertNil(app.prompt)
        XCTAssertEqual(session.operationID, edit)
        try await settle { !session.busy }
        XCTAssertEqual(session.rows.first?.name, "allowed")
    }

    func testWindowDropAndCloseCheckTheExactTabAndOperation() async throws {
        app.open(try await fixture("first-tab"))
        let first = try XCTUnwrap(app.current)
        app.open(try await fixture("second-tab"))
        let second = try XCTUnwrap(app.current)
        try await settle { first.isReady && second.isReady }
        let catcher = WindowDropCatcherView()
        catcher.model = app
        let urls = [root.appendingPathComponent("second-tab/README.md")]
        XCTAssertTrue(catcher.validateDrop(batchID: "1", urls: urls, modifiers: []))
        app.current = first
        XCTAssertFalse(catcher.commitDrop(batchID: "1", urls: urls, modifiers: []))
        XCTAssertTrue(catcher.validateDrop(batchID: "2", urls: urls, modifiers: []))
        first.extract(to: .besideArchive)
        let token = first.operationID
        XCTAssertFalse(catcher.commitDrop(batchID: "2", urls: urls, modifiers: []))
        XCTAssertNil(app.prompt)
        XCTAssertEqual(app.handleCloseCommand(keyWindow: nil), .protectedTab)
        app.closeOthers(second)
        XCTAssertEqual(app.sessions.count, 2)
        XCTAssertEqual(first.operationID, token)
        try await settle { !first.busy }
        XCTAssertEqual(first.lastExtractionReport?.publishedFiles, 3)
        app.closeOthers(second)
        XCTAssertEqual(app.sessions.count, 1)
    }

    func testLockPreservesPendingPreviewAndCancellationAllowsRetry() async throws {
        let session = try await opened(try await fixture("lock", password: "sample"))
        let id = try XCTUnwrap(session.info?.entries.first(where: \.isRegularFile)?.id)
        session.selection = [id]
        await session.previewFile(for: id) { _ in XCTFail() }
        XCTAssertEqual(session.previewState, .waitingForUnlock)
        let token = session.operationID
        session.reopen(encoding: .automatic)
        session.verify()
        session.extract(to: .besideArchive)
        session.rename(id, to: "other")
        XCTAssertNil(session.promise(for: id))
        XCTAssertEqual(session.operationID, token)
        session.dismissLock()
        XCTAssertEqual(session.previewState, .cancelled)
        XCTAssertTrue(session.canOperate)
        var ready: URL?
        await session.previewFile(for: id) { ready = $0 }
        session.unlock(password: "sample")
        try await settle { !session.busy }
        XCTAssertEqual(session.previewState, .ready(try XCTUnwrap(ready)))
    }


    func testFinderDelegateDefersBehindSheetThenRunsOnceAndRoutesService() async throws {
        let delegate = try XCTUnwrap(MacUnzipAppDelegate.shared)
        let window = try XCTUnwrap(MainAppWindow.document)
        let shared = AppModel.shared
        let archive = try await fixture("service-input")
        let input = root.appendingPathComponent("queued.txt")
        try Data("queued".utf8).write(to: input)
        let output = root.appendingPathComponent("queued.zip")
        let url = try XCTUnwrap(FinderActionPayload(action: .compressZip, paths: [input.path]).encodedURL())
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 120),
                             styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        window.beginSheet(sheet) { _ in }
        delegate.application(NSApp, open: [url, url])
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        window.endSheet(sheet)
        try await settle { FileManager.default.fileExists(atPath: output.path) && shared.zipTask == nil }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.writeObjects([archive as NSURL]))
        let service = try XCTUnwrap(NSApp.servicesProvider as? ArchiveServiceProvider)
        service.openArchiveFromService(board, userData: nil, error: nil)
        try await settle { shared.current?.url == archive && shared.current?.canOperate == true }
        service.extractHereFromService(board, userData: nil, error: nil)
        try await settle { shared.current?.lastExtractionReport != nil && shared.current?.busy == false }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("queued 2.zip").path))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("service-input 2/README.md")), Data("readme".utf8))
        if let session = shared.current { shared.close(session) }
        shared.toast = nil
    }

    func testFinderAndServiceReopenMainWindowWhileSettingsStaysOpen() async throws {
        let delegate = try XCTUnwrap(MacUnzipAppDelegate.shared)
        let model = AppModel.shared
        let openSettings = try XCTUnwrap(MainAppWindow.openSettings)
        openSettings()
        func settingsWindow() -> NSWindow? {
            NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue == "com_apple_SwiftUI_Settings_window" }
        }
        try await settle("settings window") { settingsWindow() != nil }
        let settings = try XCTUnwrap(settingsWindow())
        defer { settings.close() }

        for name in ["finder", "service"] {
            let input = root.appendingPathComponent("\(name).txt")
            try Data(name.utf8).write(to: input)
            let output = root.appendingPathComponent("\(name).zip")
            let main = try XCTUnwrap(MainAppWindow.document)
            XCTAssertTrue(main.isVisible && settings.isVisible)
            XCTAssertTrue(main.delegate is MainWindowCloseGuard)
            XCTAssertFalse(model.hasActiveTasks)
            main.performClose(nil)
            try await settle("main window closed") { !main.isVisible && MainAppWindow.document == nil }
            XCTAssertFalse(main.delegate is MainWindowCloseGuard)
            XCTAssertTrue(settings.isVisible)

            if name == "finder" {
                let request = FinderActionPayload(action: .compressZip, paths: [input.path])
                delegate.application(NSApp, open: [try XCTUnwrap(request.encodedURL())])
            } else {
                let board = NSPasteboard.withUniqueName()
                defer { board.releaseGlobally() }
                XCTAssertTrue(board.writeObjects([input as NSURL]))
                let service = try XCTUnwrap(NSApp.servicesProvider as? ArchiveServiceProvider)
                service.compressZipFromService(board, userData: nil, error: nil)
            }
            try await settle("\(name) reopened main window and finished") {
                MainAppWindow.document?.isVisible == true && model.zipTask == nil &&
                    FileManager.default.fileExists(atPath: output.path)
            }
            XCTAssertTrue(settings.isVisible)
            let archive = try await app.engine.open(output)
            XCTAssertEqual(archive.info.entries.map(\.name), [input.lastPathComponent])
            model.toast = nil
        }
    }

    func testFinderRetriesFailedTabAfterAtomicReplacement() async throws {
        let path = root.appendingPathComponent("replaced.zip")
        try Data("invalid".utf8).write(to: path)
        try await submitFinder(.extractHere, [path])
        let session = try XCTUnwrap(app.current)
        guard case .failed = session.phase else { return XCTFail("Expected a failed tab") }
        XCTAssertFalse(session.busy)
        XCTAssertNil(session.lastExtractionReport)

        let valid = try await fixture("fixed")
        try Data(contentsOf: valid).write(to: path, options: .atomic)
        try await submitFinder(.extractHere, [path])
        XCTAssertTrue(app.current === session && session.canOperate)
        XCTAssertEqual(app.sessions.count, 1)
        XCTAssertNotNil(session.lastExtractionReport)
        for file in ["README.md", "docs/guide.pdf", "docs/notes.txt"] {
            XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("fixed 2/\(file)")),
                           try Data(contentsOf: root.appendingPathComponent("fixed/\(file)")))
        }
    }

    func testFinderExtractsUppercaseSplitZipAndRarOnceEach() async throws {
        AppPreferences.defaultConflictPolicy = .overwrite
        let manager = FileManager.default
        let zipBytes = Self.noise(count: 80_000)
        let rarBytes = Data("MacUnzip split RAR\n".utf8)
        for (name, part, bytes) in [("MULTI.ZIP", "MULTI.Z01", zipBytes), ("C.RAR", "C.R00", rarBytes)] {
            let folder = root.appendingPathComponent(part + "-test", isDirectory: true)
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            let first = folder.appendingPathComponent(name)
            let second = folder.appendingPathComponent(part)
            let input = folder.appendingPathComponent("sample.bin")
            try bytes.write(to: input)
            if name == "MULTI.ZIP" {
                let zip = Process()
                zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
                zip.arguments = ["-q", "-0", "-s", "64k", "multi.zip", "sample.bin"]
                zip.currentDirectoryURL = folder
                try zip.run()
                zip.waitUntilExit()
                XCTAssertEqual(zip.terminationStatus, 0)
                try manager.moveItem(at: folder.appendingPathComponent("multi.zip"), to: first)
                try manager.moveItem(at: folder.appendingPathComponent("multi.z01"), to: second)
            } else {
                // Stored RAR4 fixture, split after byte 10. No external RAR writer required.
                let start = "UmFyIRoHALLvcwEBDQAAAAAAAADPanQCgCoACgAAABMAAAADcFKUIwAA4VwUMAoApIEAAHNhbXBsZS5iaW5NYWNVbnppcCBzYdd7AQAHAA=="
                let end = "UmFyIRoHAPH7cwEADQAAAAAAAABYOXQBgCoACQAAABMAAAADpe+p2wAA4VwUMAoApIEAAHNhbXBsZS5iaW5wbGl0IFJBUgoEsHsAAAcA"
                try XCTUnwrap(Data(base64Encoded: start)).write(to: first)
                try XCTUnwrap(Data(base64Encoded: end)).write(to: second)
            }
            XCTAssertEqual(ArchiveFileTypes.archives(in: [first, second]), [first])
            XCTAssertEqual(ArchiveFileTypes.archives(in: [second, first]), [first])
            try await submitFinder(.extractHere, [first, second])
            XCTAssertNil(app.prompt)
            XCTAssertNotNil(app.current?.lastExtractionReport)
            XCTAssertEqual(try manager.contentsOfDirectory(atPath: folder.path).sorted(),
                           [name, part, "sample.bin", "sample 2.bin"].sorted())
            XCTAssertEqual(try Data(contentsOf: input), bytes)
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("sample 2.bin")), bytes)
        }
    }

    func testSplitVolumeOpenDropAndBatchUseOnlyTheFirstVolume() async throws {
        let payload = root.appendingPathComponent("payload.bin")
        try Self.noise(count: 1_100_000).write(to: payload)
        var request = CreationRequest(folder: root, name: "split", format: .sevenZip, inputs: [payload])
        request.volumeMegabytes = 1
        request.level = 0
        let parts = try await app.engine.create(request).archives
        guard parts.count == 2 else { return XCTFail("Expected two volumes") }
        let first = root.appendingPathComponent("分卷 #A.7Z.001")
        let second = root.appendingPathComponent("分卷 #A.7Z.002")
        try FileManager.default.moveItem(at: parts[0], to: first)
        try FileManager.default.moveItem(at: parts[1], to: second)

        let shared = AppModel.shared
        let delegate = try XCTUnwrap(MacUnzipAppDelegate.shared)
        delegate.application(NSApp, open: [second])
        try await settle("ordinary open") { shared.current?.canOperate == true || shared.prompt != nil }
        defer {
            if let session = shared.current, session.url == first { shared.close(session) }
            shared.prompt = nil
        }
        XCTAssertNil(shared.prompt)
        XCTAssertEqual(shared.current?.url, first)
        XCTAssertEqual(shared.current?.info?.entries.map(\.name), ["payload.bin"])

        app.receive([first, second])
        XCTAssertNil(app.prompt)
        XCTAssertEqual(app.sessions.map(\.url), [first])
        let session = try XCTUnwrap(app.current)
        try await settle { session.canOperate }
        XCTAssertTrue(session.drop([second], modifiers: []))
        XCTAssertNil(app.prompt)
        XCTAssertTrue(app.receive(DropInput(batchID: "split", urls: [second, first, payload], target: .welcome)))
        guard case let .create(create) = app.prompt else { return XCTFail("Missing ordinary input") }
        XCTAssertEqual(create.inputs, [payload])
        app.prompt = nil
        XCTAssertTrue(app.receive(DropInput(batchID: "batch", urls: [second, first], target: .tabBar, modifiers: .option)))
        guard case let .queue(queue) = app.prompt else { return XCTFail("Expected batch") }
        XCTAssertEqual(queue.jobs.map(\.url), [first])
        app.prompt = nil
        app.extractAll([second, first])
        guard case let .queue(direct) = app.prompt else { return XCTFail("Expected direct batch") }
        XCTAssertEqual(direct.jobs.map(\.url), [first])
        direct.start()
        try await settle { !direct.isRunning }
        XCTAssertEqual(direct.doneCount, 1)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("payload 2.bin")), try Data(contentsOf: payload))
    }

    func testRecentsCanonicalizeExistingAndNewTemporaryAliases() async throws {
        let path = "/tmp/MacUnzipTests-\(UUID().uuidString).zip"
        let short = URL(fileURLWithPath: path)
        let full = URL(fileURLWithPath: "/private" + path)
        let archive = try await fixture("alias")
        try Data(contentsOf: archive).write(to: short)
        defer { try? FileManager.default.removeItem(at: short) }
        let canonical = full.resolvingSymlinksInPath().standardizedFileURL
        UserDefaults.standard.set([path, full.path], forKey: "recent.archives")
        XCTAssertEqual(RecentArchives.list(), [canonical])
        XCTAssertEqual(UserDefaults.standard.stringArray(forKey: "recent.archives"), [canonical.path])
        app.open(short)
        app.open(full)
        try await settle { app.current?.canOperate == true }
        XCTAssertEqual(app.sessions.count, 1)
        XCTAssertEqual(RecentArchives.list(), [canonical])
        RecentArchives.remove(short)
        XCTAssertTrue(RecentArchives.list().isEmpty)
    }

    func testQueueConflictCancelAffectsOneJobAndAllowsRetry() async throws {
        let first = try await fixture("one")
        let second = try await fixture("two")
        let folder = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let existing = folder.appendingPathComponent("one")
        try Data("reserved".utf8).write(to: existing)
        let parent = try XCTUnwrap(MainAppWindow.document)
        AppPreferences.defaultConflictPolicy = .ask
        let queue = ExtractionQueue(urls: [first, second], in: app, destination: .into(folder))
        queue.start()
        try await settle("first conflict", timeout: 5) { parent.attachedSheet != nil || !queue.isRunning }
        let sheet = try XCTUnwrap(parent.attachedSheet?.contentViewController as? NSHostingController<ConflictSheetView>)
        XCTAssertEqual(queue.jobs[1].state, .waiting)
        sheet.rootView.decide(.cancel)
        try await settle { !queue.isRunning }
        XCTAssertFalse(queue.isCancelled)
        XCTAssertEqual(queue.jobs[0].state, .cancelled)
        XCTAssertEqual(queue.cancelledCount, 1)
        XCTAssertEqual(queue.doneCount, 1)
        XCTAssertEqual(QueueView.headerTitle(for: queue), L("解压完成（含例外）"))
        XCTAssertEqual(try Data(contentsOf: existing), Data("reserved".utf8))
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("two/README.md")), Data("readme".utf8))
        try FileManager.default.removeItem(at: existing)
        queue.retry(at: 0)
        try await settle { !queue.isRunning }
        XCTAssertEqual(queue.doneCount, 2)
        XCTAssertEqual(queue.cancelledCount, 0)
    }

    func testQuickZipFIFOTracksSecondJobAndPreservesBothOutputs() async throws {
        let input = root.appendingPathComponent("twice.txt")
        try Self.noise(count: 512_000).write(to: input)
        let first = Task { await self.app.performFinderAction(.compressZip, on: [input]) }
        try await settle { app.zipTask != nil }
        let firstID = try XCTUnwrap(app.zipTask?.id)
        let second = Task { await self.app.performFinderAction(.compressZip, on: [input]) }
        await first.value
        XCTAssertTrue(app.hasActiveTasks)
        XCTAssertNotEqual(try XCTUnwrap(app.zipTask?.id), firstID)
        await second.value
        XCTAssertFalse(app.hasActiveTasks)
        for name in ["twice.zip", "twice 2.zip"] {
            let archive = try await app.engine.open(root.appendingPathComponent(name))
            XCTAssertEqual(archive.info.entries.map(\.name), ["twice.txt"])
            let problems = try await archive.verify()
            XCTAssertTrue(problems.isEmpty)
        }
    }

    func testShutdownWaitsForCancelledQueueAndSessionStaging() async throws {
        let first = try await fixture("staging")
        let second = try await fixture("waiting")
        let main = try XCTUnwrap(MainAppWindow.document)
        AppPreferences.defaultConflictPolicy = .ask
        app.open(first)
        let session = try XCTUnwrap(app.current)
        try await settle { session.canOperate }
        session.extract(to: .besideArchive)
        try await settle { main.attachedSheet != nil }
        app.extractAll([first, second])
        guard case let .queue(queue) = app.prompt else { return XCTFail("Expected batch") }
        queue.start()
        func staging() -> [String] {
            (try? names(in: root).filter { $0.hasPrefix(".macunzip-partial-") }) ?? []
        }
        try await settle("two real extractions", timeout: 5) { staging().count == 2 }
        let cleaned = await app.cancelAndWaitForActiveTasks()
        XCTAssertTrue(cleaned)
        XCTAssertTrue(staging().isEmpty)
        XCTAssertFalse(app.hasActiveTasks)
        XCTAssertFalse(queue.isRunning)
        XCTAssertTrue(queue.isCancelled)
        XCTAssertEqual(queue.cancelledCount, 2)
        XCTAssertNil(main.attachedSheet)
    }

    func testDockAndCreateRestoreDocumentWithSettingsVisible() async throws {
        let delegate = try XCTUnwrap(MacUnzipAppDelegate.shared)
        let shared = AppModel.shared
        let openSettings = try XCTUnwrap(MainAppWindow.openSettings)
        openSettings()
        func settingsWindow() -> NSWindow? {
            NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue == "com_apple_SwiftUI_Settings_window" }
        }
        try await settle("settings") { settingsWindow() != nil }
        let settings = try XCTUnwrap(settingsWindow())
        defer { shared.prompt = nil; settings.close() }
        let main = try XCTUnwrap(MainAppWindow.document)
        main.performClose(nil)
        try await settle("closed before Dock reopen", timeout: 5) { !main.isVisible && MainAppWindow.document == nil }
        XCTAssertTrue(settings.isVisible)
        XCTAssertFalse(delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true))
        try await settle("Dock reopen", timeout: 5) { MainAppWindow.document?.isVisible == true }
        let reopened = try XCTUnwrap(MainAppWindow.document)
        XCTAssertTrue(reopened.delegate is MainWindowCloseGuard)
        reopened.performClose(nil)
        try await settle("closed before create", timeout: 5) { !reopened.isVisible && MainAppWindow.document == nil }
        XCTAssertTrue(settings.isVisible)
        shared.createArchive()
        try await settle("create sheet", timeout: 5) { MainAppWindow.document?.attachedSheet?.isVisible == true }
        guard case .create = shared.prompt else { return XCTFail("Expected create sheet") }
        shared.prompt = nil
        try await settle("dismiss create", timeout: 5) { MainAppWindow.document?.attachedSheet == nil }
    }

    func testConfirmedWindowCloseWaitsForRealQuickZipCleanup() async throws {
        let shared = AppModel.shared
        let main = try XCTUnwrap(MainAppWindow.document)
        let guardProxy = try XCTUnwrap(main.delegate as? MainWindowCloseGuard)
        let settings = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
                                styleMask: .titled, backing: .buffered, defer: false)
        settings.isReleasedWhenClosed = false
        settings.orderFront(nil)
        defer { settings.close(); shared.toast = nil }
        let input = root.appendingPathComponent("cancel.bin")
        let block = Self.noise(count: 128 << 10)
        var bytes = Data()
        for _ in 0..<256 { bytes.append(block) }
        try bytes.write(to: input)
        let request = Task { await shared.performFinderAction(.compressZip, on: [input]) }
        func staging() -> [String] { (try? names(in: root).filter { $0.hasPrefix(".macunzip-tmp-") }) ?? [] }
        try await settle("real compression", timeout: 5) { !staging().isEmpty }
        // Answer the actual confirmation alert without driving another application.
        let confirm = Timer(timeInterval: 0.05, repeats: false) { _ in
            MainActor.assumeIsolated { NSApp.stopModal(withCode: .alertSecondButtonReturn) }
        }
        RunLoop.main.add(confirm, forMode: .modalPanel)
        defer { confirm.invalidate() }
        main.performClose(nil)
        XCTAssertTrue(main.isVisible)
        XCTAssertTrue(guardProxy.isClosing)
        try await settle("deferred close", timeout: 7) { !main.isVisible }
        XCTAssertFalse(shared.hasActiveTasks)
        XCTAssertTrue(staging().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("cancel.zip").path))
        await request.value
        MainAppWindow.show()
        try await settle { MainAppWindow.document?.isVisible == true }
    }

    private func submitFinder(_ action: FinderAction, _ urls: [URL]) async throws {
        let payload = FinderActionPayload(action: action, paths: urls.map(\.path))
        let url = try XCTUnwrap(payload.encodedURL())
        await app.receiveFinderRequest(try XCTUnwrap(FinderActionPayload.decode(url)))
    }

    func testFinderOpenAndExtractHereDoNotOverwriteOrUseTabSelection() async throws {
        let a = try await fixture("source")
        let b = try await fixture("other")
        try await submitFinder(.open, [a, b, a])
        XCTAssertEqual(app.sessions.count, 2)
        try await settle { self.app.sessions.allSatisfy(\.canOperate) }
        let session = app.sessions[0]
        session.selection = [try XCTUnwrap(session.info?.entries.first { $0.name == "guide.pdf" }?.id)]
        let original = root.appendingPathComponent("source/README.md")
        try Data("reserved".utf8).write(to: original)
        AppPreferences.defaultConflictPolicy = .overwrite
        try await submitFinder(.extractHere, [a, original])
        XCTAssertTrue(app.current === session)
        XCTAssertNotNil(session.lastExtractionReport)
        XCTAssertNil(app.prompt)
        XCTAssertEqual(try Data(contentsOf: original), Data("reserved".utf8))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("source 2/README.md")), Data("readme".utf8))
        XCTAssertNotNil(app.toast?.action)
        XCTAssertNotNil(app.finderExtensionStatus.lastFinderRequestAt)
        XCTAssertEqual(app.finderExtensionStatus.currentAppPath, Bundle.main.bundleURL.path)
    }

    func testFinderSingleAndBatchDestinationAutoStart() async throws {
        let a = try await fixture("first")
        let b = try await fixture("second")
        let output = root.appendingPathComponent("selected", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        var panels = [Bool]()
        app.finderDestinationPicker = { panel in
            XCTAssertEqual(panel.directoryURL?.standardizedFileURL.path, a.deletingLastPathComponent().standardizedFileURL.path)
            XCTAssertTrue(panel.canChooseDirectories && !panel.canChooseFiles)
            panels.append(panel.accessoryView != nil)
            return output
        }
        try await submitFinder(.extractTo, [a])
        XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("first/README.md")), Data("readme".utf8))
        for action in [FinderAction.extractHere, .extractTo] {
            try await submitFinder(action, [a, b])
            guard case let .queue(queue) = app.prompt else { return XCTFail("No queue") }
            XCTAssertTrue(queue.isStarted)
            try await settle { !queue.isRunning }
            XCTAssertEqual(queue.doneCount, 2)
            let path = (action == .extractHere ? root! : output).appendingPathComponent(action == .extractHere ? "second 2/README.md" : "second/README.md")
            XCTAssertEqual(try Data(contentsOf: path), Data("readme".utf8))
            app.prompt = nil
        }
        XCTAssertEqual(panels, [true, false])
    }

    func testFinderQuickZipFromServiceNeverReplacesInputAndVerifiesBytes() async throws {
        let input = root.appendingPathComponent("项目 # + &.zip")
        let bytes = Data("original".utf8)
        try bytes.write(to: input)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.writeObjects([input as NSURL]))
        var request: FinderActionPayload?
        let service = ArchiveServiceProvider { request = $0 }
        service.compressZipFromService(board, userData: nil, error: nil)
        await app.receiveFinderRequest(try XCTUnwrap(request))
        XCTAssertNil(app.zipTask)
        XCTAssertNil(app.prompt)
        XCTAssertNotNil(app.toast?.action)
        XCTAssertEqual(try Data(contentsOf: input), bytes)
        let zip = root.appendingPathComponent("项目 # + & 2.zip")
        try runPython("""
        import sys, zipfile
        with zipfile.ZipFile(sys.argv[1]) as z:
            assert z.namelist() == [sys.argv[2]]
            assert z.read(sys.argv[2]) == b'original'
        """, arguments: [zip.path, input.lastPathComponent])
    }

    func testFinderEncryptedSessionResumesAfterUnlock() async throws {
        let archive = try await fixture("locked", password: "test123", format: .sevenZip)
        let request = Task { try await submitFinder(.extractHere, [archive]) }
        try await settle { self.app.current?.lock != nil }
        app.current?.unlock(with: "test123")
        try await request.value
        XCTAssertNotNil(app.current?.lastExtractionReport)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("locked 2/README.md")), Data("readme".utf8))
    }

    func testQueueRemoveAndRetryOnlyEligibleJobs() async throws {
        let archive = try await fixture("retry")
        let missing = root.appendingPathComponent("missing.zip")
        let queue = ExtractionQueue(urls: [archive, missing], in: app)
        queue.remove(at: -1)
        queue.remove(at: 0)
        XCTAssertEqual(queue.jobs.map(\.url), [missing])
        queue.start()
        queue.remove(at: 0)
        try await settle { !queue.isRunning }
        XCTAssertEqual(queue.failedCount, 1)
        try FileManager.default.copyItem(at: archive, to: missing)
        queue.retry(at: 0)
        XCTAssertTrue(queue.isRunning)
        try await settle { !queue.isRunning }
        XCTAssertEqual(queue.doneCount, 1)
        queue.retry(at: 0)
        XCTAssertFalse(queue.isRunning)
        let cancelled = ExtractionQueue(urls: [archive], in: app)
        cancelled.cancel()
        cancelled.retry(at: 0)
        try await settle { !cancelled.isRunning }
        XCTAssertEqual(cancelled.doneCount, 1)
    }

    func testFinderCreateRequestsStayInOrderWithUniqueSheetIDs() async throws {
        let a = root.appendingPathComponent("one"), b = root.appendingPathComponent("two")
        await app.performFinderAction(.compress, on: [a])
        let first = try XCTUnwrap(app.prompt?.id)
        guard case let .create(original) = app.prompt else { return XCTFail() }
        let firstFormat = original.format
        await app.performFinderAction(.compress, on: [b])
        XCTAssertEqual(app.prompt?.id, first)
        app.prompt = nil
        try await settle { self.app.prompt != nil }
        guard case let .create(second) = app.prompt else { return XCTFail() }
        XCTAssertNotEqual(first, app.prompt?.id)
        XCTAssertEqual(second.inputs, [b])
        XCTAssertEqual(second.format, firstFormat)
    }

    func testDestinationAccessoryFollowsOpenPanelAppearance() async throws {
        let previous = NSApp.appearance
        defer { NSApp.appearance = previous }
        let session = try await opened(try await fixture("appearance"))
        app.setAppearance(.dark)
        let (panel, accessory) = app.makeDestinationPanel(for: session, selection: [])
        defer { panel.close() }
        XCTAssertTrue(panel.accessoryView === accessory.view)
        XCTAssertEqual(panel.appearance?.name, .darkAqua)
        XCTAssertNil(accessory.view.appearance)
        app.setAppearance(.light)
        XCTAssertEqual(panel.appearance?.name, .aqua)
        XCTAssertEqual(accessory.view.appearance?.name, .aqua)
        app.setAppearance(.system)
        XCTAssertNil(panel.appearance)
        XCTAssertNil(accessory.view.appearance)
    }

    func testAppearancePersistsTogglesAndResets() throws {
        let previous = NSApp.appearance
        defer { NSApp.appearance = previous }
        XCTAssertEqual(app.appearanceMode, .system)
        app.setAppearance(.dark)
        XCTAssertEqual(NSApp.appearance?.name, .darkAqua)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "app.appearance"), "dark")
        app.toggleAppearance()
        XCTAssertEqual(app.appearanceMode, .light)
        XCTAssertEqual(NSApp.appearance?.name, .aqua)
        app.toggleAppearance()
        XCTAssertEqual(app.appearanceMode, .dark)
        app.resetAllPreferences()
        XCTAssertNil(NSApp.appearance)
        XCTAssertEqual(app.appearanceMode, .system)
        for size: CGFloat in [20, 56, 64] {
            let icon = Icons.icon("docx", size: size)
            XCTAssertEqual(icon.size.width, size)
            XCTAssertEqual(icon.representations.first?.pixelsWide, Int(size * 2))
            XCTAssertTrue(icon === Icons.icon("docx", size: size))
        }
    }

    func testGridSearchIncludesDocuments() async throws {
        let session = try await opened(try await fixture("search"))
        session.viewMode = .grid
        session.searchText = "docs"
        try await settle(until: { session.matches != nil })
        XCTAssertEqual(session.matches, session.rows.count)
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
        session.unlock(with: "incorrect")
        XCTAssertFalse(session.canDragOut)
        try await settle("incorrect drag password") { session.lock?.attempts == 1 }
        XCTAssertNil(session.promise(for: node.id))
        XCTAssertFalse(session.canDragOut)
        XCTAssertEqual(session.archiveVersion, version)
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
        session.extract(scope: .selected([docs.id]), to: .folder(destination))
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

    func testNestedQuickExtractionAndSourceSurviveParentClose() async throws {
        let input = root.appendingPathComponent("single.txt")
        try Data("payload".utf8).write(to: input)
        let inner = try await app.engine.create(.init(folder: root, name: "inner", format: .zip, inputs: [input])).archives[0]
        let outer = try await app.engine.create(.init(folder: root, name: "outer", format: .zip, inputs: [inner])).archives[0]
        let parent = try await opened(outer)
        let entry = try XCTUnwrap(parent.info?.entries.first)
        let preview = try await parent.scratchFile(for: entry.id)
        app.openNested(entry, from: parent)
        try await settle("nested ready") { self.app.current?.isNested == true && self.app.current?.isReady == true }
        let child = try XCTUnwrap(app.current)
        XCTAssertEqual(child.originDirectoryURL.standardizedFileURL.path, root.standardizedFileURL.path)
        XCTAssertNotEqual(child.url, preview)
        child.extractBesideArchive()
        let output = root.appendingPathComponent("single 2.txt")
        try await settle("published beside outer") { FileManager.default.fileExists(atPath: output.path) }
        try Data("edited".utf8).write(to: output)
        parent.close()
        try await settle("parent cleanup") { !FileManager.default.fileExists(atPath: preview.path) }
        XCTAssertEqual(try Data(contentsOf: output), Data("edited".utf8))
        let childVersion = child.archiveVersion
        child.reopen(encoding: .automatic)
        try await settle("child reopens") { child.archiveVersion > childVersion }
        XCTAssertEqual(child.info?.fileCount, 1)
        app.close(child)
    }

    func testExternalReplacementRaisesPromptAndRefreshesListing() async throws {
        let original = try await fixture("old")
        let updated = try await fixture("new")
        let session = try await opened(original)
        session.select(session.rows[0].id)
        let version = session.archiveVersion
        let data = try Data(contentsOf: updated)
        try data.write(to: original, options: .atomic)
        session.rename(try XCTUnwrap(session.rows.first?.id), to: "renamed")
        try await settle("refresh changed source") { session.archiveVersion > version && session.rows.first?.name == "new" }
        guard case .failure = app.prompt else { return XCTFail("source change not shown") }
        XCTAssertEqual(session.extractionScope, .selected([]))
        XCTAssertEqual(try Data(contentsOf: original), data)
    }

    func testSelectionIntersectionOnMainActorAfterSorting100000Rows() async throws {
        let session = try await opened(try await fixture("sort"))
        let (rows, visible) = await Task.detached {
            let rows = (0..<100_000).reversed().map { id in
                Row(id: id, name: String(id), path: String(id), isDirectory: false, isSymlink: false,
                    isUnsafe: false, isEncrypted: false, rawSize: 0, rawPackedSize: 0, rawModified: nil, icon: "", count: nil)
            }
            return (rows, Set(rows.map(\.id)))
        }.value
        session.selection = Set(0...100_000)
        let elapsed = ContinuousClock().measure {
            session.show(rows, nil, truncated: false, visibleIDs: visible)
        }
        print("MainActor 100k selection intersection: \(elapsed)")
        XCTAssertEqual(session.selection, visible)
        XCTAssertLessThan(elapsed, .milliseconds(200))
    }

    func testDuplicateStoredPathPromisesTrackIDs() async throws {
        let inputs = ["a.txt", "b.txt"].map { root.appendingPathComponent($0) }
        for input in inputs { try Data(input.lastPathComponent.prefix(1).utf8).write(to: input) }
        let zip = try await app.engine.create(.init(folder: root, name: "same", format: .zip, inputs: inputs)).archives[0]
        var bytes = try Data(contentsOf: zip)
        for _ in 0..<2 {
            let range = try XCTUnwrap(bytes.range(of: Data("b.txt".utf8)))
            bytes.replaceSubrange(range, with: Data("a.txt".utf8))
        }
        try bytes.write(to: zip)
        let session = try await opened(zip)
        let archive = try XCTUnwrap(session.archive)
        XCTAssertEqual(archive.info.entries.map(\.path), ["a.txt", "a.txt"])
        session.selection = [0, 1]
        let providers = try [0, 1].map { try XCTUnwrap(session.promise(for: $0)) }
        for id in [1, 0] {
            let provider = providers[id]
            let delegate = try XCTUnwrap(provider.delegate as? EntryPromise)
            let target = root.appendingPathComponent("output-\(id)")
            try await delegate.filePromiseProvider(NSFilePromiseProvider(fileType: provider.fileType, delegate: delegate), writePromiseTo: target)
            let expected = try await archive.read(archive.info.entries[id])
            XCTAssertEqual(try Data(contentsOf: target), expected)
        }
        XCTAssertFalse(try names(in: root).contains { $0.hasPrefix(".macunzip-drag-") })
    }

    func testFolderAccessoryRejectsInvalidNamesBeforeConfirming() throws {
        let accessory = OpenPanelAccessoryController(archiveName: "archive.zip", selectionEmpty: true)
        accessory.createFolderCheckbox.state = .on
        for value in ["", "  ", ".", "..", "a/b", "a\tb"] {
            accessory.folderNameField.stringValue = value
            XCTAssertThrowsError(try accessory.panel(accessory, validate: root))
            XCTAssertNil(accessory.makeOverrides())
        }
        accessory.folderNameField.stringValue = "  Reports "
        XCTAssertNoThrow(try accessory.panel(accessory, validate: root))
        guard case .alwaysCreate("Reports") = accessory.makeOverrides()?.folderPolicy else { return XCTFail("trim") }
        accessory.createFolderCheckbox.state = .off
        accessory.folderNameField.stringValue = ""
        guard case .extractLoose = accessory.makeOverrides()?.folderPolicy else { return XCTFail("explicit loose") }
    }

    func testGalleryKeepsFirstVersionAndSessionUntilExit() async throws {
        let zip = try await fixture("gallery")
        let session = try await opened(zip)
        let view = GalleryDragSourceView(frame: .zero)
        view.session = session
        view.beginDrop(sequence: 7)
        let first = try XCTUnwrap(view.expectedVersion(sequence: 7))
        session.reopen(encoding: .automatic)
        try await settle { session.archiveVersion != first }
        view.beginDrop(sequence: 7)
        XCTAssertEqual(view.expectedVersion(sequence: 7), first)
        XCTAssertFalse(session.drop([zip], batchID: "7", expectedVersion: view.expectedVersion(sequence: 7)))
        let other = try await opened(zip)
        view.session = other
        XCTAssertNil(view.expectedVersion(sequence: 7))
        view.draggingExited(nil)
        view.beginDrop(sequence: 8)
        XCTAssertEqual(view.expectedVersion(sequence: 8), other.archiveVersion)
        view.concludeDragOperation(nil)
        XCTAssertNil(view.expectedVersion(sequence: 8))
    }

    func testFinderAndApplicationUseSameExtensions() {
        XCTAssertEqual(ArchiveFileTypes.extensions, ArchiveExtensions.supported)
        for ext in ArchiveExtensions.supported.union(["zstd", "cpio"]) {
            XCTAssertTrue(ArchiveFileTypes.isArchive(path: "test." + ext.uppercased()))
        }
    }

    func testConflictSheetReleasesAfterDecisionDismissalAndCancellation() async throws {
        let zip = try await fixture("sheet")
        let archive = try await app.engine.open(zip)
        let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300),
                              styleMask: .titled, backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        parent.orderFront(nil)
        let controllers = NSHashTable<NSViewController>.weakObjects()
        for scenario in 0...2 {
            var options = ExtractOptions()
            options.conflictPolicy = .ask { item in await ConflictPrompt.decide(item, parent: parent) }
            let task = Task { try await archive.extract(options: options) }
            try await settle("attach sheet", timeout: 5) { autoreleasepool { parent.attachedSheet != nil } }
            try autoreleasepool {
                let sheet = try XCTUnwrap(parent.attachedSheet)
                controllers.add(sheet.contentViewController)
                if scenario == 0 {
                    try XCTUnwrap(sheet.contentViewController as? NSHostingController<ConflictSheetView>).rootView.decide(.init(.skip, applyToRemaining: true))
                } else if scenario == 1 {
                    parent.endSheet(sheet)
                } else { task.cancel() }
            }
            do {
                let result = try await task.value
                XCTAssertEqual(scenario, 0)
                XCTAssertEqual(result.report.publishedFiles, 0)
            } catch { XCTAssertEqual(error as? ArchiveError, .cancelled); XCTAssertNotEqual(scenario, 0) }
            try await settle("sheet detached", timeout: 5) { autoreleasepool { parent.attachedSheet == nil } }
            // XCTest may retain ordered-out NSWindows through the end of a
            // test. The hosting controller owns the decision closure.
            try await settle("hosting released") { autoreleasepool { controllers.allObjects.isEmpty } }
        }
        parent.close()
    }

    func testQueueRequiresConfirmationFreezesTargetAndStopsWaitingJobs() async throws {
        let first = try await fixture("first")
        let second = try await fixture("second")
        let folder = root.appendingPathComponent("unified")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let queue = ExtractionQueue(urls: [first, second], in: app)
        await Task.yield()
        XCTAssertFalse(queue.isStarted)
        XCTAssertTrue(queue.jobs.allSatisfy { $0.state == .waiting })
        queue.setDestination(.into(folder))
        queue.start()
        queue.setDestination(.besideArchive)
        try await settle("unified") { queue.doneCount == 2 }
        XCTAssertEqual(try names(in: folder), ["first", "second"])
        let locked = try await fixture("locked", password: "test123", format: .sevenZip)
        // Hold the next job at a real conflict so the final job is still
        // waiting even when a tiny archive would finish in one polling tick.
        let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 340),
                              styleMask: .titled, backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        let prior = MainAppWindow.document
        MainAppWindow.document = parent
        defer { MainAppWindow.document = prior; parent.close() }
        AppPreferences.defaultConflictPolicy = .ask
        let cancelled = ExtractionQueue(urls: [locked, first, second], in: app)
        cancelled.start()
        try await settle("locked before remaining", timeout: 5) { cancelled.needsAttention == [0] && parent.attachedSheet != nil }
        XCTAssertEqual(cancelled.jobs.last?.state, .waiting)
        cancelled.cancel()
        cancelled.skip(0)
        cancelled.unlock(0, with: "test123")
        cancelled.start()
        try await settle { !cancelled.isRunning }
        XCTAssertTrue(cancelled.isCancelled)
        XCTAssertEqual(cancelled.jobs.last?.state, .cancelled)
        XCTAssertFalse(cancelled.jobs.contains { $0.state == .waiting })
        XCTAssertFalse(try names(in: root).contains("second 2"))
    }

    func testQueueReportsAllSkippedAndPartialCorruption() async throws {
        let first = try await fixture("skip")
        let queue = ExtractionQueue(urls: [first], in: app)
        AppPreferences.defaultConflictPolicy = .skip
        queue.start()
        try await settle { !queue.isRunning }
        XCTAssertEqual(queue.jobs[0].state, .skipped)
        XCTAssertEqual(queue.jobs[0].report?.skippedConflicts, 3)
        XCTAssertEqual(queue.jobs[0].report?.publishedFiles, 0)
        XCTAssertNil(app.toast)
        var bytes = try Data(contentsOf: first)
        for index in 0..<(bytes.count - 46) where Array(bytes[index..<index+4]) == [0x50, 0x4b, 0x01, 0x02] {
            if bytes[index+24] > 0 { bytes[index+16] ^= 0xff; break }
        }
        try bytes.write(to: first)
        AppPreferences.defaultConflictPolicy = .keepBoth
        let damaged = ExtractionQueue(urls: [first], in: app)
        damaged.start()
        try await settle { !damaged.isRunning }
        guard case .partial = damaged.jobs[0].state else { return XCTFail("partial job marked complete") }
        XCTAssertEqual(damaged.jobs[0].report?.problems.count, 1)
        XCTAssertEqual(damaged.jobs[0].report?.publishedFiles, 2)
        XCTAssertNil(app.toast)
    }

    func testConflictQueueUsesMinimizedDocumentAndSerializesDecisions() async throws {
        let archive = try await app.engine.open(fixture("serial"))
        let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 340),
                              styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        let prior = MainAppWindow.document
        MainAppWindow.document = parent
        defer { MainAppWindow.document = prior; parent.close() }
        parent.orderFront(nil)
        parent.miniaturize(nil)
        try await settle("minimized", timeout: 5) { parent.isMiniaturized }
        var options = ExtractOptions()
        var requests = 0
        options.conflictPolicy = .ask { item in
            await MainActor.run { requests += 1 }
            return await ConflictPrompt.decide(item)
        }
        let first = Task { try await archive.extract(options: options) }
        defer { first.cancel() }
        try await settle("first sheet", timeout: 5) { parent.attachedSheet != nil }
        XCTAssertFalse(parent.isMiniaturized)
        let sheet = try XCTUnwrap(parent.attachedSheet)
        let second = Task { try await archive.extract(options: options) }
        defer { second.cancel() }
        try await settle("second request", timeout: 5) { requests == 2 }
        let waiting = Task { try await archive.extract(options: options) }
        try await settle("third request", timeout: 5) { requests == 3 }
        waiting.cancel()
        do { _ = try await waiting.value; XCTFail("queued cancellation") }
        catch { XCTAssertEqual(error as? ArchiveError, .cancelled) }
        XCTAssertEqual(parent.sheets, [sheet])
        let view = try XCTUnwrap(sheet.contentViewController as? NSHostingController<ConflictSheetView>).rootView
        view.decide(.init(.skip, applyToRemaining: true))
        view.decide(.cancel)
        let result = try await first.value
        XCTAssertEqual(result.report.skippedConflicts, 3)
        try await settle("second sheet", timeout: 5) { parent.attachedSheet != nil && parent.attachedSheet !== sheet }
        let next = try XCTUnwrap(parent.attachedSheet)
        XCTAssertEqual(parent.sheets, [next])
        parent.endSheet(next)
        do { _ = try await second.value; XCTFail("dismissal must cancel") }
        catch { XCTAssertEqual(error as? ArchiveError, .cancelled) }
        try await settle("all sheets detached", timeout: 5) { parent.sheets.isEmpty }
    }

    func testPreviewAndOpenLeaveForegroundExtractionRunning() async throws {
        let session = try await opened(fixture("background"))
        let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 340),
                              styleMask: .titled, backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        parent.orderFront(nil)
        defer { session.close(); parent.close() }
        let overrides = ExtractionOverrides(conflictPolicy: .ask { await ConflictPrompt.decide($0, parent: parent) },
                                            revealAfterExtraction: false)
        session.extract(to: .besideArchive, overrides: overrides)
        try await settle("paused for conflict", timeout: 5) { parent.attachedSheet != nil }
        let token = session.operationID
        let ids = try XCTUnwrap(session.info).entries.filter(\.isRegularFile).map(\.id)
        var preview = [URL](), opened = [URL]()
        var inspected: URL?
        await session.previewFile(for: ids[0]) { inspected = $0 }
        XCTAssertNotNil(inspected)
        session.unpack(ids, for: .quickLook) { preview = $0 }
        session.unpack([ids[0]], for: .open) { opened = $0 }
        try await settle("scratch deliveries", timeout: 5) { preview.count == 3 && opened.count == 1 }
        XCTAssertEqual(preview.first, opened.first)
        XCTAssertEqual(session.operationID, token)
        XCTAssertTrue(session.busy)
        let controller = try XCTUnwrap(parent.attachedSheet?.contentViewController as? NSHostingController<ConflictSheetView>)
        controller.rootView.decide(.init(.keepBoth, applyToRemaining: true))
        try await settle { !session.busy }
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("background/README 2.md"), encoding: .utf8), "readme")
        session.extract(to: .besideArchive, overrides: overrides)
        try await settle("next extraction", timeout: 5) { parent.attachedSheet != nil }
        session.cancel()
        XCTAssertEqual(app.toast?.text, L("已取消"))
        try await settle("cancelled", timeout: 5) { !session.busy && parent.attachedSheet == nil }
    }

    func testPartialDragCleansUpAndLatePromiseStillWorks() async throws {
        let session = try await opened(fixture("subset"))
        let entries = try XCTUnwrap(session.info).entries.filter(\.isRegularFile)
        session.selection = [entries[0].id, entries[1].id]
        let output = root.appendingPathComponent("received")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        for cancelled in [false, true] {
            let providers = try entries.prefix(2).map { try XCTUnwrap(session.promise(for: $0.id)) }
            let task = try XCTUnwrap(app.dragExports.last)
            let delegate = try XCTUnwrap(providers[0].delegate as? EntryPromise)
            let file = output.appendingPathComponent("first-\(cancelled)")
            try await delegate.filePromiseProvider(NSFilePromiseProvider(fileType: providers[0].fileType, delegate: delegate), writePromiseTo: file)
            XCTAssertTrue(try names(in: output).contains { $0.hasPrefix(".macunzip-drag-") })
            session.endDrag(cancelled: cancelled)
            try await settle("retired drag", timeout: 6) { !task.isCancellable && self.app.dragExports.isEmpty }
            XCTAssertEqual(task.state, .cancelled)
            XCTAssertFalse(try names(in: output).contains { $0.hasPrefix(".macunzip-drag-") })
            XCTAssertEqual(try Data(contentsOf: file), try Data(contentsOf: root.appendingPathComponent(entries[0].path)))
            if !cancelled {
                let late = try XCTUnwrap(providers[1].delegate as? EntryPromise)
                let next = output.appendingPathComponent("late")
                try await late.filePromiseProvider(NSFilePromiseProvider(fileType: providers[1].fileType, delegate: late), writePromiseTo: next)
                XCTAssertEqual(try Data(contentsOf: next), try Data(contentsOf: root.appendingPathComponent(entries[1].path)))
            }
        }
    }

    func testFailedPromiseRetiresWithoutRemovingReceiverFile() async throws {
        let session = try await opened(fixture("delivery-failure"))
        let id = try XCTUnwrap(session.info?.entries.first(where: \.isRegularFile)?.id)
        let provider = try XCTUnwrap(session.promise(for: id))
        let task = try XCTUnwrap(app.dragExports.last)
        let delegate = try XCTUnwrap(provider.delegate as? EntryPromise)
        let existing = root.appendingPathComponent("existing")
        try Data("mine".utf8).write(to: existing)
        do {
            try await delegate.filePromiseProvider(NSFilePromiseProvider(fileType: provider.fileType, delegate: delegate), writePromiseTo: existing)
            XCTFail("delivery cannot replace an existing file")
        } catch {}
        session.endDrag()
        try await settle("failed drag") { !task.isCancellable && self.app.dragExports.isEmpty }
        XCTAssertEqual(task.state, .failed)
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "mine")
        XCTAssertFalse(try names(in: root).contains { $0.hasPrefix(".macunzip-drag-") })
    }

    func testRenameAndManualCreationName() async throws {
        let session = try await opened(fixture("rename-check"))
        let id = try XCTUnwrap(session.info?.entries.first(where: \.isRegularFile)?.id)
        let token = session.operationID
        for name in ["sub/name", "  ", ".", "..", "a:b", "a\nb"] {
            session.rename(id, to: name)
            XCTAssertEqual(session.operationID, token)
            XCTAssertNotNil(app.prompt)
            app.prompt = nil
        }
        let one = root.appendingPathComponent("one.txt"), two = root.appendingPathComponent("two.txt")
        let model = CreateModel(inputs: [one, two], in: app)
        model.remove(two)
        XCTAssertEqual(model.name, "one")
        model.add([two])
        model.name = "one"
        model.remove(one)
        XCTAssertEqual(model.name, "one")
    }

    func testOversizeThumbnailSkipsScratch() async throws {
        let input = root.appendingPathComponent("large.mp4")
        try Data().write(to: input)
        let file = try FileHandle(forWritingTo: input)
        try file.truncate(atOffset: (64 << 20) + 1)
        try file.close()
        let zip = try await app.engine.create(CreationRequest(folder: root, name: "large", format: .zip, inputs: [input])).archives[0]
        let session = try await opened(zip)
        do { _ = try await Thumbnail.of(0, in: session); XCTFail("oversize thumbnail") }
        catch { XCTAssertEqual(error as? ThumbnailFailure, .unsupported) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: Scratch.root.appendingPathComponent("session-\(session.id.uuidString)").path))
    }

    // MARK: The queue

    func testTheQueueExtractsEachArchiveInTurn() async throws {
        let first = try await fixture("一")
        let second = try await fixture("二")
        let queue = ExtractionQueue(urls: [first, second], in: app)
        queue.start()
        XCTAssertTrue(queue.isRunning)
        try await settle("the queue", until: { queue.canClose && queue.doneCount == 2 })
        XCTAssertTrue(queue.jobs.allSatisfy { $0.report?.problems.isEmpty == true })
        // Each came out into the folder of the same name, beside its archive.
        for name in ["一", "二"] {
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(name).path).sorted(), ["README.md", "docs"], name)
        }
    }

    func testTheQueueWaitsForAPasswordAndCountsAWrongOne() async throws {
        let plain = try await fixture("明文")
        let locked = try await fixture("加密", password: "test123", format: .sevenZip)
        let queue = ExtractionQueue(urls: [plain, locked], in: app)
        queue.start()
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
        queue.start()
        try await settle("reaching the locked one", until: { queue.needsAttention == [0] && !queue.isRunning })
        queue.skip(0)
        try await settle("closing", until: { queue.canClose })
        XCTAssertEqual(queue.doneCount, 0)
        XCTAssertEqual(queue.skippedCount, 1)
        XCTAssertEqual(queue.failedCount, 0)
        XCTAssertEqual(queue.jobs[0].state, .manuallySkipped)
        queue.retry(at: 0)
        XCTAssertTrue(queue.isRunning)
        try await settle { !queue.isRunning }
        XCTAssertEqual(queue.needsAttention, [0])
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
        AppPreferences.viewMode = .grid
        AppPreferences.sort = SortRule(key: .size, ascending: false)

        AppPreferences.resetAll()

        XCTAssertEqual(AppPreferences.Destination.current, .ask)
        XCTAssertFalse(AppPreferences.revealAfterExtraction)
        XCTAssertEqual(CreationRequest.Format.current, .zip)
        XCTAssertFalse(AppPreferences.showPreview)
        XCTAssertEqual(AppPreferences.viewMode, .list)
        XCTAssertEqual(AppPreferences.sort, SortRule())
    }

    func testDestinationPanelDisclosesAccessoryAndPrepositionsAtOrigin() async throws {
        let regular = try await opened(try await fixture("panel-origin"))
        let config = app.destinationPanelConfig(for: regular)
        XCTAssertTrue(config.isAccessoryViewDisclosed)
        XCTAssertEqual(config.directoryURL.standardizedFileURL.path, root.standardizedFileURL.path)
        XCTAssertTrue(config.canChooseDirectories)
        XCTAssertFalse(config.canChooseFiles)
        XCTAssertTrue(config.canCreateDirectories)
        XCTAssertFalse(config.allowsMultipleSelection)
        let accessory = OpenPanelAccessoryController(archiveName: regular.url.lastPathComponent, selectionEmpty: true)
        XCTAssertEqual(accessory.createFolderCheckbox.state, .on)

        let innerInput = root.appendingPathComponent("inside.txt")
        try Data("nested".utf8).write(to: innerInput)
        let inner = try await app.engine.create(CreationRequest(folder: root, name: "inner-panel", format: .zip, inputs: [innerInput])).archives[0]
        let outer = try await app.engine.create(CreationRequest(folder: root, name: "outer-panel", format: .zip, inputs: [inner])).archives[0]
        let parent = try await opened(outer)
        let nestedEntry = try XCTUnwrap(parent.info?.entries.first)
        app.openNested(nestedEntry, from: parent)
        try await settle("nested ready for panel") { self.app.current?.isNested == true && self.app.current?.isReady == true }
        let child = try XCTUnwrap(app.current)
        let nestedConfig = app.destinationPanelConfig(for: child)
        XCTAssertTrue(nestedConfig.isAccessoryViewDisclosed)
        XCTAssertEqual(nestedConfig.directoryURL.standardizedFileURL.path, root.standardizedFileURL.path)
        app.close(child)
        app.close(parent)
    }

    func testResetAllPreferencesNotifiesToolbarAndRestoresAskDestination() {
        let target = root.appendingPathComponent("custom-out", isDirectory: true)
        AppPreferences.defaultExtractAction = .fixedFolder(target)
        AppPreferences.kindColumnVisibility = .hide
        AppPreferences.revealAfterExtraction = true
        let beforeVersion = app.preferencesVersion

        app.resetAllPreferences()

        XCTAssertGreaterThan(app.preferencesVersion, beforeVersion)
        XCTAssertEqual(AppPreferences.defaultExtractAction, .askDestination)
        XCTAssertEqual(AppPreferences.kindColumnVisibility, .auto)
        XCTAssertFalse(AppPreferences.revealAfterExtraction)
    }

    func testCloseCommandClosesCurrentTabBeforeMainWindow() async throws {
        let firstURL = try await fixture("tab-one")
        let secondURL = try await fixture("tab-two")
        let thirdURL = try await fixture("tab-three")
        let docWin = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: .titled, backing: .buffered, defer: false)
        let otherWin = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: .titled, backing: .buffered, defer: false)
        docWin.isReleasedWhenClosed = false
        otherWin.isReleasedWhenClosed = false
        let previousDoc = MainAppWindow.document
        MainAppWindow.document = docWin
        defer {
            MainAppWindow.document = previousDoc
            docWin.close()
            otherWin.close()
        }

        app.open(firstURL)
        app.open(secondURL)
        app.open(thirdURL)
        let s1 = app.sessions[0]
        let s2 = app.sessions[1]
        let s3 = app.sessions[2]
        app.current = s2

        var closedWindows: [NSWindow] = []
        let otherOutcome = app.handleCloseCommand(keyWindow: otherWin) { closedWindows.append($0) }
        XCTAssertEqual(otherOutcome, .closedOtherWindow)
        XCTAssertEqual(closedWindows, [otherWin])
        XCTAssertEqual(app.sessions.count, 3)

        let tabOutcome1 = app.handleCloseCommand(keyWindow: docWin) { closedWindows.append($0) }
        XCTAssertEqual(tabOutcome1, .closedTab)
        XCTAssertEqual(app.sessions.count, 2)
        XCTAssertTrue(app.current === s3, "Closing middle tab should select adjacent next tab")

        let tabOutcome2 = app.handleCloseCommand(keyWindow: docWin) { closedWindows.append($0) }
        XCTAssertEqual(tabOutcome2, .closedTab)
        XCTAssertTrue(app.current === s1)

        let tabOutcome3 = app.handleCloseCommand(keyWindow: docWin) { closedWindows.append($0) }
        XCTAssertEqual(tabOutcome3, .closedTab)
        XCTAssertNil(app.current)
        XCTAssertTrue(app.sessions.isEmpty)
        XCTAssertEqual(closedWindows, [otherWin], "Closing last tab returns to Welcome without closing main window")

        let winOutcome = app.handleCloseCommand(keyWindow: docWin) { closedWindows.append($0) }
        XCTAssertEqual(winOutcome, .closedMainWindow)
        XCTAssertEqual(closedWindows, [otherWin, docWin])
    }

    func testArchiveShortcutSuppressedWhenTextFieldIsFirstResponder() {
        let textField = NSTextField(string: "query")
        let textView = NSTextView()
        let plainView = NSView()
        let keyDown = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .option],
            timestamp: 0, windowNumber: 0, context: nil, characters: "e",
            charactersIgnoringModifiers: "e", isARepeat: false, keyCode: 14
        )
        XCTAssertTrue(AppModel.isTextInputResponder(textField))
        XCTAssertTrue(AppModel.isTextInputResponder(textView))
        XCTAssertFalse(AppModel.isTextInputResponder(plainView))
        XCTAssertTrue(AppModel.shouldSuppressArchiveShortcut(firstResponder: textField, event: keyDown))
        XCTAssertTrue(AppModel.shouldSuppressArchiveShortcut(firstResponder: textView, event: keyDown))
        XCTAssertFalse(AppModel.shouldSuppressArchiveShortcut(firstResponder: plainView, event: keyDown))
    }

    func testRenameValidatorRejectsBadNamesAndPreservesExtension() {
        for bad in ["", "   ", ".", "..", "dir/file", "a:b", "line\nbreak"] {
            if case .invalid = RenameValidator.validate(bad, originalName: "report.pdf", isDirectory: false) {
                continue
            }
            XCTFail("Expected invalid outcome for '\(bad)'")
        }
        XCTAssertEqual(
            RenameValidator.validate("final", originalName: "report.pdf", isDirectory: false),
            .valid(.init(resolvedName: "final.pdf", preservedExtension: true))
        )
        XCTAssertEqual(
            RenameValidator.validate("final.txt", originalName: "report.pdf", isDirectory: false),
            .valid(.init(resolvedName: "final.txt", preservedExtension: false))
        )
        XCTAssertEqual(
            RenameValidator.validate("FolderTwo", originalName: "Folder.One", isDirectory: true),
            .valid(.init(resolvedName: "FolderTwo", preservedExtension: false))
        )
        XCTAssertEqual(
            RenameValidator.validate("  trimmed ", originalName: "report.pdf", isDirectory: false),
            .valid(.init(resolvedName: "trimmed.pdf", preservedExtension: true))
        )
        XCTAssertEqual(RenameValidator.stemUTF16Length(of: "报告.pdf", isDirectory: false), 2)
        XCTAssertEqual(RenameValidator.stemUTF16Length(of: "v1.0目录", isDirectory: true), 6)
    }

    func testGalleryStatesKeyboardNavigationAndEditableContextMenu() async throws {
        XCTAssertEqual(GalleryThumbnailState.from(error: ThumbnailFailure.locked)?.isRetryableFailure, false)
        if case .locked = GalleryThumbnailState.from(error: ThumbnailFailure.locked) {} else {
            XCTFail("Expected .locked state")
        }
        if case .failed(retryable: false) = GalleryThumbnailState.from(error: ThumbnailFailure.unsupported) {} else {
            XCTFail("Expected non-retryable failed state for .unsupported")
        }
        if case .failed(retryable: true) = GalleryThumbnailState.from(error: ThumbnailFailure.failed) {} else {
            XCTFail("Expected retryable failed state for .failed")
        }
        XCTAssertNil(GalleryThumbnailState.from(error: CancellationError()))

        let session = try await opened(try await fixture("gallery-kbd"))
        let top = session.rows[0].id
        session.enter(top)
        try await settle("entering folder") { session.rows.count == 2 }
        let view = GalleryDragSourceView()
        view.session = session
        view.row = session.rows[0]
        view.columnsPerRow = 2
        XCTAssertTrue(view.acceptsFirstResponder)

        var focusedIDs: [Int] = []
        view.onNavigateFocus = { focusedIDs.append($0) }

        XCTAssertTrue(view.handleKey(keyCode: 124, modifiers: [])) // Right from row 0 -> row 1
        XCTAssertEqual(session.selection, [session.rows[1].id])
        XCTAssertTrue(view.handleKey(keyCode: 123, modifiers: [])) // Left from row 1 -> row 0
        XCTAssertEqual(session.selection, [session.rows[0].id])
        XCTAssertEqual(focusedIDs, [session.rows[1].id, session.rows[0].id])

        XCTAssertTrue(view.handleKey(keyCode: 53, modifiers: [])) // Esc clears selection
        XCTAssertTrue(session.selection.isEmpty)

        // Editable context menu exposes rename & remove
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        let menu = try XCTUnwrap(view.menu(for: event))
        let titles = menu.items.map(\.title)
        XCTAssertTrue(titles.contains(L("重新命名…")), "titles=\(titles)")
        XCTAssertTrue(titles.contains(L("从压缩包移除…")), "titles=\(titles)")

        // Delete opens confirmation prompt
        session.selection = [session.rows[1].id]
        XCTAssertTrue(view.handleKey(keyCode: 51, modifiers: []))
        guard case .delete = app.prompt else { return XCTFail("Expected delete confirmation prompt") }
        app.prompt = nil
    }

    func testRootDisablesGoUpAndFolderRowShowsFileCount() async throws {
        let session = try await opened(try await fixture("root-up"))
        XCTAssertFalse(session.canGoUp)
        XCTAssertTrue(session.rows[0].isDirectory)
        XCTAssertTrue(session.rows[0].size.contains(L("%lld 个文件", 3)) || session.rows[0].size.contains("·"), "got: \(session.rows[0].size)")
        XCTAssertTrue(session.rows[0].size.contains("3"), "Expected file count 3 in '\(session.rows[0].size)'")

        session.enter(session.rows[0].id)
        try await settle("entered top folder") { session.folder != nil }
        XCTAssertTrue(session.canGoUp)
        session.searchText = "guide"
        try await settle("searching") { session.isSearching }
        XCTAssertFalse(session.canGoUp)
    }

    func testBackgroundSessionRemainsInActiveTasksAcrossTabSwitchAndWelcome() async throws {
        let firstURL = try await fixture("bg-one")
        let secondURL = try await fixture("bg-two")
        app.open(firstURL)
        app.open(secondURL)
        let first = app.sessions[0]
        let second = app.sessions[1]
        try await settle("both ready") { first.isReady && second.isReady }

        let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 340), styleMask: .titled, backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        parent.orderFront(nil)
        defer { first.close(); second.close(); parent.close() }

        let overrides = ExtractionOverrides(conflictPolicy: .ask { await ConflictPrompt.decide($0, parent: parent) }, revealAfterExtraction: false)
        first.extract(to: .besideArchive, overrides: overrides)
        try await settle("first paused on conflict", timeout: 5) { parent.attachedSheet != nil }

        app.current = second
        XCTAssertTrue(app.activeSessionTasks.contains { $0 === first })
        XCTAssertTrue(app.hasActiveTasks)

        app.showWelcome()
        XCTAssertNil(app.current)
        XCTAssertTrue(app.activeSessionTasks.contains { $0 === first })
        XCTAssertTrue(app.hasActiveTasks)

        first.cancel()
        try await settle("cancelled background task", timeout: 5) { !first.busy && parent.attachedSheet == nil }
        XCTAssertFalse(app.hasActiveTasks)
    }

    func testQueueSummaryCountsAndLockedItemsFlag() async throws {
        let plain = try await fixture("q-plain")
        let locked = try await fixture("q-locked", password: "secret", format: .sevenZip)
        let queue = ExtractionQueue(urls: [plain, locked], in: app)
        XCTAssertFalse(queue.hasLockedItems)
        queue.start()
        try await settle("reached locked item") { queue.needsAttention == [1] && !queue.isRunning }
        XCTAssertEqual(queue.doneCount, 1)
        XCTAssertEqual(queue.skippedCount, 0)
        XCTAssertEqual(queue.failedCount, 0)
        XCTAssertEqual(queue.lockedCount, 1)
        XCTAssertTrue(queue.hasLockedItems)

        queue.skip(1)
        XCTAssertEqual(queue.skippedCount, 1)
        XCTAssertEqual(queue.failedCount, 0)
        XCTAssertEqual(queue.lockedCount, 0)
        XCTAssertFalse(queue.hasLockedItems)
    }

    func testSearchEnterClearsQueryAndShowsOnlyFolderChildren() async throws {
        let session = try await opened(try await fixture("Root"))
        session.searchText = "docs"
        try await settle { session.matches == 3 }
        let docs = try XCTUnwrap(session.rows.first { $0.name == "docs" })
        session.enter(docs.id)
        XCTAssertEqual(session.searchText, "")
        try await settle { !session.isSearching && self.names(session) == ["guide.pdf", "notes.txt"] }
        XCTAssertEqual(session.folder, docs.id)
        XCTAssertTrue(session.goBack())
        try await settle { self.names(session) == ["Root"] }
    }

    func testDeleteAndRenameRemapFolderAndSelectedNodesByPath() async throws {
        let first = root.appendingPathComponent("a")
        let second = root.appendingPathComponent("b")
        for dir in [first, second] {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("inside"), withIntermediateDirectories: true)
            try Data("payload".utf8).write(to: dir.appendingPathComponent("inside/text"))
            try Data("payload".utf8).write(to: dir.appendingPathComponent("single"))
        }
        let result = try await app.engine.create(.init(folder: root, name: "tree", format: .zip, inputs: [first, second]))
        let session = try await opened(result.archives[0])
        let a = try XCTUnwrap(session.rows.first { $0.name == "a" })
        let b = try XCTUnwrap(session.rows.first { $0.name == "b" })
        session.enter(b.id)
        try await settle { session.rows.first?.path == "b/inside" }
        session.selection = Set(session.rows.map(\.id))
        session.delete([a.id])
        guard case let .delete(_, _, confirm) = app.prompt else { return XCTFail("Missing delete prompt") }
        app.prompt = nil
        confirm()
        try await finished(session, "delete earlier folder")
        XCTAssertNotEqual(session.folder, b.id)
        XCTAssertEqual(session.folder.flatMap(session.path), "b")
        XCTAssertEqual(Set(session.selection.compactMap(session.path)), ["b/inside", "b/single"])
        app.toast = nil
        session.rename(try XCTUnwrap(session.folder), to: "moved")
        try await finished(session, "rename current folder")
        XCTAssertEqual(session.folder.flatMap(session.path), "moved")
        XCTAssertEqual(Set(session.selection.compactMap(session.path)), ["moved/inside", "moved/single"])
        app.toast = nil
        session.rename(try XCTUnwrap(session.rows.first { $0.name == "inside" }).id, to: "renamed")
        try await finished(session, "rename selected folder")
        XCTAssertEqual(Set(session.selection.compactMap(session.path)), ["moved/renamed", "moved/single"])
    }

    func testBackgroundBudgetFailureWaitsForSheetAndResumesOriginalExtraction() async throws {
        var config = EngineConfiguration.ephemeral
        config.budget = ResourceBudget(maxExpandedBytes: 1, maxEntries: 100, maxDepth: 100, maxRatio: 100, overrideAllowed: true)
        app = AppModel(engine: ArchiveEngine(configuration: config))
        let session = try await opened(try await fixture("budget"))
        let destination = root.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        app.prompt = .create(CreateModel(inputs: [], in: app))
        // Budget rejection may finish between two polls. Subscribe before starting.
        let started = XCTestExpectation(description: "Extraction started")
        withObservationTracking { _ = session.activity } onChange: { started.fulfill() }
        session.extract(to: .folder(destination), overrides: .init(revealAfterExtraction: false))
        let result = await XCTWaiter.fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(result, .completed)
        try await settle { !session.busy }
        guard case .create = app.prompt else { return XCTFail("Active sheet replaced") }
        app.prompt = nil
        try await settle(timeout: 2) { self.app.prompt != nil }
        guard case let .failure(failure, recover?) = app.prompt else { return XCTFail("Missing recovery") }
        XCTAssertEqual(failure.recovery, .overrideLimits)
        app.prompt = nil
        recover(.overrideLimits)
        try await finished(session, "override budget")
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("budget/README.md")), Data("readme".utf8))
    }

    func testConflictCancelNotifiesWithoutReplacingFile() async throws {
        let session = try await opened(try await fixture("cancel"))
        let existing = root.appendingPathComponent("cancel/README.md")
        try Data("external".utf8).write(to: existing)
        session.extract(to: .folder(root), overrides: .init(conflictPolicy: .ask { _ in .cancel }, revealAfterExtraction: false))
        try await finished(session, "cancel conflict")
        XCTAssertEqual(app.toast?.text, L("已取消解压"))
        XCTAssertEqual(try Data(contentsOf: existing), Data("external".utf8))
    }

    func testCreationNameAndFirstDropRespectManualFolder() {
        let input = root.appendingPathComponent("example.zip")
        let model = CreateModel(inputs: [], in: app)
        model.add([input])
        XCTAssertEqual(model.folder.path, root.path)
        XCTAssertFalse(model.folderEdited)
        for name in [" ", ".", " .. ", "a:b", "a/b", "a\n", "a\u{0}b"] {
            model.name = name
            XCTAssertFalse(model.canCreate)
        }
        let manual = CreateModel(inputs: [], in: app)
        manual.folder = root.appendingPathComponent("manual")
        manual.add([input])
        XCTAssertTrue(manual.folderEdited)
        XCTAssertEqual(manual.folder.lastPathComponent, "manual")
        for suffix in ["tar.gz", "tar.bz2", "tar.xz", "tar.zst", "TAR.GZ"] {
            XCTAssertEqual(RenameValidator.validate("new", originalName: "old.\(suffix)", isDirectory: false),
                           .valid(.init(resolvedName: "new.\(suffix)", preservedExtension: true)))
            XCTAssertEqual(RenameValidator.stemUTF16Length(of: "old.\(suffix)", isDirectory: false), 3)
        }
    }

    func testMissingFilesAndEditAndDamageDetailsAreWorded() {
        XCTAssertEqual(Failure.from(ArchiveError.io("file not found"))?.title, L("找不到该文件或它已被移动"))
        XCTAssertEqual(Failure.from(ArchiveError.corrupted("Unexpected end of archive"))?.details, [L("压缩包不完整。")])
        XCTAssertEqual(Failure.from(ArchiveError.missingVolume("next volume"))?.details, [L("请将所有分卷放在同一文件夹中。")])
        XCTAssertEqual(Failure.worded("corrupted data"), L("文件数据已损坏。"))
        for reason in ["this archive cannot be edited", "entry is gone", "verification failed", "the archive did not change as planned",
                       "added files were not encrypted", "file names are no longer hidden", "missing a", "unsupported item b"] {
            XCTAssertNotEqual(Failure.from(ArchiveError.editRejected(reason))?.details, [reason])
        }
    }

    private func runPython(_ script: String, arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", script] + arguments
        let err = Pipe()
        process.standardError = err
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let text = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            XCTFail("python3 failed: \(text)")
            throw TimedOut(step: "python3 fixture")
        }
    }

    func testOnlyExternalLinksShowRiskEvenWhenZipStoresTargetAsData() async throws {
        for external in [false, true] {
            let zip = root.appendingPathComponent("link-\(external).zip")
            try runPython("""
            import stat, sys, zipfile
            with zipfile.ZipFile(sys.argv[1], "w") as z:
                z.writestr("nested.zip", b"test")
                z.writestr(".DS_Store", b"junk")
                s = zipfile.ZipInfo("folder/link")
                s.create_system = 3
                s.external_attr = (stat.S_IFLNK | 0o777) << 16
                z.writestr(s, sys.argv[2])
            """, arguments: [zip.path, external ? "../../external" : "../nested.zip"])
            let session = try await opened(zip)
            let summary = try XCTUnwrap(session.safetySummary)
            XCTAssertEqual(summary.externalSymlinkCount, external ? 1 : 0)
            let tree = try XCTUnwrap(session.tree)
            let id = try XCTUnwrap(tree.nodes.firstIndex(where: \.isSymlink))
            XCTAssertEqual(tree.rows([id]).first?.isExternalSymlink, external)
            XCTAssertEqual(SafetySummaryPresentation(summary: summary, skipSystemJunk: true).hasBottomBadge, external)
        }
    }

    func testCancelledScratchReaderDoesNotCancelSharedOpen() async throws {
        let session = try await opened(try await fixture("shared"))
        let id = try XCTUnwrap(session.info?.entries.first { $0.name == "guide.pdf" }?.id)
        let reader = Task { try await session.scratchFile(for: id) }
        reader.cancel()
        let other = Task { try await session.scratchFile(for: id) }
        do {
            _ = try await reader.value
            XCTFail("Cancelled reader received URL")
        } catch is CancellationError {}
        let file = try await other.value
        XCTAssertEqual(try Data(contentsOf: file), Self.noise(count: 50_000))
        session.close()
    }

    func testPreviewPaneTargetAndSessionPreviewIgnoreFolderSymlinkAndUnsafeWithoutError() async throws {
        let zipURL = root.appendingPathComponent("preview-special.zip")
        try runPython("""
        import stat, sys, zipfile
        with zipfile.ZipFile(sys.argv[1], "w") as zf:
            d = zipfile.ZipInfo("docs/")
            d.create_system = 3
            d.external_attr = (stat.S_IFDIR | 0o755) << 16
            zf.writestr(d, b"")
            zf.writestr("docs/hello.txt", b"hello")
            s = zipfile.ZipInfo("docs/link")
            s.create_system = 3
            s.external_attr = (stat.S_IFLNK | 0o777) << 16
            zf.writestr(s, b"../outside")
            zf.writestr("../escape.txt", b"bad")
        """, arguments: [zipURL.path])

        let session = try await opened(zipURL)
        let tree = try XCTUnwrap(session.tree)
        let dirID = try XCTUnwrap(tree.nodes.firstIndex { $0.isDirectory && $0.name == "docs" })
        let fileID = try XCTUnwrap(tree.nodes.firstIndex { !$0.isDirectory && !$0.isSymlink && !$0.isUnsafe && $0.name == "hello.txt" })
        let symlinkID = try XCTUnwrap(tree.nodes.firstIndex { $0.isSymlink })
        let unsafeID = try XCTUnwrap(tree.nodes.firstIndex { $0.isUnsafe })

        XCTAssertEqual(PreviewPane.resolveTarget(id: nil, node: nil), .none)
        XCTAssertEqual(PreviewPane.resolveTarget(id: dirID, node: tree.node(dirID)), .directory(dirID, tree.nodes[dirID]))
        XCTAssertEqual(PreviewPane.resolveTarget(id: symlinkID, node: tree.node(symlinkID)), .symlink(symlinkID, tree.nodes[symlinkID]))
        XCTAssertEqual(PreviewPane.resolveTarget(id: unsafeID, node: tree.node(unsafeID)), .unsafe(unsafeID, tree.nodes[unsafeID]))
        XCTAssertEqual(PreviewPane.resolveTarget(id: fileID, node: tree.node(fileID)), .file(fileID, tree.nodes[fileID]))

        var called = false
        XCTAssertEqual(session.resolveOpenAction(for: [unsafeID]), .none)
        XCTAssertFalse(session.canRename(unsafeID))
        XCTAssertFalse(session.canDelete([unsafeID]))
        for specialID in [dirID, symlinkID, unsafeID] {
            await session.previewFile(for: specialID) { _ in called = true }
        }
        XCTAssertFalse(called)
        XCTAssertNil(app.prompt)
    }

    func testOpenPanelSmartFolderDefaultsAvoidDoubleNestingAndAllowOverride() async throws {
        AppPreferences.createContainingFolder = true

        // Single top-level folder archive (`Trip/readme.txt`)
        let tripZip = try await fixture("Trip")
        let tripSession = try await opened(tripZip)
        let (_, tripAccessory) = app.makeDestinationPanel(for: tripSession, selection: [])
        XCTAssertEqual(tripAccessory.createFolderCheckbox.state, .off)
        XCTAssertFalse(tripAccessory.folderNameField.isEnabled)
        guard case .extractLoose = tripAccessory.makeOverrides()?.folderPolicy else {
            return XCTFail("Single-folder archive must default to extractLoose")
        }
        let dest1 = root.appendingPathComponent("dest-trip", isDirectory: true)
        try FileManager.default.createDirectory(at: dest1, withIntermediateDirectories: true)
        tripSession.extract(scope: .all, to: .folder(dest1), overrides: tripAccessory.makeOverrides())
        try await finished(tripSession, "extract single top-level folder")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dest1.appendingPathComponent("Trip/README.md").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest1.appendingPathComponent("Trip/Trip").path))
        app.toast = nil

        // Single-file archive (`single.txt`)
        let singleInput = root.appendingPathComponent("single.txt")
        try Data("one".utf8).write(to: singleInput)
        let singleZip = try await app.engine.create(CreationRequest(folder: root, name: "single", format: .zip, inputs: [singleInput])).archives[0]
        let singleSession = try await opened(singleZip)
        let (_, singleAccessory) = app.makeDestinationPanel(for: singleSession, selection: [])
        XCTAssertEqual(singleAccessory.createFolderCheckbox.state, .off)
        guard case .extractLoose = singleAccessory.makeOverrides()?.folderPolicy else {
            return XCTFail("Single-file archive must default to extractLoose")
        }
        let dest2 = root.appendingPathComponent("dest-single", isDirectory: true)
        try FileManager.default.createDirectory(at: dest2, withIntermediateDirectories: true)
        singleSession.extract(scope: .all, to: .folder(dest2), overrides: singleAccessory.makeOverrides())
        try await finished(singleSession, "extract single file")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dest2.appendingPathComponent("single.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest2.appendingPathComponent("single/single.txt").path))

        // Multi top-level items archive
        let a = root.appendingPathComponent("a.txt")
        let b = root.appendingPathComponent("b.txt")
        try Data("a".utf8).write(to: a)
        try Data("b".utf8).write(to: b)
        let multiZip = try await app.engine.create(CreationRequest(folder: root, name: "multi", format: .zip, inputs: [a, b])).archives[0]
        let multiSession = try await opened(multiZip)
        let (_, multiAccessory) = app.makeDestinationPanel(for: multiSession, selection: [])
        XCTAssertEqual(multiAccessory.createFolderCheckbox.state, .on)
        XCTAssertEqual(multiAccessory.folderNameField.stringValue, "multi")
        multiAccessory.folderNameField.stringValue = "CustomFolder"
        guard case .alwaysCreate("CustomFolder") = multiAccessory.makeOverrides()?.folderPolicy else {
            return XCTFail("Manual folder override must apply")
        }
        multiAccessory.createFolderCheckbox.state = .off
        guard case .extractLoose = multiAccessory.makeOverrides()?.folderPolicy else {
            return XCTFail("Unchecking checkbox must switch to extractLoose")
        }
    }

    func testCloseCommandOnWelcomeReturnsToLastActiveTabWhenBackgroundTabsExist() async throws {
        let firstURL = try await fixture("bg-one")
        let secondURL = try await fixture("bg-two")
        let docWin = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: .titled, backing: .buffered, defer: false)
        docWin.isReleasedWhenClosed = false
        let previousDoc = MainAppWindow.document
        MainAppWindow.document = docWin
        defer {
            MainAppWindow.document = previousDoc
            docWin.close()
        }

        app.open(firstURL)
        app.open(secondURL)
        let first = app.sessions[0]
        app.current = first
        app.showWelcome()
        XCTAssertNil(app.current)

        var closed: [NSWindow] = []
        let outcome = app.handleCloseCommand(keyWindow: docWin) { closed.append($0) }
        XCTAssertEqual(outcome, .returnedToTab)
        XCTAssertTrue(app.current === first)
        XCTAssertEqual(app.sessions.count, 2)
        XCTAssertTrue(closed.isEmpty)
    }

    func testQueueCountsCancelledDistinguishesManualSkipAndShowsExceptionHeader() async throws {
        let plain = try await fixture("qx-plain")
        let locked = try await fixture("qx-locked", password: "secret", format: .sevenZip)
        let skipQueue = ExtractionQueue(urls: [plain, locked], in: app)
        skipQueue.start()
        try await settle("reached locked item") { skipQueue.needsAttention == [1] && !skipQueue.isRunning }
        skipQueue.skip(1)
        XCTAssertEqual(skipQueue.doneCount, 1)
        XCTAssertEqual(skipQueue.skippedCount, 1)
        XCTAssertEqual(skipQueue.failedCount, 0)
        XCTAssertEqual(skipQueue.cancelledCount, 0)
        XCTAssertTrue(skipQueue.hasExceptions)
        XCTAssertEqual(QueueView.headerTitle(for: skipQueue), L("解压完成（含例外）"))

        let locked2 = try await fixture("qx-locked-2", password: "secret", format: .sevenZip)
        let cancelQueue = ExtractionQueue(urls: [locked, locked2], in: app)
        cancelQueue.start()
        try await settle("reached locked head") { cancelQueue.needsAttention == [0, 1] && !cancelQueue.isRunning }
        cancelQueue.cancel()
        XCTAssertEqual(cancelQueue.cancelledCount, 2)
        XCTAssertEqual(cancelQueue.failedCount, 0)
        XCTAssertTrue(QueueView.countsSummary(for: cancelQueue).contains(L("已取消 %lld", 2)))
    }

    func testConflictSheetHasFullSizeTransparentTitlebar() {
        let item = ConflictDisplay(
            sourceName: "report.pdf",
            sourceSize: 1024,
            sourceModified: Date(),
            destination: root.appendingPathComponent("report.pdf"),
            destinationSize: 2048,
            destinationModified: Date(),
            isDirectory: false,
            sourceIsDirectory: false,
            sourceItemCount: nil,
            destinationItemCount: nil
        )
        let sheet = ConflictPrompt.makeSheet(for: item) { _ in }
        XCTAssertTrue(sheet.styleMask.contains(.fullSizeContentView))
        XCTAssertTrue(sheet.titlebarAppearsTransparent)
        XCTAssertEqual(sheet.titleVisibility, .hidden)
    }

    func testDefaultAppAssociationMatchesBundleIdentifierAcrossRenamedApps() throws {
        let fakeApp = root.appendingPathComponent("RenamedUnzip.app", isDirectory: true)
        let contents = fakeApp.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": "com.smkzw.MacUnzip", "CFBundleName": "RenamedUnzip"]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))

        XCTAssertTrue(DefaultAppAssociation.isCurrentApp(fakeApp, currentBundleID: "com.smkzw.MacUnzip"))
        XCTAssertFalse(DefaultAppAssociation.isCurrentApp(fakeApp, currentBundleID: "com.example.other"))

        let otherApp = root.appendingPathComponent("MacUnzip.app", isDirectory: true)
        let otherContents = otherApp.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: otherContents, withIntermediateDirectories: true)
        let otherData = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.example.imposter"], format: .xml, options: 0)
        try otherData.write(to: otherContents.appendingPathComponent("Info.plist"))
        XCTAssertFalse(DefaultAppAssociation.isCurrentApp(otherApp, currentBundleID: "com.smkzw.MacUnzip"))
    }

    func testDamagedItemsEnglishLocalizationHasNoPluralGrammarBug() throws {
        let enURL = try XCTUnwrap(Bundle.main.url(forResource: "en", withExtension: "lproj"))
        let enBundle = try XCTUnwrap(Bundle(url: enURL))
        let template = enBundle.localizedString(forKey: "%lld 个项目已损坏", value: nil, table: nil)
        let singular = String(format: template, 1)
        let plural = String(format: template, 3)
        XCTAssertFalse(singular.contains("Are Damaged"), "Bad singular grammar: \(singular)")
        XCTAssertEqual(singular, "Damaged Items: 1")
        XCTAssertEqual(plural, "Damaged Items: 3")
    }

    func testGenericDocumentIconDetectionForExtensionlessFiles() {
        XCTAssertTrue(Icons.usesGenericDocumentIcon(""))
        XCTAssertFalse(Icons.usesGenericDocumentIcon("folder"))
        XCTAssertFalse(Icons.usesGenericDocumentIcon("alias"))
        XCTAssertFalse(Icons.usesGenericDocumentIcon("unsafe"))
        XCTAssertFalse(Icons.usesGenericDocumentIcon("pdf"))
        XCTAssertFalse(Icons.usesGenericDocumentIcon("txt"))
    }

    func testArchiveWarningBannerWordedTextForTruncatedArchive() async throws {
        let truncatedURL = root.appendingPathComponent("cut.zip")
        try runPython("""
        import io, sys, zipfile
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as zf:
            zf.writestr("a.txt", b"abcdef")
            zf.writestr("b.txt", b"ghijkl")
        open(sys.argv[1], "wb").write(buf.getvalue()[:70])
        """, arguments: [truncatedURL.path])

        let session = try await opened(truncatedURL)
        let warning = try XCTUnwrap(session.info?.warning)
        XCTAssertEqual(warning, "Unexpected end of archive")
        XCTAssertEqual(ArchiveWarningBanner.message(for: warning), L("此压缩包不完整或已被截断，部分内容可能无法解压。"))
        XCTAssertEqual(
            ArchiveWarningBanner.message(for: "corrupted data"),
            MacUnzip.L("此压缩包可能不完整或存在异常：%@", MacUnzip.L("文件数据已损坏。"))
        )
    }
}
