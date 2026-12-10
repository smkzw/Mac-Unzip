import AppKit
import ArchiveKit
import QuickLookUI
import SwiftUI

/// An open archive: where the list is in the archive on top, the list or the
/// gallery in a card on the paper, the pane beside them when wanted, and
/// whatever state is on top of that (loading, a password, an activity).
struct DocumentView: View {
    @Environment(AppModel.self) private var model
    @Bindable var session: DocumentSession
    /// The width the list and the pane have between them.
    @State private var width: CGFloat = 0

    var body: some View {
        @Bindable var session = session
        HStack(spacing: 0) {
            // The list keeps room for its columns whatever the pane takes.
            content
                .frame(minWidth: 300)
            if session.showsPreview {
                PaneHandle { session.paneWidth = min(520, max(280, session.paneWidth + $0)) }
                    .frame(width: 8)
                // A panel of the family's, the way the panels of its windows are: the surface, edged, from the
                // bar to the bottom of the window, a gap of the paper between it and what stands beside it.
                InspectorPane(session: session)
                    .frame(width: paneWidth)
                    .pane()
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .overlay {
            if session.lock != nil { LockView(session: session) }
        }
        .overlay(alignment: .bottom) {
            if let activity = session.activity {
                ActivityView(activity: activity) { session.cancel() }
                    .padding(.bottom, 14)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.22), value: session.activity == nil)
        .navigationTitle(session.name)
        .dropDestination(for: URL.self) { items, _ in _ = session.drop(items) }
    }

    /// The pane keeps the width it was given while the window has room for it.
    /// A narrow window leaves the list its 300 and the pane the rest.
    private var paneWidth: CGFloat {
        width == 0 ? session.paneWidth : min(session.paneWidth, max(280, width - 8 - 300))
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            if session.phase == .ready {
                Crumbs(session: session)
            }
            list
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // The list runs to the bottom of the window, as the panels of the family's windows do: nothing under it.
        .padding(.leading, 16)
        .padding(.trailing, session.showsPreview ? 0 : 16)
        .padding(.top, 12)
    }

    /// The list is an AppKit table, which draws over anything stacked with it:
    /// the empty state stands in its place instead of above it.
    @ViewBuilder
    private var list: some View {
        switch session.phase {
        case .loading:
            StateView(symbol: "doc.zipper", title: L("正在读取…"), subtitle: session.name)
        case let .failed(failure):
            StateView(
                symbol: "exclamationmark.triangle", title: failure.title, subtitle: failure.message,
                actionTitle: L("关闭标签页"), action: { model.close(session) }
            )
        case .ready:
            if session.rows.isEmpty {
                StateView(
                    symbol: session.isSearching ? "magnifyingglass" : (session.viewMode == .gallery ? "photo.on.rectangle" : "folder"),
                    title: session.isSearching ? L("没有匹配的项目") : (session.viewMode == .gallery ? L("这个文件夹里没有图片或视频") : L("这个文件夹是空的"))
                )
            } else if session.viewMode == .list {
                EntryListView(session: session)
            } else {
                GalleryView(session: session)
            }
        }
    }
}

// MARK: - Bar

/// What the window does with the archive it shows: at the right of the bar,
/// the one action to take last.
struct DocumentActions: View {
    @Environment(AppModel.self) private var model
    @Bindable var session: DocumentSession

    var body: some View {
        HStack(spacing: 8) {
            Segmented(
                selection: Binding(
                    get: { session.viewMode },
                    set: { session.viewMode = $0; AppPreferences.viewMode = $0 }
                ),
                choices: [ViewMode.list, .gallery],
                name: Self.modeName
            ) { mode in
                Image(systemName: mode == .list ? "list.bullet" : "square.grid.2x2")
                    .font(.system(size: 13, weight: .medium))
            }
            .disabled(!session.isReady)

            Button { session.showsPreview.toggle() } label: { Image(systemName: "sidebar.right") }
                .buttonStyle(IconButtonStyle(on: session.showsPreview))
                .accessibilityLabel(L("预览"))
                .help(L("显示或隐藏预览面板"))
            Button { session.verify() } label: { Image(systemName: "checkmark.seal") }
                .buttonStyle(IconButtonStyle())
                .accessibilityLabel(L("校验完整性"))
                .disabled(!session.isReady || session.busy)
                .help(L("校验完整性…"))

            SearchBox(text: $session.searchText)
                .frame(width: 190)
                .disabled(!session.isReady)

            Rule(vertical: true)
                .padding(.horizontal, 2)

            Button { session.extract() } label: {
                Label(session.selection.isEmpty ? L("解压") : L("解压选中项"), systemImage: "arrow.down")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(!session.isReady || session.busy)
            .help(L("解压到压缩包所在的文件夹"))

            moreMenu
        }
    }

    private static func modeName(_ mode: ViewMode) -> String {
        mode == .list ? L("列表") : L("画廊")
    }

    private var moreMenu: some View {
        Menu {
            Section {
                Button(L("解压到…")) { session.extractElsewhere() }
                    .disabled(!session.isReady || session.busy)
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
                }
            } header: {
                Text(L("文件名编码"))
            }
            if session.isEditable {
                Section {
                    Button(L("添加文件到这个文件夹…")) { session.chooseFilesToAdd() }
                        .disabled(session.busy)
                }
            }
            Section {
                Button(L("在 Finder 中显示压缩包")) { model.reveal(session.url) }
                Button(L("拷贝压缩包的路径")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(session.url.path, forType: .string)
                }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.button)
        .buttonStyle(IconButtonStyle())
        .accessibilityLabel(L("更多"))
        .help(L("解压到其他位置、排序、编码等"))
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

/// The window's search box, in the bar. A `TextField` of our own: `.searchable`
/// puts a field in the toolbar, which this window does not have, and shows
/// what is typed without passing it on.
struct SearchBox: View {
    @Binding var text: String

    var body: some View {
        // Escape empties the field, as it does in the Finder.
        FamilyField {
            TextField(L("搜索"), text: $text)
                // Room for the glass and the way to clear it, which are drawn over the field.
                .padding(.leading, 20)
                .padding(.trailing, 18)
                .onExitCommand { text = "" }
        }
        .overlay(alignment: .leading) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.ink4)
                .padding(.leading, 8)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .trailing) {
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.ink3)
                        .padding(6)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("清除"))
            }
        }
    }
}

struct EncodingMenu {
    struct Option {
        let preference: LegacyEncodingPreference
        let name: String
    }

    /// What a garbled name may have been stored as.
    static let options = [
        Option(preference: .automatic, name: L("自动")),
        Option(preference: .utf8, name: "UTF-8"),
        Option(preference: .gbk, name: L("简体中文（GBK）")),
        Option(preference: .shiftJIS, name: L("日文（Shift-JIS）")),
        Option(preference: .eucKR, name: L("韩文（EUC-KR）")),
        Option(preference: .cp437, name: L("西文（CP437）")),
    ]
}

// MARK: - Path

/// Where in the archive the list is, the way back through where it was, and
/// the way up. The crumbs are the family's: quiet until the pointer is over
/// one, the last of them the ink.
struct Crumbs: View {
    @Bindable var session: DocumentSession

    private var crumbs: [(id: Int?, name: String)] { session.tree?.breadcrumb(to: session.folder) ?? [] }

    var body: some View {
        HStack(spacing: 2) {
            Button { session.goBack() } label: { Image(systemName: "chevron.backward") }
                .buttonStyle(IconButtonStyle())
                .accessibilityLabel(L("后退"))
                .disabled(!session.canGoBack)
                .help(L("后退"))
            Button { session.goForward() } label: { Image(systemName: "chevron.forward") }
                .buttonStyle(IconButtonStyle())
                .accessibilityLabel(L("前进"))
                .disabled(!session.canGoForward)
                .help(L("前进"))
            Button {
                if !session.goUp() { NSWorkspace.shared.activateFileViewerSelecting([session.url]) }
            } label: {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(IconButtonStyle())
            .accessibilityLabel(L("上一层"))
            .help(L("上一层"))
            .disabled(session.isSearching)

            Rule(vertical: true)
                .frame(height: 18)
                .padding(.horizontal, 6)

            if session.isSearching {
                Label(L("搜索结果"), systemImage: "magnifyingglass")
                    .foregroundStyle(Theme.ink2)
            } else {
                Menu {
                    ForEach(Array(crumbs.enumerated()), id: \.offset) { _, crumb in
                        Button(crumb.name.isEmpty ? session.name : crumb.name) {
                            session.folder = crumb.id
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.zipper")
                        Text(session.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 240)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .contentShape(.rect)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .foregroundStyle(Theme.ink2)
                .help(L("跳到某一层文件夹"))

                let deeper = Array(crumbs.dropFirst())
                ForEach(Array(deeper.enumerated()), id: \.offset) { index, crumb in
                    chevron
                    if index == deeper.count - 1 {
                        Text(crumb.name)
                            .lineLimit(1)
                            .textSelection(.enabled)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                    } else {
                        Button(crumb.name) { session.folder = crumb.id }
                            .buttonStyle(CrumbButtonStyle())
                    }
                }
            }

            Spacer(minLength: 8)
            Pill(text: summary)
        }
        .font(Theme.body)
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(Theme.ink4)
    }

    private var summary: String {
        if let matches = session.matches {
            return L("找到 %lld 个项目", matches)
        }
        guard let info = session.info else { return "" }
        let folders = session.rows.filter(\.isDirectory).count
        let files = session.rows.count - folders
        if session.folder == nil {
            return L("%lld 个项目，共 %@ · %@", info.fileCount + info.directoryCount, Format.size(info.totalSize), info.formatName)
        }
        return files == 0 ? L("%lld 个文件夹", folders) : (folders == 0 ? L("%lld 个文件", files) : L("%lld 个文件夹，%lld 个文件", folders, files))
    }
}

/// A folder on the way down to the one shown: nothing round it until the
/// pointer finds it.
private struct CrumbButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(hovering ? Theme.ink : Theme.ink2)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(hovering ? Theme.surface3 : .clear, in: .rect(cornerRadius: 6))
            .contentShape(.rect)
            .onHover { hovering = $0 }
    }
}

/// The way to make the pane wider or narrower: the gap of the paper between
/// the list and the pane, eight wide. Under the pointer, and while it is
/// dragged, the accent's line shows in it.
private struct PaneHandle: NSViewRepresentable {
    let resize: (CGFloat) -> Void

    func makeNSView(context: Context) -> Handle {
        let handle = Handle()
        handle.resize = resize
        return handle
    }

    func updateNSView(_ handle: Handle, context: Context) {
        handle.resize = resize
    }

    final class Handle: NSView {
        var resize: ((CGFloat) -> Void)?
        private var lastX: CGFloat = 0
        private var dragging = false
        private var hovering = false
        private var tracking: NSTrackingArea?

        override var acceptsFirstResponder: Bool { false }
        override var isOpaque: Bool { false }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .columnResize)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            guard tracking == nil else { return }
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
            addTrackingArea(area)
            tracking = area
        }

        override func draw(_ dirtyRect: NSRect) {
            guard hovering || dragging else { return }
            Theme.ns("accentLine").setFill()
            NSBezierPath(roundedRect: NSRect(x: 3, y: 0, width: 2, height: bounds.height), xRadius: 1, yRadius: 1).fill()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }

        override func mouseEntered(with event: NSEvent) {
            hovering = true
            needsDisplay = true
        }

        override func mouseExited(with event: NSEvent) {
            hovering = false
            needsDisplay = true
        }

        override func mouseDown(with event: NSEvent) {
            dragging = true
            lastX = event.locationInWindow.x
            needsDisplay = true
        }

        override func mouseDragged(with event: NSEvent) {
            let x = event.locationInWindow.x
            resize?(x - lastX)
            lastX = x
        }

        override func mouseUp(with event: NSEvent) {
            dragging = false
            needsDisplay = true
        }
    }
}

// MARK: - States

/// The middle of an otherwise empty area: a symbol, a heading in the serif, and a way out.
struct StateView: View {
    let symbol: String
    let title: String
    var subtitle: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(Theme.ink4)
                .padding(.bottom, 4)
            Text(title)
                .font(Theme.display)
                .multilineTextAlignment(.center)
            if let subtitle {
                Text(subtitle)
                    .font(Theme.body)
                    .foregroundStyle(Theme.ink3)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}

/// The archive wants a password. What was under way resumes once it is given.
/// A dialog on the paper, as the family's dialogs are: the surface, edged,
/// with its buttons along the bottom.
struct LockView: View {
    @Bindable var session: DocumentSession
    @State private var password = ""

    var body: some View {
        ZStack {
            // A color rather than a material: it has to hide the list, which is an AppKit view.
            Rectangle().fill(Theme.paper.opacity(0.94)).ignoresSafeArea()
            VStack(spacing: 12) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(Theme.ink3)
                    .frame(width: 64, height: 64)
                    .background(Theme.surface2, in: .circle)
                Text(L("需要密码"))
                    .font(Theme.title)
                Text(subtitle)
                    .font(Theme.body)
                    .foregroundStyle(Theme.ink3)
                    .multilineTextAlignment(.center)
                FamilyField(autofocus: true) {
                    SecureField(L("密码"), text: $password)
                        .onSubmit { session.unlock(with: password) }
                }
                .frame(maxWidth: 280)
                .padding(.top, 4)
                HStack {
                    Button(L("取消")) { session.dismissLock() }
                        .keyboardShortcut(.cancelAction)
                    Button(L("解锁")) { session.unlock(with: password) }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(password.isEmpty)
                }
                .padding(.top, 6)
            }
            .padding(26)
            .background(Theme.surface, in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line))
            // It floats over the content, so it is one of the things that has a shade under it.
            .shadow(color: Theme.shadow.opacity(0.30), radius: 28, y: 10)
            .frame(maxWidth: 420)
        }
    }

    private var subtitle: String {
        if (session.lock?.attempts ?? 0) > 0 { return L("密码不正确，请重试。") }
        return session.phase == .loading
            ? L("“%@”受密码保护。", session.name)
            : L("这个压缩包里的项目已加密。")
    }
}

/// What is going on, and the way to stop it.
struct ActivityView: View {
    let activity: DocumentSession.Activity
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if let progress = activity.progress {
                Meter(value: progress)
                    .frame(width: 96)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
            Text(activity.label)
                .font(Theme.body)
            Button(action: cancel) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(Theme.ink3)
            }
            .buttonStyle(.plain)
            .help(L("取消"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .floatingCapsule()
    }
}

/// A word for a moment, with something to click. Dark, in the ink: it lies
/// over whatever is on the window and has to be read on all of it.
struct ToastView: View {
    let toast: Toast
    let dismiss: () -> Void

    /// Said with a mark of what went wrong.
    private var isWarning: Bool {
        ["exclamationmark", "xmark", "triangle"].contains(where: toast.symbol.hasPrefix)
    }

    private var ground: Color { isWarning ? Theme.risk : Theme.ink }
    private var ink: Color { isWarning ? Color.white : Theme.surface }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: toast.symbol)
                .foregroundStyle(ink)
            Text(toast.text)
                .foregroundStyle(ink)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if let title = toast.actionTitle, let action = toast.action {
                Button(title, action: action)
                    .buttonStyle(.plain)
                    .foregroundStyle(ink)
                    .underline()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(maxWidth: 620)
        .background(ground, in: .capsule)
        // The family's shade under what floats: deeper than a capsule of the surface's.
        .shadow(color: Theme.shadow.opacity(0.26), radius: 16, y: 8)
        .contentShape(.rect)
        .onTapGesture(perform: dismiss)
    }
}
