import AppKit
import ArchiveKit
import SwiftUI
import UniformTypeIdentifiers

/// Full-height translucent Liquid Glass Finder-style sidebar (LG-01 / LG-02 / VIS-01).
/// Strictly avoids synchronous filesystem checks or disk icon lookups inside `body`.
struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Bindable var sidebar: SidebarStore

    @State private var favoritesExpanded = true
    @State private var volumesExpanded = true
    @State private var treeExpanded = true
    @State private var expanding: Set<URL> = []
    @State private var dropTargeted = false

    private let homeURL = FileManager.default.homeDirectoryForCurrentUser

    private var treeRoots: [URL] {
        var roots: [URL] = [homeURL]
        for path in sidebar.custom {
            if path != homeURL.path && !path.hasPrefix(homeURL.path + "/") {
                let candidate = URL(fileURLWithPath: path, isDirectory: true)
                if !roots.contains(where: { $0.path == candidate.path }) {
                    roots.append(candidate)
                }
            }
        }
        for volume in sidebar.volumes where volume.path != "/" {
            if !roots.contains(where: { $0.path == volume.path }) {
                roots.append(volume)
            }
        }
        if let revealed = sidebar.revealed,
           !roots.contains(where: { revealed.path == $0.path || revealed.path.hasPrefix($0.path + "/") }) {
            roots.append(URL(fileURLWithPath: "/", isDirectory: true))
        }
        return roots
    }

    var body: some View {
        VStack(spacing: 0) {
            // Clearance for macOS traffic lights (x: 0...78pt) and the sidebar.left toolbar toggle.
            Color.clear
                .frame(height: 52)
                .frame(maxWidth: .infinity)

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        favoritesSection
                        volumesSection
                        treeSection
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 2)
                    .padding(.bottom, 16)
                }
                .onChange(of: sidebar.revealed) { _, next in
                    guard let next else { return }
                    withAnimation(.easeOut(duration: 0.16)) {
                        proxy.scrollTo("tree:\(next.path)", anchor: .center)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            Rectangle()
                .fill(scheme == .dark ? Theme.dataSurface.opacity(0.68) : Theme.dataSurface.opacity(0.58))
                .glassEffect(.regular, in: .rect)
                .ignoresSafeArea(.container, edges: .top)
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(ToolbarFrameAnchor(id: "sidebar.container"))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar.container")
    }

    // MARK: Section 1 — Favorites

    private var favoritesSection: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous)
        return VStack(alignment: .leading, spacing: 2) {
            SidebarSectionHeader(
                title: L("常用位置"),
                expanded: $favoritesExpanded,
                trailingSymbol: "folder.badge.plus",
                trailingHelp: L("选择文件夹…"),
                trailingAction: { model.chooseLocalFolder() }
            )
            if favoritesExpanded {
                VStack(spacing: 1) {
                    ForEach(sidebar.favorites) { location in
                        let selected: Bool = {
                            if let url = location.url {
                                return model.currentBrowser?.directory.path == url.path
                            }
                            return model.isWelcome
                        }()
                        SidebarLocationRow(
                            title: location.title,
                            symbol: symbol(for: location),
                            selected: selected,
                            anchorID: "sidebar.row.\(stableKey(for: location))",
                            action: {
                                if let url = location.url {
                                    model.openFolderInWorkspace(url)
                                } else {
                                    model.showWelcome()
                                }
                            }
                        )
                        .contextMenu {
                            if let url = location.url {
                                folderContextMenu(for: url)
                            } else {
                                Button(L("打开欢迎页")) { model.showWelcome() }
                                Button(L("在新标签页打开")) { model.newHomeTab() }
                                Divider()
                                Button(L("打开压缩包…")) { model.chooseArchives() }
                                Button(L("新建压缩包…")) { model.createArchive() }
                            }
                        }
                    }
                }
            }
        }
        .padding(.vertical, dropTargeted ? 2 : 0)
        .background(dropTargeted ? Theme.accentSoft.opacity(0.65) : .clear, in: shape)
        .overlay(
            shape.strokeBorder(
                dropTargeted ? Theme.accent : .clear,
                style: StrokeStyle(lineWidth: 1.25, dash: [4, 3])
            )
        )
        .dropDestination(for: URL.self) { urls, _ in
            var added = false
            for url in urls where url.isFileURL {
                var st = stat()
                if lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR {
                    sidebar.addFavorite(url)
                    added = true
                }
            }
            return added
        } isTargeted: { dropTargeted = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar.section.favorites")
    }

    // MARK: Section 2 — Volumes

    private var volumesSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            SidebarSectionHeader(
                title: L("位置"),
                expanded: $volumesExpanded
            )
            if volumesExpanded {
                VStack(spacing: 1) {
                    ForEach(sidebar.volumes, id: \.path) { volume in
                        let isBoot = volume.path == "/"
                        let title = isBoot ? SidebarStore.bootVolumeName : volume.lastPathComponent
                        let selected = model.currentBrowser?.directory.path == volume.path
                        SidebarLocationRow(
                            title: title,
                            symbol: isBoot ? "internaldrive" : "externaldrive",
                            selected: selected,
                            anchorID: "sidebar.row.vol.\(isBoot ? "root" : volume.lastPathComponent)",
                            action: { model.openFolderInWorkspace(volume) }
                        )
                        .contextMenu {
                            folderContextMenu(for: volume)
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar.section.volumes")
    }

    // MARK: Section 3 — Lazy Folder Tree

    private var treeSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            SidebarSectionHeader(
                title: L("文件夹树"),
                expanded: $treeExpanded,
                trailingSymbol: "scope",
                trailingHelp: L("定位当前目录"),
                trailingDisabled: model.currentBrowser == nil,
                trailingAction: {
                    guard let directory = model.currentBrowser?.directory else { return }
                    let matchingRoot = treeRoots
                        .filter { $0.path == "/" || directory.path == $0.path || directory.path.hasPrefix($0.path + "/") }
                        .max(by: { $0.path.count < $1.path.count })
                    Task {
                        if let root = matchingRoot {
                            var cursor = root
                            let parts = directory.pathComponents.dropFirst(root.pathComponents.count).dropLast()
                            for part in parts {
                                if sidebar.children[cursor] == nil {
                                    await sidebar.expand(cursor)
                                }
                                guard let next = sidebar.children[cursor]?.first(where: { $0.lastPathComponent == part }) else { break }
                                cursor = next
                            }
                        }
                        await sidebar.revealInTree(directory)
                    }
                }
            )
            if treeExpanded {
                VStack(spacing: 1) {
                    ForEach(treeRoots, id: \.path) { rootURL in
                        SidebarTreeNodeView(
                            url: rootURL,
                            depth: 0,
                            sidebar: sidebar,
                            expanding: $expanding,
                            contextMenuBuilder: { url in AnyView(folderContextMenu(for: url)) }
                        )
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar.section.tree")
    }

    // MARK: Helpers & UX-02 Context Menu

    private func symbol(for location: SidebarLocation) -> String {
        guard let url = location.url else { return "clock" }
        if url.path == homeURL.path { return "house" }
        if url.path == homeURL.path + "/Desktop" { return "menubar.dock.rectangle" }
        if url.path == homeURL.path + "/Downloads" { return "arrow.down.circle" }
        if url.path == homeURL.path + "/Documents" { return "doc.text" }
        if url.path == homeURL.path + "/Library/Mobile Documents/com~apple~CloudDocs" { return "icloud" }
        return "folder"
    }

    private func stableKey(for location: SidebarLocation) -> String {
        guard let url = location.url else { return "recent" }
        if url.path == homeURL.path { return "home" }
        if url.path == homeURL.path + "/Desktop" { return "desktop" }
        if url.path == homeURL.path + "/Downloads" { return "downloads" }
        if url.path == homeURL.path + "/Documents" { return "documents" }
        if url.path.contains("com~apple~CloudDocs") { return "icloud" }
        return "custom.\(url.lastPathComponent)"
    }

    @ViewBuilder
    private func folderContextMenu(for url: URL) -> some View {
        Button(L("在当前标签页打开")) { model.openFolderInWorkspace(url, forceNewTab: false) }
        Button(L("在新标签页打开")) { model.openFolderInWorkspace(url, forceNewTab: true) }
        Divider()
        Button(L("在 Finder 中显示")) { model.reveal(url) }
        Button(L("拷贝路径")) { ArchiveContextMenuBuilder.copyToPasteboard(url.path) }
        Divider()
        Button(L("快速压缩为 ZIP")) {
            Task { await model.performFinderAction(.compressZip, on: [url]) }
        }
        Button(L("压缩为…")) { model.createArchive(inputs: [url]) }
        if sidebar.custom.contains(url.path) {
            Divider()
            Button(L("从常用位置移除")) { sidebar.removeFavorite(url) }
        } else if !sidebar.favorites.contains(where: { $0.id == url.path }) {
            Divider()
            Button(L("添加到常用位置")) { sidebar.addFavorite(url) }
        }
    }
}

/// Shared resize divider between Sidebar and Main Workspace, reusing `PaneHandle`.
struct SidebarResizeDivider: View {
    @Bindable var sidebar: SidebarStore
    @State private var startWidth: CGFloat = 224
    @State private var liveWidth: CGFloat = 224

    var body: some View {
        Rule(vertical: true)
            .ignoresSafeArea(.container, edges: .top)
            .overlay {
                PaneHandle(
                    onBegan: {
                        startWidth = sidebar.displayWidth
                        liveWidth = startWidth
                    },
                    onEnded: {
                        if liveWidth < 130 {
                            sidebar.width = startWidth
                            withAnimation(.snappy(duration: 0.18)) {
                                sidebar.collapseByDrag()
                            }
                            NotificationCenter.default.post(name: .macUnzipRelayoutToolbar, object: nil)
                        }
                    },
                    resize: { delta in
                        liveWidth += delta
                        if liveWidth >= 130 {
                            sidebar.width = min(320, max(180, liveWidth))
                        }
                    }
                )
                .frame(width: 8)
                .background(ToolbarFrameAnchor(id: "sidebar.resizeHandle"))
                .accessibilityIdentifier("sidebar.resizeHandle")
            }
    }
}

private struct SidebarSectionHeader: View {
    let title: String
    @Binding var expanded: Bool
    var trailingSymbol: String? = nil
    var trailingHelp: String? = nil
    var trailingDisabled = false
    var trailingAction: (() -> Void)? = nil
    @State private var hovering = false
    @State private var trailingHover = false

    var body: some View {
        HStack(spacing: 4) {
            Button {
                withAnimation(.snappy(duration: 0.16)) { expanded.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.ink3)
                        .lineLimit(1)
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(Theme.ink3)
                        .opacity(hovering || !expanded ? 1 : 0.65)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            if let trailingSymbol, let trailingAction {
                Button(action: trailingAction) {
                    Image(systemName: trailingSymbol)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(trailingDisabled ? Theme.disabledInk : (trailingHover ? Theme.ink : Theme.ink3))
                        .frame(width: 20, height: 20)
                        .background(trailingHover && !trailingDisabled ? Theme.rowHover : .clear, in: .rect(cornerRadius: Theme.radiusXS, style: .continuous))
                        .contentShape(.rect)
                }
                .buttonStyle(FlatNoDimButtonStyle())
                .disabled(trailingDisabled)
                .onHover { trailingHover = $0 }
                .help(trailingHelp ?? "")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 22)
        .onHover { hovering = $0 }
    }
}

private struct SidebarLocationRow: View {
    let title: String
    let symbol: String
    let selected: Bool
    let anchorID: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous)
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 13.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.accentTextOnSubtle : (hovering ? Theme.ink2 : Theme.ink3))
                    .frame(width: 18, alignment: .center)
                Text(title)
                    .font(.system(size: 13, weight: selected ? .medium : .regular))
                    .foregroundStyle(selected ? Theme.ink : (hovering ? Theme.ink : Theme.ink2))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(selected ? Theme.rowSelected : (hovering ? Theme.rowHover : .clear), in: shape)
            .overlay(
                shape.strokeBorder(selected ? Theme.accentLine.opacity(0.45) : .clear, lineWidth: 0.75)
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .background(ToolbarFrameAnchor(id: anchorID))
        .accessibilityIdentifier(anchorID)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct SidebarTreeNodeView: View {
    @Environment(AppModel.self) private var model
    let url: URL
    let depth: Int
    @Bindable var sidebar: SidebarStore
    @Binding var expanding: Set<URL>
    let contextMenuBuilder: (URL) -> AnyView
    @State private var hovering = false

    private var children: [URL]? { sidebar.children[url] }
    private var errorText: String? { sidebar.errors[url] }
    private var isExpanded: Bool { children != nil }
    private var isExpanding: Bool { expanding.contains(url) }
    private var isSelected: Bool { model.currentBrowser?.directory.path == url.path }
    private var displayName: String {
        url.path == "/" ? SidebarStore.bootVolumeName : url.lastPathComponent
    }
    private var indent: CGFloat { CGFloat(min(depth, 7)) * 14 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous)
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 2) {
                Color.clear.frame(width: indent, height: 1)

                Group {
                    if isExpanding {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: 16, height: 16)
                    } else if let children, children.isEmpty {
                        Color.clear.frame(width: 16, height: 16)
                    } else {
                        Button {
                            toggleExpand()
                        } label: {
                            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(Theme.ink3)
                                .frame(width: 16, height: 16)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isExpanded ? L("折叠文件夹") : L("展开文件夹"))
                    }
                }

                Button {
                    model.openFolderInWorkspace(url)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isExpanded ? "folder.fill" : "folder")
                            .font(.system(size: 13, weight: selectedOrHoverWeight))
                            .foregroundStyle(isSelected ? Theme.accentTextOnSubtle : (hovering ? Theme.ink2 : Theme.ink3))
                            .frame(width: 16, alignment: .center)
                        Text(displayName)
                            .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                            .foregroundStyle(isSelected ? Theme.ink : (hovering ? Theme.ink : Theme.ink2))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                    .frame(height: 28)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 6)
            .frame(height: 28)
            .background(isSelected ? Theme.rowSelected : (hovering ? Theme.rowHover : .clear), in: shape)
            .overlay(
                shape.strokeBorder(isSelected ? Theme.accentLine.opacity(0.45) : .clear, lineWidth: 0.75)
            )
            .contentShape(shape)
            .onHover { hovering = $0 }
            .help(url.path)
            .id("tree:\(url.path)")
            .contextMenu { contextMenuBuilder(url) }
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            if let errorText {
                HStack(spacing: 4) {
                    Color.clear.frame(width: indent + 22, height: 1)
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.warn)
                    Text(errorText)
                        .font(Theme.micro)
                        .foregroundStyle(Theme.warn)
                        .lineLimit(1)
                }
                .padding(.vertical, 2)
                .padding(.trailing, 8)
            } else if let children {
                ForEach(children, id: \.path) { child in
                    SidebarTreeNodeView(
                        url: child,
                        depth: depth + 1,
                        sidebar: sidebar,
                        expanding: $expanding,
                        contextMenuBuilder: contextMenuBuilder
                    )
                }
            }
        }
    }

    private var selectedOrHoverWeight: Font.Weight {
        isSelected ? .semibold : .regular
    }

    private func toggleExpand() {
        if isExpanded {
            sidebar.collapse(url)
        } else {
            Task {
                expanding.insert(url)
                await sidebar.expand(url)
                expanding.remove(url)
            }
        }
    }
}
