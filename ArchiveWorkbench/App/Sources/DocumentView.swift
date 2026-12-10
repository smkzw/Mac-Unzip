import AppKit
import ArchiveKit
import QuickLookUI
import SwiftUI

/// An open archive: path bar on top, the list or the gallery, the preview pane
/// beside them when wanted, and whatever state is on top of that (loading, a
/// password, an activity).
struct DocumentView: View {
    @Environment(AppModel.self) private var model
    @Bindable var session: DocumentSession

    var body: some View {
        @Bindable var session = session
        HSplitView {
            // The list keeps room for its columns whatever the pane takes.
            content
                .frame(minWidth: 300)
            if session.showsPreview {
                // A width of its own, between the list's and the pane's limits: left to
                // ask for one, a pane showing a picture asks for the picture's width.
                InspectorPane(session: session)
                    .frame(width: session.paneWidth)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                        session.paneWidth = min(520, max(280, width))
                    }
            }
        }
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
        .toolbar { documentToolbar }
    }

    private var content: some View {
        VStack(spacing: 0) {
            if session.phase == .ready {
                PathBar(session: session)
                Divider()
            }
            list
        }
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

    @ToolbarContentBuilder
    private var documentToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { session.goBack() } label: { Label(L("后退"), systemImage: "chevron.backward") }
                .disabled(!session.canGoBack)
            Button { session.goForward() } label: { Label(L("前进"), systemImage: "chevron.forward") }
                .disabled(!session.canGoForward)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { session.verify() } label: { Label(L("校验完整性"), systemImage: "checkmark.seal") }
                .disabled(!session.isReady || session.busy)
            Button { session.showsPreview.toggle() } label: { Label(L("预览"), systemImage: "sidebar.right") }
                .help(L("显示或隐藏预览面板"))
            // Two items, not one segmented picker: the system one hides the icon of
            // the chosen segment under its highlight, and a drawn one is not read.
            ViewModeButton(mode: .list, session: session)
            ViewModeButton(mode: .gallery, session: session)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { session.extract() } label: {
                Label(session.selection.isEmpty ? L("解压") : L("解压选中项"), systemImage: "arrow.down.circle")
            }
            .disabled(!session.isReady || session.busy)
            .help(L("解压到压缩包所在的文件夹"))
            moreMenu
        }
        ToolbarItem(placement: .primaryAction) {
            SearchBox(text: $session.searchText)
                .frame(width: 230)
                .disabled(!session.isReady)
        }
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
            Label(L("更多"), systemImage: "ellipsis.circle")
        }
        .menuStyle(.button)
        .fixedSize()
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

/// The window's search box. An `NSSearchField` of our own: `.searchable` puts a
/// field in the toolbar, but with no navigation stack behind the content it
/// shows what is typed without passing it on.
struct SearchBox: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.placeholderString = L("搜索")
        field.font = .systemFont(ofSize: 13)
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed(_:))
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        // Only when it changed from elsewhere (Escape in the list, a new tab).
        if field.stringValue != text { field.stringValue = text }
    }

    /// Escape empties the field, as it does in the Finder.
    final class Field: NSSearchField {
        override func cancelOperation(_ sender: Any?) {
            stringValue = ""
            sendAction(action, to: target)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        private let text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        @objc func changed(_ field: NSSearchField) {
            text.wrappedValue = field.stringValue
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            changed(field)
        }
    }
}

/// List or gallery: lit while it is the one shown.
private struct ViewModeButton: View {
    let mode: ViewMode
    @Bindable var session: DocumentSession

    private var chosen: Bool { session.viewMode == mode }
    private var title: String { mode == .list ? L("列表") : L("画廊") }

    var body: some View {
        Button {
            session.viewMode = mode
            AppPreferences.viewMode = mode
        } label: {
            VStack(spacing: 4) {
                Image(systemName: mode == .list ? "list.bullet" : "square.grid.2x2")
                    .font(.system(size: 13, weight: chosen ? .semibold : .regular))
                    .foregroundStyle(chosen ? Color.accentColor : Color.secondary)
                    .frame(width: 28, height: 20)
                Circle()
                    .fill(chosen ? Color.accentColor : Color.clear)
                    .frame(width: 4, height: 4)
            }
        }
        .buttonStyle(.plain)
        .disabled(!session.isReady)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(chosen ? .isSelected : [])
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

/// Where in the archive the list is, and the way up.
struct PathBar: View {
    @Bindable var session: DocumentSession

    private var crumbs: [(id: Int?, name: String)] { session.tree?.breadcrumb(to: session.folder) ?? [] }

    var body: some View {
        HStack(spacing: 2) {
            Button {
                if !session.goUp() { NSWorkspace.shared.activateFileViewerSelecting([session.url]) }
            } label: {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.borderless)
            .help(L("上一层"))
            .disabled(session.isSearching)

            Divider().frame(height: 14).padding(.horizontal, 4)
            if session.isSearching {
                Label(L("搜索结果"), systemImage: "magnifyingglass")
                    .foregroundStyle(.secondary)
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
                        Text(session.name).lineLimit(1).truncationMode(.middle)
                    }
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .fixedSize()
                .help(L("跳到某一层文件夹"))
                ForEach(crumbs.dropFirst(), id: \.id) { crumb in
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    Text(crumb.name)
                        .lineLimit(1)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 8)
            Text(summary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .textSelection(.enabled)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(BarStyle.background)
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

// MARK: - States

/// The middle of an otherwise empty area: a symbol, a line, and a way out.
struct StateView: View {
    let symbol: String
    let title: String
    var subtitle: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 4)
            Text(title)
                .font(.title3.weight(.medium))
            if let subtitle {
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}

/// The archive wants a password. What was under way resumes once it is given.
struct LockView: View {
    @Bindable var session: DocumentSession
    @FocusState private var focused: Bool
    @State private var password = ""

    var body: some View {
        ZStack {
            // A color rather than a material: it has to hide the list, which is an AppKit view.
            Rectangle().fill(Color(nsColor: .windowBackgroundColor).opacity(0.88)).ignoresSafeArea()
            VStack(spacing: 12) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 34, weight: .regular))
                    .foregroundStyle(.tint)
                    .frame(width: 76, height: 76)
                    .background(.fill.tertiary, in: .circle)
                Text(L("需要密码"))
                    .font(.title2.weight(.bold))
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                SecureField(L("密码"), text: $password)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 280)
                    .focused($focused)
                    .onSubmit { session.unlock(with: password) }
                    .padding(.top, 4)
                HStack {
                    Button(L("取消")) { session.dismissLock() }
                        .keyboardShortcut(.cancelAction)
                    Button(L("解锁")) { session.unlock(with: password) }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .disabled(password.isEmpty)
                }
            }
            .padding(30)
            .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.primary.opacity(0.08)))
            .shadow(color: .black.opacity(0.3), radius: 24, y: 8)
            .frame(maxWidth: 440)
        }
        .onAppear { focused = true }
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
                ProgressView(value: progress)
                    .frame(width: 96)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
            Text(activity.label)
                .font(.callout)
            Button(action: cancel) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help(L("取消"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .floatingCapsule()
    }
}

/// A word for a moment, with something to click.
struct ToastView: View {
    let toast: Toast
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: toast.symbol)
                .foregroundStyle(.tint)
            Text(toast.text)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if let title = toast.actionTitle, let action = toast.action {
                Button(title, action: action)
                    .buttonStyle(.link)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: 560)
        .floatingCapsule()
        .contentShape(.rect)
        .onTapGesture(perform: dismiss)
    }
}

extension View {
    /// The look of something floating over the content for a moment: a
    /// capsule of the panel color with a soft shadow. A plain color, as
    /// materials and glass do not stay behind what they are the background of
    /// beside an AppKit view.
    func floatingCapsule() -> some View {
        background(Color(nsColor: .controlBackgroundColor), in: .capsule)
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
            .shadow(color: .black.opacity(0.28), radius: 14, y: 5)
    }
}
