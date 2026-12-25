import AppKit
import ArchiveKit
import SwiftUI
import XCTest
@testable import MacUnzip

@MainActor
final class UIAlignAndDragTests: XCTestCase {
    private var root: URL!
    private var savedDefaults: [String: Any?] = [:]
    private var savedAppearance: NSAppearance?

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MacUnzipUIAlign-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for key in [AppPreferences.Key.showPreview, AppPreferences.Key.viewMode, AppPreferences.Key.extractionDestination, AppPreferences.Key.kindColumnVisibility, "recent.archives"] {
            savedDefaults[key] = UserDefaults.standard.object(forKey: key)
            UserDefaults.standard.removeObject(forKey: key)
        }
        AppPreferences.showPreview = false
        AppPreferences.viewMode = .list
        savedAppearance = NSApp.appearance
    }

    override func tearDown() async throws {
        let model = AppModel.shared
        for session in model.sessions {
            model.close(session)
        }
        model.showWelcome()
        NSApp.appearance = savedAppearance
        for window in NSApp.windows { window.appearance = nil }
        for (key, value) in savedDefaults {
            if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        try? FileManager.default.removeItem(at: root)
    }

    private func makeFixtureArchive() async throws -> URL {
        let folder = root.appendingPathComponent("ProjectFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let nested = folder.appendingPathComponent("Docs", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 4096).write(to: nested.appendingPathComponent("Report.txt"))
        try Data(repeating: 0x42, count: 2048).write(to: folder.appendingPathComponent("Notes.md"))
        let topFile = root.appendingPathComponent("Overview.pdf")
        try Data(repeating: 0x43, count: 8192).write(to: topFile)

        let engine = AppModel.shared.engine
        let created = try await engine.create(CreationRequest(folder: root, name: "FixtureUI", format: .zip, inputs: [folder, topFile]))
        return created.archives[0]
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

    private func findSubview<T: NSView>(of type: T.Type, in view: NSView?) -> T? {
        guard let view else { return nil }
        if let match = view as? T { return match }
        for child in view.subviews {
            if let found = findSubview(of: type, in: child) { return found }
        }
        return nil
    }

    private func findView(identifier: String, in view: NSView?) -> NSView? {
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

    func testTrafficLightsAndToolbarVerticalAlignment() async throws {
        let archive = try await makeFixtureArchive()
        let model = AppModel.shared
        model.open(archive)
        try await settle { model.current?.isReady == true && !(model.current?.rows.isEmpty ?? true) }
        let window = try mainWindow()
        let closeButton = try XCTUnwrap(window.standardWindowButton(.closeButton))

        let sizes = [NSSize(width: 1120, height: 720), NSSize(width: 840, height: 480)]
        let appearances: [NSAppearance.Name] = [.aqua, .darkAqua]

        for appearance in appearances {
            window.appearance = NSAppearance(named: appearance)
            for size in sizes {
                window.setContentSize(size)
                pumpLayout(window, duration: 0.55)

                let root = window.contentView?.superview
                let closeScreen = screenFrame(of: closeButton, in: window)
                let ctaView = try XCTUnwrap(
                    findView(identifier: "toolbar.extractSplit", in: root),
                    "toolbar.extractSplit anchor not found for \(appearance.rawValue) \(size)"
                )
                let ctaScreen = screenFrame(of: ctaView, in: window)

                let deltaY = abs(closeScreen.midY - ctaScreen.midY)
                print("ALIGN [\(appearance.rawValue) \(Int(size.width))x\(Int(size.height))] winFrame=\(window.frame) closeMaxX=\(closeScreen.maxX) cta=\(ctaScreen) deltaY=\(deltaY)")

                XCTAssertLessThanOrEqual(deltaY, 1.0, "Traffic light vs toolbar CTA Δy=\(deltaY) for \(appearance.rawValue) \(size)")
                XCTAssertLessThanOrEqual(abs(ctaScreen.height - 30.0), 1.0, "CTA height=\(ctaScreen.height) for \(appearance.rawValue) \(size)")
                XCTAssertLessThanOrEqual(ctaScreen.maxX, window.frame.maxX + 0.5, "CTA clipped right edge at \(size)")
                XCTAssertGreaterThanOrEqual(ctaScreen.minX, closeScreen.maxX, "CTA overlaps traffic lights at \(size)")

                for id in ["toolbar.navGroup", "toolbar.viewMode", "toolbar.search", "toolbar.utilities"] {
                    guard let view = findView(identifier: id, in: root) else { continue }
                    let rect = screenFrame(of: view, in: window)
                    let dy = abs(closeScreen.midY - rect.midY)
                    print("ALIGN [\(appearance.rawValue) \(Int(size.width))x\(Int(size.height))] \(id) midY=\(rect.midY) deltaY=\(dy) h=\(rect.height)")
                    XCTAssertLessThanOrEqual(dy, 1.0, "\(id) Δy=\(dy) for \(appearance.rawValue) \(size)")
                    XCTAssertLessThanOrEqual(abs(rect.height - 30.0), 1.0, "\(id) height=\(rect.height) for \(appearance.rawValue) \(size)")
                }

                let utilitiesView = try XCTUnwrap(findView(identifier: "toolbar.utilities", in: root), "toolbar.utilities missing for \(appearance.rawValue) \(size)")
                let utilitiesScreen = screenFrame(of: utilitiesView, in: window)
                let ctaGap = ctaScreen.minX - utilitiesScreen.maxX
                print("ALIGN [\(appearance.rawValue) \(Int(size.width))x\(Int(size.height))] ctaGap=\(ctaGap)")
                XCTAssertGreaterThanOrEqual(ctaGap, 12.0, "Split CTA breathing gap too narrow: \(ctaGap)pt for \(appearance.rawValue) \(size)")
                XCTAssertLessThanOrEqual(ctaGap, 15.0, "Split CTA breathing gap too wide: \(ctaGap)pt for \(appearance.rawValue) \(size)")
                if let searchView = findView(identifier: "toolbar.search", in: root) {
                    let searchScreen = screenFrame(of: searchView, in: window)
                    let searchGap = utilitiesScreen.minX - searchScreen.maxX
                    print("ALIGN [\(appearance.rawValue) \(Int(size.width))x\(Int(size.height))] searchGap=\(searchGap)")
                    XCTAssertGreaterThanOrEqual(searchGap, 7.0, "Search overlaps or crowds utilities: \(searchGap)pt for \(appearance.rawValue) \(size)")
                }
            }
        }
    }

    func testTableColumnsUseCellViewsAndVerticallyCenterText() async throws {
        let archive = try await makeFixtureArchive()
        let model = AppModel.shared
        model.open(archive)
        try await settle { model.current?.isReady == true && (model.current?.rows.count ?? 0) >= 2 }
        model.current?.showsPreview = false

        let window = try mainWindow()
        window.setContentSize(NSSize(width: 1120, height: 720))
        pumpLayout(window, duration: 0.35)

        let table = try XCTUnwrap(findSubview(of: EntryTableRepresentable.EntryTable.self, in: window.contentView))
        table.fitColumns()
        table.reloadData()
        pumpLayout(window, duration: 0.25)

        XCTAssertEqual(table.rowHeight, 32, accuracy: 0.1)
        XCTAssertGreaterThanOrEqual(table.numberOfRows, 2)

        let visibleColumnIndices = table.tableColumns.indices.filter { !table.tableColumns[$0].isHidden }
        XCTAssertGreaterThanOrEqual(visibleColumnIndices.count, 4, "Expected name/kind/size/modified visible at 1120pt")

        for rowIndex in 0..<2 {
            var nameMidY: CGFloat?
            for colIndex in visibleColumnIndices {
                let colID = table.tableColumns[colIndex].identifier.rawValue
                let cellView = try XCTUnwrap(
                    table.view(atColumn: colIndex, row: rowIndex, makeIfNecessary: true) as? NSTableCellView,
                    "Column \(colID) row \(rowIndex) must return NSTableCellView, never bare NSTextField"
                )
                cellView.frame = table.frameOfCell(atColumn: colIndex, row: rowIndex)
                cellView.layoutSubtreeIfNeeded()
                let label = try XCTUnwrap(cellView.textField, "Column \(colID) cell missing textField")
                let rowMidY = cellView.bounds.midY
                let textMidY = label.frame.midY
                let delta = abs(textMidY - rowMidY)
                print("CELL [row=\(rowIndex) col=\(colID)] rowMidY=\(rowMidY) textMidY=\(textMidY) delta=\(delta) text='\(label.stringValue)'")
                XCTAssertLessThanOrEqual(delta, 1.0, "Column \(colID) row \(rowIndex) text off-center by \(delta)pt")
                if colID == EntryTableRepresentable.ColumnID.name {
                    nameMidY = textMidY
                } else if let nameMidY {
                    XCTAssertLessThanOrEqual(abs(textMidY - nameMidY), 1.0, "Column \(colID) differs from name column baseline")
                }
                if rowIndex == 0, colID == EntryTableRepresentable.ColumnID.size {
                    XCTAssertTrue(label.stringValue.contains("·"), "Folder size should show item count and total size, got: \(label.stringValue)")
                }
            }
        }
    }

    func testNativeDragRegistrationAcrossTableWindowAndGallery() {
        let table = EntryTableRepresentable.EntryTable()
        EntryTableRepresentable.configure(table)
        XCTAssertTrue(table.registeredDraggedTypes.contains(.fileURL))
        let selector = NSSelectorFromString("draggingSourceOperationMaskForLocal:")
        typealias Getter = @convention(c) (AnyObject, Selector, Bool) -> UInt
        let getter = unsafeBitCast(table.method(for: selector), to: Getter.self)
        XCTAssertNotEqual(getter(table, selector, false) & NSDragOperation.copy.rawValue, 0)

        let windowCatcher = WindowDropCatcherView()
        XCTAssertTrue(windowCatcher.registeredDraggedTypes.contains(.fileURL))

        let gallerySource = GalleryDragSourceView()
        XCTAssertTrue(gallerySource.registeredDraggedTypes.contains(.fileURL))
        XCTAssertEqual(gallerySource.sourceOperationMask(for: .outsideApplication), .copy)
        XCTAssertTrue(gallerySource.acceptsFirstResponder)
    }

    func testNarrowWindowLongFixedFolderNameDoesNotCollapsePrimaryCTA() async throws {
        let longFolder = root.appendingPathComponent("临床试验项目归档最终汇总目录_超长文件夹名称测试", isDirectory: true)
        try FileManager.default.createDirectory(at: longFolder, withIntermediateDirectories: true)
        AppPreferences.defaultExtractAction = .fixedFolder(longFolder)
        let model = AppModel.shared
        model.notifyPreferencesChanged()

        let archive = try await makeFixtureArchive()
        model.open(archive)
        try await settle { model.current?.isReady == true && !(model.current?.rows.isEmpty ?? true) }
        if let first = model.current?.rows.first, first.isDirectory {
            model.current?.enter(first.id)
            try await settle { (model.current?.rows.count ?? 0) >= 2 }
        }
        model.current?.selection = Set(model.current?.rows.prefix(2).map(\.id) ?? [])

        let window = try mainWindow()
        let closeButton = try XCTUnwrap(window.standardWindowButton(.closeButton))

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            window.setContentSize(NSSize(width: 840, height: 480))
            pumpLayout(window, duration: 0.35)

            let rootView = window.contentView?.superview
            let closeScreen = screenFrame(of: closeButton, in: window)
            let ctaView = try XCTUnwrap(
                findView(identifier: "toolbar.extractSplit", in: rootView),
                "toolbar.extractSplit must stay visible at 840x480 with long fixed folder"
            )
            let ctaScreen = screenFrame(of: ctaView, in: window)
            let deltaY = abs(closeScreen.midY - ctaScreen.midY)
            print("NARROW-LONG-CTA [\(appearance.rawValue)] cta=\(ctaScreen) deltaY=\(deltaY)")
            XCTAssertGreaterThanOrEqual(ctaScreen.width, 100, "CTA collapsed too narrow: \(ctaScreen.width)")
            XCTAssertLessThanOrEqual(ctaScreen.width, 240, "CTA grew too wide: \(ctaScreen.width)")
            XCTAssertLessThanOrEqual(abs(ctaScreen.height - 30.0), 1.0)
            XCTAssertLessThanOrEqual(deltaY, 1.0)
            XCTAssertLessThanOrEqual(ctaScreen.maxX, window.frame.maxX + 0.5)
            XCTAssertGreaterThanOrEqual(ctaScreen.minX, closeScreen.maxX)
        }
    }

    func testKindColumnVisibilityPersistsAcrossTableRebuilds() {
        func makeFittedTable(width: CGFloat) -> EntryTableRepresentable.EntryTable {
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: 400))
            let table = EntryTableRepresentable.EntryTable(frame: NSRect(x: 0, y: 0, width: width, height: 400))
            EntryTableRepresentable.configure(table)
            scroll.documentView = table
            table.fitColumns()
            return table
        }
        let kindID = NSUserInterfaceItemIdentifier(EntryTableRepresentable.ColumnID.kind)

        AppPreferences.kindColumnVisibility = .auto
        XCTAssertTrue(makeFittedTable(width: 500).tableColumn(withIdentifier: kindID)!.isHidden)
        XCTAssertFalse(makeFittedTable(width: 1000).tableColumn(withIdentifier: kindID)!.isHidden)

        AppPreferences.kindColumnVisibility = .show
        XCTAssertFalse(makeFittedTable(width: 500).tableColumn(withIdentifier: kindID)!.isHidden)

        AppPreferences.kindColumnVisibility = .hide
        XCTAssertTrue(makeFittedTable(width: 1000).tableColumn(withIdentifier: kindID)!.isHidden)

        AppPreferences.resetAll()
        XCTAssertEqual(AppPreferences.kindColumnVisibility, .auto)
    }

    func testWelcome840x480WithTabsAndSixRecentsDoesNotClip() async throws {
        RecentArchives.clear()
        let engine = AppModel.shared.engine
        var urls: [URL] = []
        for idx in 1...6 {
            let file = root.appendingPathComponent("note-\(idx).txt")
            try Data("hello-\(idx)".utf8).write(to: file)
            let zip = try await engine.create(CreationRequest(folder: root, name: "RecentArchive\(idx)", format: .zip, inputs: [file])).archives[0]
            urls.append(zip)
            RecentArchives.note(zip)
        }
        let model = AppModel.shared
        model.open(urls[0])
        model.open(urls[1])
        try await settle { model.sessions.count == 2 && model.sessions.allSatisfy(\.isReady) }
        model.showWelcome()

        let window = try mainWindow()
        let contentView = try XCTUnwrap(window.contentView)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            window.setContentSize(NSSize(width: 840, height: 480))
            pumpLayout(window, duration: 0.45)

            let winScreen = screenFrame(of: contentView, in: window)
            let tabView = try XCTUnwrap(findView(identifier: "tabStrip", in: contentView), "tabStrip must stay visible on welcome with 2+ tabs")
            let tabScreen = screenFrame(of: tabView, in: window)
            XCTAssertGreaterThanOrEqual(tabScreen.height, 28)

            let iconView = try XCTUnwrap(findView(identifier: "welcome.icon", in: contentView), "welcome.icon missing")
            let iconScreen = screenFrame(of: iconView, in: window)
            XCTAssertEqual(iconScreen.height, 64, accuracy: 2.0)
            XCTAssertLessThanOrEqual(iconScreen.maxY, tabScreen.minY + 1.0, "Icon overlaps or clips behind tabStrip")
            XCTAssertGreaterThanOrEqual(iconScreen.minY, winScreen.minY - 0.5)

            for index in 0..<6 {
                let cardView = try XCTUnwrap(findView(identifier: "welcome.recent.\(index)", in: contentView), "Missing recent card \(index)")
                let cardScreen = screenFrame(of: cardView, in: window)
                print("WELCOME-840 [\(appearance.rawValue)] recent.\(index)=\(cardScreen) tabMinY=\(tabScreen.minY) winMinY=\(winScreen.minY)")
                XCTAssertGreaterThanOrEqual(cardScreen.minY, winScreen.minY - 1.0, "Recent \(index) clipped below bottom edge: \(cardScreen) vs \(winScreen)")
                XCTAssertLessThanOrEqual(cardScreen.maxY, tabScreen.minY + 1.0, "Recent \(index) clipped behind tabStrip")
            }
        }
    }

    func testMenuTriggerViewAccessibilityAndKeyboardReachability() {
        let trigger = SplitExtractMenuButton.MenuTriggerView(frame: NSRect(x: 0, y: 0, width: 28, height: 32))
        var popCount = 0
        trigger.onPopMenuForTesting = { popCount += 1 }

        XCTAssertTrue(trigger.isAccessibilityElement())
        XCTAssertEqual(trigger.accessibilityRole(), .popUpButton)
        XCTAssertEqual(trigger.accessibilityLabel(), L("选择解压目标与选项"))
        XCTAssertEqual(trigger.accessibilityIdentifier(), "toolbar.extractMenu")
        XCTAssertTrue(trigger.acceptsFirstResponder)
        XCTAssertTrue(trigger.isAccessibilityEnabled())

        XCTAssertTrue(trigger.accessibilityPerformPress())
        XCTAssertTrue(trigger.accessibilityPerformShowMenu())
        XCTAssertTrue(trigger.handleKey(keyCode: 49, modifiers: []))  // Space
        XCTAssertTrue(trigger.handleKey(keyCode: 125, modifiers: [])) // Down
        XCTAssertTrue(trigger.handleKey(keyCode: 36, modifiers: []))  // Return
        XCTAssertEqual(popCount, 5)

        trigger.isDisabled = true
        XCTAssertFalse(trigger.acceptsFirstResponder)
        XCTAssertFalse(trigger.isAccessibilityEnabled())
        XCTAssertFalse(trigger.accessibilityPerformPress())
        XCTAssertFalse(trigger.accessibilityPerformShowMenu())
        XCTAssertFalse(trigger.handleKey(keyCode: 49, modifiers: []))
        XCTAssertFalse(trigger.handleKey(keyCode: 125, modifiers: []))
        XCTAssertEqual(popCount, 5)
    }

    func testSettingsDefaultFormatRefreshesImmediatelyInLiveWindow() throws {
        let previousFormat = UserDefaults.standard.object(forKey: AppPreferences.Key.createFormat)
        defer {
            if let previousFormat {
                UserDefaults.standard.set(previousFormat, forKey: AppPreferences.Key.createFormat)
            } else {
                UserDefaults.standard.removeObject(forKey: AppPreferences.Key.createFormat)
            }
            AppModel.shared.notifyPreferencesChanged()
        }

        UserDefaults.standard.set(CreationRequest.Format.zip.rawValue, forKey: AppPreferences.Key.createFormat)
        let hosting = NSHostingController(rootView: SettingsView().environment(AppModel.shared))
        let window = NSWindow(contentViewController: hosting)
        window.setContentSize(NSSize(width: 820, height: 540))
        window.orderFront(nil)
        defer { window.close() }
        pumpLayout(window, duration: 0.35)

        func currentValue() throws -> String? {
            let live = try XCTUnwrap(findView(identifier: "settings.createFormat", in: window.contentView), "settings.createFormat anchor missing")
            return live.accessibilityValue() as? String
        }

        XCTAssertEqual(try currentValue(), "ZIP")

        UserDefaults.standard.set(CreationRequest.Format.sevenZip.rawValue, forKey: AppPreferences.Key.createFormat)
        AppModel.shared.notifyPreferencesChanged()
        pumpLayout(window, duration: 0.25)
        XCTAssertEqual(try currentValue(), "7Z")

        UserDefaults.standard.set(CreationRequest.Format.tarGzip.rawValue, forKey: AppPreferences.Key.createFormat)
        AppModel.shared.notifyPreferencesChanged()
        pumpLayout(window, duration: 0.25)
        XCTAssertEqual(try currentValue(), "TAR.GZ")
    }

    private func sendClick(at pointInWindow: NSPoint, in window: NSWindow) {
        if let down = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: pointInWindow,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ) {
            window.sendEvent(down)
        }
        if let up = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: pointInWindow,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 0
        ) {
            window.sendEvent(up)
        }
        pumpLayout(window, duration: 0.15)
    }

    private func assertSameRowGeom(_ ids: [String], in window: NSWindow, expectedHeight: CGFloat = 34.0, label: String, file: StaticString = #filePath, line: UInt = #line) throws {
        var rects: [(String, CGRect)] = []
        for id in ids {
            let view = try XCTUnwrap(findView(identifier: id, in: window.contentView?.superview), "Missing anchor \(id) in \(label)", file: file, line: line)
            let rect = screenFrame(of: view, in: window)
            rects.append((id, rect))
            print("GEOM-01 [\(label)] \(id) h=\(rect.height) midY=\(rect.midY) rect=\(rect)")
            XCTAssertLessThanOrEqual(abs(rect.height - expectedHeight), 1.0, "\(label) \(id) height=\(rect.height) != \(expectedHeight)", file: file, line: line)
        }
        guard let first = rects.first else { return }
        for (id, rect) in rects.dropFirst() {
            let dh = abs(rect.height - first.1.height)
            let dy = abs(rect.midY - first.1.midY)
            XCTAssertLessThanOrEqual(dh, 1.0, "\(label) \(id) Δh=\(dh) vs \(first.0)", file: file, line: line)
            XCTAssertLessThanOrEqual(dy, 1.0, "\(label) \(id) ΔcenterY=\(dy) vs \(first.0)", file: file, line: line)
        }
    }

    func testToolbarSegmentedAndSegmentedFullCapsuleHitTesting() async throws {
        let archive = try await makeFixtureArchive()
        let model = AppModel.shared
        model.open(archive)
        try await settle { model.current?.isReady == true }
        let session = try XCTUnwrap(model.current)
        session.viewMode = .list
        session.inspectorTab = .preview
        session.showsPreview = true

        let window = try mainWindow()
        window.makeKeyAndOrderFront(nil)
        window.setContentSize(NSSize(width: 1120, height: 720))
        pumpLayout(window, duration: 0.4)

        let root = window.contentView?.superview
        let listAnchor = try XCTUnwrap(findView(identifier: "toolbar.viewMode.list", in: root))
        let gridAnchor = try XCTUnwrap(findView(identifier: "toolbar.viewMode.grid", in: root))

        let gridRect = gridAnchor.convert(gridAnchor.bounds, to: nil)
        let listRect = listAnchor.convert(listAnchor.bounds, to: nil)
        for offset in [gridRect.minX + 2, gridRect.midX, gridRect.maxX - 2] {
            session.viewMode = .list
            pumpLayout(window, duration: 0.1)
            sendClick(at: NSPoint(x: offset, y: gridRect.midY), in: window)
            XCTAssertEqual(session.viewMode, .grid, "ToolbarSegmented grid missed at x=\(offset) in \(gridRect)")
        }
        for offset in [listRect.minX + 2, listRect.midX, listRect.maxX - 2] {
            session.viewMode = .grid
            pumpLayout(window, duration: 0.1)
            sendClick(at: NSPoint(x: offset, y: listRect.midY), in: window)
            XCTAssertEqual(session.viewMode, .list, "ToolbarSegmented list missed at x=\(offset) in \(listRect)")
        }

        let previewAnchor = try XCTUnwrap(findView(identifier: "inspector.tab.preview", in: window.contentView))
        let infoAnchor = try XCTUnwrap(findView(identifier: "inspector.tab.info", in: window.contentView))
        let infoRect = infoAnchor.convert(infoAnchor.bounds, to: nil)
        let previewRect = previewAnchor.convert(previewAnchor.bounds, to: nil)
        for offset in [infoRect.minX + 2, infoRect.midX, infoRect.maxX - 2] {
            session.inspectorTab = .preview
            pumpLayout(window, duration: 0.1)
            sendClick(at: NSPoint(x: offset, y: infoRect.midY), in: window)
            XCTAssertEqual(session.inspectorTab, .info, "Segmented info missed at x=\(offset) in \(infoRect)")
        }
        for offset in [previewRect.minX + 2, previewRect.midX, previewRect.maxX - 2] {
            session.inspectorTab = .info
            pumpLayout(window, duration: 0.1)
            sendClick(at: NSPoint(x: offset, y: previewRect.midY), in: window)
            XCTAssertEqual(session.inspectorTab, .preview, "Segmented preview missed at x=\(offset) in \(previewRect)")
        }
    }

    func testListAndIconGrid20RoundSwitchPreservesRowsAndSelection() async throws {
        let archive = try await makeFixtureArchive()
        let model = AppModel.shared
        model.open(archive)
        try await settle { model.current?.isReady == true && (model.current?.rows.count ?? 0) >= 2 }
        let session = try XCTUnwrap(model.current)
        let initialRows = session.rows
        let initialVersion = session.rowsVersion
        let initialSelection = Set(initialRows.prefix(2).map(\.id))
        session.selection = initialSelection

        let window = try mainWindow()
        window.setContentSize(NSSize(width: 1120, height: 720))
        pumpLayout(window, duration: 0.25)

        for _ in 0..<20 {
            session.viewMode = .grid
            pumpLayout(window, duration: 0.03)
            XCTAssertEqual(session.rows, initialRows)
            XCTAssertEqual(session.rowsVersion, initialVersion)
            XCTAssertEqual(session.selection, initialSelection)
            session.viewMode = .list
            pumpLayout(window, duration: 0.03)
            XCTAssertEqual(session.rows, initialRows)
            XCTAssertEqual(session.rowsVersion, initialVersion)
            XCTAssertEqual(session.selection, initialSelection)
        }
    }

    func testGeom01WelcomeToolbarAndSettingsAndDialogs() async throws {
        // 1. Welcome toolbar + dropzone buttons (Light & Dark)
        let model = AppModel.shared
        model.showWelcome()
        let window = try mainWindow()
        let closeButton = try XCTUnwrap(window.standardWindowButton(.closeButton))
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            for size in [NSSize(width: 1120, height: 720), NSSize(width: 840, height: 480)] {
                window.setContentSize(size)
                pumpLayout(window, duration: 0.3)
                let closeScreen = screenFrame(of: closeButton, in: window)
                let appBtn = try XCTUnwrap(findView(identifier: "toolbar.appearance", in: window.contentView?.superview))
                let batchBtn = try XCTUnwrap(findView(identifier: "toolbar.batchExtract", in: window.contentView?.superview))
                let appRect = screenFrame(of: appBtn, in: window)
                let batchRect = screenFrame(of: batchBtn, in: window)
                XCTAssertLessThanOrEqual(abs(appRect.width - 30), 1.0)
                XCTAssertLessThanOrEqual(abs(appRect.height - 30), 1.0)
                XCTAssertLessThanOrEqual(abs(batchRect.height - 30), 1.0)
                XCTAssertLessThanOrEqual(abs(appRect.midY - closeScreen.midY), 1.0)
                XCTAssertLessThanOrEqual(abs(batchRect.midY - closeScreen.midY), 1.0)
                try assertSameRowGeom(["welcome.openButton", "welcome.createButton"], in: window, expectedHeight: 34, label: "Welcome-\(appearance.rawValue)-\(Int(size.width))")
            }
        }

        // 2. SettingsView (equal-height top cards, 34pt controls, full visibility without clipping)
        let pbStore = PasswordBookStore(backend: InMemoryPasswordStorageBackend())
        let entry = try pbStore.save(password: "pw-demo", label: "CRO Alpha")
        let settingsHosting = NSHostingController(rootView: SettingsView().environment(model))
        let settingsWin = NSWindow(contentViewController: settingsHosting)
        settingsWin.isReleasedWhenClosed = false
        settingsWin.setContentSize(NSSize(width: 820, height: 780))
        settingsWin.orderFront(nil)
        defer { settingsWin.close() }
        pumpLayout(settingsWin, duration: 0.35)

        let leftTop = try XCTUnwrap(findView(identifier: "settings.extractionCard", in: settingsWin.contentView))
        let rightTop = try XCTUnwrap(findView(identifier: "settings.rightTopColumn", in: settingsWin.contentView))
        let leftRect = screenFrame(of: leftTop, in: settingsWin)
        let rightRect = screenFrame(of: rightTop, in: settingsWin)
        print("GEOM-01 [Settings] topLeft.h=\(leftRect.height) topRight.h=\(rightRect.height)")
        XCTAssertLessThanOrEqual(abs(leftRect.height - rightRect.height), 1.0, "Top settings cards unequal height")
        try assertSameRowGeom(["settings.appearance"], in: settingsWin, expectedHeight: 34, label: "SettingsAppearance")
        try assertSameRowGeom(["settings.pb.addPassword", "settings.pb.addLabel", "settings.pb.addButton"], in: settingsWin, expectedHeight: 34, label: "SettingsPBAdd")

        let contentRect = screenFrame(of: try XCTUnwrap(settingsWin.contentView), in: settingsWin)
        let aboutRect = screenFrame(of: try XCTUnwrap(findView(identifier: "settings.aboutCard", in: settingsWin.contentView)), in: settingsWin)
        print("GEOM-01 [Settings] aboutMinY=\(aboutRect.minY) contentMinY=\(contentRect.minY)")
        XCTAssertGreaterThanOrEqual(aboutRect.minY, contentRect.minY - 1.0, "Settings bottom About card clipped!")

        // PasswordBook inline edit row 34pt
        let vm = PasswordBookViewModel(store: pbStore)
        vm.beginEdit(entry)
        let pbWin = NSWindow(contentViewController: NSHostingController(rootView: PasswordBookCard(viewModel: vm).padding(14).frame(width: 792)))
        pbWin.isReleasedWhenClosed = false
        pbWin.setContentSize(NSSize(width: 792, height: 280))
        pbWin.orderFront(nil)
        defer { pbWin.close() }
        pumpLayout(pbWin, duration: 0.25)
        try assertSameRowGeom(["settings.pb.editField", "settings.pb.editSave", "settings.pb.editCancel"], in: pbWin, expectedHeight: 34, label: "SettingsPBEdit")

        // 3. CreateView
        let sampleFile = root.appendingPathComponent("sample.txt")
        try Data("hello".utf8).write(to: sampleFile)
        let createModel = CreateModel(inputs: [sampleFile], in: model)
        let createWin = NSWindow(contentViewController: NSHostingController(rootView: CreateView(model: createModel) {}.environment(model)))
        createWin.isReleasedWhenClosed = false
        createWin.setContentSize(NSSize(width: 740, height: 600))
        createWin.orderFront(nil)
        defer { createWin.close() }
        pumpLayout(createWin, duration: 0.25)
        try assertSameRowGeom(["create.cancelButton", "create.createButton"], in: createWin, expectedHeight: 34, label: "CreateButtons")
        try assertSameRowGeom(["create.nameField"], in: createWin, expectedHeight: 34, label: "CreateNameField")

        // 4. QueueView (unified destination bar + locked row)
        let encFile = root.appendingPathComponent("queue-secret.txt")
        try Data("secret".utf8).write(to: encFile)
        var encReq = CreationRequest(folder: root, name: "QueueLocked", format: .sevenZip, inputs: [encFile])
        encReq.password = SecurePassword("queue-pass")
        encReq.encryptFileNames = true
        let lockedArchive = try await model.engine.create(encReq).archives[0]
        let queue = ExtractionQueue(urls: [lockedArchive], in: model, destination: .into(root))
        queue.start()
        try await settle { queue.hasLockedItems }
        let queueWin = NSWindow(contentViewController: NSHostingController(rootView: QueueView(queue: queue) {}.environment(model)))
        queueWin.isReleasedWhenClosed = false
        queueWin.setContentSize(NSSize(width: 600, height: 500))
        queueWin.orderFront(nil)
        defer { queue.cancel(); queueWin.close() }
        pumpLayout(queueWin, duration: 0.3)
        try assertSameRowGeom(["queue.destSegmented", "queue.destChangeButton"], in: queueWin, expectedHeight: 34, label: "QueueDestBar")
        try assertSameRowGeom(["queue.lockPassword", "queue.lockUnlock", "queue.lockSkip"], in: queueWin, expectedHeight: 34, label: "QueueLockRow")

        // 5. ConflictSheetView (4 buttons)
        let conflict = ConflictDisplay(
            sourceName: "Protocol.pdf", sourceSize: 1024, sourceModified: Date(),
            destination: root.appendingPathComponent("Protocol.pdf"), destinationSize: 512, destinationModified: Date(),
            isDirectory: false
        )
        let conflictWin = NSWindow(contentViewController: NSHostingController(rootView: ConflictSheetView(display: conflict) { _ in }))
        conflictWin.isReleasedWhenClosed = false
        conflictWin.setContentSize(NSSize(width: 476, height: 340))
        conflictWin.orderFront(nil)
        defer { conflictWin.close() }
        pumpLayout(conflictWin, duration: 0.25)
        try assertSameRowGeom(["conflict.cancel", "conflict.skip", "conflict.overwrite", "conflict.keepBoth"], in: conflictWin, expectedHeight: 34, label: "ConflictButtons")

        // 6. OpenPanelAccessoryController same-row alignment
        let accessory = OpenPanelAccessoryController(archiveName: "Demo.zip", selectionEmpty: true, defaultCreateFolder: true, defaultFolderName: "Demo")
        accessory.view.layoutSubtreeIfNeeded()
        let accWin = NSWindow(contentRect: accessory.view.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        accWin.isReleasedWhenClosed = false
        accWin.contentView = accessory.view
        accWin.orderFront(nil)
        defer { accWin.close() }
        pumpLayout(accWin, duration: 0.15)
        let row1DeltaY = abs(screenFrame(of: accessory.createFolderCheckbox, in: accWin).midY - screenFrame(of: accessory.folderNameField, in: accWin).midY)
        let row3DeltaY = abs(screenFrame(of: accessory.revealCheckbox, in: accWin).midY - screenFrame(of: accessory.conflictPopup, in: accWin).midY)
        print("GEOM-01 [OpenPanel] row1Δy=\(row1DeltaY) row3Δy=\(row3DeltaY)")
        XCTAssertLessThanOrEqual(row1DeltaY, 1.0)
        XCTAssertLessThanOrEqual(row3DeltaY, 1.0)
    }

    func testLockViewHidesInspectorAndNormalArchiveHidesBottomPill() async throws {
        let archive = try await makeFixtureArchive()
        let model = AppModel.shared
        model.open(archive)
        try await settle { model.current?.isReady == true }
        let session = try XCTUnwrap(model.current)
        session.showsPreview = true
        let window = try mainWindow()
        window.setContentSize(NSSize(width: 1120, height: 720))
        pumpLayout(window, duration: 0.3)

        XCTAssertNotNil(findView(identifier: "inspector.close", in: window.contentView))
        XCTAssertNil(findView(identifier: "statusBar.safetyPill", in: window.contentView))

        let closeBtn = try XCTUnwrap(findView(identifier: "inspector.close", in: window.contentView))
        let closePt = closeBtn.convert(closeBtn.bounds, to: nil)
        sendClick(at: NSPoint(x: closePt.midX, y: closePt.midY), in: window)
        XCTAssertFalse(session.showsPreview)

        // Encrypted 7z with header encryption hides Inspector behind LockView
        let secret = root.appendingPathComponent("secret.txt")
        try Data("confidential".utf8).write(to: secret)
        var req = CreationRequest(folder: root, name: "EncryptedLock", format: .sevenZip, inputs: [secret])
        req.password = SecurePassword("pass123")
        req.encryptFileNames = true
        let encURL = try await model.engine.create(req).archives[0]
        model.open(encURL)
        try await settle { model.current?.lock != nil }
        model.current?.showsPreview = true
        pumpLayout(window, duration: 0.3)
        XCTAssertNotNil(findView(identifier: "lock.passwordField", in: window.contentView))
        XCTAssertNil(findView(identifier: "inspector.close", in: window.contentView), "Inspector must not render behind LockView")
        try assertSameRowGeom(["lock.cancelButton", "lock.unlockButton"], in: window, expectedHeight: 34, label: "LockButtons")
        try assertSameRowGeom(["lock.passwordField"], in: window, expectedHeight: 34, label: "LockPasswordField")
    }
}
