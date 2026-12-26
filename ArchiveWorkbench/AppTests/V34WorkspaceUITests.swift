import AppKit
import ArchiveKit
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
}
