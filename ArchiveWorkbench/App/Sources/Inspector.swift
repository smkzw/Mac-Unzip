import AppKit
import ArchiveKit
import ImageIO
import QuickLook
import QuickLookThumbnailing
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers

/// Seamless right-hand Inspector pane: `38pt` header with centered `26pt` capsule
/// segmented control, preview with subtle rounded corners & 2-column monospace
/// metadata grid, and action bar including `解压此文件到…`.
struct InspectorPane: View {
    @Bindable var session: DocumentSession

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer(minLength: 0)
                Segmented(selection: $session.inspectorTab, choices: [DocumentSession.InspectorTab.preview, .info], name: Self.name, height: 26) { pane in
                    Text(Self.name(pane))
                }
                Spacer(minLength: 0)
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

    private struct PreviewTaskKey: Equatable {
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
        .task(id: PreviewTaskKey(id: id, archiveVersion: session.archiveVersion)) {
            guard let id, let node = session.tree?.node(id), !node.isDirectory, !node.isSymlink, !node.isUnsafe else {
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
                        StateView(symbol: "eye", title: L("正在准备预览…"))
                            .frame(minHeight: 220)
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
                    session.unpack([id], for: .open) { files in session.openExternally(files) }
                }
                .help(L("打开临时副本（修改不会写回压缩包）"))
                Spacer(minLength: 4)
                Button(L("解压此文件到…")) {
                    session.extractSingleElsewhere(id)
                }
            }
            .buttonStyle(SecondaryButtonStyle())
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Theme.dataSurface)
        }
    }

    private func directoryCard(id: Int, node: EntryTree.Node) -> some View {
        let count = session.tree?.fileCount(of: id) ?? 0
        return VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 10) {
                    Image(nsImage: Icons.icon("folder"))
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
                Button(L("解压到…")) { session.extractSingleElsewhere(id) }
            }
            .buttonStyle(SecondaryButtonStyle())
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Theme.dataSurface)
        }
        .accessibilityIdentifier("preview.directoryCard")
    }

    private func symlinkCard(id: Int, node: EntryTree.Node) -> some View {
        let entry = session.entry(id)
        let target = entry?.linkTarget?.isEmpty == false ? entry?.linkTarget : nil
        let isExternal = target.map { !(entry?.hasInternalLinkTarget($0) ?? false) } ?? false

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
                            Badge(L("外部链接，解压时将跳过"), tone: .warn)
                        }
                    } else {
                        Text(L("这是一个符号链接，不支持直接预览。"))
                            .font(Theme.caption)
                            .foregroundStyle(Theme.ink3)
                            .multilineTextAlignment(.center)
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
        .accessibilityIdentifier("preview.unsafeCard")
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
        summary.unsafePathCount > 0 || summary.nestedArchiveCount > 0 || summary.systemJunkCount > 0
    }

    var statusTitle: String {
        if summary.unsafePathCount > 0 { return L("含风险路径") }
        if summary.nestedArchiveCount > 0 || summary.symlinkCount > 0 { return L("需留意") }
        return L("常规")
    }

    var statusTone: Badge.Tone {
        if summary.unsafePathCount > 0 { return .risk }
        if summary.nestedArchiveCount > 0 || summary.symlinkCount > 0 { return .warn }
        return .ok
    }

    var headerSymbol: String {
        if summary.unsafePathCount > 0 { return "exclamationmark.shield.fill" }
        if summary.nestedArchiveCount > 0 || summary.symlinkCount > 0 { return "shield.lefthalf.filled" }
        return "shield.checkmark.fill"
    }

    var headerColor: Color {
        if summary.unsafePathCount > 0 { return Theme.risk }
        if summary.nestedArchiveCount > 0 || summary.symlinkCount > 0 { return Theme.warn }
        return Theme.ok
    }

    var pillTone: Badge.Tone {
        if summary.unsafePathCount > 0 { return .risk }
        if summary.nestedArchiveCount > 0 { return .warn }
        return .plain
    }

    var pillSymbol: String {
        if summary.unsafePathCount > 0 { return "exclamationmark.triangle.fill" }
        if summary.nestedArchiveCount > 0 { return "doc.zipper" }
        return "sparkles"
    }

    var pillText: String {
        var parts: [String] = []
        if summary.unsafePathCount > 0 {
            parts.append(L("风险 %lld", summary.unsafePathCount))
        }
        if summary.nestedArchiveCount > 0 {
            parts.append(L("嵌套 %lld", summary.nestedArchiveCount))
        }
        if summary.systemJunkCount > 0 {
            parts.append(L("系统文件 %lld", summary.systemJunkCount))
        }
        return parts.joined(separator: " · ")
    }

    var contentsText: String {
        L("%lld 个文件，%lld 个文件夹", summary.fileCount, summary.folderCount)
    }

    var junkStatusText: String {
        if summary.systemJunkCount > 0 {
            return skipSystemJunk ? L("解压时自动跳过") : L("将原样保留")
        }
        return skipSystemJunk ? L("干净解压已开启") : L("干净解压已关闭")
    }

    var showsUnsafeRow: Bool { summary.unsafePathCount > 0 }
    var showsSymlinkRow: Bool { summary.symlinkCount > 0 }
}

/// Pure opaque reading card summarizing archive contents and pre-extraction risks (LG-01 / LG-02).
struct ArchiveSafetySummaryCard: View {
    @Environment(AppModel.self) private var app
    let summary: ArchiveSafetySummary

    var body: some View {
        let _ = app.preferencesVersion
        let skipJunk = AppPreferences.skipSystemJunk
        let presentation = SafetySummaryPresentation(summary: summary, skipSystemJunk: skipJunk)
        let shape = RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous)
        let rowShape = RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: presentation.headerSymbol)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(presentation.headerColor)
                Text(L("解压前检查"))
                    .font(Theme.caption.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: 8)
                Badge(presentation.statusTitle, tone: presentation.statusTone)
            }

            VStack(alignment: .leading, spacing: 6) {
                SafetyMetricRow(label: L("条目组成")) {
                    Text(presentation.contentsText)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.ink2)
                        .monospacedDigit()
                }
                SafetyMetricRow(label: L("嵌套压缩包")) {
                    Text(summary.nestedArchiveCount > 0 ? L("%lld 个", summary.nestedArchiveCount) : L("无"))
                        .font(Theme.caption.weight(summary.nestedArchiveCount > 0 ? .medium : .regular))
                        .foregroundStyle(summary.nestedArchiveCount > 0 ? Theme.warn : Theme.ink3)
                        .monospacedDigit()
                }
                SafetyMetricRow(label: L("系统垃圾文件")) {
                    HStack(spacing: 6) {
                        Text(summary.systemJunkCount > 0 ? L("%lld 个", summary.systemJunkCount) : L("无"))
                            .font(Theme.caption.weight(summary.systemJunkCount > 0 ? .medium : .regular))
                            .foregroundStyle(summary.systemJunkCount > 0 ? Theme.ink2 : Theme.ink3)
                            .monospacedDigit()
                        Badge(presentation.junkStatusText, tone: summary.systemJunkCount > 0 && skipJunk ? .ok : .plain)
                    }
                }
                if presentation.showsSymlinkRow {
                    SafetyMetricRow(label: L("符号链接")) {
                        HStack(spacing: 4) {
                            Image(systemName: "link")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(Theme.high)
                            Text(L("%lld 个", summary.symlinkCount))
                                .font(Theme.caption.weight(.medium))
                                .foregroundStyle(Theme.high)
                                .monospacedDigit()
                        }
                    }
                }
            }

            if presentation.showsUnsafeRow {
                HStack(spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.risk)
                    Text(L("不安全路径"))
                        .font(Theme.caption.weight(.medium))
                        .foregroundStyle(Theme.risk)
                    Spacer(minLength: 4)
                    Text(L("%lld 个（解压时将跳过）", summary.unsafePathCount))
                        .font(Theme.micro.weight(.medium))
                        .foregroundStyle(Theme.risk)
                        .monospacedDigit()
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Theme.riskSoft, in: rowShape)
                .overlay(rowShape.strokeBorder(Theme.riskLine, lineWidth: 0.75))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.dataSubtle, in: shape)
        .overlay(shape.strokeBorder(summary.unsafePathCount > 0 ? Theme.riskLine : Theme.line, lineWidth: 1))
        .accessibilityIdentifier("inspector.safetySummary")
    }
}

private struct SafetyMetricRow<Value: View>: View {
    let label: String
    @ViewBuilder let value: () -> Value

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(label)
                .font(Theme.caption)
                .foregroundStyle(Theme.ink3)
            Spacer(minLength: 4)
            value()
        }
    }
}

/// Archive & selected item metadata pane.
struct InfoPane: View {
    let session: DocumentSession

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let summary = session.safetySummary {
                    ArchiveSafetySummaryCard(summary: summary)
                        .padding(.horizontal, 14)
                        .padding(.top, 12)
                        .padding(.bottom, 4)
                }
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
                    Image(nsImage: Icons.icon(node.isDirectory ? "folder" : node.name.pathExtensionLowercased))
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
                    }
                }
            }
        } else {
            Detail(L("所选项目"), value: L("%lld 个", ids.count))
            Detail(L("大小"), value: Format.size(ids.reduce(0) { $0 + (session.tree?.node($1)?.size ?? 0) }), last: true)
        }
    }

    private func kind(of node: EntryTree.Node) -> String {
        if node.isSymlink { return L("链接") }
        let ext = node.name.pathExtensionLowercased
        return UTType(filenameExtension: ext)?.localizedDescription ?? L("项目")
    }

    private func archive(_ info: ArchiveInfo) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "doc.zipper")
                    .font(.system(size: 26))
                    .foregroundStyle(Theme.accent)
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

            HStack(spacing: 0) {
                Stat(value: L("%lld", info.fileCount + info.directoryCount), label: L("项目"))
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
                Detail(L("项目"), value: L("%lld 个文件，%lld 个文件夹", info.fileCount, info.directoryCount))
                if info.unsafeCount > 0 { Detail(L("不安全的路径"), value: String(info.unsafeCount)) }
                if info.symlinkCount > 0 { Detail(L("符号链接"), value: String(info.symlinkCount)) }
                if let warning = info.warning {
                    Label(Failure.worded(warning), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.warn)
                        .padding(.vertical, 6)
                        .overlay(alignment: .bottom) { Rule() }
                }
                Detail(L("位置"), value: info.url.path, wide: true, last: true)
            }
            .padding(16)
        }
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

// MARK: - Gallery View with Native AppKit Drag-Out & .pile Preview

struct GalleryView: View {
    @Bindable var session: DocumentSession
    @State private var gridWidth: CGFloat = 0
    @State private var focusRequestID: Int?

    private var columnsPerRow: Int {
        max(1, Int(floor((max(152, gridWidth - 28) + 12) / (152 + 12))))
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 152, maximum: 224), spacing: 12)], spacing: 12) {
                    ForEach(session.rows) { row in
                        GalleryCell(
                            session: session,
                            row: row,
                            columnsPerRow: columnsPerRow,
                            focusRequestID: focusRequestID,
                            onNavigateFocus: { nextID in focusRequestID = nextID }
                        )
                        .id(row.id)
                    }
                }
                .padding(14)
            }
            .background(Theme.dataSurface)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
            .onChange(of: focusRequestID) { _, nextID in
                if let nextID {
                    withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(nextID) }
                }
            }
        }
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
    let session: DocumentSession
    let row: Row
    let columnsPerRow: Int
    let focusRequestID: Int?
    let onNavigateFocus: (Int) -> Void
    @State private var state: GalleryThumbnailState = .loading
    @State private var retryNonce = 0
    @State private var hovering = false

    private var selected: Bool { session.selection.contains(row.id) }
    private var retryAction: (() -> Void)? {
        state.isRetryableFailure ? { retryNonce += 1 } : nil
    }

    var body: some View {
        let outerShape = RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous)
        let innerShape = RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous)

        VStack(spacing: 7) {
            Color.clear
                .frame(height: 128)
                .frame(maxWidth: .infinity)
                .overlay {
                    if row.isDirectory {
                        VStack(spacing: 4) {
                            Image(systemName: "folder.fill")
                                .font(.system(size: 42))
                                .foregroundStyle(Theme.accent)
                            Text(row.size)
                                .font(Theme.micro)
                                .foregroundStyle(Theme.ink3)
                                .monospacedDigit()
                        }
                    } else {
                        switch state {
                        case let .loaded(thumbnail):
                            Image(nsImage: thumbnail)
                                .resizable()
                                .scaledToFill()
                        case .locked:
                            Image(systemName: "lock.fill")
                                .font(.title)
                                .foregroundStyle(Theme.ink3)
                        case let .failed(retryable):
                            if retryable {
                                VStack(spacing: 6) {
                                    Image(systemName: "photo.badge.exclamationmark")
                                        .font(.system(size: 26, weight: .light))
                                        .foregroundStyle(Theme.ink3)
                                    Text(L("无法生成缩略图"))
                                        .font(Theme.micro)
                                        .foregroundStyle(Theme.ink3)
                                }
                                .padding(.bottom, 22)
                            } else {
                                VStack(spacing: 6) {
                                    Image(nsImage: Icons.icon(row.icon))
                                        .resizable()
                                        .frame(width: 36, height: 36)
                                    Text(L("文件过大，点击打开查看"))
                                        .font(Theme.micro)
                                        .foregroundStyle(Theme.ink3)
                                        .multilineTextAlignment(.center)
                                        .padding(.horizontal, 8)
                                }
                            }
                        case .loading:
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .background(Theme.dataSubtle, in: innerShape)
                .clipShape(innerShape)
            Text(row.name)
                .font(Theme.caption.weight(selected ? .medium : .regular))
                .foregroundStyle(selected ? Theme.ink : Theme.ink2)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity)
        }
        .padding(7)
        .background(selected ? Theme.rowSelected : (hovering ? Theme.rowHover : Theme.dataSurface), in: outerShape)
        .overlay(outerShape.strokeBorder(selected ? Theme.accent : Theme.line, lineWidth: selected ? 1.5 : 1))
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
        .overlay(alignment: .bottom) {
            if state.isRetryableFailure {
                Button(L("重试")) { retryNonce += 1 }
                    .buttonStyle(SecondaryButtonStyle(small: true))
                    .padding(.bottom, 34)
            }
        }
        .task(id: "\(row.id)-\(retryNonce)-\(session.archiveVersion)-\(session.canDragOut)") {
            guard !row.isDirectory else { return }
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
}

/// AppKit bridge overlaid on each gallery cell giving Gallery full parity with Table:
/// single/multi/folder drag-out via `DragExportSession` / `EntryPromise`, `.pile` preview
/// with cobalt count badge, locked-archive unlock prompt, selection, double-click open,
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
        if event.modifierFlags.contains(.command) {
            session.selection = session.selection.symmetricDifference([row.id])
        } else if !session.selection.contains(row.id) {
            session.selection = [row.id]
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
        let rows = session.rows
        let selectedIDs = rows.map(\.id).filter { session.selection.contains($0) }
        let currentIndex = selectedIDs.first.flatMap { id in rows.firstIndex { $0.id == id } }
            ?? row.flatMap { item in rows.firstIndex { $0.id == item.id } }

        func moveSelection(to index: Int) {
            guard rows.indices.contains(index) else { return }
            let targetID = rows[index].id
            session.selection = [targetID]
            onNavigateFocus?(targetID)
        }

        switch keyCode {
        case 123 where modifiers.isEmpty: // Left
            guard !rows.isEmpty else { return true }
            moveSelection(to: currentIndex.map { max(0, $0 - 1) } ?? 0)
            return true
        case 124 where modifiers.isEmpty: // Right
            guard !rows.isEmpty else { return true }
            moveSelection(to: currentIndex.map { min(rows.count - 1, $0 + 1) } ?? 0)
            return true
        case 126 where modifiers == .command: // Cmd+Up
            if session.canGoUp { session.goUp() }
            return true
        case 126 where modifiers.isEmpty: // Up
            guard !rows.isEmpty else { return true }
            let step = max(1, columnsPerRow)
            moveSelection(to: currentIndex.map { max(0, $0 - step) } ?? 0)
            return true
        case 125 where modifiers == .command: // Cmd+Down
            openSelected(selectedIDs, in: session)
            return true
        case 125 where modifiers.isEmpty: // Down
            guard !rows.isEmpty else { return true }
            let step = max(1, columnsPerRow)
            moveSelection(to: currentIndex.map { min(rows.count - 1, $0 + step) } ?? 0)
            return true
        case 49 where modifiers.isEmpty: // Space
            let files = selectedIDs.filter {
                guard let node = session.tree?.node($0) else { return false }
                return !node.isDirectory && !node.isSymlink && !node.isUnsafe
            }
            guard !files.isEmpty else { return true }
            session.unpack(files, for: .quickLook) { QuickLookPanel.shared.show($0) }
            return true
        case 36 where modifiers.isEmpty, 76 where modifiers.isEmpty: // Return / Enter
            openSelected(selectedIDs, in: session)
            return true
        case 51 where modifiers.isEmpty, 117 where modifiers.isEmpty: // Delete / Forward Delete
            if session.isEditable, !selectedIDs.isEmpty {
                session.delete(selectedIDs)
            }
            return true
        case 53 where modifiers.isEmpty: // Esc
            if !session.selection.isEmpty {
                session.selection = []
            } else if session.isSearching {
                session.searchText = ""
            }
            return true
        default:
            return false
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownEvent = nil }
        guard let session, let row, let down = mouseDownEvent else { return }
        let dist = hypot(event.locationInWindow.x - down.locationInWindow.x, event.locationInWindow.y - down.locationInWindow.y)
        if dist < 4, !event.modifierFlags.contains(.command), event.clickCount == 1 {
            session.selection = [row.id]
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
        let previewImage = thumbnail ?? Icons.icon(row.icon)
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
        if !session.selection.contains(row.id) { session.selection = [row.id] }
        let selectedIDs = session.rows.map(\.id).filter { session.selection.contains($0) }
        let ids = selectedIDs.isEmpty ? [row.id] : selectedIDs
        let singleNode = ids.count == 1 ? session.tree?.node(ids[0]) : nil
        let menu = NSMenu()
        if ids.count == 1, singleNode?.isDirectory == true {
            menu.addItem(withTitle: L("打开"), action: #selector(openAction), keyEquivalent: "")
        } else if ids.contains(where: { session.tree?.node($0)?.isDirectory == false && session.tree?.node($0)?.isSymlink == false }) {
            let isNestedArchive = ids.count == 1 && ArchiveFileTypes.isArchive(path: singleNode?.path ?? "")
            menu.addItem(withTitle: isNestedArchive ? L("打开") : L("打开（临时副本）"), action: #selector(openAction), keyEquivalent: "")
            menu.addItem(withTitle: L("快速查看"), action: #selector(quickLookAction), keyEquivalent: " ")
        }
        if onRetry != nil {
            menu.addItem(withTitle: L("重新加载缩略图"), action: #selector(retryAction), keyEquivalent: "")
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: L("解压到…"), action: #selector(extractAction), keyEquivalent: "")
        menu.addItem(.separator())
        if session.isEditable {
            if let singleNode, !singleNode.isImplied {
                menu.addItem(withTitle: L("重新命名…"), action: #selector(renameAction), keyEquivalent: "")
            }
            menu.addItem(withTitle: L("从压缩包移除…"), action: #selector(deleteAction), keyEquivalent: "")
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: L("拷贝项目名称"), action: #selector(copyNameAction), keyEquivalent: "")
        for item in menu.items { item.target = self }
        return menu
    }

    @objc private func openAction() {
        guard let session, let row else { return }
        let selectedIDs = session.rows.map(\.id).filter { session.selection.contains($0) }
        openSelected(selectedIDs.isEmpty ? [row.id] : selectedIDs, in: session)
    }

    @objc private func quickLookAction() {
        guard let session, let row else { return }
        let files = session.rows.map(\.id).filter {
            guard session.selection.contains($0), let node = session.tree?.node($0) else { return false }
            return !node.isDirectory && !node.isSymlink && !node.isUnsafe
        }
        let fallback = session.tree?.node(row.id).flatMap {
            (!$0.isDirectory && !$0.isSymlink && !$0.isUnsafe) ? [row.id] : nil
        } ?? []
        let targets = files.isEmpty ? fallback : files
        guard !targets.isEmpty else { return }
        session.unpack(targets, for: .quickLook) { QuickLookPanel.shared.show($0) }
    }

    @objc private func retryAction() {
        onRetry?()
    }

    @objc private func extractAction() {
        session?.extractElsewhere()
    }

    @objc private func renameAction() {
        guard let session else { return }
        let selectedIDs = session.rows.map(\.id).filter { session.selection.contains($0) }
        if let id = selectedIDs.first ?? row?.id {
            session.askRename(id)
        }
    }

    @objc private func deleteAction() {
        guard let session else { return }
        let selectedIDs = session.rows.map(\.id).filter { session.selection.contains($0) }
        let targets = selectedIDs.isEmpty ? row.map { [$0.id] } ?? [] : selectedIDs
        if !targets.isEmpty, session.isEditable {
            session.delete(targets)
        }
    }

    @objc private func copyNameAction() {
        guard let session else { return }
        let selectedNames = session.rows.filter { session.selection.contains($0.id) }.map(\.name)
        let text = selectedNames.isEmpty ? (row?.name ?? "") : selectedNames.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func openRow(_ row: Row, in session: DocumentSession) {
        openSelected([row.id], in: session)
    }

    private func openSelected(_ ids: [Int], in session: DocumentSession) {
        switch session.resolveOpenAction(for: ids) {
        case let .enterFolder(id):
            session.enter(id)
        case let .openNested(id):
            if let entry = session.entry(id) { session.openNested(entry) }
        case let .unpackFiles(files):
            session.unpack(files, for: .open) { [weak session] unpacked in
                session?.openExternally(unpacked)
            }
        case .none:
            break
        }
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
