import CryptoKit
import Foundation

/// The journal is the private transaction directory itself. Only identities,
/// stage and digests enter the record. No source path or credential is persisted.
final class ProtectionWorkspace {
    struct Original {
        let url: URL
        let copy: URL
        let version: FileVersion
        let digest: Data
    }
    struct Record: Codable {
        var schema = 1
        let root: FileVersion
        let stage: FileVersion
        let parent: FileVersion
        var original: FileVersion?
        var candidate: FileVersion?
        var oldHash: Data?
        var newHash: Data?
        var committed = false
    }
    private static let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
    private static let prefix = "protection-v1-"
    private let root: URL
    private let stage: URL
    private let parent: URL
    private let lockFD: Int32
    private let stageFD: Int32
    private let parentFD: Int32
    private var record: Record
    private var preserve = false
    let tree: URL
    var candidate: URL { stage.appendingPathComponent("output", isDirectory: false) }

    static func local(_ url: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath()
        guard !resolved.path.contains("/Library/Mobile Documents/"), !resolved.path.contains("/Library/CloudStorage/"),
              let values = try? resolved.resourceValues(forKeys: [.volumeIsLocalKey, .isUbiquitousItemKey]),
              values.volumeIsLocal == true, values.isUbiquitousItem != true else { return false }
        return true
    }

    private static func create(_ directory: URL) throws {
        guard mkdir(directory.path, 0o700) == 0 else { throw ArchiveError.io("private directory") }
        var values = URLResourceValues(), location = directory
        values.isExcludedFromBackup = true
        try location.setResourceValues(values)
    }

    init(parent: URL, journal: URL?) throws {
        let fm = FileManager.default
        let base = journal ?? fm.temporaryDirectory
        try fm.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard Self.local(base), Self.local(parent) else { throw ArchiveError.editRejected("local disk required") }
        let id = UUID().uuidString
        let root = base.appendingPathComponent(Self.prefix + id + ".noindex", isDirectory: true)
        let stageBase = try FileVersion(base).device == FileVersion(parent).device ? root : parent
        let stage = stageBase.appendingPathComponent(".candidate-" + id + ".noindex", isDirectory: true)
        self.root = root
        self.stage = stage
        self.parent = parent
        tree = root.appendingPathComponent("tree", isDirectory: true)
        try Self.create(root)
        var ready = false
        defer { if !ready { TreeRemoval.remove(root) } }
        let lock = open(root.path, Self.flags)
        let dest = open(parent.path, Self.flags)
        defer { if !ready { close(lock); close(dest) } }
        guard lock >= 0, dest >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw ArchiveError.io("transaction lock") }
        try Self.create(tree)
        try Self.create(root.appendingPathComponent("source", isDirectory: true))
        try Self.create(stage)
        let output = open(stage.path, Self.flags)
        defer { if !ready { close(output); rmdir(stage.path) } }
        guard output >= 0 else { throw ArchiveError.io("destination") }
        lockFD = lock
        parentFD = dest
        stageFD = output
        record = try Record(root: Self.identity(lock), stage: Self.identity(output), parent: Self.identity(dest))
        try save()
        ready = true
    }

    private func save() throws {
        let log = root.appendingPathComponent("state.json")
        try JSONEncoder().encode(record).write(to: log, options: .atomic)
        let fd = openat(lockFD, "state.json", O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        defer { close(fd) }
        guard fd >= 0, fchmod(fd, 0o600) == 0, fsync(fd) == 0, fsync(lockFD) == 0 else { throw ArchiveError.io("journal") }
    }

    private static func identity(_ fd: Int32) throws -> FileVersion {
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw ArchiveError.sourceChanged }
        return FileVersion(st)
    }

    private static func matches(_ url: URL, _ identity: FileVersion) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR &&
            st.st_dev == identity.device && st.st_ino == identity.inode
    }

    private static func version(_ dir: Int32, _ name: String) -> FileVersion? {
        var st = stat()
        guard fstatat(dir, name, &st, AT_SYMLINK_NOFOLLOW) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1 else { return nil }
        return FileVersion(st)
    }

    private static func digest(_ url: URL, expected: FileVersion, copyingTo target: URL? = nil,
                               cancellable: Bool = true) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        defer { close(fd) }
        var st = stat()
        guard fd >= 0, fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, FileVersion(st) == expected else { throw ArchiveError.sourceChanged }
        let out = target.map { open($0.path, O_CREAT | O_WRONLY | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600) }
        defer { if let out { close(out) } }
        var hash = SHA256()
        var buffer = Data(count: 1 << 20)
        var count: UInt64 = 0
        while true {
            if cancellable { try Task.checkCancellation() }
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n < 0 && errno == EINTR { continue }
            guard n >= 0 else { throw ArchiveError.io("snapshot") }
            if n == 0 { break }
            count += UInt64(n)
            guard count <= expected.size else { throw ArchiveError.sourceChanged }
            hash.update(data: buffer.prefix(n))
            if let out { try FileWriter(descriptor: out).write(buffer.prefix(n)) }
        }
        guard count == expected.size, try identity(fd) == expected else { throw ArchiveError.sourceChanged }
        return Data(hash.finalize())
    }

    func snapshot(_ info: ArchiveInfo) throws -> [Original] {
        guard (1...10000).contains(info.volumeCount) else { throw ArchiveError.resourceLimit("volumes") }
        let first = info.url, stem = first.deletingPathExtension()
        let ext = first.pathExtension
        var urls = [first]
        for index in 1..<info.volumeCount {
            let part: URL
            if Int(ext) == 1 {
                part = stem.appendingPathExtension(String(format: "%0*d", ext.count, index + 1))
            } else if ext.lowercased() == "rar", stem.pathExtension.lowercased().hasPrefix("part") {
                let suffix = stem.pathExtension
                part = stem.deletingPathExtension().appendingPathExtension(String(suffix.prefix(4)) +
                    String(format: "%0*d", suffix.count - 4, index + 1)).appendingPathExtension(ext)
            } else if ["zip","rar"].contains(ext.lowercased()) {
                let suffix = ext.lowercased() == "zip" ? String(format: "z%02d", index) : String(format: "r%02d", index - 1)
                part = stem.appendingPathExtension(ext == ext.uppercased() ? suffix.uppercased() : suffix)
            } else { throw ArchiveError.missingVolume("volume") }
            urls.append(part)
        }
        return try urls.map { url in
            let copy = root.appendingPathComponent("source").appendingPathComponent(url.lastPathComponent, isDirectory: false)
            let version = try FileVersion(url)
            if url == first && version != info.version { throw ArchiveError.sourceChanged }
            let digest = try Self.digest(url, expected: version, copyingTo: copy)
            return Original(url: url, copy: copy, version: version, digest: digest)
        }
    }

    func prepareCandidate(original: URL, replace: Bool) throws -> FileVersion {
        let fd = openat(stageFD, "output", O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        defer { close(fd) }
        guard fd >= 0, fchmod(fd, 0o600) == 0 else { throw ArchiveError.io("candidate") }
        if let quarantine = Quarantine.value(of: original) {
            Quarantine.tag(fd, quarantine)
            guard Quarantine.value(of: candidate) == quarantine else { throw ArchiveError.io("quarantine") }
        }
        if replace {
            var st = stat()
            guard lstat(original.path, &st) == 0, fchmod(fd, st.st_mode & 0o777) == 0 else { throw ArchiveError.sourceChanged }
        }
        guard fsync(fd) == 0, fsync(stageFD) == 0 else { throw ArchiveError.io("candidate sync") }
        let version = try Self.identity(fd)
        record.newHash = try Self.digest(candidate, expected: version)
        return version
    }

    func publish(name: String, originals: [Original], version: FileVersion, replace: Bool, info: ArchiveInfo) throws -> URL {
        for source in originals {
            guard try Self.digest(source.url, expected: source.version) == source.digest else { throw ArchiveError.sourceChanged }
        }
        guard try Self.digest(candidate, expected: version) == record.newHash else { throw ArchiveError.sourceChanged }
        record.candidate = version
        if replace {
            record.original = info.version
            record.oldHash = originals[0].digest
        }
        try save()
        return try EditApplier.commitLock.withLock {
            guard Self.matches(parent, record.parent), Self.matches(stage, record.stage),
                  Self.matches(root, record.root), Self.version(stageFD, "output") == version,
                  originals.allSatisfy({ (try? FileVersion($0.url)) == $0.version }) else { throw ArchiveError.sourceChanged }
            if !replace {
                for attempt in 1...10000 {
                    let leaf = attempt == 1 ? name : ExtractionRoot.uniquified(name, attempt: attempt)
                    try Task.checkCancellation()
                    if faccessat(parentFD, leaf + ".001", F_OK, 0) == 0 { continue }
                    if renameatx_np(stageFD, "output", parentFD, leaf, UInt32(RENAME_EXCL)) == 0 {
                        _ = fsync(parentFD)
                        return parent.appendingPathComponent(leaf)
                    }
                    if errno != EEXIST { throw ArchiveError.io("exclusive publish") }
                }
                throw ArchiveError.io("name conflict")
            }
            guard info.replacementRestriction == nil, Self.version(parentFD, name) == info.version,
                  Quarantine.value(of: info.url) == Quarantine.value(of: candidate) else { throw ArchiveError.sourceChanged }
            try Task.checkCancellation()
            guard renameatx_np(stageFD, "output", parentFD, name, UInt32(RENAME_SWAP)) == 0 else {
                throw ArchiveError.io("atomic exchange")
            }
            preserve = true
            let displaced = Self.version(stageFD, "output")
            guard displaced == info.version, Self.version(parentFD, name) == version,
                  Self.matches(parent, record.parent), Self.matches(stage, record.stage),
                  (try? Self.digest(candidate, expected: info.version, cancellable: false)) == record.oldHash,
                  (try? Self.digest(info.url, expected: version, cancellable: false)) == record.newHash else {
                if let displaced, Self.version(stageFD, "output") == displaced, Self.version(parentFD, name) == version,
                   renameatx_np(stageFD, "output", parentFD, name, UInt32(RENAME_SWAP)) == 0 {
                    preserve = Self.version(stageFD, "output") != version
                }
                throw ArchiveError.sourceChanged
            }
            record.committed = true
            if fsync(parentFD) == 0, fsync(stageFD) == 0, (try? save()) != nil { preserve = false }
            return info.url
        }
    }

    deinit { close(stageFD); close(parentFD); close(lockFD) }

    func finish() {
        guard !preserve, Self.matches(root, record.root), Self.matches(stage, record.stage) else { return }
        if record.committed && Self.version(stageFD, "output") != record.original { return }
        TreeRemoval.remove(stage)
        if access(stage.path, F_OK) != 0 && errno == ENOENT { TreeRemoval.remove(root) }
    }

    static func recover(in directory: URL?) {
        guard let directory, let roots = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for root in roots where root.lastPathComponent.hasPrefix(prefix) && root.pathExtension == "noindex" {
            let id = String(root.deletingPathExtension().lastPathComponent.dropFirst(prefix.count))
            guard UUID(uuidString: id) != nil else { continue }
            let fd = open(root.path, flags)
            defer { close(fd) }
            var st = stat()
            guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0, fstat(fd, &st) == 0, st.st_uid == geteuid(),
                  st.st_mode & 0o777 == 0o700, let log = version(fd, "state.json"), log.size < 8192,
                  let data = try? Data(contentsOf: root.appendingPathComponent("state.json")),
                  let state = try? JSONDecoder().decode(Record.self, from: data), state.schema == 1,
                  matches(root, state.root) else { continue }
            func location(_ value: FileVersion) -> URL {
                URL(fileURLWithPath: "/.vol/\(value.device)/\(value.inode)", isDirectory: false)
            }
            let base = state.stage.device == state.root.device ? root : location(state.parent)
            let stage = base.appendingPathComponent(".candidate-" + id + ".noindex", isDirectory: true)
            guard matches(stage, state.stage) else { continue }
            let output = stage.appendingPathComponent("output")
            let stageFD = open(stage.path, flags)
            defer { close(stageFD) }
            guard stageFD >= 0 else { continue }
            if let original = state.original, let candidate = state.candidate {
                let moved = version(stageFD, "output")
                guard moved == original || moved == candidate else { continue }
                let other = moved == original ? candidate : original
                guard let old = state.oldHash, let new = state.newHash,
                      (try? digest(output, expected: moved!, cancellable: false)) == (moved == original ? old : new),
                      (try? digest(location(other), expected: other, cancellable: false)) == (moved == original ? new : old) else { continue }
            }
            TreeRemoval.remove(stage)
            if access(stage.path, F_OK) != 0 && errno == ENOENT { TreeRemoval.remove(root) }
        }
    }
}
