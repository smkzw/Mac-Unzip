import Foundation

/// Little-endian fields read from the directory buffer.
extension Array where Element == UInt8 {
    func u16(_ offset: Int) -> UInt16 {
        withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self) }
    }

    func u32(_ offset: Int) -> UInt32 {
        withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
    }

    func u64(_ offset: Int) -> UInt64 {
        withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self) }
    }
}

/// Read-only view of a ZIP central directory.
///
/// Immutable after init, so one instance can be shared by any number of
/// parallel readers. Only the directory itself is read; entry data is read
/// later, per entry, straight from the file descriptor.
public final class ZipArchive: @unchecked Sendable {
    public struct Raw: Sendable {
        public var flags: UInt16
        public var method: UInt16
        public var crc: UInt32
        public var compressedSize: UInt64
        public var size: UInt64
        public var attributes: UInt32
        public var localHeaderOffset: Int64
        /// Both are relative to the central-directory buffer.
        var nameOffset: Int
        var nameLength: Int
        public var dosTime: UInt16
        public var dosDate: UInt16
        public var extendedTime: Int64?

        public var isEncrypted: Bool { flags & 0b1 != 0 }
        /// WinZip AES: the directory names method 99 and carries the real one in an extra field.
        public var usesAES: Bool { method == 99 }
        public var usesUTF8Name: Bool { flags & 0x800 != 0 }
        /// Unix mode bits, meaningful only when the entry was created on a Unix-like host.
        public var unixMode: mode_t { mode_t((attributes >> 16) & 0xFFFF) }
        public var isSymlink: Bool { unixMode & 0o170000 == 0o120000 }
        public var isDirectory: Bool { attributes & 0x10 != 0 || unixMode & 0o170000 == 0o040000 }
    }

    public let url: URL
    public let version: FileVersion
    public let rawEntries: [Raw]
    private let fd: Int32
    private let directory: [UInt8]
    /// Offset of the central directory: nothing past it is entry data.
    let dataEnd: Int64

    var descriptor: Int32 { fd }

    public var count: Int { rawEntries.count }

    public convenience init(url: URL) throws {
        try self.init(url: url, version: FileVersion(url))
    }

    init(url: URL, version: FileVersion) throws {
        self.url = url
        self.version = version
        let opened = url.withUnsafeFileSystemRepresentation { $0.map { open($0, O_RDONLY | O_CLOEXEC) } ?? -1 }
        guard opened >= 0 else { throw ArchiveError.io("open") }
        var openDescriptor: Int32? = opened
        defer { if let openDescriptor { close(openDescriptor) } }

        var st = stat()
        guard fstat(opened, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size >= 22 else {
            throw ArchiveError.corrupted("not a ZIP file")
        }
        let layout = try Self.parse(opened, size: Int(st.st_size))
        fd = opened
        openDescriptor = nil
        directory = layout.bytes
        rawEntries = layout.entries
        dataEnd = layout.start
    }

    deinit { close(fd) }

    /// Name exactly as stored in the central directory.
    public func rawName(_ index: Int) -> [UInt8] {
        let entry = rawEntries[index]
        return Array(directory[entry.nameOffset..<entry.nameOffset + entry.nameLength])
    }

    // MARK: - Central directory parsing

    private struct Layout {
        var bytes: [UInt8] = []
        var entries: [Raw] = []
        var start: Int64 = 0
    }

    static func read(_ fd: Int32, _ length: Int, at offset: Int64) throws -> [UInt8] {
        guard length >= 0 else { throw ArchiveError.corrupted("bad offset") }
        var buffer = [UInt8](repeating: 0, count: length)
        try buffer.withUnsafeMutableBytes { raw in
            var filled = 0
            while filled < length {
                let n = pread(fd, raw.baseAddress!.advanced(by: filled), length - filled, off_t(offset) + off_t(filled))
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { throw ArchiveError.corrupted("unexpected end of file") }
                filled += n
            }
        }
        return buffer
    }

    private static func parse(_ fd: Int32, size: Int) throws -> Layout {
        // The tail holds the end-of-central-directory record (and its 64 KiB comment).
        let tailLength = min(size, 22 + 65_536)
        let tail = try read(fd, tailLength, at: Int64(size - tailLength))
        let tailStart = size - tailLength
        func u16(_ o: Int) -> UInt16 { tail.u16(o - tailStart) }
        func u32(_ o: Int) -> UInt32 { tail.u32(o - tailStart) }

        var eocd = -1
        let expected = size - 22 - Int(u16(size - 2))
        if expected >= tailStart, u32(expected) == 0x06054B50 {
            eocd = expected
        } else {
            // A signature alone is not enough (archived zips contain their own):
            // the comment length must reach exactly to the end of the file.
            var i = size - 22
            while i >= tailStart {
                if u32(i) == 0x06054B50, i + 22 + Int(u16(i + 20)) == size {
                    eocd = i
                    break
                }
                i -= 1
            }
        }
        guard eocd >= 0 else { throw ArchiveError.corrupted("missing directory") }

        var total = UInt64(u16(eocd + 10))
        var directorySize = UInt64(u32(eocd + 12))
        var directoryOffset = UInt64(u32(eocd + 16))
        // A non-zero disk number marks a spanning archive (.z01 + .zip), which 7-Zip handles.
        guard u16(eocd + 4) == 0 || u16(eocd + 4) == 0xFFFF else {
            throw ArchiveError.corrupted("spanning archive")
        }
        if total == 0xFFFF || directorySize == 0xFFFFFFFF || directoryOffset == 0xFFFFFFFF {
            guard eocd >= 20 else { throw ArchiveError.corrupted("missing ZIP64 locator") }
            let locator = try read(fd, 20, at: Int64(eocd - 20))
            guard locator.u32(0) == 0x07064B50 else { throw ArchiveError.corrupted("missing ZIP64 locator") }
            let offset = locator.u64(8)
            guard offset <= UInt64(Int64.max), offset <= UInt64(eocd - 20),
                  UInt64(eocd - 20) - offset >= 56 else {
                throw ArchiveError.corrupted("ZIP64 record out of bounds")
            }
            let record = Int64(offset)
            let zip64 = try read(fd, 56, at: record)
            guard zip64.u32(0) == 0x06064B50 else {
                throw ArchiveError.corrupted("bad ZIP64 record")
            }
            total = zip64.u64(32)
            directorySize = zip64.u64(40)
            directoryOffset = zip64.u64(48)
        }
        guard total <= 4_000_000, directorySize <= 512 << 20, directorySize <= UInt64(eocd), directoryOffset <= UInt64(eocd) else {
            throw ArchiveError.corrupted("directory too large")
        }

        func isDirectory(_ offset: Int) -> Bool {
            guard offset >= 0, offset + 4 <= eocd else { return false }
            guard let probe = try? read(fd, 4, at: Int64(offset)), probe.count == 4 else { return false }
            return probe.u32(0) == 0x02014B50
        }
        var start = Int(directoryOffset)
        if !isDirectory(start) {
            // Data prepended by a self-extractor shifts every stored offset.
            let shifted = eocd - Int(directorySize)
            guard isDirectory(shifted) else { throw ArchiveError.corrupted("directory out of bounds") }
            start = shifted
        }
        let shift = Int64(start) - Int64(directoryOffset)

        let b = try read(fd, Int(directorySize), at: Int64(start))
        func d16(_ o: Int) -> UInt16 { b.u16(o) }
        func d32(_ o: Int) -> UInt32 { b.u32(o) }
        func d64(_ o: Int) -> UInt64 { b.u64(o) }

        var entries: [Raw] = []
        entries.reserveCapacity(Int(total))
        var p = 0
        let end = b.count
        for _ in 0..<total {
            guard p + 46 <= end, d32(p) == 0x02014B50 else { throw ArchiveError.corrupted("bad directory entry") }
            let nameLength = Int(d16(p + 28)), extraLength = Int(d16(p + 30)), commentLength = Int(d16(p + 32))
            guard p + 46 + nameLength + extraLength + commentLength <= end else {
                throw ArchiveError.corrupted("truncated directory entry")
            }
            let offsetField = d32(p + 42)
            var e = Raw(
                flags: d16(p + 8), method: d16(p + 10), crc: d32(p + 16),
                compressedSize: UInt64(d32(p + 20)), size: UInt64(d32(p + 24)),
                attributes: d32(p + 38), localHeaderOffset: Int64(offsetField) + shift,
                nameOffset: p + 46, nameLength: nameLength,
                dosTime: d16(p + 12), dosDate: d16(p + 14), extendedTime: nil
            )
            // Extra fields: ZIP64 sizes and the extended timestamp.
            var x = p + 46 + nameLength
            let extraEnd = x + extraLength
            while x + 4 <= extraEnd {
                let id = d16(x), length = Int(d16(x + 2))
                guard x + 4 + length <= extraEnd else { break }
                if id == 0x0001 {
                    var q = x + 4
                    let fieldEnd = q + length
                    if e.size == 0xFFFFFFFF, q + 8 <= fieldEnd { e.size = d64(q); q += 8 }
                    if e.compressedSize == 0xFFFFFFFF, q + 8 <= fieldEnd { e.compressedSize = d64(q); q += 8 }
                    if offsetField == 0xFFFFFFFF, q + 8 <= fieldEnd { e.localHeaderOffset = Int64(d64(q)) + shift }
                } else if id == 0x5455, length >= 5, b[x + 4] & 1 != 0 {
                    e.extendedTime = Int64(d32(x + 5))
                }
                x += 4 + length
            }
            entries.append(e)
            p += 46 + nameLength + extraLength + commentLength
        }
        return Layout(bytes: b, entries: entries, start: Int64(start))
    }
}

// MARK: - Display entries

/// Turns raw central-directory records into display entries: names decoded
/// with one encoding chosen for the whole archive, paths normalized, unsafe
/// members flagged.
enum ZipEntryDecoder {
    static func entries(_ zip: ZipArchive, encodingOverride: LegacyEncodingPreference = .automatic) -> [Entry] {
        let detector = EncodingDetector()
        let zone = TimeFormat.Zone.shared
        // Names without the UTF-8 flag decide the encoding for all of them; pure
        // ASCII names vote for nothing because they read the same everywhere.
        var legacy: [(bytes: [UInt8], utf8: Bool)] = []
        if encodingOverride == .automatic {
            for i in 0..<zip.count where !zip.rawEntries[i].usesUTF8Name {
                let name = zip.rawName(i)
                if name.contains(where: { $0 >= 0x80 }) { legacy.append((name, false)) }
            }
        }
        let preference = legacy.isEmpty
            ? encodingOverride
            : detector.archiveEncoding(names: legacy, override: encodingOverride)
        var result: [Entry] = []
        result.reserveCapacity(zip.count)
        for i in 0..<zip.count {
            result.append(entry(zip, i, detector: detector, preference: preference, zone: zone))
        }
        return result
    }

    static func entry(
        _ zip: ZipArchive, _ i: Int, detector: EncodingDetector, preference: LegacyEncodingPreference, zone: TimeFormat.Zone
    ) -> Entry {
        let raw = zip.rawEntries[i]
        let nameBytes = zip.rawName(i)
        let decoded: String
        let repaired: Bool
        if nameBytes.allSatisfy({ $0 < 0x80 }) {
            // ASCII reads the same in every encoding.
            decoded = String(decoding: nameBytes, as: UTF8.self)
            repaired = false
        } else {
            // The UTF-8 flag is authoritative per entry; the archive-wide choice
            // only decides entries stored without it.
            let detection = detector.detect(
                rawBytes: nameBytes, usesUTF8Flag: raw.usesUTF8Name,
                override: raw.usesUTF8Name ? .automatic : preference
            )
            decoded = detection.decodedName
            // Repaired means read in another encoding. Bytes that are UTF-8 without
            // the flag (what the `zip` command writes) come out exactly as stored.
            repaired = !raw.usesUTF8Name && Array(decoded.utf8) != nameBytes
        }
        let isDirectory = raw.isDirectory || nameBytes.last == UInt8(ascii: "/")
        let (path, safe, depth) = PathNormalizer.normalize(decoded, isDirectory: isDirectory)
        return Entry(
            id: i,
            rawName: nameBytes,
            path: path,
            isDirectory: isDirectory,
            isSymlink: raw.isSymlink,
            isEncrypted: raw.isEncrypted,
            encodingRepaired: repaired,
            isUnsafe: !safe,
            depth: depth,
            size: raw.isSymlink || isDirectory ? 0 : raw.size,
            packedSize: raw.compressedSize,
            modified: raw.extendedTime ?? TimeFormat.unixTime(date: raw.dosDate, time: raw.dosTime, zone: zone),
            linkTarget: nil
        )
    }
}

/// Local time as stored by archive tools, converted to Unix seconds.
enum TimeFormat {
    /// The local time zone's offset, remembered per day. Listing an archive
    /// with 100,000 entries must not ask the time zone 100,000 times.
    final class Zone: @unchecked Sendable {
        static let shared = Zone()
        private let lock = NSLock()
        private var offsets: [Int: Int] = [:]

        func offset(days: Int) -> Int {
            lock.lock()
            defer { lock.unlock() }
            if let known = offsets[days] { return known }
            let noon = Date(timeIntervalSince1970: TimeInterval(days) * 86_400 + 43_200)
            let offset = TimeZone.current.secondsFromGMT(for: noon)
            if offsets.count > 4_096 { offsets.removeAll(keepingCapacity: true) }
            offsets[days] = offset
            return offset
        }
    }

    /// `2026-12-10 00:23:21.0975410` (7-Zip lists local time with a fraction).
    static func unixTime<S: StringProtocol>(_ text: S) -> Int64? {
        text.utf8.withContiguousStorageIfAvailable { buffer in
            guard buffer.count >= 19 else { return nil }
            return unixTime(buffer.baseAddress!, zone: .shared)
        } ?? {
            let bytes = Array(text.utf8)
            guard bytes.count >= 19 else { return nil }
            return bytes.withUnsafeBufferPointer { unixTime($0.baseAddress!, zone: .shared) }
        }()
    }

    /// Reads the 19 leading bytes `yyyy-MM-dd HH:mm:ss`.
    static func unixTime(_ b: UnsafeRawBufferPointer, at start: Int, zone: Zone) -> Int64? {
        guard start >= 0, start + 19 <= b.count else { return nil }
        return unixTime(b.baseAddress! + start, zone: zone)
    }

    private static func unixTime(_ p: UnsafeRawPointer, zone: Zone) -> Int64? {
        func pair(_ k: Int) -> Int? {
            let tens = p.loadUnaligned(fromByteOffset: k, as: UInt8.self), ones = p.loadUnaligned(fromByteOffset: k + 1, as: UInt8.self)
            guard tens >= 48, tens <= 57, ones >= 48, ones <= 57 else { return nil }
            return Int(tens - 48) * 10 + Int(ones - 48)
        }
        guard let millennium = pair(0), let yearTail = pair(2), let month = pair(5), let day = pair(8),
              let hour = pair(11), let minute = pair(14), let second = pair(17),
              month >= 1, month <= 12, day >= 1, day <= 31, hour <= 23, minute <= 59, second <= 60 else { return nil }
        let year = millennium * 100 + yearTail
        guard year >= 1601 else { return nil }
        return unixTime(year: year, month: month, day: day, hour: hour, minute: minute, second: second, zone: zone)
    }

    /// Days from the civil date (Howard Hinnant's algorithm), then local time to Unix.
    static func unixTime(
        year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int, zone: Zone = Zone.shared
    ) -> Int64 {
        let y = month <= 2 ? year - 1 : year
        let era = y / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146_097 + doe - 719_468
        let asUTC = Int64(days) * 86_400 + Int64(hour) * 3_600 + Int64(minute) * 60 + Int64(second)
        return asUTC - Int64(zone.offset(days: days))
    }

    /// DOS date/time is local time on the machine that wrote the archive.
    static func unixTime(date: UInt16, time: UInt16, zone: Zone = Zone.shared) -> Int64? {
        unixTime(
            year: Int((date >> 9) & 0x7F) + 1980, month: Int((date >> 5) & 0xF), day: Int(date & 0x1F),
            hour: Int(time >> 11), minute: Int((time >> 5) & 0x3F), second: Int(time & 0x1F) * 2, zone: zone
        )
    }
}

/// Cleans an archive member path for display and for use on disk.
enum PathNormalizer {
    /// Returns the normalized path, whether it is safe to materialize, and how
    /// many components it has.
    static func normalize(_ raw: String, isDirectory: Bool) -> (String, Bool, UInt16) {
        let text = isDirectory && raw.hasSuffix("/") ? String(raw.dropLast()) : raw
        guard !text.isEmpty else { return ("", false, 0) }
        // The common case needs no allocation: already clean and obviously safe.
        let (clean, depth) = isClean(text)
        if clean { return (text, true, depth) }
        var safe = true
        var parts: [Substring] = []
        for part in text.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { safe = false }
            parts.append(part)
        }
        let path = parts.joined(separator: "/")
        if path.isEmpty { return ("", false, 0) }
        do {
            try ArchivePathPolicy().validate(path)
        } catch {
            safe = false
        }
        return (path, safe, UInt16(parts.count))
    }

    /// One pass over the UTF-8 bytes for everything the path policy forbids:
    /// absolute paths, empty or `.`/`..` components, control characters and
    /// components longer than 255 characters.
    static func isClean(_ text: String) -> (clean: Bool, depth: UInt16) {
        var scalars = 0
        var components = 1
        var startOfComponent = true
        var dots = 0
        for byte in text.utf8 {
            if byte == UInt8(ascii: "/") {
                if scalars == 0 || dots == 1 || dots == 2 { return (false, 0) }
                scalars = 0
                components += 1
                startOfComponent = true
                dots = 0
                continue
            }
            if byte < 0x20 || byte == 0x7F { return (false, 0) }
            if startOfComponent {
                startOfComponent = false
                dots = byte == UInt8(ascii: ".") ? 1 : 0
            } else if byte == UInt8(ascii: ".") {
                if dots > 0 { dots += 1 }
            } else {
                dots = 0
            }
            if byte & 0xC0 != 0x80 {
                scalars += 1
                if scalars > 255 { return (false, 0) }
            }
        }
        return (scalars > 0 && dots != 1 && dots != 2, UInt16(components))
    }
}

extension ZipArchive {
    /// Some writers (notably Python writestr) store just rwx without S_IFREG.
    /// A directory marker, special bits or an incompatible type must not be
    /// reinterpreted as an ordinary file when rebuilding.
    var hasSafeProtectionModes: Bool {
        rawEntries.allSatisfy { raw in
            let mode = raw.unixMode
            let directoryName = raw.nameLength > 0 && directory[raw.nameOffset + raw.nameLength - 1] == 47
            let folder = raw.isDirectory || directoryName
            let required: mode_t = folder ? 0o500 : 0o400
            if mode == 0 { return true } // DOS attributes only
            let kind = mode & S_IFMT
            guard mode & 0o7000 == 0, mode & required == required else { return false }
            return folder ? kind == S_IFDIR : kind == S_IFREG || kind == 0
        }
    }

    func safeForReplacement() throws -> Bool {
        let tail = try Self.read(fd, 22, at: Int64(version.size) - 22)
        guard tail.u32(0) == 0x06054B50, tail.u16(4) == 0, tail.u16(6) == 0,
              tail.u16(8) == tail.u16(10), tail.u16(20) == 0,
              rawEntries.map(\.localHeaderOffset).min() == 0 else { return false }
        func knownFields(_ bytes: [UInt8], start: Int, length: Int) -> Bool {
            var pos = start
            while pos < start + length {
                guard pos + 4 <= start + length,
                      [0x0001, 0x000A, 0x5455, 0x9901, 0x7875, 0x7075].contains(bytes.u16(pos)) else { return false }
                pos += 4 + Int(bytes.u16(pos + 2))
            }
            return pos == start + length
        }
        for e in rawEntries {
            let header = e.nameOffset - 46
            guard e.localHeaderOffset >= 0, e.localHeaderOffset <= dataEnd - 30 else { return false }
            let local = try Self.read(fd, 30, at: e.localHeaderOffset)
            let fields = try Self.read(fd, Int(local.u16(28)), at: e.localHeaderOffset + 30 + Int64(local.u16(26)))
            guard local.u32(0) == 0x04034B50, local.u16(6) == e.flags, local.u16(8) == e.method,
                  Int(local.u16(26)) == e.nameLength,
                  try Self.read(fd, e.nameLength, at: e.localHeaderOffset + 30)
                    .elementsEqual(directory[e.nameOffset..<e.nameOffset + e.nameLength]),
                  knownFields(fields, start: 0, length: fields.count),
                  knownFields(directory, start: e.nameOffset + e.nameLength, length: Int(directory.u16(header + 30)))
            else { return false }
            guard directory.u16(header + 32) == 0, directory.u16(header + 34) == 0 else { return false }
        }
        return true
    }

    func validateProtection(encrypted: Bool) throws {
        let failure = ArchiveError.createRejected("encryption")
        func aes(_ bytes: [UInt8], start: Int, length: Int) throws -> [UInt8]? {
            var pos = start, result: [UInt8]?
            while pos < start + length {
                guard pos + 4 <= start + length else { throw failure }
                let next = pos + 4 + Int(bytes.u16(pos + 2))
                guard next <= start + length else { throw failure }
                if bytes.u16(pos) == 0x9901 {
                    guard result == nil, next == pos + 11, bytes.u16(pos + 6) == 0x4541, bytes[pos + 8] == 3 else { throw failure }
                    result = Array(bytes[pos..<next])
                }
                pos = next
            }
            return result
        }
        for e in rawEntries {
            let header = try Self.read(fd, 30, at: e.localHeaderOffset)
            let extra = try Self.read(fd, Int(header.u16(28)), at: e.localHeaderOffset + 30 + Int64(header.u16(26)))
            let central = try aes(directory, start: e.nameOffset + e.nameLength, length: Int(directory.u16(e.nameOffset - 16)))
            let expected = encrypted && !e.isDirectory
            guard header.u32(0) == 0x04034B50, header.u16(6) == e.flags, header.u16(8) == e.method,
                  e.isEncrypted == expected, e.usesAES == expected, (central != nil) == expected,
                  try aes(extra, start: 0, length: extra.count) == central else { throw failure }
        }
    }
}
