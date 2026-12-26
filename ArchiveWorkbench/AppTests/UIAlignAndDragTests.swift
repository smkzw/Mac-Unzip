import AppKit
import ApplicationServices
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
        model.toast = nil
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
        if let anchor = findAnchor(identifier: identifier, in: view) {
            return anchor
        }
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
        let capsuleAnchor = try XCTUnwrap(findView(identifier: "toolbar.viewMode", in: root))
        let capsuleRect = capsuleAnchor.convert(capsuleAnchor.bounds, to: nil)
        XCTAssertLessThanOrEqual(abs(capsuleRect.width - 64.0), 1.0, "Unexpected toolbar.viewMode width: \(capsuleRect)")
        XCTAssertLessThanOrEqual(abs(capsuleRect.height - 30.0), 1.0, "Unexpected toolbar.viewMode height: \(capsuleRect)")
        for dx: CGFloat in [1.5, 2.0, 2.5] {
            session.viewMode = .grid
            pumpLayout(window, duration: 0.1)
            sendClick(at: NSPoint(x: capsuleRect.minX + dx, y: capsuleRect.midY), in: window)
            XCTAssertEqual(session.viewMode, .list, "ToolbarSegmented left outer edge missed at dx=\(dx) in \(capsuleRect)")

            session.viewMode = .list
            pumpLayout(window, duration: 0.1)
            sendClick(at: NSPoint(x: capsuleRect.maxX - dx, y: capsuleRect.midY), in: window)
            XCTAssertEqual(session.viewMode, .grid, "ToolbarSegmented right outer edge missed at dx=\(dx) in \(capsuleRect)")
        }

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

        // 2. SettingsView (equal-height top cards, 34pt controls, full visibility of bottom cards without clipping)
        let pbStore = PasswordBookStore(backend: InMemoryPasswordStorageBackend())
        let entry = try pbStore.save(password: "pw-demo", label: "CRO Alpha")
        func assertSettingsLayout(for testModel: AppModel, expectedEntries: Int, label: String) throws {
            XCTAssertEqual(testModel.passwordBook.entries().count, expectedEntries, "\(label) entry count mismatch")
            let settingsWin = NSWindow(contentViewController: NSHostingController(rootView: SettingsView().environment(testModel)))
            settingsWin.isReleasedWhenClosed = false
            settingsWin.setContentSize(SettingsView.defaultSize)
            settingsWin.orderFront(nil)
            defer { settingsWin.close() }

            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let caseLabel = "\(label)-\(appearance.rawValue)"
                settingsWin.appearance = NSAppearance(named: appearance)
                pumpLayout(settingsWin, duration: 0.35)

                let contentView = try XCTUnwrap(settingsWin.contentView, "Missing contentView in \(caseLabel)")
                XCTAssertNotNil(findSubview(of: NSScrollView.self, in: contentView), "SettingsView must retain ScrollView fallback in \(caseLabel)")

                let contentRect = screenFrame(of: contentView, in: settingsWin)
                XCTAssertLessThanOrEqual(abs(contentRect.width - SettingsView.defaultSize.width), 1.0, "\(caseLabel) content width mismatch: \(contentRect.width)")
                XCTAssertLessThanOrEqual(abs(contentRect.height - SettingsView.defaultSize.height), 1.0, "\(caseLabel) content height mismatch: \(contentRect.height)")

                let leftTop = try XCTUnwrap(findView(identifier: "settings.extractionCard", in: contentView))
                let rightTop = try XCTUnwrap(findView(identifier: "settings.rightTopColumn", in: contentView))
                let leftRect = screenFrame(of: leftTop, in: settingsWin)
                let rightRect = screenFrame(of: rightTop, in: settingsWin)
                print("GEOM-01 [\(caseLabel)] topLeft.h=\(leftRect.height) topRight.h=\(rightRect.height)")
                XCTAssertLessThanOrEqual(abs(leftRect.height - rightRect.height), 1.0, "Top settings cards unequal height in \(caseLabel)")
                try assertSameRowGeom(["settings.appearance"], in: settingsWin, expectedHeight: 34, label: "\(caseLabel)-Appearance")
                try assertSameRowGeom(["settings.finder.refresh", "settings.finder.openSystemSettings"], in: settingsWin, expectedHeight: 34, label: "\(caseLabel)-FinderExtension")
                try assertSameRowGeom(["settings.pb.addPassword", "settings.pb.addLabel", "settings.pb.addButton"], in: settingsWin, expectedHeight: 34, label: "\(caseLabel)-PBAdd")

                let cacheRect = screenFrame(of: try XCTUnwrap(findView(identifier: "settings.cacheCard", in: contentView)), in: settingsWin)
                let aboutRect = screenFrame(of: try XCTUnwrap(findView(identifier: "settings.aboutCard", in: contentView)), in: settingsWin)
                let resetRect = screenFrame(of: try XCTUnwrap(findView(identifier: "settings.resetDefaultsButton", in: contentView)), in: settingsWin)
                print("GEOM-01 [\(caseLabel)] content=\(contentRect) cacheMinY=\(cacheRect.minY) aboutMinY=\(aboutRect.minY) resetMinY=\(resetRect.minY) cacheMargin=\(cacheRect.minY - contentRect.minY) aboutMargin=\(aboutRect.minY - contentRect.minY)")

                XCTAssertLessThanOrEqual(abs(cacheRect.minY - aboutRect.minY), 1.0, "Settings bottom cards misaligned in \(caseLabel)")

                XCTAssertGreaterThanOrEqual(cacheRect.minY, contentRect.minY + 8.0, "Settings bottom Cache card lacks bottom margin in \(caseLabel)")
                XCTAssertLessThanOrEqual(cacheRect.maxY, contentRect.maxY + 0.5, "Settings bottom Cache card clipped at top in \(caseLabel)")
                XCTAssertGreaterThanOrEqual(cacheRect.minX, contentRect.minX - 0.5, "Settings bottom Cache card clipped at left in \(caseLabel)")
                XCTAssertLessThanOrEqual(cacheRect.maxX, contentRect.maxX + 0.5, "Settings bottom Cache card clipped at right in \(caseLabel)")

                XCTAssertGreaterThanOrEqual(aboutRect.minY, contentRect.minY + 8.0, "Settings bottom About card lacks bottom margin in \(caseLabel)")
                XCTAssertLessThanOrEqual(aboutRect.maxY, contentRect.maxY + 0.5, "Settings bottom About card clipped at top in \(caseLabel)")
                XCTAssertGreaterThanOrEqual(aboutRect.minX, contentRect.minX - 0.5, "Settings bottom About card clipped at left in \(caseLabel)")
                XCTAssertLessThanOrEqual(aboutRect.maxX, contentRect.maxX + 0.5, "Settings bottom About card clipped at right in \(caseLabel)")

                XCTAssertGreaterThanOrEqual(resetRect.minY, contentRect.minY + 8.0, "Settings reset defaults button lacks bottom margin in \(caseLabel)")
                XCTAssertLessThanOrEqual(resetRect.maxY, contentRect.maxY + 0.5, "Settings reset defaults button clipped at top in \(caseLabel)")
                XCTAssertGreaterThanOrEqual(resetRect.minY, aboutRect.minY - 0.5, "Settings reset defaults button extends below About card in \(caseLabel)")
                XCTAssertLessThanOrEqual(resetRect.maxY, aboutRect.maxY + 0.5, "Settings reset defaults button extends above About card in \(caseLabel)")

                let headingAnchor = try XCTUnwrap(findView(identifier: "settings.defaultAppCard.heading", in: contentView))
                let allBtnAnchor = try XCTUnwrap(findView(identifier: "settings.defaultAppCard.allButton", in: contentView))
                let headingRect = screenFrame(of: headingAnchor, in: settingsWin)
                let allBtnRect = screenFrame(of: allBtnAnchor, in: settingsWin)
                let currentHeading = L("双击压缩包时用 Mac 解霸 打开")
                let currentHeadingWidth = NSHostingView(
                    rootView: Text(currentHeading).font(Theme.cardTitle).fixedSize(horizontal: true, vertical: false)
                ).fittingSize.width
                XCTAssertGreaterThanOrEqual(headingRect.width, currentHeadingWidth - 1.0, "Default app card heading truncated in \(caseLabel): \(headingRect.width) < \(currentHeadingWidth)")
                XCTAssertLessThanOrEqual(headingRect.maxX, allBtnRect.minX - 6.0, "Default app card heading crowds All button in \(caseLabel)")

                let enPath = try XCTUnwrap(Bundle.main.path(forResource: "en", ofType: "lproj"), "Missing en.lproj in app bundle")
                let enBundle = try XCTUnwrap(Bundle(path: enPath))
                let enHeading = enBundle.localizedString(forKey: "双击压缩包时用 Mac 解霸 打开", value: nil, table: nil)
                XCTAssertEqual(enHeading, "Open Archives with MacUnzip")
                let enHeadingWidth = NSHostingView(
                    rootView: Text(enHeading).font(Theme.cardTitle).fixedSize(horizontal: true, vertical: false)
                ).fittingSize.width
                let availableHeadingWidth = allBtnRect.minX - headingRect.minX - 8.0
                print("GEOM-01 [\(caseLabel)] defaultAppHeading currentW=\(currentHeadingWidth) enW=\(enHeadingWidth) availableW=\(availableHeadingWidth)")
                XCTAssertLessThanOrEqual(enHeadingWidth, availableHeadingWidth - 20.0, "English default app card heading lacks breathing room in \(caseLabel): \(enHeadingWidth) vs \(availableHeadingWidth)")
            }
        }

        let emptyModel = AppModel(
            engine: ArchiveEngine(configuration: .ephemeral),
            passwordBook: PasswordBookStore(backend: InMemoryPasswordStorageBackend())
        )
        try assertSettingsLayout(for: emptyModel, expectedEntries: 0, label: "Settings-0PB")

        let filledModel = AppModel(
            engine: ArchiveEngine(configuration: .ephemeral),
            passwordBook: PasswordBookStore(backend: InMemoryPasswordStorageBackend())
        )
        for i in 1...3 {
            let saved = try filledModel.passwordBook.save(password: "pw-\(i)", label: "Key \(i)")
            if i == 1 {
                try filledModel.passwordBook.recordHit(id: saved.id, at: Date(timeIntervalSinceNow: -120))
            }
        }
        try assertSettingsLayout(for: filledModel, expectedEntries: 3, label: "Settings-3PB")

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

    // MARK: - Track B Interactive Regressions (P1-1 / P1-2 / P1-3 / P2-2)

    private func findAllSubviews<T: NSView>(of type: T.Type, in view: NSView?) -> [T] {
        guard let view else { return [] }
        var result: [T] = []
        if let match = view as? T { result.append(match) }
        for child in view.subviews {
            result.append(contentsOf: findAllSubviews(of: type, in: child))
        }
        return result
    }

    private func makePythonZip(name: String, entries: [(String, Data)]) throws -> URL {
        let zipURL = root.appendingPathComponent(name)
        let manifest = entries.map { path, data in
            ["path": path, "data": data.base64EncodedString()]
        }
        let manifestURL = root.appendingPathComponent("manifest-\(UUID().uuidString).json")
        try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)
        defer { try? FileManager.default.removeItem(at: manifestURL) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", """
        import base64, json, sys, zipfile
        items = json.loads(open(sys.argv[2], "r", encoding="utf-8").read())
        with zipfile.ZipFile(sys.argv[1], "w") as z:
            for item in items:
                z.writestr(item["path"], base64.b64decode(item["data"]))
        """, zipURL.path, manifestURL.path]
        let stderr = Pipe()
        process.standardError = stderr
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let text = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            XCTFail("Failed to create python zip \(name): \(text)")
        }
        return zipURL
    }

    private func sendDrag(from start: NSPoint, to end: NSPoint, in window: NSWindow) {
        let mid = NSPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        if let down = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: start,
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
        for point in [mid, end] {
            if let drag = NSEvent.mouseEvent(
                with: .leftMouseDragged,
                location: point,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1
            ) {
                window.sendEvent(drag)
            }
        }
        if let up = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: end,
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

    private func sendKey(
        keyCode: UInt16,
        characters: String = "\u{1B}",
        modifiers: NSEvent.ModifierFlags = [],
        in window: NSWindow
    ) {
        if let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ) {
            window.sendEvent(event)
        }
        pumpLayout(window, duration: 0.15)
    }

    private func windowRect(of view: NSView) -> NSRect {
        view.convert(view.bounds, to: nil)
    }

    private func center(of view: NSView) -> NSPoint {
        let rect = windowRect(of: view)
        return NSPoint(x: rect.midX, y: rect.midY)
    }

    func testGalleryBlankSpaceAndGapClicksClearSelectionInSingleAndMultiRow() async throws {
        let model = AppModel.shared
        let window = try mainWindow()
        window.setContentSize(NSSize(width: 1000, height: 560))

        // Single-row (4 icons) with Inspector open so all 4 sit on one row with large blank space below.
        let singleZip = try makePythonZip(
            name: "gallery-single-row.zip",
            entries: (1...4).map { ("file\($0).txt", Data("item-\($0)".utf8)) }
        )
        model.open(singleZip)
        try await settle { model.current?.isReady == true && model.current?.rows.count == 4 }
        let singleSession = try XCTUnwrap(model.current)
        singleSession.viewMode = .grid
        singleSession.showsPreview = true
        pumpLayout(window, duration: 0.35)

        let bgSingle = try XCTUnwrap(findSubview(of: GalleryBackgroundView.self, in: window.contentView))
        let bgSingleRect = windowRect(of: bgSingle)
        let singleCellsByID = Dictionary(uniqueKeysWithValues: findAllSubviews(of: GalleryDragSourceView.self, in: window.contentView).compactMap { view in
            view.row.map { ($0.id, view) }
        })
        XCTAssertEqual(singleCellsByID.count, 4)
        let singleOrdered = singleSession.rows.compactMap { singleCellsByID[$0.id] }
        XCTAssertEqual(singleOrdered.count, 4)

        let singleRects = singleOrdered.map { windowRect(of: $0) }
        let lowestCellMinY = try XCTUnwrap(singleRects.map(\.minY).min())
        let highestCellMaxY = try XCTUnwrap(singleRects.map(\.maxY).max())
        XCTAssertGreaterThan(lowestCellMinY - bgSingleRect.minY, 100, "Expected large blank space below single icon row")

        // Positive control: click second icon.
        sendClick(at: center(of: singleOrdered[1]), in: window)
        XCTAssertEqual(singleSession.selection, [singleSession.rows[1].id])

        // Lower blank area clears selection.
        let lowerBlank = NSPoint(x: bgSingleRect.midX, y: (bgSingleRect.minY + lowestCellMinY) / 2)
        sendClick(at: lowerBlank, in: window)
        XCTAssertTrue(singleSession.selection.isEmpty)

        // Horizontal gap between first and second icon clears selection.
        sendClick(at: center(of: singleOrdered[0]), in: window)
        XCTAssertEqual(singleSession.selection, [singleSession.rows[0].id])
        let horizontalGap = NSPoint(
            x: (singleRects[0].maxX + singleRects[1].minX) / 2,
            y: singleRects[0].midY
        )
        sendClick(at: horizontalGap, in: window)
        XCTAssertTrue(singleSession.selection.isEmpty)

        // Top padding clears selection.
        sendClick(at: center(of: singleOrdered[2]), in: window)
        XCTAssertEqual(singleSession.selection, [singleSession.rows[2].id])
        let topPadding = NSPoint(x: singleRects[2].midX, y: (highestCellMaxY + bgSingleRect.maxY) / 2)
        sendClick(at: topPadding, in: window)
        XCTAssertTrue(singleSession.selection.isEmpty)

        // Dragging >= 4pt in blank space must not clear selection.
        sendClick(at: center(of: singleOrdered[1]), in: window)
        XCTAssertEqual(singleSession.selection, [singleSession.rows[1].id])
        sendDrag(from: lowerBlank, to: NSPoint(x: lowerBlank.x + 24, y: lowerBlank.y - 12), in: window)
        XCTAssertEqual(singleSession.selection, [singleSession.rows[1].id])

        // Explicit blank-space clear releases P0-1 filtered-selection guard back to .all.
        singleSession.select(singleSession.rows[0].id)
        singleSession.searchText = "file2.txt"
        try await settle { singleSession.isSearching && singleSession.rows.count == 1 }
        XCTAssertEqual(singleSession.extractionScope, .selected([]))
        pumpLayout(window, duration: 0.25)
        let bgFiltered = try XCTUnwrap(findSubview(of: GalleryBackgroundView.self, in: window.contentView))
        let bgFilteredRect = windowRect(of: bgFiltered)
        sendClick(at: NSPoint(x: bgFilteredRect.midX, y: bgFilteredRect.minY + 40), in: window)
        XCTAssertEqual(singleSession.extractionScope, .all)

        model.close(singleSession)

        // Multi-row (12 icons) verifies vertical and horizontal gaps between rows/cells clear selection.
        let multiZip = try makePythonZip(
            name: "gallery-multi-row.zip",
            entries: (1...12).map { (String(format: "item-%02d.txt", $0), Data("m-\($0)".utf8)) }
        )
        model.open(multiZip)
        try await settle { model.current?.isReady == true && model.current?.rows.count == 12 }
        let multiSession = try XCTUnwrap(model.current)
        multiSession.viewMode = .grid
        multiSession.showsPreview = true
        pumpLayout(window, duration: 0.35)

        let multiCells = findAllSubviews(of: GalleryDragSourceView.self, in: window.contentView)
            .compactMap { view -> (Int, GalleryDragSourceView, NSRect)? in
                guard let id = view.row?.id else { return nil }
                return (id, view, windowRect(of: view))
            }
            .sorted { lhs, rhs in
                if abs(lhs.2.midY - rhs.2.midY) > 10 { return lhs.2.midY > rhs.2.midY }
                return lhs.2.minX < rhs.2.minX
            }
        XCTAssertGreaterThanOrEqual(multiCells.count, 8)
        let firstRowY = multiCells[0].2.midY
        let row1 = multiCells.filter { abs($0.2.midY - firstRowY) <= 10 }
        let row2Cells = multiCells.filter { firstRowY - $0.2.midY > 10 }
        XCTAssertGreaterThanOrEqual(row1.count, 2)
        XCTAssertGreaterThanOrEqual(row2Cells.count, 2)
        let secondRowY = row2Cells[0].2.midY
        let row2 = row2Cells.filter { abs($0.2.midY - secondRowY) <= 10 }
        XCTAssertGreaterThanOrEqual(row2.count, 2)

        // Vertical gap between row 1 and row 2.
        sendClick(at: center(of: row1[0].1), in: window)
        XCTAssertEqual(multiSession.selection, [row1[0].0])
        let verticalGap = NSPoint(
            x: row1[0].2.midX,
            y: (row1[0].2.minY + row2[0].2.maxY) / 2
        )
        sendClick(at: verticalGap, in: window)
        XCTAssertTrue(multiSession.selection.isEmpty)

        // Horizontal gap between adjacent cells in row 2.
        sendClick(at: center(of: row2[0].1), in: window)
        XCTAssertEqual(multiSession.selection, [row2[0].0])
        let row2Gap = NSPoint(
            x: (row2[0].2.maxX + row2[1].2.minX) / 2,
            y: row2[0].2.midY
        )
        sendClick(at: row2Gap, in: window)
        XCTAssertTrue(multiSession.selection.isEmpty)
    }

    func testGalleryRightClickReselectUpdatesArrowAndShiftArrowNavigation() async throws {
        let zip = try makePythonZip(
            name: "gallery-right-click.zip",
            entries: (1...4).map { ("doc\($0).txt", Data("d-\($0)".utf8)) }
        )
        let model = AppModel.shared
        model.open(zip)
        try await settle { model.current?.isReady == true && model.current?.rows.count == 4 }
        let session = try XCTUnwrap(model.current)
        session.viewMode = .grid
        session.showsPreview = true

        let window = try mainWindow()
        window.setContentSize(NSSize(width: 1000, height: 560))
        pumpLayout(window, duration: 0.35)

        let rows = session.rows
        XCTAssertEqual(rows.count, 4)
        let cellsByID = Dictionary(uniqueKeysWithValues: findAllSubviews(of: GalleryDragSourceView.self, in: window.contentView).compactMap { view in
            view.row.map { ($0.id, view) }
        })
        let cell0 = try XCTUnwrap(cellsByID[rows[0].id])
        let cell2 = try XCTUnwrap(cellsByID[rows[2].id])
        let cell3 = try XCTUnwrap(cellsByID[rows[3].id])

        // Select 4th item by clicking it.
        sendClick(at: center(of: cell3), in: window)
        XCTAssertEqual(session.selection, [rows[3].id])
        XCTAssertEqual(session.lastVisibleID, rows[3].id)

        // Right-click unselected 1st item -> reselects item 0 and syncs lastVisibleID + anchor.
        let rightDown = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown,
            location: center(of: cell0),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 1
        ))
        XCTAssertNotNil(cell0.menu(for: rightDown))
        XCTAssertEqual(session.selection, [rows[0].id])
        XCTAssertEqual(session.lastVisibleID, rows[0].id)
        XCTAssertEqual(session.selectionAnchorID, rows[0].id)

        // Real window key events: Right -> item 1, Shift+Right -> [1, 2], Shift+Right -> [1, 2, 3].
        sendKey(keyCode: 124, characters: "\u{F703}", modifiers: [], in: window)
        XCTAssertEqual(session.selection, [rows[1].id])
        sendKey(keyCode: 124, characters: "\u{F703}", modifiers: [.shift], in: window)
        XCTAssertEqual(session.selection, [rows[1].id, rows[2].id])
        sendKey(keyCode: 124, characters: "\u{F703}", modifiers: [.shift], in: window)
        XCTAssertEqual(session.selection, [rows[1].id, rows[2].id, rows[3].id])

        // Right-clicking an already-selected item preserves multi-selection.
        let rightDownSelected = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown,
            location: center(of: cell2),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 3,
            clickCount: 1,
            pressure: 1
        ))
        XCTAssertNotNil(cell2.menu(for: rightDownSelected))
        XCTAssertEqual(session.selection, [rows[1].id, rows[2].id, rows[3].id])

        // Fallback safety: stale lastVisibleID outside selection falls back to visible selection.
        session.select(rows[3].id)
        session.selection = [rows[0].id]
        XCTAssertEqual(session.lastVisibleID, rows[3].id)
        XCTAssertTrue(cell3.handleKey(keyCode: 124, modifiers: []))
        XCTAssertEqual(session.selection, [rows[1].id])
        XCTAssertTrue(cell3.handleKey(keyCode: 124, modifiers: [.shift]))
        XCTAssertEqual(session.selection, [rows[1].id, rows[2].id])
    }

    func testBrowseEscapeClosesInspectorPreservingSelectionAcrossListAndGrid() async throws {
        let zip = try makePythonZip(
            name: "browse-escape.zip",
            entries: [
                ("alpha.txt", Data("alpha".utf8)),
                ("beta.txt", Data("beta".utf8)),
                ("../escape.txt", Data("unsafe".utf8)),
            ]
        )
        let model = AppModel.shared
        model.open(zip)
        try await settle { model.current?.isReady == true && model.current?.safetySummary != nil && model.current?.rows.count == 3 }
        let session = try XCTUnwrap(model.current)
        let alphaRow = try XCTUnwrap(session.rows.first { $0.name == "alpha.txt" })

        let window = try mainWindow()
        window.setContentSize(NSSize(width: 1120, height: 720))

        for mode in [ViewMode.list, ViewMode.grid] {
            session.viewMode = mode
            session.searchText = ""
            try await settle { !session.isSearching && session.rows.count == 3 }
            session.showsPreview = true
            session.isRiskPopoverPresented = false
            session.select(alphaRow.id)
            pumpLayout(window, duration: 0.3)

            func focusBrowseControl() throws -> NSView {
                let control: NSView
                if mode == .list {
                    control = try XCTUnwrap(findSubview(of: EntryTableRepresentable.EntryTable.self, in: window.contentView))
                } else {
                    let cells = findAllSubviews(of: GalleryDragSourceView.self, in: window.contentView)
                    control = try XCTUnwrap(cells.first { $0.row?.id == alphaRow.id })
                }
                XCTAssertTrue(window.makeFirstResponder(control), "Failed to focus browse control in \(mode)")
                return control
            }

            let control = try focusBrowseControl()
            XCTAssertTrue(window.firstResponder === control)

            // Modified Cmd+Esc does not close inspector or clear selection.
            sendKey(keyCode: 53, modifiers: [.command], in: window)
            XCTAssertTrue(session.showsPreview, "\(mode): Cmd+Esc closed inspector")
            XCTAssertEqual(session.selection, [alphaRow.id], "\(mode): Cmd+Esc cleared selection")

            // Risk popover has highest priority over search/inspector/selection.
            session.isRiskPopoverPresented = true
            pumpLayout(window, duration: 0.15)
            _ = try focusBrowseControl()
            sendKey(keyCode: 53, in: window)
            XCTAssertFalse(session.isRiskPopoverPresented, "\(mode): Esc did not dismiss risk popover")
            XCTAssertTrue(session.showsPreview, "\(mode): Esc dismissing popover must keep inspector open")
            XCTAssertEqual(session.selection, [alphaRow.id], "\(mode): Esc dismissing popover must keep selection")

            // Search query clears before inspector closes.
            session.searchText = "alpha"
            try await settle { session.isSearching && session.rows.count == 1 }
            pumpLayout(window, duration: 0.2)
            _ = try focusBrowseControl()
            sendKey(keyCode: 53, in: window)
            XCTAssertEqual(session.searchText, "", "\(mode): Esc did not clear search query")
            XCTAssertTrue(session.showsPreview, "\(mode): Esc clearing search must keep inspector open")
            try await settle { !session.isSearching && session.rows.count == 3 }
            pumpLayout(window, duration: 0.2)

            // Inspector open + no search + selection -> first Esc closes inspector and preserves selection.
            session.select(alphaRow.id)
            pumpLayout(window, duration: 0.15)
            _ = try focusBrowseControl()
            sendKey(keyCode: 53, in: window)
            XCTAssertFalse(session.showsPreview, "\(mode): first Esc did not close inspector")
            XCTAssertEqual(session.selection, [alphaRow.id], "\(mode): first Esc must preserve selection")

            // Inspector closed -> second Esc clears selection.
            _ = try focusBrowseControl()
            sendKey(keyCode: 53, in: window)
            XCTAssertTrue(session.selection.isEmpty, "\(mode): second Esc did not clear selection")
            if mode == .list, let table = findSubview(of: EntryTableRepresentable.EntryTable.self, in: window.contentView) {
                XCTAssertTrue(table.selectedRowIndexes.isEmpty)
            }
        }

        // Modal prompt guard prevents handleBrowseEscape from modifying state.
        session.showsPreview = true
        session.select(alphaRow.id)
        session.searchText = "alpha"
        model.prompt = .create(CreateModel(inputs: [], in: model))
        XCTAssertFalse(session.handleBrowseEscape())
        XCTAssertTrue(session.showsPreview)
        XCTAssertEqual(session.selection, [alphaRow.id])
        XCTAssertEqual(session.searchText, "alpha")
        model.prompt = nil
        session.searchText = ""
        try await settle { !session.isSearching }

        // Password lock guard prevents handleBrowseEscape from modifying state.
        let secret = root.appendingPathComponent("esc-lock.txt")
        try Data("secret".utf8).write(to: secret)
        var req = CreationRequest(folder: root, name: "EscapeLocked", format: .sevenZip, inputs: [secret])
        req.password = SecurePassword("pw-esc")
        req.encryptFileNames = true
        let lockedURL = try await model.engine.create(req).archives[0]
        model.open(lockedURL)
        try await settle { model.current?.lock != nil }
        let lockedSession = try XCTUnwrap(model.current)
        lockedSession.showsPreview = true
        XCTAssertFalse(lockedSession.handleBrowseEscape())
        XCTAssertTrue(lockedSession.showsPreview)
    }

    private actor ConflictGate {
        private var entered = false
        private var enteredWaiter: CheckedContinuation<Void, Never>?
        private var decisionWaiter: CheckedContinuation<ConflictDecision, Never>?

        func waitForConflict() async -> ConflictDecision {
            entered = true
            enteredWaiter?.resume()
            enteredWaiter = nil
            return await withCheckedContinuation { continuation in
                decisionWaiter = continuation
            }
        }

        func waitUntilEntered() async {
            if entered { return }
            await withCheckedContinuation { continuation in
                enteredWaiter = continuation
            }
        }

        func resolve(_ decision: ConflictDecision) {
            decisionWaiter?.resume(returning: decision)
            decisionWaiter = nil
        }
    }

    func testDirectoryInspectorExtractButtonDisabledWhileBusy() async throws {
        let archive = try await makeFixtureArchive()
        let model = AppModel.shared
        model.open(archive)
        try await settle { model.current?.isReady == true && !(model.current?.rows.isEmpty ?? true) }
        let session = try XCTUnwrap(model.current)
        let folderRow = try XCTUnwrap(session.rows.first { $0.isDirectory })
        session.viewMode = .list
        session.inspectorTab = .preview
        session.showsPreview = true
        session.select(folderRow.id)

        let window = try mainWindow()
        window.setContentSize(NSSize(width: 1120, height: 720))
        pumpLayout(window, duration: 0.35)

        let enabledAnchor = try XCTUnwrap(findView(identifier: "preview.directoryExtract", in: window.contentView))
        XCTAssertEqual(enabledAnchor.accessibilityValue() as? String, "enabled")

        let destination = root.appendingPathComponent("busy-dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data("existing".utf8).write(to: destination.appendingPathComponent("Overview.pdf"))

        let gate = ConflictGate()
        let overrides = ExtractionOverrides(
            folderPolicy: .extractLoose,
            conflictPolicy: .ask { _ in await gate.waitForConflict() },
            revealAfterExtraction: false
        )
        session.extract(scope: .all, to: .folder(destination), overrides: overrides)
        defer {
            Task { await gate.resolve(.cancel) }
            session.cancel()
        }

        await gate.waitUntilEntered()
        try await settle { session.busy && !session.canOperate }
        pumpLayout(window, duration: 0.25)

        let disabledAnchor = try XCTUnwrap(findView(identifier: "preview.directoryExtract", in: window.contentView))
        XCTAssertEqual(disabledAnchor.accessibilityValue() as? String, "disabled")

        await gate.resolve(.cancel)
        try await settle { !session.busy && session.canOperate }
        pumpLayout(window, duration: 0.25)

        let reenabledAnchor = try XCTUnwrap(findView(identifier: "preview.directoryExtract", in: window.contentView))
        XCTAssertEqual(reenabledAnchor.accessibilityValue() as? String, "enabled")
    }

    // MARK: - Phase 2B UX-02 & Focus & Queue Regressions

    private func assertNoBadSeparators(in menu: NSMenu, label: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(menu.items.first?.isSeparatorItem == true, "\(label): leading separator", file: file, line: line)
        XCTAssertFalse(menu.items.last?.isSeparatorItem == true, "\(label): trailing separator", file: file, line: line)
        for index in 1..<menu.items.count {
            XCTAssertFalse(menu.items[index - 1].isSeparatorItem && menu.items[index].isSeparatorItem,
                           "\(label): consecutive separators at \(index)", file: file, line: line)
        }
    }

    private func makeRiskWithSymlinkZip() throws -> URL {
        let zipURL = root.appendingPathComponent("risk-symlink.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", """
        import stat, sys, zipfile
        with zipfile.ZipFile(sys.argv[1], 'w') as z:
            z.writestr('safe.txt', b'hello world')
            z.writestr('../escape.txt', b'bad')
            s = zipfile.ZipInfo('ext_link')
            s.create_system = 3
            s.external_attr = (stat.S_IFLNK | 0o777) << 16
            z.writestr(s, b'../../outside')
        """, zipURL.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return zipURL
    }

    func testContextMenuQuickLookPureSpaceAndBlankRightClickClearsSelection() async throws {
        let archive = try await makeFixtureArchive()
        let model = AppModel.shared
        model.open(archive)
        try await settle { model.current?.isReady == true && (model.current?.rows.count ?? 0) >= 2 }
        let session = try XCTUnwrap(model.current)
        let fileRow = try XCTUnwrap(session.rows.first { !$0.isDirectory })
        let window = try mainWindow()
        window.setContentSize(NSSize(width: 1120, height: 720))

        // 1. List view item menu & blank menu
        session.viewMode = .list
        session.select(fileRow.id)
        pumpLayout(window, duration: 0.3)

        let table = try XCTUnwrap(findSubview(of: EntryTableRepresentable.EntryTable.self, in: window.contentView))
        table.reloadData()
        pumpLayout(window, duration: 0.2)
        guard let fileIndex = session.rows.firstIndex(where: { $0.id == fileRow.id }) else {
            return XCTFail("Missing fileRow index")
        }
        let rowRect = table.rect(ofRow: fileIndex)
        let rowPtInWin = table.convert(NSPoint(x: rowRect.midX, y: rowRect.midY), to: nil)
        let rowRightClick = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: rowPtInWin, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 10, clickCount: 1, pressure: 1
        ))
        let rowMenu = try XCTUnwrap(table.menu(for: rowRightClick))
        assertNoBadSeparators(in: rowMenu, label: "ListRowMenu")
        let qlItem = try XCTUnwrap(rowMenu.items.first { $0.title == L("快速查看") })
        XCTAssertEqual(qlItem.keyEquivalent, " ")
        XCTAssertEqual(qlItem.keyEquivalentModifierMask, [])
        XCTAssertTrue(rowMenu.items.contains { $0.title == L("快速解压到原目录") })
        XCTAssertTrue(rowMenu.items.contains { $0.title == L("拷贝包内路径") })

        // Right-click blank space below rows clears selection and returns blank directory menu
        let blankPtInTable = NSPoint(x: 80, y: table.bounds.maxY - 20)
        XCTAssertEqual(table.row(at: blankPtInTable), -1)
        let blankPtInWin = table.convert(blankPtInTable, to: nil)
        let blankRightClick = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: blankPtInWin, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 11, clickCount: 1, pressure: 1
        ))
        XCTAssertFalse(session.selection.isEmpty)
        let blankMenu = try XCTUnwrap(table.menu(for: blankRightClick))
        XCTAssertTrue(session.selection.isEmpty, "Blank right-click must clear previous selection")
        assertNoBadSeparators(in: blankMenu, label: "ListBlankMenu")
        XCTAssertTrue(blankMenu.items.contains { $0.title == L("全部解压到…") })
        XCTAssertTrue(blankMenu.items.contains { $0.title == L("排序方式") })
        XCTAssertTrue(blankMenu.items.contains { $0.title == L("显示系统文件") })
        XCTAssertTrue(blankMenu.items.contains { $0.title == L("全选") })
        XCTAssertTrue(blankMenu.items.contains { $0.title == L("拷贝压缩包路径") })
        XCTAssertFalse(blankMenu.items.contains { $0.title == L("从压缩包移除…") })

        // 2. Icon grid item menu & blank menu
        session.viewMode = .grid
        session.select(fileRow.id)
        pumpLayout(window, duration: 0.3)

        let cellsByID = Dictionary(uniqueKeysWithValues: findAllSubviews(of: GalleryDragSourceView.self, in: window.contentView).compactMap { view in
            view.row.map { ($0.id, view) }
        })
        let fileCell = try XCTUnwrap(cellsByID[fileRow.id])
        let cellRightClick = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: center(of: fileCell), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 12, clickCount: 1, pressure: 1
        ))
        let galleryMenu = try XCTUnwrap(fileCell.menu(for: cellRightClick))
        assertNoBadSeparators(in: galleryMenu, label: "GalleryItemMenu")
        let galleryQL = try XCTUnwrap(galleryMenu.items.first { $0.title == L("快速查看") })
        XCTAssertEqual(galleryQL.keyEquivalent, " ")
        XCTAssertEqual(galleryQL.keyEquivalentModifierMask, [])

        let bg = try XCTUnwrap(findSubview(of: GalleryBackgroundView.self, in: window.contentView))
        let bgRightClick = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: center(of: bg), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 13, clickCount: 1, pressure: 1
        ))
        let galleryBlankMenu = try XCTUnwrap(bg.menu(for: bgRightClick))
        XCTAssertTrue(session.selection.isEmpty, "Gallery blank right-click must clear previous selection")
        assertNoBadSeparators(in: galleryBlankMenu, label: "GalleryBlankMenu")
        XCTAssertTrue(galleryBlankMenu.items.contains { $0.title == L("全部解压到…") })
        XCTAssertTrue(galleryBlankMenu.items.contains { $0.title == L("排序方式") })
    }

    func testUnsafeAndExternalSymlinkContextMenuAndSplitCTAAndInfoCount() async throws {
        let zipURL = try makeRiskWithSymlinkZip()
        let model = AppModel.shared
        model.open(zipURL)
        try await settle { model.current?.isReady == true && model.current?.safetySummary != nil }
        let session = try XCTUnwrap(model.current)
        let info = try XCTUnwrap(session.info)
        XCTAssertEqual(info.entries.count, 3, "Expected safe + unsafe + external symlink entries")

        let safeRow = try XCTUnwrap(session.rows.first { $0.name == "safe.txt" })
        let unsafeRow = try XCTUnwrap(session.rows.first { $0.isUnsafe })
        let symlinkRow = try XCTUnwrap(session.rows.first { $0.isExternalSymlink })

        // Unsafe-only selection hides Open / Quick Look / Extract and disables primary CTA
        let unsafeMenu = try XCTUnwrap(ArchiveContextMenuBuilder.itemMenu(for: session, ids: [unsafeRow.id]))
        assertNoBadSeparators(in: unsafeMenu, label: "UnsafeMenu")
        XCTAssertFalse(unsafeMenu.items.contains { $0.title == L("打开") || $0.title == L("打开（临时副本）") })
        XCTAssertFalse(unsafeMenu.items.contains { $0.title == L("快速查看") })
        XCTAssertFalse(unsafeMenu.items.contains { $0.title == L("解压到…") || $0.title == L("快速解压到原目录") })
        XCTAssertTrue(unsafeMenu.items.contains { $0.title == L("拷贝包内路径") })
        session.selection = [unsafeRow.id]
        XCTAssertFalse(session.canExtractCurrentScope)

        // External symlink-only selection hides Open / Quick Look / Extract and disables primary CTA
        let linkMenu = try XCTUnwrap(ArchiveContextMenuBuilder.itemMenu(for: session, ids: [symlinkRow.id]))
        assertNoBadSeparators(in: linkMenu, label: "ExternalSymlinkMenu")
        XCTAssertFalse(linkMenu.items.contains { $0.title == L("打开") || $0.title == L("打开（临时副本）") })
        XCTAssertFalse(linkMenu.items.contains { $0.title == L("快速查看") })
        XCTAssertFalse(linkMenu.items.contains { $0.title == L("解压到…") || $0.title == L("快速解压到原目录") })
        XCTAssertTrue(linkMenu.items.contains { $0.title == L("拷贝包内路径") })
        if let entry = session.entry(symlinkRow.id), let target = entry.linkTarget, !target.isEmpty {
            XCTAssertTrue(linkMenu.items.contains { $0.title == L("拷贝链接目标") })
        }
        session.selection = [symlinkRow.id]
        XCTAssertFalse(session.canExtractCurrentScope)

        // Mixed selection including a safe file re-enables extract
        session.selection = [unsafeRow.id, safeRow.id]
        XCTAssertTrue(session.canExtractCurrentScope)
        let mixedMenu = try XCTUnwrap(ArchiveContextMenuBuilder.itemMenu(for: session, ids: [unsafeRow.id, safeRow.id]))
        XCTAssertTrue(mixedMenu.items.contains { $0.title == L("解压选中项到…") })
    }

    func testEntryTableFocusSwitchRefreshesSelectionRows() async throws {
        let archive = try await makeFixtureArchive()
        let model = AppModel.shared
        model.open(archive)
        try await settle { model.current?.isReady == true && (model.current?.rows.count ?? 0) >= 2 }
        let session = try XCTUnwrap(model.current)
        session.viewMode = .list
        session.select(session.rows[0].id)

        let window = try mainWindow()
        window.makeKeyAndOrderFront(nil)
        pumpLayout(window, duration: 0.25)

        let table = try XCTUnwrap(findSubview(of: EntryTableRepresentable.EntryTable.self, in: window.contentView))
        let before = table.focusRefreshCount
        XCTAssertTrue(window.makeFirstResponder(table))
        let afterBecome = table.focusRefreshCount
        XCTAssertGreaterThan(afterBecome, before)
        XCTAssertTrue(window.makeFirstResponder(nil))
        XCTAssertGreaterThan(table.focusRefreshCount, afterBecome)
    }

    func testExtractionQueueRetryAndRemoveByJobID() async throws {
        let good = root.appendingPathComponent("q-good.txt")
        try Data("ok".utf8).write(to: good)
        let model = AppModel.shared
        let archiveA = try await model.engine.create(CreationRequest(folder: root, name: "QA", format: .zip, inputs: [good])).archives[0]
        let missing = root.appendingPathComponent("missing.zip")

        // Pre-start remove by job.id
        let preQueue = ExtractionQueue(urls: [archiveA, missing], in: model, destination: .besideArchive)
        let firstID = preQueue.jobs[0].id
        let secondID = preQueue.jobs[1].id
        let idxToRemove = try XCTUnwrap(preQueue.jobs.firstIndex { $0.id == firstID })
        preQueue.remove(at: idxToRemove)
        XCTAssertEqual(preQueue.jobs.map(\.id), [secondID])

        // Failure then retry by job.id
        preQueue.start()
        try await settle { !preQueue.isRunning }
        if case .failed = preQueue.jobs[0].state {
            // expected
        } else {
            return XCTFail("Expected failed state for missing archive, got \(preQueue.jobs[0].state)")
        }
        let retryIdx = try XCTUnwrap(preQueue.jobs.firstIndex { $0.id == secondID })
        preQueue.retry(at: retryIdx)
        try await settle { !preQueue.isRunning }
        if case .failed = preQueue.jobs[0].state {
            XCTAssertEqual(preQueue.jobs[0].attempts, 0)
        } else {
            XCTFail("Expected failed again after retrying missing archive")
        }
    }

    func testQueueRowLongPathPreservesPrefixLabel() async throws {
        let model = AppModel.shared
        let deepDir = root
            .appendingPathComponent("clinical_study_2026_archive_workspace", isDirectory: true)
            .appendingPathComponent("phase3_submissions", isDirectory: true)
            .appendingPathComponent("site_042_records", isDirectory: true)
            .appendingPathComponent("very_long_batch_extraction_destination_folder", isDirectory: true)
            .appendingPathComponent("nested_output_directory", isDirectory: true)
        try FileManager.default.createDirectory(at: deepDir, withIntermediateDirectories: true)

        let sourceDir = root.appendingPathComponent("queue_src", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        let payload = sourceDir.appendingPathComponent("payload.txt")
        try Data("long path prefix regression".utf8).write(to: payload)
        let doneArchive = try await model.engine.create(
            CreationRequest(folder: deepDir, name: "done_sample", format: .zip, inputs: [payload])
        ).archives[0]
        var lockedReq = CreationRequest(folder: deepDir, name: "locked_sample", format: .sevenZip, inputs: [payload])
        lockedReq.password = SecurePassword("queue-prefix-pass")
        lockedReq.encryptFileNames = true
        let lockedArchive = try await model.engine.create(lockedReq).archives[0]

        let queue = ExtractionQueue(urls: [doneArchive, lockedArchive], in: model, destination: .besideArchive)
        queue.start()
        try await settle { !queue.isRunning }
        guard case .done = queue.jobs[0].state else {
            return XCTFail("Expected job 0 .done, got \(queue.jobs[0].state)")
        }
        guard case .locked = queue.jobs[1].state else {
            return XCTFail("Expected job 1 .locked, got \(queue.jobs[1].state)")
        }

        let queueWin = NSWindow(contentViewController: NSHostingController(rootView: QueueView(queue: queue) {}.environment(model)))
        queueWin.isReleasedWhenClosed = false
        queueWin.setContentSize(NSSize(width: 600, height: 500))
        queueWin.orderFront(nil)
        defer { queue.cancel(); queueWin.close() }
        pumpLayout(queueWin, duration: 0.35)

        let contentView = try XCTUnwrap(queueWin.contentView)
        let expected: [(ExtractionQueue.Job, String)] = [
            (queue.jobs[0], L("已解压至：")),
            (queue.jobs[1], L("将解压至：")),
        ]
        for (job, expectedPrefix) in expected {
            let prefixAnchor = try XCTUnwrap(findView(identifier: "queue.row.\(job.id.uuidString).prefix", in: contentView))
            let pathAnchor = try XCTUnwrap(findView(identifier: "queue.row.\(job.id.uuidString).path", in: contentView))
            XCTAssertEqual(prefixAnchor.accessibilityValue() as? String, expectedPrefix)

            let prefixRect = screenFrame(of: prefixAnchor, in: queueWin)
            let pathRect = screenFrame(of: pathAnchor, in: queueWin)
            let intrinsicPrefixWidth = NSHostingView(
                rootView: Text(expectedPrefix).font(Theme.caption).fixedSize(horizontal: true, vertical: false)
            ).fittingSize.width
            let abbreviatedPath = try XCTUnwrap(pathAnchor.accessibilityValue() as? String)
            let fullPathWidth = NSHostingView(
                rootView: Text(abbreviatedPath).font(Theme.caption).fixedSize(horizontal: true, vertical: false)
            ).fittingSize.width

            print("P2-2 [\(expectedPrefix)] prefixW=\(prefixRect.width) intrinsicPrefixW=\(intrinsicPrefixWidth) pathW=\(pathRect.width) fullPathW=\(fullPathWidth)")
            XCTAssertGreaterThanOrEqual(prefixRect.width, intrinsicPrefixWidth - 1.0, "Queue prefix truncated for \(expectedPrefix)")
            XCTAssertLessThan(pathRect.width, fullPathWidth - 10.0, "Expected long path to truncate while prefix stays intact")
            XCTAssertLessThanOrEqual(abs(prefixRect.maxX - pathRect.minX), 1.0, "Queue prefix and path gap unexpected")
            XCTAssertLessThanOrEqual(abs(prefixRect.midY - pathRect.midY), 1.0, "Queue prefix and path vertically misaligned")
        }

        let enPath = try XCTUnwrap(Bundle.main.path(forResource: "en", ofType: "lproj"), "Missing en.lproj in app bundle")
        let enBundle = try XCTUnwrap(Bundle(path: enPath))
        XCTAssertEqual(enBundle.localizedString(forKey: "已解压至：", value: nil, table: nil), "Extracted to: ")
        XCTAssertEqual(enBundle.localizedString(forKey: "将解压至：", value: nil, table: nil), "Extracts to: ")
    }

    // MARK: - v3.3.1 Track B Regressions (P2-3 AX Labels & P1-1 Finder Extension 5-State UI)

    func testToolbarViewModeAccessibilityLabelsAreDistinctAndHitTestable() async throws {
        let archive = try await makeFixtureArchive()
        let model = AppModel.shared
        model.open(archive)
        try await settle { model.current?.isReady == true }

        let window = try mainWindow()
        window.makeKeyAndOrderFront(nil)
        window.setContentSize(NSSize(width: 1120, height: 720))
        pumpLayout(window, duration: 0.45)

        struct ButtonSnapshot: Sendable {
            let identifier: String
            let description: String
            let help: String
            let hitRole: String
            let hitIdentifier: String
            let hitDescription: String
            let hitHelp: String
        }

        let pid = getpid()
        func attr(_ element: AXUIElement, _ name: String) -> AnyObject? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
        func findGroup(_ element: AXUIElement, targetID: String, depth: Int = 0) -> AXUIElement? {
            guard depth < 14 else { return nil }
            if (attr(element, kAXRoleAttribute) as? String) == "AXGroup",
               (attr(element, kAXIdentifierAttribute) as? String) == targetID {
                return element
            }
            if let children = attr(element, kAXChildrenAttribute) as? [AXUIElement] {
                for child in children {
                    if let found = findGroup(child, targetID: targetID, depth: depth + 1) {
                        return found
                    }
                }
            }
            return nil
        }
        func collectButtons(_ element: AXUIElement, depth: Int = 0) -> [AXUIElement] {
            guard depth < 8 else { return [] }
            var out: [AXUIElement] = []
            if (attr(element, kAXRoleAttribute) as? String) == "AXButton" {
                out.append(element)
            }
            if let children = attr(element, kAXChildrenAttribute) as? [AXUIElement] {
                for child in children {
                    out.append(contentsOf: collectButtons(child, depth: depth + 1))
                }
            }
            return out
        }

        let snapshots: [ButtonSnapshot]? = {
            let axApp = AXUIElementCreateApplication(pid)
            guard let windows = attr(axApp, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
            for win in windows {
                guard let group = findGroup(win, targetID: "toolbar.viewMode") else { continue }
                let buttons = collectButtons(group)
                guard buttons.count == 2 else { continue }
                return buttons.map { button in
                    var pt = CGPoint.zero
                    var sz = CGSize.zero
                    if let pv = attr(button, kAXPositionAttribute) {
                        AXValueGetValue(pv as! AXValue, .cgPoint, &pt)
                    }
                    if let sv = attr(button, kAXSizeAttribute) {
                        AXValueGetValue(sv as! AXValue, .cgSize, &sz)
                    }
                    var hit: AXUIElement?
                    _ = AXUIElementCopyElementAtPosition(axApp, Float(pt.x + sz.width / 2), Float(pt.y + sz.height / 2), &hit)
                    return ButtonSnapshot(
                        identifier: attr(button, kAXIdentifierAttribute) as? String ?? "",
                        description: attr(button, kAXDescriptionAttribute) as? String ?? "",
                        help: attr(button, kAXHelpAttribute) as? String ?? "",
                        hitRole: hit.flatMap { attr($0, kAXRoleAttribute) as? String } ?? "",
                        hitIdentifier: hit.flatMap { attr($0, kAXIdentifierAttribute) as? String } ?? "",
                        hitDescription: hit.flatMap { attr($0, kAXDescriptionAttribute) as? String } ?? "",
                        hitHelp: hit.flatMap { attr($0, kAXHelpAttribute) as? String } ?? ""
                    )
                }
            }
            return nil
        }()

        let buttons = try XCTUnwrap(snapshots, "Expected AXGroup toolbar.viewMode with 2 AXButton segments (AXIsProcessTrusted=\(AXIsProcessTrusted()))")
        XCTAssertEqual(buttons.count, 2)

        let listBtn = buttons[0]
        let gridBtn = buttons[1]
        XCTAssertEqual(listBtn.identifier, "toolbar.viewMode.list")
        XCTAssertEqual(gridBtn.identifier, "toolbar.viewMode.grid")
        XCTAssertNotEqual(listBtn.identifier, "toolbar.viewMode")
        XCTAssertNotEqual(gridBtn.identifier, "toolbar.viewMode")

        let expectedList = L("列表视图")
        let expectedGrid = L("图标视图")
        XCTAssertNotEqual(listBtn.description, gridBtn.description, "View mode segments must expose distinct AX descriptions")
        XCTAssertEqual(listBtn.description, expectedList)
        XCTAssertEqual(gridBtn.description, expectedGrid)
        XCTAssertEqual(listBtn.help, expectedList)
        XCTAssertEqual(gridBtn.help, expectedGrid)

        XCTAssertEqual(listBtn.hitRole, "AXButton")
        XCTAssertEqual(listBtn.hitIdentifier, "toolbar.viewMode.list")
        XCTAssertEqual(listBtn.hitDescription, expectedList)
        XCTAssertEqual(listBtn.hitHelp, expectedList)

        XCTAssertEqual(gridBtn.hitRole, "AXButton")
        XCTAssertEqual(gridBtn.hitIdentifier, "toolbar.viewMode.grid")
        XCTAssertEqual(gridBtn.hitDescription, expectedGrid)
        XCTAssertEqual(gridBtn.hitHelp, expectedGrid)

        let enPath = try XCTUnwrap(Bundle.main.path(forResource: "en", ofType: "lproj"))
        let enBundle = try XCTUnwrap(Bundle(path: enPath))
        XCTAssertEqual(enBundle.localizedString(forKey: "列表视图", value: nil, table: nil), "List View")
        XCTAssertEqual(enBundle.localizedString(forKey: "图标视图", value: nil, table: nil), "Icon View")
    }

    func testSettingsFinderExtensionFiveStatesAndLayoutNoClipping() async throws {
        let installedApp = URL(fileURLWithPath: "/Applications/MacUnzip.app")
        let tempApp = URL(fileURLWithPath: "/tmp/TempCopy/MacUnzip.app")
        let installedAppex = installedApp.appendingPathComponent("Contents/PlugIns/MacUnzipFinderExtension.appex").path
        let otherAppex = "/tmp/OtherCopy/MacUnzip.app/Contents/PlugIns/MacUnzipFinderExtension.appex"
        let extID = FinderExtensionStatus.extensionID
        let sampleDate = Date(timeIntervalSince1970: 1_798_257_600)

        func makeStatus(
            appURL: URL = installedApp,
            lastRequestAt: Date? = nil,
            checking: Bool = false,
            systemEnabled: Bool = false,
            output: String? = nil
        ) -> FinderExtensionStatus {
            var status = FinderExtensionStatus(appURL: appURL)
            status.lastFinderRequestAt = lastRequestAt
            if !checking {
                status.resolve(systemEnabled: systemEnabled, output: output)
            }
            return status
        }

        let checking = makeStatus(checking: true)
        let checkingPres = FinderExtensionPresentation(status: checking)
        XCTAssertEqual(checking.state, .checking)
        XCTAssertEqual(checkingPres.badgeText, L("正在检查…"))
        XCTAssertEqual(checkingPres.badgeTone, .plain)
        XCTAssertNotEqual(checkingPres.badgeTone, .warn)
        XCTAssertEqual(checkingPres.detailText, L("正在检查 Finder 扩展状态…"))
        XCTAssertFalse(checkingPres.showsLastRequestRow)
        XCTAssertFalse(checkingPres.showsInstallLocationNote)

        let awaiting = makeStatus(output: "+    \(extID)(3.3.0)\tID\t2026-12-26\t\(installedAppex)")
        let awaitingPres = FinderExtensionPresentation(status: awaiting)
        XCTAssertEqual(awaiting.state, .awaitingFirstRequest)
        XCTAssertEqual(awaitingPres.badgeText, L("已启用"))
        XCTAssertEqual(awaitingPres.badgeTone, .ok)
        XCTAssertEqual(awaitingPres.detailText, L("已启用，在 Finder 中右键文件即可直接使用"))
        XCTAssertFalse(awaitingPres.showsLastRequestRow)
        XCTAssertFalse(awaitingPres.showsInstallLocationNote)

        let awaitingOutside = makeStatus(
            appURL: tempApp,
            output: "+    \(extID)(3.3.0)\tID\t2026-12-26\t\(tempApp.path)/Contents/PlugIns/MacUnzipFinderExtension.appex"
        )
        let awaitingOutsidePres = FinderExtensionPresentation(status: awaitingOutside)
        XCTAssertEqual(awaitingOutside.state, .awaitingFirstRequest)
        XCTAssertEqual(awaitingOutsidePres.badgeText, L("已启用"))
        XCTAssertEqual(awaitingOutsidePres.badgeTone, .ok)
        XCTAssertTrue(awaitingOutsidePres.showsInstallLocationNote)

        let enabled = makeStatus(lastRequestAt: sampleDate, systemEnabled: true, output: "+    \(extID)(3.3.0)\tID\t2026-12-26\t\(installedAppex)")
        let enabledPres = FinderExtensionPresentation(status: enabled)
        XCTAssertEqual(enabled.state, .enabled)
        XCTAssertEqual(enabledPres.badgeText, L("已启用"))
        XCTAssertEqual(enabledPres.badgeTone, .ok)
        XCTAssertTrue(enabledPres.showsLastRequestRow)
        XCTAssertEqual(enabledPres.lastRequestTimestamp, Format.date(Int64(sampleDate.timeIntervalSince1970)))
        XCTAssertFalse(enabledPres.showsInstallLocationNote)

        let otherCopy = makeStatus(output: "+    \(extID)(3.3.0)\tID\t2026-12-26\t\(otherAppex)")
        let otherCopyPres = FinderExtensionPresentation(status: otherCopy)
        XCTAssertEqual(otherCopy.state, .otherCopyEnabled)
        XCTAssertEqual(otherCopyPres.badgeText, L("其他副本已启用"))
        XCTAssertEqual(otherCopyPres.badgeTone, .warn)
        XCTAssertEqual(otherCopyPres.detailText, L("当前副本未启用，系统当前启用的是另一份副本"))
        XCTAssertFalse(otherCopyPres.showsLastRequestRow)

        let unavailable = makeStatus(output: nil)
        let unavailablePres = FinderExtensionPresentation(status: unavailable)
        XCTAssertEqual(unavailable.state, .disabled)
        XCTAssertEqual(unavailable.registration, .unavailable)
        XCTAssertEqual(unavailablePres.badgeText, L("状态未确认"))
        XCTAssertEqual(unavailablePres.badgeTone, .plain)
        XCTAssertEqual(unavailablePres.detailText, L("未能确认扩展状态，可在系统设置中核对"))

        for (regName, out) in [
            ("disabled", "-    \(extID)(3.3.0)\tID\t2026-12-26\t\(installedAppex)"),
            ("unselected", "     \(extID)(3.3.0)\tID\t2026-12-26\t\(installedAppex)"),
            ("notRegistered", ""),
        ] {
            let off = makeStatus(output: out)
            let offPres = FinderExtensionPresentation(status: off)
            XCTAssertEqual(off.state, .disabled, regName)
            XCTAssertEqual(offPres.badgeText, L("未启用"), regName)
            XCTAssertEqual(offPres.badgeTone, .warn, regName)
            XCTAssertEqual(offPres.detailText, L("在系统设置中开启后，即可在 Finder 右键使用"), regName)
        }

        // Verify English translations and single-line width budget.
        let enPath = try XCTUnwrap(Bundle.main.path(forResource: "en", ofType: "lproj"))
        let enBundle = try XCTUnwrap(Bundle(path: enPath))
        let enExpectations: [(String, String, Bool)] = [
            ("正在检查…", "Checking…", false),
            ("其他副本已启用", "Enabled Elsewhere", false),
            ("状态未确认", "Status Unavailable", false),
            ("正在检查 Finder 扩展状态…", "Checking Finder extension status…", true),
            ("已启用，在 Finder 中右键文件即可直接使用", "Enabled — right-click files in Finder to use", true),
            ("当前副本未启用，系统当前启用的是另一份副本", "This copy is off; another copy is enabled.", true),
            ("未能确认扩展状态，可在系统设置中核对", "Could not confirm status; check System Settings.", true),
            ("在系统设置中开启后，即可在 Finder 右键使用", "Enable in System Settings to use in Finder.", true),
        ]
        for (zh, en, isDetail) in enExpectations {
            XCTAssertEqual(enBundle.localizedString(forKey: zh, value: nil, table: nil), en)
            if isDetail {
                let width = NSHostingView(
                    rootView: Text(en).font(Theme.caption).fixedSize(horizontal: true, vertical: false)
                ).fittingSize.width
                XCTAssertLessThan(width, 440, "English Finder detail text too wide for single line: \(en) (\(width)pt)")
            }
        }

        // Render all key states at 820x880 with 3 password book entries in Light & Dark.
        let filledModel = AppModel(
            engine: ArchiveEngine(configuration: .ephemeral),
            passwordBook: PasswordBookStore(backend: InMemoryPasswordStorageBackend())
        )
        for i in 1...3 {
            let saved = try filledModel.passwordBook.save(password: "pw-\(i)", label: "Key \(i)")
            if i == 1 {
                try filledModel.passwordBook.recordHit(id: saved.id, at: Date(timeIntervalSinceNow: -120))
            }
        }

        let cases: [(String, FinderExtensionStatus)] = [
            ("checking", checking),
            ("awaitingInstalled", awaiting),
            ("awaitingOutside", awaitingOutside),
            ("enabled", enabled),
            ("otherCopyEnabled", otherCopy),
            ("unavailable", unavailable),
            ("disabled", makeStatus(output: "-    \(extID)(3.3.0)\tID\t2026-12-26\t\(installedAppex)")),
        ]
        for (label, status) in cases {
            let expectedPres = FinderExtensionPresentation(status: status)
            let settingsWin = NSWindow(
                contentViewController: NSHostingController(
                    rootView: SettingsView(finderStatusOverride: status).environment(filledModel)
                )
            )
            settingsWin.isReleasedWhenClosed = false
            settingsWin.setContentSize(SettingsView.defaultSize)
            settingsWin.orderFront(nil)
            defer { settingsWin.close() }

            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let caseLabel = "Finder-\(label)-\(appearance.rawValue)"
                settingsWin.appearance = NSAppearance(named: appearance)
                pumpLayout(settingsWin, duration: 0.25)

                let contentView = try XCTUnwrap(settingsWin.contentView)
                let contentRect = screenFrame(of: contentView, in: settingsWin)
                let badgeAnchor = try XCTUnwrap(findView(identifier: "settings.finder.badge", in: contentView), caseLabel)
                let detailAnchor = try XCTUnwrap(findView(identifier: "settings.finder.detail", in: contentView), caseLabel)
                XCTAssertEqual(badgeAnchor.accessibilityValue() as? String, expectedPres.badgeText, caseLabel)
                XCTAssertEqual(detailAnchor.accessibilityValue() as? String, expectedPres.detailAccessibilityValue, caseLabel)
                let detailRect = screenFrame(of: detailAnchor, in: settingsWin)
                XCTAssertLessThanOrEqual(detailRect.height, 22.0, "\(caseLabel) detail wrapped: h=\(detailRect.height)")

                let installNote = findView(identifier: "settings.finder.installNote", in: contentView)
                XCTAssertEqual(installNote != nil, expectedPres.showsInstallLocationNote, caseLabel)
                try assertSameRowGeom(["settings.finder.refresh", "settings.finder.openSystemSettings"], in: settingsWin, expectedHeight: 34, label: caseLabel)

                let cacheRect = screenFrame(of: try XCTUnwrap(findView(identifier: "settings.cacheCard", in: contentView)), in: settingsWin)
                let aboutRect = screenFrame(of: try XCTUnwrap(findView(identifier: "settings.aboutCard", in: contentView)), in: settingsWin)
                let resetRect = screenFrame(of: try XCTUnwrap(findView(identifier: "settings.resetDefaultsButton", in: contentView)), in: settingsWin)
                XCTAssertGreaterThanOrEqual(cacheRect.minY, contentRect.minY + 8.0, "\(caseLabel) cache clipped")
                XCTAssertGreaterThanOrEqual(aboutRect.minY, contentRect.minY + 8.0, "\(caseLabel) about clipped")
                XCTAssertGreaterThanOrEqual(resetRect.minY, contentRect.minY + 8.0, "\(caseLabel) reset clipped")
                XCTAssertLessThanOrEqual(cacheRect.maxY, contentRect.maxY + 0.5, "\(caseLabel) cache top clipped")
                XCTAssertLessThanOrEqual(aboutRect.maxY, contentRect.maxY + 0.5, "\(caseLabel) about top clipped")
            }
        }

        // End-to-end wiring check with real AppModel.refreshFinderExtensionStatus (no override).
        let previousLastRequest = UserDefaults.standard.object(forKey: FinderExtensionStatus.lastRequestKey)
        defer {
            if let previousLastRequest {
                UserDefaults.standard.set(previousLastRequest, forKey: FinderExtensionStatus.lastRequestKey)
            } else {
                UserDefaults.standard.removeObject(forKey: FinderExtensionStatus.lastRequestKey)
            }
        }
        UserDefaults.standard.removeObject(forKey: FinderExtensionStatus.lastRequestKey)

        let liveModel = AppModel(
            engine: ArchiveEngine(configuration: .ephemeral),
            passwordBook: PasswordBookStore(backend: InMemoryPasswordStorageBackend())
        )
        let semaphore = DispatchSemaphore(value: 0)
        let hostAppex = Bundle.main.bundleURL
            .appendingPathComponent("Contents/PlugIns/MacUnzipFinderExtension.appex").path
        liveModel.refreshFinderExtensionStatus {
            _ = semaphore.wait(timeout: .now() + 2)
            return (false, "+    \(extID)(3.3.0)\tID\t2026-12-26\t\(hostAppex)")
        }

        let liveWin = NSWindow(
            contentViewController: NSHostingController(rootView: SettingsView().environment(liveModel))
        )
        liveWin.isReleasedWhenClosed = false
        liveWin.setContentSize(SettingsView.defaultSize)
        liveWin.orderFront(nil)
        defer {
            semaphore.signal()
            liveWin.close()
        }
        pumpLayout(liveWin, duration: 0.2)
        // Re-trigger delayed query after onAppear triggers default refresh.
        liveModel.refreshFinderExtensionStatus {
            _ = semaphore.wait(timeout: .now() + 2)
            return (false, "+    \(extID)(3.3.0)\tID\t2026-12-26\t\(hostAppex)")
        }
        pumpLayout(liveWin, duration: 0.2)
        let liveContent = try XCTUnwrap(liveWin.contentView)
        XCTAssertEqual(try XCTUnwrap(findView(identifier: "settings.finder.badge", in: liveContent)).accessibilityValue() as? String, L("正在检查…"))
        XCTAssertNotEqual(try XCTUnwrap(findView(identifier: "settings.finder.badge", in: liveContent)).accessibilityValue() as? String, L("未启用"))

        semaphore.signal()
        try await settle { !liveModel.finderExtensionStatus.isChecking }
        pumpLayout(liveWin, duration: 0.2)
        XCTAssertEqual(liveModel.finderExtensionStatus.state, .awaitingFirstRequest)
        XCTAssertEqual(try XCTUnwrap(findView(identifier: "settings.finder.badge", in: liveContent)).accessibilityValue() as? String, L("已启用"))
        XCTAssertEqual(try XCTUnwrap(findView(identifier: "settings.finder.detail", in: liveContent)).accessibilityValue() as? String, L("已启用，在 Finder 中右键文件即可直接使用"))
    }
}
