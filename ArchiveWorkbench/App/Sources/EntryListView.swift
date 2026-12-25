import AppKit
import ArchiveKit
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers

/// Full-bleed AppKit `NSTableView` wrapper: 100k-row smooth scrolling, zero
/// card border clipping, pixel-centered `NSTableCellView` columns, and native
/// drag-in / drag-out with `.pile` previews and luminous amber count badges.
struct EntryListView: View {
    @Bindable var session: DocumentSession

    var body: some View {
        EntryTableRepresentable(session: session, state: EntryTableState(
            version: session.rowsVersion, folder: session.folder, sort: session.sort,
            selection: session.selection, isSearching: session.isSearching
        ))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Full-bleed opaque reading surface container (LG-01) with zero corner radius
/// so the header spans cleanly edge-to-edge without any corner clipping artifact.
final class ListContainer: NSView {
    let scroll = NSScrollView()
    weak var table: NSTableView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.ns("dataSurface").cgColor
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Theme.ns("dataSurface").setFill()
        bounds.fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Theme.ns("dataSurface").cgColor
        }
        scroll.contentView.needsDisplay = true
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

/// High-scatter table row (LG-01 / LG-02):
/// - `32pt` height with zero full-width gridlines
/// - `insetBy(dx: 8, dy: 2)`, `r = 6pt` continuous selection/hover pill, zero edge color bar
/// - Standard macOS unfocused selection etiquette (falls back to neutral gray when unfocused)
/// - Crisp `2pt` luminous amber focus ring when dragging files onto a folder row
final class EntryRowView: NSTableRowView {
    var hovering = false
    var isDropTarget = false {
        didSet {
            if oldValue != isDropTarget { needsDisplay = true }
        }
    }
    private var tracking: NSTrackingArea?

    override var isSelected: Bool {
        didSet {
            if oldValue != isSelected {
                needsDisplay = true
                syncTextCellSelection(isSelected)
            }
        }
    }

    private func syncTextCellSelection(_ selected: Bool) {
        for subview in subviews {
            if let textCell = subview as? EntryTableRepresentable.TextCell {
                textCell.setSelected(selected)
            }
        }
    }

    private var table: NSTableView? { enclosingScrollView?.documentView as? NSTableView }

    private var rowIndex: Int { table?.row(for: self) ?? -1 }

    private var chosen: Bool {
        guard let table, rowIndex >= 0 else { return isSelected }
        return table.isRowSelected(rowIndex)
    }

    private var isDark: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private var isActivelyEmphasized: Bool {
        guard let window = table?.window else { return false }
        return window.isKeyWindow && window.firstResponder === table
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.ns("dataSurface").setFill()
        bounds.fill()

        let pill = bounds.insetBy(dx: 8, dy: 2)
        if isDropTarget {
            let path = NSBezierPath(roundedRect: pill, xRadius: Theme.radiusSM, yRadius: Theme.radiusSM)
            Theme.ns("rowSelected").setFill()
            path.fill()
            Theme.ns("textAccent").setStroke()
            path.lineWidth = 2
            path.stroke()
            return
        }

        if chosen {
            syncTextCellSelection(true)
            let path = NSBezierPath(roundedRect: pill, xRadius: Theme.radiusSM, yRadius: Theme.radiusSM)
            let fill: NSColor
            if isActivelyEmphasized {
                fill = Theme.ns("rowSelected")
            } else {
                fill = isDark
                    ? NSColor(white: 1, alpha: 0.09)
                    : NSColor(srgbRed: 15 / 255, green: 17 / 255, blue: 21 / 255, alpha: 0.09)
            }
            fill.setFill()
            path.fill()
        } else {
            syncTextCellSelection(false)
            if hovering {
                let path = NSBezierPath(roundedRect: pill, xRadius: Theme.radiusSM, yRadius: Theme.radiusSM)
                let hoverFill = isDark
                    ? Theme.ns("rowHover")
                    : NSColor(srgbRed: 180 / 255, green: 83 / 255, blue: 9 / 255, alpha: 0.075)
                hoverFill.setFill()
                path.fill()
            }
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {}

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else { return }
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowFocusChanged), name: NSWindow.didBecomeKeyNotification, object: window
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowFocusChanged), name: NSWindow.didResignKeyNotification, object: window
        )
    }

    @objc private func windowFocusChanged() {
        if chosen { needsDisplay = true }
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

/// Seamless table header view supporting subtle hover column dividers and right-click column visibility menu.
final class ListHeaderView: NSTableHeaderView {
    var isHoveringHeader = false {
        didSet {
            if oldValue != isHoveringHeader { needsDisplay = true }
        }
    }
    private var tracking: NSTrackingArea?
    var onToggleColumn: ((String) -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHoveringHeader = true }
    override func mouseExited(with event: NSEvent) { isHoveringHeader = false }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let tableView else { return nil }
        let menu = NSMenu()
        let toggleable: [(String, String)] = [
            (EntryTableRepresentable.ColumnID.kind, L("种类")),
            (EntryTableRepresentable.ColumnID.packedSize, L("压缩后大小")),
            (EntryTableRepresentable.ColumnID.ratio, L("压缩率")),
        ]
        for (id, title) in toggleable {
            guard let col = tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(id)) else { continue }
            let item = NSMenuItem(title: title, action: #selector(toggleColumnItem(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
            item.state = col.isHidden ? .off : .on
            menu.addItem(item)
        }
        return menu
    }

    @objc private func toggleColumnItem(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        onToggleColumn?(id)
    }
}

/// Seamless column header cell matching cell text alignment 100%, with subtle hover divider and centered chevron.
final class ListHeaderCell: NSTableHeaderCell {
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        Theme.ns("dataSurface").setFill()
        cellFrame.fill()

        Theme.ns("line").setFill()
        NSRect(x: cellFrame.minX, y: cellFrame.maxY - 1, width: cellFrame.width, height: 1).fill()

        let header = controlView as? ListHeaderView
        let table = header?.tableView
        if header?.isHoveringHeader == true,
           let table,
           let idx = table.tableColumns.firstIndex(where: { $0.headerCell === self }),
           idx < table.tableColumns.count - 1 {
            Theme.ns("lineStrong").withAlphaComponent(0.65).setFill()
            NSRect(x: cellFrame.maxX - 1, y: cellFrame.midY - 6, width: 1, height: 12).fill()
        }

        let isNameColumn = table?.tableColumns.first?.headerCell === self
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: Theme.ns("ink3"),
        ]
        let title = stringValue
        let size = (title as NSString).size(withAttributes: attributes)
        let inset: CGFloat = isNameColumn ? 16 : 8
        let isSorted = table.flatMap { table -> NSSortDescriptor? in
            guard let descriptor = table.sortDescriptors.first,
                  table.tableColumns.contains(where: { $0.headerCell === self && $0.identifier.rawValue == descriptor.key }) else { return nil }
            return descriptor
        }

        let titleX: CGFloat
        if alignment == .right {
            titleX = cellFrame.maxX - inset - size.width
        } else {
            titleX = cellFrame.minX + inset
        }
        let origin = NSPoint(x: titleX, y: cellFrame.midY - size.height / 2)
        (title as NSString).draw(at: origin, withAttributes: attributes)

        if let descriptor = isSorted {
            let chevronWidth: CGFloat = 7
            let chevronX = alignment == .right ? (origin.x - 6 - chevronWidth) : (origin.x + size.width + 6)
            let turn: CGFloat = descriptor.ascending ? 1 : -1
            let path = NSBezierPath()
            path.move(to: NSPoint(x: chevronX, y: cellFrame.midY + 2 * turn))
            path.line(to: NSPoint(x: chevronX + 3.5, y: cellFrame.midY - 1.5 * turn))
            path.line(to: NSPoint(x: chevronX + chevronWidth, y: cellFrame.midY + 2 * turn))
            path.lineWidth = 1.5
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            Theme.ns("textAccent").setStroke()
            path.stroke()
        }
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
    enum ColumnID {
        static let name = SortRule.Key.name.column
        static let kind = SortRule.Key.kind.column
        static let size = SortRule.Key.size.column
        static let modified = SortRule.Key.modified.column
        static let packedSize = "mu.column.packedSize"
        static let ratio = "mu.column.ratio"
    }

    let session: DocumentSession
    let state: EntryTableState

    func makeCoordinator() -> Coordinator {
        Coordinator(session: session)
    }

    func makeNSView(context: Context) -> ListContainer {
        let container = ListContainer()
        let scroll = container.scroll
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
        container.table = table

        let header = ListHeaderView(frame: NSRect(x: 0, y: 0, width: 800, height: 30))
        header.onToggleColumn = { [weak table] id in
            guard let table, let col = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(id)) else { return }
            col.isHidden.toggle()
            if id == ColumnID.kind {
                AppPreferences.kindColumnVisibility = col.isHidden ? .hide : .show
            }
            table.fitColumns()
        }
        table.headerView = header

        Self.configure(table)
        scroll.documentView = table
        table.autoresizingMask = [.width]
        return container
    }

    func updateNSView(_ container: ListContainer, context: Context) {
        context.coordinator.apply(state)
    }

    /// Configures columns, native drag mask & types, `32pt` row height, and header alignment.
    static func configure(_ table: EntryTable) {
        let specs: [(id: String, title: String, width: CGFloat, minWidth: CGFloat, alignment: NSTextAlignment, hidden: Bool)] = [
            (ColumnID.name, L("名称"), 440, 220, .left, false),
            (ColumnID.kind, L("种类"), 112, 84, .left, AppPreferences.kindColumnVisibility == .hide),
            (ColumnID.size, L("大小"), 144, 96, .right, false),
            (ColumnID.modified, L("修改日期"), 148, 118, .left, false),
            (ColumnID.packedSize, L("压缩后大小"), 100, 76, .right, true),
            (ColumnID.ratio, L("压缩率"), 72, 56, .right, true),
        ]
        for spec in specs {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(spec.id))
            let heading = ListHeaderCell(textCell: spec.title)
            heading.alignment = spec.alignment
            column.headerCell = heading
            column.width = spec.width
            column.minWidth = spec.minWidth
            column.isHidden = spec.hidden
            column.sortDescriptorPrototype = SortRule.Key.allCases
                .first { $0.column == spec.id }
                .map { NSSortDescriptor(key: $0.column, ascending: true) }
            table.addTableColumn(column)
        }
        table.headerView?.frame.size.height = 30
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.autosaveName = "mu.entry-list.v3"
        table.autosaveTableColumns = true
        table.rowHeight = 32
        table.intercellSpacing = NSSize(width: 16, height: 0)
        table.style = .fullWidth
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
        private var fittedWidth: CGFloat = 0
        private(set) var focusRefreshCount = 0

        func refreshVisibleSelectionRows() {
            focusRefreshCount += 1
            enumerateAvailableRowViews { rowView, _ in
                rowView.needsDisplay = true
            }
        }

        override func becomeFirstResponder() -> Bool {
            let result = super.becomeFirstResponder()
            refreshVisibleSelectionRows()
            DispatchQueue.main.async { [weak self] in self?.refreshVisibleSelectionRows() }
            return result
        }

        override func resignFirstResponder() -> Bool {
            let result = super.resignFirstResponder()
            refreshVisibleSelectionRows()
            DispatchQueue.main.async { [weak self] in self?.refreshVisibleSelectionRows() }
            return result
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let point = convert(event.locationInWindow, from: nil)
            let clicked = row(at: point)
            if clicked >= 0 {
                if !selectedRowIndexes.contains(clicked) {
                    selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
                    coordinator?.selectionChanged(self)
                }
                return coordinator?.itemMenu()
            }
            deselectAll(nil)
            coordinator?.session.clearSelection()
            return coordinator?.blankMenu()
        }

        override func keyDown(with event: NSEvent) {
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            switch event.keyCode {
            case 49 where modifiers.isEmpty:
                coordinator?.quickLook()
            case 36 where modifiers.isEmpty, 76 where modifiers.isEmpty, 125 where modifiers == .command:
                coordinator?.open()
            case 126 where modifiers == .command:
                coordinator?.goUp()
            case 51 where modifiers.isEmpty, 117 where modifiers.isEmpty:
                coordinator?.delete()
            case 53 where modifiers.isEmpty:
                if window?.attachedSheet != nil || coordinator?.session.handleBrowseEscape() != true {
                    super.keyDown(with: event)
                }
            default:
                super.keyDown(with: event)
            }
        }

        override var acceptsFirstResponder: Bool { true }

        override func draggingExited(_ sender: (any NSDraggingInfo)?) {
            super.draggingExited(sender)
            coordinator?.clearDropHighlights()
            AppModel.shared.dropOverlay.reset()
        }

        override func draggingEnded(_ sender: any NSDraggingInfo) {
            super.draggingEnded(sender)
            coordinator?.clearDropHighlights()
            AppModel.shared.dropOverlay.reset()
        }

        override func layout() {
            super.layout()
            if let clip = enclosingScrollView?.contentView, clip.bounds.width != fittedWidth {
                fitColumns()
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.fitColumns() }
        }

        /// Automatically folds secondary columns when the list clip view is narrow
        /// so the `名称` column always stays legible even with the Inspector open at 840pt.
        func fitColumns() {
            guard let clip = enclosingScrollView?.contentView, let name = tableColumns.first else { return }
            let width = clip.bounds.width
            guard width > 0 else { return }

            if let kindCol = tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(ColumnID.kind)) {
                let shouldHide: Bool
                switch AppPreferences.kindColumnVisibility {
                case .auto: shouldHide = width < 620
                case .show: shouldHide = false
                case .hide: shouldHide = true
                }
                if kindCol.isHidden != shouldHide {
                    kindCol.isHidden = shouldHide
                }
            }
            if let modifiedCol = tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(ColumnID.modified)) {
                let hideModified = width < 460
                if modifiedCol.isHidden != hideModified {
                    modifiedCol.isHidden = hideModified
                }
            }

            guard width != fittedWidth || frame.width != width else { return }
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

    // MARK: Pixel-Centered Table Cell Views (NEVER return bare NSTextField!)

    /// Leading name column with `20×20` icon, `13pt` label, and subtle trailing lock/warning glyphs.
    final class NameCell: NSTableCellView {
        static let identifier = NSUserInterfaceItemIdentifier("mu.name")
        private let iconPlate = NSView()
        private let icon = NSImageView()
        private let label = NSTextField(labelWithString: "")
        private let statusIcon = NSImageView()
        private var statusTintName: String?
        private var iconInsetConstraints: [NSLayoutConstraint] = []
        private var usesGenericBacking = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            iconPlate.wantsLayer = true
            iconPlate.layer?.cornerRadius = Theme.radiusXS
            iconPlate.layer?.masksToBounds = true
            icon.imageScaling = .scaleProportionallyDown
            label.lineBreakMode = .byTruncatingMiddle
            label.textColor = Theme.ns("ink")
            statusIcon.imageScaling = .scaleProportionallyDown
            statusIcon.isHidden = true

            iconPlate.translatesAutoresizingMaskIntoConstraints = false
            icon.translatesAutoresizingMaskIntoConstraints = false
            label.translatesAutoresizingMaskIntoConstraints = false
            statusIcon.translatesAutoresizingMaskIntoConstraints = false
            iconPlate.addSubview(icon)
            addSubview(iconPlate)
            addSubview(label)
            addSubview(statusIcon)
            textField = label

            iconInsetConstraints = [
                icon.leadingAnchor.constraint(equalTo: iconPlate.leadingAnchor),
                icon.trailingAnchor.constraint(equalTo: iconPlate.trailingAnchor),
                icon.topAnchor.constraint(equalTo: iconPlate.topAnchor),
                icon.bottomAnchor.constraint(equalTo: iconPlate.bottomAnchor),
            ]

            NSLayoutConstraint.activate([
                iconPlate.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
                iconPlate.centerYAnchor.constraint(equalTo: centerYAnchor),
                iconPlate.widthAnchor.constraint(equalToConstant: 20),
                iconPlate.heightAnchor.constraint(equalToConstant: 20),

                label.leadingAnchor.constraint(equalTo: iconPlate.trailingAnchor, constant: 8),
                label.trailingAnchor.constraint(lessThanOrEqualTo: statusIcon.leadingAnchor, constant: -6),
                label.centerYAnchor.constraint(equalTo: centerYAnchor),

                statusIcon.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
                statusIcon.centerYAnchor.constraint(equalTo: centerYAnchor),
                statusIcon.widthAnchor.constraint(equalToConstant: 12),
                statusIcon.heightAnchor.constraint(equalToConstant: 12),
            ] + iconInsetConstraints)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            label.textColor = Theme.ns("ink")
            if let statusTintName {
                statusIcon.contentTintColor = Theme.ns(statusTintName)
            }
            updateIconAppearance()
        }

        private func updateIconAppearance() {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let showBacking = usesGenericBacking && !isDark
            let inset: CGFloat = showBacking ? 2 : 0
            iconInsetConstraints[0].constant = inset
            iconInsetConstraints[1].constant = -inset
            iconInsetConstraints[2].constant = inset
            iconInsetConstraints[3].constant = -inset
            if showBacking {
                effectiveAppearance.performAsCurrentDrawingAppearance {
                    iconPlate.layer?.backgroundColor = Theme.ns("dataSubtle").cgColor
                    iconPlate.layer?.borderWidth = 0.75
                    iconPlate.layer?.borderColor = Theme.ns("lineStrong").withAlphaComponent(0.55).cgColor
                }
            } else {
                iconPlate.layer?.backgroundColor = nil
                iconPlate.layer?.borderWidth = 0
                iconPlate.layer?.borderColor = nil
            }
        }

        func show(_ row: Row) {
            usesGenericBacking = Icons.usesGenericDocumentIcon(row.icon)
            icon.image = Icons.icon(row.icon)
            updateIconAppearance()
            label.stringValue = row.name
            label.font = .systemFont(ofSize: 13, weight: row.isDirectory ? .medium : .regular)
            label.textColor = Theme.ns("ink")

            if row.isUnsafe {
                statusIcon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
                statusTintName = "risk"
                statusIcon.contentTintColor = Theme.ns("risk")
                statusIcon.isHidden = false
            } else if row.isExternalSymlink {
                statusIcon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
                statusTintName = "high"
                statusIcon.contentTintColor = Theme.ns("high")
                statusIcon.isHidden = false
            } else if row.isEncrypted {
                statusIcon.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)
                statusTintName = "warn"
                statusIcon.contentTintColor = Theme.ns("warn")
                statusIcon.isHidden = false
            } else {
                statusTintName = nil
                statusIcon.image = nil
                statusIcon.isHidden = true
            }

            if row.isUnsafe {
                toolTip = L("路径不安全，解压时会跳过")
            } else if row.isExternalSymlink {
                toolTip = L("外部符号链接，解压时会跳过")
            } else if row.isSymlink {
                toolTip = L("链接")
            } else {
                toolTip = row.path
            }
        }
    }

    /// Reusable `NSTableCellView` wrapper that pins its label to `centerYAnchor` for exact `0pt` vertical centering.
    final class TextCell: NSTableCellView {
        private let label = NSTextField(labelWithString: "")
        private let colorName: String
        private var isRowSelected = false

        init(alignment: NSTextAlignment, font: NSFont, colorName: String = "ink3") {
            self.colorName = colorName
            super.init(frame: .zero)
            label.alignment = alignment
            label.font = font
            label.textColor = Theme.ns(colorName)
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: leadingAnchor),
                label.trailingAnchor.constraint(equalTo: trailingAnchor),
                label.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            label.textColor = Theme.ns(isRowSelected ? "ink2" : colorName)
        }

        func setSelected(_ selected: Bool) {
            isRowSelected = selected
            label.textColor = Theme.ns(selected ? "ink2" : colorName)
        }

        func setText(_ text: String, selected: Bool = false) {
            label.stringValue = text
            setSelected(selected)
        }
    }

    // MARK: Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let session: DocumentSession
        weak var table: EntryTable?
        private var shown: EntryTableState?
        private var validatedBatch: (id: String, version: Int)?
        private var highlightedDropRow: Int?

        init(session: DocumentSession) {
            self.session = session
        }

        private var rows: [Row] { session.rows }

        private var selectedIDs: [Int] {
            guard let table else { return [] }
            return table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil }
        }

        func clearDropHighlights() {
            guard let table else { return }
            if let prev = highlightedDropRow, let rowView = table.rowView(atRow: prev, makeIfNecessary: false) as? EntryRowView {
                rowView.isDropTarget = false
            }
            highlightedDropRow = nil
            validatedBatch = nil
        }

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
                if previous == nil, let id = session.lastVisibleID, let index = rows.firstIndex(where: { $0.id == id }) {
                    table.scrollRowToVisible(index)
                } else if previous?.folder != state.folder { table.scrollRowToVisible(0) }
            }
            if reloaded || previous?.selection != state.selection {
                table.selectRowIndexes(IndexSet(rows.indices.filter { state.selection.contains(rows[$0].id) }), byExtendingSelection: false)
                table.enumerateAvailableRowViews { view, _ in view.needsDisplay = true }
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { EntryRowView() }

        func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
            if let entryRow = rowView as? EntryRowView {
                entryRow.hovering = false
                entryRow.isDropTarget = (highlightedDropRow == row)
            }
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard rows.indices.contains(row), let tableColumn else { return nil }
            let item = rows[row]
            let isSelected = session.selection.contains(item.id)
            let columnID = tableColumn.identifier.rawValue
            switch columnID {
            case ColumnID.name:
                let cell = (tableView.makeView(withIdentifier: NameCell.identifier, owner: nil) as? NameCell) ?? NameCell(frame: .zero)
                cell.identifier = NameCell.identifier
                cell.show(item)
                return cell
            case ColumnID.kind:
                let cell = Self.textCell(columnID, alignment: .left, font: .systemFont(ofSize: 12, weight: .regular), in: tableView)
                cell.setText(item.kind, selected: isSelected)
                return cell
            case ColumnID.size:
                let cell = Self.textCell(columnID, alignment: .right, font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular), in: tableView)
                cell.setText(item.size, selected: isSelected)
                return cell
            case ColumnID.packedSize:
                let cell = Self.textCell(columnID, alignment: .right, font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular), in: tableView)
                cell.setText(item.packedSizeText, selected: isSelected)
                return cell
            case ColumnID.ratio:
                let cell = Self.textCell(columnID, alignment: .right, font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular), in: tableView)
                cell.setText(item.ratioText, selected: isSelected)
                return cell
            default:
                let cell = Self.textCell(columnID, alignment: .left, font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular), in: tableView)
                cell.setText(item.modified, selected: isSelected)
                return cell
            }
        }

        private static func textCell(_ identifier: String, alignment: NSTextAlignment, font: NSFont, in table: NSTableView) -> TextCell {
            let id = NSUserInterfaceItemIdentifier(identifier)
            if let reused = table.makeView(withIdentifier: id, owner: nil) as? TextCell { return reused }
            let cell = TextCell(alignment: alignment, font: font, colorName: "ink3")
            cell.identifier = id
            return cell
        }

        func selectionChanged(_ table: EntryTable) {
            guard !table.applying else { return }
            guard shown?.version == session.rowsVersion, session.viewMode == .list else { return }
            let ids = Set(selectedIDs)
            guard ids != session.selection else { return }
            let index = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
            let lead = rows.indices.contains(index) ? rows[index].id : nil
            session.syncTableSelection(ids, lead: lead, extending: NSEvent.modifierFlags.contains(.shift))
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

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (NSPasteboardWriting)? {
            guard rows.indices.contains(row) else { return nil }
            let wasLocked = !session.canDragOut && session.info?.needsPassword == true
            let writer = session.promise(for: rows[row].id)
            if wasLocked && writer == nil {
                session.notifyLockedDrag()
            }
            return writer
        }

        func tableView(_ tableView: NSTableView, draggingSession: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
            draggingSession.draggingFormation = .pile
            if rowIndexes.count > 1 {
                let badge = DragBadge.badgeImage(count: rowIndexes.count)
                draggingSession.enumerateDraggingItems(options: [], for: tableView, classes: [NSFilePromiseReceiver.self, NSURL.self, NSPasteboardItem.self], searchOptions: [:]) { item, idx, _ in
                    if idx == 0 {
                        let original = item.imageComponentsProvider
                        item.imageComponentsProvider = {
                            var components = original?() ?? []
                            let badgeComp = NSDraggingImageComponent(key: NSDraggingItem.ImageComponentKey(rawValue: "mu.badge"))
                            badgeComp.contents = badge
                            let origin = components.first?.frame ?? NSRect(x: 0, y: 0, width: 48, height: 48)
                            badgeComp.frame = NSRect(
                                x: origin.maxX - badge.size.width * 0.65,
                                y: origin.maxY - badge.size.height * 0.65,
                                width: badge.size.width,
                                height: badge.size.height
                            )
                            components.append(badgeComp)
                            return components
                        }
                    }
                }
            }
        }

        func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
            let urls = (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
            let batchID = String(info.draggingSequenceNumber)
            if validatedBatch?.id != batchID { validatedBatch = (batchID, session.archiveVersion) }
            let overFolder = operation == .on && rows.indices.contains(row) && rows[row].isDirectory
            let target = overFolder ? rows[row].id : session.folder
            let input = DropInput(
                batchID: batchID,
                urls: urls,
                target: .archiveDirectory(sessionID: session.id, nodeID: target),
                modifiers: NSEvent.modifierFlags.contains(.option) ? .option : [],
                archiveVersion: validatedBatch?.version
            )
            let plan = session.planDrop(input)
            if plan.action == .reject {
                clearDropHighlights()
                AppModel.shared.dropOverlay.reset()
                return []
            }

            if plan.action == .append && overFolder {
                if highlightedDropRow != row {
                    if let prev = highlightedDropRow, let rowView = tableView.rowView(atRow: prev, makeIfNecessary: false) as? EntryRowView {
                        rowView.isDropTarget = false
                    }
                    highlightedDropRow = row
                    if let rowView = tableView.rowView(atRow: row, makeIfNecessary: false) as? EntryRowView {
                        rowView.isDropTarget = true
                    }
                }
                AppModel.shared.dropOverlay.update(plan: plan, hoveredFolderNodeID: rows[row].id, sessionID: session.id)
            } else {
                if let prev = highlightedDropRow, let rowView = tableView.rowView(atRow: prev, makeIfNecessary: false) as? EntryRowView {
                    rowView.isDropTarget = false
                }
                highlightedDropRow = nil
                AppModel.shared.dropOverlay.update(plan: plan, hoveredFolderNodeID: nil, sessionID: session.id)
            }
            return .copy
        }

        func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation operation: NSTableView.DropOperation) -> Bool {
            let urls = (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
            let target = operation == .on && rows.indices.contains(row) && rows[row].isDirectory ? rows[row].id : session.folder
            let batchID = String(info.draggingSequenceNumber)
            let expected = validatedBatch?.id == batchID ? validatedBatch?.version : nil
            clearDropHighlights()
            AppModel.shared.dropOverlay.reset()
            guard let expected else { return false }
            return session.drop(urls, into: target, batchID: batchID, expectedVersion: expected)
        }

        func tableView(_ tableView: NSTableView, draggingSession: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            session.endDrag(cancelled: operation.isEmpty)
        }

        // MARK: Actions

        @objc func openFromDoubleClick(_ sender: Any?) {
            guard let table, table.clickedRow >= 0, rows.indices.contains(table.clickedRow) else { return }
            let id = rows[table.clickedRow].id
            open([id])
        }

        func open(_ ids: [Int]? = nil) { session.openItems(ids ?? selectedIDs) }

        func quickLook() { session.quickLook(selectedIDs) }

        func goUp() {
            guard session.canGoUp else { return }
            session.goUp()
        }

        func delete() {
            let ids = selectedIDs
            session.delete(ids)
        }

        // MARK: Menu

        func itemMenu() -> NSMenu? {
            ArchiveContextMenuBuilder.itemMenu(for: session, ids: selectedIDs)
        }

        func blankMenu() -> NSMenu? {
            ArchiveContextMenuBuilder.blankMenu(for: session, model: AppModel.shared)
        }
    }
}

/// Writes one entry, or one folder's worth of them, where the Finder asked for it.
final class EntryPromise: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "MacUnzip.FilePromises"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { Self.queue }

    let nodeID: Int?
    let exportSession: DragExportSession?
    let archive: OpenArchive
    let ids: Set<Int>
    let name: String
    let folder: Bool
    let path: String

    init(archive: OpenArchive, ids: Set<Int>, name: String, folder: Bool, path: String, nodeID: Int? = nil, exportSession: DragExportSession? = nil) {
        self.nodeID = nodeID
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
        if let exportSession, let nodeID {
            do {
                try await exportSession.write(id: nodeID, path: path, folder: folder, to: url)
                return
            } catch is DragExportSession.Abandoned {
                // A receiver may request a promised item after batch cleanup.
                // Use the same direct, ID-based path as an individual promise.
            }
        }
        let destination = url
        guard folder else {
            guard let id = ids.first, archive.info.entries.indices.contains(id) else { throw ArchiveError.corrupted("missing promised entry") }
            try await archive.write(archive.info.entries[id], to: destination)
            return
        }
        try await writeFolder(to: destination)
    }

    private func writeFolder(to destination: URL) async throws {
        guard !ids.isEmpty else {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            return
        }
        let root = try DragExportSession.makeRoot(beside: destination)
        defer { DragExportSession.remove(root) }
        var options = ExtractOptions()
        options.restoreMacMetadata = false
        let outcome = try await archive.extract(to: .folder(root.appendingPathComponent("payload")),
                                                selection: ids, options: options)
        let unpacked = outcome.destination
        guard outcome.report.problems.isEmpty else { throw ArchiveError.corrupted("incomplete promised folder") }
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: unpacked.appendingPathComponent(path), to: destination)
    }

    static func destination(_ supplied: URL, name: String, folder: Bool) -> URL {
        supplied
    }
}

/// The system's own preview panel over files taken out of the archive.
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
