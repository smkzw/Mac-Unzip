import AppKit
import ArchiveKit
import SwiftUI

/// Native macOS 26 Unified Toolbar content: every interactive group shares `30pt` height,
/// pure `Capsule` curvature, and real Liquid Glass translucency without opaque covers.
struct RootToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model
    let windowWidth: CGFloat

    var body: some ToolbarContent {
        if let session = model.current {
            ToolbarItem(placement: .navigation) {
                HStack(spacing: 0) {
                    SidebarNavigationPrefix(windowWidth: windowWidth)
                    HStack(spacing: 8) {
                        NavPillGroup(session: session)
                        ArchiveTitleMenu(session: session, maxTitleWidth: titleMaxWidth)
                    }
                }
            }
            .sharedBackgroundVisibility(.hidden)

            ToolbarSpacer(.flexible)

            ToolbarItem(placement: .primaryAction) {
                ToolbarSegmented(
                    selection: Binding(
                        get: { session.viewMode },
                        set: { session.viewMode = $0 }
                    ),
                    choices: [ViewMode.list, .grid],
                    name: Self.modeName,
                    anchorID: { $0 == .list ? "toolbar.viewMode.list" : "toolbar.viewMode.grid" }
                ) { mode in
                    Image(systemName: mode == .list ? "list.bullet" : "square.grid.2x2")
                        .font(.system(size: 12.5, weight: .medium))
                        .accessibilityHidden(true)
                }
                .disabled(!session.isReady)
                .accessibilityIdentifier("toolbar.viewMode")
                .background(ToolbarFrameAnchor(id: "toolbar.viewMode").accessibilityHidden(true))
                .padding(.trailing, 8)
            }
            .sharedBackgroundVisibility(.hidden)

            ToolbarItem(placement: .primaryAction) {
                ToolbarSearchCapsule(session: session, windowWidth: windowWidth)
                    .padding(.trailing, 8)
            }
            .sharedBackgroundVisibility(.hidden)

            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 0) {
                    ToolbarUtilityGroup(session: session)
                    Color.clear.frame(width: 14, height: 1)
                    SplitExtractCTA(session: session, windowWidth: windowWidth)
                }
                .padding(.trailing, 4)
                .fixedSize()
            }
            .sharedBackgroundVisibility(.hidden)
        } else if let browser = model.currentBrowser {
            ToolbarItem(placement: .navigation) {
                HStack(spacing: 0) {
                    SidebarNavigationPrefix(windowWidth: windowWidth)
                    HStack(spacing: 8) {
                        LocalNavPillGroup(browser: browser)
                        LocalTitleMenu(browser: browser, maxTitleWidth: titleMaxWidth)
                    }
                }
            }
            .sharedBackgroundVisibility(.hidden)

            ToolbarSpacer(.flexible)

            ToolbarItem(placement: .primaryAction) {
                ToolbarSegmented(
                    selection: Binding(
                        get: { browser.viewMode },
                        set: { browser.viewMode = $0 }
                    ),
                    choices: [ViewMode.list, .grid],
                    name: Self.modeName,
                    anchorID: { $0 == .list ? "toolbar.viewMode.list" : "toolbar.viewMode.grid" }
                ) { mode in
                    Image(systemName: mode == .list ? "list.bullet" : "square.grid.2x2")
                        .font(.system(size: 12.5, weight: .medium))
                        .accessibilityHidden(true)
                }
                .accessibilityIdentifier("toolbar.viewMode")
                .background(ToolbarFrameAnchor(id: "toolbar.viewMode").accessibilityHidden(true))
                .padding(.trailing, 8)
            }
            .sharedBackgroundVisibility(.hidden)

            ToolbarItem(placement: .primaryAction) {
                LocalSearchCapsule(browser: browser, windowWidth: windowWidth)
                    .padding(.trailing, 8)
            }
            .sharedBackgroundVisibility(.hidden)

            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 0) {
                    LocalUtilityGroup(browser: browser)
                    Color.clear.frame(width: 14, height: 1)
                    LocalPrimaryCTA(browser: browser, windowWidth: windowWidth)
                }
                .padding(.trailing, 4)
                .fixedSize()
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .navigation) {
                HStack(spacing: 0) {
                    SidebarNavigationPrefix(windowWidth: windowWidth)
                    Brand()
                }
            }
            .sharedBackgroundVisibility(.hidden)

            ToolbarSpacer(.flexible)

            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 8) {
                    AppearanceToolbarButton(standalone: true)
                    Button(L("批量解压…")) { model.chooseToExtract() }
                        .buttonStyle(ToolbarCapsuleButtonStyle())
                        .background(ToolbarFrameAnchor(id: "toolbar.batchExtract"))
                        .accessibilityIdentifier("toolbar.batchExtract")
                        .help(L("一次解压多个压缩包"))
                }
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }

    private var titleMaxWidth: CGFloat {
        if windowWidth > 0, windowWidth < 960 { return 84 }
        if windowWidth > 0, windowWidth < 1160 { return 148 }
        return 220
    }

    private static func modeName(_ mode: ViewMode) -> String {
        mode == .list ? L("列表视图") : L("图标视图")
    }
}

/// Positions the `30×30pt` sidebar toggle either at the sidebar's top-right edge (expanded)
/// or immediately after the macOS traffic lights (collapsed).
private struct SidebarNavigationPrefix: View {
    @Environment(AppModel.self) private var model
    let windowWidth: CGFloat
    @State private var navOriginX: CGFloat = 82

    var body: some View {
        let expanded = model.sidebar.isVisible
        let leadingSpacer = expanded ? max(0, model.sidebar.displayWidth - 40 - navOriginX) : 0
        let trailingGap: CGFloat = expanded ? 22 : 8

        HStack(spacing: 0) {
            if leadingSpacer > 0 {
                Color.clear.frame(width: leadingSpacer, height: 1)
            }
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    model.toggleSidebar(windowWidth: windowWidth)
                }
            } label: {
                Image(systemName: "sidebar.left")
            }
            .buttonStyle(ToolbarCircleIconButtonStyle())
            .help(expanded ? L("隐藏边栏") : L("显示边栏"))
            .accessibilityLabel(expanded ? L("隐藏边栏") : L("显示边栏"))
            .background(ToolbarFrameAnchor(id: "toolbar.sidebarToggle"))
            .accessibilityIdentifier("toolbar.sidebarToggle")

            Color.clear.frame(width: trailingGap, height: 1)
        }
        .background(NavigationOriginProbe(originX: $navOriginX))
    }
}

private struct NavigationOriginProbe: NSViewRepresentable {
    @Binding var originX: CGFloat

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onChange = { next in
            let clamped = min(100, max(68, next))
            if abs(originX - clamped) > 0.5 {
                Task { @MainActor in originX = clamped }
            }
        }
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.onChange = { next in
            let clamped = min(100, max(68, next))
            if abs(originX - clamped) > 0.5 {
                Task { @MainActor in originX = clamped }
            }
        }
        view.report()
    }

    final class ProbeView: NSView {
        var onChange: ((CGFloat) -> Void)?
        override var isOpaque: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.report() }
        }
        override func layout() {
            super.layout()
            report()
        }
        func report() {
            guard window != nil else { return }
            let minX = convert(bounds, to: nil).minX
            if minX > 0 { onChange?(minX) }
        }
    }
}

/// Appearance quick-toggle button (Light ↔ Dark on click, 3-state menu on context click).
private struct AppearanceToolbarButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let standalone: Bool

    var body: some View {
        let icon = scheme == .dark ? "sun.max" : "moon"
        let tip = scheme == .dark ? L("切换到浅色外观") : L("切换到深色外观")
        let button = Button {
            model.toggleAppearance()
        } label: {
            Image(systemName: icon)
        }
        .help(tip)
        .accessibilityLabel(L("切换外观"))
        .accessibilityIdentifier("toolbar.appearance")
        .background(ToolbarFrameAnchor(id: "toolbar.appearance"))
        .contextMenu {
            appearanceOption(.system, title: L("跟随系统"))
            appearanceOption(.light, title: L("浅色"))
            appearanceOption(.dark, title: L("深色"))
        }

        if standalone {
            button.buttonStyle(ToolbarCircleIconButtonStyle())
        } else {
            button.buttonStyle(ToolbarIconButtonStyle())
        }
    }

    @ViewBuilder
    private func appearanceOption(_ mode: AppPreferences.AppearanceMode, title: String) -> some View {
        Button {
            model.setAppearance(mode)
        } label: {
            if model.appearanceMode == mode {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }
}

/// `[ < | > | ↑ ]` navigation capsule (`30pt` height).
private struct NavPillGroup: View {
    @Bindable var session: DocumentSession

    var body: some View {
        HStack(spacing: 1) {
            Button { session.goBack() } label: {
                Image(systemName: "chevron.backward")
            }
            .buttonStyle(ToolbarIconButtonStyle())
            .disabled(!session.canGoBack)
            .accessibilityLabel(L("后退"))
            .help(L("后退"))

            Button { session.goForward() } label: {
                Image(systemName: "chevron.forward")
            }
            .buttonStyle(ToolbarIconButtonStyle())
            .disabled(!session.canGoForward)
            .accessibilityLabel(L("前进"))
            .help(L("前进"))

            Button {
                session.goUp()
            } label: {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(ToolbarIconButtonStyle())
            .disabled(!session.canGoUp)
            .accessibilityLabel(L("上一层"))
            .help(L("上一层"))
        }
        .padding(.horizontal, 3)
        .toolbarGlassCapsule()
        .background(ToolbarFrameAnchor(id: "toolbar.navGroup"))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("toolbar.navGroup")
    }
}

/// Archive name & breadcrumb dropdown pill (`30pt` height).
private struct ArchiveTitleMenu: View {
    @Environment(AppModel.self) private var model
    @Bindable var session: DocumentSession
    let maxTitleWidth: CGFloat
    @State private var hovering = false

    private var crumbs: [(id: Int?, name: String)] {
        session.tree?.breadcrumb(to: session.folder) ?? []
    }

    var body: some View {
        Menu {
            if !crumbs.isEmpty {
                Section {
                    ForEach(Array(crumbs.enumerated()), id: \.offset) { _, crumb in
                        Button {
                            session.searchText = ""
                            session.folder = crumb.id
                        } label: {
                            let label = crumb.name.isEmpty ? session.name : crumb.name
                            if crumb.id == session.folder {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                    }
                } header: {
                    Text(L("跳到某一层文件夹"))
                }
            }
            Divider()
            Button(session.protectionMenuTitle) { model.presentProtectionSheet(for: session) }
                .disabled(!session.canOperate)
            Button(L("在 Finder 中显示压缩包")) { model.reveal(session.url) }
            Button(L("拷贝压缩包路径")) {
                ArchiveContextMenuBuilder.copyToPasteboard(session.url.path)
            }
            Divider()
            Button(L("打开压缩包…")) { model.chooseArchives() }
            Button(L("欢迎屏幕")) { model.showWelcome() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: session.info?.needsPassword == true && session.password == nil ? "lock.fill" : "doc.zipper")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textAccent)
                Text(session.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(hovering ? Theme.ink : Theme.ink.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: maxTitleWidth, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.ink3)
            }
            .padding(.horizontal, 11)
            .toolbarGlassCapsule()
            .contentShape(.capsule)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .contextMenu {
            Button(session.protectionMenuTitle) { model.presentProtectionSheet(for: session) }
                .disabled(!session.canOperate)
            Divider()
            Button(L("在 Finder 中显示压缩包")) { model.reveal(session.url) }
            Button(L("拷贝压缩包路径")) {
                ArchiveContextMenuBuilder.copyToPasteboard(session.url.path)
            }
            Divider()
            Button(L("欢迎屏幕")) { model.showWelcome() }
        }
        .onHover { hovering = $0 }
        .help(session.url.path)
        .accessibilityIdentifier("toolbar.archiveTitle")
    }
}

/// Responsive `30pt` capsule search field (collapses to `32×32` circular button below `920pt`).
private struct ToolbarSearchCapsule: View {
    @Bindable var session: DocumentSession
    let windowWidth: CGFloat
    @FocusState private var focused: Bool
    @State private var expanded = false

    private var isCollapsedWidth: Bool { windowWidth > 0 && windowWidth < 960 }
    private var showField: Bool { !isCollapsedWidth || expanded || !session.searchText.isEmpty || focused }
    private var fieldWidth: CGFloat {
        if windowWidth > 0, windowWidth < 960 { return 148 }
        if windowWidth > 0, windowWidth < 1160 { return 148 }
        return 184
    }

    var body: some View {
        Group {
            if showField {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(focused ? Theme.textAccent : Theme.ink3)
                    TextField("", text: $session.searchText, prompt: Text(L("搜索")).foregroundStyle(Theme.ink3))
                        .accessibilityLabel(L("搜索"))
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .focused($focused)
                        .focusEffectDisabled()
                        .disabled(!session.isReady)
                        .onExitCommand {
                            session.searchText = ""
                            focused = false
                            expanded = false
                        }
                    if !session.searchText.isEmpty {
                        Button {
                            session.searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.ink3)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L("清除"))
                    }
                }
                .padding(.horizontal, 11)
                .frame(width: fieldWidth)
                .toolbarGlassCapsule()
                .overlay {
                    if focused {
                        Capsule()
                            .strokeBorder(Theme.accent.opacity(0.75), lineWidth: 1.25)
                            .allowsHitTesting(false)
                    }
                }
            } else {
                Button {
                    withAnimation(.snappy(duration: 0.18)) { expanded = true }
                    Task { @MainActor in focused = true }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.ink2)
                        .frame(width: Theme.toolbarControlHeight, height: Theme.toolbarControlHeight)
                        .toolbarGlassCapsule()
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .disabled(!session.isReady)
                .accessibilityLabel(L("搜索"))
                .help(L("搜索"))
            }
        }
        .background(ToolbarFrameAnchor(id: "toolbar.search"))
        .accessibilityIdentifier("toolbar.search")
        .onReceive(NotificationCenter.default.publisher(for: .macUnzipFocusSearch)) { _ in
            guard session.isReady else { return }
            withAnimation(.snappy(duration: 0.18)) { expanded = true }
            Task { @MainActor in focused = true }
        }
        .onChange(of: focused) { _, isFocused in
            if !isFocused, session.searchText.isEmpty, isCollapsedWidth {
                withAnimation(.snappy(duration: 0.16)) { expanded = false }
            }
        }
        .onChange(of: showField) { _, _ in
            NotificationCenter.default.post(name: .macUnzipRelayoutToolbar, object: nil)
        }
    }
}

/// `[ ☀/☾ | ◫ | ⋯ ]` utility glass capsule (`30pt` height).
private struct ToolbarUtilityGroup: View {
    @Environment(AppModel.self) private var model
    @Bindable var session: DocumentSession
    @State private var moreHover = false

    var body: some View {
        HStack(spacing: 1) {
            AppearanceToolbarButton(standalone: false)

            Button { session.toggleInspector() } label: {
                Image(systemName: "sidebar.right")
            }
            .buttonStyle(ToolbarIconButtonStyle(on: session.showsPreview))
            .disabled(session.lock != nil)
            .accessibilityLabel(L("预览"))
            .accessibilityIdentifier("toolbar.previewToggle")
            .help(L("显示或隐藏预览面板"))

            moreMenu
        }
        .padding(.horizontal, 3)
        .toolbarGlassCapsule()
        .background(ToolbarFrameAnchor(id: "toolbar.utilities"))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("toolbar.utilities")
    }

    private var moreMenu: some View {
        Menu {
            Section {
                Toggle(L("显示系统文件"), isOn: Binding(
                    get: { !model.hideSystemJunkInBrowser },
                    set: { model.hideSystemJunkInBrowser = !$0 }
                ))
                Button(session.protectionMenuTitle) { model.presentProtectionSheet(for: session) }
                    .disabled(!session.canOperate)
                Button(L("校验完整性…")) { session.verify() }
                    .disabled(!session.canOperate)
            }
            Section {
                ForEach(SortRule.Key.allCases, id: \.rawValue) { key in
                    Button { session.sort = SortRule(key: key, ascending: session.sort.ascending) } label: {
                        if session.sort.key == key {
                            Label(Self.name(of: key), systemImage: "checkmark")
                        } else {
                            Text(Self.name(of: key))
                        }
                    }
                }
                Divider()
                Picker(L("顺序"), selection: Binding(get: { session.sort.ascending }, set: { session.sort = SortRule(key: session.sort.key, ascending: $0) })) {
                    Text(L("升序")).tag(true)
                    Text(L("降序")).tag(false)
                }
                .pickerStyle(.inline)
            } header: {
                Text(L("排序方式"))
            }
            Section {
                ForEach(EncodingMenu.options, id: \.preference.self) { option in
                    Button { session.reopen(encoding: option.preference) } label: {
                        if session.currentEncoding == option.preference {
                            Label(option.name, systemImage: "checkmark")
                        } else {
                            Text(option.name)
                        }
                    }
                    .disabled(!session.canOperate)
                }
            } header: {
                Text(L("文件名编码"))
            }
            if session.isEditable {
                Section {
                    Button(L("添加文件到这个文件夹…")) { session.chooseFilesToAdd() }
                        .disabled(!session.canEdit)
                }
            }
            Section {
                Button(L("在 Finder 中显示压缩包")) { model.reveal(session.url) }
                Button(L("拷贝压缩包路径")) {
                    ArchiveContextMenuBuilder.copyToPasteboard(session.url.path)
                }
                Button(L("欢迎屏幕")) { model.showWelcome() }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(moreHover ? Theme.ink : Theme.ink2)
                .frame(minWidth: 28)
                .frame(height: 24)
                .background(moreHover ? Theme.rowHover : .clear, in: .capsule)
                .contentShape(.capsule)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .onHover { moreHover = $0 }
        .accessibilityLabel(L("更多"))
        .accessibilityIdentifier("toolbar.more")
        .help(L("排序、编码、校验与更多操作"))
    }

    private static func name(of key: SortRule.Key) -> String {
        switch key {
        case .name: L("名称")
        case .size: L("大小")
        case .modified: L("修改日期")
        case .kind: L("种类")
        }
    }
}

/// Unique luminous amber gradient split capsule CTA (`30pt` height, GEOM-02): `[ ↓ 解压到… │ ⌄ ]`.
private struct SplitExtractPrimaryButtonStyle: ButtonStyle {
    let isDisabled: Bool
    @Binding var isHovered: Bool
    @Binding var isPressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isDisabled ? Theme.disabledInk : Theme.inkOnAccent)
            .padding(.leading, 13)
            .padding(.trailing, 10)
            .frame(height: Theme.toolbarControlHeight)
            .background(
                !isDisabled && (configuration.isPressed || isHovered)
                    ? Theme.inkOnAccent.opacity(configuration.isPressed ? 0.14 : 0.08)
                    : .clear
            )
            .contentShape(.rect)
            .onHover { isHovered = $0 }
            .onChange(of: configuration.isPressed) { _, pressed in
                isPressed = pressed
            }
    }
}

struct SplitExtractCTA: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Bindable var session: DocumentSession
    var windowWidth: CGFloat = 1120
    @FocusState private var mainFocused: Bool
    @State private var mainHover = false
    @State private var menuHover = false
    @State private var menuFocused = false
    @State private var pressingMain = false

    private var maxLabelWidth: CGFloat {
        if windowWidth > 0, windowWidth < 960 { return 120 }
        if windowWidth > 0, windowWidth < 1160 { return 156 }
        return 220
    }

    private var defaultAction: AppPreferences.DefaultExtractAction {
        _ = model.preferencesVersion
        return AppPreferences.defaultExtractAction
    }

    private var selectionCount: Int { session.selection.count }

    private var primaryTitle: String {
        switch defaultAction {
        case .askDestination:
            if selectionCount == 0 { return L("解压到…") }
            if selectionCount == 1 { return L("解压选中项到…") }
            return L("解压 %lld 项到…", selectionCount)
        case .besideArchive:
            if selectionCount == 0 { return L("快速解压") }
            if selectionCount == 1 { return L("快速解压选中项") }
            return L("快速解压 %lld 项", selectionCount)
        case let .fixedFolder(url):
            let folderName = url.lastPathComponent
            if selectionCount == 0 { return L("解压到「%@」", folderName) }
            if selectionCount == 1 { return L("解压选中项到「%@」", folderName) }
            return L("解压 %lld 项到「%@」", selectionCount, folderName)
        }
    }

    private var primaryTooltip: String {
        switch defaultAction {
        case .askDestination: L("选择文件夹并解压（默认预定位到压缩包所在目录）")
        case .besideArchive: session.originDirectoryURL.path
        case let .fixedFolder(url): url.path
        }
    }

    private var isDisabled: Bool { !session.canExtractCurrentScope }

    var body: some View {
        let isFocused = (mainFocused || menuFocused) && !isDisabled

        HStack(spacing: 0) {
            Button {
                session.extract()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 11.5, weight: .bold))
                    Text(primaryTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: maxLabelWidth, alignment: .leading)
                }
            }
            .buttonStyle(SplitExtractPrimaryButtonStyle(isDisabled: isDisabled, isHovered: $mainHover, isPressed: $pressingMain))
            .focused($mainFocused)
            .focusEffectDisabled()
            .disabled(isDisabled)
            .help(primaryTooltip)
            .accessibilityLabel(primaryTitle)
            .accessibilityIdentifier("toolbar.extractPrimary")

            Rectangle()
                .fill(isDisabled ? Theme.disabledBorder : Theme.inkOnAccent.opacity(0.18))
                .frame(width: 1, height: 14)

            SplitExtractMenuButton(
                session: session,
                model: model,
                isDisabled: isDisabled,
                onHoverChanged: { menuHover = $0 },
                onFocusChanged: { menuFocused = $0 },
                onWillPopMenu: {
                    menuHover = false
                    mainHover = false
                }
            )
            .frame(width: 28, height: Theme.toolbarControlHeight)
            .accessibilityLabel(L("选择解压目标与选项"))
            .accessibilityIdentifier("toolbar.extractMenu")
        }
        .frame(height: Theme.toolbarControlHeight)
        .background {
            if isDisabled {
                Capsule()
                    .fill(Theme.disabledFill)
                    .overlay {
                        Capsule()
                            .strokeBorder(Theme.disabledBorder, lineWidth: 1)
                    }
            } else {
                Capsule()
                    .fill(LinearGradient(colors: [Theme.accentGradientStart, Theme.accentGradientEnd], startPoint: .top, endPoint: .bottom))
                    .overlay {
                        Capsule()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Theme.specularHighlight.opacity(scheme == .dark ? 0.42 : 0.48), .clear],
                                    startPoint: .top,
                                    endPoint: .center
                                ),
                                lineWidth: 0.5
                            )
                    }
            }
        }
        .clipShape(.capsule)
        .overlay {
            if isFocused {
                Capsule()
                    .strokeBorder(Theme.focusRing, lineWidth: 2)
                    .padding(-2.5)
                    .allowsHitTesting(false)
            }
        }
        .shadow(
            color: isDisabled ? .clear : Theme.accent.opacity(scheme == .dark ? (mainHover || menuHover ? 0.34 : 0.20) : (mainHover || menuHover ? 0.28 : 0.16)),
            radius: mainHover || menuHover ? 7 : 2.5,
            y: mainHover || menuHover ? 3 : 1
        )
        .scaleEffect(pressingMain && !isDisabled ? 0.985 : 1)
        .animation(.easeOut(duration: 0.12), value: pressingMain)
        .animation(.easeOut(duration: 0.12), value: mainHover || menuHover)
        .fixedSize()
        .background(ToolbarFrameAnchor(id: "toolbar.extractSplit"))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("toolbar.extractSplit")
    }
}

#if DEBUG
extension Notification.Name {
    static let macUnzipOpenExtractMenu = Notification.Name("com.smkzw.MacUnzip.openExtractMenu")
    static let macUnzipFocusExtractMenu = Notification.Name("com.smkzw.MacUnzip.focusExtractMenu")
}
#endif

/// Native AppKit `NSMenu` trigger for the right half of the split luminous amber primary button.
/// Single source of truth for all quick-destination actions, recent folders, and the settings shortcut.
struct SplitExtractMenuButton: NSViewRepresentable {
    @Environment(\.openSettings) private var openSettings
    let session: DocumentSession
    let model: AppModel
    let isDisabled: Bool
    let onHoverChanged: (Bool) -> Void
    let onFocusChanged: (Bool) -> Void
    let onWillPopMenu: () -> Void

    func makeNSView(context: Context) -> MenuTriggerView {
        let view = MenuTriggerView()
        view.session = session
        view.model = model
        view.isDisabled = isDisabled
        view.showSettings = { openSettings() }
        view.onHoverChanged = onHoverChanged
        view.onFocusChanged = onFocusChanged
        view.onWillPopMenu = onWillPopMenu
        return view
    }

    func updateNSView(_ view: MenuTriggerView, context: Context) {
        view.session = session
        view.model = model
        view.isDisabled = isDisabled
        view.showSettings = { openSettings() }
        view.onHoverChanged = onHoverChanged
        view.onFocusChanged = onFocusChanged
        view.onWillPopMenu = onWillPopMenu
        view.needsDisplay = true
    }

    @MainActor
    final class MenuTriggerView: NSView {
        weak var session: DocumentSession?
        weak var model: AppModel?
        var isDisabled = false {
            didSet {
                if oldValue != isDisabled {
                    if isDisabled { reportFocus(false) }
                    needsDisplay = true
                }
            }
        }
        var onHoverChanged: ((Bool) -> Void)?
        var onFocusChanged: ((Bool) -> Void)?
        var showSettings: (() -> Void)?
        var onWillPopMenu: (() -> Void)?
        #if DEBUG
        var onPopMenuForTesting: (() -> Void)?
        #endif
        private var observer: NSObjectProtocol?
        private var focusObserver: NSObjectProtocol?
        private var tracking: NSTrackingArea?
        private var isHovered = false
        private var isPressed = false
        private var lastReportedFocus = false

        private func reportFocus(_ focused: Bool) {
            guard focused != lastReportedFocus else { return }
            lastReportedFocus = focused
            DispatchQueue.main.async { [weak self] in
                guard let self, self.lastReportedFocus == focused else { return }
                self.onFocusChanged?(focused)
            }
        }

        override init(frame: NSRect) {
            super.init(frame: frame)
            setAccessibilityIdentifier("toolbar.extractMenu")
            #if DEBUG
            observer = NotificationCenter.default.addObserver(forName: .macUnzipOpenExtractMenu, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.popMenu() }
            }
            focusObserver = NotificationCenter.default.addObserver(forName: .macUnzipFocusExtractMenu, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, !self.isDisabled else { return }
                    self.window?.makeFirstResponder(self)
                    self.reportFocus(true)
                }
            }
            #endif
        }

        required init?(coder: NSCoder) { nil }

        override var acceptsFirstResponder: Bool { !isDisabled }

        override func becomeFirstResponder() -> Bool {
            let eventType = NSApp.currentEvent?.type
            let fromMouse = eventType == .leftMouseDown || eventType == .otherMouseDown || eventType == .rightMouseDown
            reportFocus(!fromMouse && !isDisabled)
            needsDisplay = true
            return super.becomeFirstResponder()
        }

        override func resignFirstResponder() -> Bool {
            reportFocus(false)
            needsDisplay = true
            return super.resignFirstResponder()
        }

        override func isAccessibilityElement() -> Bool { true }

        override func accessibilityRole() -> NSAccessibility.Role? { .popUpButton }

        override func accessibilityRoleDescription() -> String? {
            NSAccessibility.Role.popUpButton.description(with: nil)
        }

        override func accessibilityLabel() -> String? { L("选择解压目标与选项") }

        override func isAccessibilityEnabled() -> Bool { !isDisabled }

        override func accessibilityPerformPress() -> Bool {
            guard !isDisabled else { return false }
            popMenu()
            return true
        }

        override func accessibilityPerformShowMenu() -> Bool {
            guard !isDisabled else { return false }
            popMenu()
            return true
        }

        override func keyDown(with event: NSEvent) {
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if !handleKey(keyCode: event.keyCode, modifiers: modifiers) {
                super.keyDown(with: event)
            }
        }

        @discardableResult
        func handleKey(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
            guard !isDisabled, modifiers.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
            switch keyCode {
            case 49, 125, 36, 76: // Space, Down, Return, Enter
                popMenu()
                return true
            default:
                return false
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil {
                if let observer {
                    NotificationCenter.default.removeObserver(observer)
                    self.observer = nil
                }
                if let focusObserver {
                    NotificationCenter.default.removeObserver(focusObserver)
                    self.focusObserver = nil
                }
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            guard tracking == nil else { return }
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) {
            isHovered = true
            onHoverChanged?(true)
            needsDisplay = true
        }

        override func mouseExited(with event: NSEvent) {
            isHovered = false
            onHoverChanged?(false)
            needsDisplay = true
        }

        private func rightHalfCapsulePath() -> NSBezierPath {
            let r = bounds.height / 2
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 0, y: 0))
            path.line(to: NSPoint(x: max(0, bounds.width - r), y: 0))
            path.appendArc(withCenter: NSPoint(x: bounds.width - r, y: r), radius: r, startAngle: 270, endAngle: 90, clockwise: false)
            path.line(to: NSPoint(x: 0, y: bounds.height))
            path.close()
            return path
        }

        override func draw(_ dirtyRect: NSRect) {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                if (isPressed || isHovered) && !isDisabled {
                    let alpha: CGFloat = isPressed ? 0.14 : 0.08
                    Theme.ns("inkOnAccent").withAlphaComponent(alpha).setFill()
                    rightHalfCapsulePath().fill()
                }
                guard let symbol = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 9, weight: .bold)) else { return }
                let tint = isDisabled ? Theme.disabledInkNS : Theme.ns("inkOnAccent")
                let sized = symbol.size
                let rect = NSRect(x: (bounds.width - sized.width) / 2, y: (bounds.height - sized.height) / 2, width: sized.width, height: sized.height)
                let tinted = NSImage(size: sized, flipped: false) { r in
                    symbol.draw(in: r)
                    tint.set()
                    r.fill(using: .sourceAtop)
                    return true
                }
                tinted.draw(in: rect)
            }
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }

        override func mouseDown(with event: NSEvent) {
            guard !isDisabled else { return }
            popMenu(clearMouseFocus: true)
        }

        func popMenu(clearMouseFocus: Bool = false) {
            guard !isDisabled else { return }
            #if DEBUG
            if let onPopMenuForTesting {
                onPopMenuForTesting()
                return
            }
            #endif
            guard let session, let model else { return }
            isPressed = true
            isHovered = false
            onWillPopMenu?()
            display()
            let menu = buildMenu(session: session, model: model)
            menu.update()
            let menuWidth = menu.size.width > 0 ? menu.size.width : 240
            menu.popUp(positioning: nil, at: NSPoint(x: bounds.maxX - menuWidth, y: bounds.minY - 6), in: self)
            isPressed = false
            isHovered = false
            needsDisplay = true
            if clearMouseFocus, window?.firstResponder === self {
                window?.makeFirstResponder(nil)
            }
        }

        func buildMenu(session: DocumentSession, model: AppModel) -> NSMenu {
            let menu = NSMenu()
            let scope = session.extractionScope
            let target = session.snapshot(scope.ids)
            let count = scope.ids.count

            let pickItem = actionItem(
                count == 0 ? L("解压到指定文件夹…") : L("解压选中 %lld 项到指定文件夹…", count),
                symbol: "folder",
                keyEquivalent: "E"
            ) { if session.validate(target) { model.extract(session, scope: scope, askingWhere: true) } }
            pickItem.keyEquivalentModifierMask = [.command, .shift]
            menu.addItem(pickItem)

            let besideItem = actionItem(
                count == 0 ? L("快速解压到压缩包所在目录") : L("快速解压选中 %lld 项到原目录", count),
                symbol: "bolt",
                keyEquivalent: "e"
            ) { if session.validate(target) { session.extract(scope: scope, to: .besideArchive) } }
            besideItem.keyEquivalentModifierMask = [.command, .option]
            menu.addItem(besideItem)

            menu.addItem(.separator())
            let commonHeader = NSMenuItem(title: L("常用目标位置"), action: nil, keyEquivalent: "")
            commonHeader.isEnabled = false
            menu.addItem(commonHeader)

            let fm = FileManager.default
            let common: [(String, String, FileManager.SearchPathDirectory)] = [
                (L("桌面"), "menubar.dock.rectangle", .desktopDirectory),
                (L("下载"), "arrow.down.circle", .downloadsDirectory),
                (L("文稿"), "doc.text", .documentDirectory),
            ]
            for (title, symbol, dir) in common {
                guard let url = fm.urls(for: dir, in: .userDomainMask).first else { continue }
                let label = count == 0 ? L("解压到「%@」", title) : L("解压 %lld 项到「%@」", count, title)
                menu.addItem(actionItem(label, symbol: symbol) { if session.validate(target) { model.extract(session, scope: scope, toFolder: url) } })
            }

            let recents = AppPreferences.recentExtractionDestinations
            if !recents.isEmpty {
                menu.addItem(.separator())
                let recentsHeader = NSMenuItem(title: L("最近使用的目录"), action: nil, keyEquivalent: "")
                recentsHeader.isEnabled = false
                menu.addItem(recentsHeader)
                for folder in recents {
                    menu.addItem(actionItem(Format.abbreviatedPath(folder), symbol: "clock") {
                        if session.validate(target) { model.extract(session, scope: scope, toFolder: folder) }
                    })
                }
            }

            menu.addItem(.separator())
            menu.addItem(actionItem(L("解压设置…"), symbol: "gearshape") { [weak self] in
                self?.showSettings?()
            })

            return menu
        }

        private func actionItem(_ title: String, symbol: String? = nil, keyEquivalent: String = "", handler: @escaping @MainActor () -> Void) -> NSMenuItem {
            let item = ClosureMenuItem(title: title, keyEquivalent: keyEquivalent, handler: handler)
            if let symbol {
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            }
            return item
        }
    }

    @MainActor
    private final class ClosureMenuItem: NSMenuItem {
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

// MARK: - Local Folder Toolbar Controls

private struct LocalNavPillGroup: View {
    @Bindable var browser: LocalBrowserSession

    var body: some View {
        HStack(spacing: 1) {
            Button { browser.goBack() } label: {
                Image(systemName: "chevron.backward")
            }
            .buttonStyle(ToolbarIconButtonStyle())
            .disabled(!browser.canGoBack)
            .accessibilityLabel(L("后退"))
            .help(L("后退"))

            Button { browser.goForward() } label: {
                Image(systemName: "chevron.forward")
            }
            .buttonStyle(ToolbarIconButtonStyle())
            .disabled(!browser.canGoForward)
            .accessibilityLabel(L("前进"))
            .help(L("前进"))

            Button { browser.goUp() } label: {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(ToolbarIconButtonStyle())
            .disabled(!browser.canGoUp)
            .accessibilityLabel(L("上一层"))
            .help(L("上一层"))
        }
        .padding(.horizontal, 3)
        .toolbarGlassCapsule()
        .background(ToolbarFrameAnchor(id: "toolbar.navGroup"))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("toolbar.navGroup")
    }
}

private struct LocalTitleMenu: View {
    @Environment(AppModel.self) private var model
    @Bindable var browser: LocalBrowserSession
    let maxTitleWidth: CGFloat
    @State private var hovering = false

    private var title: String {
        browser.directory.path == "/" ? SidebarStore.bootVolumeName : browser.directory.lastPathComponent
    }

    var body: some View {
        Menu {
            Button(L("刷新")) { browser.reload() }
            Button(L("在此新建压缩包…")) { model.createArchive(inputs: [], folder: browser.directory) }
            Divider()
            Button(L("在 Finder 中打开当前文件夹")) { model.reveal(browser.directory) }
            Button(L("拷贝路径")) { ArchiveContextMenuBuilder.copyToPasteboard(browser.directory.path) }
            if model.sidebar.custom.contains(browser.directory.path) {
                Divider()
                Button(L("从常用位置移除")) { model.sidebar.removeFavorite(browser.directory) }
            } else if !model.sidebar.favorites.contains(where: { $0.id == browser.directory.path }) {
                Divider()
                Button(L("添加到常用位置")) { model.sidebar.addFavorite(browser.directory) }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: browser.directory.path == "/" ? "internaldrive" : "folder.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textAccent)
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(hovering ? Theme.ink : Theme.ink.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: maxTitleWidth, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.ink3)
            }
            .padding(.horizontal, 11)
            .toolbarGlassCapsule()
            .contentShape(.capsule)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .help(browser.directory.path)
        .accessibilityIdentifier("toolbar.folderTitle")
    }
}

private struct LocalSearchCapsule: View {
    @Bindable var browser: LocalBrowserSession
    let windowWidth: CGFloat
    @FocusState private var focused: Bool
    @State private var expanded = false

    private var isCollapsedWidth: Bool { windowWidth > 0 && windowWidth < 960 }
    private var showField: Bool { !isCollapsedWidth || expanded || !browser.searchText.isEmpty || focused }
    private var fieldWidth: CGFloat {
        if windowWidth > 0, windowWidth < 1160 { return 148 }
        return 184
    }

    var body: some View {
        Group {
            if showField {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(focused ? Theme.textAccent : Theme.ink3)
                    TextField("", text: $browser.searchText, prompt: Text(L("筛选当前文件夹")).foregroundStyle(Theme.ink3))
                        .accessibilityLabel(L("筛选当前文件夹"))
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .focused($focused)
                        .focusEffectDisabled()
                        .onExitCommand {
                            browser.searchText = ""
                            focused = false
                            expanded = false
                        }
                    if !browser.searchText.isEmpty {
                        Button { browser.searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.ink3)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L("清除"))
                    }
                }
                .padding(.horizontal, 11)
                .frame(width: fieldWidth)
                .toolbarGlassCapsule()
                .overlay {
                    if focused {
                        Capsule()
                            .strokeBorder(Theme.accent.opacity(0.75), lineWidth: 1.25)
                            .allowsHitTesting(false)
                    }
                }
            } else {
                Button {
                    withAnimation(.snappy(duration: 0.18)) { expanded = true }
                    Task { @MainActor in focused = true }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.ink2)
                        .frame(width: Theme.toolbarControlHeight, height: Theme.toolbarControlHeight)
                        .toolbarGlassCapsule()
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("筛选当前文件夹"))
                .help(L("筛选当前文件夹"))
            }
        }
        .background(ToolbarFrameAnchor(id: "toolbar.search"))
        .accessibilityIdentifier("toolbar.search")
        .onReceive(NotificationCenter.default.publisher(for: .macUnzipFocusSearch)) { _ in
            withAnimation(.snappy(duration: 0.18)) { expanded = true }
            Task { @MainActor in focused = true }
        }
        .onChange(of: focused) { _, isFocused in
            if !isFocused, browser.searchText.isEmpty, isCollapsedWidth {
                withAnimation(.snappy(duration: 0.16)) { expanded = false }
            }
        }
        .onChange(of: showField) { _, _ in
            NotificationCenter.default.post(name: .macUnzipRelayoutToolbar, object: nil)
        }
    }
}

private struct LocalUtilityGroup: View {
    @Environment(AppModel.self) private var model
    @Bindable var browser: LocalBrowserSession
    @State private var moreHover = false

    var body: some View {
        HStack(spacing: 1) {
            AppearanceToolbarButton(standalone: false)

            Button { browser.toggleInspector() } label: {
                Image(systemName: "sidebar.right")
            }
            .buttonStyle(ToolbarIconButtonStyle(on: browser.showsPreview))
            .accessibilityLabel(L("预览"))
            .accessibilityIdentifier("toolbar.previewToggle")
            .help(L("显示或隐藏预览面板"))

            Menu {
                Section {
                    Button(L("刷新")) { browser.reload() }
                    Toggle(L("显示隐藏文件"), isOn: $browser.showHiddenFiles)
                }
                Section {
                    ForEach(SortRule.Key.allCases, id: \.rawValue) { key in
                        Button { browser.sort = SortRule(key: key, ascending: browser.sort.ascending) } label: {
                            if browser.sort.key == key {
                                Label(ArchiveContextMenuBuilder.sortTitle(for: key), systemImage: "checkmark")
                            } else {
                                Text(ArchiveContextMenuBuilder.sortTitle(for: key))
                            }
                        }
                    }
                    Divider()
                    Picker(L("顺序"), selection: Binding(get: { browser.sort.ascending }, set: { browser.sort = SortRule(key: browser.sort.key, ascending: $0) })) {
                        Text(L("升序")).tag(true)
                        Text(L("降序")).tag(false)
                    }
                    .pickerStyle(.inline)
                } header: {
                    Text(L("排序方式"))
                }
                Section {
                    Button(L("在此新建压缩包…")) { model.createArchive(inputs: [], folder: browser.directory) }
                    Button(L("在 Finder 中打开当前文件夹")) { model.reveal(browser.directory) }
                    Button(L("拷贝当前文件夹路径")) { ArchiveContextMenuBuilder.copyToPasteboard(browser.directory.path) }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(moreHover ? Theme.ink : Theme.ink2)
                    .frame(minWidth: 28)
                    .frame(height: 24)
                    .background(moreHover ? Theme.rowHover : .clear, in: .capsule)
                    .contentShape(.capsule)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .onHover { moreHover = $0 }
            .accessibilityLabel(L("更多"))
            .accessibilityIdentifier("toolbar.more")
            .help(L("刷新、排序、显示隐藏文件与更多操作"))
        }
        .padding(.horizontal, 3)
        .toolbarGlassCapsule()
        .background(ToolbarFrameAnchor(id: "toolbar.utilities"))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("toolbar.utilities")
    }
}

/// Contextual single luminous amber CTA for Local Folder mode (CORE-01 / GEOM-01).
struct LocalPrimaryCTA: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Bindable var browser: LocalBrowserSession
    let windowWidth: CGFloat

    @State private var mainHover = false
    @State private var menuHover = false
    @State private var pressing = false

    private enum Mode { case empty, extract(count: Int), compress }

    private var mode: Mode {
        let rows = browser.selectedRows
        if rows.isEmpty { return .empty }
        if rows.allSatisfy(\.isArchive) { return .extract(count: rows.count) }
        return .compress
    }

    private var maxLabelWidth: CGFloat {
        if windowWidth > 0, windowWidth < 960 { return 120 }
        if windowWidth > 0, windowWidth < 1160 { return 156 }
        return 200
    }

    var body: some View {
        switch mode {
        case .empty:
            Button {
                model.createArchive(inputs: [], folder: browser.directory)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                        .font(.system(size: 11.5, weight: .bold))
                    Text(L("新建压缩包…"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                        .frame(maxWidth: maxLabelWidth, alignment: .leading)
                }
                .foregroundStyle(Theme.inkOnAccent)
                .padding(.horizontal, 13)
                .frame(height: Theme.toolbarControlHeight)
            }
            .buttonStyle(.plain)
            .background(amberCapsule)
            .clipShape(.capsule)
            .shadow(color: Theme.accent.opacity(scheme == .dark ? 0.22 : 0.16), radius: 2.5, y: 1)
            .fixedSize()
            .background(ToolbarFrameAnchor(id: "toolbar.compressSplit"))
            .accessibilityIdentifier("toolbar.compressPrimary")

        case let .extract(count):
            let title = count == 1 ? L("解压到…") : L("批量解压 %lld 个…", count)
            splitShell(
                symbol: "arrow.down",
                title: title,
                primaryID: "toolbar.extractPrimary",
                menuID: "toolbar.extractMenu",
                splitID: "toolbar.extractSplit",
                primaryAction: { Task { await model.performLocalAction(.extractTo) } }
            ) {
                Button(L("快速解压到当前文件夹")) { Task { await model.performLocalAction(.extractHere) } }
                Button(count == 1 ? L("解压到指定文件夹…") : L("批量统一解压到…")) {
                    Task { await model.performLocalAction(.extractTo) }
                }
                if count == 1, let row = browser.selectedRows.first {
                    Divider()
                    let ext = row.url.pathExtension.lowercased()
                    Button(ext == "zip" || ext == "7z" ? L("加密或修改密码…") : L("另存为加密压缩包…")) {
                        model.presentLocalProtectionSheet(for: row.url)
                    }
                }
            }

        case .compress:
            splitShell(
                symbol: "plus",
                title: L("压缩为…"),
                primaryID: "toolbar.compressPrimary",
                menuID: "toolbar.compressMenu",
                splitID: "toolbar.compressSplit",
                primaryAction: { Task { await model.performLocalAction(.compress) } }
            ) {
                Button(L("快速压缩为 ZIP")) {
                    let urls = browser.selectedRows.map(\.url)
                    Task { await model.quickCompress(urls, format: .zip, folder: browser.directory) }
                }
                Button(L("快速压缩为 7Z")) {
                    let urls = browser.selectedRows.map(\.url)
                    Task { await model.quickCompress(urls, format: .sevenZip, folder: browser.directory) }
                }
                Divider()
                Button(L("压缩为…")) { Task { await model.performLocalAction(.compress) } }
                Button(L("加密压缩为…")) { Task { await model.performLocalAction(.compressEncrypted) } }
            }
        }
    }

    private func splitShell<MenuContent: View>(
        symbol: String,
        title: String,
        primaryID: String,
        menuID: String,
        splitID: String,
        primaryAction: @escaping () -> Void,
        @ViewBuilder menuContent: () -> MenuContent
    ) -> some View {
        HStack(spacing: 0) {
            Button(action: primaryAction) {
                HStack(spacing: 5) {
                    Image(systemName: symbol)
                        .font(.system(size: 11.5, weight: .bold))
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: maxLabelWidth, alignment: .leading)
                }
            }
            .buttonStyle(SplitExtractPrimaryButtonStyle(isDisabled: false, isHovered: $mainHover, isPressed: $pressing))
            .accessibilityLabel(title)
            .accessibilityIdentifier(primaryID)

            Rectangle()
                .fill(Theme.inkOnAccent.opacity(0.18))
                .frame(width: 1, height: 14)

            Menu {
                menuContent()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Theme.inkOnAccent)
                    .frame(width: 28, height: Theme.toolbarControlHeight)
                    .background(menuHover ? Theme.inkOnAccent.opacity(0.08) : .clear)
                    .contentShape(.rect)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .onHover { menuHover = $0 }
            .accessibilityIdentifier(menuID)
        }
        .frame(height: Theme.toolbarControlHeight)
        .background(amberCapsule)
        .clipShape(.capsule)
        .shadow(
            color: Theme.accent.opacity(scheme == .dark ? (mainHover || menuHover ? 0.34 : 0.20) : (mainHover || menuHover ? 0.28 : 0.16)),
            radius: mainHover || menuHover ? 7 : 2.5,
            y: mainHover || menuHover ? 3 : 1
        )
        .scaleEffect(pressing ? 0.985 : 1)
        .fixedSize()
        .background(ToolbarFrameAnchor(id: splitID))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(splitID)
    }

    private var amberCapsule: some View {
        Capsule()
            .fill(LinearGradient(colors: [Theme.accentGradientStart, Theme.accentGradientEnd], startPoint: .top, endPoint: .bottom))
            .overlay {
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [Theme.specularHighlight.opacity(scheme == .dark ? 0.42 : 0.48), .clear],
                            startPoint: .top,
                            endPoint: .center
                        ),
                        lineWidth: 0.5
                    )
            }
    }
}

/// Transparent non-interactive anchor view used by UI alignment tests to read exact AppKit frames.
struct ToolbarFrameAnchor: NSViewRepresentable {
    let id: String
    var value: String? = nil

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.anchorID = id
        view.anchorValue = value
        return view
    }

    func updateNSView(_ view: AnchorView, context: Context) {
        view.anchorID = id
        view.anchorValue = value
    }

    final class AnchorView: NSView {
        var anchorID: String = ""
        var anchorValue: String? = nil
        override var isOpaque: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func accessibilityIdentifier() -> String { anchorID }
        override func accessibilityValue() -> Any? { anchorValue }
    }
}
