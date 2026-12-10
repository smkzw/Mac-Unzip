import CLibArchive
import Foundation

func libarchiveMessage(_ archive: OpaquePointer?) -> String {
    archive_error_string(archive).map { String(cString: $0) } ?? "unknown error"
}

/// Maps a libarchive failure to a domain error using its message.
func libarchiveError(_ archive: OpaquePointer?, fallback: (String) -> ArchiveError) -> ArchiveError {
    let message = libarchiveMessage(archive)
    let lower = message.lowercased()
    if lower.contains("incorrect passphrase") || lower.contains("incorrect password") { return .wrongPassword }
    if lower.contains("passphrase required") { return .passwordRequired }
    if lower.contains("unsupported") && (lower.contains("compression") || lower.contains("method")) { return .unsupportedMethod }
    if lower.contains("encrypted") && lower.contains("unsupported") { return .unsupportedEncryption }
    return fallback(message)
}

/// Signals a deflate stream that is not one.
private struct DeflateError: Error {}

/// Counters a decoding closure writes to.
private final class Tally {
    var produced: UInt64 = 0
    var checksum: uLong = crc32(0, nil, 0)
}

/// Decodes ZIP member payloads. The central directory says exactly which bytes
/// belong to a member, so each member is decoded from its own byte range with
/// a private reader: any number of them decode in parallel.
enum ZipReader {
    private static let chunk = 1 << 16

    /// Where a member is: its local header record and the data that follows.
    private struct Location {
        /// The local header as stored: 30 bytes, then the name and the extra field.
        var record: [UInt8]
        var nameLength: Int
        /// File offset of the first data byte.
        var data: Int64
    }

    // MARK: Reading one member

    /// Streams the plaintext of entry `index` through `sink`.
    static func stream(_ zip: ZipArchive, index: Int, password: SecurePassword?, sink: (UnsafeRawBufferPointer) throws -> Void) throws {
        try Task.checkCancellation()
        let raw = zip.rawEntries[index]
        guard !raw.isDirectory else { throw ArchiveError.unsafePath("not a regular file") }
        guard !raw.isEncrypted || password != nil else { throw ArchiveError.passwordRequired }
        guard let location = locate(zip, raw: raw) else { throw ArchiveError.corrupted("missing local header") }

        let tally = Tally()
        let counting: (UnsafeRawBufferPointer) throws -> Void = { chunk in
            try sink(chunk)
            tally.checksum = chunk.withUnsafeBytes { crc32(tally.checksum, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count)) }
            tally.produced &+= UInt64(chunk.count)
        }
        if let password, raw.isEncrypted, !raw.usesAES, raw.method == 0 || raw.method == 8 {
            try decryptLegacy(zip, raw: raw, location: location, password: password, sink: counting)
        } else {
            try decode(zip, raw: raw, location: location, password: password, sink: counting)
        }
        // The directory says what the content must add up to. A member that
        // decodes but differs is damaged, or was decrypted with a wrong password.
        guard tally.produced == raw.size else { throw ArchiveError.corrupted("size mismatch") }
        // WinZip AES keeps no CRC: its authenticated cipher vouches for the content.
        let authenticated = raw.usesAES && raw.crc == 0
        guard authenticated || UInt32(truncatingIfNeeded: tally.checksum) == raw.crc else {
            throw raw.isEncrypted && password != nil ? ArchiveError.wrongPassword : ArchiveError.corrupted("CRC mismatch")
        }
    }

    /// Returns the plaintext of entry `index`, or `resourceLimit` above `maxBytes`.
    static func data(_ zip: ZipArchive, index: Int, password: SecurePassword?, maxBytes: UInt64 = 256 << 20) throws -> Data {
        if zip.rawEntries[index].size > maxBytes { throw ArchiveError.resourceLimit("entry larger than \(maxBytes) bytes") }
        var data = Data()
        try stream(zip, index: index, password: password) { chunk in
            guard UInt64(data.count) + UInt64(chunk.count) <= maxBytes else {
                throw ArchiveError.resourceLimit("entry larger than \(maxBytes) bytes")
            }
            data.append(contentsOf: chunk)
        }
        return data
    }

    private static func locate(_ zip: ZipArchive, raw: ZipArchive.Raw) -> Location? {
        guard raw.localHeaderOffset >= 0, raw.localHeaderOffset + 30 <= zip.dataEnd,
              let start = try? ZipArchive.read(zip.descriptor, 30, at: raw.localHeaderOffset), start.count == 30,
              start.u32(0) == 0x04034B50 else { return nil }
        let nameLength = Int(start.u16(26)), extraLength = Int(start.u16(28))
        let total = 30 + nameLength + extraLength
        guard raw.localHeaderOffset + Int64(total) <= zip.dataEnd,
              let record = try? ZipArchive.read(zip.descriptor, total, at: raw.localHeaderOffset), record.count == total else { return nil }
        return Location(record: record, nameLength: nameLength, data: raw.localHeaderOffset + Int64(total))
    }

    // MARK: Traditional encryption, decoded here

    /// Traditional PKWARE encryption (1989). Its 12-byte header checks one or
    /// two bytes that depend on the writer's convention, so archives exist whose
    /// bytes match none of them although the password is right; libarchive and
    /// Info-ZIP refuse those. Here the content's CRC is the only verdict, which
    /// also settles a wrong password instead of guessing from one byte.
    private static func decryptLegacy(
        _ zip: ZipArchive, raw: ZipArchive.Raw, location: Location, password: SecurePassword,
        sink: (UnsafeRawBufferPointer) throws -> Void
    ) throws {
        guard raw.compressedSize >= 12 else { throw ArchiveError.corrupted("Truncated Zip encrypted body") }
        var cipher = LegacyCipher(password)
        let plain = UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: 64)
        defer { plain.deallocate() }
        let inflater: Inflater? = raw.method == 8 ? try Inflater() : nil
        defer { inflater?.end() }

        var remaining = Int(raw.compressedSize)
        var position = location.data
        var skippedHeader = false
        do {
            while remaining > 0 {
                try Task.checkCancellation()
                let n = pread(zip.descriptor, plain, min(remaining, chunk), position)
                guard n > 0 else { throw ArchiveError.corrupted("truncated member") }
                position += Int64(n)
                remaining -= n
                let decrypted = UnsafeRawBufferPointer(start: plain, count: n)
                cipher.decrypt(decrypted)
                var body = decrypted
                if !skippedHeader {
                    guard n >= 12 else { throw ArchiveError.corrupted("Truncated Zip encrypted body") }
                    body = UnsafeRawBufferPointer(rebasing: decrypted[12...])
                    skippedHeader = true
                }
                if let inflater {
                    try inflater.push(body, sink: sink)
                } else {
                    try sink(body)
                }
            }
            try inflater?.finish(sink: sink)
        } catch is DeflateError {
            // Garbage that does not inflate is what a wrong password produces.
            throw ArchiveError.wrongPassword
        }
    }

    private struct LegacyCipher {
        private static let table: [UInt32] = (0..<256).map { n -> UInt32 in
            var c = UInt32(n)
            for _ in 0..<8 { c = c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
            return c
        }

        private var key0: UInt32 = 0x1234_5678
        private var key1: UInt32 = 0x2345_6789
        private var key2: UInt32 = 0x3456_7890

        init(_ password: SecurePassword) {
            password.withBytes { bytes in
                for byte in bytes { update(byte) }
            }
        }

        private mutating func update(_ byte: UInt8) {
            key0 = Self.table[Int((key0 ^ UInt32(byte)) & 0xFF)] ^ (key0 >> 8)
            key1 = (key1 &+ (key0 & 0xFF)) &* 134_775_813 &+ 1
            key2 = Self.table[Int((key2 ^ (key1 >> 24)) & 0xFF)] ^ (key2 >> 8)
        }

        /// Decrypts in place.
        mutating func decrypt(_ bytes: UnsafeRawBufferPointer) {
            guard let base = bytes.baseAddress else { return }
            let output = UnsafeMutableRawPointer(mutating: base)
            for i in 0..<bytes.count {
                let temp = (key2 | 2) & 0xFFFF
                let byte = output.loadUnaligned(fromByteOffset: i, as: UInt8.self) ^ UInt8(truncatingIfNeeded: (temp &* (temp ^ 1)) >> 8)
                update(byte)
                output.storeBytes(of: byte, toByteOffset: i, as: UInt8.self)
            }
        }
    }

    // MARK: Every other method, through libarchive

    private static func decode(
        _ zip: ZipArchive, raw: ZipArchive.Raw, location: Location, password: SecurePassword?,
        sink: (UnsafeRawBufferPointer) throws -> Void
    ) throws {
        let archive: OpaquePointer = archive_read_new()
        defer { archive_read_free(archive) }
        archive_read_support_format_zip_streamable(archive)
        if let password { password.withCString { _ = archive_read_add_passphrase(archive, $0) } }
        archive_read_set_seek_callback(archive, seekCallback)
        let prefix = streamingHeader(location, raw: raw)
        // libarchive only borrows the window: it stays alive for the whole read.
        let window = Window(fd: zip.descriptor, start: location.data, prefix: prefix, length: Int64(prefix.count) + Int64(raw.compressedSize))
        try withExtendedLifetime(window) {
            let opened = archive_read_open2(archive, Unmanaged.passUnretained(window).toOpaque(), nil, readCallback, nil, nil)
            guard opened == ARCHIVE_OK else { throw libarchiveError(archive) { ArchiveError.corrupted($0) } }

            var entryPointer: OpaquePointer?
            let header = archive_read_next_header(archive, &entryPointer)
            guard header == ARCHIVE_OK || header == ARCHIVE_WARN else {
                throw libarchiveError(archive) { ArchiveError.corrupted($0) }
            }
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: 64)
            defer { buffer.deallocate() }
            while true {
                try Task.checkCancellation()
                let n = archive_read_data(archive, buffer, chunk)
                if n == 0 { break }
                guard n > 0 else {
                    throw libarchiveError(archive) {
                        $0.lowercased().contains("passphrase") ? ArchiveError.passwordRequired : ArchiveError.corrupted($0)
                    }
                }
                try sink(UnsafeRawBufferPointer(start: buffer, count: n))
            }
        }
    }

    /// The member as the streaming reader needs it: the central directory is
    /// the truth, so its local header is rebuilt from that. A local header
    /// written by a streaming tool knows neither size nor CRC and would make
    /// the reader hunt for a data descriptor, which a matching byte pattern
    /// inside the data can cut short.
    private static func streamingHeader(_ location: Location, raw: ZipArchive.Raw) -> [UInt8] {
        let record = location.record
        let nameLength = location.nameLength
        // The local ZIP64 record gives way to one holding the directory's values.
        var extra: [UInt8] = []
        var position = 30 + nameLength
        while position + 4 <= record.count {
            let size = Int(record.u16(position + 2))
            guard position + 4 + size <= record.count else { break }
            if record.u16(position) != 0x0001 { extra.append(contentsOf: record[position..<position + 4 + size]) }
            position += 4 + size
        }
        let zip64 = raw.size > 0xFFFF_FFFF || raw.compressedSize > 0xFFFF_FFFF
        if zip64 {
            extra += [0x01, 0x00, 0x10, 0x00]
            for value in [raw.size, raw.compressedSize] {
                var little = value.littleEndian
                withUnsafeBytes(of: &little) { extra.append(contentsOf: $0) }
            }
        }

        var header = Array(record.prefix(30))
        func put(_ value: UInt16, at offset: Int) {
            withUnsafeBytes(of: value.littleEndian) { header.replaceSubrange(offset..<offset + 2, with: $0) }
        }
        func put(_ value: UInt32, at offset: Int) {
            withUnsafeBytes(of: value.littleEndian) { header.replaceSubrange(offset..<offset + 4, with: $0) }
        }
        put(header.u16(6) & ~0b1000, at: 6)  // no data descriptor: size and CRC are stated here
        put(raw.crc, at: 14)
        put(zip64 ? 0xFFFF_FFFF : UInt32(raw.compressedSize), at: 18)
        put(zip64 ? 0xFFFF_FFFF : UInt32(raw.size), at: 22)
        put(UInt16(extra.count), at: 28)
        return header + Array(record[30..<30 + nameLength]) + extra
    }

    /// A byte range of the file with a few bytes of its own in front.
    private final class Window {
        let fd: Int32
        let start: Int64
        let prefix: [UInt8]
        let length: Int64
        var pos: Int64 = 0
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: ZipReader.chunk, alignment: 64)

        init(fd: Int32, start: Int64, prefix: [UInt8], length: Int64) {
            self.fd = fd
            self.start = start
            self.prefix = prefix
            self.length = length
        }

        deinit { buffer.deallocate() }

        func read(into out: UnsafeMutablePointer<UnsafeRawPointer?>) -> Int {
            let want = Int(min(Int64(ZipReader.chunk), length - pos))
            if want == 0 {
                out.pointee = nil
                return 0
            }
            let n: Int
            if pos < Int64(prefix.count) {
                n = min(want, prefix.count - Int(pos))
                prefix.withUnsafeBytes { source in
                    buffer.copyMemory(from: source.baseAddress! + Int(pos), byteCount: n)
                }
            } else {
                n = pread(fd, buffer, want, start + pos - Int64(prefix.count))
                guard n >= 0 else { return Int(ARCHIVE_FATAL) }
            }
            pos += Int64(n)
            out.pointee = UnsafeRawPointer(buffer)
            return n
        }
    }

    private static let readCallback: @convention(c) (OpaquePointer?, UnsafeMutableRawPointer?, UnsafeMutablePointer<UnsafeRawPointer?>?) -> Int = { _, context, out in
        guard let context, let out else { return Int(ARCHIVE_FATAL) }
        return Unmanaged<Window>.fromOpaque(context).takeUnretainedValue().read(into: out)
    }

    private static let seekCallback: @convention(c) (OpaquePointer?, UnsafeMutableRawPointer?, Int64, Int32) -> Int64 = { _, context, offset, whence in
        guard let context else { return Int64(ARCHIVE_FATAL) }
        let window = Unmanaged<Window>.fromOpaque(context).takeUnretainedValue()
        let target: Int64
        switch whence {
        case SEEK_SET: target = offset
        case SEEK_CUR: target = window.pos + offset
        case SEEK_END: target = window.length + offset
        default: return Int64(ARCHIVE_FATAL)
        }
        guard target >= 0, target <= window.length else { return Int64(ARCHIVE_FATAL) }
        window.pos = target
        return target
    }
}

/// Raw DEFLATE through zlib: what a ZIP member holds once it is decrypted.
private final class Inflater {
    private var stream = z_stream()
    private let output = UnsafeMutableRawPointer.allocate(byteCount: 1 << 16, alignment: 64)
    /// The stream delivered its last byte.
    private var finished = false
    private var released = false

    init() throws {
        let status = inflateInit2_(&stream, -15, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else {
            output.deallocate()
            throw DeflateError()
        }
    }

    deinit { release() }

    func end() { release() }

    private func release() {
        guard !released else { return }
        released = true
        inflateEnd(&stream)
        output.deallocate()
    }

    /// Feeds compressed bytes. Returns whether the stream ended inside them.
    @discardableResult
    func push(_ input: UnsafeRawBufferPointer, sink: (UnsafeRawBufferPointer) throws -> Void) throws -> Bool {
        guard !finished else { return true }
        return try run(input, flush: Z_NO_FLUSH, sink: sink)
    }

    /// Drains what is left of the stream.
    func finish(sink: (UnsafeRawBufferPointer) throws -> Void) throws {
        guard !finished else { return }
        if try run(UnsafeRawBufferPointer(start: output, count: 0), flush: Z_FINISH, sink: sink) == false {
            throw DeflateError()
        }
    }

    private func run(
        _ input: UnsafeRawBufferPointer, flush: Int32, sink: (UnsafeRawBufferPointer) throws -> Void
    ) throws -> Bool {
        stream.next_in = UnsafeMutablePointer(mutating: input.baseAddress?.assumingMemoryBound(to: Bytef.self))
        stream.avail_in = uInt(input.count)
        while true {
            stream.next_out = output.assumingMemoryBound(to: Bytef.self)
            stream.avail_out = uInt(1 << 16)
            let status = inflate(&stream, flush)
            let have = (1 << 16) - Int(stream.avail_out)
            if have > 0 { try sink(UnsafeRawBufferPointer(start: output, count: have)) }
            if status == Z_STREAM_END {
                finished = true
                return true
            }
            guard status == Z_OK || status == Z_BUF_ERROR else { throw DeflateError() }
            // Nothing more can come out until more bytes go in. Under Z_FINISH that
            // means the stream is incomplete.
            if stream.avail_in == 0 { return false }
        }
    }
}
