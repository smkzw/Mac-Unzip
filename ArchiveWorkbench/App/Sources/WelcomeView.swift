import AppKit
import ArchiveKit
import SwiftUI
import UniformTypeIdentifiers

/// Welcome screen using Liquid Glass, strict concentric inner dashed border
/// (`r_outer=16, inset=6 -> r_inner=10`), uniform `34pt / 8pt` same-row buttons (GEOM-01),
/// and structured recent archive cards with subtle icon trays.
struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @State private var recents: [URL] = RecentArchives.list()

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.height < 580
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    Spacer(minLength: compact ? 8 : 24)
                    masthead(compact: compact)
                    dropZone(compact: compact).padding(.top, compact ? 10 : 28)
                    if !recents.isEmpty {
                        recentsSection(compact: compact).padding(.top, compact ? 10 : 26)
                    }
                    Spacer(minLength: compact ? 8 : 24)
                }
                .padding(.horizontal, compact ? 28 : 40)
                .padding(.vertical, compact ? 6 : 10)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollIndicators(.automatic)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(.rect)
        .contextMenu {
            Button(L("打开压缩包…")) { model.chooseArchives() }
            Button(L("新建压缩包…")) { model.createArchive() }
            Button(L("批量解压…")) { model.chooseToExtract() }
        }
        .navigationTitle(L("Mac 解霸"))
        .onAppear { recents = RecentArchives.list() }
        .onChange(of: model.sessions.count) { _, _ in recents = RecentArchives.list() }
    }

    @ViewBuilder
    private func masthead(compact: Bool) -> some View {
        if compact {
            HStack(spacing: 14) {
                Image(nsImage: Icons.appIcon)
                    .resizable()
                    .frame(width: 64, height: 64)
                    .shadow(color: Theme.ink.opacity(0.10), radius: 10, y: 4)
                    .background(ToolbarFrameAnchor(id: "welcome.icon"))
                    .accessibilityIdentifier("welcome.icon")
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("Mac 解霸"))
                        .font(Theme.hero)
                        .foregroundStyle(Theme.ink)
                    Text(L("ZIP、7Z、RAR、TAR、GZ、BZ2、XZ、ZST、DMG、ISO 等数十种格式"))
                        .font(Theme.caption)
                        .foregroundStyle(Theme.ink3)
                        .lineLimit(1)
                }
            }
        } else {
            VStack(spacing: 10) {
                Image(nsImage: Icons.appIcon)
                    .resizable()
                    .frame(width: 64, height: 64)
                    .shadow(color: Theme.ink.opacity(0.10), radius: 10, y: 4)
                    .background(ToolbarFrameAnchor(id: "welcome.icon"))
                    .accessibilityIdentifier("welcome.icon")
                Text(L("Mac 解霸"))
                    .font(Theme.hero)
                    .foregroundStyle(Theme.ink)
                Text(L("ZIP、7Z、RAR、TAR、GZ、BZ2、XZ、ZST、DMG、ISO 等数十种格式"))
                    .font(Theme.caption)
                    .foregroundStyle(Theme.ink3)
            }
        }
    }

    private func dropZone(compact: Bool) -> some View {
        let targeted = model.dropOverlay.activePlan != nil && model.current == nil
        let innerShape = RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous)

        return VStack(spacing: compact ? 6 : 10) {
            if compact {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.doc")
                        .font(.system(size: 18, weight: .light))
                        .foregroundStyle(targeted ? Theme.textAccent : Theme.ink3)
                    Text(L("拖入压缩包以浏览或解压"))
                        .font(Theme.title)
                        .foregroundStyle(Theme.ink)
                }
            } else {
                Image(systemName: "arrow.down.doc")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(targeted ? Theme.textAccent : Theme.ink3)
                    .padding(.bottom, 2)
                Text(L("拖入压缩包以浏览或解压"))
                    .font(Theme.title)
                    .foregroundStyle(Theme.ink)
            }
            Text(L("拖入普通文件或文件夹可新建压缩包 · 多选压缩包按住 Option 直接批量解压"))
                .font(Theme.caption)
                .foregroundStyle(Theme.ink3)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button(L("打开压缩包…")) { model.chooseArchives() }
                    .buttonStyle(PrimaryButtonStyle())
                    .background(ToolbarFrameAnchor(id: "welcome.openButton"))
                Button(L("新建压缩包…")) { model.createArchive() }
                    .buttonStyle(SecondaryButtonStyle())
                    .background(ToolbarFrameAnchor(id: "welcome.createButton"))
            }
            .padding(.top, compact ? 2 : 8)
        }
        .padding(.horizontal, compact ? 22 : 28)
        .padding(.vertical, compact ? 12 : 32)
        .frame(maxWidth: 500)
        .glassCard(radius: Theme.radiusLG, tint: targeted ? Theme.accentSoft : nil)
        .overlay(
            innerShape
                .strokeBorder(
                    targeted ? Theme.accent : Theme.lineStrong.opacity(0.65),
                    style: StrokeStyle(lineWidth: targeted ? 1.75 : 1, dash: [6, 5])
                )
                .padding(6)
                .allowsHitTesting(false)
        )
        .frame(maxWidth: .infinity)
    }

    private func recentsSection(compact: Bool) -> some View {
        let recentItems = Array(recents.prefix(6).enumerated())
        return VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            HStack {
                Text(L("最近打开"))
                    .font(Theme.caption.weight(.semibold))
                    .foregroundStyle(Theme.ink3)
                Spacer()
                Button(L("清除")) {
                    RecentArchives.clear()
                    recents = []
                }
                .buttonStyle(.plain)
                .font(Theme.micro.weight(.medium))
                .foregroundStyle(Theme.ink3)
            }
            .padding(.horizontal, 4)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: compact ? 6 : 8) {
                ForEach(recentItems, id: \.element.absoluteString) { index, url in
                    RecentCardRow(url: url, compact: compact, open: { model.open(url) }, remove: { target in
                        RecentArchives.remove(target)
                        recents = RecentArchives.list()
                    })
                    .background(ToolbarFrameAnchor(id: "welcome.recent.\(index)"))
                    .accessibilityIdentifier("welcome.recent.\(index)")
                }
            }
        }
        .frame(maxWidth: 620)
    }
}

private struct RecentCardRow: View {
    let url: URL
    var compact = false
    let open: () -> Void
    let remove: (URL) -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous)
        let traySize: CGFloat = compact ? 28 : 34
        let trayRadius: CGFloat = compact ? 7 : Theme.formControlRadius
        let iconSize: CGFloat = compact ? 18 : 22
        let trayShape = RoundedRectangle(cornerRadius: trayRadius, style: .continuous)
        HStack(spacing: 10) {
            ZStack {
                trayShape
                    .fill(Theme.dataSubtle)
                    .overlay(trayShape.strokeBorder(Theme.line, lineWidth: 0.5))
                Image(nsImage: Icons.icon(url.pathExtension.lowercased(), size: iconSize))
                    .resizable()
                    .frame(width: iconSize, height: iconSize)
            }
            .frame(width: traySize, height: traySize)
            VStack(alignment: .leading, spacing: compact ? 1 : 1.5) {
                Text(url.lastPathComponent)
                    .font(Theme.body.weight(.medium))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(Format.abbreviatedPath(url.deletingLastPathComponent()))
                    .font(Theme.micro)
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 4)
            if hovering {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.ink3)
                        .frame(width: 22, height: 22)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(L("在 Finder 中显示"))
            }
        }
        .padding(.horizontal, compact ? 10 : 12)
        .padding(.vertical, compact ? 5.5 : 9)
        .background(hovering ? Theme.dataSubtle : Theme.dataSurface, in: shape)
        .overlay(shape.strokeBorder(hovering ? Theme.lineStrong : Theme.line, lineWidth: 1))
        .contentShape(shape)
        .onTapGesture(perform: open)
        .onHover { hovering = $0 }
        .help(url.path)
        .contextMenu {
            Button(L("打开")) { open() }
            Button(L("在 Finder 中显示")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button(L("拷贝路径")) { ArchiveContextMenuBuilder.copyToPasteboard(url.path) }
            Divider()
            Button(L("从“最近打开”移除")) { remove(url) }
        }
    }
}

// MARK: - Sheets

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
            case let .rename(name, isDirectory, apply):
                dialog {
                    RenameView(originalName: name, isDirectory: isDirectory) { renamed in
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
            case let .protection(target):
                dialog {
                    ArchivePasswordSheet(target: target) { prompt = nil }
                }
            case nil:
                EmptyView()
            }
        }
        .buttonStyle(SecondaryButtonStyle())
    }

    private func dialog<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content().dialogSheet()
    }
}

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
                    .background(Theme.dataSubtle, in: .rect(cornerRadius: Theme.radiusMD, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous).strokeBorder(Theme.line))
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

enum RenameValidator {
    struct Resolution: Equatable {
        let resolvedName: String
        let preservedExtension: Bool
    }

    enum Outcome: Equatable {
        case valid(Resolution)
        case invalid(String)
    }

    static func originalExtension(of name: String, isDirectory: Bool) -> String? {
        guard !isDirectory else { return nil }
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex, dot != name.index(before: name.endIndex) else {
            return nil
        }
        let stem = Naming.stem(of: name)
        guard !stem.isEmpty, name.hasPrefix(stem + ".") else { return nil }
        return String(name.dropFirst(stem.count + 1))
    }

    static func stemUTF16Length(of name: String, isDirectory: Bool) -> Int {
        guard let ext = originalExtension(of: name, isDirectory: isDirectory) else {
            return name.utf16.count
        }
        return name.utf16.count - ext.utf16.count - 1
    }

    static func validate(_ input: String, originalName: String, isDirectory: Bool) -> Outcome {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .invalid(L("名称不能为空。")) }
        if trimmed == "." || trimmed == ".." { return .invalid(L("名称不能为“.”或“..”。")) }
        if input.contains("/") || input.contains(":") { return .invalid(L("名称不能包含“/”或“:”。")) }
        if input.rangeOfCharacter(from: .controlCharacters) != nil { return .invalid(L("名称里有不能用的字符。")) }
        let candidate: String
        let preserved: Bool
        if !trimmed.contains("."), let ext = originalExtension(of: originalName, isDirectory: isDirectory) {
            candidate = "\(trimmed).\(ext)"
            preserved = true
        } else {
            candidate = trimmed
            preserved = false
        }
        guard let valid = EditOperation.renameComponent(candidate) else {
            return .invalid(L("名称过长或包含不支持的字符。"))
        }
        return .valid(Resolution(resolvedName: valid, preservedExtension: preserved))
    }
}

struct RenameView: View {
    let originalName: String
    let isDirectory: Bool
    @State private var name: String
    @State private var typing = false
    let apply: (String) -> Void
    let cancel: () -> Void

    init(originalName: String, isDirectory: Bool, apply: @escaping (String) -> Void, cancel: @escaping () -> Void) {
        self.originalName = originalName
        self.isDirectory = isDirectory
        _name = State(initialValue: originalName)
        self.apply = apply
        self.cancel = cancel
    }

    private var outcome: RenameValidator.Outcome {
        RenameValidator.validate(name, originalName: originalName, isDirectory: isDirectory)
    }

    private var isInvalid: Bool {
        if case .invalid = outcome { return true }
        return false
    }

    private func submit() {
        switch outcome {
        case .invalid:
            NSSound.beep()
        case let .valid(resolution):
            if resolution.resolvedName == originalName {
                cancel()
            } else {
                apply(resolution.resolvedName)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text(L("重新命名"))
                    .font(Theme.title)
                FieldChrome(focused: typing) {
                    NameField(text: $name, typing: $typing, isDirectory: isDirectory, submit: submit)
                }
                switch outcome {
                case let .invalid(message):
                    Text(message)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.risk)
                        .fixedSize(horizontal: false, vertical: true)
                case let .valid(resolution) where resolution.preservedExtension:
                    Text(L("将保留扩展名：%@", resolution.resolvedName))
                        .font(Theme.caption)
                        .foregroundStyle(Theme.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                case .valid:
                    EmptyView()
                }
            }
            .padding(18)
            HStack {
                Button(L("取消"), action: cancel)
                    .keyboardShortcut(.cancelAction)
                Gap()
                Button(L("好"), action: submit)
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(isInvalid)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .dialogFoot()
        }
        .frame(width: 380)
    }
}

struct NameField: NSViewRepresentable {
    @Binding var text: String
    @Binding var typing: Bool
    let isDirectory: Bool
    let submit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(field: self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.placeholderAttributedString = NSAttributedString(
            string: L("名称"),
            attributes: [.foregroundColor: Theme.ns("ink3")]
        )
        field.font = .systemFont(ofSize: 13)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.delegate = context.coordinator
        field.lineBreakMode = .byTruncatingMiddle
        let stemLength = RenameValidator.stemUTF16Length(of: text, isDirectory: isDirectory)
        DispatchQueue.main.async {
            guard let window = field.window else { return }
            window.makeFirstResponder(field)
            (field.currentEditor() as? NSTextView)?.selectedRange = NSRange(location: 0, length: stemLength)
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
