import AppKit
import ArchiveKit
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers

/// The list: a table of what the folder holds, the way the Finder lists a
/// folder. A table rather than a SwiftUI list because a hundred thousand rows
/// have to scroll as smoothly as a hundred.
struct EntryListView: View {
    @Bindable var session: DocumentSession

    var body: some View {
        // Read here, where SwiftUI notices a change, and hand the table plain
        // values: a representable is not told when state it only read in its
        // own update changes.
        EntryTableRepresentable(session: session, state: EntryTableState(
            version: session.rowsVersion, folder: session.folder, sort: session.sort,
            selection: session.selection, isSearching: session.isSearching
        ))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Opaque reading surface card (LG-01) clipping the AppKit table to `radiusLG`.
final class ListCard: NSView {
    let scroll = NSScrollView()
    weak var table: NSTableView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = Theme.radiusLG
        layer?.masksToBounds = true
        layer?.backgroundColor = Theme.ns("dataSurface").cgColor
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1),
            scroll.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Theme.ns("dataSurface").setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Theme.radiusLG, yRadius: Theme.radiusLG).fill()
        Theme.ns("line").setStroke()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Theme.radiusLG, yRadius: Theme.radiusLG).stroke()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.backgroundColor = Theme.ns("dataSurface").cgColor
        scroll.backgroundColor = Theme.ns("dataSurface")
        needsDisplay = true
        table?.headerView?.needsDisplay = true
        table?.needsDisplay = true
        table?.enumerateAvailableRowViews { view, _ in
            view.needsDisplay = true
            view.subviews.forEach { $0.needsDisplay = true }
        }
    }
}

/// High-scatter table row (LG-01 / LG-02): light cobalt wash on hover or
/// selection with rounded corners and zero colored edge bars.
final class EntryRowView: NSTableRowView {
    var hovering = false
    private var tracking: NSTrackingArea?

    override var isEmphasized: Bool {
        get { true }
        set {}
    }

    override var isSelected: Bool {
        didSet {
            if oldValue != isSelected {
                needsDisplay = true
                if let table, case let row = table.row(for: self), row > 0 {
                    table.rowView(atRow: row - 1, makeIfNecessary: false)?.needsDisplay = true
                }
            }
        }
    }

    private var table: NSTableView? { enclosingScrollView?.documentView as? NSTableView }

    private var rowIndex: Int { table?.row(for: self) ?? -1 }

    private var chosen: Bool {
        guard let table, rowIndex >= 0 else { return isSelected }
        return table.isRowSelected(rowIndex)
    }

    private var nextChosen: Bool {
        guard let table, rowIndex >= 0, rowIndex + 1 < table.numberOfRows else { return false }
        return table.isRowSelected(rowIndex + 1)
    }

    private var last: Bool {
        guard let table, rowIndex >= 0 else { return false }
        return table.numberOfRows == rowIndex + 1
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.ns("dataSurface").setFill()
        bounds.fill()

        if chosen || hovering {
            let pill = bounds.insetBy(dx: 6, dy: 2)
            let path = NSBezierPath(roundedRect: pill, xRadius: Theme.radiusSM, yRadius: Theme.radiusSM)
            Theme.ns(chosen ? "rowSelected" : "rowHover").setFill()
            path.fill()
        }

        guard !last, !chosen, !nextChosen else { return }
        Theme.ns("line").setFill()
        let y = isFlipped ? bounds.maxY - 1 : bounds.minY
        NSRect(x: 12, y: y, width: max(0, bounds.width - 24), height: 1).fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }
}

/// Column header on the subtle reading surface with a bottom hairline and cobalt sort chevron.
final class ListHeaderCell: NSTableHeaderCell {
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        Theme.ns("dataSubtle").setFill()
        cellFrame.fill()
        Theme.ns("line").setFill()
        NSRect(x: cellFrame.minX, y: cellFrame.maxY - 1, width: cellFrame.width, height: 1).fill()

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: Theme.ns("ink3"),
        ]
        let title = stringValue
        let size = (title as NSString).size(withAttributes: attributes)
        let table = (controlView as? NSTableHeaderView)?.tableView
        let inset = (table?.intercellSpacing.width ?? 0) / 2
        let origin = NSPoint(x: cellFrame.minX + inset, y: cellFrame.midY - size.height / 2)
        (title as NSString).draw(at: origin, withAttributes: attributes)

        guard let table, let descriptor = table.sortDescriptors.first,
              table.tableColumns.contains(where: { $0.headerCell === self && $0.identifier.rawValue == descriptor.key }) else { return }
        let x = origin.x + size.width + 7
        let turn: CGFloat = descriptor.ascending ? 1 : -1
        let path = NSBezierPath()
        path.move(to: NSPoint(x: x, y: cellFrame.midY + 2 * turn))
        path.line(to: NSPoint(x: x + 3.5, y: cellFrame.midY - 1.5 * turn))
        path.line(to: NSPoint(x: x + 7, y: cellFrame.midY + 2 * turn))
        path.lineWidth = 1.5
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        Theme.ns("accent").setStroke()
        path.stroke()
    }
}

/// What the table shows, as values: a change to any of them is a redraw.
struct EntryTableState: Equatable {
    let version: Int
    let folder: Int?
    let sort: SortRule
    let selection: Set<Int>
    let isSearching: Bool
}

struct EntryTableRepresentable: NSViewRepresentable {
    let session: DocumentSession
    let state: EntryTableState

    func makeCoordinator() -> Coordinator {
        Coordinator(session: session)
    }

    func makeNSView(context: Context) -> ListCard {
        let card = ListCard()
        let scroll = card.scroll
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.ns("dataSurface")
        let table = EntryTable()
        table.coordinator = context.coordinator
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        context.coordinator.table = table
        card.table = table
        Self.configure(table)
        scroll.documentView = table
        table.autoresizingMask = [.width]
        return card
    }

    func updateNSView(_ card: ListCard, context: Context) {
        context.coordinator.apply(state)
    }

    /// Columns, sorting by header click, the family's rows and headings.
    static func configure(_ table: EntryTable) {
        let columns: [(String, String, CGFloat, CGFloat)] = [
            (SortRule.Key.name.column, L("名称"), 420, 160),
            (SortRule.Key.size.column, L("大小"), 100, 70),
            (SortRule.Key.modified.column, L("修改日期"), 190, 120),
        ]
        for (identifier, title, width, minimum) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            let heading = ListHeaderCell(textCell: title)
            heading.alignment = .left
            column.headerCell = heading
            column.width = width
            column.minWidth = minimum
            table.addTableColumn(column)
        }
        table.headerView?.frame.size.height = 30
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.autosaveName = "mu.entry-list"
        table.autosaveTableColumns = true
        table.rowHeight = 30
        // Half of the space between two columns is the room a cell keeps from its edge: the row's own 12.
        table.intercellSpacing = NSSize(width: 24, height: 0)
        table.style = .fullWidth
        // The rows draw what is chosen themselves: the accent at their left.
        table.selectionHighlightStyle = .none
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.registerForDraggedTypes([.fileURL])
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.allowsTypeSelect = true
        table.usesAlternatingRowBackgroundColors = false
        table.gridStyleMask = []
        table.backgroundColor = .clear
        table.doubleAction = #selector(Coordinator.openFromDoubleClick(_:))
        table.target = table.coordinator
    }

    // MARK: Table

    final class EntryTable: NSTableView {
        weak var coordinator: Coordinator?
        var applying = false

        override func menu(for event: NSEvent) -> NSMenu? {
            let point = convert(event.locationInWindow, from: nil)
            let clicked = row(at: point)
            if clicked >= 0, !selectedRowIndexes.contains(clicked) {
                selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
                coordinator?.selectionChanged(self)
            }
            return coordinator?.menu()
        }

        override func keyDown(with event: NSEvent) -> Void {
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            switch event.keyCode {
            case 49 where modifiers.isEmpty:
                // Space is Quick Look, as it is in the Finder.
                coordinator?.quickLook()
            case 36 where modifiers.isEmpty, 76 where modifiers.isEmpty, 125 where modifiers == .command:
                coordinator?.open()
            case 126 where modifiers == .command:
                coordinator?.goUp()
            case 51 where modifiers.isEmpty, 117 where modifiers.isEmpty:
                coordinator?.delete()
            case 53 where modifiers.isEmpty:
                // Escape clears a search.
                if coordinator?.session.isSearching == true { coordinator?.session.searchText = "" }
            default:
                super.keyDown(with: event)
            }
        }

        override var acceptsFirstResponder: Bool { true }

        override func layout() {
            super.layout()
            // The list was made wider or narrower; the name column takes what that leaves.
            if let clip = enclosingScrollView?.contentView, clip.bounds.width != fittedWidth { fit() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // AppKit brings the column widths back from the last run once the table
            // is in a window, with the width the list had then.
            DispatchQueue.main.async { [self] in fit() }
        }

        /// The width of the list the columns were last fitted to.
        private var fittedWidth: CGFloat = 0

        /// As wide as the list's visible area, never wider: the size and the date
        /// stay in view however much the pane beside the list takes. The widths
        /// stand between one change and the next, so a column the user widened
        /// stays widened.
        private func fit() {
            guard let clip = enclosingScrollView?.contentView, let name = tableColumns.first else { return }
            let width = clip.bounds.width
            guard width > 0, width != fittedWidth || frame.width != width else { return }
            fittedWidth = width
            sizeToFit()
            let spare = width - frame.width
            if spare != 0, name.width + spare >= name.minWidth {
                name.width += spare
                sizeToFit()
            }
            if frame.width != width {
                setFrameSize(NSSize(width: width, height: frame.height))
            }
        }
    }

    // MARK: Cells

    /// A row's name with its icon.
    final class NameCell: NSTableCellView {
        static let identifier = NSUserInterfaceItemIdentifier("mu.name")
        private let icon = NSImageView()
        private let label = NSTextField(labelWithString: "")

        override init(frame: NSRect) {
            super.init(frame: frame)
            icon.imageScaling = .scaleProportionallyDown
            label.lineBreakMode = .byTruncatingMiddle
            label.textColor = Theme.ns("ink")
            icon.translatesAutoresizingMaskIntoConstraints = false
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(icon)
            addSubview(label)
            textField = label
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: leadingAnchor),
                icon.centerYAnchor.constraint(equalTo: centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 20),
                icon.heightAnchor.constraint(equalToConstant: 20),
                label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
                label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
                label.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }

        required init?(coder: NSCoder) { nil }

        func show(_ row: Row) {
            icon.image = Icons.icon(row.icon)
            label.objectValue = row.name
            // A row's name is of the family's weight; a folder's is a step heavier.
            label.font = .systemFont(ofSize: 13, weight: row.isDirectory ? .semibold : .medium)
            toolTip = row.isUnsafe ? L("路径不安全，解压时会跳过") : (row.isSymlink ? L("链接") : row.path)
        }
    }

    // MARK: Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let session: DocumentSession
        weak var table: EntryTable?
        private var shown: EntryTableState?

        init(session: DocumentSession) {
            self.session = session
        }

        private var rows: [Row] { session.rows }

        private var selectedIDs: [Int] {
            guard let table else { return [] }
            return table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil }
        }

        /// Brings the table to `state`: new rows are loaded, another folder
        /// starts at the top, the selection follows the session's.
        func apply(_ state: EntryTableState) {
            guard let table else { return }
            let previous = shown
            shown = state
            table.applying = true
            defer { table.applying = false }

            let descriptors = [NSSortDescriptor(key: state.sort.key.column, ascending: state.sort.ascending)]
            if previous?.sort != state.sort, table.sortDescriptors != descriptors {
                table.sortDescriptors = descriptors
                table.headerView?.needsDisplay = true
            }
            let reloaded = previous?.version != state.version
            if reloaded {
                table.reloadData()
                if previous?.folder != state.folder { table.scrollRowToVisible(0) }
            }
            if reloaded || previous?.selection != state.selection {
                table.selectRowIndexes(IndexSet(rows.indices.filter { state.selection.contains(rows[$0].id) }), byExtendingSelection: false)
                table.enumerateAvailableRowViews { view, _ in view.needsDisplay = true }
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { EntryRowView() }

        func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
            // A row view that stood under the pointer may be given to another row: it starts unlit.
            (rowView as? EntryRowView)?.hovering = false
        }
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard rows.indices.contains(row), let tableColumn else { return nil }
            let item = rows[row]
            switch tableColumn.identifier.rawValue {
            case SortRule.Key.name.column:
                let cell = (tableView.makeView(withIdentifier: NameCell.identifier, owner: nil) as? NameCell) ?? NameCell(frame: .zero)
                cell.identifier = NameCell.identifier
                cell.show(item)
                return cell
            case SortRule.Key.size.column:
                let cell = Self.textCell(SortRule.Key.size.column, in: tableView)
                cell.objectValue = item.size
                return cell
            default:
                let cell = Self.textCell(SortRule.Key.modified.column, in: tableView)
                cell.objectValue = item.modified
                return cell
            }
        }

        private static func textCell(_ identifier: String, in table: NSTableView) -> NSTextField {
            let identifier = NSUserInterfaceItemIdentifier(identifier)
            if let reused = table.makeView(withIdentifier: identifier, owner: nil) as? NSTextField { return reused }
            let field = NSTextField(labelWithString: "")
            field.identifier = identifier
            // A size and a date are notes beside the name: smaller, in the third ink, their figures of one width.
            field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            field.textColor = Theme.ns("ink3")
            field.lineBreakMode = .byTruncatingTail
            return field
        }

        func selectionChanged(_ table: EntryTable) {
            guard !table.applying else { return }
            session.selection = Set(selectedIDs)
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard let table else { return }
            selectionChanged(table)
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange previous: [NSSortDescriptor]) {
            guard let descriptor = tableView.sortDescriptors.first, let key = descriptor.key,
                  let sortKey = SortRule.Key.allCases.first(where: { $0.column == key }) else { return }
            session.sort = SortRule(key: sortKey, ascending: descriptor.ascending)
        }

        // MARK: Dragging out

        /// One file promise per row: dropping it on the Finder writes it there.
        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (NSPasteboardWriting)? {
            guard rows.indices.contains(row) else { return nil }
            return session.promise(for: rows[row].id)
        }

        private var validatedBatch: (id: String, version: Int)?

        func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
            let urls = (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
            let batchID = String(info.draggingSequenceNumber)
            if validatedBatch?.id != batchID { validatedBatch = (batchID, session.archiveVersion) }
            let target = operation == .on && rows.indices.contains(row) && rows[row].isDirectory ? rows[row].id : session.folder
            let input = DropInput(batchID: batchID, urls: urls, target: .archiveDirectory(sessionID: session.id, nodeID: target), modifiers: NSEvent.modifierFlags.contains(.option) ? .option : [], archiveVersion: validatedBatch?.version)
            return session.planDrop(input).action == .reject ? [] : .copy
        }

        func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation operation: NSTableView.DropOperation) -> Bool {
            let urls = (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
            let target = operation == .on && rows.indices.contains(row) && rows[row].isDirectory ? rows[row].id : session.folder
            let batchID = String(info.draggingSequenceNumber)
            guard validatedBatch?.id == batchID else { return false }
            defer { validatedBatch = nil }
            return session.drop(urls, into: target, batchID: batchID, expectedVersion: validatedBatch?.version)
        }

        func tableView(_ tableView: NSTableView, draggingSession: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            session.endDrag(cancelled: operation.isEmpty)
        }

        // MARK: Actions

        /// Double click, Return, Cmd+Down, and context-menu Open share the same action resolution.
        @objc func openFromDoubleClick(_ sender: Any?) {
            guard let table, table.clickedRow >= 0, rows.indices.contains(table.clickedRow) else { return }
            let id = rows[table.clickedRow].id
            if session.tree?.node(id)?.isDirectory == true {
                open([id])
            } else {
                open(selectedIDs.isEmpty ? [id] : selectedIDs)
            }
        }

        func open(_ ids: [Int]? = nil) {
            switch session.resolveOpenAction(for: ids ?? selectedIDs) {
            case let .enterFolder(id):
                session.enter(id)
            case let .openNested(id):
                if let entry = session.entry(id) { session.openNested(entry) }
            case let .unpackFiles(files):
                session.unpack(files, for: .open) { unpacked in
                    for file in unpacked where !NSWorkspace.shared.open(file) {
                        self.session.notify("exclamationmark.circle", L("没有能打开“%@”的应用", file.lastPathComponent))
                    }
                }
            case .none:
                break
            }
        }

        func quickLook() {
            let files = selectedIDs.filter { session.tree?.node($0)?.isDirectory == false }
            guard !files.isEmpty else { return }
            session.unpack(files, for: .quickLook) { QuickLookPanel.shared.show($0) }
        }

        func goUp() {
            if !session.goUp() { NSWorkspace.shared.activateFileViewerSelecting([session.url]) }
        }

        func delete() {
            let ids = selectedIDs
            guard !ids.isEmpty, session.isEditable else { return }
            session.delete(ids)
        }

        // MARK: Menu

        func menu() -> NSMenu? {
            let ids = selectedIDs
            guard !ids.isEmpty, let tree = session.tree else { return nil }
            let node = ids.count == 1 ? tree.node(ids[0]) : nil
            let menu = NSMenu()
            if ids.count == 1, node?.isDirectory == true {
                menu.addItem(withTitle: L("打开"), action: #selector(openAction), keyEquivalent: "")
            } else if ids.contains(where: { tree.node($0)?.isDirectory == false && tree.node($0)?.isSymlink == false }) {
                menu.addItem(withTitle: L("打开"), action: #selector(openAction), keyEquivalent: "")
                menu.addItem(withTitle: L("快速查看"), action: #selector(quickLookAction), keyEquivalent: " ")
            }
            menu.addItem(.separator())
            menu.addItem(withTitle: L("解压到…"), action: #selector(extractAction), keyEquivalent: "")
            menu.addItem(.separator())
            if session.isEditable {
                if let node, !node.isImplied {
                    menu.addItem(withTitle: L("重新命名…"), action: #selector(renameAction), keyEquivalent: "")
                }
                menu.addItem(withTitle: L("从压缩包移除…"), action: #selector(deleteAction), keyEquivalent: "")
                menu.addItem(.separator())
            }
            menu.addItem(withTitle: L("拷贝项目名称"), action: #selector(copyNameAction), keyEquivalent: "")
            for item in menu.items { item.target = self }
            return menu
        }

        @objc private func openAction(_ sender: NSMenuItem?) { open() }
        @objc private func quickLookAction(_ sender: NSMenuItem?) { quickLook() }
        @objc private func extractAction(_ sender: NSMenuItem?) { session.extractElsewhere() }
        @objc private func deleteAction(_ sender: NSMenuItem?) { session.delete(selectedIDs) }
        @objc private func renameAction(_ sender: NSMenuItem?) {
            if let id = selectedIDs.first { session.askRename(id) }
        }
        @objc private func copyNameAction(_ sender: NSMenuItem?) {
            let names = selectedIDs.compactMap { session.tree?.node($0)?.name }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(names.joined(separator: "\n"), forType: .string)
        }
    }
}

/// Writes one entry, or one folder's worth of them, where the Finder asked for it.
/// The Finder has it written from wherever the drop is handled, so everything
/// it holds is fixed when it is made.
final class EntryPromise: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "MacUnzip.FilePromises"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { Self.queue }

    let exportSession: DragExportSession?
    let archive: OpenArchive
    /// The stored entries to write; empty for a folder with nothing below it.
    let ids: Set<Int>
    let name: String
    let folder: Bool
    /// Where a folder sits in the archive, counted from its top.
    let path: String

    init(archive: OpenArchive, ids: Set<Int>, name: String, folder: Bool, path: String, exportSession: DragExportSession? = nil) {
        self.exportSession = exportSession
        self.archive = archive
        self.ids = ids
        self.name = name
        self.folder = folder
        self.path = path
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        name
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL) async throws {
        if let exportSession {
            try await exportSession.write(path: path, folder: folder, to: url)
            return
        }
        let destination = url
        guard folder else {
            guard let id = ids.first, archive.info.entries.indices.contains(id) else { throw ArchiveError.corrupted("missing promised entry") }
            try await archive.write(archive.info.entries[id], to: destination)
            return
        }
        try await writeFolder(to: destination)
    }

    /// A folder comes out as itself: what is below it keeps its place, and what
    /// is above it in the archive is left behind. It is unpacked into a folder
    /// beside the destination and moved from there, so the Finder sees either
    /// nothing or the whole folder.
    private func writeFolder(to destination: URL) async throws {
        guard !ids.isEmpty else {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            return
        }
        let beside = destination.deletingLastPathComponent()
            .appendingPathComponent(".macunzip-drag-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: beside) }
        let outcome = try await archive.extract(to: .folder(beside), selection: ids)
        let unpacked = outcome.destination
        defer { try? FileManager.default.removeItem(at: unpacked) }
        guard outcome.report.problems.isEmpty else { throw ArchiveError.corrupted("incomplete promised folder") }
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: unpacked.appendingPathComponent(path), to: destination)
    }

    /// Where the Finder wants what was promised. A file is named exactly, or
    /// only by the folder it goes into. A folder is named exactly (it is not
    /// there yet), or handed the folder it is to be written into.
    static func destination(_ supplied: URL, name: String, folder: Bool) -> URL {
        supplied
    }
}

/// The system's own preview panel over files taken out of the archive.
///
/// Not main-actor-isolated as a whole: Quick Look asks for items from wherever
/// it likes, so the list is guarded by a lock instead of an isolation domain.
final class QuickLookPanel: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate, @unchecked Sendable {
    static let shared = QuickLookPanel()
    private let lock = NSLock()
    private var files: [NSURL] = []

    @MainActor
    func show(_ urls: [URL]) {
        guard let panel = QLPreviewPanel.shared(), !urls.isEmpty else { return }
        lock.lock()
        files = urls.map { $0 as NSURL }
        lock.unlock()
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return files.count
    }

    func previewPanel(_ panel: QLPreviewPanel, previewItemAt index: Int) -> QLPreviewItem? {
        lock.lock()
        defer { lock.unlock() }
        return files.indices.contains(index) ? files[index] : nil
    }
}

extension DocumentSession: Identifiable {}
