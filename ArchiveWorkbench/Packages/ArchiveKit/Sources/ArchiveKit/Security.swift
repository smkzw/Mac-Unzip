import Foundation

/// A raw `write(2)` loop over one file descriptor.
struct FileWriter {
    let descriptor: Int32

    func write(_ buffer: UnsafeRawBufferPointer) throws {
        guard var pointer = buffer.baseAddress else { return }
        var remaining = buffer.count
        while remaining > 0 {
            let n = Darwin.write(descriptor, pointer, remaining)
            if n < 0 {
                if errno == EINTR { continue }
                throw ArchiveError.io(String(cString: strerror(errno)))
            }
            guard n > 0 else { throw ArchiveError.io("write returned 0") }
            pointer += n
            remaining -= n
        }
    }

    func write(_ data: Data) throws {
        try data.withUnsafeBytes { try write($0) }
    }

    /// Restores one extended attribute the archive carries (a Finder tag, an icon).
    func setExtendedAttribute(_ name: String, _ value: Data) {
        value.withUnsafeBytes { bytes in
            _ = fsetxattr(descriptor, name, UnsafeMutableRawPointer(mutating: bytes.baseAddress), bytes.count, 0, 0)
        }
    }

    /// Whether an attribute from inside an archive may be put on a file. The
    /// kernel takes a few at face value (compressed-file layouts, SIP), and
    /// quarantine is inherited from the archive file alone.
    static func isRestorable(_ name: String) -> Bool {
        if name == Quarantine.name { return false }
        return !["com.apple.decmpfs", "com.apple.cmpf", "com.apple.rootless"].contains { name.hasPrefix($0) }
    }

    /// Sparse members hand out blocks that do not start where the last one ended.
    func seek(_ offset: Int64) throws {
        guard lseek(descriptor, off_t(offset), SEEK_SET) >= 0 else { throw ArchiveError.io("seek") }
    }
}

/// Lock-protected tally shared by the workers of one extraction job.
final class ExtractionStats: @unchecked Sendable {
    private let lock = NSLock()
    private var value = ExtractionReport()
    private var currentPath: String?
    var currentEntryPath: String? {
        lock.lock(); defer { lock.unlock() }; return currentPath
    }
    func setCurrentEntry(_ path: String) {
        lock.lock(); currentPath = path; lock.unlock()
    }
    /// Encrypted entries that decoded, and those that failed with a data error.
    private var encryptedDecoded = 0
    private var encryptedFailed = 0

    func addFile() {
        lock.lock()
        value.files += 1
        lock.unlock()
    }

    func addBytes(_ count: UInt64) {
        lock.lock()
        value.bytes += count
        lock.unlock()
    }

    func addRenamed(id: Int?, path: String) {
        lock.lock()
        value.renamed += 1
        if let id { value.renamedPaths[id] = path }
        lock.unlock()
    }

    func addSkippedLink() {
        lock.lock()
        value.skippedLinks += 1
        lock.unlock()
    }

    func addSkippedUnsafe(_ count: Int = 1) {
        lock.lock()
        value.skippedUnsafe += count
        lock.unlock()
    }

    func addUnpackedMetadata(_ count: Int = 1) {
        lock.lock()
        value.unpackedMetadata += count
        lock.unlock()
    }

    func addDecrypted() {
        lock.lock()
        encryptedDecoded += 1
        lock.unlock()
    }

    func addDecryptionFailure() {
        lock.lock()
        encryptedFailed += 1
        lock.unlock()
    }

    /// ZipCrypto checks only one byte of the password: a wrong one gets through
    /// one time in 256 and then fails with a data error. When nothing encrypted
    /// could be decoded at all, the password is the problem, not the files.
    var looksLikeWrongPassword: Bool {
        lock.lock()
        defer { lock.unlock() }
        return encryptedFailed > 0 && encryptedDecoded == 0
    }

    func addProblem(_ path: String, _ reason: String) {
        lock.lock()
        // The first problems explain the archive; the rest would only slow the UI down.
        if value.problems.count < 200 { value.problems.append(EntryProblem(path: path, reason: reason)) }
        lock.unlock()
    }

    var snapshot: ExtractionReport {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// Hands out work indices to the workers of one job.
final class WorkCursor: @unchecked Sendable {
    private let lock = NSLock()
    private var index = -1

    /// Takes the next work index; the first one is 0. The value returned is
    /// this caller's alone: read it from the call, never from shared state.
    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        index += 1
        return index
    }
}

final class WorkCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func increment() {
        lock.lock()
        value += 1
        lock.unlock()
    }
}

/// A one-shot slot for the first fatal error of a job.
final class FirstError: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Error?

    /// Keeps the first error only.
    func set(_ error: Error) {
        lock.lock()
        if stored == nil { stored = error }
        lock.unlock()
    }

    var error: Error? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

/// Creates files under an extraction root through directory descriptors, so a
/// swapped or symlinked path component can never redirect a write. Directory
/// descriptors are cached, which keeps many small files cheap. Thread-safe.
final class ExtractionRoot: @unchecked Sendable {
    let url: URL
    /// `com.apple.quarantine` value copied onto everything written here.
    private let quarantine: Data?
    private let rootDescriptor: Int32
    private let lock = NSLock()
    private var descriptors: [String: Int32] = [:]
    private var recency: [String] = []

    init(url: URL, quarantine: Data? = nil) throws {
        self.url = url
        self.quarantine = quarantine
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw ArchiveError.io("open \(url.lastPathComponent)") }
        rootDescriptor = fd
    }

    deinit {
        close(rootDescriptor)
        for fd in descriptors.values { close(fd) }
    }

    func ensureDirectory(_ path: String) throws {
        close(try directory(path))
    }

    /// The caller owns a duplicate so an eviction cannot invalidate an active writer.
    private func directory(_ path: String) throws -> Int32 {
        if path.isEmpty { return try duplicate(rootDescriptor) }
        try ArchivePathPolicy().validate(path)
        lock.lock()
        defer { lock.unlock() }
        return try duplicate(directoryLocked(path))
    }

    private func duplicate(_ fd: Int32) throws -> Int32 {
        let copy = fcntl(fd, F_DUPFD_CLOEXEC, 0)
        guard copy >= 0 else { throw Self.failure("duplicate directory") }
        return copy
    }

    private func directoryLocked(_ path: String) throws -> Int32 {
        if let fd = descriptors[path] {
            recency.removeAll { $0 == path }
            recency.append(path)
            return fd
        }
        guard let slash = path.lastIndex(of: "/") else {
            return try makeDirectory(path, parent: rootDescriptor, key: path)
        }
        let parent = try directoryLocked(String(path[..<slash]))
        return try makeDirectory(String(path[path.index(after: slash)...]), parent: parent, key: path)
    }

    private func makeDirectory(_ name: String, parent: Int32, key: String) throws -> Int32 {
        _ = name.withCString { mkdirat(parent, $0, 0o755) }
        let fd = name.withCString { openat(parent, $0, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW) }
        guard fd >= 0 else { throw Self.failure("create folder \(name)") }
        if let quarantine { Self.tag(fd, quarantine) }
        if recency.count == 64, let evicted = descriptors.removeValue(forKey: recency.removeFirst()) {
            close(evicted)
        }
        recency.append(key)
        descriptors[key] = fd
        return fd
    }

    private static func tag(_ fd: Int32, _ value: Data) {
        value.withUnsafeBytes { buffer in
            _ = fsetxattr(fd, "com.apple.quarantine", UnsafeMutableRawPointer(mutating: buffer.baseAddress), buffer.count, 0, 0)
        }
    }

    /// Creates `relativePath` exclusively, streams data into it and returns the
    /// path actually used (different when a case-insensitive collision was renamed).
    @discardableResult
    func write(
        _ relativePath: String,
        entryID: Int? = nil,
        mode: mode_t = 0o644,
        modified: Int64? = nil,
        stats: ExtractionStats? = nil,
        _ body: (FileWriter) throws -> Void
    ) throws -> String {
        let file = try create(relativePath, mode: mode, stats: stats)
        defer { file.abandon() }
        try Task.checkCancellation()
        try body(file.writer)
        return try file.finish(modified: modified, entryID: entryID)
    }

    /// Creates the file now so that data can arrive asynchronously: nothing is
    /// left behind unless `finish` is called.
    func create(_ relativePath: String, mode: mode_t = 0o644, stats: ExtractionStats? = nil) throws -> PendingFile {
        try ArchivePathPolicy().validate(relativePath)
        let slash = relativePath.lastIndex(of: "/")
        let parent = try directory(slash.map { String(relativePath[..<$0]) } ?? "")
        var transferred = false
        defer { if !transferred { close(parent) } }
        let originalName = slash.map { String(relativePath[relativePath.index(after: $0)...]) } ?? relativePath

        var name = originalName
        var descriptor: Int32 = -1
        for attempt in 0...99 {
            let rc = name.withCString { openat(parent, $0, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, mode) }
            if rc >= 0 {
                descriptor = rc
                break
            }
            guard errno == EEXIST, attempt < 99 else { throw Self.failure("create \(originalName)") }
            // A file with this exact name already exists: another entry of the
            // archive, differing only by case on a case-insensitive disk.
            name = Self.uniquified(originalName, attempt: attempt + 2)
        }
        if let quarantine { Self.tag(descriptor, quarantine) }
        transferred = true
        return PendingFile(
            descriptor: descriptor, parent: parent, directory: slash.map { String(relativePath[...$0]) } ?? "",
            originalName: originalName, usedName: name, stats: stats, quarantine: quarantine
        )
    }

    /// A file created through the root. `finish` keeps it; `abandon` removes it,
    /// also when the file is simply dropped. Its data may arrive on another
    /// thread (the output of an external tool) while the owner waits.
    final class PendingFile: @unchecked Sendable {
        let writer: FileWriter
        private let parent: Int32
        private let directory: String
        private let originalName: String
        private let usedName: String
        private let stats: ExtractionStats?
        private let quarantine: Data?
        private var open = true

        fileprivate init(
            descriptor: Int32, parent: Int32, directory: String, originalName: String, usedName: String,
            stats: ExtractionStats?, quarantine: Data?
        ) {
            writer = FileWriter(descriptor: descriptor)
            self.parent = parent
            self.directory = directory
            self.originalName = originalName
            self.usedName = usedName
            self.stats = stats
            self.quarantine = quarantine
        }

        deinit { abandon() }

        /// Applies the modification time, closes the file and returns the path used.
        func finish(modified: Int64?, entryID: Int? = nil) throws -> String {
            guard open else { return directory + usedName }
            open = false
            defer { close(parent) }
            // Attributes that came out of the archive may have carried their own
            // quarantine record: the download's is the only one that counts.
            if let quarantine { ExtractionRoot.tag(writer.descriptor, quarantine) }
            if let modified {
                var times = [timespec(tv_sec: 0, tv_nsec: 0), timespec(tv_sec: Int(modified), tv_nsec: 0)]
                futimens(writer.descriptor, &times)
            }
            guard close(writer.descriptor) == 0 else {
                _ = usedName.withCString { unlinkat(parent, $0, 0) }
                throw ArchiveError.io("close \(originalName)")
            }
            if usedName != originalName { stats?.addRenamed(id: entryID, path: directory + usedName) }
            return directory + usedName
        }

        func abandon() {
            guard open else { return }
            open = false
            defer { close(parent) }
            close(writer.descriptor)
            _ = usedName.withCString { unlinkat(parent, $0, 0) }
        }
    }

    /// Makes `relativePath` another name for the already extracted `target`,
    /// which tar stores as the path of an earlier member. Both ends are resolved
    /// through directory descriptors, never through a path. A target that
    /// leaves the root costs this entry, not the extraction.
    func hardlink(_ relativePath: String, to target: String) throws {
        try ArchivePathPolicy().validate(relativePath)
        do {
            try ArchivePathPolicy().validate(target)
        } catch {
            throw ArchiveError.entryFailed("link target \(target)")
        }
        let slash = relativePath.lastIndex(of: "/")
        let parent = try directory(slash.map { String(relativePath[..<$0]) } ?? "")
        defer { close(parent) }
        let name = slash.map { String(relativePath[relativePath.index(after: $0)...]) } ?? relativePath
        let linked = target.withCString { source in
            name.withCString { linkat(rootDescriptor, source, parent, $0, 0) }
        }
        guard linked == 0 else { throw Self.failure("link \(name)") }
    }

    /// A folder's own mode and time are applied once its contents are in place.
    func fixUp(_ relativePath: String, mode: mode_t, modified: Int64?) {
        guard let fd = try? directory(relativePath) else { return }
        defer { close(fd) }
        if mode & 0o777 != 0o755 { _ = fchmod(fd, (mode & 0o777) | 0o600) }
        if let modified {
            var times = [timespec(tv_sec: Int(modified), tv_nsec: 0), timespec(tv_sec: Int(modified), tv_nsec: 0)]
            futimens(fd, &times)
        }
    }

    /// Applies a Finder sidecar (tags, icon, attributes) to `relativePath` from
    /// its bytes, the way Archive Utility does. Returns whether it was a valid sidecar.
    @discardableResult
    func unpackMetadata(_ appleDouble: Data, at relativePath: String) -> Bool {
        let temporary = url.appendingPathComponent(".macunzip-metadata-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: temporary.path, contents: appleDouble, attributes: [.posixPermissions: 0o600]) else { return false }
        defer { _ = temporary.withUnsafeFileSystemRepresentation { $0.map { unlink($0) } ?? -1 } }
        let target = url.appendingPathComponent(relativePath).path
        guard copyfile(temporary.path, target, nil, copyfile_flags_t(COPYFILE_UNPACK)) == 0 else { return false }
        // The sidecar is attacker-controlled: the download's quarantine record wins.
        if let quarantine { Quarantine.set(target, quarantine) }
        return true
    }

    /// Creates a relative symbolic link. The caller decides whether the target is acceptable.
    func symlink(_ relativePath: String, target: String) throws {
        try ArchivePathPolicy().validate(relativePath)
        let slash = relativePath.lastIndex(of: "/")
        let parent = try directory(slash.map { String(relativePath[..<$0]) } ?? "")
        defer { close(parent) }
        let name = slash.map { String(relativePath[relativePath.index(after: $0)...]) } ?? relativePath
        let rc = name.withCString { symlinkat(target, parent, $0) }
        guard rc == 0 else { throw ArchiveError.entryFailed("create link \(name)") }
    }

    /// Out of space or a read-only disk stops the job; any other failure is one entry's problem.
    private static func failure(_ what: String) -> ArchiveError {
        switch errno {
        case ENOSPC, EDQUOT, EROFS, EIO, EFBIG, EMFILE, ENFILE, ENOMEM:
            .io("\(what): \(String(cString: strerror(errno)))")
        default:
            .entryFailed("\(what): \(String(cString: strerror(errno)))")
        }
    }

    /// Finder-style alternative names: `report.txt` → `report 2.txt`.
    static func uniquified(_ name: String, attempt: Int) -> String {
        let number = " \(attempt)"
        var stem = name[...]
        var suffix = ""
        if let dot = name.lastIndex(of: "."), dot != name.startIndex,
           name[dot...].unicodeScalars.count + number.count <= 255 {
            stem = name[..<dot]
            suffix = String(name[dot...])
        }
        if let space = stem.lastIndex(of: " "), Int(stem[stem.index(after: space)...]) != nil {
            stem = stem[..<space]
        }
        let available = 255 - number.count - suffix.unicodeScalars.count
        return String(stem.unicodeScalars.prefix(available)) + number + suffix
    }
}

/// Deletes a directory tree without following symbolic links, descriptor by descriptor.
enum TreeRemoval {
    static func remove(_ url: URL) {
        _ = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            removeDirectory(open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC))
            return rmdir(path) == 0
        }
    }

    @discardableResult
    private static func removeDirectory(_ fd: Int32) -> Bool {
        guard fd >= 0, let stream = fdopendir(dup(fd)) else {
            if fd >= 0 { close(fd) }
            return false
        }
        defer { closedir(stream) }
        // Deleting while reading can make a listing skip entries, so the folder
        // is read again until a pass finds nothing left.
        while true {
            rewinddir(stream)
            var removed = 0
            while let entry = readdir(stream) {
                var name = entry.pointee.d_name
                let fileName = withUnsafePointer(to: &name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
                }
                if fileName == "." || fileName == ".." { continue }
                var st = stat()
                guard fileName.withCString({ fstatat(fd, $0, &st, AT_SYMLINK_NOFOLLOW) }) == 0 else { continue }
                let isDirectory = st.st_mode & S_IFMT == S_IFDIR
                if isDirectory {
                    removeDirectory(fileName.withCString { openat(fd, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) })
                }
                // A folder goes only with `AT_REMOVEDIR`; without it unlinkat answers EPERM.
                if fileName.withCString({ unlinkat(fd, $0, isDirectory ? AT_REMOVEDIR : 0) }) == 0 { removed += 1 }
            }
            if removed == 0 { break }
        }
        close(fd)
        return true
    }
}
