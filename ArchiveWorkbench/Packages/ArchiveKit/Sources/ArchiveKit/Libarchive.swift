import CLibArchive
import Foundation

extension String {
    /// The folder an entry sits in, as `Entry.parentPath` computes it.
    var parentPath: String? {
        guard let slash = lastIndex(of: "/") else { return nil }
        return String(self[..<slash])
    }
}

private let fileTypeMask: mode_t = 0o170000
private let directoryType: mode_t = 0o040000
private let regularType: mode_t = 0o100000
private let symlinkType: mode_t = 0o120000

/// Result of listing an archive through libarchive: the tar family (plain or
/// compressed), a lone compressed stream, or a format 7-Zip lacks (AR, LHA…).
struct TarListing: Sendable, Codable {
    let url: URL
    let entries: [Entry]
    /// Raw header ordinal of each listed entry (`.` and nameless headers are skipped).
    let rawOrdinals: [Int]
    /// Offset of each raw header in the uncompressed stream.
    let headerOffsets: [Int64]
    /// Permission bits of each listed entry.
    let modes: [mode_t]
    /// Hardlinks by entry id: they have no bytes of their own, so the plain-tar
    /// fast path does not apply to a selection containing one.
    let hardlinks: Set<Int>
    var skippedUnsafeHeaders = false
    var literalMetadata = false
    /// A lone gzip/bzip2/xz/zstd stream rather than an archive of members.
    let isStream: Bool
    let isTar: Bool
    let uncompressed: Bool
    /// libarchive's own names, e.g. "tar" and "gzip", "lha (lha,-lh5-)" and "".
    let formatName: String
    let filterName: String
    /// Non-fatal damage noticed while reading (a download cut short).
    let damage: String?
    /// Read through 7-Zip's decoded output rather than from the file: the
    /// compression is one this libarchive lacks (zstd), so nothing can be
    /// copied straight out of the file and nothing can be sought.
    let isPiped: Bool

    /// Whether the selection can be copied straight from the file in parallel.
    func allowsDirectCopy(of selection: Set<Int>?) -> Bool {
        guard isTar, uncompressed, !isStream, !isPiped else { return false }
        return hardlinks.contains { selection?.contains($0) ?? true } == false
    }

    /// A plain-tar member stored contiguously.
    struct Member {
        /// Where its bytes start: right after its real header, past any pax
        /// or GNU records that precede it.
        var start: Int64
        /// Extended attributes its pax record carries (Finder tags, icons).
        var attributes: [(name: String, value: Data)]
    }

    func member(of entry: Entry, fd: Int32) -> Member? {
        guard isTar, uncompressed, !isStream, !isPiped, entry.isRegularFile, !hardlinks.contains(entry.id) else { return nil }
        var header = headerOffsets[rawOrdinals[entry.id]]
        var longName = false
        // Attributes belong to the header that follows their record and no other.
        var pending: [(name: String, value: Data)] = []
        for _ in 0..<8 {
            guard let record = TarLayout.header(fd, at: header) else {
                return nil
            }
            if record.isRegular, record.size == entry.size {
                // After a long-name record the header holds only a prefix of the name.
                var name = record.name
                if longName { name = String(entry.path.prefix(name.count)) }
                return name == entry.path ? Member(start: header + 512, attributes: pending) : nil
            }
            // macOS `tar` puts the AppleDouble sidecar of each file (`._name`
            // plus an `r` record) in front of it; pax and GNU records sit there too.
            let sidecar = record.type == UInt8(ascii: "r")
                || (record.isRegular && (record.name.split(separator: "/").last?.hasPrefix("._") ?? false))
            guard record.isMeta || sidecar else { return nil }
            if record.type == UInt8(ascii: "x") {
                pending = TarLayout.attributes(fd, at: header + 512, size: record.size)
            }
            if record.isRegular { pending.removeAll() }
            if record.type == UInt8(ascii: "L") || record.type == UInt8(ascii: "K") { longName = true }
            header += 512 + Int64((record.size + 511) / 512) * 512
        }
        return nil
    }

    /// The badge shown for this archive: "TAR.GZ", "BZIP2", "LHA"…
    var displayFormat: String {
        let filter = filterName.lowercased()
        // Piped archives are zstd: that is the one compression read through 7-Zip.
        if isPiped { return isStream ? "ZSTD" : "TAR.ZST" }
        if isStream { return filter.uppercased() }
        if isTar {
            switch filter {
            case "", "none": return "TAR"
            case "gzip": return "TAR.GZ"
            case "bzip2": return "TAR.BZ2"
            case "xz": return "TAR.XZ"
            case "zstd": return "TAR.ZST"
            case "lz4": return "TAR.LZ4"
            default: return "TAR.\(filter.uppercased())"
            }
        }
        return formatName.split(separator: " ").first.map { $0.uppercased() } ?? formatName.uppercased()
    }

    var format: ArchiveFormat {
        if isPiped { return isStream ? .zstandard : .tar }
        if isStream {
            switch filterName.lowercased() {
            case "gzip": return .gzip
            case "bzip2": return .bzip2
            case "xz": return .xz
            case "zstd": return .zstandard
            case let other: return .other(other.uppercased())
            }
        }
        return isTar ? .tar : .other(displayFormat)
    }
}

/// Reads the fields of an on-disk tar header that matter for direct access.
enum TarLayout {
    struct Header {
        let type: UInt8
        let size: UInt64
        /// `prefix/name` as stored.
        let name: String

        /// A file whose data block directly follows its header.
        var isRegular: Bool { type == UInt8(ascii: "0") || type == 0 || type == UInt8(ascii: "7") }
        /// pax extended headers (`x`, `g`) and GNU long-name records (`L`, `K`).
        var isMeta: Bool { [UInt8(ascii: "x"), UInt8(ascii: "g"), UInt8(ascii: "L"), UInt8(ascii: "K")].contains(type) }
    }

    /// The header at `offset`, if its checksum proves it is a real ustar/pax header.
    static func header(_ fd: Int32, at offset: Int64) -> Header? {
        guard offset >= 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: 512)
        guard buffer.withUnsafeMutableBytes({ pread(fd, $0.baseAddress, 512, off_t(offset)) }) == 512,
              buffer[257...261].elementsEqual("ustar".utf8) else { return nil }
        // The checksum is the byte sum with its own field read as spaces.
        var sum: UInt64 = 0
        for i in 0..<512 { sum += UInt64((148..<156).contains(i) ? UInt8(ascii: " ") : buffer[i]) }
        guard sum == (decodeSize(buffer[148..<156]) ?? UInt64.max) else { return nil }
        var name = Self.field(buffer[0..<100])
        // Only POSIX ustar has a prefix field; GNU tar keeps other data there.
        if buffer[257...262].elementsEqual("ustar\0".utf8), buffer[263] == UInt8(ascii: "0") {
            let prefix = Self.field(buffer[345..<500])
            if !prefix.isEmpty { name = prefix + "/" + name }
        }
        return Header(type: buffer[156], size: decodeSize(buffer[124..<136]) ?? 0, name: name)
    }

    private static func field<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// The records of a pax extended header (`x`) that hold an extended
    /// attribute: `LIBARCHIVE.xattr.<url-encoded name>=<base64>`, the way
    /// libarchive and macOS `tar` write them.
    static func attributes(_ fd: Int32, at offset: Int64, size: UInt64) -> [(name: String, value: Data)] {
        guard size > 0, size <= 8 << 20, let bytes = try? ZipArchive.read(fd, Int(size), at: offset) else { return [] }
        var result: [(name: String, value: Data)] = []
        var position = 0
        // Each record is `<its length> <key>=<value>` and ends in a line feed.
        while position < bytes.count {
            guard let space = bytes[position...].firstIndex(of: 0x20),
                  let length = Int(String(decoding: bytes[position..<space], as: UTF8.self)),
                  length > space - position, position + length <= bytes.count else { break }
            let line = bytes[(space + 1)..<(position + length)]
            position += length
            guard line.last == 0x0A, let equals = line.firstIndex(of: 0x3D) else { continue }
            let key = String(decoding: line[..<equals], as: UTF8.self)
            for prefix in ["LIBARCHIVE.xattr.", "SCHILY.xattr."] where key.hasPrefix(prefix) {
                let encoded = line[line.index(after: equals)...].dropLast()
                if let name = Self.urlDecoded(String(key.dropFirst(prefix.count))),
                   let value = Self.base64Decoded(String(decoding: encoded, as: UTF8.self)),
                   FileWriter.isRestorable(name) {
                    result.append((name, value))
                }
            }
        }
        return result
    }

    /// libarchive leaves the padding off.
    private static func base64Decoded(_ text: String) -> Data? {
        var text = text
        while text.count % 4 != 0 { text.append("=") }
        return Data(base64Encoded: Data(text.utf8))
    }

    private static func urlDecoded(_ text: String) -> String? {
        guard text.contains("%") else { return text }
        var bytes: [UInt8] = []
        let source = Array(text.utf8)
        var i = 0
        while i < source.count {
            if source[i] == 0x25, i + 2 < source.count,
               let value = UInt8(String(decoding: source[(i + 1)...(i + 2)], as: UTF8.self), radix: 16) {
                bytes.append(value)
                i += 3
            } else {
                bytes.append(source[i])
                i += 1
            }
        }
        return String(bytes: bytes, encoding: .utf8)
    }

    /// Octal field, with GNU base-256 encoding for values too large for octal.
    static func decodeSize<S: Sequence>(_ bytes: S) -> UInt64? where S.Element == UInt8 {
        var value: UInt64 = 0
        var first = true
        for byte in bytes {
            if first {
                first = false
                if byte & 0x80 != 0 {
                    value = UInt64(byte & 0x7F)
                    continue
                }
            }
            if byte == 0 || byte == UInt8(ascii: " ") { continue }
            guard byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "7") else { return nil }
            value = value << 3 | UInt64(byte - UInt8(ascii: "0"))
        }
        return value
    }
}

enum TarReader {
    private static let chunk = 1 << 16

    /// Opens the filters and, unless `rawOnly`, every archive format but the
    /// ones that misfire: mtree's bidder takes almost any text for an archive,
    /// and raw claims whatever is left. Raw is registered on its own only when
    /// nothing else recognised the file: a lone gzip stream is then a stream.
    private static func open(_ archive: OpaquePointer, url: URL, rawOnly: Bool = false, stream: SevenZip.Stream? = nil, literalMetadata: Bool = false) -> Bool {
        if rawOnly {
            archive_read_support_format_raw(archive)
        } else {
            archive_read_support_format_7zip(archive)
            archive_read_support_format_ar(archive)
            archive_read_support_format_cab(archive)
            archive_read_support_format_cpio(archive)
            archive_read_support_format_empty(archive)
            archive_read_support_format_iso9660(archive)
            archive_read_support_format_lha(archive)
            archive_read_support_format_rar(archive)
            archive_read_support_format_rar5(archive)
            archive_read_support_format_tar(archive)
            // Keep AppleDouble sidecars as independent entries for strict conversion.
            if literalMetadata, archive_read_set_options(archive, "tar:!mac-ext") != ARCHIVE_OK { return false }
            archive_read_support_format_warc(archive)
            archive_read_support_format_xar(archive)
            archive_read_support_format_zip(archive)
        }
        archive_read_support_filter_all(archive)
        if let stream {
            // A stream cannot be sought in: libarchive reads it forward through
            // blocking reads, which is why callers run this off the task pool.
            return archive_read_open2(archive, Unmanaged.passUnretained(stream).toOpaque(), nil, streamReader, nil, nil) == ARCHIVE_OK
        }
        return archive_read_open_filename(archive, url.path, chunk) == ARCHIVE_OK
    }

    private static let streamReader: @convention(c) (OpaquePointer?, UnsafeMutableRawPointer?, UnsafeMutablePointer<UnsafeRawPointer?>?) -> Int = { _, context, buffer in
        guard let context, let buffer else { return Int(ARCHIVE_FATAL) }
        let stream = Unmanaged<SevenZip.Stream>.fromOpaque(context).takeUnretainedValue()
        while true {
            let count = read(stream.readEnd, stream.scratch, chunk)
            if count >= 0 {
                // libarchive keeps the pointer until its next call: it is the stream's own buffer.
                buffer.pointee = UnsafeRawPointer(stream.scratch)
                return count
            }
            if errno != EINTR { return Int(ARCHIVE_FATAL) }
        }
    }

    /// What made 7-Zip stop decoding, when it did.
    private static func decodingFailure(_ stream: SevenZip.Stream?) -> ArchiveError? {
        stream?.failure.map { ArchiveError.corrupted($0) }
    }


    private static func advance(_ archive: OpaquePointer) throws -> OpaquePointer? {
        var entryPointer: OpaquePointer?
        let status = archive_read_next_header(archive, &entryPointer)
        if status == ARCHIVE_EOF { return nil }
        guard status == ARCHIVE_OK || status == ARCHIVE_WARN, let entry = entryPointer else {
            throw libarchiveError(archive) { ArchiveError.corrupted($0) }
        }
        return entry
    }

    // MARK: Listing

    /// A zstd frame (`28 B5 2F FD`). zstd is always decoded by 7-Zip here: the
    /// libarchive that ships with macOS only tries it through an external
    /// `zstd` program, which most Macs lack.
    static func isZstandard(_ url: URL) -> Bool {
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var magic: [UInt8] = [0, 0, 0, 0]
        guard magic.withUnsafeMutableBytes({ pread(fd, $0.baseAddress, 4, 0) }) == 4 else { return false }
        return magic == [0x28, 0xB5, 0x2F, 0xFD]
    }

    private static func decoded(_ url: URL, password: SecurePassword?, stop: Stop?) throws -> SevenZip.Stream? {
        try isZstandard(url) ? SevenZip.Stream(url: url, password: password, stop: stop) : nil
    }

    /// Set by the owner of a job that was cancelled. A reader on a dispatch
    /// thread has no task of its own, so it polls this where a task would
    /// check its cancellation.
    final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false

        private var cancelChild: (@Sendable () -> Void)?

        func register(_ cancel: @escaping @Sendable () -> Void) {
            lock.lock()
            cancelChild = cancel
            let cancelled = value
            lock.unlock()
            if cancelled { cancel() }
        }

        func stop() {
            lock.lock()
            value = true
            let cancel = cancelChild
            lock.unlock()
            cancel?()
        }

        var isSet: Bool {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    private static func checkCancelled(_ stop: Stop?) throws {
        if stop?.isSet == true { throw CancellationError() }
        try Task.checkCancellation()
    }

    /// Lists the archive. A zstd-compressed file is decoded by 7-Zip while it
    /// is read, so this blocks on a pipe for as long as the decoding takes.
    static func list(url: URL, password: SecurePassword? = nil, stop: Stop? = nil, literalMetadata: Bool = false) throws -> TarListing {
        // Every pass needs a stream of its own: a pipe is read once.
        let stream = try decoded(url, password: password, stop: stop)
        defer { stream?.shutDown() }
        do {
            return try list(url: url, rawOnly: false, stream: stream, stop: stop, literalMetadata: literalMetadata)
        } catch let error as ArchiveError {
            if case .corrupted(let detail) = error, detail.lowercased().contains("unrecognized") {
                // Nothing recognised it: a lone compressed stream, then.
                stream?.shutDown()
                let raw = try decoded(url, password: password, stop: stop)
                defer { raw?.shutDown() }
                return try list(url: url, rawOnly: true, stream: raw, stop: stop, literalMetadata: literalMetadata)
            }
            throw decodingFailure(stream) ?? error
        }
    }

    private static func list(url: URL, rawOnly: Bool, stream: SevenZip.Stream?, stop: Stop?, literalMetadata: Bool) throws -> TarListing {
        let archive: OpaquePointer = archive_read_new()
        defer { archive_read_free(archive) }
        guard open(archive, url: url, rawOnly: rawOnly, stream: stream, literalMetadata: literalMetadata) else {
            throw decodingFailure(stream) ?? libarchiveError(archive) { ArchiveError.corrupted($0) }
        }
        var entries: [Entry] = []
        var keptOrdinals: [Int] = []
        var headerOffsets: [Int64] = []
        var modes: [mode_t] = []
        var hardlinks: Set<Int> = []
        var skipped = false
        var isStream = false
        var isTar = false
        var uncompressed = true
        var formatName = ""
        var filterName = ""
        var damage: String?
        var ordinal = 0
        while true {
            try checkCancelled(stop)
            guard let pointer = try advance(archive) else { break }
            defer { ordinal += 1 }
            headerOffsets.append(archive_read_header_position(archive))
            let kind = archive_entry_filetype(pointer) & fileTypeMask
            if ordinal == 0 {
                let base = archive_format(archive) & ARCHIVE_FORMAT_BASE_MASK
                isStream = base == ARCHIVE_FORMAT_RAW
                isTar = base == ARCHIVE_FORMAT_TAR
                let count = Int(archive_filter_count(archive))
                // A piped archive arrives decoded: it is the file it came from that is compressed.
                uncompressed = count == 1 && stream == nil
                formatName = archive_format_name(archive).map { String(cString: $0) } ?? ""
                // The stack ends in "none", the format's own reader; whatever else is
                // on it is a compression layer, named after what it undoes.
                let filters = (0..<count).compactMap { archive_filter_name(archive, Int32($0)).map { String(cString: $0) } }
                filterName = filters.first { $0 != "none" } ?? ""
                if isStream, uncompressed {
                    // Raw takes any file for content. Without a compression layer this
                    // is no archive at all, and the caller must hear that.
                    throw ArchiveError.unsupportedFormat
                }
            }
            if isStream {
                let name = streamName(url)
                // A stream announces no size: it has one only once it has been read
                // through, which also tells a cut-short download from a whole one.
                var total: UInt64 = 0
                var buffer: UnsafeRawPointer?
                var length = 0
                var offset: Int64 = 0
                while true {
                    try checkCancelled(stop)
                    let status = archive_read_data_block(archive, &buffer, &length, &offset)
                    if status == ARCHIVE_EOF { break }
                    if status != ARCHIVE_OK {
                        damage = archive_error_string(archive).map { String(cString: $0) } ?? "truncated stream"
                        break
                    }
                    total &+= UInt64(length)
                }
                let modified = archive_entry_mtime(pointer)
                entries.append(Entry(
                    id: 0, rawName: Array(name.utf8), path: name, isDirectory: false, isSymlink: false,
                    isEncrypted: false, encodingRepaired: false, isUnsafe: false, depth: 1,
                    size: total, packedSize: 0, modified: modified > 0 ? Int64(modified) : nil, linkTarget: nil
                ))
                keptOrdinals.append(0)
                modes.append(0o644)
                break
            }
            // Sockets, devices and FIFOs have no place on a user's disk.
            let isSymlink = kind == symlinkType
            // A hard link has no type of its own: tar only says that it is one.
            let hardlink = isSymlink ? nil : archive_entry_hardlink(pointer)
            guard let pathPointer = archive_entry_pathname(pointer),
                  hardlink != nil || kind == directoryType || kind == regularType || kind == symlinkType else {
                skipped = true
                archive_read_data_skip(archive)
                continue
            }
            let isDirectory = kind == directoryType
            let isRegular = kind == regularType
            let (path, safe, depth) = PathNormalizer.normalize(String(cString: pathPointer), isDirectory: isDirectory)
            guard !path.isEmpty else {
                archive_read_data_skip(archive)
                continue
            }
            let originalName = String(cString: pathPointer)
            if ![path, path + "/", "./" + path, "./" + path + "/"].contains(originalName) { skipped = true }
            let size = isRegular && hardlink == nil ? max(0, archive_entry_size(pointer)) : 0
            let mtime = archive_entry_mtime(pointer)
            let target: String? = isSymlink
                ? archive_entry_symlink(pointer).map { String(cString: $0) }
                : hardlink.map { String(cString: $0) }
            if hardlink != nil { hardlinks.insert(entries.count) }
            // A link that leaves the extraction is listed like any other; whether
            // it is written is decided by the one policy every path shares.
            entries.append(Entry(
                id: entries.count, rawName: Array(path.utf8), path: path,
                isDirectory: isDirectory, isSymlink: isSymlink, isEncrypted: archive_entry_is_encrypted(pointer) > 0, encodingRepaired: false,
                isUnsafe: !safe, depth: depth, size: UInt64(size), packedSize: UInt64(size),
                modified: mtime > 0 ? Int64(mtime) : nil, linkTarget: target
            ))
            keptOrdinals.append(ordinal)
            modes.append(mode_t(archive_entry_perm(pointer)))
            archive_read_data_skip(archive)
        }
        // The decoder ran to the end of the file: whatever it complained about
        // on the way (a download cut short) is damage, not a reason to hide the rest.
        if let stream, stream.wait() != 0 {
            let failure = stream.failure ?? "truncated stream"
            if entries.isEmpty { throw ArchiveError.corrupted(failure) }
            damage = damage ?? failure
        }
        return TarListing(
            url: url, entries: entries, rawOrdinals: keptOrdinals, headerOffsets: headerOffsets, modes: modes,
            hardlinks: hardlinks, skippedUnsafeHeaders: skipped, literalMetadata: literalMetadata,
            isStream: isStream, isTar: isTar, uncompressed: uncompressed,
            formatName: formatName, filterName: filterName, damage: damage, isPiped: stream != nil
        )
    }

    /// `data.csv.gz` is listed as its inner name `data.csv`.
    static func streamName(_ url: URL) -> String {
        let name = url.lastPathComponent
        let lower = name.lowercased()
        let suffixes = [".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst", ".tar.zstd", ".gz", ".bz2", ".bz", ".xz", ".zst", ".zstd", ".gzip", ".lz"]
        for suffix in suffixes where lower.hasSuffix(suffix) {
            return String(name.dropLast(suffix.count))
        }
        return name
    }

    // MARK: Reading one entry

    static func data(
        url: URL, listing: TarListing, entry: Entry, maxBytes: UInt64, password: SecurePassword? = nil, stop: Stop? = nil
    ) throws -> Data {
        var data = Data()
        try stream(url: url, listing: listing, entry: entry, maxBytes: maxBytes, password: password, stop: stop) {
            data.append(contentsOf: $0)
        }
        return data
    }

    /// Streams the member's bytes through `sink`: straight from the file for a
    /// plain tar, otherwise by skipping the members before it.
    static func stream(
        url: URL, listing: TarListing, entry: Entry, maxBytes: UInt64, password: SecurePassword? = nil,
        stop: Stop? = nil, _ sink: (UnsafeRawBufferPointer) throws -> Void
    ) throws {
        guard !entry.isUnsafe, entry.isRegularFile else { throw ArchiveError.unsafePath(entry.path) }
        guard entry.size <= maxBytes else { throw ArchiveError.resourceLimit("entry larger than \(maxBytes) bytes") }
        var fd: Int32 = -1
        if !listing.isPiped {
            fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
            guard fd >= 0 else { throw ArchiveError.io("open") }
        }
        defer { if fd >= 0 { close(fd) } }

        if let start = listing.member(of: entry, fd: fd)?.start {
            var buffer = [UInt8](repeating: 0, count: chunk)
            var remaining = Int(entry.size)
            var position = start
            while remaining > 0 {
                try checkCancelled(stop)
                try buffer.withUnsafeMutableBytes { raw in
                    let n = pread(fd, raw.baseAddress, min(remaining, chunk), off_t(position))
                    guard n > 0 else { throw ArchiveError.corrupted("truncated member") }
                    try sink(UnsafeRawBufferPointer(rebasing: raw[..<n]))
                    position += Int64(n)
                    remaining -= n
                }
            }
            return
        }

        let stream = try listing.isPiped ? SevenZip.Stream(url: url, password: password, stop: stop) : nil
        defer { stream?.shutDown() }
        let archive: OpaquePointer = archive_read_new()
        defer { archive_read_free(archive) }
        guard open(archive, url: url, rawOnly: listing.isStream, stream: stream, literalMetadata: listing.literalMetadata) else {
            throw decodingFailure(stream) ?? libarchiveError(archive) { ArchiveError.corrupted($0) }
        }
        let target = listing.rawOrdinals[entry.id]
        var ordinal = 0
        var current: OpaquePointer?
        while ordinal <= target {
            try checkCancelled(stop)
            current = try advance(archive)
            guard current != nil else { throw ArchiveError.corrupted("member missing") }
            if ordinal < target { archive_read_data_skip(archive) }
            ordinal += 1
        }
        let sparse = current.map { archive_entry_sparse_count($0) > 0 } ?? false
        var produced: UInt64 = 0
        func fillHole(to end: UInt64) throws {
            guard end != produced else { return }
            guard sparse, end > produced, end <= entry.size, end <= maxBytes else {
                throw ArchiveError.corrupted("invalid sparse offset")
            }
            let zeros = [UInt8](repeating: 0, count: chunk)
            try zeros.withUnsafeBytes { raw in
                while produced < end {
                    try checkCancelled(stop)
                    let count = Int(min(UInt64(chunk), end - produced))
                    try sink(UnsafeRawBufferPointer(rebasing: raw[..<count]))
                    produced += UInt64(count)
                }
            }
        }
        var buffer: UnsafeRawPointer?
        var length = 0
        var offset: Int64 = 0
        while true {
            try checkCancelled(stop)
            let status = archive_read_data_block(archive, &buffer, &length, &offset)
            if status == ARCHIVE_EOF { break }
            guard status == ARCHIVE_OK else { throw libarchiveError(archive) { ArchiveError.corrupted($0) } }
            guard offset >= 0, length >= 0, !sparse || (UInt64(offset) <= entry.size && UInt64(length) <= entry.size - UInt64(offset)) else {
                throw ArchiveError.corrupted("invalid block")
            }
            try fillHole(to: UInt64(offset))
            produced += UInt64(length)
            guard produced <= maxBytes else { throw ArchiveError.resourceLimit("entry larger than \(maxBytes) bytes") }
            try sink(UnsafeRawBufferPointer(start: buffer, count: length))
        }
        if sparse { try fillHole(to: entry.size) }
        if !listing.isStream, produced != entry.size { throw ArchiveError.corrupted("size mismatch") }
    }

    // MARK: Extraction

    /// Sequential extraction of what cannot be copied straight from the file:
    /// compressed tar, lone streams, formats such as AR or LHA. libarchive does
    /// the reading; files go through the same root writer as ZIP, so they get
    /// the same collision handling and cost one `open`, `write` and `close`.
    ///
    /// libarchive folds macOS sidecars (`._name`) into the entry they describe
    /// and offers no public way to read them back, so a tar made on a Mac loses
    /// its Finder tags and icons here (the files themselves are complete).
    /// With `root` nil nothing is written and every member is read to its end
    /// through `discarding` instead: that is what testing a tar amounts to.
    static func extractSequential(
        listing: TarListing, selection: Set<Int>?, into root: ExtractionRoot?,
        stats: ExtractionStats, progress: @escaping ProgressHandler, password: SecurePassword? = nil, stop: Stop? = nil,
        discarding: FileWriter? = nil
    ) throws -> ExtractionReport {
        let url = listing.url
        let stream = try listing.isPiped ? SevenZip.Stream(url: url, password: password, stop: stop) : nil
        defer { stream?.shutDown() }
        let archive: OpaquePointer = archive_read_new()
        defer { archive_read_free(archive) }
        guard open(archive, url: url, rawOnly: listing.isStream, stream: stream, literalMetadata: listing.literalMetadata) else {
            throw decodingFailure(stream) ?? libarchiveError(archive) { ArchiveError.corrupted($0) }
        }
        var selected = 0
        for entry in listing.entries where selection?.contains(entry.id) ?? true {
            if entry.isUnsafe { stats.addSkippedUnsafe() } else { selected += 1 }
        }
        let compressedSize = (try? FileVersion(url).size) ?? 0
        var folders: [(path: String, mode: mode_t, modified: Int64?)] = []
        var lastReport = Date.distantPast
        var ordinal = 0
        var kept = 0
        while true {
            try checkCancelled(stop)
            guard let pointer = try advance(archive) else { break }
            defer { ordinal += 1 }
            // Not every raw header produced a listed entry, so skip until they line up.
            guard kept < listing.rawOrdinals.count, listing.rawOrdinals[kept] == ordinal else {
                archive_read_data_skip(archive)
                continue
            }
            let member = listing.entries[kept]
            kept += 1
            let isSelected = selection?.contains(member.id) ?? true
            if isSelected { stats.setCurrentEntry(member.path) }
            if !isSelected || member.isUnsafe {
                archive_read_data_skip(archive)
                continue
            }
            do {
                try checkCancelled(stop)
                let mode = mode_t(archive_entry_perm(pointer))
                if member.isDirectory {
                    if let root {
                        try root.ensureDirectory(member.path)
                        folders.append((member.path, mode, member.modified))
                    }
                } else if member.isSymlink {
                    guard let target = member.linkTarget, member.hasInternalLinkTarget(target) else {
                        stats.addSkippedLink()
                        archive_read_data_skip(archive)
                        continue
                    }
                    try root?.symlink(member.path, target: target)
                } else if let target = member.linkTarget {
                    try root?.hardlink(member.path, to: target)
                } else if let discarding {
                    _ = try copyData(archive, to: discarding, entry: pointer, verifying: true)
                } else if let root {
                    try root.write(member.path, entryID: member.id, mode: mode & 0o777, modified: member.modified, stats: stats) { writer in
                        for attribute in try copyData(archive, to: writer, entry: pointer) {
                            writer.setExtendedAttribute(attribute.name, attribute.value)
                        }
                    }
                }
                if !member.isDirectory { stats.addFile(); stats.addBytes(member.size) }
            } catch is CancellationError {
                throw ArchiveError.cancelled
            } catch let error as ArchiveError {
                if ParallelExtractor.isFatal(error) { throw error }
                stats.addProblem(member.path, ParallelExtractor.reason(error))
            } catch let error {
                throw error
            }
            let now = Date()
            if now.timeIntervalSince(lastReport) > 0.08 {
                lastReport = now
                let snapshot = stats.snapshot
                let done = UInt64(max(0, archive_filter_bytes(archive, 0)))
                progress(Progress(completedBytes: min(done, compressedSize), totalBytes: compressedSize, completedItems: snapshot.files, totalItems: selected, currentEntryPath: stats.currentEntryPath))
            }
        }
        // Deepest first: a folder's time must not change while its children are written.
        for folder in folders.reversed() { root?.fixUp(folder.path, mode: folder.mode, modified: folder.modified) }
        if let stream, stream.wait() != 0, let failure = stream.failure { stats.addProblem("", failure) }
        let snapshot = stats.snapshot
        progress(Progress(completedBytes: compressedSize, totalBytes: compressedSize, completedItems: snapshot.files, totalItems: selected, currentEntryPath: stats.currentEntryPath))
        return snapshot
    }

    /// Streams the member's blocks into the file, seeking where a sparse member skips.
    private static func copyData(_ archive: OpaquePointer, to writer: FileWriter, entry: OpaquePointer, verifying: Bool = false) throws -> [(name: String, value: Data)] {
        var buffer: UnsafeRawPointer?
        var length = 0
        var offset: Int64 = 0
        var position: Int64 = 0
        let sparse = archive_entry_sparse_count(entry) > 0
        let logicalSize = archive_entry_size(entry)
        while true {
            let status = archive_read_data_block(archive, &buffer, &length, &offset)
            if status == ARCHIVE_EOF { break }
            guard status == ARCHIVE_OK else { throw libarchiveError(archive) { ArchiveError.corrupted($0) } }
            guard offset >= position, length >= 0,
                  sparse ? (offset <= logicalSize && Int64(length) <= logicalSize - offset) : offset == position else {
                throw ArchiveError.corrupted("invalid block")
            }
            if offset != position {
                try writer.seek(offset)
                position = offset
            }
            try writer.write(UnsafeRawBufferPointer(start: buffer, count: length))
            position += Int64(length)
        }
        if sparse, !verifying {
            guard logicalSize >= position, ftruncate(writer.descriptor, logicalSize) == 0 else { throw ArchiveError.io("truncate sparse file") }
        } else if !sparse, archive_entry_size_is_set(entry) != 0, position != logicalSize {
            throw ArchiveError.corrupted("size mismatch")
        }
        // Extended attributes travel as pax records (Finder tags in tarballs from other Macs).
        var attributes: [(name: String, value: Data)] = []
        guard archive_entry_xattr_count(entry) > 0 else { return attributes }
        archive_entry_xattr_reset(entry)
        var name: UnsafePointer<CChar>?
        var value: UnsafeRawPointer?
        var size = 0
        while archive_entry_xattr_next(entry, &name, &value, &size) == ARCHIVE_OK {
            guard let name, let value, size > 0, FileWriter.isRestorable(String(cString: name)) else { continue }
            attributes.append((String(cString: name), Data(bytes: value, count: size)))
        }
        return attributes
    }

}
