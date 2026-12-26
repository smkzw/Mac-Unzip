import AppKit
import ArchiveKit
import CryptoKit
import SwiftUI
import XCTest
@testable import MacUnzip

@MainActor
final class V34WorkspaceUITests: XCTestCase {
    private var root: URL!
    private var savedDefaults: [String: Any?] = [:]
    private var savedAppearance: NSAppearance?

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MacUnzipV34UI-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for key in [
            "alwaysShowTabBar", "sidebarUserVisible", "sidebarWidth", "customFavoriteFolderPaths",
            AppPreferences.Key.showPreview, AppPreferences.Key.viewMode, AppPreferences.Key.extractionDestination,
            AppPreferences.Key.kindColumnVisibility, "recent.archives",
        ] {
            savedDefaults.updateValue(UserDefaults.standard.object(forKey: key), forKey: key)
            UserDefaults.standard.removeObject(forKey: key)
        }
        AppPreferences.showPreview = false
        AppPreferences.viewMode = .list
        savedAppearance = NSApp.appearance
        AppModel.shared.sidebar.reset()
        AppModel.shared.alwaysShowTabBar = true
    }

    override func tearDown() async throws {
        let model = AppModel.shared
        _ = await model.cancelAndWaitForActiveTasks()
        model.prompt = nil
        model.dropOverlay.reset()
        for tab in model.tabs where !tab.isHome {
            model.close(id: tab.id)
        }
        model.toast = nil
        model.sidebar.reset()
        model.alwaysShowTabBar = true
        model.showWelcome()
        NSApp.appearance = savedAppearance
        for window in NSApp.windows { window.appearance = nil }
        for (key, value) in savedDefaults {
            if let value { UserDefaults.standard.set(value, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        try? FileManager.default.removeItem(at: root)
    }

    private func settle(_ timeout: TimeInterval = 15, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
        while !condition() {
            if ContinuousClock.now > deadline {
                XCTFail("Timed out waiting for UI condition")
                return
            }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private func pumpLayout(_ window: NSWindow, duration: TimeInterval = 0.25) {
        let end = Date().addingTimeInterval(duration)
        repeat {
            window.toolbar?.validateVisibleItems()
            window.contentView?.layoutSubtreeIfNeeded()
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        } while Date() < end
    }

    private func mainWindow() throws -> NSWindow {
        let window = try XCTUnwrap(NSApp.windows.first { $0.identifier?.rawValue != "macOS-settings" && $0.contentView != nil })
        window.orderFront(nil)
        return window
    }

    private func findAnchor(identifier: String, in view: NSView?) -> ToolbarFrameAnchor.AnchorView? {
        guard let view else { return nil }
        if let anchor = view as? ToolbarFrameAnchor.AnchorView,
           anchor.anchorID == identifier,
           anchor.bounds.width > 0, anchor.bounds.height > 0 {
            return anchor
        }
        for child in view.subviews {
            if let found = findAnchor(identifier: identifier, in: child) { return found }
        }
        return nil
    }

    private func findView(identifier: String, in view: NSView?) -> NSView? {
        if let anchor = findAnchor(identifier: identifier, in: view) { return anchor }
        guard let view else { return nil }
        if view.accessibilityIdentifier() == identifier, view.bounds.width > 0, view.bounds.height > 0 {
            return view
        }
        for child in view.subviews {
            if let found = findView(identifier: identifier, in: child) { return found }
        }
        return nil
    }

    private func screenFrame(of view: NSView, in window: NSWindow) -> CGRect {
        window.convertToScreen(view.convert(view.bounds, to: nil))
    }

    private func makeFixtureArchive(name: String = "Sample", format: CreationRequest.Format = .zip, password: String? = nil) async throws -> URL {
        let dir = root.appendingPathComponent("src-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("hello v3.4".utf8).write(to: dir.appendingPathComponent("protocol.txt"))
        var request = CreationRequest(folder: root, name: name, format: format, inputs: [dir])
        if let password {
            request.password = SecurePassword(password)
            request.encryptFileNames = format == .sevenZip
        }
        return try await AppModel.shared.engine.create(request).archives[0]
    }

    // MARK: 1. Sidebar Toggle, Narrow Auto-Collapse & Traffic-Light Alignment

    private func keyEvent(_ key: String, code: UInt16, flags: NSEvent.ModifierFlags, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
    }

    func testSidebarOptionCommandSAfterMenuRefreshTogglesOncePerPress() async throws {
        let window = try XCTUnwrap(MainAppWindow.document)
        let sidebar = AppModel.shared.sidebar
        window.setContentSize(NSSize(width: 1120, height: 720))
        MainAppWindow.show()
        try await Task.sleep(for: .milliseconds(350))
        let menu = try XCTUnwrap(NSApp.mainMenu)
        XCTAssertTrue(sidebar.isVisible && sidebar.userVisible)
        for expected in [false, true] {
            menu.update()
            for item in menu.items { item.submenu?.update() }
            for type: NSEvent.EventType in [.keyDown, .keyUp] {
                let event = try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [.command, .option],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: "ß", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1))
                NSApp.postEvent(event, atStart: false)
            }
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(sidebar.userVisible, expected)
            XCTAssertEqual(sidebar.isVisible, expected)
            XCTAssertEqual(AppPreferences.sidebarUserVisible, expected)
        }
    }

    func testSidebarResponderDoesNotToggleBehindSheet() async throws {
        let window = try XCTUnwrap(MainAppWindow.document)
        let delegate = try XCTUnwrap(MacUnzipAppDelegate.shared)
        let sidebar = AppModel.shared.sidebar
        window.setContentSize(NSSize(width: 1120, height: 720))
        MainAppWindow.show()
        try await Task.sleep(for: .milliseconds(300))
        let action = #selector(MacUnzipAppDelegate.toggleSidebar(_:))
        XCTAssertTrue(NSApp.sendAction(action, to: delegate, from: nil))
        XCTAssertFalse(sidebar.userVisible)
        let sheet = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 120),
                            styleMask: [.titled], backing: .buffered, defer: false)
        window.beginSheet(sheet, completionHandler: nil)
        defer { window.endSheet(sheet) }
        XCTAssertTrue(window.attachedSheet === sheet)
        XCTAssertTrue(NSApp.sendAction(action, to: delegate, from: nil))
        XCTAssertFalse(sidebar.userVisible)
    }

    func testSidebarShortcutAndMenuShareOneWindowCommand() async throws {
        let model = AppModel.shared
        let window = try XCTUnwrap(MainAppWindow.document)
        window.setContentSize(NSSize(width: 1120, height: 720))
        MainAppWindow.show()
        try await Task.sleep(for: .milliseconds(350))
        let flags: NSEvent.ModifierFlags = [.command, .option]
        func commands(_ menu: NSMenu) -> [NSMenuItem] {
            menu.items.flatMap { item -> [NSMenuItem] in
                if let submenu = item.submenu { return commands(submenu) }
                return item.keyEquivalent.lowercased() == "s" && item.keyEquivalentModifierMask == flags ? [item] : []
            }
        }
        for _ in 0..<2 {
            XCTAssertTrue(model.sidebar.userVisible)
            NSApp.postEvent(try keyEvent("s", code: 1, flags: flags, in: window), atStart: true)
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertFalse(model.sidebar.userVisible)
            XCTAssertFalse(model.sidebar.isVisible)
            let items = commands(try XCTUnwrap(NSApp.mainMenu))
            XCTAssertEqual(items.count, 1, items.map(\.title).description)
            let item = try XCTUnwrap(items.first)
            let menu = try XCTUnwrap(item.menu)
            menu.performActionForItem(at: menu.index(of: item))
            pumpLayout(window)
            XCTAssertTrue(model.sidebar.userVisible)
            XCTAssertTrue(model.sidebar.isVisible)
        }
    }

    func testBothTabShortcutsLeaveSearchFieldEditorAlone() async throws {
        let model = AppModel.shared
        let window = try XCTUnwrap(MainAppWindow.document)
        let original = model.selectedID
        model.openFolderInWorkspace(root, forceNewTab: true)
        let second = model.selectedID
        defer { model.close(id: second) }
        MainAppWindow.show()
        try await Task.sleep(for: .milliseconds(350))
        let flags: NSEvent.ModifierFlags = [.command, .shift]
        NotificationCenter.default.post(name: .macUnzipFocusSearch, object: nil)
        try await Task.sleep(for: .milliseconds(350))
        func field(in view: NSView?) -> NSTextField? {
            guard let view else { return nil }
            if let text = view as? NSTextField, text.isEditable { return text }
            return view.subviews.lazy.compactMap { field(in: $0) }.first
        }
        let search = try XCTUnwrap(field(in: window.contentView?.superview) ??
            window.toolbar?.items.lazy.compactMap { field(in: $0.view) }.first)
        XCTAssertTrue(window.makeFirstResponder(search))
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertTrue(editor.isFieldEditor)
        XCTAssertTrue(window.firstResponder === editor)
        let left = try keyEvent("[", code: 33, flags: flags, in: window)
        let right = try keyEvent("]", code: 30, flags: flags, in: window)
        for (delta, event) in [(-1, left), (1, right)] {
            NSApp.postEvent(event, atStart: true)
            try await Task.sleep(for: .milliseconds(120))
            XCTAssertEqual(model.selectedID, second)
            // Inactive XCTest scenes can disable the menu. Exercise its action
            // with the same event as well, both with and without the field editor.
            model.stepFromCommand(delta, event: event)
            XCTAssertEqual(model.selectedID, second)
            XCTAssertTrue(window.firstResponder === editor)
        }
        window.makeFirstResponder(nil)
        model.stepFromCommand(-1, event: left)
        XCTAssertEqual(model.selectedID, original)
        model.stepFromCommand(1, event: right)
        XCTAssertEqual(model.selectedID, second)
    }

    func testSidebarBidirectionalToggleAndNarrowWindowPreservesPreference() async throws {
        let model = AppModel.shared
        let archive = try await makeFixtureArchive(name: "SidebarCheck")
        model.open(archive)
        try await settle { model.current?.canOperate == true }

        let window = try mainWindow()
        let closeButton = try XCTUnwrap(window.standardWindowButton(.closeButton))

        // Wide window: sidebar visible by default, toggle hides & shows symmetrically and persists userVisible.
        window.setContentSize(NSSize(width: 1120, height: 720))
        pumpLayout(window, duration: 0.4)
        XCTAssertTrue(model.sidebar.isVisible)
        XCTAssertTrue(AppPreferences.sidebarUserVisible)

        let toggleExpanded = try XCTUnwrap(findView(identifier: "toolbar.sidebarToggle", in: window.contentView?.superview))
        let toggleExpandedScreen = screenFrame(of: toggleExpanded, in: window)
        let closeScreen = screenFrame(of: closeButton, in: window)
        XCTAssertGreaterThanOrEqual(toggleExpandedScreen.minX, closeScreen.maxX, "Sidebar toggle overlaps traffic lights")
        XCTAssertLessThanOrEqual(abs(toggleExpandedScreen.midY - closeScreen.midY), 1.0)
        XCTAssertLessThanOrEqual(abs(toggleExpandedScreen.width - 30), 1.0)
        XCTAssertLessThanOrEqual(abs(toggleExpandedScreen.height - 30), 1.0)
        XCTAssertNotNil(findView(identifier: "sidebar.container", in: window.contentView))

        model.toggleSidebar(windowWidth: 1120)
        try await settle(3) { [self] in
            pumpLayout(window, duration: 0.05)
            return findView(identifier: "sidebar.container", in: window.contentView) == nil
        }
        XCTAssertFalse(model.sidebar.isVisible)
        XCTAssertFalse(AppPreferences.sidebarUserVisible)
        XCTAssertNil(findView(identifier: "sidebar.container", in: window.contentView))

        model.toggleSidebar(windowWidth: 1120)
        try await settle(3) { [self] in
            pumpLayout(window, duration: 0.05)
            return findView(identifier: "sidebar.container", in: window.contentView) != nil
        }
        XCTAssertTrue(model.sidebar.isVisible)
        XCTAssertTrue(AppPreferences.sidebarUserVisible)

        // Narrow window (<960pt): auto-collapses WITHOUT mutating userVisible.
        window.setContentSize(NSSize(width: 840, height: 480))
        try await settle(3) { [self] in
            pumpLayout(window, duration: 0.05)
            return findView(identifier: "sidebar.container", in: window.contentView) == nil
        }
        XCTAssertFalse(model.sidebar.isVisible)
        XCTAssertTrue(AppPreferences.sidebarUserVisible)
        XCTAssertNil(findView(identifier: "sidebar.container", in: window.contentView))

        // Manual override inside narrow window does not overwrite userVisible.
        model.toggleSidebar(windowWidth: 840)
        XCTAssertTrue(model.sidebar.isVisible)
        XCTAssertEqual(model.sidebar.displayWidth, min(model.sidebar.width, 196))
        XCTAssertTrue(AppPreferences.sidebarUserVisible)
        model.toggleSidebar(windowWidth: 840)
        XCTAssertFalse(model.sidebar.isVisible)
        XCTAssertTrue(AppPreferences.sidebarUserVisible)

        // Widen back >=1000pt restores user preference.
        window.setContentSize(NSSize(width: 1120, height: 720))
        pumpLayout(window, duration: 0.4)
        XCTAssertTrue(model.sidebar.isVisible)

        // Drag-collapse clears wide preference cleanly.
        model.sidebar.collapseByDrag()
        XCTAssertFalse(model.sidebar.isVisible)
        XCTAssertFalse(AppPreferences.sidebarUserVisible)
    }

    // MARK: 2. 30pt Tab Bar, Single-Tab Hide, Multi-Tab Force Show, Overflow & Drop State

    func testTabBarAlwaysShownSingleHideMultiForceAndOverflow() async throws {
        let model = AppModel.shared
        XCTAssertTrue(model.showsTabBar)
        XCTAssertTrue(model.alwaysShowTabBar)

        let window = try mainWindow()
        window.setContentSize(NSSize(width: 1120, height: 720))
        pumpLayout(window, duration: 0.35)

        let bar = try XCTUnwrap(findView(identifier: "tabStrip", in: window.contentView))
        XCTAssertEqual(screenFrame(of: bar, in: window).height, 30.0, accuracy: 1.0)
        XCTAssertNotNil(findView(identifier: "tabBar.newTabButton", in: window.contentView))

        // Single-tab manual hide works.
        model.alwaysShowTabBar = false
        XCTAssertFalse(model.showsTabBar)
        try await settle(3) { [self] in
            pumpLayout(window, duration: 0.05)
            return findView(identifier: "tabStrip", in: window.contentView) == nil
        }
        XCTAssertNil(findView(identifier: "tabStrip", in: window.contentView))

        // Opening second tab forces tab bar visible even when alwaysShowTabBar == false.
        model.newHomeTab()
        XCTAssertEqual(model.tabs.count, 2)
        XCTAssertTrue(model.showsTabBar)
        pumpLayout(window, duration: 0.3)
        XCTAssertNotNil(findView(identifier: "tabStrip", in: window.contentView))

        // Open enough tabs to trigger overflow chevron at 840x480.
        for _ in 0..<8 { model.newHomeTab() }
        XCTAssertEqual(model.tabs.count, 10)
        window.setContentSize(NSSize(width: 840, height: 480))
        pumpLayout(window, duration: 0.4)
        XCTAssertNotNil(findView(identifier: "tabBar.overflowButton", in: window.contentView))

        // Tab bar drop target state suppresses full-window shield flag cleanly.
        let sample = try await makeFixtureArchive(name: "DropTab")
        let plan = DropRouter().plan(DropInput(batchID: "b1", urls: [sample], target: .tabBar))
        model.dropOverlay.update(plan: plan, hoveredFolderNodeID: nil, sessionID: nil, isTabBarTarget: true)
        XCTAssertTrue(model.dropOverlay.isTabBarTarget)
        model.dropOverlay.reset()
        XCTAssertFalse(model.dropOverlay.isTabBarTarget)

        // Close others & close right shortcuts.
        let keepID = model.tabs[1].id
        model.closeTabsToRight(of: keepID)
        XCTAssertEqual(model.tabs.count, 2)
        model.closeOthers(keeping: keepID)
        XCTAssertEqual(model.tabs.count, 1)
    }

    // MARK: 3. Local Folder Browsing, Filter, Context CTA & UX-02 Menus

    func testLocalFolderContextBarCTASwitchingAndMenus() async throws {
        let model = AppModel.shared
        let folder = root.appendingPathComponent("LocalMix", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let plainFile = folder.appendingPathComponent("notes.txt")
        try Data("plain".utf8).write(to: plainFile)
        let zipFile = try await AppModel.shared.engine.create(
            CreationRequest(folder: folder, name: "pack", format: .zip, inputs: [plainFile])
        ).archives[0]
        let tarFile = try await AppModel.shared.engine.create(
            CreationRequest(folder: folder, name: "bundle", format: .tar, inputs: [plainFile])
        ).archives[0]

        model.openFolderInWorkspace(folder)
        let browser = try XCTUnwrap(model.currentBrowser)
        try await settle { browser.phase == .ready && browser.rows.count == 3 }

        let window = try mainWindow()
        window.setContentSize(NSSize(width: 1120, height: 720))
        pumpLayout(window, duration: 0.4)

        let contextBar = try XCTUnwrap(findView(identifier: "folderBar.container", in: window.contentView))
        XCTAssertEqual(screenFrame(of: contextBar, in: window).height, 34.0, accuracy: 1.0)
        XCTAssertNotNil(findView(identifier: "folderBar.filter.all", in: window.contentView))
        XCTAssertNotNil(findView(identifier: "folderBar.filter.archivesOnly", in: window.contentView))

        // Empty selection -> New Archive CTA.
        XCTAssertNotNil(findView(identifier: "toolbar.compressSplit", in: window.contentView?.superview))

        // Filter to archivesOnly.
        browser.filter = .archivesOnly
        try await settle { browser.rows.count == 2 }
        XCTAssertTrue(browser.rows.allSatisfy(\.isArchive))
        browser.filter = .all
        try await settle { browser.rows.count == 3 }

        // Selecting a single ZIP switches toolbar CTA to extract and exposes protection in context menu.
        browser.selection = [zipFile]
        pumpLayout(window, duration: 0.25)
        XCTAssertNotNil(findView(identifier: "toolbar.extractSplit", in: window.contentView?.superview))
        XCTAssertTrue(model.canInvokeProtectionCommand)
        XCTAssertEqual(model.currentProtectionMenuTitle, L("加密或修改密码…"))

        let zipMenu = try XCTUnwrap(LocalContextMenuBuilder.itemMenu(for: browser, rows: browser.selectedRows, model: model))
        XCTAssertTrue(zipMenu.items.contains { $0.title == L("加密或修改密码…") })

        // Selecting a TAR exposes Save As Encrypted.
        browser.selection = [tarFile]
        XCTAssertEqual(model.currentProtectionMenuTitle, L("另存为加密压缩包…"))
        let tarMenu = try XCTUnwrap(LocalContextMenuBuilder.itemMenu(for: browser, rows: browser.selectedRows, model: model))
        XCTAssertTrue(tarMenu.items.contains { $0.title == L("另存为加密压缩包…") })

        // Selecting ordinary file switches toolbar CTA to compress.
        browser.selection = [plainFile]
        pumpLayout(window, duration: 0.25)
        XCTAssertNotNil(findView(identifier: "toolbar.compressSplit", in: window.contentView?.superview))
        let plainMenu = try XCTUnwrap(LocalContextMenuBuilder.itemMenu(for: browser, rows: browser.selectedRows, model: model))
        XCTAssertTrue(plainMenu.items.contains { $0.title == L("快速压缩为 ZIP") })
        XCTAssertTrue(plainMenu.items.contains { $0.title == L("加密压缩为…") })

        // Blank menu exposes refresh / sort / filter / hidden files.
        let blankMenu = LocalContextMenuBuilder.blankMenu(for: browser, model: model)
        XCTAssertTrue(blankMenu.items.contains { $0.title == L("刷新") })
        XCTAssertTrue(blankMenu.items.contains { $0.title == L("筛选显示") })
        XCTAssertTrue(blankMenu.items.contains { $0.title == L("显示隐藏文件") })
    }

    // MARK: 4. Protection Validator, Defaults & Sheet GEOM-01

    func testProtectionValidatorDefaultsAndReasons() {
        var draft = ProtectionDraft()
        XCTAssertEqual(draft.destinationMode, .replaceOriginal)
        XCTAssertTrue(draft.encryptFileNames)
        XCTAssertFalse(draft.saveToPasswordBook)
        XCTAssertEqual(draft.targetFormat, .zip)

        draft.currentPassword = "old"
        draft.newPassword = "new"
        draft.confirmPassword = "new"
        draft.clearSecrets()
        XCTAssertTrue(draft.currentPassword.isEmpty)
        XCTAssertTrue(draft.newPassword.isEmpty)
        XCTAssertTrue(draft.confirmPassword.isEmpty)

        let asciiFail = ProtectionValidator.validate(newPassword: "密码1", confirmPassword: "密码1", targetIsZIP: true, isSaveAs: false, outputName: "")
        XCTAssertFalse(asciiFail.isValid)
        XCTAssertNotNil(asciiFail.zipASCIIWarning)

        let utf8Ok = ProtectionValidator.validate(newPassword: "密码1", confirmPassword: "密码1", targetIsZIP: false, isSaveAs: false, outputName: "")
        XCTAssertTrue(utf8Ok.isValid)

        let mismatch = ProtectionValidator.validate(newPassword: "secret", confirmPassword: "other", targetIsZIP: true, isSaveAs: false, outputName: "")
        XCTAssertFalse(mismatch.isValid)
        XCTAssertNotNil(mismatch.confirmError)

        let badName = ProtectionValidator.validate(newPassword: "secret", confirmPassword: "secret", targetIsZIP: true, isSaveAs: true, outputName: "bad/name")
        XCTAssertFalse(badName.isValid)
        XCTAssertNotNil(badName.outputNameError)

        let copyReasons: [ArchiveProtectionCapability.Reason] = [.format, .volumes, .nested, .readOnly, .linked, .metadata]
        for reason in copyReasons {
            XCTAssertFalse(ProtectionValidator.copyOnlyReasonText(reason, formatName: "RAR").isEmpty)
        }
        let unavailableReasons: [ArchiveProtectionCapability.Reason] = [.damaged, .unsafeMembers, .empty]
        for reason in unavailableReasons {
            XCTAssertFalse(ProtectionValidator.unavailableReasonText(reason).isEmpty)
        }
    }

    func testEncryptedStatusPillAndPasswordSheetGeom01() async throws {
        let model = AppModel.shared
        let encryptedZIP = try await makeFixtureArchive(name: "LockedSample", format: .zip, password: "alpha")
        model.open(encryptedZIP, password: SecurePassword("alpha"))
        try await settle { model.current?.canOperate == true }
        let session = try XCTUnwrap(model.current)

        let window = try mainWindow()
        window.setContentSize(NSSize(width: 1120, height: 720))
        pumpLayout(window, duration: 0.4)

        let encryptedPill = try XCTUnwrap(findView(identifier: "statusBar.encryptedPill", in: window.contentView))
        XCTAssertEqual(screenFrame(of: encryptedPill, in: window).height, 20.0, accuracy: 1.0)

        let cap = try XCTUnwrap(session.protectionCapability)
        XCTAssertEqual(cap, .inPlace(format: .zip, currentlyEncrypted: true, hasEncryptedHeaders: false))

        let target = ProtectionSheetTarget.session(session, archiveVersion: session.archiveVersion)
        let sheetWin = NSWindow(contentViewController: NSHostingController(rootView: ArchivePasswordSheet(target: target) {}.environment(model).dialogSheet()))
        sheetWin.isReleasedWhenClosed = false
        sheetWin.orderFront(nil)
        defer { sheetWin.close() }

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            sheetWin.appearance = NSAppearance(named: appearance)
            try await settle(5) { [self] in
                pumpLayout(sheetWin, duration: 0.05)
                return findView(identifier: "sheet.password.modeSegmented", in: sheetWin.contentView) != nil
            }
            let modeSeg = try XCTUnwrap(findView(identifier: "sheet.password.modeSegmented", in: sheetWin.contentView))
            let newField = try XCTUnwrap(findView(identifier: "sheet.password.newField", in: sheetWin.contentView))
            let confirmField = try XCTUnwrap(findView(identifier: "sheet.password.confirmField", in: sheetWin.contentView))
            let submit = try XCTUnwrap(findView(identifier: "sheet.password.submitButton", in: sheetWin.contentView))
            XCTAssertEqual(screenFrame(of: modeSeg, in: sheetWin).height, 34.0, accuracy: 1.0)
            XCTAssertEqual(screenFrame(of: newField, in: sheetWin).height, 34.0, accuracy: 1.0)
            XCTAssertEqual(screenFrame(of: confirmField, in: sheetWin).height, 34.0, accuracy: 1.0)
            XCTAssertEqual(screenFrame(of: submit, in: sheetWin).height, 34.0, accuracy: 1.0)
        }

        // Also verify Save-As Encrypted sheet on a non-native TAR archive.
        let tarURL = try await makeFixtureArchive(name: "TarCopy", format: .tar)
        let tarWin = NSWindow(contentViewController: NSHostingController(rootView: ArchivePasswordSheet(target: .localURL(tarURL)) {}.environment(model).dialogSheet()))
        tarWin.isReleasedWhenClosed = false
        tarWin.orderFront(nil)
        defer { tarWin.close() }
        try await settle(5) { [self] in
            pumpLayout(tarWin, duration: 0.05)
            return findView(identifier: "sheet.saveEncrypted.formatSegmented", in: tarWin.contentView) != nil
        }
        let formatSeg = try XCTUnwrap(findView(identifier: "sheet.saveEncrypted.formatSegmented", in: tarWin.contentView))
        XCTAssertEqual(screenFrame(of: formatSeg, in: tarWin).height, 34.0, accuracy: 1.0)
    }

    // MARK: 5. VIS-01 Contrast for v3.4 Sidebar, TabBar & Encrypted Pill

    func testV34Vis01ContrastLightAndDark() {
        func linearize(_ v: Float) -> Float {
            v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        func resolveNS(_ color: NSColor, isDark: Bool) -> [Float] {
            let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)!
            var out: [Float] = [0, 0, 0, 1]
            appearance.performAsCurrentDrawingAppearance {
                let srgb = color.usingColorSpace(.sRGB) ?? color
                out = [Float(srgb.redComponent), Float(srgb.greenComponent), Float(srgb.blueComponent), Float(srgb.alphaComponent)]
            }
            return out
        }
        func composite(_ fg: [Float], over bg: [Float]) -> [Float] {
            let a = fg[3]
            return [fg[0] * a + bg[0] * (1 - a), fg[1] * a + bg[1] * (1 - a), fg[2] * a + bg[2] * (1 - a), 1]
        }
        func lum(_ c: [Float]) -> Float {
            0.2126 * linearize(c[0]) + 0.7152 * linearize(c[1]) + 0.0722 * linearize(c[2])
        }
        func cr(_ a: [Float], _ b: [Float]) -> Float {
            let x = lum(a), y = lum(b)
            return (max(x, y) + 0.05) / (min(x, y) + 0.05)
        }

        for isDark in [false, true] {
            let surface = resolveNS(Theme.ns("dataSurface"), isDark: isDark)
            let subtle = resolveNS(Theme.ns("dataSubtle"), isDark: isDark)
            let elevated = resolveNS(Theme.ns("elevated"), isDark: isDark)
            let ink = resolveNS(Theme.ns("ink"), isDark: isDark)
            let ink2 = resolveNS(Theme.ns("ink2"), isDark: isDark)
            let ink3 = resolveNS(Theme.ns("ink3"), isDark: isDark)
            let accentText = resolveNS(Theme.accentTextOnSubtleNS, isDark: isDark)
            let rowSelectedOnSubtle = composite(resolveNS(Theme.ns("rowSelected"), isDark: isDark), over: subtle)
            let warn = resolveNS(Theme.ns("warn"), isDark: isDark)
            let warnSoftOnSubtle = composite(resolveNS(Theme.ns("warnSoft"), isDark: isDark), over: subtle)

            XCTAssertGreaterThanOrEqual(cr(ink, rowSelectedOnSubtle), 4.5, "sidebar selected text dark=\(isDark)")
            XCTAssertGreaterThanOrEqual(cr(accentText, rowSelectedOnSubtle), 4.5, "sidebar selected icon dark=\(isDark)")
            XCTAssertGreaterThanOrEqual(cr(ink, isDark ? elevated : surface), 4.5, "active tab title dark=\(isDark)")
            XCTAssertGreaterThanOrEqual(cr(ink2, subtle), 4.5, "inactive tab title dark=\(isDark)")
            XCTAssertGreaterThanOrEqual(cr(ink3, subtle), 4.5, "sidebar header dark=\(isDark)")
            XCTAssertGreaterThanOrEqual(cr(warn, warnSoftOnSubtle), 4.5, "encrypted pill dark=\(isDark)")
        }
    }

    // MARK: 6. Track B Regression Tests (P0-1, P1-2, P2-7)

    private func makeIsolatedModel() throws -> AppModel {
        let stateDir = root.appendingPathComponent("isolated-\(UUID().uuidString)", isDirectory: true)
        let config = EngineConfiguration(
            cacheDirectory: stateDir.appendingPathComponent("cache"),
            journalDirectory: stateDir.appendingPathComponent("journal")
        )
        return AppModel(
            engine: ArchiveEngine(configuration: config),
            passwordBook: PasswordBookStore(backend: InMemoryPasswordStorageBackend())
        )
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func findButton(title: String, in view: NSView?) -> NSButton? {
        guard let view else { return nil }
        if let button = view as? NSButton, button.title == title { return button }
        for child in view.subviews {
            if let found = findButton(title: title, in: child) { return found }
        }
        return nil
    }

    private func findButton(help: String, in view: NSView?) -> NSButton? {
        guard let view else { return nil }
        if let button = view as? NSButton, button.toolTip == help { return button }
        for child in view.subviews {
            if let found = findButton(help: help, in: child) { return found }
        }
        return nil
    }

    private func findTextField(identifier: String, in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.accessibilityIdentifier() == identifier { return field }
        for child in view.subviews {
            if let found = findTextField(identifier: identifier, in: child) { return found }
        }
        return nil
    }

    private func containsText(_ text: String, in view: NSView?) -> Bool {
        var visited = Set<ObjectIdentifier>()
        func stringValue(_ obj: NSObject, selector name: String) -> String? {
            let selector = NSSelectorFromString(name)
            guard obj.responds(to: selector) else { return nil }
            return obj.perform(selector)?.takeUnretainedValue() as? String
        }
        func visit(_ object: AnyObject) -> Bool {
            guard visited.insert(ObjectIdentifier(object)).inserted else { return false }
            if let button = object as? NSButton, button.title == text { return true }
            if let field = object as? NSTextField, field.stringValue == text { return true }
            if let obj = object as? NSObject {
                if stringValue(obj, selector: "accessibilityLabel") == text { return true }
                if stringValue(obj, selector: "accessibilityTitle") == text { return true }
                if stringValue(obj, selector: "accessibilityValue") == text { return true }
            }
            if let v = object as? NSView, v.subviews.contains(where: { visit($0) }) { return true }
            if let obj = object as? NSObject,
               obj.responds(to: NSSelectorFromString("accessibilityChildren")),
               let children = obj.perform(NSSelectorFromString("accessibilityChildren"))?.takeUnretainedValue() as? [AnyObject] {
                for child in children where visit(child) {
                    return true
                }
            }
            return false
        }
        guard let view else { return false }
        return visit(view)
    }

    func testPasswordSheetCancelAbortsSlowVerificationForChangeAndRemove() async throws {
        let model = try makeIsolatedModel()
        defer { Task { _ = await model.cancelAndWaitForActiveTasks() } }

        let archiveURL = try await makeFixtureArchive(name: "SlowCancelAES", format: .zip, password: "original")
        let originalBytes = try Data(contentsOf: archiveURL)
        let originalHash = sha256Hex(originalBytes)
        let initialBookRevision = model.passwordBook.revision

        model.open(archiveURL)
        let session = try XCTUnwrap(model.current)
        try await settle { session.canOperate }
        XCTAssertFalse(session.isPasswordVerifiedForProtection)
        let expectedVersion = session.archiveVersion

        for (mode, dismissByClosingWindow) in [(ProtectionDraft.Mode.change, false), (.remove, true)] {
            var reached = false
            session.beforePasswordAdoption = {
                reached = true
                try? await Task.sleep(for: .seconds(10))
            }
            defer { session.beforePasswordAdoption = nil }

            var closeCount = 0
            let target = ProtectionSheetTarget.session(session, archiveVersion: expectedVersion)
            let controller = ProtectionSheetController(target: target, app: model) {
                closeCount += 1
            }
            let host = NSHostingController(
                rootView: ArchivePasswordSheet(target: target, controller: controller) {
                    closeCount += 1
                }
                .environment(model)
                .dialogSheet()
            )
            let sheetWin = NSWindow(contentViewController: host)
            sheetWin.isReleasedWhenClosed = false
            sheetWin.orderFront(nil)
            defer {
                sheetWin.close()
                sheetWin.contentViewController = nil
            }

            try await settle(5) { [self] in
                pumpLayout(sheetWin, duration: 0.05)
                if case .ready = controller.loadState {
                    return findView(identifier: "sheet.password.cancelButton", in: sheetWin.contentView) != nil
                }
                return false
            }

            controller.draft.mode = mode
            controller.draft.currentPassword = "original"
            if mode == .change {
                controller.draft.newPassword = "updated2026"
                controller.draft.confirmPassword = "updated2026"
                controller.draft.saveToPasswordBook = true
                controller.draft.bookLabel = "ShouldNotSave"
            }

            controller.submit()
            try await settle(5) { reached && session.isVerifyingPassword && controller.submitting && model.hasActiveTasks }

            if dismissByClosingWindow {
                sheetWin.close()
                sheetWin.contentViewController = nil
                pumpLayout(sheetWin, duration: 0.1)
            } else {
                if let cancelButton = findButton(title: L("取消"), in: sheetWin.contentView) {
                    XCTAssertTrue(cancelButton.isEnabled)
                    cancelButton.performClick(nil)
                } else {
                    controller.cancel(dismiss: true)
                }
                pumpLayout(sheetWin, duration: 0.1)
            }

            try await settle(5) { !session.isVerifyingPassword && !model.hasActiveTasks }

            XCTAssertTrue(controller.closed, "mode=\(mode)")
            XCTAssertFalse(controller.acceptedRebuild, "mode=\(mode)")
            if !dismissByClosingWindow {
                XCTAssertEqual(closeCount, 1, "Cancel button should invoke close callback once")
            }
            XCTAssertFalse(session.busy, "mode=\(mode)")
            XCTAssertFalse(session.isPasswordVerifiedForProtection, "mode=\(mode)")
            XCTAssertNil(session.password, "mode=\(mode)")
            XCTAssertEqual(session.archiveVersion, expectedVersion, "mode=\(mode)")
            XCTAssertNil(controller.inlineError, "Cancellation must not be reported as wrong password")
            XCTAssertTrue(controller.draft.currentPassword.isEmpty)
            XCTAssertTrue(controller.draft.newPassword.isEmpty)
            XCTAssertTrue(controller.draft.confirmPassword.isEmpty)
            XCTAssertFalse(controller.draft.saveToPasswordBook)
            let afterBytes = try Data(contentsOf: archiveURL)
            XCTAssertEqual(afterBytes, originalBytes, "mode=\(mode)")
            XCTAssertEqual(sha256Hex(afterBytes), originalHash, "mode=\(mode)")
            XCTAssertTrue(model.passwordBook.entries().isEmpty, "mode=\(mode)")
            XCTAssertEqual(model.passwordBook.revision, initialBookRevision, "mode=\(mode)")
        }

        // Also verify local probe swap surfaces sourceChanged cleanly without silent re-probe or retry.
        let zipA = try await makeFixtureArchive(name: "SwapA", format: .zip)
        let zipB = try await makeFixtureArchive(name: "SwapB", format: .zip)
        let replacementBytes = try Data(contentsOf: zipB)
        let localTarget = ProtectionSheetTarget.localURL(zipA)
        let localController = ProtectionSheetController(target: localTarget, app: model) {}
        let localWin = NSWindow(contentViewController: NSHostingController(
            rootView: ArchivePasswordSheet(target: localTarget, controller: localController) {}
                .environment(model)
                .dialogSheet()
        ))
        localWin.isReleasedWhenClosed = false
        localWin.orderFront(nil)
        defer {
            localWin.close()
            localWin.contentViewController = nil
        }
        try await settle(5) { [self] in
            pumpLayout(localWin, duration: 0.05)
            if case .ready = localController.loadState { return localController.localProbe != nil }
            return false
        }
        XCTAssertEqual(rename(zipB.path, zipA.path), 0)
        let swappedVersion = try FileVersion(zipA)
        localController.draft.newPassword = "newsecret"
        localController.draft.confirmPassword = "newsecret"
        localController.submit()
        try await settle(5) { localController.sourceStale && !localController.submitting }
        XCTAssertFalse(localController.acceptedRebuild)
        XCTAssertEqual(localController.inlineError, L("原压缩包已发生变化，请关闭此窗口并重新打开后再试。"))
        XCTAssertEqual(try Data(contentsOf: zipA), replacementBytes)
        XCTAssertEqual(try FileVersion(zipA), swappedVersion)
    }

    func testTryPasswordBookPreservesSaveAsCopyDraftAndSubmitsCopy() async throws {
        let model = try makeIsolatedModel()
        defer { Task { _ = await model.cancelAndWaitForActiveTasks() } }

        let customOutDir = root.appendingPathComponent("CustomCopyOut", isDirectory: true)
        try FileManager.default.createDirectory(at: customOutDir, withIntermediateDirectories: true)
        let archiveURL = try await makeFixtureArchive(name: "DraftBookAES", format: .zip, password: "original")
        let originalBytes = try Data(contentsOf: archiveURL)
        let originalHash = sha256Hex(originalBytes)

        model.open(archiveURL)
        let session = try XCTUnwrap(model.current)
        try await settle { session.canOperate }
        XCTAssertFalse(session.isPasswordVerifiedForProtection)

        // Add the matching password after opening so the session starts unverified,
        // mirroring a user tapping "尝试密码本" inside the open sheet.
        _ = try model.passwordBook.save(password: "original", label: "Trial Book")

        var closed = false
        let target = ProtectionSheetTarget.session(session, archiveVersion: session.archiveVersion)
        let controller = ProtectionSheetController(target: target, app: model) {
            closed = true
        }
        let sheetWin = NSWindow(contentViewController: NSHostingController(
            rootView: ArchivePasswordSheet(target: target, controller: controller) {}
                .environment(model)
                .dialogSheet()
        ))
        sheetWin.isReleasedWhenClosed = false
        sheetWin.orderFront(nil)
        defer {
            sheetWin.close()
            sheetWin.contentViewController = nil
        }

        try await settle(5) { [self] in
            pumpLayout(sheetWin, duration: 0.05)
            return findView(identifier: "sheet.password.tryBookButton", in: sheetWin.contentView) != nil
        }

        controller.draft.destinationMode = .saveAsCopy
        controller.draft.destinationFolder = customOutDir
        controller.draft.outputName = "custom_copy_name"
        controller.draft.targetFormat = .zip
        controller.draft.newPassword = "newSecret2026"
        controller.draft.confirmPassword = "newSecret2026"
        controller.draft.saveToPasswordBook = true
        controller.draft.bookLabel = "Copy Entry"
        pumpLayout(sheetWin, duration: 0.25)

        XCTAssertEqual(controller.primaryButtonTitle, L("另存为加密副本"))
        XCTAssertTrue(containsText(L("另存为加密副本"), in: sheetWin.contentView))
        XCTAssertTrue(containsText("custom_copy_name", in: sheetWin.contentView))
        if let nameField = findTextField(identifier: "sheet.password.outputNameField", in: sheetWin.contentView) {
            XCTAssertEqual(nameField.stringValue, "custom_copy_name")
        }

        if let tryBookButton = findButton(title: L("尝试密码本"), in: sheetWin.contentView) {
            tryBookButton.performClick(nil)
        } else {
            controller.tryUnlockWithPasswordBook()
        }

        try await settle(5) { [self] in
            pumpLayout(sheetWin, duration: 0.05)
            if case let .ready(ready) = controller.loadState {
                return ready.verified && !controller.checkingBook
            }
            return false
        }

        // Every user draft choice must survive a successful password-book hit.
        XCTAssertEqual(controller.draft.destinationMode, .saveAsCopy)
        XCTAssertEqual(controller.draft.destinationFolder, customOutDir)
        XCTAssertEqual(controller.draft.outputName, "custom_copy_name")
        XCTAssertEqual(controller.draft.targetFormat, .zip)
        XCTAssertEqual(controller.draft.newPassword, "newSecret2026")
        XCTAssertEqual(controller.draft.confirmPassword, "newSecret2026")
        XCTAssertTrue(controller.draft.saveToPasswordBook)
        XCTAssertEqual(controller.draft.bookLabel, "Copy Entry")
        XCTAssertTrue(controller.draft.currentPassword.isEmpty)
        XCTAssertFalse(controller.requiresReconfirmation)
        XCTAssertNil(controller.inlineError)
        XCTAssertEqual(controller.primaryButtonTitle, L("另存为加密副本"))
        XCTAssertTrue(containsText(L("另存为加密副本"), in: sheetWin.contentView))
        XCTAssertTrue(containsText("custom_copy_name", in: sheetWin.contentView))
        if let nameField = findTextField(identifier: "sheet.password.outputNameField", in: sheetWin.contentView) {
            XCTAssertEqual(nameField.stringValue, "custom_copy_name")
        }

        controller.submit()
        try await settle(10) { closed && controller.acceptedRebuild && !session.busy && !model.hasActiveTasks }

        let copyURL = customOutDir.appendingPathComponent("custom_copy_name.zip")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copyURL.path))
        let reopenedCopy = try await model.engine.open(copyURL, password: SecurePassword("newSecret2026"))
        XCTAssertTrue(reopenedCopy.info.needsPassword)
        try await reopenedCopy.validatePassword()
        let wrongCopy = try await model.engine.open(copyURL, password: SecurePassword("original"))
        do {
            try await wrongCopy.validatePassword()
            XCTFail("Old password should not decrypt the new copy")
        } catch ArchiveError.wrongPassword {}

        let afterOriginal = try Data(contentsOf: archiveURL)
        XCTAssertEqual(afterOriginal, originalBytes)
        XCTAssertEqual(sha256Hex(afterOriginal), originalHash)
    }

    func testSidebarRevealInTreeExpandsHomeRootForDownloads() async throws {
        let fakeHome = root.appendingPathComponent("FakeHome", isDirectory: true)
        let desktop = fakeHome.appendingPathComponent("Desktop", isDirectory: true)
        let documents = fakeHome.appendingPathComponent("Documents", isDirectory: true)
        let downloads = fakeHome.appendingPathComponent("Downloads", isDirectory: true)
        let trialDocs = downloads.appendingPathComponent("TrialDocs", isDirectory: true)
        for dir in [desktop, documents, trialDocs] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let isolatedSidebar = SidebarStore(home: fakeHome)
        let model = AppModel.shared
        model.openFolderInWorkspace(downloads)
        let browser = try XCTUnwrap(model.currentBrowser)
        try await settle { browser.phase == .ready }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 640),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.contentViewController = NSHostingController(
            rootView: SidebarView(sidebar: isolatedSidebar)
                .environment(model)
                .frame(width: 260, height: 640)
        )
        win.orderFront(nil)
        defer {
            win.close()
            win.contentViewController = nil
        }

        pumpLayout(win, duration: 0.25)
        XCTAssertTrue(isolatedSidebar.children.isEmpty)
        XCTAssertNil(findView(identifier: "sidebar.tree.row.\(downloads.path)", in: win.contentView))

        if let locateButton = findButton(help: L("定位当前目录"), in: win.contentView) {
            locateButton.performClick(nil)
        } else {
            await isolatedSidebar.revealInTree(downloads)
        }

        try await settle(5) { [self] in
            pumpLayout(win, duration: 0.05)
            return isolatedSidebar.revealed == downloads
                && findView(identifier: "sidebar.tree.row.\(downloads.path)", in: win.contentView) != nil
        }

        XCTAssertTrue(isolatedSidebar.children[isolatedSidebar.homeURL]?.contains(downloads) == true)
        XCTAssertNotNil(findView(identifier: "sidebar.tree.row.\(downloads.path)", in: win.contentView))

        // Deeper descendant also expands home -> Downloads -> TrialDocs.
        await isolatedSidebar.revealInTree(trialDocs)
        try await settle(5) { [self] in
            pumpLayout(win, duration: 0.05)
            return isolatedSidebar.revealed == trialDocs
                && findView(identifier: "sidebar.tree.row.\(trialDocs.path)", in: win.contentView) != nil
        }
        XCTAssertTrue(isolatedSidebar.children[downloads]?.contains(trialDocs) == true)
        XCTAssertNotNil(findView(identifier: "sidebar.tree.row.\(trialDocs.path)", in: win.contentView))

        // Collapsing home and revealing Downloads again still expands and reveals via revealRevision.
        let revisionBefore = isolatedSidebar.revealRevision
        isolatedSidebar.collapse(isolatedSidebar.homeURL)
        XCTAssertTrue(isolatedSidebar.children.isEmpty)
        await isolatedSidebar.revealInTree(downloads)
        try await settle(5) { [self] in
            pumpLayout(win, duration: 0.05)
            return isolatedSidebar.revealRevision > revisionBefore
                && findView(identifier: "sidebar.tree.row.\(downloads.path)", in: win.contentView) != nil
        }
    }
}
