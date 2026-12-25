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
            let suffix = kind == "r" ? "rar" : "zip"
            let uppercase = url.pathExtension.first?.isUppercase == true
            let preferred = stem.appendingPathExtension(uppercase ? suffix.uppercased() : suffix)
            if isFile(preferred) { return preferred }
            first = stem.appendingPathExtension(uppercase ? suffix : suffix.uppercased())
        } else {
            return extensions.contains(ext) ? url : nil
        }
        return isFile(first) ? first : nil
    }

    private static func isFile(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
        return values?.isSymbolicLink == false && values?.isRegularFile == true
    }

    static func archives(in urls: [URL]) -> [URL] {
        classify(urls).archives
    }

    static func classify(_ urls: [URL]) -> (archives: [URL], files: [URL]) {
        var seen = Set<NSObject>()
        var archives = [URL]()
        var files = [URL]()
        for input in urls {
            guard let url = firstVolume(of: input) else { files.append(input); continue }
            // Different spellings and hard links can refer to the same first volume.
            let values = try? url.resourceValues(forKeys: [.fileResourceIdentifierKey])
            let key = values?.fileResourceIdentifier as? NSObject ?? url.standardizedFileURL as NSURL
            if seen.insert(key).inserted { archives.append(url) }
        }
        return (archives, files)
    }
}
