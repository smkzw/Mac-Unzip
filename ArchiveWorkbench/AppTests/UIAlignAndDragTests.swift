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
                pumpLayout(window, duration: 0.35)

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
                XCTAssertLessThanOrEqual(abs(ctaScreen.height - 32.0), 1.0, "CTA height=\(ctaScreen.height) for \(appearance.rawValue) \(size)")
                XCTAssertLessThanOrEqual(ctaScreen.maxX, window.frame.maxX + 0.5, "CTA clipped right edge at \(size)")
                XCTAssertGreaterThanOrEqual(ctaScreen.minX, closeScreen.maxX, "CTA overlaps traffic lights at \(size)")

                for id in ["toolbar.navGroup", "toolbar.viewMode", "toolbar.search", "toolbar.utilities"] {
                    guard let view = findView(identifier: id, in: root) else { continue }
                    let rect = screenFrame(of: view, in: window)
                    let dy = abs(closeScreen.midY - rect.midY)
                    print("ALIGN [\(appearance.rawValue) \(Int(size.width))x\(Int(size.height))] \(id) midY=\(rect.midY) deltaY=\(dy) h=\(rect.height)")
                    XCTAssertLessThanOrEqual(dy, 1.0, "\(id) Δy=\(dy) for \(appearance.rawValue) \(size)")
                    XCTAssertLessThanOrEqual(abs(rect.height - 32.0), 1.0, "\(id) height=\(rect.height) for \(appearance.rawValue) \(size)")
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
            XCTAssertLessThanOrEqual(abs(ctaScreen.height - 32.0), 1.0)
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
}
