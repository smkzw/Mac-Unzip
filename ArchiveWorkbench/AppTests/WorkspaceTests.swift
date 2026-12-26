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
        session.rebuildProtection(.init(newPassword: SecurePassword("secret")))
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
        session.rebuildProtection(.init(newPassword: SecurePassword("one")))
        try await wait { !session.busy }
        XCTAssertTrue(app.current === session)
        XCTAssertTrue(session.info?.hasEncryptedHeaders == true)
        XCTAssertFalse(session.info?.fromCache == true)
        XCTAssertEqual(session.selection.count, 1)
        XCTAssertNotNil(session.folder)
        XCTAssertTrue(app.passwordBook.entries().isEmpty)
        let original = try app.passwordBook.save(password: "one", label: "old")
        session.rebuildProtection(.init(newPassword: SecurePassword("two")), saveToPasswordBook: true, label: "new")
        try await wait { !session.busy }
        XCTAssertEqual(app.passwordBook.entries().count, 2)
        session.rebuildProtection(.init(newPassword: nil))
        try await wait { !session.busy }
        XCTAssertEqual(session.info?.needsPassword, false)
        XCTAssertNil(session.password)
        XCTAssertEqual(app.passwordBook.entries().count, 2)
        XCTAssertEqual(try app.passwordBook.password(for: original.id), "one")
        XCTAssertEqual(session.selection.count, 1)
    }

    func testLocalProbeAndEncryptedCopyOpenNewTab() async throws {
        let url = try await make("source", .tar)
        let capability = try await app.probeProtection(url)
        XCTAssertEqual(capability, .saveAsCopyOnly(reason: .format))
        let entry = try app.passwordBook.save(password: "key", label: "existing")
        await app.rebuildLocalProtection(url, request: .init(newPassword: SecurePassword("key"),
            destination: .saveAs(destinationFolder: root, outputName: "copy", targetFormat: .zip)),
            saveToPasswordBook: true, label: "do not replace")
        try await wait { self.app.sessions.count == 2 && self.app.current?.canOperate == true }
        XCTAssertEqual(app.current?.info?.needsPassword, true)
        XCTAssertEqual(app.sessions.first?.url, url)
        XCTAssertEqual(app.passwordBook.entries(), [entry])
    }
}
