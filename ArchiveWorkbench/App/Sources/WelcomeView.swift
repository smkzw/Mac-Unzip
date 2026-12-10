import AppKit
import ArchiveKit
import SwiftUI
import UniformTypeIdentifiers

/// The window with nothing open: where archives come from.
struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @State private var recents: [URL] = RecentArchives.list()
    @State private var targeted = false

    var body: some View {
        VStack(spacing: 28) {
            Spacer(minLength: 12)
            masthead
            dropZone
            if !recents.isEmpty { recentsSection }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 32)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(L("Mac 解霸"))
        .dropDestination(for: URL.self) { items, _ in
            model.receive(items)
            return !items.isEmpty
        }
        .onChange(of: model.sessions.count) { _, _ in recents = RecentArchives.list() }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { model.chooseArchives() } label: { Label(L("打开"), systemImage: "folder") }
                    .help(L("打开压缩包…"))
                Button { model.createArchive() } label: { Label(L("新建压缩包"), systemImage: "plus.rectangle.on.folder") }
            }
        }
    }

    private var masthead: some View {
        VStack(spacing: 8) {
            Image(nsImage: Icons.appIcon)
                .resizable()
                .frame(width: 112, height: 112)
            // In the serif, as the heading of each app of the family is.
            Text(L("打开、浏览、解压、创建"))
                .font(.system(.title2, design: .serif).weight(.medium))
            Text(L("ZIP、7Z、RAR、TAR、GZ、BZ2、XZ、ZST、DMG、ISO 等数十种格式"))
                .font(.callout)
                .foregroundStyle(Theme.ink3)
        }
    }

    private var dropZone: some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.down.doc")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(targeted ? Theme.accent : Theme.ink4)
            Text(L("将压缩包拖到这里"))
                .font(.title3.weight(.medium))
            Text(L("拖入文件或文件夹，则用它们创建压缩包"))
                .font(.callout)
                .foregroundStyle(Theme.ink3)
            HStack(spacing: 12) {
                Button(L("打开压缩包…")) { model.chooseArchives() }
                    .buttonStyle(PrimaryButtonStyle())
                Button(L("新建压缩包…")) { model.createArchive() }
                    .buttonStyle(SecondaryButtonStyle())
                Button(L("批量解压…")) { model.chooseToExtract() }
                    .buttonStyle(SecondaryButtonStyle())
            }
            .padding(.top, 6)
        }
        .padding(.horizontal, 48)
        .padding(.vertical, 36)
        .frame(maxWidth: 620)
        // A surface, edged with a dashed line for what may be dropped on it.
        .background(targeted ? AnyShapeStyle(Theme.accentSoft) : AnyShapeStyle(Theme.surface), in: .rect(cornerRadius: Theme.cardRadius + 4))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cardRadius + 4)
                .strokeBorder(targeted ? Theme.accentLine : Theme.lineStrong, style: StrokeStyle(lineWidth: targeted ? 3 : 1, dash: [8]))
        )
        .dropDestination(for: URL.self) { items, _ in
            model.receive(items)
            return !items.isEmpty
        } isTargeted: { targeted = $0 }
    }

    private var recentsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("最近打开"))
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 10)], alignment: .leading, spacing: 10) {
                ForEach(recents, id: \.absoluteString) { url in
                    RecentTile(url: url, open: { model.open(url) }, remove: { url in
                        RecentArchives.remove(url)
                        recents = RecentArchives.list()
                    })
                }
            }
            .padding(.horizontal, 1)
        }
        .frame(maxWidth: 900)
    }
}

struct RecentTile: View {
    let url: URL
    let open: () -> Void
    let remove: (URL) -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 9) {
            Image(nsImage: Icons.icon(url.pathExtension.lowercased()))
                .resizable()
                .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(url.lastPathComponent)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(url.deletingLastPathComponent().lastPathComponent)
                    .font(.caption)
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(Theme.surface, in: .rect(cornerRadius: Theme.cardRadius))
        // Under the pointer its edge is the stronger one, as a card's is.
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(hovering ? Theme.lineStrong : Theme.line))
        .contentShape(.rect(cornerRadius: Theme.cardRadius))
        .onTapGesture(perform: open)
        .onHover { hovering = $0 }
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

/// Whatever the window is asking or telling.
struct PromptView: View {
    @Binding var prompt: Prompt?

    var body: some View {
        Group {
            switch prompt {
            case let .failure(failure, recovery):
                FailureView(failure: failure, recovery: recovery) { prompt = nil }
            case let .delete(names, confirm):
                ConfirmDeleteView(names: names) {
                    confirm()
                    prompt = nil
                } cancel: { prompt = nil }
            case let .rename(name, apply):
                RenameView(name: name) { renamed in
                    apply(renamed)
                    prompt = nil
                } cancel: { prompt = nil }
            case let .create(model):
                CreateView(model: model) { prompt = nil }
            case let .queue(queue):
                QueueView(queue: queue) { prompt = nil }
            case let .severalArchives(urls):
                SeveralArchivesView(urls: urls) { prompt = nil }
            case nil:
                EmptyView()
            }
        }
        // The sheet's own background, so that it is the paper like the window,
        // and its buttons the family's; the main actions say so themselves.
        .buttonStyle(SecondaryButtonStyle())
        .paperWindow()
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
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol.0)
                    .font(.system(size: 30))
                    .foregroundStyle(symbol.1)
                VStack(alignment: .leading, spacing: 4) {
                    Text(failure.title)
                        .font(.title3.weight(.semibold))
                    Text(failure.message)
                        .foregroundStyle(Theme.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !failure.details.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(failure.details.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.callout.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(8)
                }
                .frame(maxHeight: 150)
                .background(Theme.surface3, in: .rect(cornerRadius: 8))
            }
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
        }
        .padding(22)
        .frame(width: 460)
    }
}

struct ConfirmDeleteView: View {
    let names: [String]
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(L("从压缩包移除 %lld 个项目？", names.count), systemImage: "trash")
                .font(.title3.weight(.semibold))
            VStack(alignment: .leading, spacing: 2) {
                ForEach(names, id: \.self) { Text($0).lineLimit(1) }
            }
            .foregroundStyle(Theme.ink3)
            Text(L("压缩包会先被改写一份副本，核对无误后才替换原文件。"))
                .font(.callout)
                .foregroundStyle(Theme.ink3)
            HStack {
                Button(L("取消"), action: cancel)
                    .keyboardShortcut(.cancelAction)
                Gap()
                Button(L("移除"), action: confirm)
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(22)
        .frame(width: 380)
    }
}

struct RenameView: View {
    @State private var name: String
    let apply: (String) -> Void
    let cancel: () -> Void

    init(name: String, apply: @escaping (String) -> Void, cancel: @escaping () -> Void) {
        _name = State(initialValue: name)
        self.apply = apply
        self.cancel = cancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("重新命名"))
                .font(.title3.weight(.semibold))
            NameField(text: $name) { apply(name) }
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
        }
        .padding(22)
        .frame(width: 380)
    }
}

/// The name field of a rename: on focus it selects the name and leaves the
/// extension alone, the way the Finder does.
struct NameField: NSViewRepresentable {
    @Binding var text: String
    let submit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(field: self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.placeholderString = L("名称")
        field.bezelStyle = .roundedBezel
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
        VStack(alignment: .leading, spacing: 14) {
            Label(L("打开了 %lld 个压缩包", urls.count), systemImage: "doc.on.doc")
                .font(.title3.weight(.semibold))
            VStack(alignment: .leading, spacing: 3) {
                ForEach(urls.prefix(6), id: \.absoluteString) { Text($0.lastPathComponent).lineLimit(1) }
                if urls.count > 6 { Text(L("以及另外 %lld 个", urls.count - 6)).foregroundStyle(Theme.ink3) }
            }
            .foregroundStyle(Theme.ink3)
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
        }
        .padding(22)
        .frame(width: 420)
    }
}
