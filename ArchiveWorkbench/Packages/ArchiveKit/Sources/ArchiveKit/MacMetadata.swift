import Foundation

/// Finder stores tags, icons and extended attributes in AppleDouble sidecars
/// (`__MACOSX`, `._name`). Like Archive Utility they are applied to the files
/// they describe instead of being left behind; anything that is not a valid
/// sidecar stays untouched.
enum MacMetadata {
    /// Unpacks every sidecar of the extraction under `root`. Returns how many were applied.
    static func unpack(in root: URL, entries: [Entry], quarantine: Data?) -> Int {
        var applied = 0
        var folders: Set<String> = []
        for entry in entries {
            if entry.isDirectory, entry.path == "__MACOSX" || entry.path.hasPrefix("__MACOSX/") {
                folders.insert(entry.path)
            }
            guard entry.isMacMetadataSidecar, !entry.isUnsafe, entry.isRegularFile,
                  let target = entry.macMetadataTarget, !target.isEmpty else { continue }
            // The folder a sidecar sits in is emptied with it, whether or not the archive lists it.
            var folder = entry.parentPath
            while let current = folder, current == "__MACOSX" || current.hasPrefix("__MACOSX/") {
                folders.insert(current)
                folder = current.parentPath
            }
            let sidecar = root.appendingPathComponent(entry.path).path
            let destination = root.appendingPathComponent(target).path
            var st = stat()
            let leaf = (target as NSString).lastPathComponent
            guard leaf != ".", leaf != "..",
                  lstat(destination, &st) == 0, st.st_mode & S_IFMT != S_IFLNK,
                  hasAppleDoubleMagic(sidecar) else { continue }
            guard copyfile(sidecar, destination, nil, copyfile_flags_t(COPYFILE_UNPACK)) == 0 else { continue }
            unlink(sidecar)
            // A sidecar is attacker-controlled: the quarantine of the download wins.
            if let quarantine { Quarantine.set(destination, quarantine) }
            applied += 1
        }
        for folder in folders.sorted(by: { $0.count > $1.count }) {
            // Darwin may remove an otherwise empty directory along with its ._ files.
            let directory = root.appendingPathComponent(folder)
            if (try? TreeWalk.children(in: directory).isEmpty) == true { _ = rmdir(directory.path) }
        }
        return applied
    }

    private static func hasAppleDoubleMagic(_ path: String) -> Bool {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var magic: UInt32 = 0
        return read(fd, &magic, 4) == 4 && magic.bigEndian == 0x00051607
    }
}

/// `com.apple.quarantine`, which Gatekeeper reads. Extracted files inherit the
/// record of the archive they came from, as they do with Archive Utility.
enum Quarantine {
    static let name = "com.apple.quarantine"

    static func value(of url: URL) -> Data? {
        let path = url.path
        let size = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0, size < 65_536 else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
        return read == size ? data : nil
    }

    /// Puts `value` on an open file or folder.
    static func tag(_ fd: Int32, _ value: Data) {
        value.withUnsafeBytes { buffer in
            _ = fsetxattr(fd, name, UnsafeMutableRawPointer(mutating: buffer.baseAddress), buffer.count, 0, 0)
        }
    }

    static func set(_ path: String, _ value: Data) {
        value.withUnsafeBytes { buffer in
            _ = setxattr(path, name, UnsafeMutableRawPointer(mutating: buffer.baseAddress), buffer.count, 0, XATTR_NOFOLLOW)
        }
    }

        /// Applies `value` to everything below `folder`. Symlinks are not followed.
    static func apply(_ value: Data, to folder: URL) async {
        let base = folder.standardizedFileURL.path
        let paths = TreeWalk.items(in: folder).map(\.path)
        await withTaskGroup(of: Void.self) { group in
            let cursor = WorkCursor()
            for _ in 0..<8 {
                group.addTask {
                    while !Task.isCancelled {
                        let index = cursor.next()
                        guard index < paths.count else { break }
                        set(base + "/" + paths[index], value)
                    }
                }
            }
        }
    }
}

/// Descriptor-relative directory traversal: never follows a symlink.
enum TreeWalk {
    /// Foundation may hide AppleDouble files even when hidden files are requested.
    static func children(in folder: URL) throws -> [URL] {
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ArchiveError.io("open directory") }
        guard let stream = fdopendir(fd) else { close(fd); throw ArchiveError.io("read directory") }
        defer { closedir(stream) }
        var children: [URL] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw ArchiveError.io("read directory") }
                return children
            }
            var bytes = entry.pointee.d_name
            let name = withUnsafePointer(to: &bytes) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name != ".", name != ".." { children.append(folder.appendingPathComponent(name, isDirectory: false)) }
        }
    }

    struct Item {
        /// Path below the walked folder.
        let path: String
        let isDirectory: Bool
        let isSymlink: Bool
        /// Read only when asked for.
        let linkTarget: String?
        let size: UInt64
    }

    /// Every item below `folder`, each visited once through directory
    /// descriptors. With `removingLinks`, links are deleted where they are met
    /// (never followed) instead of being reported.
    static func items(in folder: URL, linkingLinks: Bool = false, removingLinks: Bool = false) -> [Item] {
        var items: [Item] = []
        folder.withUnsafeFileSystemRepresentation { path in
            guard let path else { return }
            let root = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard root >= 0 else { return }
            // Visit one child at a time. A wide tree must not hold every sibling open.
            func visit(_ fd: Int32, prefix: String) {
                guard let directory = fdopendir(fd) else { close(fd); return }
                defer { closedir(directory) }
                while let entry = readdir(directory) {
                    var name = entry.pointee.d_name
                    let fileName = withUnsafePointer(to: &name) {
                        $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
                    }
                    if fileName == "." || fileName == ".." { continue }
                    var st = stat()
                    guard fileName.withCString({ fstatat(fd, $0, &st, AT_SYMLINK_NOFOLLOW) }) == 0 else { continue }
                    let relative = prefix.isEmpty ? fileName : prefix + "/" + fileName
                    switch st.st_mode & S_IFMT {
                    case S_IFDIR:
                        items.append(Item(path: relative, isDirectory: true, isSymlink: false, linkTarget: nil, size: 0))
                        let child = fileName.withCString { openat(fd, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
                        if child >= 0 { visit(child, prefix: relative) }
                    case S_IFLNK:
                        if removingLinks {
                            _ = fileName.withCString { unlinkat(fd, $0, 0) }
                            continue
                        }
                        items.append(Item(
                            path: relative, isDirectory: false, isSymlink: true,
                            linkTarget: linkingLinks ? fileName.withCString { readLink(fd, $0) } : nil, size: 0
                        ))
                    default:
                        items.append(Item(
                            path: relative, isDirectory: false, isSymlink: false, linkTarget: nil,
                            size: UInt64(max(0, st.st_size))
                        ))
                    }
                }
            }
            visit(root, prefix: "")
        }
        return items
    }

    private static func readLink(_ fd: Int32, _ name: UnsafePointer<CChar>) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4_096)
        let length = readlinkat(fd, name, &buffer, 4_096)
        guard length > 0 else { return nil }
        return String(decoding: buffer[..<length], as: UTF8.self)
    }
}
