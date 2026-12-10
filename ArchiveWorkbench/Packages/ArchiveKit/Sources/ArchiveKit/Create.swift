import CLibArchive
import Foundation

/// What to create.
public struct CreationRequest: Sendable {
    public enum Format: String, CaseIterable, Sendable, Identifiable {
        case zip, sevenZip, tar, tarGzip, tarBzip2, tarXZ

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .zip: "ZIP"
            case .sevenZip: "7Z"
            case .tar: "TAR"
            case .tarGzip: "TAR.GZ"
            case .tarBzip2: "TAR.BZ2"
            case .tarXZ: "TAR.XZ"
            }
        }

        public var fileExtension: String {
            switch self {
            case .zip: "zip"
            case .sevenZip: "7z"
            case .tar: "tar"
            case .tarGzip: "tar.gz"
            case .tarBzip2: "tar.bz2"
            case .tarXZ: "tar.xz"
            }
        }

        public var supportsPassword: Bool { self == .zip || self == .sevenZip }
        public var supportsVolumes: Bool { self == .zip || self == .sevenZip }
    }

    public enum Encryption: String, CaseIterable, Sendable, Identifiable {
        case aes256, zipCrypto

        public var id: String { rawValue }
        public var displayName: String { self == .aes256 ? "AES-256" : "ZipCrypto" }
        /// ZIP's legacy encryption, understood by every Windows tool.
        public var isCompatibleEverywhere: Bool { self == .zipCrypto }
    }

    /// Folder the archive is written to; it must exist.
    public var folder: URL
    /// Base name without extension.
    public var name: String
    public var format: Format
    public var inputs: [URL]
    /// 0 stores, 9 is slowest and smallest.
    public var level: Int = 5
    public var password: SecurePassword?
    public var encryption: Encryption = .aes256
    /// 7z only: hide file names too.
    public var encryptFileNames = true
    /// Split into volumes of this many megabytes.
    public var volumeMegabytes: Int?
    /// Leave `.DS_Store`, `._*` and `__MACOSX` out of the inputs.
    public var excludeMetadata = true

    public init(folder: URL, name: String, format: Format, inputs: [URL]) {
        self.folder = folder
        self.name = name
        self.format = format
        self.inputs = inputs
    }
}

public struct CreationResult: Sendable {
    /// One file per volume; a single archive has exactly one.
    public let archives: [URL]
    public let bytes: UInt64
}

enum ArchiveCreator {
    @concurrent
    static func create(_ request: CreationRequest, progress: ProgressHandler?) async throws -> CreationResult {
        try validate(request)
        let stem = Self.freeStem(for: request)
        do {
            if request.format.supportsPassword {
                return try await throughSevenZip(request, stem: stem, progress: progress)
            }
            return try throughLibarchive(request, stem: stem, progress: progress)
        } catch {
            for url in Self.temporaryFiles(in: request.folder, stem: stem) {
                _ = url.withUnsafeFileSystemRepresentation { $0.map { unlink($0) } ?? -1 }
            }
            throw error
        }
    }

    private static func validate(_ request: CreationRequest) throws {
        guard !request.inputs.isEmpty else { throw ArchiveError.createRejected("nothing to archive") }
        guard !request.name.isEmpty else { throw ArchiveError.createRejected("missing name") }
        for input in request.inputs {
            guard Self.exists(input) else {
                throw ArchiveError.createRejected("missing input \(input.lastPathComponent)")
            }
        }
        if let password = request.password {
            if password.count > SevenZip.maximumPasswordBytes {
                throw ArchiveError.createRejected("password too long")
            }
            // 7-Zip refuses to build a ZIP with a non-ASCII password, and such
            // passwords are read differently by every tool anyway.
            if request.format == .zip {
                let ascii = password.withBytes { $0.allSatisfy { $0 >= 0x20 && $0 <= 0x7E } }
                guard ascii else { throw ArchiveError.createRejected("asciiPassword") }
            }
        }
        if let volumes = request.volumeMegabytes, volumes < 1 || volumes > 1_048_576 {
            throw ArchiveError.createRejected("volume size")
        }
    }

    private static func exists(_ url: URL) -> Bool {
        var st = stat()
        return url.withUnsafeFileSystemRepresentation { $0.map { lstat($0, &st) } ?? -1 } == 0
    }

    /// `Report`, `Report 2`, …: an existing archive is never overwritten.
    private static func freeStem(for request: CreationRequest) -> String {
        let base = request.name
        for attempt in 0...99 {
            let stem = attempt == 0 ? base : ExtractionRoot.uniquified(base, attempt: attempt + 1)
            let taken = Self.finalFiles(in: request.folder, stem: stem, format: request.format).contains { FileManager.default.fileExists(atPath: $0.path) }
            if !taken { return stem }
        }
        return base + " " + UUID().uuidString
    }

    /// The files a creation would produce under `stem`: the archive and, when split, its first volume.
    private static func finalFiles(in folder: URL, stem: String, format: CreationRequest.Format) -> [URL] {
        let base = folder.appendingPathComponent(stem).appendingPathExtension(format.fileExtension)
        return [base, URL(fileURLWithPath: base.path + ".001")]
    }

    private static func temporaryFiles(in folder: URL, stem: String) -> [URL] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        return names.filter { $0 == ".\(stem).macunzip-tmp" || $0.hasPrefix(".\(stem).macunzip-tmp.") }
            .map { folder.appendingPathComponent($0) }
    }

    // MARK: ZIP / 7z through 7-Zip

    private static func throughSevenZip(
        _ request: CreationRequest, stem: String, progress: ProgressHandler?
    ) async throws -> CreationResult {
        let temporary = request.folder.appendingPathComponent(".\(stem).macunzip-tmp")
        var arguments = [
            "a", request.format == .zip ? "-tzip" : "-t7z", "-mx=\(min(max(request.level, 0), 9))",
            "-snl", "-y", "-bso0", "-bsp1", "-sccUTF-8",
        ]
        if request.format == .zip {
            arguments.append("-mcu=on")  // UTF-8 file names: Chinese names stay readable on Windows 10+ and macOS
            if let encryption = request.password != nil ? request.encryption : nil {
                arguments.append("-mem=\(encryption == .aes256 ? "AES256" : "ZipCrypto")")
            }
        } else if request.password != nil, request.encryptFileNames {
            arguments.append("-mhe=on")
        }
        // A bare `-p` makes 7-Zip read the password from stdin; the password
        // itself is never on the command line.
        if request.password != nil { arguments.append("-p") }
        if let volumes = request.volumeMegabytes { arguments.append("-v\(volumes)m") }
        if request.excludeMetadata {
            arguments += ["-xr!.DS_Store", "-xr!._*", "-xr!__MACOSX"]
        }
        let (directory, names) = try relativeInputs(request.inputs)
        arguments += ["--", temporary.path] + names

        let result = try await SevenZip.run(
            .init(arguments: arguments, password: request.password, directory: directory, progress: Self.percent(progress))
        )
        _ = try SevenZip.outcome(result, password: request.password, allowPartial: false)
        let volumes = Self.temporaryFiles(in: request.folder, stem: stem).sorted { $0.path < $1.path }
        guard !volumes.isEmpty else { throw ArchiveError.createRejected("no output") }

        // Read it back: a broken or, worse, unencrypted archive must not be published.
        let problems = try await SevenZip.test(volumes[0], password: request.password)
        guard problems.isEmpty else { throw ArchiveError.createRejected(problems.joined(separator: "; ")) }
        if request.password != nil {
            let listing = try await SevenZip.list(volumes[0], password: request.password)
            guard listing.entries.contains(where: { !$0.isDirectory }), listing.entries.allSatisfy({ $0.isDirectory || $0.isEncrypted }) else {
                throw ArchiveError.createRejected("encryption")
            }
        }

        let final = try publish(volumes, request: request, stem: stem)
        let bytes = final.reduce(UInt64(0)) { $0 + ((try? FileVersion($1).size) ?? 0) }
        return CreationResult(archives: final, bytes: bytes)
    }

    private static func percent(_ progress: ProgressHandler?) -> (@Sendable (Int) -> Void)? {
        guard let progress else { return nil }
        return { percent in
            progress(Progress(completedBytes: UInt64(max(0, min(100, percent))), totalBytes: 100))
        }
    }

    /// Moves the temporary volumes to their final names, exclusively.
    private static func publish(_ volumes: [URL], request: CreationRequest, stem: String) throws -> [URL] {
        var final: [URL] = []
        for (index, source) in volumes.enumerated() {
            let destination: URL
            if volumes.count == 1 {
                destination = request.folder.appendingPathComponent(stem).appendingPathExtension(request.format.fileExtension)
            } else {
                destination = request.folder.appendingPathComponent("\(stem).\(request.format.fileExtension).\(String(format: "%03d", index + 1))")
            }
            let problem = renameExclusive(source, to: destination)
            guard problem == 0 else {
                for url in final { _ = url.withUnsafeFileSystemRepresentation { $0.map { unlink($0) } ?? -1 } }
                throw problem == EEXIST ? ArchiveError.outputExists : ArchiveError.io(String(cString: strerror(problem)))
            }
            final.append(destination)
        }
        return final
    }

    // MARK: TAR family through libarchive

    private static func throughLibarchive(
        _ request: CreationRequest, stem: String, progress: ProgressHandler?
    ) throws -> CreationResult {
        let name = "\(stem).\(request.format.fileExtension)"
        let temporary = request.folder.appendingPathComponent(".\(name).macunzip-tmp")
        let final = request.folder.appendingPathComponent(name)
        _ = temporary.withUnsafeFileSystemRepresentation { $0.map { unlink($0) } ?? -1 }
        try Task.checkCancellation()
        try TarWriter.write(request, to: temporary, progress: progress)
        // Reading the whole archive back proves it is complete and well-formed.
        let listing = try TarReader.list(url: temporary)
        guard !listing.entries.isEmpty || request.inputs.isEmpty else { throw ArchiveError.createRejected("empty archive") }
        let problem = renameExclusive(temporary, to: final)
        guard problem == 0 else {
            _ = temporary.withUnsafeFileSystemRepresentation { $0.map { unlink($0) } ?? -1 }
            throw problem == EEXIST ? ArchiveError.outputExists : ArchiveError.io(String(cString: strerror(problem)))
        }
        return CreationResult(archives: [final], bytes: (try? FileVersion(final).size) ?? 0)
    }

    /// The folder all inputs share, and the inputs as names relative to it.
    /// 7-Zip runs in that folder, so a single folder is stored under its own name.
    static func relativeInputs(_ inputs: [URL]) throws -> (directory: URL, names: [String]) {
        let paths = inputs.map { $0.standardizedFileURL.path.split(separator: "/").map(String.init) }
        var common = Array(paths[0].dropLast())
        for components in paths.dropFirst() {
            while !common.isEmpty, !common.elementsEqual(components.prefix(common.count)) {
                common.removeLast()
            }
        }
        let names = paths.map { $0.dropFirst(common.count).joined(separator: "/") }
        guard names.allSatisfy({ !$0.isEmpty }) else { throw ArchiveError.createRejected("input path") }
        let directory = URL(fileURLWithPath: "/" + common.joined(separator: "/"), isDirectory: true)
        return (directory, names)
    }
}

/// `rename(2)` that refuses to replace an existing file. Returns zero or the errno.
func renameExclusive(_ from: URL, to: URL) -> Int32 {
    var problem: Int32 = 0
    from.withUnsafeFileSystemRepresentation { source in
        to.withUnsafeFileSystemRepresentation { destination in
            guard let source, let destination else {
                problem = EINVAL
                return
            }
            if renamex_np(source, destination, UInt32(RENAME_EXCL)) != 0 { problem = errno }
        }
    }
    return problem
}

/// Writes the tar family with libarchive's disk reader: entries are copied from
/// disk with their modes, times, symlinks and hardlinks intact.
enum TarWriter {
    private static func writer(for format: CreationRequest.Format, level: Int, to url: URL) throws -> OpaquePointer {
        let archive: OpaquePointer = archive_write_new()
        let filter: (add: Int32, name: String)?
        switch format {
        case .tarGzip: filter = (archive_write_add_filter_gzip(archive), "gzip")
        case .tarBzip2: filter = (archive_write_add_filter_bzip2(archive), "bzip2")
        case .tarXZ: filter = (archive_write_add_filter_xz(archive), "xz")
        default: filter = nil
        }
        if let filter {
            // A filter that is only "warned" about is not in use: the file would be plain tar.
            guard filter.add == ARCHIVE_OK else {
                let message = libarchiveMessage(archive)
                archive_write_free(archive)
                throw ArchiveError.createRejected("\(filter.name) is unavailable: \(message)")
            }
            archive_write_set_filter_option(archive, filter.name, "compression-level", String(min(max(level, 1), 9)))
        }
        archive_write_set_format_pax_restricted(archive)
        guard archive_write_open_filename(archive, url.path) == ARCHIVE_OK else {
            let message = libarchiveMessage(archive)
            archive_write_free(archive)
            throw ArchiveError.io(message)
        }
        return archive
    }

    static func write(_ request: CreationRequest, to url: URL, progress: ProgressHandler?) throws {
        let archive = try writer(for: request.format, level: request.level, to: url)
        defer { archive_write_free(archive) }
        let disk: OpaquePointer = archive_read_disk_new()
        defer { archive_read_free(disk) }
        archive_read_disk_set_standard_lookup(disk)
        archive_read_disk_set_behavior(disk, ARCHIVE_READDISK_NO_ACL | ARCHIVE_READDISK_NO_FFLAGS)
        var lastReport = Date.distantPast
        let base = try ArchiveCreator.relativeInputs(request.inputs).directory.standardizedFileURL.path

        for input in request.inputs {
            try Task.checkCancellation()
            guard archive_read_disk_open(disk, input.standardizedFileURL.path) == ARCHIVE_OK else {
                throw ArchiveError.io(libarchiveMessage(disk))
            }
            let entry: OpaquePointer = archive_entry_new()
            defer { archive_entry_free(entry) }
            while true {
                try Task.checkCancellation()
                let status = archive_read_next_header2(disk, entry)
                if status == ARCHIVE_EOF { break }
                guard status == ARCHIVE_OK || status == ARCHIVE_WARN else {
                    throw ArchiveError.io(libarchiveMessage(disk))
                }
                if !(request.excludeMetadata && Self.isMetadata(entry)) {
                    try storeRelativeName(entry, under: base)
                    try copy(entry, to: archive, from: disk)
                }
                // Step into the entry (or past it, when skipped above).
                archive_read_disk_descend(disk)
                let now = Date()
                if let progress, now.timeIntervalSince(lastReport) > 0.08 {
                    lastReport = now
                    progress(Progress(completedBytes: Self.bytes(archive)))
                }
            }
            archive_read_close(disk)
        }
        guard archive_write_close(archive) == ARCHIVE_OK else { throw ArchiveError.io(libarchiveMessage(archive)) }
        progress?(Progress(completedBytes: Self.bytes(archive), completedItems: 1, totalItems: 1))
    }

    /// Bytes that reached the file so far.
    private static func bytes(_ archive: OpaquePointer) -> UInt64 {
        UInt64(max(0, archive_filter_bytes(archive, 0)))
    }

    /// Copies the open entry's content. Creating an archive is strictly
    /// sequential in libarchive (`archive_write_data_block` belongs to
    /// extraction only), so a hole in a sparse file is written as zeros.
    private static func copy(_ entry: OpaquePointer, to archive: OpaquePointer, from disk: OpaquePointer) throws {
        let written = archive_write_header(archive, entry)
        guard written == ARCHIVE_OK || written == ARCHIVE_WARN else { throw ArchiveError.io(libarchiveMessage(archive)) }
        guard archive_entry_filetype(entry) & 0o170000 == 0o100000, archive_entry_size(entry) > 0 else { return }
        let zeros = [UInt8](repeating: 0, count: 64 << 10)
        var buffer: UnsafeRawPointer?
        var size = 0
        var offset: Int64 = 0
        var position: Int64 = 0
        func emit(_ pointer: UnsafeRawPointer?, _ count: Int) throws {
            guard archive_write_data(archive, pointer, count) == count else { throw ArchiveError.io(libarchiveMessage(archive)) }
        }
        while true {
            try Task.checkCancellation()
            let read = archive_read_data_block(disk, &buffer, &size, &offset)
            if read == ARCHIVE_EOF { return }
            guard read == ARCHIVE_OK else { throw ArchiveError.io(libarchiveMessage(disk)) }
            while position < offset {
                let gap = min(Int(offset - position), zeros.count)
                try zeros.withUnsafeBufferPointer { try emit($0.baseAddress, gap) }
                position += Int64(gap)
            }
            try emit(buffer, size)
            position += Int64(size)
        }
    }

    /// Names are stored relative to the inputs' shared folder, so a single
    /// folder keeps its own name instead of carrying its whole path.
    private static func storeRelativeName(_ entry: OpaquePointer, under base: String) throws {
        guard let name = archive_entry_pathname(entry) else { throw ArchiveError.io("unnamed entry") }
        let path = String(cString: name)
        guard path == base || path.hasPrefix(base + "/") else { throw ArchiveError.io("path outside the inputs") }
        let relative = path == base ? "" : String(path.dropFirst(base.count + 1))
        relative.withCString { archive_entry_set_pathname(entry, $0) }
    }

    private static func isMetadata(_ entry: OpaquePointer) -> Bool {
        guard let name = archive_entry_pathname(entry) else { return false }
        let path = String(cString: name)
        guard let last = path.split(separator: "/").last else { return false }
        return last == ".DS_Store" || last == "__MACOSX" || (last.hasPrefix("._") && last.count > 2)
    }
}
