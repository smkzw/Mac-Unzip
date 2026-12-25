import AppKit
import ArchiveKit
import SwiftUI
import UniformTypeIdentifiers

/// The window with nothing open: where archives come from. The family's empty
/// state: the app and its one line in the serif, what was open lately as chips,
/// and the card to drop on.
struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @State private var recents: [URL] = RecentArchives.list()
    @State private var targeted = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 20)
            masthead
            if !recents.isEmpty { recentsSection.padding(.top, 22) }
            // One group in the middle of the window: the heading and under it the card.
            dropZone.padding(.top, recents.isEmpty ? 36 : 40)
            Spacer(minLength: 20)
        }
        .padding(.horizontal, 40)
        .padding(.bottom, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(L("Mac 解霸"))
        .dropDestination(for: URL.self) { items, _ in
            model.receive(items)
            return !items.isEmpty
        }
        .onChange(of: model.sessions.count) { _, _ in recents = RecentArchives.list() }
    }

    /// The app and what it does: as large as the family's empty states have
    /// their picture, and the serif for the line under it.
    private var masthead: some View {
        VStack(spacing: 8) {
            Image(nsImage: Icons.appIcon)
                .resizable()
                .frame(width: 56, height: 56)
            Text(L("打开、浏览、解压、创建"))
                .font(Theme.hero)
            Text(L("ZIP、7Z、RAR、TAR、GZ、BZ2、XZ、ZST、DMG、ISO 等数十种格式"))
                .font(Theme.body)
                .foregroundStyle(Theme.ink3)
        }
        .padding(.bottom, 6)
    }

    /// The family's place to drop on: a card of the ground of a list, edged
    /// with a dashed line, which takes the accent while something is held
    /// over it.
    private var dropZone: some View {
        VStack(spacing: 8) {
            Image(systemName: "arrow.down.doc")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(targeted ? Theme.accent : Theme.ink4)
            Text(L("将压缩包拖到这里"))
                .font(Theme.display)
            Text(L("拖入文件或文件夹，则用它们创建压缩包"))
                .font(Theme.body)
                .foregroundStyle(Theme.ink3)
            HStack(spacing: 8) {
                Button(L("打开压缩包…")) { model.chooseArchives() }
                    .buttonStyle(PrimaryButtonStyle())
                Button(L("新建压缩包…")) { model.createArchive() }
            }
            .padding(.top, 10)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 36)
        .frame(maxWidth: 560)
        .glassCard(radius: Theme.radiusLG, tint: targeted ? Theme.accentSoft : nil)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusLG - 5)
                .strokeBorder(targeted ? Theme.accent : Theme.lineStrong.opacity(0.65), style: StrokeStyle(lineWidth: targeted ? 2 : 1.25, dash: [6, 5]))
                .padding(5)
                .allowsHitTesting(false)
        )
        .dropDestination(for: URL.self) { items, _ in
            model.receive(items)
            return !items.isEmpty
        } isTargeted: { targeted = $0 }
        .frame(maxWidth: .infinity)
    }

    private var recentsSection: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 8) {
                Text(L("最近打开"))
                    .font(Theme.caption)
                    .foregroundStyle(Theme.ink3)
                // A line of chips takes as many as fit, each line centred.
                Flow(spacing: 8, centred: true) {
                    ForEach(recents, id: \.absoluteString) { url in
                        RecentChip(url: url, open: { model.open(url) }, remove: { url in
                            RecentArchives.remove(url)
                            recents = RecentArchives.list()
                        })
                    }
                }
                .frame(maxWidth: 720)
            }
        }
        .frame(maxHeight: 150)
    }
}

/// What the window does with no archive open, at the right of the bar. The
/// action to open one is the drop card's: there is one filled button on a screen.
struct WelcomeActions: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button(L("批量解压…")) { model.chooseToExtract() }
            .help(L("一次解压多个压缩包"))
    }
}

/// An archive opened lately: a chip to open it by, with the commands a tab has.
private struct RecentChip: View {
    let url: URL
    let open: () -> Void
    let remove: (URL) -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 5) {
                Image(nsImage: Icons.icon(url.pathExtension.lowercased()))
                    .resizable()
                    .frame(width: 16, height: 16)
                Text(url.lastPathComponent)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .contentShape(.capsule)
        }
        .buttonStyle(ChipButtonStyle())
        .help(url.path)
        .contextMenu {
            Button(L("打开")) { open() }
            Button(L("在 Finder 中显示")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Divider()
            Button(L("从“最近打开”移除")) { remove(url) }
        }
    }
}

// MARK: - Sheets

/// Whatever the window is asking or telling. A dialog is the sheet itself: the
/// surface, as the family's dialogs are, with its buttons along its bottom. A
/// form is a screen of the family's: the paper, its parts in cards.
struct PromptView: View {
    @Binding var prompt: Prompt?

    var body: some View {
        Group {
            switch prompt {
            case let .failure(failure, recovery):
                dialog { FailureView(failure: failure, recovery: recovery) { prompt = nil } }
            case let .delete(names, totalCount, confirm):
                dialog {
                    ConfirmDeleteView(names: names, totalCount: totalCount) {
                        confirm()
                        prompt = nil
                    } cancel: { prompt = nil }
                }
            case let .rename(name, apply):
                dialog {
                    RenameView(name: name) { renamed in
                        apply(renamed)
                        prompt = nil
                    } cancel: { prompt = nil }
                }
            case let .create(model):
                CreateView(model: model) { prompt = nil }
                    .canvasWindow()
            case let .queue(queue):
                QueueView(queue: queue) { prompt = nil }
                    .canvasWindow()
            case let .severalArchives(urls):
                dialog { SeveralArchivesView(urls: urls) { prompt = nil } }
            case nil:
                EmptyView()
            }
        }
        // The main actions say so themselves; the others are the family's other button.
        .buttonStyle(SecondaryButtonStyle())
    }

    private func dialog<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content().dialogSheet()
    }
}

/// Something went wrong, said plainly, with the way out when there is one.
struct FailureView: View {
    let failure: Failure
    let recovery: ((Failure.Recovery) -> Void)?
    let close: () -> Void

    private var symbol: (String, Color) {
        failure.severity == .warning ? ("exclamationmark.triangle.fill", Theme.warn) : ("xmark.octagon.fill", Theme.risk)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: symbol.0)
                        .font(.system(size: 22))
                        .foregroundStyle(symbol.1)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(failure.title)
                            .font(Theme.title)
                        Text(failure.message)
                            .foregroundStyle(Theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !failure.details.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(failure.details.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(size: 12, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(10)
                    }
                    .frame(maxHeight: 150)
                    .background(Theme.dataSubtle, in: .rect(cornerRadius: Theme.radiusMD))
                    .overlay(RoundedRectangle(cornerRadius: Theme.radiusMD).strokeBorder(Theme.line))
                }
            }
            .padding(18)
            HStack {
                Button(L("好"), action: close)
                    .keyboardShortcut(.cancelAction)
                if failure.recovery == .overrideLimits, let recovery {
                    Gap()
                    Button(L("仍然解压")) { recovery(.overrideLimits); close() }
                        .buttonStyle(PrimaryButtonStyle())
                        .keyboardShortcut(.defaultAction)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .dialogFoot()
        }
        .frame(width: 460)
    }
}

struct ConfirmDeleteView: View {
    let names: [String]
    let totalCount: Int
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Label(L("从压缩包移除 %lld 个项目？", totalCount), systemImage: "trash")
                    .font(Theme.title)
                    .foregroundStyle(Theme.risk)
                // The first few by name and the rest as a count: a dialog holds no more than that,
                // and two of what is chosen may be one name in two folders.
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(names.prefix(6).enumerated()), id: \.offset) { _, name in
                        Text(name).lineLimit(1)
                    }
                    if names.count > 6 { Text(L("以及另外 %lld 个", names.count - 6)).foregroundStyle(Theme.ink3) }
                }
                .foregroundStyle(Theme.ink2)
                Text(L("压缩包会先被改写一份副本，核对无误后才替换原文件。"))
                    .foregroundStyle(Theme.ink3)
            }
            .padding(18)
            HStack {
                Button(L("取消"), action: cancel)
                    .keyboardShortcut(.cancelAction)
                Gap()
                Button(L("移除"), action: confirm)
                    .buttonStyle(DangerPrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .dialogFoot()
        }
        .frame(width: 380)
    }
}

struct RenameView: View {
    @State private var name: String
    @State private var typing = false
    let apply: (String) -> Void
    let cancel: () -> Void

    init(name: String, apply: @escaping (String) -> Void, cancel: @escaping () -> Void) {
        _name = State(initialValue: name)
        self.apply = apply
        self.cancel = cancel
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L("重新命名"))
                    .font(Theme.title)
                FieldChrome(focused: typing) {
                    NameField(text: $name, typing: $typing) { apply(name) }
                }
            }
            .padding(18)
            HStack {
                Button(L("取消"), action: cancel)
                    .keyboardShortcut(.cancelAction)
                Gap()
                Button(L("好")) { apply(name) }
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .dialogFoot()
        }
        .frame(width: 380)
    }
}

/// The name field of a rename: on focus it selects the name and leaves the
/// extension alone, the way the Finder does. It is AppKit's, for that; it
/// reports whether the keyboard is in it, and the chrome around it is drawn
/// from that.
struct NameField: NSViewRepresentable {
    @Binding var text: String
    @Binding var typing: Bool
    let submit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(field: self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.placeholderString = L("名称")
        field.font = .systemFont(ofSize: 13)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.delegate = context.coordinator
        field.lineBreakMode = .byTruncatingMiddle
        DispatchQueue.main.async {
            guard let window = field.window else { return }
            window.makeFirstResponder(field)
            let stem = text.lastIndex(of: ".").map { text.distance(from: text.startIndex, to: $0) } ?? text.count
            (field.currentEditor() as? NSTextView)?.selectedRange = NSRange(location: 0, length: stem)
        }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        if field.stringValue != text { field.stringValue = text }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        private let field: NameField

        init(field: NameField) {
            self.field = field
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextField else { return }
            field.text = editor.stringValue
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            field.typing = true
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            field.typing = false
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                field.submit()
                return true
            }
            return false
        }
    }
}

/// Several archives at once.
struct SeveralArchivesView: View {
    @Environment(AppModel.self) private var model
    let urls: [URL]
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Label(L("打开了 %lld 个压缩包", urls.count), systemImage: "doc.on.doc")
                    .font(Theme.title)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(urls.prefix(6), id: \.absoluteString) { Text($0.lastPathComponent).lineLimit(1) }
                    if urls.count > 6 { Text(L("以及另外 %lld 个", urls.count - 6)).foregroundStyle(Theme.ink3) }
                }
                .foregroundStyle(Theme.ink2)
            }
            .padding(18)
            HStack {
                Button(L("取消")) { close() }
                    .keyboardShortcut(.cancelAction)
                Gap()
                Button(L("全部解压到各自的文件夹")) {
                    close()
                    model.extractAll(urls)
                }
                Button(L("在标签页中打开")) {
                    close()
                    urls.forEach { model.open($0) }
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .dialogFoot()
        }
        .frame(width: 460)
    }
}
