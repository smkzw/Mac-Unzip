import Foundation

enum ArchiveExtensions {
    nonisolated static let supported: Set<String> = [
        "zip", "zipx", "7z", "rar", "tar", "gz", "gzip", "tgz", "bz2", "bzip2", "tbz", "tbz2", "xz", "txz",
        "zst", "zstd", "tzst", "dmg", "iso", "cab", "ar", "cpio", "lha", "lzh", "wim", "xar", "pkg", "jar", "001",
    ]
}

enum ArchiveFileTypes {
    static let extensions = ArchiveExtensions.supported

    static func isArchiveFile(_ url: URL) -> Bool {
        firstVolume(of: url) != nil
    }

    /// Recognize secondary parts only when their actual first file exists.
    static func firstVolume(of url: URL) -> URL? {
        guard url.isFileURL, isFile(url) else { return nil }
        let ext = url.pathExtension.lowercased()
        let stem = url.deletingPathExtension()
        let first: URL
        if ext.count == 3, let n = Int(ext), n > 1 {
            first = stem.appendingPathExtension("001")
        } else if ext == "rar", stem.pathExtension.lowercased().hasPrefix("part"),
                  let n = Int(stem.pathExtension.dropFirst(4)), n > 1 {
            let part = stem.pathExtension
            first = stem.deletingPathExtension().appendingPathExtension(
                String(part.prefix(4)) + String(repeating: "0", count: part.count - 5) + "1"
            ).appendingPathExtension(url.pathExtension)
        } else if ext.count == 3, let kind = ext.first, "rz".contains(kind), Int(ext.dropFirst()) != nil {
            first = stem.appendingPathExtension(kind == "r" ? "rar" : "zip")
        } else {
            return extensions.contains(ext) ? url : nil
        }
        return isFile(first) ? first : nil
    }

    private static func isFile(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
        return values?.isDirectory == false && values?.isRegularFile == true
    }

    static func archives(in urls: [URL]) -> [URL] {
        var seen = Set<URL>()
        return urls.compactMap(firstVolume).filter { seen.insert($0).inserted }
    }
}
