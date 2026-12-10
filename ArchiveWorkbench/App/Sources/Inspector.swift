import AppKit
import ArchiveKit
import ImageIO
import QuickLook
import QuickLookThumbnailing
import QuickLookUI
import SwiftUI

/// The panel on the right: what the selected item looks like, or what it is.
struct InspectorPane: View {
    let session: DocumentSession
    @State private var pane = Pane.preview

    private enum Pane: Hashable { case preview, info }

    var body: some View {
        @Bindable var session = session
        VStack(spacing: 0) {
            Picker(L("面板"), selection: $pane) {
                Text(L("预览")).tag(Pane.preview)
                Text(L("信息")).tag(Pane.info)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .frame(maxWidth: .infinity)
            .padding(10)
            Divider()
            switch pane {
            case .preview:
                PreviewPane(session: session)
            case .info:
                InfoPane(session: session)
            }
        }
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
                    VStack(spacing: 10) {
                        if let file {
                            preview(file)
                            if let pixels {
                                Text(node.name)
                                    .font(.headline)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .textSelection(.enabled)
                                Text(L("%lld × %lld 像素", Int(pixels.width), Int(pixels.height)))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        } else {
                            StateView(symbol: "eye", title: L("正在准备预览…"))
                        }
                    }
                    .padding(.top, pixels == nil ? 0 : 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    Divider()
                    HStack(spacing: 14) {
                        Button(L("快速查看")) {
                            if let file { QuickLookPanel.shared.show([file]) }
                        }
                        .disabled(file == nil)
                        Button(L("打开")) {
                            session.unpack([id], for: .open) { files in files.forEach { _ = NSWorkspace.shared.open($0) } }
                        }
                        Spacer()
                        Text(Format.size(node.size))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .padding(10)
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

    /// A picture is given its own shape and starts at the top, named under
    /// itself; anything else is shown the way Quick Look lays it out in the
    /// room there is.
    @ViewBuilder
    private func preview(_ file: URL) -> some View {
        if let aspect {
            QuickLookPreview(url: file)
                .aspectRatio(aspect, contentMode: .fit)
                .id(file)
        } else {
            QuickLookPreview(url: file)
                .id(file)
        }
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

/// What the selection is, and what the archive is.
struct InfoPane: View {
    let session: DocumentSession

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let info = session.info { archive(info) }
                Divider()
                selection
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .id(session.selection)
    }

    @ViewBuilder
    private var selection: some View {
        let ids = session.selection
        if ids.isEmpty {
            Text(L("没有选择项目"))
                .font(.callout)
                .foregroundStyle(.secondary)
        } else if ids.count == 1, let node = session.tree?.node(ids.first!) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(nsImage: Icons.icon(node.isDirectory ? "folder" : node.name.pathExtensionLowercased))
                        .resizable()
                        .frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(node.name)
                            .font(.headline)
                            .textSelection(.enabled)
                        Text(L("所选项目"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Detail(label: L("位置"), value: node.path)
                if !node.isDirectory {
                    Detail(label: L("大小"), value: node.isSymlink ? L("链接") : Format.size(node.size))
                    if let entry = session.entry(ids.first!), entry.packedSize > 0, !entry.isEncrypted || entry.packedSize != entry.size {
                        Detail(label: L("压缩后"), value: Format.size(entry.packedSize))
                    }
                    Detail(label: L("种类"), value: kind(of: node))
                } else {
                    Detail(label: L("内容"), value: L("%lld 个项目", node.children.isEmpty ? 0 : session.tree?.descendants(of: ids.first!).count ?? 0))
                }
                Detail(label: L("修改日期"), value: Format.date(node.modified))
                if let entry = session.entry(ids.first!) {
                    HStack(spacing: 6) {
                        if entry.isEncrypted { Badge(L("已加密")) }
                        if entry.encodingRepaired { Badge(L("文件名编码已修正")) }
                        if entry.isUnsafe { Badge(L("路径不安全")) }
                    }
                }
            }
        } else {
            Detail(label: L("所选项目"), value: L("%lld 个", ids.count))
            Detail(label: L("大小"), value: Format.size(ids.reduce(0) { $0 + (session.tree?.node($1)?.size ?? 0) }))
        }
    }

    private func kind(of node: EntryTree.Node) -> String {
        if node.isSymlink { return L("链接") }
        let ext = node.name.pathExtensionLowercased
        return UTType(filenameExtension: ext)?.localizedDescription ?? L("项目")
    }

    private func archive(_ info: ArchiveInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "doc.zipper")
                    .font(.system(size: 30))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(info.fileName)
                        .font(.headline)
                        .textSelection(.enabled)
                    HStack(spacing: 6) {
                        Text(info.formatName)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.fill.quaternary, in: .capsule)
                            .font(.caption.weight(.semibold))
                        if info.needsPassword { Image(systemName: "lock.fill").foregroundStyle(.secondary) }
                        if info.isSolid { Text(L("固实")).font(.caption).foregroundStyle(.secondary) }
                        if info.volumeCount > 1 { Text(L("%lld 个分卷", info.volumeCount)).font(.caption).foregroundStyle(.secondary) }
                        if session.isNested { Text(L("嵌套")).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            Detail(label: L("项目"), value: L("%lld 个文件，%lld 个文件夹", info.fileCount, info.directoryCount))
            Detail(label: L("解压后大小"), value: Format.size(info.totalSize))
            Detail(label: L("压缩后大小"), value: Format.size(info.version.size))
            if let ratio = Format.ratio(info.version.size, info.totalSize) {
                Detail(label: L("压缩比"), value: ratio)
            }
            if info.unsafeCount > 0 { Detail(label: L("不安全的路径"), value: String(info.unsafeCount)) }
            if info.symlinkCount > 0 { Detail(label: L("符号链接"), value: String(info.symlinkCount)) }
            if let warning = info.warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
            Detail(label: L("位置"), value: info.url.path)
        }
    }
}

/// A small label, as in "encrypted" or "repaired".
struct Badge: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.caption)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(.fill.quaternary, in: .capsule)
    }
}

private struct Detail: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout)
                .textSelection(.enabled)
                .monospacedDigit()
        }
    }
}

/// The folder's pictures and video, as thumbnails.
struct GalleryView: View {
    @Bindable var session: DocumentSession

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 230), spacing: 12)], spacing: 12) {
                ForEach(session.rows) { row in
                    GalleryCell(session: session, row: row)
                }
            }
            .padding(16)
        }
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.35))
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
                        .foregroundStyle(.secondary)
                } else if row.isDirectory {
                    VStack(spacing: 4) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 44))
                            .foregroundStyle(.tint)
                        Text(row.size)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .frame(height: 128)
            .frame(maxWidth: .infinity)
            .background(.fill.quaternary, in: .rect(cornerRadius: 10))
            .clipShape(.rect(cornerRadius: 10))
            Text(row.name)
                .font(.caption)
                .foregroundStyle(selected ? Color.primary : Color.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity)
        }
        .padding(8)
        .background(selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.035), in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? Color.accentColor : Color.clear, lineWidth: 2))
        .contentShape(.rect(cornerRadius: 12))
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
            } catch ArchiveError.passwordRequired, ArchiveError.wrongPassword {
                locked = true
            } catch {
                locked = true
            }
        }
    }
}

enum Thumbnail {
    /// The picture Quick Look would show, small.
    static func of(_ id: Int, in session: DocumentSession) async throws -> NSImage? {
        let file = try await session.scratchFile(for: id)
        let request = QLThumbnailGenerator.Request(
            fileAt: file, size: CGSize(width: 256, height: 256), scale: 2, representationTypes: [.thumbnail, .lowQualityThumbnail]
        )
        guard let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else {
            throw ArchiveError.corrupted("no thumbnail")
        }
        return representation.nsImage
    }
}
