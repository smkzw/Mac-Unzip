import Foundation

// MARK: - Formats

public enum ArchiveFormat: Hashable, Sendable, Codable {
    case zip, sevenZip, rar, tar, gzip, bzip2, xz, zstandard, dmg, iso
    /// Anything 7-Zip can read that has no dedicated case (CAB, WIM, VHD, XAR, …).
    case other(String)

    /// Short badge shown in the UI: "ZIP", "7Z", "RAR5", "CAB"…
    public var displayName: String {
        switch self {
        case .zip: "ZIP"
        case .sevenZip: "7Z"
        case .rar: "RAR"
        case .tar: "TAR"
        case .gzip: "GZIP"
        case .bzip2: "BZIP2"
        case .xz: "XZ"
        case .zstandard: "ZSTD"
        case .dmg: "DMG"
        case .iso: "ISO"
        case let .other(name): name.uppercased()
        }
    }

    /// Formats whose entries can be added, removed and renamed in place.
    public var isEditable: Bool { self == .zip || self == .sevenZip }
}

// MARK: - Entries

/// One archive member. `id` is the member's ordinal in archive order, which is
/// stable for the same file: reopening (with or without a password, or from the
/// index cache) yields the same ids, so selection survives an unlock.
public struct Entry: Hashable, Sendable, Identifiable, Codable {
    public let id: Int
    /// Name exactly as stored (used when addressing the entry in external tools).
    public let rawName: [UInt8]
    /// Decoded, normalized display path without a trailing slash.
    public let path: String
    public let isDirectory: Bool
    public let isSymlink: Bool
    public let isEncrypted: Bool
    /// The name was stored in a legacy CJK encoding and auto-repaired.
    public let encodingRepaired: Bool
    /// Fails the path policy (`..`, control characters…); never materialized.
    public let isUnsafe: Bool
    /// Number of path components: 1 for a top-level item.
    public let depth: UInt16
    public let size: UInt64
    public let packedSize: UInt64
    /// Modification time, Unix seconds.
    public let modified: Int64?
    /// Symlink target as stored (tar, 7z, RAR); ZIP stores it as the file content.
    public let linkTarget: String?

    public var name: String { path.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? path }
    public var fileExtension: String {
        let n = name
        guard let dot = n.lastIndex(of: "."), dot != n.startIndex, dot != n.index(before: n.endIndex) else { return "" }
        return String(n[n.index(after: dot)...]).lowercased()
    }
    public var parentPath: String? {
        guard let slash = path.lastIndex(of: "/") else { return nil }
        return String(path[..<slash])
    }
    /// True for regular files that can be previewed, dragged out or extracted.
    public var isRegularFile: Bool { !isDirectory && !isSymlink && !isUnsafe }

    /// A symlink whose target, resolved from the link's own folder, stays inside
    /// the extraction. Links to absolute paths or through `..` past the root are
    /// never materialized.
    public func hasInternalLinkTarget(_ target: String) -> Bool {
        Self.linkStaysInside(path, target: target)
    }

    public static func linkStaysInside(_ path: String, target: String) -> Bool {
        guard !target.isEmpty, !target.hasPrefix("/"), !target.contains("\0") else { return false }
        var depth = path.split(separator: "/", omittingEmptySubsequences: false).count - 1
        for part in target.split(separator: "/") {
            if part == "." { continue }
            if part == ".." {
                depth -= 1
                if depth < 0 { return false }
            } else {
                depth += 1
            }
        }
        return true
    }

    /// Finder's AppleDouble sidecar (`__MACOSX/._Name`, `__MACOSX/Dir/._name` or `dir/._name`).
    public var isMacMetadataSidecar: Bool {
        guard let last = path.split(separator: "/").last else { return false }
        return SystemJunkFilter.isSidecarName(last)
    }

    /// Finder's metadata as an archive holds it: a sidecar, or the `__MACOSX`
    /// tree the sidecars sit in. Not content, to someone looking in.
    public var isFinderMetadata: Bool {
        isMacMetadataSidecar || path == "__MACOSX" || path.hasPrefix("__MACOSX/")
    }

    /// The file a sidecar describes; it holds the tags, icon and attributes of that file.
    public var macMetadataTarget: String? {
        guard isMacMetadataSidecar else { return nil }
        var components = path.split(separator: "/").map(String.init)
        let index = components.count - 1
        components[index] = String(components[index].dropFirst(2))
        if components.first == "__MACOSX" { components.removeFirst() }
        return components.joined(separator: "/")
    }
}

/// Identity of a file on disk: cheap to read and enough to trust a cached listing.
public struct FileVersion: Hashable, Sendable, Codable {
    public let size: UInt64
    public let mtimeSeconds: Int64
    public let device: Int32
    public let inode: UInt64
    /// Distinguishes a file rewritten within the same second as its predecessor.
    public let mtimeNanoseconds: Int64

    public init(size: UInt64, mtimeSeconds: Int64, inode: UInt64, mtimeNanoseconds: Int64 = 0, device: Int32 = 0) {
        self.size = size
        self.mtimeSeconds = mtimeSeconds
        self.inode = inode
        self.device = device
        self.mtimeNanoseconds = mtimeNanoseconds
    }

    public init(_ url: URL) throws {
        var st = stat()
        let rc = url.withUnsafeFileSystemRepresentation { path in
            path.map { stat($0, &st) } ?? -1
        }
        guard rc == 0 else {
            if errno == ENOENT { throw ArchiveError.io("file not found") }
            throw ArchiveError.io("stat \(url.lastPathComponent)")
        }
        self.init(st)
    }

    init(_ st: stat) {
        self.init(
            size: UInt64(max(0, st.st_size)), mtimeSeconds: Int64(st.st_mtimespec.tv_sec),
            inode: UInt64(st.st_ino), mtimeNanoseconds: Int64(st.st_mtimespec.tv_nsec), device: st.st_dev
        )
    }
}

// MARK: - Archive

public struct ArchiveInfo: Sendable, Hashable {
    public let url: URL
    public let version: FileVersion
    public let format: ArchiveFormat
    public let formatName: String
    public let entries: [Entry]
    public let totalSize: UInt64
    public let fileCount: Int
    public let directoryCount: Int
    public let encryptedCount: Int
    public let unsafeCount: Int
    public let symlinkCount: Int
    public let repairedNameCount: Int
    private let uniquePaths: Bool
    /// Deepest path in the archive, in components.
    public let maximumDepth: Int
    /// Physical bytes of the full set. The version identifies the opened file only.
    public let compressedSize: UInt64
    public let volumeCount: Int
    public let isSolid: Bool
    /// The listing itself needed a password (7z with encrypted file names).
    public let hasEncryptedHeaders: Bool
    public var fromCache: Bool = false
    /// Non-fatal damage noticed while listing (incomplete download, trailing junk…).
    public var warning: String? = nil

    public init(
        url: URL, version: FileVersion, format: ArchiveFormat, formatName: String,
        entries: [Entry], volumeCount: Int = 1, isSolid: Bool = false, hasEncryptedHeaders: Bool = false,
        compressedSize: UInt64? = nil
    ) {
        self.url = url
        self.version = version
        self.format = format
        self.formatName = formatName
        self.entries = entries
        self.compressedSize = compressedSize ?? version.size
        self.volumeCount = volumeCount
        self.isSolid = isSolid
        self.hasEncryptedHeaders = hasEncryptedHeaders
        var total: UInt64 = 0
        var files = 0, dirs = 0, encrypted = 0, unsafe = 0, symlinks = 0, repaired = 0
        var deepest = 0
        for e in entries {
            if e.isDirectory {
                dirs += 1
            } else if !e.isSymlink {
                // A link is neither a file nor a folder to the person counting.
                files += 1
                total &+= e.size
            }
            deepest = max(deepest, Int(e.depth))
            if e.isEncrypted { encrypted += 1 }
            if e.isUnsafe { unsafe += 1 }
            if e.isSymlink { symlinks += 1 }
            if e.encodingRepaired { repaired += 1 }
        }
        self.totalSize = total
        self.fileCount = files
        self.directoryCount = dirs
        self.encryptedCount = encrypted
        self.unsafeCount = unsafe
        self.symlinkCount = symlinks
        self.repairedNameCount = repaired
        self.uniquePaths = !format.isEditable || Set(entries.map { $0.path.lowercased() }).count == entries.count
        self.maximumDepth = deepest
    }

    public var fileName: String { url.lastPathComponent }
    /// ZIP and 7z whose entries can all be addressed by stored name: no unsafe
    /// paths and no names that needed encoding repair.
    public var isEditable: Bool {
        warning == nil && unsafeCount == 0 && repairedNameCount == 0 && uniquePaths && replacementRestriction == nil
    }
    public var needsPassword: Bool { encryptedCount > 0 || hasEncryptedHeaders }
    /// Distinct top-level names that are real content: Finder sidecars
    /// (`__MACOSX`, `._name`) are metadata, not content.
    public var topLevelItems: [String] {
        topLevelItems(skippingSystemJunk: false, restoringMacMetadata: true)
    }

    public func topLevelItems(skippingSystemJunk skip: Bool, restoringMacMetadata restore: Bool = false) -> [String] {
        var items: Set<String> = []
        for entry in entries where !entry.isUnsafe {
            if skip ? SystemJunkFilter.matches(entry) : (restore && entry.isFinderMetadata) { continue }
            guard let slash = entry.path.firstIndex(of: "/") else {
                items.insert(entry.path)
                continue
            }
            items.insert(String(entry.path[..<slash]))
        }
        return items.sorted()
    }

    /// The single top-level item, when the archive holds exactly one.
    public var singleTopLevelItem: Entry? {
        guard topLevelItems.count == 1, let name = topLevelItems.first else { return nil }
        let children = entries.filter { $0.path == name || $0.path.hasPrefix(name + "/") }
        // A folder is implied by its children; it is one item only if it is stored itself.
        return children.first { $0.path == name } ?? children.first
    }
}

// MARK: - Extraction

public struct EntryProblem: Hashable, Sendable {
    public let path: String
    /// Technical description (`CRC Failed`, `unsupported compression method`…).
    public let reason: String
}

/// What one extraction produced.
public struct ExtractionReport: Hashable, Sendable {
    public var files = 0
    /// Files actually published, excluding conflicts explicitly skipped.
    public var publishedFiles = 0
    /// Regular files skipped by a conflict decision (including files under a skipped directory).
    public var skippedConflicts = 0
    public var skippedSystemJunkCount = 0
    public var bytes: UInt64 = 0
    /// Files renamed because they collided case-insensitively (`A.txt` + `a.txt`).
    public var renamed = 0
    /// Actual relative names for entries renamed inside staging.
    public internal(set) var renamedPaths: [Int: String] = [:]
    /// Symbolic links left out because they point outside the extraction.
    public var skippedLinks = 0
    /// Entries the path policy refuses to write (absolute paths, `..`…).
    public var skippedUnsafe = 0
    /// Finder sidecars (`__MACOSX`, `._`) whose tags, icons and attributes were
    /// applied to their files instead of being left behind as separate files.
    public var unpackedMetadata = 0
    public var problems: [EntryProblem] = []

    public init() {}

    /// No entry failed.
    public var isComplete: Bool { problems.isEmpty }
}

// MARK: - Errors

public enum ArchiveError: Error, Sendable, Equatable, CustomStringConvertible {
    case passwordRequired
    case wrongPassword
    case unsupportedEncryption
    case unsupportedMethod
    case corrupted(String)
    case missingVolume(String)
    case unsafePath(String)
    case resourceLimit(String)
    case unsupportedFormat
    /// The external 7-Zip engine is missing or failed validation.
    case engineUnavailable(String)
    case cancelled
    /// The disk, the volume or the process cannot continue (out of space, read-only…).
    case io(String)
    /// One entry could not be written (name too long, a file sits where a folder must go…).
    case entryFailed(String)
    case sourceChanged
    case outputExists
    case createRejected(String)
    case editRejected(String)

    public var description: String {
        switch self {
        case .passwordRequired: "passwordRequired"
        case .wrongPassword: "wrongPassword"
        case .unsupportedEncryption: "unsupportedEncryption"
        case .unsupportedMethod: "unsupportedMethod"
        case let .corrupted(d): "corrupted(\(d))"
        case let .missingVolume(v): "missingVolume(\(v))"
        case let .unsafePath(p): "unsafePath(\(p))"
        case let .resourceLimit(r): "resourceLimit(\(r))"
        case .unsupportedFormat: "unsupportedFormat"
        case let .engineUnavailable(r): "engineUnavailable(\(r))"
        case .cancelled: "cancelled"
        case let .io(r): "io(\(r))"
        case let .entryFailed(r): "entryFailed(\(r))"
        case .sourceChanged: "sourceChanged"
        case .outputExists: "outputExists"
        case let .createRejected(r): "createRejected(\(r))"
        case let .editRejected(r): "editRejected(\(r))"
        }
    }

    public var isPasswordError: Bool { self == .passwordRequired || self == .wrongPassword }
}

// MARK: - Progress

public struct Progress: Sendable, Equatable {
    public var currentEntryPath: String? = nil
    public var completedBytes: UInt64 = 0
    public var totalBytes: UInt64 = 0
    public var completedItems: Int = 0
    public var totalItems: Int = 0

    public init(completedBytes: UInt64 = 0, totalBytes: UInt64 = 0, completedItems: Int = 0, totalItems: Int = 0, currentEntryPath: String? = nil) {
        self.currentEntryPath = currentEntryPath
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
        self.completedItems = completedItems
        self.totalItems = totalItems
    }

    public var fraction: Double {
        if totalBytes > 0 { return min(1, Double(completedBytes) / Double(totalBytes)) }
        if totalItems > 0 { return min(1, Double(completedItems) / Double(totalItems)) }
        return 0
    }
}

public typealias ProgressHandler = @Sendable (Progress) -> Void
