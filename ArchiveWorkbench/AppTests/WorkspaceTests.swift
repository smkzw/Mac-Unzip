import ArchiveKit
import AppKit
import XCTest
@testable import MacUnzip

@MainActor
final class WorkspaceTests: XCTestCase {
    private var root: URL!
    private var app: AppModel!
    private var saved: [String:Any?] = [:]

    override func setUp() async throws {
        for key in ["alwaysShowTabBar", "sidebarWidth", "sidebarUserVisible", "customFavoriteFolderPaths", "recent.archives"] {
            saved.updateValue(UserDefaults.standard.object(forKey: key), forKey: key)
            UserDefaults.standard.removeObject(forKey: key)
        }
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let config = EngineConfiguration(cacheDirectory: root.appendingPathComponent("cache"),
                                         journalDirectory: root.appendingPathComponent("journal"))
        app = AppModel(engine: ArchiveEngine(configuration: config),
                       passwordBook: PasswordBookStore(backend: InMemoryPasswordStorageBackend()))
    }

    override func tearDown() async throws {
        _ = await app.cancelAndWaitForActiveTasks()
        for tab in app.tabs where !tab.isHome { app.close(id: tab.id) }
        app = nil
        for (key, value) in saved { UserDefaults.standard.set(value, forKey: key) }
        try FileManager.default.removeItem(at: root)
    }

    private func wait(_ condition: () -> Bool) async throws {
        let limit = ContinuousClock.now.advanced(by: .seconds(20))
        while !condition() {
            if ContinuousClock.now > limit { throw POSIXError(.ETIMEDOUT) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    private func folder(_ name: String) throws -> URL {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }
    private func make(_ name: String, _ format: CreationRequest.Format = .zip) async throws -> URL {
        let dir = try folder(name)
        try Data("data".utf8).write(to: dir.appendingPathComponent("a.txt"))
        return try await app.engine.create(.init(folder: root, name: name, format: format, inputs: [dir])).archives[0]
    }

    func testTabsFolderLinkageAliasesAndClosing() async throws {
        let first = try await make("one"), second = try await make("two")
        let home = app.selectedID
        app.openFolderInWorkspace(root)
        let browser = try XCTUnwrap(app.currentBrowser)
        XCTAssertEqual(browser.id, home)
        try await wait { browser.phase == .ready }
        app.openLocalRow(try XCTUnwrap(browser.rows.first { $0.url.path == first.path }))
        try await wait { self.app.current?.canOperate == true }
        let archive = try XCTUnwrap(app.current)
        XCTAssertFalse(browser.isWatching)
        app.openFolderInWorkspace(root)
        XCTAssertTrue(app.currentBrowser === browser)
        let alias = root.appendingPathComponent("alias.zip")
        try FileManager.default.linkItem(at: first, to: alias)
        await app.openArchives([alias]).value
        XCTAssertTrue(app.current === archive)
        await app.openArchives([second, first]).value
        XCTAssertEqual(app.tabs.count, 3)
        XCTAssertTrue(app.current === archive)
        app.newHomeTab()
        XCTAssertTrue(app.isWelcome)
        app.moveTab(fromOffsets: [3], toOffset: 0)
        app.stepTab(delta: -1)
        XCTAssertEqual(app.current?.url.path, second.path)
        app.selectTab(at: 1)
        app.closeTabsToRight(of: browser.id)
        XCTAssertEqual(app.tabs.count, 2)
        app.closeOthers(keeping: browser.id)
        app.close(id: browser.id)
        XCTAssertTrue(app.isWelcome)
        XCTAssertEqual(app.tabs.count, 1)
    }

    func testTabBarDropWhileBusyAndCancelWait() async throws {
        let first = try await make("busy"), other = try await make("other")
        app.open(first)
        let session = try XCTUnwrap(app.current)
        try await wait { session.canOperate }
        try session.rebuildProtection(.init(newPassword: SecurePassword("secret")), expectedArchiveVersion: session.archiveVersion)
        XCTAssertTrue(session.protectsClose)
        app.close(id: session.id)
        XCTAssertTrue(app.receive(DropInput(batchID: "drop", urls: [root, other], target: .tabBar)))
        XCTAssertEqual(app.current?.url, other)
        XCTAssertTrue(app.tabs.contains { $0.browser != nil })
        XCTAssertTrue(app.hasActiveTasks)
        let stopped = await app.cancelAndWaitForActiveTasks()
        XCTAssertTrue(stopped)
        XCTAssertEqual(app.sessions.count, 2)
        let plain = try await app.engine.open(first)
        XCTAssertFalse(plain.info.needsPassword)
    }

    func testSidebarThresholdsFavoritesLazyTreeAndCollapse() async throws {
        let store = app.sidebar
        XCTAssertTrue(AppPreferences.alwaysShowTabBar)
        XCTAssertEqual(store.width, 224)
        store.width = 99
        XCTAssertEqual(AppPreferences.sidebarWidth, 180)
        store.width = 500
        XCTAssertEqual(store.width, 320)
        store.updateWindowWidth(1000)
        XCTAssertTrue(store.isVisible)
        store.updateWindowWidth(960)
        XCTAssertTrue(store.isVisible)
        store.updateWindowWidth(959)
        XCTAssertFalse(store.isVisible)
        XCTAssertTrue(AppPreferences.sidebarUserVisible)
        store.userVisible = false
        store.updateWindowWidth(1200)
        XCTAssertFalse(store.isVisible)
        let child = try folder("visible")
        _ = try folder(".hidden")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("loop"), withDestinationURL: root)
        store.addFavorite(root)
        XCTAssertEqual(AppPreferences.customFavoriteFolderPaths, [root.path])
        XCTAssertTrue(store.children.isEmpty)
        await store.revealInTree(child)
        XCTAssertEqual(store.children[root], [child])
        XCTAssertEqual(store.revealed, child)
        store.collapse(root)
        XCTAssertTrue(store.children.isEmpty)
        store.removeFavorite(root)
        XCTAssertTrue(AppPreferences.customFavoriteFolderPaths.isEmpty)
    }

    func testHistoryMetadataDoesNotRequireExistingFiles() {
        let path = root.appendingPathComponent("not-mounted/absent.zip", isDirectory: false)
        RecentArchives.note(path)
        XCTAssertEqual(RecentArchives.list().first?.lastPathComponent, "absent.zip")
        app.sidebar.addFavorite(path.deletingLastPathComponent())
        XCTAssertEqual(app.sidebar.favorites.last?.title, "not-mounted")
        XCTAssertTrue(app.sidebar.children.isEmpty)
    }

    func testLocalRowsVolumesSearchHistoryAndRefresh() async throws {
        let fake = try folder("fake.zip")
        for name in ["split.7z.001","split.7z.002","normal.zip","sample.rar",".hidden"] {
            try Data().write(to: root.appendingPathComponent(name))
        }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("trap.zip"), withDestinationURL: fake)
        app.openFolderInWorkspace(root)
        let browser = try XCTUnwrap(app.currentBrowser)
        try await wait { browser.phase == .ready }
        XCTAssertEqual(browser.rows.count, 4)
        XCTAssertTrue(browser.rows[0].isDirectory)
        XCTAssertNil(browser.rows[0].archiveBadgeText)
        XCTAssertEqual(Set(browser.rows.compactMap(\.archiveBadgeText)), ["ZIP","7Z","RAR"])
        browser.filter = .archivesOnly
        browser.searchText = "split"
        browser.searchText = "normal"
        try await wait { browser.rows.count == 1 && browser.rows.first?.name == "normal.zip" }
        browser.searchText = "missing"
        try await wait { browser.isFilteredEmpty }
        browser.filter = .all
        browser.searchText = ""
        browser.showHiddenFiles = true
        try await wait { browser.rows.count == 5 }
        browser.navigate(to: fake)
        try await wait { browser.isEmptyDirectory }
        try Data().write(to: fake.appendingPathComponent("changed"))
        try await wait { browser.rows.count == 1 }
        browser.goBack()
        XCTAssertTrue(browser.canGoForward)
        browser.goForward()
        browser.goUp()
        XCTAssertEqual(browser.directory.path, root.path)
        browser.volumeRemoved(root)
        XCTAssertEqual(browser.phase, .offline)
        XCTAssertFalse(browser.isWatching)
    }

    private func descriptorCount(_ folder: URL) -> Int {
        var target = stat()
        guard stat(folder.path, &target) == 0 else { return -1 }
        return (0..<getdtablesize()).count { fd in
            var st = stat()
            return fstat(fd, &st) == 0 && st.st_dev == target.st_dev && st.st_ino == target.st_ino
        }
    }

    func testFiveThousandItemsAndWatchDescriptorReleased() async throws {
        let dir = try folder("large")
        try await Task.detached {
            for i in 0..<5000 { try Data().write(to: dir.appendingPathComponent("item\(i)")) }
        }.value
        let before = descriptorCount(dir)
        app.openFolderInWorkspace(dir)
        let browser = try XCTUnwrap(app.currentBrowser)
        XCTAssertEqual(browser.phase, .loading)
        try await wait { browser.phase == .ready }
        XCTAssertEqual(browser.rows.count, 5000)
        XCTAssertEqual(descriptorCount(dir), before + 1)
        for _ in 0..<4 {
            app.newHomeTab()
            try await wait { self.descriptorCount(dir) == before }
            app.close(id: app.selectedID)
        }
        app.close(id: browser.id)
        try await wait { self.descriptorCount(dir) == before }
    }

    func testDocumentRebuildRestoresSelectionAndPreservesBook() async throws {
        let url = try await make("docs", .sevenZip)
        app.open(url)
        let session = try XCTUnwrap(app.current)
        try await wait { session.canOperate }
        session.enter(try XCTUnwrap(session.rows.first?.id))
        try await wait { session.rows.first?.name == "a.txt" }
        session.select(try XCTUnwrap(session.rows.first?.id))
        try session.rebuildProtection(.init(newPassword: SecurePassword("one")), expectedArchiveVersion: session.archiveVersion)
        try await wait { !session.busy }
        XCTAssertTrue(app.current === session)
        XCTAssertTrue(session.info?.hasEncryptedHeaders == true)
        XCTAssertFalse(session.info?.fromCache == true)
        XCTAssertEqual(session.selection.count, 1)
        XCTAssertNotNil(session.folder)
        XCTAssertTrue(app.passwordBook.entries().isEmpty)
        let original = try app.passwordBook.save(password: "one", label: "old")
        try session.rebuildProtection(.init(newPassword: SecurePassword("two")), expectedArchiveVersion: session.archiveVersion, saveToPasswordBook: true, label: "new")
        try await wait { !session.busy }
        XCTAssertEqual(app.passwordBook.entries().count, 2)
        try session.rebuildProtection(.init(newPassword: nil), expectedArchiveVersion: session.archiveVersion)
        try await wait { !session.busy }
        XCTAssertEqual(session.info?.needsPassword, false)
        XCTAssertNil(session.password)
        XCTAssertEqual(app.passwordBook.entries().count, 2)
        XCTAssertEqual(try app.passwordBook.password(for: original.id), "one")
        XCTAssertEqual(session.selection.count, 1)
    }

    private func protectedArchive(_ name: String, legacy: Bool = false, hidden: Bool = false) throws -> URL {
        let dir = try folder(name)
        try Data("中文内容".utf8).write(to: dir.appendingPathComponent("中文.txt"))
        try Data().write(to: dir.appendingPathComponent("zero"))
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("empty"), withIntermediateDirectories: false)
        let url = root.appendingPathComponent(name + (hidden ? ".7z" : ".zip"))
        try add(to: url, member: name, flags: [hidden ? "-mhe=on" : (legacy ? "-mem=ZipCrypto" : "-mem=AES256")])
        return url
    }

    private func add(to url: URL, member: String, flags: [String]) throws {
        let tool = Process()
        tool.executableURL = try XCTUnwrap(Bundle.main.url(forResource: "7zz", withExtension: nil, subdirectory: "Binaries"))
        tool.currentDirectoryURL = root
        tool.arguments = ["a"] + (flags.isEmpty ? [] : ["-p"] + flags) + ["--", url.path, member]
        let input = Pipe()
        tool.standardInput = input
        tool.standardOutput = FileHandle.nullDevice
        tool.standardError = FileHandle.nullDevice
        try tool.run()
        if !flags.isEmpty { try input.fileHandleForWriting.write(contentsOf: Data("original\noriginal\n".utf8)) }
        try input.fileHandleForWriting.close()
        tool.waitUntilExit()
        XCTAssertEqual(tool.terminationStatus, 0)
    }

    private func checkHiddenSeven(member: String, plainText: Bool = false) async throws {
        let items = try folder("items")
        let content = Data("12345678".utf8)
        try content.write(to: items.appendingPathComponent("中文.txt"))
        try Data().write(to: items.appendingPathComponent("zero"))
        try FileManager.default.createDirectory(at: items.appendingPathComponent("empty"), withIntermediateDirectories: false)
        let url = root.appendingPathComponent("hidden.7z")
        if plainText { try add(to: url, member: "items/中文.txt", flags: []) }
        try add(to: url, member: "items/" + member, flags: ["-mhe=on"])
        XCTAssertTrue(app.passwordBook.usesMemoryBackend)
        for automatic in [false, true] {
            if automatic { _ = try app.passwordBook.save(password: "original", label: "test") }
            app.open(url)
            let session = try XCTUnwrap(app.current)
            try await wait { !session.busy }
            if !automatic {
                XCTAssertNotNil(session.lock)
                session.unlock(with: "wrong")
                try await wait { !session.busy }
                XCTAssertEqual(session.lock?.attempts, 1)
                XCTAssertFalse(session.isPasswordVerifiedForProtection)
                session.unlock(with: "original")
                try await wait { !session.busy }
            }
            XCTAssertTrue(session.canOperate && session.isPasswordVerifiedForProtection)
            XCTAssertEqual(session.autoUnlockedLabel, automatic ? "test" : nil)
            let archive = try XCTUnwrap(session.archive)
            XCTAssertTrue(archive.info.hasEncryptedHeaders)
            XCTAssertEqual(archive.info.entries.contains { $0.isEncrypted && $0.size > 0 }, member == "中文.txt")
            let output = try folder(automatic ? "automatic" : "manual")
            session.extract(to: .folder(output))
            try await wait { !session.busy }
            XCTAssertNotNil(session.lastExtractionReport)
            XCTAssertTrue(FileManager.default.fileExists(atPath: output.appendingPathComponent("items/" + member).path))
            if plainText || member == "中文.txt" {
                XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("items/中文.txt")), content)
            }
            app.close(session)
        }
    }

    func testHeaderOnlySevenWithPlainText() async throws {
        try await checkHiddenSeven(member: "zero", plainText: true)
    }

    func testHeaderOnlySevenWithEmptyFile() async throws {
        try await checkHiddenSeven(member: "zero")
    }

    func testHeaderOnlySevenWithEmptyFolder() async throws {
        try await checkHiddenSeven(member: "empty")
    }

    func testHiddenSevenWithEncryptedText() async throws {
        try await checkHiddenSeven(member: "中文.txt")
    }

    func testWrongPasswordDoesNotVerifyOrUpdateBookForLegacyAndAES() async throws {
        for legacy in [true, false] {
            let url = try protectedArchive(legacy ? "classic" : "aes", legacy: legacy)
            app.open(url)
            let session = try XCTUnwrap(app.current)
            try await wait { session.canOperate }
            XCTAssertTrue(session.info?.entries.contains { $0.size == 0 && $0.isEncrypted } == true)
            let revision = app.passwordBook.revision
            do {
                try await session.verifyAndAdoptPassword(SecurePassword("wrong"))
                XCTFail("Wrong password passed validation")
            } catch ArchiveError.wrongPassword {}
            XCTAssertFalse(session.isPasswordVerifiedForProtection)
            XCTAssertNil(session.password)
            XCTAssertFalse(session.busy)
            XCTAssertEqual(app.passwordBook.revision, revision)
            try await session.verifyAndAdoptPassword(SecurePassword("original"))
            XCTAssertTrue(session.isPasswordVerifiedForProtection)
            XCTAssertEqual(app.passwordBook.revision, revision)
            XCTAssertTrue(app.passwordBook.entries().isEmpty)
        }
    }

    func testVerificationCancelCallerAndQuitDrainWithoutAdoptionOrWrite() async throws {
        let url = try protectedArchive("cancel")
        let original = try Data(contentsOf: url)
        app.open(url)
        let session = try XCTUnwrap(app.current)
        try await wait { session.canOperate }
        let version = session.archiveVersion
        for action in ["sheet", "caller", "quit"] {
            var reached = false
            session.beforePasswordAdoption = {
                reached = true
                try? await Task.sleep(for: .seconds(10))
            }
            let attempt = Task {
                let proof = try await session.verifyAndAdoptPassword(SecurePassword("original"))
                try session.rebuildProtection(.init(newPassword: nil), expectedArchiveVersion: version, verification: proof)
            }
            try await wait { reached }
            XCTAssertTrue(session.isVerifyingPassword && session.protectsClose && app.hasActiveTasks)
            XCTAssertTrue(app.activeSessionTasks.contains { $0 === session })
            app.close(session)
            XCTAssertTrue(app.current === session)
            switch action {
            case "sheet": session.cancelPasswordVerification()
            case "caller": attempt.cancel()
            default:
                let drained = await app.cancelAndWaitForActiveTasks(timeout: .seconds(1))
                XCTAssertTrue(drained)
            }
            do { try await attempt.value; XCTFail("Cancelled verification returned a credential") }
            catch is CancellationError {}
            XCTAssertFalse(session.isPasswordVerifiedForProtection || app.hasActiveTasks)
            XCTAssertNil(session.password)
            XCTAssertEqual(try Data(contentsOf: url), original)
            XCTAssertEqual(session.archiveVersion, version)
        }
    }

    func testQuitDuringLockedSevenAdoptionKeepsLockAndSource() async throws {
        let url = try protectedArchive("locked", hidden: true)
        app.open(url)
        let session = try XCTUnwrap(app.current)
        try await wait { session.lock != nil && !session.busy }
        let key = SecurePassword("original")
        let probe = try await app.probeProtection(url, password: key)
        var reached = false
        session.beforeAdoption = { _ in
            reached = true
            try? await Task.sleep(for: .seconds(10))
        }
        let attempt = Task {
            try await self.app.rebuildLocalProtection(probe, currentPassword: key, request: .init(newPassword: nil))
        }
        try await wait { reached }
        let drained = await app.cancelAndWaitForActiveTasks(timeout: .seconds(1))
        XCTAssertTrue(drained)
        do { try await attempt.value; XCTFail("Late unlock resumed a rebuild") }
        catch is CancellationError {}
        XCTAssertNotNil(session.lock)
        XCTAssertNil(session.archive)
        XCTAssertNil(session.password)
        XCTAssertFalse(session.isPasswordVerifiedForProtection)
        XCTAssertEqual(try FileVersion(url), probe.fileVersion)
    }

    func testBookVerificationCanBeCancelledBeforeAdoption() async throws {
        let url = try protectedArchive("book")
        app.open(url)
        let session = try XCTUnwrap(app.current)
        try await wait { session.canOperate }
        _ = try app.passwordBook.save(password: "original", label: "existing")
        var reached = false
        session.beforePasswordAdoption = {
            reached = true
            try? await Task.sleep(for: .seconds(10))
        }
        let attempt = Task { await session.tryUnlockCurrentWithBook() }
        try await wait { reached }
        session.cancelPasswordVerification()
        let accepted = await attempt.value
        XCTAssertFalse(accepted)
        XCTAssertNil(session.password)
        XCTAssertFalse(session.isPasswordVerifiedForProtection)
        session.beforePasswordAdoption = nil
        let retried = await session.tryUnlockCurrentWithBook()
        XCTAssertTrue(retried && session.isPasswordVerifiedForProtection)
    }

    func testVerificationReceiptCannotSurviveCancellationOrVersionChange() async throws {
        let url = try protectedArchive("receipt")
        app.open(url)
        let session = try XCTUnwrap(app.current)
        try await wait { session.canOperate }
        let proof = try await session.verifyAndAdoptPassword(SecurePassword("original"))
        let request = ProtectionRequest(newPassword: nil)
        session.cancelPasswordVerification()
        XCTAssertThrowsError(try session.rebuildProtection(request, expectedArchiveVersion: proof.archiveVersion,
                                                           verification: proof)) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertThrowsError(try session.rebuildProtection(request, expectedArchiveVersion: proof.archiveVersion + 1)) {
            XCTAssertEqual($0 as? ArchiveError, .sourceChanged)
        }
        XCTAssertFalse(session.busy)
    }

    func testProbeRejectsReplacedZIPForBothDestinations() async throws {
        let a = try await make("a"), b = try await make("b")
        let probe = try await app.probeProtection(a)
        XCTAssertEqual(probe.firstVolumeURL, a.standardizedFileURL)
        XCTAssertEqual(probe.fileVersion, try FileVersion(a))
        let replacement = try Data(contentsOf: b)
        XCTAssertEqual(rename(b.path, a.path), 0)
        let version = try FileVersion(a)
        XCTAssertNotEqual(version, probe.fileVersion)
        for destination: ProtectionRequest.Destination in [
            .replaceOriginal, .saveAs(destinationFolder: root, outputName: "export", targetFormat: .zip)
        ] {
            do {
                try await app.rebuildLocalProtection(probe, request: .init(newPassword: SecurePassword("new"), destination: destination))
                XCTFail("Replacement accepted")
            } catch ArchiveError.sourceChanged {}
            XCTAssertEqual(try Data(contentsOf: a), replacement)
            XCTAssertEqual(try FileVersion(a), version)
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("export.zip").path))
            XCTAssertFalse(app.hasActiveTasks)
        }
    }

    func testSwapDuringVerificationRejectsAdoptionAndLocalExport() async throws {
        let a = try protectedArchive("before"), b = try await make("after")
        let replacement = try Data(contentsOf: b)
        app.open(a)
        let session = try XCTUnwrap(app.current)
        try await wait { session.canOperate }
        let probe = try await app.probeProtection(a)
        session.beforePasswordAdoption = { XCTAssertEqual(rename(b.path, a.path), 0) }
        do {
            try await app.rebuildLocalProtection(probe, currentPassword: SecurePassword("original"),
                request: .init(newPassword: SecurePassword("new"),
                               destination: .saveAs(destinationFolder: root, outputName: "export", targetFormat: .zip)))
            XCTFail("Source changed during verification")
        } catch ArchiveError.sourceChanged {}
        XCTAssertNil(session.password)
        XCTAssertFalse(session.isPasswordVerifiedForProtection)
        XCTAssertEqual(try Data(contentsOf: a), replacement)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("export.zip").path))
    }

    func testLocalProtectionReusesLockedSevenAndUnverifiedZIP() async throws {
        for hidden in [true, false] {
            let url = try protectedArchive(hidden ? "hidden" : "visible", hidden: hidden)
            app.open(url)
            let session = try XCTUnwrap(app.current)
            try await wait { !session.busy }
            XCTAssertEqual(session.lock != nil, hidden)
            XCTAssertFalse(session.isPasswordVerifiedForProtection)
            app.newHomeTab()
            let key = SecurePassword("original")
            let probe = try await app.probeProtection(url, password: key)
            let count = app.tabs.count
            let replacement = SecurePassword("new")
            try await app.rebuildLocalProtection(probe, currentPassword: key, request: .init(newPassword: replacement))
            XCTAssertTrue(app.current === session && session.busy)
            try await wait { !session.busy }
            XCTAssertNil(session.lock)
            XCTAssertTrue(session.canOperate && session.isPasswordVerifiedForProtection)
            XCTAssertNotEqual(try FileVersion(url), probe.fileVersion)
            XCTAssertEqual(count, app.tabs.count)
            let updated = try await app.engine.open(url, password: replacement)
            try await updated.validatePassword()
        }
    }

    func testCancelLocalProtectionWhileTabIsLoading() async throws {
        let url = try await make("loading")
        let probe = try await app.probeProtection(url)
        app.open(url)
        let session = try XCTUnwrap(app.current)
        var paused = false
        session.beforeAdoption = { _ in
            paused = true
            try? await Task.sleep(for: .seconds(10))
        }
        try await wait { paused }
        let request = ProtectionRequest(newPassword: SecurePassword("new"))
        let attempt = Task { try await self.app.rebuildLocalProtection(probe, request: request) }
        try await Task.sleep(for: .milliseconds(40))
        let started = ContinuousClock.now
        attempt.cancel()
        do { try await attempt.value; XCTFail("cancelled wait started a rebuild") }
        catch is CancellationError {}
        XCTAssertLessThan(started.duration(to: .now), .seconds(1))
        session.cancel()
        XCTAssertEqual(try FileVersion(url), probe.fileVersion)
    }

    func testLocalProbeAndEncryptedCopyOpenNewTab() async throws {
        let url = try await make("source", .tar)
        let probe = try await app.probeProtection(url)
        XCTAssertEqual(probe.capability, .saveAsCopyOnly(reason: .format))
        let entry = try app.passwordBook.save(password: "key", label: "existing")
        try await app.rebuildLocalProtection(probe, request: .init(newPassword: SecurePassword("key"),
            destination: .saveAs(destinationFolder: root, outputName: "copy", targetFormat: .zip)),
            saveToPasswordBook: true, label: "do not replace")
        try await wait { self.app.sessions.count == 2 && self.app.current?.canOperate == true }
        XCTAssertEqual(app.current?.info?.needsPassword, true)
        XCTAssertEqual(app.sessions.first?.url, url)
        XCTAssertEqual(app.passwordBook.entries(), [entry])
    }
}
