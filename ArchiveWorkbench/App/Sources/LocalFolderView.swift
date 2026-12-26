import AppKit
import ArchiveKit
import QuickLookThumbnailing
import SwiftUI

/// Local filesystem browsing workspace seamlessly coexisting with archive tabs (LG-01 / LG-02 / UX-02).
/// Never invokes `NSWorkspace.shared.icon(forFile:)` or synchronous disk metadata in scroll paths.
struct LocalFolderView: View {
    @Environment(AppModel.self) private var model
    @Bindable var browser: LocalBrowserSession
    @State private var width: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            FolderContextBar(browser: browser)
            Rule()

            HStack(spacing: 0) {
                content
                    .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
                if browser.showsPreview {
                    Rule(vertical: true)
                        .overlay {
                            PaneHandle { browser.resizePane(byDragDelta: $0) }
                                .frame(width: 8)
                        }
                        .zIndex(2)
                    LocalInspectorPane(browser: browser)
                        .frame(width: paneWidth)
                        .frame(maxHeight: .infinity)
                        .background(Theme.dataSurface)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rule()
            LocalStatusBar(browser: browser)
        }
        .background(Theme.dataSurface)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .navigationTitle(browser.directory.lastPathComponent.isEmpty ? SidebarStore.bootVolumeName : browser.directory.lastPathComponent)
    }

    private var paneWidth: CGFloat {
        guard width > 0 else { return browser.paneWidth }
        if width < 960 {
            return min(browser.paneWidth, max(260, min(296, width - 1 - 540)))
        }
        return min(browser.paneWidth, max(280, width - 1 - 300))
    }

    @ViewBuilder
    private var content: some View {
        switch browser.phase {
        case .idle where browser.rows.isEmpty, .loading where browser.rows.isEmpty:
            StateView(
                symbol: "folder",
                title: L("正在读取文件夹…"),
                subtitle: browser.directory.lastPathComponent
            )
            .background(Theme.dataSurface)
        case .denied:
            recoveryState(
                symbol: "lock.shield",
                title: L("没有权限访问此文件夹"),
                subtitle: L("请在系统设置中授予 Mac 解霸访问此位置的权限，或选择其他文件夹。")
            )
        case .offline:
            recoveryState(
                symbol: "externaldrive.badge.xmark",
                title: L("此位置已不可用"),
                subtitle: L("对应磁盘或网络卷可能已被推出或断开连接。")
            )
        case let .failed(message):
            recoveryState(
                symbol: "exclamationmark.triangle",
                title: L("无法读取文件夹"),
                subtitle: message
            )
        default:
            if browser.isEmptyDirectory {
                StateView(
                    symbol: "folder",
                    title: L("这个文件夹是空的"),
                    actionTitle: L("在此新建压缩包…"),
                    action: { model.createArchive(inputs: [], folder: browser.directory) }
                )
                .contentShape(.rect)
                .contextMenu { LocalBlankContextMenuContent(browser: browser) }
                .background(Theme.dataSurface)
            } else if browser.isFilteredEmpty {
                StateView(
                    symbol: "magnifyingglass",
                    title: browser.filter == .archivesOnly ? L("此文件夹中没有压缩包") : L("没有匹配的项目"),
                    actionTitle: L("显示全部文件"),
                    action: {
                        browser.filter = .all
                        browser.searchText = ""
                    }
                )
                .contentShape(.rect)
                .contextMenu { LocalBlankContextMenuContent(browser: browser) }
                .background(Theme.dataSurface)
            } else if browser.viewMode == .list {
                LocalTableView(browser: browser, model: model)
            } else {
                LocalGalleryView(browser: browser)
                    .background(Theme.dataSurface)
            }
        }
    }

    private func recoveryState(symbol: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(Theme.ink3)
                .padding(.bottom, 2)
            Text(title)
                .font(Theme.title)
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.center)
            Text(subtitle)
                .font(Theme.body)
                .foregroundStyle(Theme.ink3)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)

            HStack(spacing: 8) {
                ForEach(Array(browser.recoveryActions.enumerated()), id: \.offset) { _, action in
                    switch action {
                    case .back:
                        Button(L("返回")) { browser.goBack() }
                            .buttonStyle(SecondaryButtonStyle())
                    case .retry:
                        Button(L("重试")) { browser.reload() }
                            .buttonStyle(SecondaryButtonStyle())
                    case .chooseFolder:
                        Button(L("选择文件夹…")) { model.chooseLocalFolder() }
                            .buttonStyle(SecondaryButtonStyle())
                    case .privacySettings:
                        Button(L("打开隐私设置…")) { model.openFilesPrivacySettings() }
                            .buttonStyle(PrimaryButtonStyle())
                    }
                }
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
        .background(Theme.dataSurface)
    }
}

// MARK: - 34pt FolderContextBar

struct FolderContextBar: View {
    @Environment(AppModel.self) private var model
    @Bindable var browser: LocalBrowserSession

    private struct Crumb: Identifiable {
        let id: String
        let name: String
        let url: URL
        let symbol: String?
    }

    private var crumbs: [Crumb] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let dir = browser.directory
        if dir.path == home.path || dir.path.hasPrefix(home.path + "/") {
            var list = [Crumb(id: home.path, name: home.lastPathComponent, url: home, symbol: "house")]
            var cursor = home
            let parts = dir.pathComponents.dropFirst(home.pathComponents.count)
            for part in parts {
                cursor = cursor.appendingPathComponent(part, isDirectory: true)
                list.append(Crumb(id: cursor.path, name: part, url: cursor, symbol: nil))
            }
            return list
        }
        var list = [Crumb(id: "/", name: SidebarStore.bootVolumeName, url: URL(fileURLWithPath: "/", isDirectory: true), symbol: "internaldrive")]
        var cursor = URL(fileURLWithPath: "/", isDirectory: true)
        for part in dir.pathComponents.dropFirst() {
            cursor = cursor.appendingPathComponent(part, isDirectory: true)
            list.append(Crumb(id: cursor.path, name: part, url: cursor, symbol: nil))
        }
        return list
    }

    var body: some View {
        HStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    let items = crumbs
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, crumb in
                        let isLast = index == items.count - 1
                        if index > 0 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(Theme.ink4)
                        }
                        Button {
                            if !isLast { browser.navigate(to: crumb.url) }
                        } label: {
                            HStack(spacing: 4) {
                                if let symbol = crumb.symbol {
                                    Image(systemName: symbol)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(isLast ? Theme.textAccent : Theme.ink3)
                                }
                                Text(crumb.name)
                                    .font(.system(size: 12, weight: isLast ? .semibold : .regular))
                                    .foregroundStyle(isLast ? Theme.ink : Theme.ink2)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 6)
                            .frame(height: 22)
                            .contentShape(.rect)
                        }
                        .buttonStyle(BreadcrumbHoverStyle(active: isLast))
                        .contextMenu {
                            if !isLast {
                                Button(L("进入此文件夹")) { browser.navigate(to: crumb.url) }
                            }
                            Button(L("在新标签页打开")) { model.openFolderInWorkspace(crumb.url, forceNewTab: true) }
                            Divider()
                            Button(L("在 Finder 中显示")) { model.reveal(crumb.url) }
                            Button(L("拷贝路径")) { ArchiveContextMenuBuilder.copyToPasteboard(crumb.url.path) }
                            if model.sidebar.custom.contains(crumb.url.path) {
                                Divider()
                                Button(L("从常用位置移除")) { model.sidebar.removeFavorite(crumb.url) }
                            } else if !model.sidebar.favorites.contains(where: { $0.id == crumb.url.path }) {
                                Divider()
                                Button(L("添加到常用位置")) { model.sidebar.addFavorite(crumb.url) }
                            }
                        }
                    }
                }
            }
            .background(ToolbarFrameAnchor(id: "folderBar.breadcrumb"))
            .accessibilityIdentifier("folderBar.breadcrumb")

            Spacer(minLength: 8)

            Segmented(
                selection: $browser.filter,
                choices: [LocalBrowserSession.Filter.all, .archivesOnly],
                name: { $0 == .all ? L("全部文件") : L("仅压缩包") },
                height: 24,
                anchorID: { $0 == .all ? "folderBar.filter.all" : "folderBar.filter.archivesOnly" }
            ) { filter in
                Text(filter == .all ? L("全部文件") : L("仅压缩包"))
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(Theme.dataSubtle)
        .background(ToolbarFrameAnchor(id: "folderBar.container"))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("folderBar.container")
    }
}

private struct BreadcrumbHoverStyle: ButtonStyle {
    let active: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(hovering && !active ? Theme.rowHover : .clear, in: .rect(cornerRadius: Theme.radiusXS, style: .continuous))
            .onHover { hovering = $0 }
    }
}

// MARK: - 28pt LocalStatusBar

struct LocalStatusBar: View {
    @Environment(AppModel.self) private var model
    @Bindable var browser: LocalBrowserSession

    private var summary: String {
        if !browser.selection.isEmpty {
            if browser.selectedRows.allSatisfy(\.isDirectory) {
                return L("已选 %lld 项", browser.selection.count)
            }
            return L("已选 %lld 项 · 共 %@", browser.selection.count, Format.size(browser.selectedTotalBytes))
        }
        let archiveCount = browser.archiveRowCount
        if archiveCount > 0 {
            return L("共 %lld 项（%lld 个压缩包）", browser.rows.count, archiveCount)
        }
        return L("共 %lld 项", browser.rows.count)
    }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "folder")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.ink3)
                Text(Format.abbreviatedPath(browser.directory))
                    .font(Theme.micro)
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .contentShape(.rect)
            .contextMenu {
                Button(L("在 Finder 中打开当前文件夹")) { model.reveal(browser.directory) }
                Button(L("拷贝当前文件夹路径")) { ArchiveContextMenuBuilder.copyToPasteboard(browser.directory.path) }
            }

            Spacer(minLength: 8)

            Text(summary)
                .font(Theme.micro)
                .monospacedDigit()
                .foregroundStyle(Theme.ink3)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(height: Theme.statusBarHeight)
        .background(Theme.dataSubtle)
        .accessibilityIdentifier("localStatusBar")
    }
}

// MARK: - High-Performance LocalTableView (NSTableView)

struct LocalTableView: View {
    @Bindable var browser: LocalBrowserSession
    let model: AppModel

    var body: some View {
        LocalTableRepresentable(
            browser: browser,
            model: model,
            rows: browser.rows,
            sort: browser.sort,
            selection: browser.selection
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct LocalTableRepresentable: NSViewRepresentable {
    enum ColumnID {
        static let name = SortRule.Key.name.column
        static let kind = SortRule.Key.kind.column
        static let size = SortRule.Key.size.column
        static let modified = SortRule.Key.modified.column
    }

    let browser: LocalBrowserSession
    let model: AppModel
    let rows: [LocalRow]
    let sort: SortRule
    let selection: Set<URL>

    func makeCoordinator() -> Coordinator {
        Coordinator(browser: browser, model: model)
    }

    func makeNSView(context: Context) -> ListContainer {
        let container = ListContainer()
        let scroll = container.scroll
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.ns("dataSurface")

        let table = LocalTable()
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

        let specs: [(id: String, title: String, width: CGFloat, minWidth: CGFloat, alignment: NSTextAlignment, hidden: Bool)] = [
            (ColumnID.name, L("名称"), 440, 220, .left, false),
            (ColumnID.kind, L("种类"), 130, 88, .left, AppPreferences.kindColumnVisibility == .hide),
            (ColumnID.size, L("大小"), 120, 86, .right, false),
            (ColumnID.modified, L("修改日期"), 150, 118, .left, false),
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
        table.rowHeight = 32
        table.intercellSpacing = NSSize(width: 16, height: 0)
        table.style = .fullWidth
        table.selectionHighlightStyle = .none
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.allowsTypeSelect = true
        table.usesAlternatingRowBackgroundColors = false
        table.gridStyleMask = []
        table.backgroundColor = .clear
        table.doubleAction = #selector(Coordinator.openFromDoubleClick(_:))
        table.target = context.coordinator

        scroll.documentView = table
        table.autoresizingMask = [.width]
        return container
    }

    func updateNSView(_ container: ListContainer, context: Context) {
        context.coordinator.apply(rows: rows, sort: sort, selection: selection)
    }

    final class LocalTable: NSTableView {
        weak var coordinator: Coordinator?
        var applying = false
        private var fittedWidth: CGFloat = 0

        override var acceptsFirstResponder: Bool { true }

        override func becomeFirstResponder() -> Bool {
            let result = super.becomeFirstResponder()
            enumerateAvailableRowViews { rowView, _ in rowView.needsDisplay = true }
            return result
        }

        override func resignFirstResponder() -> Bool {
            let result = super.resignFirstResponder()
            enumerateAvailableRowViews { rowView, _ in rowView.needsDisplay = true }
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
            coordinator?.browser.clearSelection()
            return coordinator?.blankMenu()
        }

        override func keyDown(with event: NSEvent) {
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            switch event.keyCode {
            case 49 where modifiers.isEmpty:
                coordinator?.quickLook()
            case 36 where modifiers.isEmpty, 76 where modifiers.isEmpty, 125 where modifiers == .command:
                coordinator?.openSelected()
            case 126 where modifiers == .command:
                coordinator?.browser.goUp()
            case 53 where modifiers.isEmpty:
                if window?.attachedSheet != nil || coordinator?.browser.handleBrowseEscape(hasPrompt: coordinator?.model.prompt != nil) != true {
                    super.keyDown(with: event)
                }
            default:
                super.keyDown(with: event)
            }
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

        func fitColumns() {
            guard let clip = enclosingScrollView?.contentView, let name = tableColumns.first else { return }
            let width = clip.bounds.width
            guard width > 0 else { return }
            if let kindCol = tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(ColumnID.kind)) {
                let shouldHide: Bool = switch AppPreferences.kindColumnVisibility {
                case .auto: width < 620
                case .show: false
                case .hide: true
                }
                if kindCol.isHidden != shouldHide { kindCol.isHidden = shouldHide }
            }
            if let modifiedCol = tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(ColumnID.modified)) {
                let hideModified = width < 460
                if modifiedCol.isHidden != hideModified { modifiedCol.isHidden = hideModified }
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

    final class LocalNameCell: NSTableCellView {
        static let identifier = NSUserInterfaceItemIdentifier("mu.local.name")
        private let iconView = NSImageView()
        private let label = NSTextField(labelWithString: "")
        private let badgeBox = NSView()
        private let badgeLabel = NSTextField(labelWithString: "")

        override init(frame: NSRect) {
            super.init(frame: frame)
            iconView.imageScaling = .scaleProportionallyDown
            label.lineBreakMode = .byTruncatingMiddle
            label.textColor = Theme.ns("ink")

            badgeBox.wantsLayer = true
            badgeBox.layer?.cornerRadius = Theme.radiusXS
            badgeBox.layer?.borderWidth = 0.75
            badgeBox.isHidden = true

            badgeLabel.font = .systemFont(ofSize: 10.5, weight: .medium)
            badgeLabel.textColor = Theme.ns("ink2")
            badgeLabel.alignment = .center

            iconView.translatesAutoresizingMaskIntoConstraints = false
            label.translatesAutoresizingMaskIntoConstraints = false
            badgeBox.translatesAutoresizingMaskIntoConstraints = false
            badgeLabel.translatesAutoresizingMaskIntoConstraints = false

            badgeBox.addSubview(badgeLabel)
            addSubview(iconView)
            addSubview(label)
            addSubview(badgeBox)
            textField = label

            NSLayoutConstraint.activate([
                iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
                iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
                iconView.widthAnchor.constraint(equalToConstant: 20),
                iconView.heightAnchor.constraint(equalToConstant: 20),

                label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
                label.trailingAnchor.constraint(lessThanOrEqualTo: badgeBox.leadingAnchor, constant: -8),
                label.centerYAnchor.constraint(equalTo: centerYAnchor),

                badgeBox.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                badgeBox.centerYAnchor.constraint(equalTo: centerYAnchor),
                badgeBox.heightAnchor.constraint(equalToConstant: 18),

                badgeLabel.leadingAnchor.constraint(equalTo: badgeBox.leadingAnchor, constant: 6),
                badgeLabel.trailingAnchor.constraint(equalTo: badgeBox.trailingAnchor, constant: -6),
                badgeLabel.centerYAnchor.constraint(equalTo: badgeBox.centerYAnchor),
            ])
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            label.textColor = Theme.ns("ink")
            badgeLabel.textColor = Theme.ns("ink2")
            effectiveAppearance.performAsCurrentDrawingAppearance {
                badgeBox.layer?.backgroundColor = Theme.ns("dataSubtle").cgColor
                badgeBox.layer?.borderColor = Theme.ns("line").cgColor
            }
        }

        func show(_ row: LocalRow) {
            let key = row.isDirectory ? "folder" : row.url.pathExtension.lowercased()
            iconView.image = Icons.icon(key, size: 20)
            label.stringValue = row.name
            label.font = .systemFont(ofSize: 13, weight: row.isDirectory ? .medium : .regular)
            label.textColor = row.isHidden ? Theme.ns("ink3") : Theme.ns("ink")
            toolTip = row.url.path

            if let badge = row.archiveBadgeText {
                badgeLabel.stringValue = badge
                badgeBox.isHidden = false
                effectiveAppearance.performAsCurrentDrawingAppearance {
                    badgeBox.layer?.backgroundColor = Theme.ns("dataSubtle").cgColor
                    badgeBox.layer?.borderColor = Theme.ns("line").cgColor
                }
            } else {
                badgeBox.isHidden = true
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let browser: LocalBrowserSession
        let model: AppModel
        weak var table: LocalTable?
        private var rows: [LocalRow] = []
        private var currentSort: SortRule?
        private var currentSelection: Set<URL> = []

        init(browser: LocalBrowserSession, model: AppModel) {
            self.browser = browser
            self.model = model
        }

        func apply(rows newRows: [LocalRow], sort: SortRule, selection: Set<URL>) {
            guard let table else { return }
            table.applying = true
            defer { table.applying = false }

            let descriptors = [NSSortDescriptor(key: sort.key.column, ascending: sort.ascending)]
            if currentSort != sort, table.sortDescriptors != descriptors {
                currentSort = sort
                table.sortDescriptors = descriptors
                table.headerView?.needsDisplay = true
            }

            let reloaded = rows != newRows
            if reloaded {
                rows = newRows
                table.reloadData()
            }
            if reloaded || currentSelection != selection {
                currentSelection = selection
                let indices = IndexSet(rows.indices.filter { selection.contains(rows[$0].id) })
                table.selectRowIndexes(indices, byExtendingSelection: false)
                table.enumerateAvailableRowViews { rowView, _ in rowView.needsDisplay = true }
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { EntryRowView() }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard rows.indices.contains(row), let tableColumn else { return nil }
            let item = rows[row]
            let isSelected = browser.selection.contains(item.id)
            let columnID = tableColumn.identifier.rawValue
            switch columnID {
            case ColumnID.name:
                let cell = (tableView.makeView(withIdentifier: LocalNameCell.identifier, owner: nil) as? LocalNameCell)
                    ?? LocalNameCell(frame: .zero)
                cell.identifier = LocalNameCell.identifier
                cell.show(item)
                return cell
            case ColumnID.kind:
                let cell = Self.textCell(columnID, alignment: .left, font: .systemFont(ofSize: 12), in: tableView)
                cell.setText(Format.kind(isDirectory: item.isDirectory, isSymlink: false, ext: item.url.pathExtension.lowercased()), selected: isSelected)
                return cell
            case ColumnID.size:
                let cell = Self.textCell(columnID, alignment: .right, font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular), in: tableView)
                cell.setText(item.isDirectory ? "—" : Format.size(UInt64(max(0, item.size))), selected: isSelected)
                return cell
            default:
                let cell = Self.textCell(columnID, alignment: .left, font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular), in: tableView)
                let modified = item.modified.map { Int64($0.timeIntervalSince1970) }
                cell.setText(Format.date(modified), selected: isSelected)
                return cell
            }
        }

        private static func textCell(_ id: String, alignment: NSTextAlignment, font: NSFont, in table: NSTableView) -> EntryTableRepresentable.TextCell {
            let identifier = NSUserInterfaceItemIdentifier("mu.local.\(id)")
            if let existing = table.makeView(withIdentifier: identifier, owner: nil) as? EntryTableRepresentable.TextCell {
                return existing
            }
            let cell = EntryTableRepresentable.TextCell(alignment: alignment, font: font)
            cell.identifier = identifier
            return cell
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard let table, !table.applying else { return }
            selectionChanged(table)
        }

        func selectionChanged(_ table: NSTableView) {
            let urls = Set(table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil })
            let lead = table.selectedRow >= 0 && rows.indices.contains(table.selectedRow) ? rows[table.selectedRow].id : nil
            let extending = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
            currentSelection = urls
            browser.syncTableSelection(urls, lead: lead, extending: extending)
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard let descriptor = tableView.sortDescriptors.first,
                  let key = SortRule.Key.allCases.first(where: { $0.column == descriptor.key }) else { return }
            browser.sort = SortRule(key: key, ascending: descriptor.ascending)
            tableView.headerView?.needsDisplay = true
        }

        @objc func openFromDoubleClick(_ sender: Any?) {
            guard let table, table.clickedRow >= 0 else { return }
            openSelected()
        }

        func openSelected() {
            let selected = browser.selectedRows
            guard !selected.isEmpty else { return }
            if selected.count == 1 {
                let row = selected[0]
                if row.isDirectory || row.isArchive {
                    model.openLocalRow(row)
                } else {
                    NSWorkspace.shared.open(row.url)
                }
            } else if selected.allSatisfy(\.isArchive) {
                model.openLocalArchivesInTabs(selected.map(\.url))
            }
        }

        func quickLook() {
            let files = browser.selectedRows.filter { !$0.isDirectory }.map(\.url)
            guard !files.isEmpty else { return }
            QuickLookPanel.shared.show(files)
        }

        func itemMenu() -> NSMenu? {
            LocalContextMenuBuilder.itemMenu(for: browser, rows: browser.selectedRows, model: model)
        }

        func blankMenu() -> NSMenu? {
            LocalContextMenuBuilder.blankMenu(for: browser, model: model)
        }
    }
}

// MARK: - LocalGalleryView

struct LocalGalleryView: View {
    @Environment(AppModel.self) private var model
    @Bindable var browser: LocalBrowserSession

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 128, maximum: 164), spacing: 12)], alignment: .leading, spacing: 12) {
                ForEach(browser.rows) { row in
                    LocalGalleryCell(row: row, browser: browser, model: model)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(Theme.dataSurface)
        .contentShape(.rect)
        .onTapGesture { browser.clearSelection() }
        .contextMenu { LocalBlankContextMenuContent(browser: browser) }
    }
}

private struct LocalGalleryCell: View {
    @Environment(\.colorScheme) private var scheme
    let row: LocalRow
    @Bindable var browser: LocalBrowserSession
    let model: AppModel
    @State private var thumbnail: NSImage?
    @State private var hovering = false

    private var selected: Bool { browser.selection.contains(row.id) }
    private var iconKey: String { row.isDirectory ? "folder" : row.url.pathExtension.lowercased() }

    var body: some View {
        let cellShape = RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous)
        let thumbShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        VStack(spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                Color.clear
                    .frame(width: 108, height: 84)
                    .overlay {
                        if let thumbnail {
                            Image(nsImage: thumbnail)
                                .resizable()
                                .scaledToFit()
                                .clipShape(thumbShape)
                                .overlay(thumbShape.strokeBorder(Theme.line, lineWidth: 0.75))
                        } else {
                            Image(nsImage: Icons.icon(iconKey, size: row.isDirectory ? 64 : 56))
                                .resizable()
                                .frame(width: row.isDirectory ? 64 : 56, height: row.isDirectory ? 64 : 56)
                        }
                    }
                if let badge = row.archiveBadgeText {
                    Badge(badge, tone: .plain)
                        .offset(x: -4, y: -4)
                }
            }
            VStack(spacing: 2) {
                Text(row.name)
                    .font(Theme.caption.weight(selected ? .medium : .regular))
                    .foregroundStyle(selected ? Theme.ink : Theme.ink2)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .truncationMode(.middle)
                Text(row.isDirectory ? L("文件夹") : Format.size(UInt64(max(0, row.size))))
                    .font(Theme.micro)
                    .foregroundStyle(selected ? Theme.ink2 : Theme.ink3)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 142, alignment: .top)
        .background(selected ? Theme.rowSelected : (hovering ? Theme.rowHover : .clear), in: cellShape)
        .overlay(cellShape.strokeBorder(selected ? Theme.accentLine : .clear, lineWidth: 1))
        .contentShape(cellShape)
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) {
            if row.isDirectory || row.isArchive { model.openLocalRow(row) }
            else { NSWorkspace.shared.open(row.url) }
        }
        .onTapGesture(count: 1) {
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            browser.select(row.id, modifiers: flags)
        }
        .contextMenu {
            LocalItemContextMenuContent(browser: browser, row: row, model: model)
        }
        .task(id: row.url) {
            guard !row.isDirectory, Media.isMedia(row.name) else { return }
            let request = QLThumbnailGenerator.Request(fileAt: row.url, size: CGSize(width: 220, height: 180), scale: 2, representationTypes: [.thumbnail])
            if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
                thumbnail = rep.nsImage
            }
        }
    }
}

// MARK: - LocalInspectorPane

struct LocalInspectorPane: View {
    @Environment(AppModel.self) private var model
    @Bindable var browser: LocalBrowserSession
    @State private var closeHover = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Segmented(
                    selection: $browser.inspectorTab,
                    choices: [DocumentSession.InspectorTab.preview, .info],
                    name: { $0 == .preview ? L("预览") : L("信息") },
                    height: 26
                ) { pane in
                    Text(pane == .preview ? L("预览") : L("信息"))
                }
                HStack {
                    Spacer(minLength: 0)
                    Button { browser.closeInspector() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(closeHover ? Theme.ink : Theme.ink3)
                            .frame(width: 24, height: 24)
                            .background(closeHover ? Theme.rowHover : .clear, in: .circle)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .onHover { closeHover = $0 }
                    .help(L("关闭检查器"))
                    .accessibilityLabel(L("关闭检查器"))
                }
                .padding(.trailing, 10)
            }
            .frame(height: 38)
            .background(Theme.dataSurface)
            Rule()

            switch browser.inspectorTab {
            case .preview:
                previewContent
            case .info:
                infoContent
            }
        }
        .background(Theme.dataSurface)
    }

    @ViewBuilder
    private var previewContent: some View {
        let selected = browser.selectedRows
        if selected.isEmpty {
            StateView(symbol: "eye", title: L("选择一个项目来预览"), subtitle: L("按空格键也可以用 Quick Look 预览"))
        } else if selected.count > 1 {
            let archiveCount = selected.count(where: \.isArchive)
            VStack(spacing: 12) {
                Image(systemName: "square.stack.3d.up")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(Theme.ink3)
                Text(L("已选 %lld 项", selected.count))
                    .font(Theme.section)
                Text(Format.size(browser.selectedTotalBytes))
                    .font(Theme.caption)
                    .foregroundStyle(Theme.ink3)
                    .monospacedDigit()
                HStack(spacing: 8) {
                    if archiveCount == selected.count {
                        Button(L("批量解压到…")) { Task { await model.performLocalAction(.extractTo) } }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                    Button(L("压缩为…")) { Task { await model.performLocalAction(.compress) } }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(20)
        } else if let row = selected.first {
            VStack(spacing: 0) {
                if row.isDirectory {
                    ScrollView {
                        VStack(spacing: 10) {
                            Image(nsImage: Icons.icon("folder", size: 64))
                                .resizable()
                                .frame(width: 64, height: 64)
                            Text(row.name)
                                .font(Theme.section)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .textSelection(.enabled)
                        }
                        .padding(24)
                        .frame(maxWidth: .infinity, minHeight: 220)
                    }
                } else {
                    QuickLookPreview(url: row.url)
                        .clipShape(.rect(cornerRadius: Theme.radiusSM, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous).strokeBorder(Theme.line, lineWidth: 0.75))
                        .padding(12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                Rule()
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L("种类")).font(Theme.micro).foregroundStyle(Theme.ink3)
                        Spacer()
                        Text(Format.kind(isDirectory: row.isDirectory, isSymlink: false, ext: row.url.pathExtension.lowercased()))
                            .font(Theme.caption).foregroundStyle(Theme.ink2)
                    }
                    if !row.isDirectory {
                        HStack {
                            Text(L("大小")).font(Theme.micro).foregroundStyle(Theme.ink3)
                            Spacer()
                            Text(Format.size(UInt64(max(0, row.size)))).font(Theme.caption).foregroundStyle(Theme.ink2).monospacedDigit()
                        }
                    }
                    HStack {
                        Text(L("修改日期")).font(Theme.micro).foregroundStyle(Theme.ink3)
                        Spacer()
                        Text(Format.date(row.modified.map { Int64($0.timeIntervalSince1970) })).font(Theme.caption).foregroundStyle(Theme.ink2).monospacedDigit()
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Theme.dataSubtle)
                Rule()

                HStack(spacing: 8) {
                    if row.isArchive {
                        Button(L("浏览")) { model.openLocalRow(row) }
                        Button(L("解压到…")) { Task { await model.performLocalAction(.extractTo) } }
                    } else if row.isDirectory {
                        Button(L("打开")) { browser.navigate(to: row.url) }
                        Button(L("压缩为 ZIP")) { Task { await model.performLocalAction(.quickZip) } }
                    } else {
                        Button(L("快速查看")) { QuickLookPanel.shared.show([row.url]) }
                        Button(L("打开")) { NSWorkspace.shared.open(row.url) }
                        Spacer(minLength: 0)
                        Button(L("压缩")) { Task { await model.performLocalAction(.quickZip) } }
                    }
                }
                .buttonStyle(SecondaryButtonStyle())
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var infoContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let row = browser.selectedRows.first, browser.selectedRows.count == 1 {
                    Text(row.name).font(Theme.section).textSelection(.enabled)
                    if let badge = row.archiveBadgeText { Badge(badge, tone: .plain) }
                    Rule()
                    infoLine(L("位置"), row.url.path)
                    infoLine(L("种类"), Format.kind(isDirectory: row.isDirectory, isSymlink: false, ext: row.url.pathExtension.lowercased()))
                    if !row.isDirectory {
                        infoLine(L("大小"), Format.detailedSize(UInt64(max(0, row.size))))
                    }
                    infoLine(L("修改日期"), Format.date(row.modified.map { Int64($0.timeIntervalSince1970) }))
                    Rule()
                    HStack(spacing: 8) {
                        Button(L("在 Finder 中显示")) { model.reveal(row.url) }
                        Button(L("拷贝路径")) { ArchiveContextMenuBuilder.copyToPasteboard(row.url.path) }
                    }
                    .buttonStyle(SecondaryButtonStyle(small: true))
                } else {
                    Text(browser.directory.lastPathComponent.isEmpty ? SidebarStore.bootVolumeName : browser.directory.lastPathComponent)
                        .font(Theme.section)
                    Rule()
                    infoLine(L("位置"), browser.directory.path)
                    infoLine(L("项目数"), L("%lld 项", browser.rows.count))
                    infoLine(L("压缩包"), L("%lld 个", browser.archiveRowCount))
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func infoLine(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(Theme.micro).foregroundStyle(Theme.ink3)
            Text(value).font(Theme.caption).foregroundStyle(Theme.ink2).textSelection(.enabled)
        }
    }
}

// MARK: - UX-02 Local Context Menus

@MainActor
enum LocalContextMenuBuilder {
    private static func action(
        _ title: String,
        symbol: String? = nil,
        keyEquivalent: String = "",
        modifiers: NSEvent.ModifierFlags = [],
        state: NSControl.StateValue = .off,
        isEnabled: Bool = true,
        handler: @escaping @MainActor () -> Void
    ) -> NSMenuItem {
        let item = LocalMenuItem(title: title, keyEquivalent: keyEquivalent, handler: handler)
        item.keyEquivalentModifierMask = modifiers
        item.state = state
        item.isEnabled = isEnabled
        if let symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        return item
    }

    static func itemMenu(for browser: LocalBrowserSession, rows: [LocalRow], model: AppModel) -> NSMenu? {
        guard !rows.isEmpty else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let urls = rows.map(\.url)
        let archives = rows.filter(\.isArchive)
        let allArchives = archives.count == rows.count

        if rows.count == 1, let row = rows.first {
            if row.isArchive {
                menu.addItem(action(L("在新标签页打开"), symbol: "doc.zipper") { model.openLocalRow(row) })
                menu.addItem(action(L("快速查看"), symbol: "eye", keyEquivalent: " ") { QuickLookPanel.shared.show([row.url]) })
                menu.addItem(.separator())
                menu.addItem(action(L("快速解压到当前文件夹"), symbol: "bolt", keyEquivalent: "e", modifiers: [.command, .option]) {
                    Task { await model.performLocalAction(.extractHere) }
                })
                menu.addItem(action(L("解压到…"), symbol: "arrow.down.circle", keyEquivalent: "E", modifiers: [.command, .shift]) {
                    Task { await model.performLocalAction(.extractTo) }
                })
                menu.addItem(.separator())
                let ext = row.url.pathExtension.lowercased()
                let isNative = ext == "zip" || ext == "7z"
                menu.addItem(action(isNative ? L("加密或修改密码…") : L("另存为加密压缩包…"), symbol: "lock") {
                    model.presentLocalProtectionSheet(for: row.url)
                })
            } else if row.isDirectory {
                menu.addItem(action(L("打开文件夹"), symbol: "folder") { browser.navigate(to: row.url) })
                menu.addItem(action(L("在新标签页打开文件夹"), symbol: "plus.rectangle.on.folder") {
                    model.openFolderInWorkspace(row.url, forceNewTab: true)
                })
                menu.addItem(.separator())
                menu.addItem(action(L("快速压缩为 ZIP"), symbol: "doc.zipper") { Task { await model.performLocalAction(.quickZip) } })
                menu.addItem(action(L("压缩为…"), symbol: "archivebox") { Task { await model.performLocalAction(.compress) } })
                menu.addItem(action(L("加密压缩为…"), symbol: "lock") { Task { await model.performLocalAction(.compressEncrypted) } })
            } else {
                menu.addItem(action(L("用默认应用打开"), symbol: "arrow.up.forward.app") { NSWorkspace.shared.open(row.url) })
                menu.addItem(action(L("快速查看"), symbol: "eye", keyEquivalent: " ") { QuickLookPanel.shared.show([row.url]) })
                menu.addItem(.separator())
                menu.addItem(action(L("快速压缩为 ZIP"), symbol: "doc.zipper") { Task { await model.performLocalAction(.quickZip) } })
                menu.addItem(action(L("压缩为…"), symbol: "archivebox") { Task { await model.performLocalAction(.compress) } })
                menu.addItem(action(L("加密压缩为…"), symbol: "lock") { Task { await model.performLocalAction(.compressEncrypted) } })
            }
        } else if allArchives {
            menu.addItem(action(L("在新标签页全部打开"), symbol: "doc.zipper") { model.openLocalArchivesInTabs(urls) })
            menu.addItem(.separator())
            menu.addItem(action(L("批量解压到当前文件夹"), symbol: "bolt") { Task { await model.performLocalAction(.extractHere) } })
            menu.addItem(action(L("批量统一解压到…"), symbol: "arrow.down.circle") { Task { await model.performLocalAction(.extractTo) } })
        } else {
            menu.addItem(action(L("快速压缩为 ZIP"), symbol: "doc.zipper") { Task { await model.performLocalAction(.quickZip) } })
            menu.addItem(action(L("压缩为…"), symbol: "archivebox") { Task { await model.performLocalAction(.compress) } })
            menu.addItem(action(L("加密压缩为…"), symbol: "lock") { Task { await model.performLocalAction(.compressEncrypted) } })
            if !archives.isEmpty {
                menu.addItem(.separator())
                menu.addItem(action(L("仅批量解压其中的 %lld 个压缩包…", archives.count), symbol: "arrow.down.circle") {
                    Task { await model.performFinderAction(.extractTo, on: archives.map(\.url)) }
                })
            }
        }

        menu.addItem(.separator())
        menu.addItem(action(L("在 Finder 中显示"), symbol: "folder") { NSWorkspace.shared.activateFileViewerSelecting(urls) })
        menu.addItem(action(L("拷贝路径"), symbol: "doc.on.doc") {
            ArchiveContextMenuBuilder.copyToPasteboard(urls.map(\.path).joined(separator: "\n"))
        })
        return menu
    }

    static func blankMenu(for browser: LocalBrowserSession, model: AppModel) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(action(L("在此新建压缩包…"), symbol: "archivebox") {
            model.createArchive(inputs: [], folder: browser.directory)
        })
        menu.addItem(action(L("刷新"), symbol: "arrow.clockwise", keyEquivalent: "r", modifiers: .command) {
            browser.reload()
        })
        menu.addItem(.separator())

        let sortItem = NSMenuItem(title: L("排序方式"), action: nil, keyEquivalent: "")
        sortItem.image = NSImage(systemSymbolName: "arrow.up.arrow.down", accessibilityDescription: nil)
        let sortSub = NSMenu()
        sortSub.autoenablesItems = false
        for key in SortRule.Key.allCases {
            sortSub.addItem(action(ArchiveContextMenuBuilder.sortTitle(for: key), state: browser.sort.key == key ? .on : .off) {
                browser.sort = SortRule(key: key, ascending: browser.sort.ascending)
            })
        }
        sortSub.addItem(.separator())
        sortSub.addItem(action(L("升序"), state: browser.sort.ascending ? .on : .off) {
            browser.sort = SortRule(key: browser.sort.key, ascending: true)
        })
        sortSub.addItem(action(L("降序"), state: browser.sort.ascending ? .off : .on) {
            browser.sort = SortRule(key: browser.sort.key, ascending: false)
        })
        sortItem.submenu = sortSub
        menu.addItem(sortItem)

        let filterItem = NSMenuItem(title: L("筛选显示"), action: nil, keyEquivalent: "")
        filterItem.image = NSImage(systemSymbolName: "line.3.horizontal.decrease.circle", accessibilityDescription: nil)
        let filterSub = NSMenu()
        filterSub.autoenablesItems = false
        filterSub.addItem(action(L("全部文件"), state: browser.filter == .all ? .on : .off) { browser.filter = .all })
        filterSub.addItem(action(L("仅压缩包"), state: browser.filter == .archivesOnly ? .on : .off) { browser.filter = .archivesOnly })
        filterItem.submenu = filterSub
        menu.addItem(filterItem)

        menu.addItem(action(L("显示隐藏文件"), keyEquivalent: ".", modifiers: [.command, .shift], state: browser.showHiddenFiles ? .on : .off) {
            browser.showHiddenFiles.toggle()
        })
        menu.addItem(action(L("全选"), symbol: "checkmark.square", isEnabled: !browser.rows.isEmpty) {
            browser.selectAll()
        })
        menu.addItem(.separator())
        menu.addItem(action(L("在 Finder 中打开当前文件夹"), symbol: "folder") { model.reveal(browser.directory) })
        menu.addItem(action(L("拷贝当前文件夹路径"), symbol: "doc.on.doc") {
            ArchiveContextMenuBuilder.copyToPasteboard(browser.directory.path)
        })
        return menu
    }

    @MainActor
    private final class LocalMenuItem: NSMenuItem {
        private let handler: @MainActor () -> Void
        init(title: String, keyEquivalent: String, handler: @escaping @MainActor () -> Void) {
            self.handler = handler
            super.init(title: title, action: #selector(invoke), keyEquivalent: keyEquivalent)
            target = self
        }
        required init(coder: NSCoder) { fatalError("unused") }
        @objc private func invoke() { handler() }
    }
}

struct LocalBlankContextMenuContent: View {
    @Environment(AppModel.self) private var model
    @Bindable var browser: LocalBrowserSession

    var body: some View {
        Button(L("在此新建压缩包…")) { model.createArchive(inputs: [], folder: browser.directory) }
        Button(L("刷新")) { browser.reload() }
        Divider()
        Menu(L("排序方式")) {
            ForEach(SortRule.Key.allCases, id: \.rawValue) { key in
                Button {
                    browser.sort = SortRule(key: key, ascending: browser.sort.ascending)
                } label: {
                    if browser.sort.key == key { Label(ArchiveContextMenuBuilder.sortTitle(for: key), systemImage: "checkmark") }
                    else { Text(ArchiveContextMenuBuilder.sortTitle(for: key)) }
                }
            }
            Divider()
            Button { browser.sort = SortRule(key: browser.sort.key, ascending: true) } label: {
                if browser.sort.ascending { Label(L("升序"), systemImage: "checkmark") } else { Text(L("升序")) }
            }
            Button { browser.sort = SortRule(key: browser.sort.key, ascending: false) } label: {
                if !browser.sort.ascending { Label(L("降序"), systemImage: "checkmark") } else { Text(L("降序")) }
            }
        }
        Menu(L("筛选显示")) {
            Button { browser.filter = .all } label: {
                if browser.filter == .all { Label(L("全部文件"), systemImage: "checkmark") } else { Text(L("全部文件")) }
            }
            Button { browser.filter = .archivesOnly } label: {
                if browser.filter == .archivesOnly { Label(L("仅压缩包"), systemImage: "checkmark") } else { Text(L("仅压缩包")) }
            }
        }
        Toggle(L("显示隐藏文件"), isOn: $browser.showHiddenFiles)
        Button(L("全选")) { browser.selectAll() }
            .disabled(browser.rows.isEmpty)
        Divider()
        Button(L("在 Finder 中打开当前文件夹")) { model.reveal(browser.directory) }
        Button(L("拷贝当前文件夹路径")) { ArchiveContextMenuBuilder.copyToPasteboard(browser.directory.path) }
    }
}

private struct LocalItemContextMenuContent: View {
    @Bindable var browser: LocalBrowserSession
    let row: LocalRow
    let model: AppModel

    var body: some View {
        let rows = browser.selection.contains(row.id) ? browser.selectedRows : [row]
        if rows.count == 1 {
            if row.isArchive {
                Button(L("在新标签页打开")) { model.openLocalRow(row) }
                Button(L("快速查看")) { QuickLookPanel.shared.show([row.url]) }
                Divider()
                Button(L("快速解压到当前文件夹")) {
                    Task { await model.performFinderAction(.extractHere, on: [row.url]) }
                }
                Button(L("解压到…")) {
                    Task { await model.performFinderAction(.extractTo, on: [row.url]) }
                }
                Divider()
                let ext = row.url.pathExtension.lowercased()
                Button(ext == "zip" || ext == "7z" ? L("加密或修改密码…") : L("另存为加密压缩包…")) {
                    model.presentLocalProtectionSheet(for: row.url)
                }
            } else if row.isDirectory {
                Button(L("打开文件夹")) { browser.navigate(to: row.url) }
                Button(L("在新标签页打开文件夹")) { model.openFolderInWorkspace(row.url, forceNewTab: true) }
                Divider()
                Button(L("快速压缩为 ZIP")) {
                    Task { await model.quickCompress([row.url], format: .zip, folder: browser.directory) }
                }
                Button(L("压缩为…")) { model.createArchive(inputs: [row.url]) }
                Button(L("加密压缩为…")) {
                    let create = CreateModel(inputs: [row.url], in: model, format: .zip)
                    create.encrypt = true
                    model.enqueuePrompt(.create(create))
                }
            } else {
                Button(L("用默认应用打开")) { NSWorkspace.shared.open(row.url) }
                Button(L("快速查看")) { QuickLookPanel.shared.show([row.url]) }
                Divider()
                Button(L("快速压缩为 ZIP")) {
                    Task { await model.quickCompress([row.url], format: .zip, folder: browser.directory) }
                }
                Button(L("压缩为…")) { model.createArchive(inputs: [row.url]) }
                Button(L("加密压缩为…")) {
                    let create = CreateModel(inputs: [row.url], in: model, format: .zip)
                    create.encrypt = true
                    model.enqueuePrompt(.create(create))
                }
            }
        } else {
            let archives = rows.filter(\.isArchive)
            if archives.count == rows.count {
                Button(L("在新标签页全部打开")) { model.openLocalArchivesInTabs(rows.map(\.url)) }
                Divider()
                Button(L("批量解压到当前文件夹")) { Task { await model.performLocalAction(.extractHere) } }
                Button(L("批量统一解压到…")) { Task { await model.performLocalAction(.extractTo) } }
            } else {
                Button(L("快速压缩为 ZIP")) { Task { await model.performLocalAction(.quickZip) } }
                Button(L("压缩为…")) { Task { await model.performLocalAction(.compress) } }
                Button(L("加密压缩为…")) { Task { await model.performLocalAction(.compressEncrypted) } }
                if !archives.isEmpty {
                    Divider()
                    Button(L("仅批量解压其中的 %lld 个压缩包…", archives.count)) {
                        Task { await model.performFinderAction(.extractTo, on: archives.map(\.url)) }
                    }
                }
            }
        }
        Divider()
        Button(L("在 Finder 中显示")) { NSWorkspace.shared.activateFileViewerSelecting(rows.map(\.url)) }
        Button(L("拷贝路径")) { ArchiveContextMenuBuilder.copyToPasteboard(rows.map(\.url.path).joined(separator: "\n")) }
    }
}
