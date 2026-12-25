import AppKit
import ArchiveKit
import SwiftUI
import UniformTypeIdentifiers

extension Notification.Name {
    static let macUnzipFocusSearch = Notification.Name("com.smkzw.MacUnzip.focusSearch")
    static let macUnzipRelayoutToolbar = Notification.Name("com.smkzw.MacUnzip.relayoutToolbar")
}

/// Worded text: `L("已解压 %lld 个项目", count)`. The Chinese is the key;
/// the string catalog holds the other languages.
func L(_ format: String, _ arguments: CVarArg...) -> String {
    let template = Bundle.main.localizedString(forKey: format, value: nil, table: nil)
    let text = String(format: template, locale: Locale.current, arguments: arguments)
    // Chinese, the key, has no plural to get wrong; the translations do. A count
    // of one loses the "s" the translation gave it ("1 items" reads wrong).
    guard template != format, text.contains("1 ") else { return text }
    return Wording.oneOfSomething.stringByReplacingMatches(
        in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "1 $1"
    )
}

private enum Wording {
    static let oneOfSomething = try! NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}.])1 (\\p{L}+)s(?![\\p{L}])")
}

private final class FormattedRows: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    func value(_ key: String, make: () -> String) -> String {
        lock.lock(); defer { lock.unlock() }
        if let found = values[key] { return found }
        let result = make()
        if values.count >= 4096 { values.removeAll(keepingCapacity: true) }
        values[key] = result
        return result
    }
}

enum Format {
    private static let cache = FormattedRows()
    // Formatters are thread-safe at run time; the type system does not know.
    nonisolated(unsafe) private static let byteCounter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter
    }()

    private static let decimalCounter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter
    }()

    private static let dates: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        formatter.doesRelativeDateFormatting = false
        return formatter
    }()

    static func size(_ bytes: UInt64) -> String {
        cache.value("s:\(bytes):\(Locale.current.identifier)") { byteCounter.string(fromByteCount: Int64(clamping: bytes)) }
    }

    static func date(_ seconds: Int64?) -> String {
        guard let seconds else { return "—" }
        return cache.value("d:\(seconds):\(Locale.current.identifier):\(TimeZone.current.identifier)") {
            dates.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
        }
    }

    static func kind(isDirectory: Bool, isSymlink: Bool, ext: String) -> String {
        if isDirectory { return L("文件夹") }
        if isSymlink { return L("链接") }
        let key = ext.isEmpty ? "_empty" : ext
        return cache.value("k:\(key):\(Locale.current.identifier)") {
            switch ext.lowercased() {
            case "doc", "docx": return L("Word 文稿")
            case "xls", "xlsx": return L("Excel 表格")
            case "ppt", "pptx": return L("PowerPoint 演示文稿")
            case "pdf": return L("PDF 文稿")
            case "md", "markdown": return L("Markdown 文档")
            case "zip": return L("ZIP 压缩包")
            case "7z": return L("7z 压缩包")
            case "rar": return L("RAR 压缩包")
            case "tar": return L("TAR 归档")
            default: break
            }
            if !ext.isEmpty, let description = UTType(filenameExtension: ext)?.localizedDescription, !description.isEmpty {
                return description
            }
            return L("文稿")
        }
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        "\(size(UInt64(max(0, bytesPerSecond.rounded()))))/s"
    }

    static func eta(_ seconds: Double) -> String {
        let rounded = max(1, Int(seconds.rounded(.up)))
        if rounded < 60 { return L("约 %lld 秒", rounded) }
        let minutes = rounded / 60
        let rest = rounded % 60
        if minutes < 60 {
            return rest == 0 ? L("约 %lld 分钟", minutes) : L("约 %lld 分 %lld 秒", minutes, rest)
        }
        return L("约 %lld 小时", (minutes + 30) / 60)
    }

    static func groupedInt(_ value: Int) -> String {
        decimalCounter.string(from: NSNumber(value: value)) ?? String(value)
    }

    static func groupedUInt64(_ value: UInt64) -> String {
        decimalCounter.string(from: NSNumber(value: value)) ?? String(value)
    }

    /// Higher-precision size string (2 decimals for >= 1 KB) so near-equal file sizes are distinguishable.
    static func detailedSize(_ bytes: UInt64) -> String {
        if bytes < 1_000 { return L("%@ 字节", groupedUInt64(bytes)) }
        if bytes < 1_000_000 { return String(format: "%.2f KB", Double(bytes) / 1_000) }
        if bytes < 1_000_000_000 { return String(format: "%.2f MB", Double(bytes) / 1_000_000) }
        return String(format: "%.2f GB", Double(bytes) / 1_000_000_000)
    }

    static func abbreviatedPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    /// A ratio of two sizes as text: "63%".
    static func ratio(_ part: UInt64, _ whole: UInt64) -> String? {
        guard whole > 0 else { return nil }
        return "\(Int((Double(part) / Double(whole) * 100).rounded()))%"
    }
}

extension String {
    /// A key that sorts the way people read names: case aside, numbers by
    /// value (`file2` before `file10`). Byte order does the rest, which keeps
    /// a folder of 100,000 names a few milliseconds of work.
    var nameSortKey: [UInt8] {
        var key: [UInt8] = []
        key.reserveCapacity(utf8.count + 8)
        var digits: [UInt8] = []
        func flush() {
            guard !digits.isEmpty else { return }
            // The length goes first: a longer run of digits is a larger number.
            key.append(UInt8(clamping: digits.count))
            key.append(contentsOf: digits)
            digits.removeAll(keepingCapacity: true)
        }
        for byte in lowercased().precomposedStringWithCanonicalMapping.utf8 {
            if byte >= 48, byte <= 57 {
                digits.append(byte)
            } else {
                flush()
                key.append(byte)
            }
        }
        flush()
        return key
    }

    /// The part after the last dot, lowercased; empty for none.
    var pathExtensionLowercased: String {
        let lowercased = lowercased()
        guard let dot = lastIndex(of: "."), dot != startIndex, dot != index(before: endIndex) else { return "" }
        return String(lowercased[lowercased.index(after: dot)...])
    }
}

/// File icons as the Finder draws them, one per kind of file.
enum Icons {
    nonisolated(unsafe) private static var storage: [String: NSImage] = [:]
    private static let lock = NSLock()

    /// The app's own icon, read from the bundle. The system answers with the
    /// icon it saw first for an app's path, which after an update is the old one.
    @MainActor static let appIcon: NSImage =
        Bundle.main.url(forResource: "AppIcon", withExtension: "icns").flatMap { NSImage(contentsOf: $0) } ?? NSApp.applicationIconImage

    /// Actual Finder icon for a path on disk (correctly shows folder icons).
    static func fileIcon(at url: URL) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 22, height: 22)
        return icon
    }

    /// True when the icon falls back to the generic white document (`.data`) artwork.
    static func usesGenericDocumentIcon(_ key: String) -> Bool {
        if key == "folder" || key == "alias" || key == "unsafe" { return false }
        if key.isEmpty { return true }
        guard let type = UTType(filenameExtension: key) else { return true }
        return type.isDynamic || type == .data
    }

    /// `key` is an extension, or "folder" / "alias" / "unsafe".
    static func icon(_ key: String, size: CGFloat = 20) -> NSImage {
        let cacheKey = "\(size):\(key)"
        lock.lock()
        if let cached = storage[cacheKey] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let icon: NSImage
        switch key {
        case "folder": icon = NSWorkspace.shared.icon(for: .folder)
        case "alias": icon = NSImage(systemSymbolName: "link", accessibilityDescription: nil) ?? NSWorkspace.shared.icon(for: .aliasFile)
        case "unsafe": icon = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil) ?? NSWorkspace.shared.icon(for: .data)
        default:
            if let type = UTType(filenameExtension: key) {
                icon = NSWorkspace.shared.icon(for: type)
            } else {
                icon = NSWorkspace.shared.icon(for: .data)
            }
        }
        let points = NSSize(width: size, height: size)
        let pixels = Int(ceil(size * 2))
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return icon }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        icon.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        bitmap.size = points
        let image = NSImage(size: points)
        image.addRepresentation(bitmap)
        image.isTemplate = icon.isTemplate
        lock.lock()
        storage[cacheKey] = image
        lock.unlock()
        return image
    }
}

/// Every format the engine opens, by file extension.
enum ArchiveFileTypes {
    static let extensions = ArchiveExtensions.supported

    static let contentTypes: [UTType] = {
        var types: [UTType] = [.zip, .gzip]
        for ext in ["tar", "7z", "rar", "zipx", "zst", "tgz", "bz2", "tbz2", "xz", "txz", "dmg", "iso", "cab", "xar", "jar", "001"] {
            if let type = UTType(filenameExtension: ext), !types.contains(type) { types.append(type) }
        }
        return types
    }()

    /// Readable short label for each default-app format chip.
    static func formatLabel(for type: UTType) -> String {
        if type == .zip { return "ZIP" }
        if type == .gzip { return "GZ" }
        switch type.preferredFilenameExtension?.lowercased() {
        case "tar": return "TAR"
        case "7z": return "7Z"
        case "rar": return "RAR"
        case "zipx": return "ZIPX"
        case "zst", "zstd": return "ZST"
        case "tgz": return "TAR.GZ"
        case "bz2", "bzip2": return "BZ2"
        case "tbz2", "tbz": return "TAR.BZ2"
        case "xz": return "XZ"
        case "txz": return "TAR.XZ"
        case "dmg": return "DMG"
        case "iso": return "ISO"
        case "cab": return "CAB"
        case "xar": return "XAR"
        case "jar": return "JAR"
        case "001": return L("分卷 (.001)")
        case let ext?: return ext.uppercased()
        case nil: return type.localizedDescription ?? type.identifier
        }
    }

    static func isArchive(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }

    static func isArchive(path: String) -> Bool {
        extensions.contains(path.pathExtensionLowercased)
    }
}

/// What the preview pane and the gallery can show a picture of.
enum Media {
    static let images: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "tif", "tiff", "bmp", "svg", "avif", "jxl", "psd", "ico", "icns"]
    static let videos: Set<String> = ["mp4", "mov", "m4v", "avi", "mkv", "webm"]

    static func isImage(_ path: String) -> Bool { images.contains(path.pathExtensionLowercased) }
    static func isVideo(_ path: String) -> Bool { videos.contains(path.pathExtensionLowercased) }
    static func isMedia(_ path: String) -> Bool { isImage(path) || isVideo(path) }
}

/// Files unpacked for a moment: a preview, something opened from the archive,
/// an archive inside an archive. They live in one folder per launch that is
/// gone when the app quits, and whatever an earlier launch left is swept first.
enum Scratch {
    static let root: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("MacUnzip-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)

    static func prepare() {
        let parent = root.deletingLastPathComponent()
        if let stale = try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) {
            for url in stale where url.lastPathComponent.hasPrefix("MacUnzip-") {
                guard let pid = Int32(url.lastPathComponent.dropFirst("MacUnzip-".count)),
                      kill(pid, 0) != 0, errno == ESRCH else { continue }
                try? FileManager.default.removeItem(at: url)
            }
        }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }

    static func purge() {
        try? FileManager.default.removeItem(at: root)
    }

    /// A place to unpack `name` into, under `group`, creating the folders on the way.
    static func file(_ name: String, under group: String) -> URL {
        let folder = root.appendingPathComponent(group, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(name)
    }
}

/// Room between a dialog's buttons. Not a `Spacer`: in a sheet the system
/// runs the buttons together and drops spacers between them. It takes the
/// width there is and no height of its own, so that a dialog given more
/// room than it needs is not pulled apart between its buttons.
struct Gap: View {
    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Small cooperative budget shared by preview and thumbnail extraction.
actor ScratchWork {
    private static let shared = ScratchWork()
    private var active = 0
    static func run(_ operation: @Sendable () async throws -> Void) async throws {
        try await shared.perform(operation)
    }
    private func perform(_ operation: @Sendable () async throws -> Void) async throws {
        while active >= 4 { try await Task.sleep(for: .milliseconds(10)) }
        try Task.checkCancellation()
        active += 1
        defer { active -= 1 }
        try await operation()
    }
}

/// Shared luminous amber pill count badge image used by both Table and Gallery drag sessions.
@MainActor
enum DragBadge {
    static func badgeImage(count: Int) -> NSImage {
        let text = Format.groupedInt(count) as NSString
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: Theme.ns("inkOnAccent"),
        ]
        let textSize = text.size(withAttributes: attrs)
        let diameter = max(22, ceil(textSize.width) + 12)
        let height: CGFloat = 22
        let size = NSSize(width: diameter, height: height)
        let image = NSImage(size: size, flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect, xRadius: height / 2, yRadius: height / 2)
            Theme.ns("accent").setFill()
            path.fill()
            Theme.ns("inkOnAccent").withAlphaComponent(0.28).setStroke()
            path.lineWidth = 1
            path.stroke()
            let origin = NSPoint(
                x: (rect.width - textSize.width) / 2,
                y: (rect.height - textSize.height) / 2
            )
            text.draw(at: origin, withAttributes: attrs)
            return true
        }
        return image
    }
}
