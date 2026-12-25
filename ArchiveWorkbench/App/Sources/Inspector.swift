import AppKit
import ArchiveKit
import ImageIO
import QuickLook
import QuickLookThumbnailing
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers

/// Seamless right-hand Inspector pane: `38pt` header with centered `26pt` capsule
/// segmented control + trailing `24×24pt` close button, preview with subtle rounded corners
/// & 2-column monospace metadata grid, and action bar including `解压此文件到…`.
struct InspectorPane: View {
    @Bindable var session: DocumentSession
    @State private var closeHover = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Segmented(
                    selection: $session.inspectorTab,
                    choices: [DocumentSession.InspectorTab.preview, .info],
                    name: Self.name,
                    height: 26,
                    anchorID: { $0 == .preview ? "inspector.tab.preview" : "inspector.tab.info" }
                ) { pane in
                    Text(Self.name(pane))
                }
                HStack {
                    Spacer(minLength: 0)
                    Button {
                        session.closeInspector()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(closeHover ? Theme.ink : Theme.ink3)
                            .frame(width: 24, height: 24)
                            .background(closeHover ? Theme.rowHover : .clear, in: .circle)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .contentShape(.circle)
                    .onHover { closeHover = $0 }
                    .help(L("关闭检查器"))
                    .accessibilityLabel(L("关闭检查器"))
                    .accessibilityIdentifier("inspector.close")
                    .background(ToolbarFrameAnchor(id: "inspector.close"))
                }
                .padding(.trailing, 10)
            }
            .frame(height: 38)
            .background(Theme.dataSurface)
            Rule()
            switch session.inspectorTab {
            case .preview:
                PreviewPane(session: session)
            case .info:
                InfoPane(session: session)
            }
        }
        .background(Theme.dataSurface)
        .onExitCommand { session.closeInspector() }
    }

    private static func name(_ pane: DocumentSession.InspectorTab) -> String {
        pane == .preview ? L("预览") : L("信息")
    }
}

/// The selected file as Quick Look shows it.
struct PreviewPane: View {
    enum Target: Equatable {
        case none
        case unsafe(Int, EntryTree.Node)
        case directory(Int, EntryTree.Node)
        case symlink(Int, EntryTree.Node)
        case file(Int, EntryTree.Node)
    }

    @State private var attempt = 0
    private struct PreviewTaskKey: Equatable {
        let attempt: Int
        let id: Int?
        let archiveVersion: Int
    }

    static func resolveTarget(id: Int?, node: EntryTree.Node?) -> Target {
        guard let id, let node else { return .none }
        if node.isUnsafe { return .unsafe(id, node) }
        if node.isDirectory { return .directory(id, node) }
        if node.isSymlink { return .symlink(id, node) }
        return .file(id, node)
    }

    let session: DocumentSession
    @State private var file: URL?
    @State private var pixels: CGSize?
    private var aspect: Double? { pixels.flatMap { $0.height > 0 ? $0.width / $0.height : nil } }

    private var id: Int? { session.selection.count == 1 ? session.selection.first : nil }
    private var node: EntryTree.Node? { id.flatMap { session.tree?.node($0) } }

    var body: some View {
        Group {
            switch Self.resolveTarget(id: id, node: node) {
            case let .file(id, node):
                filePreview(id: id, node: node)
            case let .directory(id, node):
                directoryCard(id: id, node: node)
            case let .symlink(id, node):
                symlinkCard(id: id, node: node)
            case let .unsafe(_, node):
                unsafeCard(node: node)
            case .none:
                StateView(symbol: "eye", title: L("选择一个项目来预览"), subtitle: L("按空格键也可以用 Quick Look 预览"))
            }
        }
        .task(id: PreviewTaskKey(attempt: attempt, id: id, archiveVersion: session.archiveVersion)) {
            guard let id, session.canPreview(id) else {
                file = nil
                pixels = nil
                return
            }
            file = nil
            pixels = nil
            await session.previewFile(for: id) { ready in
                guard id == self.id else { return }
                pixels = Self.pixels(of: ready)
                file = ready
            }
        }
    }

    private func filePreview(id: Int, node: EntryTree.Node) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 10) {
                    if let file {
                        preview(file)
                        VStack(spacing: 3) {
                            Text(node.name)
                                .font(Theme.section)
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                            if let pixels {
                                Text(L("%lld × %lld 像素", Int(pixels.width), Int(pixels.height)))
                                    .font(Theme.caption)
                                    .foregroundStyle(Theme.ink3)
                                    .monospacedDigit()
                            }
                        }
                        .padding(.horizontal, 12)
                    } else {
                        switch session.previewState {
                        case .cancelled, .failed:
                            StateView(symbol: "eye.slash", title: session.previewState == .failed ? L("无法预览") : L("已取消"),
                                      actionTitle: L("重试"), action: { attempt += 1 })
                        case .waitingForUnlock:
                            StateView(symbol: "lock", title: L("需要密码"))
                        default:
                            StateView(symbol: "eye", title: L("正在准备预览…"))
                                .frame(minHeight: 220)
                        }
                    }
                }
                .padding(.bottom, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.dataSurface)

            Rule()
            metadataGrid(node: node, entry: session.entry(id))
            Rule()

            HStack(spacing: 8) {
                Button(L("快速查看")) {
                    if let file { QuickLookPanel.shared.show([file]) }
                }
                .disabled(file == nil)
                Button(L("打开")) {
                    session.openItems([id])
                }
                .disabled(session.resolveOpenAction(for: [id]) == .none)
                Spacer(minLength: 4)
                Button(L("解压此文件到…")) {
                    session.extractSingleElsewhere(id)
                }
                .disabled(!session.canOperate)
            }
            .buttonStyle(SecondaryButtonStyle())
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Theme.dataSurface)
        }
        .contentShape(.rect)
        .contextMenu {
            itemContextMenu(id: id, node: node)
        }
    }

    private func directoryCard(id: Int, node: EntryTree.Node) -> some View {
        let count = session.tree?.fileCount(of: id) ?? 0
        return VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 10) {
                    Image(nsImage: Icons.icon("folder", size: 64))
                        .resizable()
                        .frame(width: 64, height: 64)
                    Text(node.name)
                        .font(Theme.section)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Text(L("%lld 个文件 · %@", count, Format.size(node.size)))
                        .font(Theme.caption)
                        .foregroundStyle(Theme.ink2)
                        .monospacedDigit()
                    Text(L("双击或按回车打开文件夹"))
                        .font(Theme.micro)
                        .foregroundStyle(Theme.ink3)
                        .padding(.top, 2)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 28)
                .frame(maxWidth: .infinity, minHeight: 220)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.dataSurface)

            Rule()
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], alignment: .leading, spacing: 8) {
                MetaCell(label: L("项目数"), value: L("%lld", count))
                MetaCell(label: L("总大小"), value: Format.size(node.size))
                MetaCell(label: L("种类"), value: L("文件夹"))
                MetaCell(label: L("修改日期"), value: Format.date(node.modified))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.dataSubtle)
            Rule()

            HStack(spacing: 8) {
                Button(L("打开")) { session.enter(id) }
                Spacer(minLength: 4)
                Button {
                    session.extractSingleElsewhere(id)
                } label: {
                    Text(L("解压到…"))
                        .background(EnabledStateAnchor(id: "preview.directoryExtract"))
                }
                .disabled(!session.canOperate || !session.canExtractNode(id))
            }
            .buttonStyle(SecondaryButtonStyle())
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Theme.dataSurface)
        }
        .contentShape(.rect)
        .contextMenu {
            itemContextMenu(id: id, node: node)
        }
        .accessibilityIdentifier("preview.directoryCard")
    }

    private func symlinkCard(id: Int, node: EntryTree.Node) -> some View {
        let entry = session.entry(id)
        let target = entry?.linkTarget?.isEmpty == false ? entry?.linkTarget : nil
        let isExternal = node.isExternalSymlink || (target.map { !(entry?.hasInternalLinkTarget($0) ?? false) } ?? false)

        return VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 10) {
                    Image(systemName: "link")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(Theme.ink2)
                        .frame(width: 56, height: 56)
                        .background(Theme.dataSubtle, in: .circle)
                    Text(node.name)
                        .font(Theme.section)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    if let target {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("链接目标"))
                                .font(Theme.micro)
                                .foregroundStyle(Theme.ink3)
                            Text(target)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(Theme.ink2)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(Theme.dataSubtle, in: .rect(cornerRadius: Theme.radiusSM, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous).strokeBorder(Theme.line, lineWidth: 0.75))
                        }
                        .padding(.top, 2)
                        if isExternal {
                            Badge(L("外部链接，解压时将跳过"), tone: .high)
                        }
                    } else {
                        if isExternal {
                            Badge(L("外部链接，解压时将跳过"), tone: .high)
                        } else {
                            Text(L("这是一个符号链接，不支持直接预览。"))
                                .font(Theme.caption)
                                .foregroundStyle(Theme.ink3)
                                .multilineTextAlignment(.center)
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 28)
                .frame(maxWidth: .infinity, minHeight: 220)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.dataSurface)

            Rule()
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], alignment: .leading, spacing: 8) {
                MetaCell(label: L("种类"), value: L("链接"))
                MetaCell(label: L("修改日期"), value: Format.date(node.modified))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.dataSubtle)
        }
        .contentShape(.rect)
        .contextMenu {
            itemContextMenu(id: id, node: node)
        }
        .accessibilityIdentifier("preview.symlinkCard")
    }

    private func unsafeCard(node: EntryTree.Node) -> some View {
        ScrollView {
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(Theme.warn)
                    .frame(width: 56, height: 56)
                    .background(Theme.warnSoft, in: .circle)
                Text(node.name)
                    .font(Theme.section)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(3)
                    .multilineTextAlignment(.center)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Badge(L("路径不安全"), tone: .risk)
                Text(L("此项目的路径包含上级目录或绝对路径，出于安全考虑不会预览或解压。"))
                    .font(Theme.caption)
                    .foregroundStyle(Theme.ink3)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity, minHeight: 220)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.dataSurface)
        .contentShape(.rect)
        .contextMenu {
            Button(L("拷贝包内路径")) { ArchiveContextMenuBuilder.copyToPasteboard(node.path) }
            Button(L("拷贝项目名称")) { ArchiveContextMenuBuilder.copyToPasteboard(node.name) }
        }
        .accessibilityIdentifier("preview.unsafeCard")
    }

    @ViewBuilder
    private func itemContextMenu(id: Int, node: EntryTree.Node) -> some View {
        let entry = session.entry(id)
        let isRegularFile = !node.isDirectory && !node.isSymlink && !node.isUnsafe
        let isNestedArchive = isRegularFile && ArchiveFileTypes.isArchive(path: node.path)
        let canExtract = session.canOperate && session.canExtractNode(id)
        if isRegularFile {
            Button(L("快速查看")) { session.quickLook([id]) }
            Button(isNestedArchive ? L("打开") : L("打开（临时副本）")) { session.openItems([id]) }
        }
        if canExtract {
            if isRegularFile { Divider() }
            Button(L("解压此项到…")) { session.extractSingleElsewhere(id) }
        }
        if isRegularFile || canExtract { Divider() }
        if let entry, entry.isSymlink, let target = entry.linkTarget, !target.isEmpty {
            Button(L("拷贝链接目标")) { ArchiveContextMenuBuilder.copyToPasteboard(target) }
        }
        Button(L("拷贝包内路径")) { ArchiveContextMenuBuilder.copyToPasteboard(node.path) }
        Button(L("拷贝项目名称")) { ArchiveContextMenuBuilder.copyToPasteboard(node.name) }
    }

    private func metadataGrid(node: EntryTree.Node, entry: Entry?) -> some View {
        let showPacked = entry.map { $0.packedSize > 0 && (!$0.isEncrypted || $0.packedSize != $0.size) } ?? false
        let hasFlags = entry.map { $0.isEncrypted || $0.encodingRepaired || $0.isUnsafe } ?? false
        let kind = Format.kind(isDirectory: false, isSymlink: false, ext: node.name.pathExtensionLowercased)

        return VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], alignment: .leading, spacing: 8) {
                MetaCell(label: L("原大小"), value: Format.size(node.size))
                MetaCell(label: L("压缩后"), value: showPacked && entry != nil ? Format.size(entry!.packedSize) : "—")
                MetaCell(label: L("种类"), value: kind)
                MetaCell(label: L("修改日期"), value: Format.date(node.modified))
            }
            if hasFlags, let entry {
                HStack(spacing: 6) {
                    if entry.isEncrypted { Badge(L("已加密"), tone: .warn) }
                    if entry.encodingRepaired { Badge(L("文件名编码已修正"), tone: .info) }
                    if entry.isUnsafe { Badge(L("路径不安全"), tone: .risk) }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.dataSubtle)
    }

    private struct EnabledStateAnchor: View {
        @Environment(\.isEnabled) private var isEnabled
        let id: String

        var body: some View {
            ToolbarFrameAnchor(id: id, value: isEnabled ? "enabled" : "disabled")
        }
    }

    private struct MetaCell: View {
        let label: String
        let value: String

        var body: some View {
            VStack(alignment: .leading, spacing: 1.5) {
                Text(label)
                    .font(Theme.micro)
                    .foregroundStyle(Theme.ink3)
                Text(value)
                    .font(Theme.caption.weight(.medium))
                    .foregroundStyle(Theme.ink2)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private func preview(_ file: URL) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous)
        Group {
            if let aspect {
                QuickLookPreview(url: file)
                    .aspectRatio(aspect, contentMode: .fit)
                    .id(file)
            } else {
                QuickLookPreview(url: file)
                    .frame(minHeight: 220)
                    .id(file)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.line, lineWidth: 0.75))
        .padding(.horizontal, 12)
        .padding(.top, 12)
    }

    private static func pixels(of url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Double,
              let height = properties[kCGImagePropertyPixelHeight] as? Double, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }
}

/// View-facing presentation of `ArchiveSafetySummary` for Inspector and bottom status pill.
struct SafetySummaryPresentation: Equatable, Sendable {
    let summary: ArchiveSafetySummary
    let skipSystemJunk: Bool

    var hasBottomBadge: Bool {
        summary.unsafePathCount > 0 || summary.externalSymlinkCount > 0
    }

    var statusTitle: String {
        if hasBottomBadge { return L("含风险路径") }
        if summary.nestedArchiveCount > 0 || summary.symlinkCount > 0 { return L("需留意") }
        return L("常规")
    }

    var statusTone: Badge.Tone {
        if hasBottomBadge { return .risk }
        if summary.nestedArchiveCount > 0 || summary.symlinkCount > 0 { return .warn }
        return .ok
    }

    var headerSymbol: String {
        if hasBottomBadge { return "exclamationmark.shield.fill" }
        if summary.nestedArchiveCount > 0 || summary.symlinkCount > 0 { return "shield.lefthalf.filled" }
        return "shield.checkmark.fill"
    }

    var headerColor: Color {
        if hasBottomBadge { return Theme.risk }
        if summary.nestedArchiveCount > 0 || summary.symlinkCount > 0 { return Theme.warn }
        return Theme.ok
    }

    var pillTone: Badge.Tone {
        if summary.unsafePathCount > 0 { return .risk }
        if summary.externalSymlinkCount > 0 { return .high }
        return .plain
    }
    var pillSymbol: String { "exclamationmark.triangle.fill" }
    var pillText: String { L("风险 %lld", summary.unsafePathCount + summary.externalSymlinkCount) }

    var quietSummary: String {
        [summary.nestedArchiveCount > 0 ? L("嵌套 %lld", summary.nestedArchiveCount) : nil,
         summary.systemJunkCount > 0 ? L("系统文件 %lld", summary.systemJunkCount) : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var junkStatusText: String {
        if summary.systemJunkCount > 0 {
            return skipSystemJunk ? L("解压时自动跳过") : L("将原样保留")
        }
        return skipSystemJunk ? L("干净解压已开启") : L("干净解压已关闭")
    }
}

/// Archive & selected item metadata pane (deduplicated so selected item fits in a 720pt window).
struct InfoPane: View {
    @Environment(AppModel.self) private var app
    let session: DocumentSession

    var body: some View {
        let _ = app.preferencesVersion
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let info = session.info { archive(info) }
                Rule()
                selection.padding(16)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .id(session.selection)
    }

    @ViewBuilder
    private var selection: some View {
        let ids = session.selection
        if ids.isEmpty {
            Text(L("没有选择项目"))
                .foregroundStyle(Theme.ink3)
        } else if ids.count == 1, let node = session.tree?.node(ids.first!) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    let itemIconKey = node.isUnsafe ? "unsafe" : (node.isDirectory ? "folder" : (node.isSymlink ? "alias" : node.name.pathExtensionLowercased))
                    Image(nsImage: Icons.icon(itemIconKey, size: 36))
                        .resizable()
                        .frame(width: 36, height: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(node.name)
                            .font(Theme.section)
                            .lineLimit(2)
                            .textSelection(.enabled)
                        Text(L("所选项目"))
                            .font(Theme.caption)
                            .foregroundStyle(Theme.ink3)
                    }
                }
                Detail(L("位置"), value: node.path, wide: true)
                if !node.isDirectory {
                    Detail(L("大小"), value: node.isSymlink ? L("链接") : Format.size(node.size))
                    if let entry = session.entry(ids.first!), entry.packedSize > 0, !entry.isEncrypted || entry.packedSize != entry.size {
                        Detail(L("压缩后"), value: Format.size(entry.packedSize))
                    }
                    Detail(L("种类"), value: kind(of: node))
                } else {
                    Detail(L("内容"), value: L("%lld 个文件 · %@", session.tree?.fileCount(of: ids.first!) ?? 0, Format.size(node.size)))
                }
                Detail(L("修改日期"), value: Format.date(node.modified), last: true)
                if let entry = session.entry(ids.first!) {
                    HStack(spacing: 6) {
                        if entry.isEncrypted { Badge(L("已加密"), tone: .warn) }
                        if entry.encodingRepaired { Badge(L("文件名编码已修正"), tone: .info) }
                        if entry.isUnsafe { Badge(L("路径不安全"), tone: .risk) }
                        if node.isExternalSymlink { Badge(L("外部符号链接"), tone: .high) }
                    }
                }
            }
            .contentShape(.rect)
            .contextMenu {
                let itemID = ids.first!
                let entry = session.entry(itemID)
                let isRegularFile = !node.isDirectory && !node.isSymlink && !node.isUnsafe
                let isNestedArchive = isRegularFile && ArchiveFileTypes.isArchive(path: node.path)
                let canExtract = session.canOperate && session.canExtractNode(itemID)
                if isRegularFile {
                    Button(L("快速查看")) { session.quickLook([itemID]) }
                    Button(isNestedArchive ? L("打开") : L("打开（临时副本）")) { session.openItems([itemID]) }
                }
                if canExtract {
                    if isRegularFile { Divider() }
                    Button(L("解压此项到…")) { session.extractSingleElsewhere(itemID) }
                }
                if isRegularFile || canExtract { Divider() }
                if let entry, entry.isSymlink, let target = entry.linkTarget, !target.isEmpty {
                    Button(L("拷贝链接目标")) { ArchiveContextMenuBuilder.copyToPasteboard(target) }
                }
                Button(L("拷贝包内路径")) { ArchiveContextMenuBuilder.copyToPasteboard(node.path) }
                Button(L("拷贝项目名称")) { ArchiveContextMenuBuilder.copyToPasteboard(node.name) }
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                Detail(L("所选项目"), value: L("%lld 个", ids.count))
                Detail(L("大小"), value: Format.size(session.selectedSize), last: true)
            }
            .contentShape(.rect)
            .contextMenu {
                let idList = Array(ids).sorted()
                let canExtract = session.canOperate && session.hasExtractableItems(in: ids)
                if canExtract {
                    Button(L("解压选中项到…")) { session.extractSelectionElsewhere(ids) }
                    Divider()
                }
                Button(L("拷贝包内路径")) {
                    ArchiveContextMenuBuilder.copyToPasteboard(idList.compactMap { session.tree?.node($0)?.path }.joined(separator: "\n"))
                }
                Button(L("拷贝项目名称")) {
                    ArchiveContextMenuBuilder.copyToPasteboard(idList.compactMap { session.tree?.node($0)?.name }.joined(separator: "\n"))
                }
            }
        }
    }

    private func kind(of node: EntryTree.Node) -> String {
        Format.kind(isDirectory: node.isDirectory, isSymlink: node.isSymlink, ext: node.name.pathExtensionLowercased)
    }

    private func archive(_ info: ArchiveInfo) -> some View {
        let presentation = session.safetySummary.map {
            SafetySummaryPresentation(summary: $0, skipSystemJunk: AppPreferences.skipSystemJunk)
        }
        return VStack(alignment: .leading, spacing: 0) {
            if let presentation, presentation.hasBottomBadge {
                let rowShape = RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous)
                let colors = presentation.pillTone.colors
                HStack(spacing: 8) {
                    Image(systemName: presentation.headerSymbol)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(colors.ink)
                    Text(L("解压时将跳过 %lld 个不安全路径和 %lld 个外部链接。",
                           presentation.summary.unsafePathCount, presentation.summary.externalSymlinkCount))
                        .font(Theme.caption)
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(colors.ground, in: rowShape)
                .overlay(rowShape.strokeBorder(colors.border, lineWidth: 0.75))
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .accessibilityIdentifier("inspector.riskNotice")
            }

            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "doc.zipper")
                    .font(.system(size: 26))
                    .foregroundStyle(Theme.textAccent)
                VStack(alignment: .leading, spacing: 6) {
                    Text(info.fileName)
                        .font(Theme.section)
                        .lineLimit(2)
                        .textSelection(.enabled)
                    HStack(spacing: 6) {
                        Badge(info.formatName, tone: .accent)
                        if info.needsPassword { Badge(L("已加密"), tone: .warn) }
                        if info.isSolid { Badge(L("固实")) }
                        if info.volumeCount > 1 { Badge(L("%lld 个分卷", info.volumeCount)) }
                        if session.isNested { Badge(L("嵌套")) }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 12)
            .contentShape(.rect)
            .contextMenu {
                archiveContextMenu(info)
            }

            HStack(spacing: 0) {
                Stat(value: L("%lld", info.entries.count), label: L("项目"))
                Rule(vertical: true)
                Stat(value: Format.size(info.totalSize), label: L("解压后大小"))
                Rule(vertical: true)
                Stat(value: Format.size(info.compressedSize), label: L("压缩后大小"))
            }
            .background(Theme.dataSubtle)
            .overlay(alignment: .top) { Rule() }
            .overlay(alignment: .bottom) { Rule() }

            VStack(alignment: .leading, spacing: 0) {
                if let ratio = Format.ratio(info.compressedSize, info.totalSize) {
                    Detail(L("压缩比"), value: ratio)
                }
                if let warning = info.warning {
                    Label(Failure.worded(warning), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.warn)
                        .padding(.vertical, 6)
                        .overlay(alignment: .bottom) { Rule() }
                }
                let hasQuiet = presentation.map { !$0.quietSummary.isEmpty } ?? false
                Detail(L("位置"), value: info.url.path, wide: true, last: !hasQuiet)
                if let presentation, !presentation.quietSummary.isEmpty {
                    let noteText = presentation.summary.systemJunkCount > 0
                        ? "\(presentation.quietSummary) · \(presentation.junkStatusText)"
                        : presentation.quietSummary
                    HStack(spacing: 6) {
                        Image(systemName: "shield.checkmark")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.ink3)
                        Text(noteText)
                            .font(Theme.micro)
                            .foregroundStyle(Theme.ink3)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 8)
                    .accessibilityIdentifier("inspector.quietSummary")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(.rect)
            .contextMenu {
                archiveContextMenu(info)
            }
        }
    }

    @ViewBuilder
    private func archiveContextMenu(_ info: ArchiveInfo) -> some View {
        Button(L("在 Finder 中显示压缩包")) { app.reveal(info.url) }
        Button(L("拷贝压缩包路径")) { ArchiveContextMenuBuilder.copyToPasteboard(info.url.path) }
        Button(L("拷贝文件名")) { ArchiveContextMenuBuilder.copyToPasteboard(info.fileName) }
    }
}

private struct Stat: View {
    let value: String
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(.system(size: 16, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(Theme.micro)
                .foregroundStyle(Theme.ink3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }
}

private struct Detail: View {
    let label: String
    let value: String
    var wide = false
    var last = false

    init(_ label: String, value: String, wide: Bool = false, last: Bool = false) {
        self.label = label
        self.value = value
        self.wide = wide
        self.last = last
    }

    var body: some View {
        Group {
            if wide {
                VStack(alignment: .leading, spacing: 2) {
                    name
                    figure
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    name
                    figure
                }
            }
        }
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) {
            if !last { Rule() }
        }
    }

    private var name: some View {
        Text(label)
            .font(Theme.caption)
            .foregroundStyle(Theme.ink3)
            .frame(width: wide ? nil : 76, alignment: .leading)
    }

    private var figure: some View {
        Text(value)
            .font(Theme.caption)
            .textSelection(.enabled)
            .monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Quick Look's own view of a file, inside the window.
struct QuickLookPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.autostarts = true
        view.shouldCloseWithWindow = true
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? URL) != url { view.previewItem = url as NSURL }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: QLPreviewView, context: Context) -> CGSize {
        CGSize(width: proposal.width ?? 320, height: proposal.height ?? 240)
    }
}

// MARK: - Finder-Grade Icon Grid View with Native AppKit Drag-Out & .pile Preview

struct GalleryView: View {
    @Bindable var session: DocumentSession
    @State private var focusRequestID: Int?

    static func columnsPerRow(for width: CGFloat) -> Int {
        max(1, Int(floor((max(128, width - 32) + 12) / (128 + 12))))
    }

    var body: some View {
        GeometryReader { geometry in
            let columns = Self.columnsPerRow(for: geometry.size.width)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 128, maximum: 164), spacing: 12)], alignment: .leading, spacing: 12) {
                        ForEach(session.rows) { row in
                            GalleryCell(
                                session: session,
                                row: row,
                                columnsPerRow: columns,
                                focusRequestID: focusRequestID,
                                onNavigateFocus: { nextID in focusRequestID = nextID }
                            )
                            .id(row.id)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .topLeading)
                    .background {
                        GalleryBackgroundOverlay(
                            session: session,
                            columnsPerRow: columns,
                            onNavigateFocus: { nextID in focusRequestID = nextID }
                        )
                    }
                }
                .background(Theme.dataSurface)
                .onAppear {
                    if let id = session.lastVisibleID ?? session.selection.first {
                        proxy.scrollTo(id)
                    }
                }
                .onChange(of: focusRequestID) { _, nextID in
                    if let nextID {
                        withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(nextID) }
                    }
                }
            }
        }
    }
}

/// Full-viewport AppKit background behind icon cells so clicks in lower blank
/// space, padding, and inter-item gaps explicitly clear selection without
/// stealing hits from icon cells, drags, or scrollbars.
struct GalleryBackgroundOverlay: NSViewRepresentable {
    let session: DocumentSession
    let columnsPerRow: Int
    let onNavigateFocus: (Int) -> Void

    func makeNSView(context: Context) -> GalleryBackgroundView {
        GalleryBackgroundView()
    }

    func updateNSView(_ view: GalleryBackgroundView, context: Context) {
        view.session = session
        view.columnsPerRow = columnsPerRow
        view.onNavigateFocus = onNavigateFocus
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: GalleryBackgroundView, context: Context) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }
}

final class GalleryBackgroundView: NSView {
    weak var session: DocumentSession?
    var columnsPerRow: Int = 1
    var onNavigateFocus: ((Int) -> Void)?
    private var mouseDownLocation: NSPoint?
    private var mouseDownModifiers: NSEvent.ModifierFlags = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityIdentifier("gallery.background")
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        mouseDownLocation = event.locationInWindow
        mouseDownModifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down = mouseDownLocation else { return }
        if hypot(event.locationInWindow.x - down.x, event.locationInWindow.y - down.y) >= 4 {
            mouseDownLocation = nil
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            mouseDownLocation = nil
            mouseDownModifiers = []
        }
        guard let session, let down = mouseDownLocation, mouseDownModifiers.isEmpty else { return }
        let dist = hypot(event.locationInWindow.x - down.x, event.locationInWindow.y - down.y)
        if dist < 4 {
            session.clearSelection()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let session else { return nil }
        window?.makeFirstResponder(self)
        session.clearSelection()
        return ArchiveContextMenuBuilder.blankMenu(for: session, model: AppModel.shared)
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if !handleKey(keyCode: event.keyCode, modifiers: modifiers) {
            super.keyDown(with: event)
        }
    }

    @discardableResult
    func handleKey(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard let session else { return false }
        return GalleryDragSourceView.handleKey(
            keyCode: keyCode,
            modifiers: modifiers,
            in: session,
            fallbackRow: nil,
            columnsPerRow: columnsPerRow,
            hasAttachedSheet: window?.attachedSheet != nil,
            onNavigateFocus: onNavigateFocus
        )
    }
}

enum GalleryThumbnailState {
    case loading
    case loaded(NSImage)
    case failed(retryable: Bool)
    case locked

    static func from(error: Error) -> GalleryThumbnailState? {
        if error is CancellationError { return nil }
        switch error as? ThumbnailFailure {
        case .locked: return .locked
        case .unsupported: return .failed(retryable: false)
        case .cancelled: return nil
        case .failed, nil: return .failed(retryable: true)
        }
    }

    var image: NSImage? {
        if case let .loaded(image) = self { return image }
        return nil
    }

    var isRetryableFailure: Bool {
        if case .failed(retryable: true) = self { return true }
        return false
    }
}

struct GalleryCell: View {
    @Environment(\.colorScheme) private var scheme
    let session: DocumentSession
    let row: Row
    let columnsPerRow: Int
    let focusRequestID: Int?
    let onNavigateFocus: (Int) -> Void
    @State private var state: GalleryThumbnailState = .loading
    @State private var retryNonce = 0
    @State private var hovering = false

    private var selected: Bool { session.selection.contains(row.id) }
    private var isMediaFile: Bool {
        !row.isDirectory && !row.isSymlink && !row.isUnsafe && Media.isMedia(row.path)
    }
    private var retryAction: (() -> Void)? {
        isMediaFile && state.isRetryableFailure ? { retryNonce += 1 } : nil
    }

    var body: some View {
        let cellShape = RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous)
        let thumbShape = RoundedRectangle(cornerRadius: 8, style: .continuous)

        VStack(spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                Color.clear
                    .frame(width: 108, height: 84)
                    .overlay {
                        if row.isDirectory {
                            Image(nsImage: Icons.icon("folder", size: 64))
                                .resizable()
                                .frame(width: 64, height: 64)
                        } else if isMediaFile, case let .loaded(thumbnail) = state {
                            Image(nsImage: thumbnail)
                                .resizable()
                                .scaledToFit()
                                .clipShape(thumbShape)
                                .overlay(thumbShape.strokeBorder(Theme.line, lineWidth: 0.75))
                                .shadow(color: Color.black.opacity(scheme == .dark ? 0.30 : 0.12), radius: 3, y: 1)
                        } else {
                            let genericLight = scheme == .light && Icons.usesGenericDocumentIcon(row.icon)
                            Image(nsImage: Icons.icon(row.icon, size: 56))
                                .resizable()
                                .frame(width: 56, height: 56)
                                .shadow(color: genericLight ? Color.black.opacity(0.10) : .clear, radius: 2, y: 1)
                        }
                    }

                if row.isUnsafe {
                    microBadge(symbol: "exclamationmark.triangle.fill", color: Theme.risk, background: Theme.riskSoft, border: Theme.riskLine)
                        .offset(x: -6, y: -4)
                } else if row.isExternalSymlink {
                    microBadge(symbol: "exclamationmark.triangle.fill", color: Theme.high, background: Theme.highSoft, border: Theme.highLine)
                        .offset(x: -6, y: -4)
                } else if row.isEncrypted {
                    microBadge(symbol: "lock.fill", color: Theme.warn, background: Theme.warnSoft, border: Theme.warnLine)
                        .offset(x: -6, y: -4)
                } else if row.isSymlink {
                    microBadge(symbol: "arrow.turn.up.right", color: Theme.ink2, background: Theme.dataSubtle, border: Theme.lineStrong)
                        .offset(x: -6, y: -4)
                }
            }
            .frame(maxWidth: .infinity)

            VStack(spacing: 2) {
                Text(row.name)
                    .font(Theme.caption.weight(selected ? .medium : .regular))
                    .foregroundStyle(selected ? Theme.ink : Theme.ink2)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .truncationMode(.middle)
                Text(row.size)
                    .font(Theme.micro)
                    .foregroundStyle(selected ? Theme.ink2 : Theme.ink3)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 142, alignment: .top)
        .background(selected ? Theme.rowSelected : (hovering ? Theme.rowHover : .clear), in: cellShape)
        .overlay(cellShape.strokeBorder(selected ? Theme.accentLine : .clear, lineWidth: 1))
        .onHover { hovering = $0 }
        .overlay {
            GalleryDragSourceOverlay(
                session: session,
                row: row,
                thumbnail: state.image,
                columnsPerRow: columnsPerRow,
                shouldFocus: focusRequestID == row.id,
                onRetry: retryAction,
                onNavigateFocus: onNavigateFocus
            )
        }
        .task(id: "\(row.id)-\(retryNonce)-\(session.archiveVersion)-\(session.canDragOut)") {
            guard isMediaFile else { return }
            state = .loading
            do {
                if let image = try await Thumbnail.of(row.id, in: session) {
                    state = .loaded(image)
                } else {
                    state = .failed(retryable: true)
                }
            } catch {
                if let mapped = GalleryThumbnailState.from(error: error) {
                    state = mapped
                }
            }
        }
    }

    private func microBadge(symbol: String, color: Color, background: Color, border: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(color)
            .frame(width: 18, height: 18)
            .background(background, in: .circle)
            .overlay(Circle().strokeBorder(border, lineWidth: 0.75))
    }
}

/// AppKit bridge overlaid on each icon cell giving Icon Grid full parity with Table:
/// single/multi/folder drag-out via `DragExportSession` / `EntryPromise`, `.pile` preview
/// with luminous amber count badge, locked-archive unlock prompt, selection, double-click open,
/// keyboard navigation, and editable context menu.
struct GalleryDragSourceOverlay: NSViewRepresentable {
    let session: DocumentSession
    let row: Row
    let thumbnail: NSImage?
    let columnsPerRow: Int
    let shouldFocus: Bool
    let onRetry: (() -> Void)?
    let onNavigateFocus: (Int) -> Void

    func makeNSView(context: Context) -> GalleryDragSourceView {
        GalleryDragSourceView()
    }

    func updateNSView(_ view: GalleryDragSourceView, context: Context) {
        view.session = session
        view.row = row
        view.thumbnail = thumbnail
        view.columnsPerRow = columnsPerRow
        view.onRetry = onRetry
        view.onNavigateFocus = onNavigateFocus
        if shouldFocus {
            DispatchQueue.main.async {
                view.window?.makeFirstResponder(view)
            }
        }
    }
}

final class GalleryDragSourceView: NSView, NSDraggingSource {
    weak var session: DocumentSession?
    var row: Row?
    var thumbnail: NSImage?
    var columnsPerRow: Int = 1
    var onRetry: (() -> Void)?
    var onNavigateFocus: ((Int) -> Void)?
    private var mouseDownEvent: NSEvent?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func sourceOperationMask(for context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        sourceOperationMask(for: context)
    }

    func draggingSession(_ draggingSession: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        session?.endDrag(cancelled: operation.isEmpty)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        mouseDownEvent = event
        guard let session, let row else { return }
        if event.clickCount == 2 {
            openRow(row, in: session)
            return
        }
        if !event.modifierFlags.intersection([.command, .shift]).isEmpty || !session.selection.contains(row.id) {
            session.select(row.id, modifiers: event.modifierFlags)
        }
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if !handleKey(keyCode: event.keyCode, modifiers: modifiers) {
            super.keyDown(with: event)
        }
    }

    @discardableResult
    func handleKey(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard let session else { return false }
        return Self.handleKey(
            keyCode: keyCode,
            modifiers: modifiers,
            in: session,
            fallbackRow: row,
            columnsPerRow: columnsPerRow,
            hasAttachedSheet: window?.attachedSheet != nil,
            onNavigateFocus: onNavigateFocus
        )
    }

    @discardableResult
    static func handleKey(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        in session: DocumentSession,
        fallbackRow: Row?,
        columnsPerRow: Int,
        hasAttachedSheet: Bool,
        onNavigateFocus: ((Int) -> Void)?
    ) -> Bool {
        let modifiers = modifiers.intersection([.command, .control, .option, .shift])
        if keyCode == 0, modifiers == .command { session.selectAll(); return true }
        let rows = session.rows
        let selectedIDs = rows.map(\.id).filter { session.selection.contains($0) }
        let selectedSet = Set(selectedIDs)
        let activeID: Int? = if !selectedIDs.isEmpty {
            session.lastVisibleID.flatMap { selectedSet.contains($0) ? $0 : nil } ?? selectedIDs.first
        } else {
            nil
        }
        let currentIndex = activeID.flatMap { id in rows.firstIndex { $0.id == id } }
            ?? fallbackRow.flatMap { item in rows.firstIndex { $0.id == item.id } }

        func moveSelection(to index: Int) {
            guard rows.indices.contains(index) else { return }
            let targetID = rows[index].id
            session.select(targetID, modifiers: modifiers)
            onNavigateFocus?(targetID)
        }

        switch keyCode {
        case 123 where modifiers.isEmpty || modifiers == .shift: // Left
            guard !rows.isEmpty else { return true }
            moveSelection(to: currentIndex.map { max(0, $0 - 1) } ?? 0)
            return true
        case 124 where modifiers.isEmpty || modifiers == .shift: // Right
            guard !rows.isEmpty else { return true }
            moveSelection(to: currentIndex.map { min(rows.count - 1, $0 + 1) } ?? 0)
            return true
        case 126 where modifiers == .command: // Cmd+Up
            if session.canGoUp { session.goUp() }
            return true
        case 126 where modifiers.isEmpty || modifiers == .shift: // Up
            guard !rows.isEmpty else { return true }
            let step = max(1, columnsPerRow)
            moveSelection(to: currentIndex.map { max(0, $0 - step) } ?? 0)
            return true
        case 125 where modifiers == .command: // Cmd+Down
            session.openItems(selectedIDs)
            return true
        case 125 where modifiers.isEmpty || modifiers == .shift: // Down
            guard !rows.isEmpty else { return true }
            let step = max(1, columnsPerRow)
            moveSelection(to: currentIndex.map { min(rows.count - 1, $0 + step) } ?? 0)
            return true
        case 49 where modifiers.isEmpty: // Space
            session.quickLook(selectedIDs)
            return true
        case 36 where modifiers.isEmpty, 76 where modifiers.isEmpty: // Return / Enter
            session.openItems(selectedIDs)
            return true
        case 51 where modifiers.isEmpty, 117 where modifiers.isEmpty: // Delete / Forward Delete
            session.delete(selectedIDs)
            return true
        case 53 where modifiers.isEmpty: // Esc
            if hasAttachedSheet { return false }
            return session.handleBrowseEscape()
        default:
            return false
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownEvent = nil }
        guard let session, let row, let down = mouseDownEvent else { return }
        let dist = hypot(event.locationInWindow.x - down.locationInWindow.x, event.locationInWindow.y - down.locationInWindow.y)
        if dist < 4, down.modifierFlags.intersection([.command, .shift]).isEmpty, event.clickCount == 1 {
            session.select(row.id)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let session, let row, let down = mouseDownEvent else { return }
        let dist = hypot(event.locationInWindow.x - down.locationInWindow.x, event.locationInWindow.y - down.locationInWindow.y)
        guard dist >= 4 else { return }
        mouseDownEvent = nil

        let chosen = session.selection.contains(row.id) ? session.selection : [row.id]
        let normalized = Array(session.tree?.normalizedSelection(chosen) ?? chosen).sorted()
        guard !normalized.isEmpty else { return }

        if !session.canDragOut, session.info?.needsPassword == true {
            _ = session.promise(for: normalized[0])
            session.notifyLockedDrag()
            return
        }

        var items: [NSDraggingItem] = []
        let dragPoint = convert(down.locationInWindow, from: nil)
        let previewImage = thumbnail ?? Icons.icon(row.icon, size: 56)
        let previewSize = NSSize(width: 72, height: 72)

        for (index, id) in normalized.enumerated() {
            guard let provider = session.promise(for: id) else { continue }
            let item = NSDraggingItem(pasteboardWriter: provider)
            let frame = NSRect(
                x: dragPoint.x - previewSize.width / 2 + CGFloat(min(index, 3)) * 4,
                y: dragPoint.y - previewSize.height / 2 - CGFloat(min(index, 3)) * 4,
                width: previewSize.width,
                height: previewSize.height
            )
            let itemImage = session.tree?.node(id).map { Icons.icon($0.isDirectory ? "folder" : $0.name.pathExtensionLowercased) } ?? previewImage
            let shownImage = index == 0 ? previewImage : itemImage
            let badge = (index == 0 && normalized.count > 1) ? DragBadge.badgeImage(count: normalized.count) : nil

            item.setDraggingFrame(frame, contents: shownImage)
            if let badge {
                item.imageComponentsProvider = {
                    let baseComp = NSDraggingImageComponent(key: .icon)
                    baseComp.contents = shownImage
                    baseComp.frame = NSRect(origin: .zero, size: previewSize)
                    let badgeComp = NSDraggingImageComponent(key: NSDraggingItem.ImageComponentKey(rawValue: "mu.badge"))
                    badgeComp.contents = badge
                    badgeComp.frame = NSRect(
                        x: previewSize.width - badge.size.width * 0.65,
                        y: previewSize.height - badge.size.height * 0.65,
                        width: badge.size.width,
                        height: badge.size.height
                    )
                    return [baseComp, badgeComp]
                }
            }
            items.append(item)
        }
        guard !items.isEmpty else { return }
        let draggingSession = beginDraggingSession(with: items, event: down, source: self)
        draggingSession.draggingFormation = .pile
    }

    private var validatedBatch: (sequence: Int, session: UUID, version: Int)?

    func beginDrop(sequence: Int) {
        guard let session, validatedBatch?.sequence != sequence else { return }
        validatedBatch = (sequence, session.id, session.archiveVersion)
    }

    func expectedVersion(sequence: Int) -> Int? {
        guard let batch = validatedBatch, batch.sequence == sequence, batch.session == session?.id else { return nil }
        return batch.version
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        beginDrop(sequence: sender.draggingSequenceNumber)
        return forwardDragValidation(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        forwardDragValidation(sender)
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        validatedBatch = nil
        AppModel.shared.dropOverlay.reset()
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        validatedBatch = nil
        AppModel.shared.dropOverlay.reset()
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { validatedBatch = nil }
        guard let session, let version = expectedVersion(sequence: sender.draggingSequenceNumber) else { return false }
        let urls = (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let batchID = String(sender.draggingSequenceNumber)
        let targetNode = (row?.isDirectory == true) ? row?.id : session.folder
        AppModel.shared.dropOverlay.reset()
        return session.drop(urls, into: targetNode, batchID: batchID, expectedVersion: version)
    }

    private func forwardDragValidation(_ info: any NSDraggingInfo) -> NSDragOperation {
        guard let session, let version = expectedVersion(sequence: info.draggingSequenceNumber) else { return [] }
        let urls = (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let batchID = String(info.draggingSequenceNumber)
        let targetNode = (row?.isDirectory == true) ? row?.id : session.folder
        let input = DropInput(
            batchID: batchID,
            urls: urls,
            target: .archiveDirectory(sessionID: session.id, nodeID: targetNode),
            modifiers: NSEvent.modifierFlags.contains(.option) ? .option : [],
            archiveVersion: version
        )
        let plan = session.planDrop(input)
        guard plan.action != .reject else {
            AppModel.shared.dropOverlay.reset()
            return []
        }
        AppModel.shared.dropOverlay.update(plan: plan, hoveredFolderNodeID: nil, sessionID: session.id)
        return .copy
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let session, let row else { return nil }
        window?.makeFirstResponder(self)
        if !session.selection.contains(row.id) { session.select(row.id) }
        let selectedIDs = session.rows.map(\.id).filter { session.selection.contains($0) }
        let ids = selectedIDs.isEmpty ? [row.id] : selectedIDs
        return ArchiveContextMenuBuilder.itemMenu(for: session, ids: ids, onRetryThumbnail: onRetry)
    }

    private func openRow(_ row: Row, in session: DocumentSession) {
        openSelected([row.id], in: session)
    }

    private func openSelected(_ ids: [Int], in session: DocumentSession) {
        session.openItems(ids)
    }
}

enum ThumbnailFailure: Error, Equatable {
    case cancelled, unsupported, failed, locked
    static func classify(_ error: Error) -> Self {
        if error is CancellationError { return .cancelled }
        switch error as? ArchiveError {
        case .passwordRequired, .wrongPassword: return .locked
        case .cancelled: return .cancelled
        default: return .failed
        }
    }
}

private final class ThumbnailRequest: @unchecked Sendable {
    let value: QLThumbnailGenerator.Request
    init(file: URL) {
        value = QLThumbnailGenerator.Request(fileAt: file, size: CGSize(width: 256, height: 256), scale: 2, representationTypes: [.thumbnail, .lowQualityThumbnail])
    }
}

@MainActor
enum Thumbnail {
    static func of(_ id: Int, in session: DocumentSession) async throws -> NSImage? {
        let file: URL
        guard let entries = session.info?.entries, entries.indices.contains(id), entries[id].isRegularFile,
              entries[id].size <= 64 << 20, Media.isMedia(entries[id].path) else { throw ThumbnailFailure.unsupported }
        do { file = try await session.scratchFile(for: id) }
        catch { throw ThumbnailFailure.classify(error) }
        guard Media.isMedia(file.path) else { throw ThumbnailFailure.unsupported }
        if Media.isImage(file.path),
           let source = CGImageSourceCreateWithURL(file as CFURL, nil),
           let cgImage = CGImageSourceCreateThumbnailAtIndex(
               source,
               0,
               [
                   kCGImageSourceCreateThumbnailFromImageAlways: true,
                   kCGImageSourceCreateThumbnailWithTransform: true,
                   kCGImageSourceThumbnailMaxPixelSize: 512,
               ] as CFDictionary
           ) {
            try Task.checkCancellation()
            return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        }
        let request = ThumbnailRequest(file: file)
        do {
            let representation = try await withTaskCancellationHandler {
                try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request.value)
            } onCancel: {
                QLThumbnailGenerator.shared.cancel(request.value)
            }
            try Task.checkCancellation()
            return representation.nsImage
        } catch { throw ThumbnailFailure.classify(error) }
    }
}
