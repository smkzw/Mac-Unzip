import AppKit
import ArchiveKit
import UniformTypeIdentifiers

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

    private static let dates: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = false
        return formatter
    }()

    static func size(_ bytes: UInt64) -> String {
        cache.value("s:\(bytes):\(Locale.current.identifier)") { byteCounter.string(fromByteCount: Int64(clamping: bytes)) }
    }

    static func date(_ seconds: Int64?) -> String {
        guard let seconds else { return "—" }
        return cache.value("d:\(seconds):\(Locale.current.identifier):\(TimeZone.current.identifier)") { dates.string(from: Date(timeIntervalSince1970: TimeInterval(seconds))) }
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

    /// `key` is an extension, or "folder" / "alias" / "unsafe".
    static func icon(_ key: String) -> NSImage {
        lock.lock()
        if let cached = storage[key] {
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
        icon.size = NSSize(width: 20, height: 20)
        lock.lock()
        storage[key] = icon
        lock.unlock()
        return icon
    }
}

/// Every format the engine opens, by file extension.
enum ArchiveFileTypes {
    static let extensions: Set<String> = [
        "zip", "zipx", "7z", "rar", "tar", "gz", "gzip", "tgz", "bz2", "bzip2", "tbz", "tbz2", "xz", "txz",
        "zst", "zstd", "tzst", "dmg", "iso", "cab", "ar", "cpio", "lha", "lzh", "wim", "xar", "pkg", "jar", "001",
    ]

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

import SwiftUI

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
