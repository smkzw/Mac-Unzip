import AppKit
import ArchiveKit
import ImageIO
import QuickLook
import QuickLookThumbnailing
import QuickLookUI
import SwiftUI

/// The panel on the right, a panel of the family's: what the selected item
/// looks like, or what it is. Its edge and its shade are `pane()`'s, where it
/// is placed.
struct InspectorPane: View {
    let session: DocumentSession
    @State private var pane = Pane.preview

    private enum Pane: Hashable { case preview, info }

    var body: some View {
        VStack(spacing: 0) {
            Segmented(selection: $pane, choices: [Pane.preview, .info], name: Self.name) { pane in
                Text(Self.name(pane))
            }
            .frame(maxWidth: .infinity)
            .padding(8)
            Rule()
            switch pane {
            case .preview:
                PreviewPane(session: session)
            case .info:
                InfoPane(session: session)
            }
        }
    }

    private static func name(_ pane: Pane) -> String {
        pane == .preview ? L("预览") : L("信息")
    }
}

/// The selected file as Quick Look shows it.
struct PreviewPane: View {
    let session: DocumentSession
    @State private var file: URL?
    /// The width and the height in pixels of the picture, when it is one.
    @State private var pixels: CGSize?
    private var aspect: Double? { pixels.flatMap { $0.height > 0 ? $0.width / $0.height : nil } }

    private var id: Int? { session.selection.count == 1 ? session.selection.first : nil }
    private var node: EntryTree.Node? { id.flatMap { session.tree?.node($0) } }

    var body: some View {
        Group {
            if let id, let node, !node.isDirectory, !node.isSymlink {
                VStack(spacing: 0) {
                    VStack(spacing: 8) {
                        if let file {
                            preview(file)
                            if let pixels {
                                VStack(spacing: 3) {
                                    Text(node.name)
                                        .font(Theme.section)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .textSelection(.enabled)
                                    Text(L("%lld × %lld 像素", Int(pixels.width), Int(pixels.height)))
                                        .font(Theme.caption)
                                        .foregroundStyle(Theme.ink3)
                                        .monospacedDigit()
                                }
                                .padding(.horizontal, 12)
                            }
                        } else {
                            StateView(symbol: "eye", title: L("正在准备预览…"))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background(Theme.dataSurface)
                    Rule()
                    metadataStrip(node: node, entry: session.entry(id))
                    Rule()
                    HStack(spacing: 8) {
                        Button(L("快速查看")) {
                            if let file { QuickLookPanel.shared.show([file]) }
                        }
                        .disabled(file == nil)
                        Button(L("打开")) {
                            session.unpack([id], for: .open) { files in files.forEach { _ = NSWorkspace.shared.open($0) } }
                        }
                        Spacer(minLength: 8)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Theme.dataSurface)
                }
            } else {
                StateView(symbol: "eye", title: L("选择一个项目来预览"), subtitle: L("按空格键也可以用 Quick Look 预览"))
            }
        }
        .task(id: id) {
            guard let id else {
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

    /// Compact key metadata strip displayed below the previewed file.
    private func metadataStrip(node: EntryTree.Node, entry: Entry?) -> some View {
        let showPacked = entry.map { $0.packedSize > 0 && (!$0.isEncrypted || $0.packedSize != $0.size) } ?? false
        let hasFlags = entry.map { $0.isEncrypted || $0.encodingRepaired || $0.isUnsafe } ?? false
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                MetaItem(label: L("原大小"), value: Format.size(node.size))
                if let entry, showPacked {
                    MetaItem(label: L("压缩后"), value: Format.size(entry.packedSize))
                }
                Spacer(minLength: 0)
            }
            if node.modified != nil || hasFlags {
                HStack(spacing: 6) {
                    if node.modified != nil {
                        MetaItem(label: L("修改日期"), value: Format.date(node.modified))
                    }
                    Spacer(minLength: 4)
                    if let entry {
                        if entry.isEncrypted { Badge(L("已加密"), tone: .warn) }
                        if entry.encodingRepaired { Badge(L("文件名编码已修正"), tone: .info) }
                        if entry.isUnsafe { Badge(L("路径不安全"), tone: .risk) }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.dataSubtle)
    }

    private struct MetaItem: View {
        let label: String
        let value: String

        var body: some View {
            HStack(spacing: 4) {
                Text(label)
                    .font(Theme.micro)
                    .foregroundStyle(Theme.ink3)
                Text(value)
                    .font(Theme.micro.weight(.medium))
                    .foregroundStyle(Theme.ink2)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
    }

    /// A picture is given its own shape and starts at the top, named under
    /// itself, with the room the family's panels keep at their edges; anything
    /// else is shown the way Quick Look lays it out in the room there is.
    @ViewBuilder
    private func preview(_ file: URL) -> some View {
        Group {
            if let aspect {
                QuickLookPreview(url: file)
                    .aspectRatio(aspect, contentMode: .fit)
                    .id(file)
            } else {
                QuickLookPreview(url: file)
                    .id(file)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
    }

    /// Read from the header of the file: the picture itself is not decoded.
    private static func pixels(of url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Double,
              let height = properties[kCGImagePropertyPixelHeight] as? Double, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }
}

/// What the selection is, and what the archive is: the archive's figures in a
/// strip along the top, as the family shows figures, and the rest in rows.
struct InfoPane: View {
    let session: DocumentSession

    var body: some View {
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
                    Image(nsImage: Icons.icon(node.isDirectory ? "folder" : node.name.pathExtensionLowercased))
                        .resizable()
                        .frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(node.name)
                            .font(Theme.detailTitle)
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
                    Detail(L("内容"), value: L("%lld 个项目", session.tree?.fileCount(of: ids.first!) ?? 0))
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
                    .font(.system(size: 28))
                    .foregroundStyle(Theme.ink3)
                VStack(alignment: .leading, spacing: 6) {
                    Text(info.fileName)
                        .font(Theme.detailTitle)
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
            .padding(.top, 16)
            .padding(.bottom, 14)

            HStack(spacing: 0) {
                Stat(value: L("%lld", info.fileCount + info.directoryCount), label: L("项目"))
                Rule(vertical: true)
                Stat(value: Format.size(info.totalSize), label: L("解压后大小"))
                Rule(vertical: true)
                Stat(value: Format.size(info.version.size), label: L("压缩后大小"))
            }
            .background(Theme.dataSubtle)
            .overlay(alignment: .top) { Rule() }
            .overlay(alignment: .bottom) { Rule() }

            VStack(alignment: .leading, spacing: 0) {
                if let ratio = Format.ratio(info.version.size, info.totalSize) {
                    Detail(L("压缩比"), value: ratio)
                }
                Detail(L("项目"), value: L("%lld 个文件，%lld 个文件夹", info.fileCount, info.directoryCount))
                if info.unsafeCount > 0 { Detail(L("不安全的路径"), value: String(info.unsafeCount)) }
                if info.symlinkCount > 0 { Detail(L("符号链接"), value: String(info.symlinkCount)) }
                if let warning = info.warning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.ink3)
                        .padding(.vertical, 6)
                        .overlay(alignment: .bottom) { Rule() }
                }
                Detail(L("位置"), value: info.url.path, wide: true, last: true)
            }
            .padding(16)
        }
    }
}

/// One figure of what is open with its name under it: a cell of the strip
/// along the top of the panel.
private struct Stat: View {
    let value: String
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(.system(size: 17, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(Theme.caption)
                .foregroundStyle(Theme.ink3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

/// A thing named and its value, on one line, a line under each. A long value,
/// a path, has the line to itself under its name.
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
            .foregroundStyle(Theme.ink3)
            .frame(width: wide ? nil : 72, alignment: .leading)
    }

    private var figure: some View {
        Text(value)
            .textSelection(.enabled)
            .monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Quick Look's own view of a file, inside the window.
struct QuickLookPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        // Only an unknown style makes this fail.
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.autostarts = true
        view.shouldCloseWithWindow = true
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? URL) != url { view.previewItem = url as NSURL }
    }

    /// The room it is given. Asked on its own, it names a modest size: left to
    /// say what a picture would like, it asks for the picture's every pixel
    /// and the pane beside the list grows to make room for it.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: QLPreviewView, context: Context) -> CGSize {
        CGSize(width: proposal.width ?? 320, height: proposal.height ?? 240)
    }
}

/// The folder's pictures and video, as cards on the paper.
struct GalleryView: View {
    @Bindable var session: DocumentSession

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 230), spacing: 12)], spacing: 12) {
                ForEach(session.rows) { row in
                    GalleryCell(session: session, row: row)
                }
            }
            // The room under the last row of cards is part of what scrolls: the list of cards runs to the window's edge.
            .padding(2)
            .padding(.bottom, 10)
        }
    }
}

struct GalleryCell: View {
    let session: DocumentSession
    let row: Row
    @State private var thumbnail: NSImage?
    @State private var locked = false

    private var selected: Bool { session.selection.contains(row.id) }

    var body: some View {
        VStack(spacing: 7) {
            Group {
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                } else if locked {
                    Image(systemName: "lock.fill")
                        .font(.title)
                        .foregroundStyle(Theme.ink3)
                } else if row.isDirectory {
                    VStack(spacing: 4) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 44))
                            .foregroundStyle(.tint)
                        Text(row.size)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.ink3)
                            .monospacedDigit()
                    }
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .frame(height: 128)
            .frame(maxWidth: .infinity)
            .background(Theme.dataSubtle, in: .rect(cornerRadius: Theme.radiusSM))
            .clipShape(.rect(cornerRadius: Theme.radiusSM))
            Text(row.name)
                .font(Theme.caption)
                .foregroundStyle(selected ? Theme.ink : Theme.ink3)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity)
        }
        .padding(8)
        .background(selected ? Theme.rowSelected : Theme.dataSurface, in: .rect(cornerRadius: Theme.radiusMD))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusMD).strokeBorder(selected ? Theme.accent : Theme.line, lineWidth: selected ? 1.5 : 1))
        .contentShape(.rect(cornerRadius: Theme.radiusMD))
        .onTapGesture(count: 2) {
            if row.isDirectory {
                session.enter(row.id)
            } else {
                session.unpack([row.id], for: .open) { $0.forEach { _ = NSWorkspace.shared.open($0) } }
            }
        }
        .onTapGesture {
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            session.selection = flags.contains(.command)
                ? session.selection.symmetricDifference([row.id])
                : [row.id]
        }
        .task(id: row.id) {
            // A folder is shown as itself; only a file has a picture to wait for.
            guard !row.isDirectory else { return }
            do {
                thumbnail = try await Thumbnail.of(row.id, in: session)
            } catch ThumbnailFailure.locked {
                locked = true
            } catch {
                locked = false
            }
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

/// The request is configured once and never mutated; Quick Look supports cancellation
/// from another thread while a representation is being generated.
private final class ThumbnailRequest: @unchecked Sendable {
    let value: QLThumbnailGenerator.Request
    init(file: URL) {
        value = QLThumbnailGenerator.Request(fileAt: file, size: CGSize(width: 256, height: 256), scale: 2, representationTypes: [.thumbnail, .lowQualityThumbnail])
    }
}

@MainActor
enum Thumbnail {
    /// The picture Quick Look would show, small.
    static func of(_ id: Int, in session: DocumentSession) async throws -> NSImage? {
        let file: URL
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
