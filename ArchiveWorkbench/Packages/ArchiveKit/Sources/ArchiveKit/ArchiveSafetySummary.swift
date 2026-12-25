/// Paths have already been normalized by the listing reader.
public enum SystemJunkFilter {
    static func isSidecarName(_ name: some StringProtocol) -> Bool {
        name.hasPrefix("._") && name.count > 2
    }

    public static func matches(_ entry: Entry) -> Bool {
        if entry.path.split(separator: "/").contains("__MACOSX") { return true }
        guard !entry.isDirectory else { return false }
        let name = entry.name
        if name == ".DS_Store" || isSidecarName(name) { return true }
        switch name.lowercased() {
        case "thumbs.db", "desktop.ini": return true
        default: return false
        }
    }
}

public struct ArchiveSafetySummary: Equatable, Sendable {
    public let totalEntries: Int
    public private(set) var fileCount = 0
    public private(set) var folderCount = 0
    public private(set) var nestedArchiveCount = 0
    public private(set) var systemJunkCount = 0
    public private(set) var unsafePathCount = 0
    public private(set) var symlinkCount = 0

    private static let extensions: Set<String> = [
        "zip", "7z", "rar", "tar", "tgz", "tbz2", "txz", "tzst",
        "gz", "bz2", "xz", "zst", "cab", "iso", "dmg",
    ]

    public init(entries: [Entry]) {
        totalEntries = entries.count
        for entry in entries {
            if entry.isDirectory { folderCount += 1 }
            else if !entry.isSymlink {
                fileCount += 1
                if Self.extensions.contains(entry.fileExtension) { nestedArchiveCount += 1 }
            }
            if entry.isSymlink { symlinkCount += 1 }
            if entry.isUnsafe { unsafePathCount += 1 }
            if SystemJunkFilter.matches(entry) { systemJunkCount += 1 }
        }
    }
}
