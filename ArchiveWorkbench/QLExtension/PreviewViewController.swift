import AppKit
import ArchiveKit
import QuickLookUI
import UniformTypeIdentifiers

/// The extension ships no string table: it picks its two languages by preference.
func L(_ chinese: String, _ english: String) -> String {
    Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true ? chinese : english
}

private func size(_ bytes: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
}

/// "1 file", "2 files": the English page should not say "1 items".
private func counted(_ count: Int, _ noun: String) -> String {
    "\(count) \(noun)\(count == 1 ? "" : "s")"
}

/// Quick Look for an archive: what it is, and the top of what is in it. Only
/// what the engine reads without the 7-Zip tool is listed here (ZIP, the tar
/// family, lone compressed streams): an extension carries no helper.
final class PreviewViewController: NSViewController, QLPreviewingController {
    private var loadingTask: Task<Void, Never>?
    private var requestGeneration = 0
    private let scrollView = NSScrollView()
    private let textView = NSTextView()

    init() {
        super.init(nibName: nil, bundle: nil)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 28, height: 24)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    }

    required init?(coder: NSCoder) { nil }

    private func show(_ content: NSAttributedString) {
        textView.textStorage?.setAttributedString(content)
        textView.scrollToBeginningOfDocument(nil)
    }

    override func loadView() {
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = textView
        view = scrollView
    }

    nonisolated func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping @Sendable (Error?) -> Void) {
        Task { @MainActor [weak self] in
            guard let self else { handler(CancellationError()); return }
            self.loadingTask?.cancel()
            self.requestGeneration += 1
            let generation = self.requestGeneration
            self.loadingTask = Task { [weak self] in
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                let worker = Task.detached(priority: .userInitiated) { await PreviewPage.read(url) }
                let page = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                guard let self, !Task.isCancelled, self.requestGeneration == generation else {
                    handler(CancellationError())
                    return
                }
                self.show(page.attributed())
                handler(nil)
            }
        }
    }
}

/// The facts of one archive, as far as they could be read.
struct PreviewPage: Sendable {
    struct Line: Sendable {
        let name: String
        let detail: String
        let isDirectory: Bool
        let depth: Int
    }

    let fileName: String
    let headline: String
    let lines: [Line]
    let footnote: String
    /// How many entries were left out.
    let hidden: Int

    static let shown = 80

    static func read(_ url: URL) async -> PreviewPage {
        let fileName = url.lastPathComponent
        let bytes = (try? FileVersion(url).size) ?? 0
        var configuration = EngineConfiguration.ephemeral
        configuration.allowsExternalTools = false
        let engine = ArchiveEngine(configuration: configuration)
        do {
            let archive = try await engine.open(url)
            let info = archive.info
            // Finder's `__MACOSX` tree is tags and icons, not something to list.
            // RAR can list children before their parent. Sort path components
            // before taking the preview prefix so each subtree stays together.
            let content = info.entries.filter { !$0.isFinderMetadata }
            let paths = content.map { $0.path.split(separator: "/", omittingEmptySubsequences: false) }
            let order = paths.indices.sorted { paths[$0].lexicographicallyPrecedes(paths[$1]) }
            let lines: [Line] = order.prefix(shown).map { index in
                let entry = content[index]
                let depth = paths[index].count - 1
                let detail = entry.isDirectory ? "" : (entry.isSymlink ? L("链接", "link") : size(entry.size))
                return Line(name: entry.name, detail: detail, isDirectory: entry.isDirectory, depth: depth)
            }
            var footnote = ""
            if content.count > shown {
                footnote = L("…… 还有 \(content.count - shown) 个项目。", "… \(counted(content.count - shown, "more item")).")
            }
            if let warning = info.warning {
                footnote += (footnote.isEmpty ? "" : "\n") + warning
            }
            // A link is neither a file nor a folder to the person counting.
            let files = content.filter { !$0.isDirectory && !$0.isSymlink }
            let folders = content.filter(\.isDirectory).count
            let bytesInside = files.reduce(UInt64(0)) { $0 &+ $1.size }
            var headline = "\(info.formatName) · \(size(bytes))"
            if bytesInside > 0 { headline += " → \(size(bytesInside))" }
            headline += folders > 0
                ? L(" · \(files.count) 个文件，\(folders) 个文件夹", " · \(counted(files.count, "file")), \(counted(folders, "folder"))")
                : L(" · \(files.count) 个项目", " · \(counted(files.count, "item"))")
            if info.needsPassword { headline += L(" · 已加密", " · encrypted") }
            return PreviewPage(
                fileName: fileName, headline: headline, lines: lines, footnote: footnote + (footnote.isEmpty ? "" : "\n") + L("用 Mac 解霸 打开可以查看、预览和解压全部内容。", "Open with MacUnzip to browse, preview and extract everything."),
                hidden: max(0, content.count - shown)
            )
        } catch {
            return PreviewPage(
                fileName: fileName, headline: L("压缩包", "Archive") + " · " + size(bytes), lines: [],
                footnote: L("这个格式或这个压缩包需要 Mac 解霸 应用来查看。", "This archive needs the MacUnzip app to be viewed."), hidden: 0
            )
        }
    }

    func attributed() -> NSAttributedString {
        let text = NSMutableAttributedString()
        let width: CGFloat = 560
        text.append(NSAttributedString(string: fileName + "\n", attributes: [
            .font: NSFont.systemFont(ofSize: 23, weight: .bold), .foregroundColor: NSColor.labelColor,
        ]))
        text.append(NSAttributedString(string: headline + "\n\n", attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: NSMutableParagraphStyle(),
        ]))

        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: width)]
        paragraph.lineBreakMode = .byTruncatingMiddle
        paragraph.paragraphSpacing = 4
        let regular: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]
        let strong: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.labelColor]
        let faded = [NSAttributedString.Key: Any](dictionaryLiteral: (NSAttributedString.Key.foregroundColor, NSColor.secondaryLabelColor))

        if !lines.isEmpty {
            let heading = NSMutableParagraphStyle()
            heading.paragraphSpacingBefore = 4
            heading.paragraphSpacing = 10
            text.append(NSAttributedString(string: L("内容", "Contents") + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: heading,
            ]))
        }
        for line in lines {
            let record = NSMutableAttributedString(string: String(repeating: "     ", count: min(line.depth, 3)))
            let icon = line.isDirectory ? NSWorkspace.shared.icon(for: .folder)
                : NSWorkspace.shared.icon(for: UTType(filenameExtension: (line.name as NSString).pathExtension) ?? .data)
            icon.size = NSSize(width: 17, height: 17)
            let attachment = NSTextAttachment()
            attachment.image = icon
            record.append(NSAttributedString(attachment: attachment))
            record.append(NSAttributedString(string: " " + line.name, attributes: line.isDirectory ? strong : regular))
            record.append(NSAttributedString(string: "\t" + line.detail + "\n", attributes: faded))
            record.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: record.length))
            text.append(record)
        }
        if !footnote.isEmpty {
            let note = NSMutableParagraphStyle()
            note.paragraphSpacingBefore = 12
            text.append(NSAttributedString(string: footnote, attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: note,
            ]))
        }
        return text
    }
}
