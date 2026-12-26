import AppKit
import ArchiveKit
import SwiftUI
import UniformTypeIdentifiers

/// Dedicated `30pt` Safari/Finder-style tab strip beneath the unified toolbar (LG-02: zero edge color bars).
/// Preserves `ToolbarFrameAnchor(id: "tabStrip")` so `WindowDropAdapter` hits `.tabBar` precisely.
struct WorkspaceTabBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @State private var hoveredTabID: UUID?
    @State private var draggingTabID: UUID?
    @State private var trackWidth: CGFloat = 0

    private let minTabWidth: CGFloat = 112
    private let maxTabWidth: CGFloat = 224
    private let minCompactWidth: CGFloat = 112

    private var isOverflowing: Bool {
        guard trackWidth > 0 else { return false }
        return CGFloat(model.tabs.count) * minCompactWidth > trackWidth + 1
    }

    private func tabWidth(for count: Int, in width: CGFloat) -> CGFloat {
        guard count > 0, width > 0 else { return 160 }
        let cap: CGFloat = count <= 4 ? maxTabWidth : 168
        let computed = floor(width / CGFloat(count))
        return min(cap, max(minTabWidth, computed))
    }

    var body: some View {
        HStack(spacing: 0) {
            GeometryReader { proxy in
                let tabs = model.tabs
                let width = tabWidth(for: tabs.count, in: proxy.size.width)
                ScrollViewReader { scrollProxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                                let selected = tab.id == model.selectedID
                                let nextTab = index + 1 < tabs.count ? tabs[index + 1] : nil
                                let hideTrailingDivider = nextTab == nil
                                    || selected
                                    || hoveredTabID == tab.id
                                    || nextTab?.id == model.selectedID
                                    || (nextTab != nil && hoveredTabID == nextTab?.id)

                                WorkspaceTabItem(
                                    tab: tab,
                                    selected: selected,
                                    hovering: hoveredTabID == tab.id,
                                    showsClose: !(tab.isHome && tabs.count == 1),
                                    onHover: { inside in
                                        if inside { hoveredTabID = tab.id }
                                        else if hoveredTabID == tab.id { hoveredTabID = nil }
                                    }
                                )
                                .frame(width: width, height: 24)
                                .id(tab.id)
                                .background(ToolbarFrameAnchor(id: "tabBar.item.\(tab.id.uuidString)"))
                                .accessibilityIdentifier("tabBar.item.\(tab.id.uuidString)")
                                .onDrag {
                                    draggingTabID = tab.id
                                    return NSItemProvider(object: "macunzip-tab:\(tab.id.uuidString)" as NSString)
                                }
                                .onDrop(
                                    of: [.plainText],
                                    delegate: TabReorderDropDelegate(
                                        targetID: tab.id,
                                        draggingID: $draggingTabID,
                                        model: model
                                    )
                                )

                                if !hideTrailingDivider {
                                    Rectangle()
                                        .fill(Theme.lineStrong.opacity(scheme == .dark ? 0.65 : 0.75))
                                        .frame(width: 1, height: 14)
                                } else if nextTab != nil {
                                    Color.clear.frame(width: 1, height: 14)
                                }
                            }
                        }
                        .padding(.vertical, 3)
                        .frame(minWidth: proxy.size.width, alignment: .leading)
                    }
                    .onAppear { scrollToSelected(using: scrollProxy) }
                    .onChange(of: model.selectedID) { _, _ in scrollToSelected(using: scrollProxy) }
                    .onChange(of: model.tabs.map(\.id)) { _, _ in scrollToSelected(using: scrollProxy) }
                }
                .onAppear { trackWidth = proxy.size.width }
                .onChange(of: proxy.size.width) { _, newValue in trackWidth = newValue }
            }
            .padding(.leading, 8)
            .padding(.trailing, 4)

            Rectangle()
                .fill(Theme.line)
                .frame(width: 1, height: 14)
                .padding(.horizontal, 4)

            HStack(spacing: 2) {
                if isOverflowing {
                    overflowMenu
                }
                newTabButton
            }
            .padding(.trailing, 8)
        }
        .frame(height: Theme.tabStripHeight)
        .background(Theme.dataSubtle)
        .overlay {
            if model.dropOverlay.isTabBarTarget {
                let shape = RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous)
                ZStack {
                    shape
                        .fill(Theme.accentSoft.opacity(0.72))
                        .overlay(
                            shape.strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                        )
                        .padding(2)
                    Text(L("释放以在新标签页打开"))
                        .font(Theme.micro.weight(.semibold))
                        .foregroundStyle(Theme.accentTextOnSubtle)
                        .padding(.horizontal, 10)
                        .frame(height: 20)
                        .background(Theme.dataSurface.opacity(0.92), in: .capsule)
                        .overlay(Capsule().strokeBorder(Theme.accentLine, lineWidth: 0.75))
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .background(TabMiddleClickMonitor(model: model))
        .background(ToolbarFrameAnchor(id: "tabStrip"))
        .background(ToolbarFrameAnchor(id: "tabBar.container"))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tabStrip")
    }

    private var overflowMenu: some View {
        Menu {
            ForEach(model.tabs) { tab in
                Button {
                    model.select(id: tab.id)
                } label: {
                    let prefix = tab.isBusy ? "⏳ " : ""
                    if tab.id == model.selectedID {
                        Label(prefix + tab.title, systemImage: "checkmark")
                    } else {
                        Label(prefix + tab.title, systemImage: tab.iconSymbol)
                    }
                }
            }
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.ink2)
                .frame(width: 24, height: 24)
                .contentShape(.rect(cornerRadius: Theme.radiusSM))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help(L("全部打开的标签页"))
        .accessibilityLabel(L("全部打开的标签页"))
        .background(ToolbarFrameAnchor(id: "tabBar.overflowButton"))
        .accessibilityIdentifier("tabBar.overflowButton")
    }

    private var newTabButton: some View {
        NewTabIconButton {
            model.newHomeTab()
        }
        .contextMenu {
            Button(L("新建起始页标签")) { model.newHomeTab() }
            Button(L("打开压缩包…")) { model.chooseArchives() }
            Button(L("新建压缩包…")) { model.createArchive() }
            Divider()
            Button(L("打开「下载」文件夹")) {
                let downloads = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
                model.openFolderInWorkspace(downloads, forceNewTab: true)
            }
            Button(L("选择文件夹…")) { model.chooseLocalFolder() }
        }
        .background(ToolbarFrameAnchor(id: "tabBar.newTabButton"))
        .accessibilityIdentifier("tabBar.newTabButton")
    }

    private func scrollToSelected(using proxy: ScrollViewProxy) {
        let target = model.selectedID
        Task { @MainActor in
            await Task.yield()
            withAnimation(.easeOut(duration: 0.16)) {
                proxy.scrollTo(target, anchor: .center)
            }
        }
    }
}

private struct NewTabIconButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous)
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(hovering ? Theme.ink : Theme.ink2)
                .frame(width: 24, height: 24)
                .background(hovering ? Theme.rowHover : .clear, in: shape)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(L("新建标签页"))
        .accessibilityLabel(L("新建标签页"))
    }
}

private struct WorkspaceTabItem: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let tab: WorkspaceTab
    let selected: Bool
    let hovering: Bool
    let showsClose: Bool
    let onHover: (Bool) -> Void

    @State private var closeHover = false

    private var iconName: String {
        if tab.isHome { return "house" }
        if let browser = tab.browser {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let path = browser.directory.path
            if path == "/" { return "internaldrive" }
            if path == home { return "house" }
            if path == home + "/Desktop" { return "menubar.dock.rectangle" }
            if path == home + "/Downloads" { return "arrow.down.circle" }
            if path == home + "/Documents" { return "doc.text" }
            if path == home + "/Library/Mobile Documents/com~apple~CloudDocs" { return "icloud" }
            return "folder.fill"
        }
        if tab.archive?.lock != nil { return "lock.fill" }
        return "doc.zipper"
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous)
        HStack(spacing: 4) {
            Button {
                model.select(id: tab.id)
            } label: {
                HStack(spacing: 5) {
                    if tab.isBusy {
                        ProgressRing(fraction: tab.progress)
                            .frame(width: 12, height: 12)
                    } else {
                        HStack(spacing: 2) {
                            Image(systemName: iconName)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(selected ? Theme.textAccent : Theme.ink3)
                            if tab.isEncryptedArchive && tab.archive?.lock == nil {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(Theme.warn)
                            }
                        }
                    }

                    Text(tab.title)
                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Theme.ink : (hovering ? Theme.ink : Theme.ink2))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(tooltip)
            .accessibilityLabel(tab.title)
            .accessibilityAddTraits(selected ? .isSelected : [])

            if showsClose {
                Button {
                    model.close(id: tab.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(closeHover ? Theme.ink : Theme.ink3)
                        .frame(width: 16, height: 16)
                        .background(closeHover ? Theme.rowHover : .clear, in: .circle)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .opacity(selected || hovering ? 1 : 0)
                .allowsHitTesting(selected || hovering)
                .onHover { closeHover = $0 }
                .help(L("关闭标签页"))
                .accessibilityLabel(L("关闭标签页"))
                .accessibilityIdentifier("tabBar.item.\(tab.id.uuidString).close")
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, showsClose ? 4 : 8)
        .frame(height: 24)
        .background {
            if selected {
                shape
                    .fill(scheme == .dark ? Theme.elevated : Theme.dataSurface)
                    .overlay(
                        shape.strokeBorder(
                            scheme == .dark ? Theme.rimBorder : Theme.lineStrong,
                            lineWidth: 0.75
                        )
                    )
                    .overlay {
                        if scheme == .dark {
                            shape.strokeBorder(
                                LinearGradient(
                                    colors: [Theme.specularHighlight.opacity(0.24), .clear],
                                    startPoint: .top,
                                    endPoint: .center
                                ),
                                lineWidth: 0.5
                            )
                        }
                    }
                    .shadow(
                        color: scheme == .dark ? Color.black.opacity(0.32) : Theme.ink.opacity(0.07),
                        radius: scheme == .dark ? 3 : 2,
                        y: 1
                    )
            } else if hovering {
                shape.fill(Theme.rowHover)
            }
        }
        .contentShape(shape)
        .onHover(perform: onHover)
        .contextMenu { tabContextMenu }
    }

    private var tooltip: String {
        if let archive = tab.archive { return archive.url.path }
        if let browser = tab.browser { return browser.directory.path }
        return L("起始页")
    }

    private var hasTabsToRight: Bool {
        guard let idx = model.tabs.firstIndex(where: { $0.id == tab.id }) else { return false }
        return idx < model.tabs.count - 1
    }

    @ViewBuilder
    private var tabContextMenu: some View {
        if let session = tab.archive {
            Button(session.protectionMenuTitle) {
                model.select(id: tab.id)
                model.presentProtectionSheet(for: session)
            }
            .disabled(!session.canOperate)
            Button(L("全部解压到…")) { model.extract(session, scope: .all, askingWhere: true) }
                .disabled(!session.canOperate)
            Button(L("快速解压到原目录")) { session.extract(scope: .all, to: .besideArchive) }
                .disabled(!session.canOperate)
            Divider()
            Button(L("在 Finder 中显示")) { model.reveal(session.url) }
            Button(L("拷贝压缩包路径")) { ArchiveContextMenuBuilder.copyToPasteboard(session.url.path) }
        } else if let browser = tab.browser {
            Button(L("在此新建压缩包…")) { model.createArchive(inputs: [], folder: browser.directory) }
            if model.sidebar.custom.contains(browser.directory.path) {
                Button(L("从常用位置移除")) { model.sidebar.removeFavorite(browser.directory) }
            } else if !model.sidebar.favorites.contains(where: { $0.id == browser.directory.path }) {
                Button(L("添加到常用位置")) { model.sidebar.addFavorite(browser.directory) }
            }
            Divider()
            Button(L("在 Finder 中显示")) { model.reveal(browser.directory) }
            Button(L("拷贝路径")) { ArchiveContextMenuBuilder.copyToPasteboard(browser.directory.path) }
        } else {
            Button(L("打开压缩包…")) { model.chooseArchives() }
            Button(L("新建压缩包…")) { model.createArchive() }
        }

        Divider()
        Button(L("关闭标签页")) { model.close(id: tab.id) }
        if model.tabs.count > 1 {
            Button(L("关闭其他标签页")) { model.closeOthers(keeping: tab.id) }
        }
        if hasTabsToRight {
            Button(L("关闭右侧标签页")) { model.closeTabsToRight(of: tab.id) }
        }
    }
}

private struct TabReorderDropDelegate: DropDelegate {
    let targetID: UUID
    @Binding var draggingID: UUID?
    let model: AppModel

    func dropEntered(info: DropInfo) {
        guard let sourceID = draggingID, sourceID != targetID,
              let fromIndex = model.tabs.firstIndex(where: { $0.id == sourceID }),
              let toIndex = model.tabs.firstIndex(where: { $0.id == targetID }) else { return }
        withAnimation(.snappy(duration: 0.16)) {
            model.moveTab(fromOffsets: IndexSet(integer: fromIndex), toOffset: toIndex > fromIndex ? toIndex + 1 : toIndex)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard draggingID != nil else { return nil }
        return DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingID = nil
        return true
    }
}

/// Lightweight AppKit local monitor translating middle-click (`buttonNumber == 2`)
/// inside any tab anchor into `model.close(id:)`.
private struct TabMiddleClickMonitor: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.model = model
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.model = model
    }

    @MainActor
    final class MonitorView: NSView {
        weak var model: AppModel?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil, monitor == nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .otherMouseUp) { [weak self] event in
                    if event.buttonNumber == 2, self?.handleMiddleClick(event) == true {
                        return nil
                    }
                    return event
                }
            } else if window == nil, let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func handleMiddleClick(_ event: NSEvent) -> Bool {
            guard let model, let window = self.window, event.window === window,
                  let root = window.contentView else { return false }
            let location = event.locationInWindow
            guard let hitTabID = findTabID(at: location, in: root) else { return false }
            model.close(id: hitTabID)
            return true
        }

        private func findTabID(at point: NSPoint, in view: NSView) -> UUID? {
            if let anchor = view as? ToolbarFrameAnchor.AnchorView,
               anchor.anchorID.hasPrefix("tabBar.item."),
               !anchor.anchorID.hasSuffix(".close") {
                let raw = String(anchor.anchorID.dropFirst("tabBar.item.".count))
                if let uuid = UUID(uuidString: raw),
                   anchor.convert(anchor.bounds, to: nil).contains(point) {
                    return uuid
                }
            }
            for child in view.subviews {
                if let id = findTabID(at: point, in: child) { return id }
            }
            return nil
        }

        isolated deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}
