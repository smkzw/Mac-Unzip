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
    let session: DocumentSession
    @State private var pane = Pane.preview

    private enum Pane: Hashable { case preview, info }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer(minLength: 0)
                Segmented(selection: $pane, choices: [Pane.preview, .info], name: Self.name, height: 26) { pane in
                    Text(Self.name(pane))
                }
                Spacer(minLength: 0)
            }
            .frame(height: 38)
            .background(Theme.dataSurface)
            Rule()
            switch pane {
            case .preview:
                PreviewPane(session: session)
            case .info:
                InfoPane(session: session)
            }
        }
        .background(Theme.dataSurface)
    }

    private static func name(_ pane: Pane) -> String {
        pane == .preview ? L("预览") : L("信息")
    }
}

/// The selected file as Quick Look shows it.
struct PreviewPane: View {
    let session: DocumentSession
    @State private var file: URL?
    @State private var pixels: CGSize?
    private var aspect: Double? { pixels.flatMap { $0.height > 0 ? $0.width / $0.height : nil } }

    private var id: Int? { session.selection.count == 1 ? session.selection.first : nil }
    private var node: EntryTree.Node? { id.flatMap { session.tree?.node($0) } }

    var body: some View {
        Group {
            if let id, let node, !node.isDirectory, !node.isSymlink {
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
                            session.unpack([id], for: .open) { files in files.forEach { _ = NSWorkspace.shared.open($0) } }
                        }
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

/// Archive & selected item metadata pane.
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
                    Detail(L("内容"), value: L("%lld 项 · %@", session.tree?.fileCount(of: ids.first!) ?? 0, Format.size(node.size)))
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
            .frame(width: wide ? nil : 68, alignment: .leading)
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

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 152, maximum: 224), spacing: 12)], spacing: 12) {
                ForEach(session.rows) { row in
                    GalleryCell(session: session, row: row)
                }
            }
            .padding(14)
        }
        .background(Theme.dataSurface)
    }
}

struct GalleryCell: View {
    let session: DocumentSession
    let row: Row
    @State private var thumbnail: NSImage?
    @State private var locked = false
    @State private var hovering = false

    private var selected: Bool { session.selection.contains(row.id) }

    var body: some View {
        let outerShape = RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous)
        let innerShape = RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous)

        VStack(spacing: 7) {
            Color.clear
                .frame(height: 128)
                .frame(maxWidth: .infinity)
                .overlay {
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
                                .font(.system(size: 42))
                                .foregroundStyle(Theme.accent)
                            Text(row.size)
                                .font(Theme.micro)
                                .foregroundStyle(Theme.ink3)
                                .monospacedDigit()
                        }
                    } else {
                        ProgressView()
                            .controlSize(.small)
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
            GalleryDragSourceOverlay(session: session, row: row, thumbnail: thumbnail)
        }
        .task(id: row.id) {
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

/// AppKit bridge overlaid on each gallery cell giving Gallery full parity with Table:
/// single/multi/folder drag-out via `DragExportSession` / `EntryPromise`, `.pile` preview
/// with cobalt count badge, locked-archive unlock prompt, selection, double-click open, and context menu.
struct GalleryDragSourceOverlay: NSViewRepresentable {
    let session: DocumentSession
    let row: Row
    let thumbnail: NSImage?

    func makeNSView(context: Context) -> GalleryDragSourceView {
        GalleryDragSourceView()
    }

    func updateNSView(_ view: GalleryDragSourceView, context: Context) {
        view.session = session
        view.row = row
        view.thumbnail = thumbnail
    }
}

final class GalleryDragSourceView: NSView, NSDraggingSource {
    weak var session: DocumentSession?
    var row: Row?
    var thumbnail: NSImage?
    private var mouseDownEvent: NSEvent?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { nil }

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
        let menu = NSMenu()
        menu.addItem(withTitle: L("打开"), action: #selector(openAction), keyEquivalent: "").target = self
        if !row.isDirectory, !row.isSymlink {
            menu.addItem(withTitle: L("快速查看"), action: #selector(quickLookAction), keyEquivalent: " ").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: L("解压到…"), action: #selector(extractAction), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: L("拷贝项目名称"), action: #selector(copyNameAction), keyEquivalent: "").target = self
        return menu
    }

    @objc private func openAction() {
        guard let session, let row else { return }
        openRow(row, in: session)
    }

    @objc private func quickLookAction() {
        guard let session, let row else { return }
        session.unpack([row.id], for: .quickLook) { QuickLookPanel.shared.show($0) }
    }

    @objc private func extractAction() {
        session?.extractElsewhere()
    }

    @objc private func copyNameAction() {
        guard let row else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(row.name, forType: .string)
    }

    private func openRow(_ row: Row, in session: DocumentSession) {
        if row.isDirectory {
            session.enter(row.id)
        } else {
            session.unpack([row.id], for: .open) { $0.forEach { _ = NSWorkspace.shared.open($0) } }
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
