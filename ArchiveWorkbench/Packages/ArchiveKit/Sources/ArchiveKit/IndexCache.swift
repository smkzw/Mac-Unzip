import CryptoKit
import Foundation

/// A listing saved to disk, with what is needed to read entries afterwards.
struct CachedIndex {
    enum Kind: UInt8 {
        /// Listed through libarchive (compressed tar, single streams).
        case library = 0
        /// Listed through 7-Zip.
        case sevenZip = 1
    }

    var kind: Kind
    var tarListing: TarListing?
    var sevenZip: SevenZipListing?
    var hasEncryptedHeaders: Bool
    var formatName: String

    init(kind: Kind, tarListing: TarListing?, sevenZip: SevenZipListing?, hasEncryptedHeaders: Bool, formatName: String) {
        self.kind = kind
        self.tarListing = tarListing
        self.sevenZip = sevenZip
        self.hasEncryptedHeaders = hasEncryptedHeaders
        self.formatName = formatName
    }
}

/// Persistent listing cache under `~/Library/Caches`. The key is the file's
/// identity (path, size, modification time to the nanosecond, inode), so a
/// changed archive can never be shown from a stale listing. Each record carries
/// a checksum: a damaged or edited record is discarded, not trusted.
///
/// Records are a flat little-endian layout rather than a property list: reading
/// a 50,000-entry listing back must be far cheaper than listing the archive.
/// The record layout is part of the magic (`MCIDX6`): records of an older
/// layout are never read.
private struct Damaged: Error {}

final class IndexCache: @unchecked Sendable {
    private static let magic = Data("MCIDX6\0\0".utf8)
    private static let writes = NSLock()
    private let directory: URL?
    private let limit: Int
    private let lock = NSLock()
    private var lastSweep = Date.distantPast

    init(directory: URL?, limit: Int = 256 << 20) {
        self.directory = directory
        self.limit = limit
    }

    private func recordURL(_ url: URL, _ version: FileVersion, encoding: LegacyEncodingPreference) -> URL? {
        guard let directory else { return nil }
        let identity = "\(url.standardizedFileURL.path)|\(version.size)|\(version.mtimeSeconds).\(version.mtimeNanoseconds)|\(version.device)|\(version.inode)|\(encoding.rawValue)\n"
        let digest = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(String(digest.prefix(2))).appendingPathComponent(digest + ".idx")
    }

    // MARK: Reading

    func load(_ url: URL, version: FileVersion, encoding: LegacyEncodingPreference) -> CachedIndex? {
        guard let record = recordURL(url, version, encoding: encoding),
              let data = try? Data(contentsOf: record, options: .mappedIfSafe),
              data.count > Self.magic.count + 8, data.prefix(Self.magic.count) == Self.magic else { return nil }
        var bytes = Array(data.dropFirst(Self.magic.count).dropLast(8))
        let stored = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: data.count - 8, as: UInt64.self) }
        guard Self.checksum(bytes) == stored else {
            try? FileManager.default.removeItem(at: record)
            return nil
        }
        var reader = ByteReader(bytes)
        guard let index = try? reader.readIndex(url: url), reader.isAtEnd else {
            try? FileManager.default.removeItem(at: record)
            return nil
        }
        bytes.removeAll()
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: record.path)
        return index
    }

    // MARK: Writing

    func store(_ index: CachedIndex, for url: URL, version: FileVersion, encoding: LegacyEncodingPreference) {
        guard let record = recordURL(url, version, encoding: encoding) else { return }
        var writer = ByteWriter()
        writer.write(index)
        var data = Self.magic
        data.append(contentsOf: writer.bytes)
        var checksum = Self.checksum(writer.bytes)
        withUnsafeBytes(of: &checksum) { data.append(contentsOf: $0) }
        do {
            try FileManager.default.createDirectory(at: record.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Self.writes.withLock {
                guard (try? FileVersion(url)) == version else { return }
                try data.write(to: record, options: .atomic)
            }
        } catch {
            return
        }
        sweep()
    }

    func remove(_ url: URL, version: FileVersion, encoding: LegacyEncodingPreference) {
        guard let record = recordURL(url, version, encoding: encoding) else { return }
        Self.writes.withLock { try? FileManager.default.removeItem(at: record) }
    }

    /// FNV-1a over the record body: catches corruption, not a signature.
    private static func checksum<S: Sequence>(_ bytes: S) -> UInt64 where S.Element == UInt8 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in bytes {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return hash
    }

    /// Keeps the cache under `limit`, deleting the least recently used records.
    private func sweep() {
        lock.lock()
        defer { lock.unlock() }
        guard Date().timeIntervalSince(lastSweep) > 3_600 else { return }
        lastSweep = Date()
        guard let directory, let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return }
        var records: [(url: URL, size: Int, date: Date)] = []
        var total = 0
        for case let file as URL in enumerator where file.pathExtension == "idx" {
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = values?.fileSize ?? 0
            total += size
            records.append((file, size, values?.contentModificationDate ?? .distantPast))
        }
        guard total > limit else { return }
        records.sort { $0.date < $1.date }
        for record in records {
            try? FileManager.default.removeItem(at: record.url)
            total -= record.size
            if total <= limit { break }
        }
    }
}

// MARK: - Record layout

/// Little-endian fields, strings and byte blobs with a 32-bit length.
private struct ByteWriter {
    var bytes: [UInt8] = []

    private mutating func raw<T>(_ value: T) {
        withUnsafeBytes(of: value) { bytes.append(contentsOf: $0) }
    }

    mutating func u8(_ value: UInt8) { bytes.append(value) }
    mutating func u16(_ value: UInt16) { raw(value.littleEndian) }
    mutating func u32(_ value: UInt32) { raw(value.littleEndian) }
    mutating func u64(_ value: UInt64) { raw(value.littleEndian) }
    mutating func i64(_ value: Int64) { raw(value.littleEndian) }

    mutating func count(_ value: Int) {
        u32(UInt32(clamping: value))
    }

    mutating func string(_ value: String) {
        let utf8 = Array(value.utf8)
        count(utf8.count)
        bytes.append(contentsOf: utf8)
    }

    mutating func blob(_ value: [UInt8]) {
        count(value.count)
        bytes.append(contentsOf: value)
    }

    mutating func optional(_ value: Int64?) {
        if let value {
            u8(1)
            i64(value)
        } else {
            u8(0)
        }
    }

    // MARK: Index

    mutating func write(_ index: CachedIndex) {
        u8(index.kind.rawValue)
        string(index.formatName)
        u8(index.hasEncryptedHeaders ? 1 : 0)
        if let listing = index.tarListing {
            write(listing)
        }
        if let listing = index.sevenZip {
            string(listing.typeName)
            u32(UInt32(listing.volumeCount))
            u8(listing.isSolid ? 1 : 0)
            if let damage = listing.damage {
                u8(1)
                string(damage)
            } else {
                u8(0)
            }
        }
        write(index.tarListing?.entries ?? index.sevenZip?.entries ?? [])
    }

    /// Every member of the listing, once.
    private mutating func write(_ listing: TarListing) {
        u8(listing.isStream ? 1 : 0)
        u8(listing.isTar ? 1 : 0)
        u8(listing.uncompressed ? 1 : 0)
        u8(listing.isPiped ? 1 : 0)
        string(listing.formatName)
        string(listing.filterName)
        if let damage = listing.damage {
            u8(1)
            string(damage)
        } else {
            u8(0)
        }
        count(listing.rawOrdinals.count)
        for i in 0..<listing.rawOrdinals.count {
            u32(UInt32(listing.rawOrdinals[i]))
            i64(i < listing.headerOffsets.count ? listing.headerOffsets[i] : 0)
            u16(i < listing.modes.count ? listing.modes[i] : 0)
        }
        count(listing.hardlinks.count)
        for id in listing.hardlinks.sorted() { u32(UInt32(id)) }
    }

    private mutating func write(_ entries: [Entry]) {
        count(entries.count)
        for entry in entries {
            string(entry.path)
            blob(entry.rawName)
            u8((entry.isDirectory ? 1 : 0) | (entry.isSymlink ? 2 : 0) | (entry.isEncrypted ? 4 : 0)
                | (entry.encodingRepaired ? 8 : 0) | (entry.isUnsafe ? 16 : 0))
            u64(entry.size)
            u64(entry.packedSize)
            optional(entry.modified)
            u16(entry.depth)
            if let target = entry.linkTarget {
                u8(1)
                string(target)
            } else {
                u8(0)
            }
        }
    }
}

private struct ByteReader {
    private let bytes: [UInt8]
    private var position = 0
    var isAtEnd: Bool { position == bytes.count }

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    private mutating func read<T>(_ type: T.Type) throws -> T {
        guard position <= bytes.count - MemoryLayout<T>.size else { throw Damaged() }
        let value = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: position, as: T.self) }
        position += MemoryLayout<T>.size
        return value
    }

    /// A length-prefixed field must fit in what is left of the record.
    private mutating func length() throws -> Int {
        let value = try read(UInt32.self)
        guard Int(value) <= bytes.count - position else { throw Damaged() }
        return Int(value)
    }

    mutating func u8() throws -> UInt8 { try read(UInt8.self) }
    mutating func u16() throws -> UInt16 { try read(UInt16.self) }
    mutating func u32() throws -> UInt32 { try read(UInt32.self) }
    mutating func u64() throws -> UInt64 { try read(UInt64.self) }
    mutating func i64() throws -> Int64 { try read(Int64.self) }

    mutating func string() throws -> String {
        let length = try length()
        let value = String(decoding: bytes[position..<position + length], as: UTF8.self)
        position += length
        return value
    }

    mutating func blob() throws -> [UInt8] {
        let length = try length()
        let value = Array(bytes[position..<position + length])
        position += length
        return value
    }

    mutating func optional() throws -> Int64? {
        switch try u8() {
        case 0: nil
        default: try i64()
        }
    }

    /// The record body. `url` is the archive it belongs to (the key proved that).
    mutating func readIndex(url: URL) throws -> CachedIndex {
        guard let kind = CachedIndex.Kind(rawValue: try u8()) else { throw Damaged() }
        let formatName = try string()
        let encrypted = try u8() == 1
        var library: (
            layout: Layout, isStream: Bool, isTar: Bool, uncompressed: Bool, isPiped: Bool,
            formatName: String, filterName: String, damage: String?
        )?
        var sevenZip: SevenZipListing?
        if kind == .library {
            let isStream = try u8() == 1
            let isTar = try u8() == 1
            let uncompressed = try u8() == 1
            let isPiped = try u8() == 1
            let formatName = try string()
            let filterName = try string()
            let damage = try u8() == 1 ? try string() : nil
            library = (try readLayout(), isStream, isTar, uncompressed, isPiped, formatName, filterName, damage)
        } else {
            sevenZip = SevenZipListing(
                typeName: try string(), entries: [], volumeCount: Int(try u32()), isSolid: try u8() == 1,
                damage: try u8() == 1 ? try string() : nil
            )
        }
        let entries = try readEntries()
        var listing = CachedIndex(kind: kind, tarListing: nil, sevenZip: nil, hasEncryptedHeaders: encrypted, formatName: formatName)
        if let library {
            listing.tarListing = TarListing(
                url: url, entries: entries, rawOrdinals: library.layout.rawOrdinals,
                headerOffsets: library.layout.headerOffsets, modes: library.layout.modes,
                hardlinks: library.layout.hardlinks,
                isStream: library.isStream, isTar: library.isTar, uncompressed: library.uncompressed,
                formatName: library.formatName, filterName: library.filterName, damage: library.damage,
                isPiped: library.isPiped
            )
        } else {
            sevenZip?.entries = entries
            listing.sevenZip = sevenZip
        }
        return listing
    }

    private struct Layout {
        var rawOrdinals: [Int] = []
        var headerOffsets: [Int64] = []
        var modes: [mode_t] = []
        var hardlinks: Set<Int> = []
    }

    private mutating func readLayout() throws -> Layout {
        var layout = Layout()
        let count = try length()
        guard count <= 4_000_000 else { throw Damaged() }
        layout.rawOrdinals.reserveCapacity(count)
        layout.headerOffsets.reserveCapacity(count)
        layout.modes.reserveCapacity(count)
        for _ in 0..<count {
            layout.rawOrdinals.append(Int(try u32()))
            layout.headerOffsets.append(try i64())
            layout.modes.append(try u16())
        }
        let hardlinkCount = try length()
        for _ in 0..<hardlinkCount { layout.hardlinks.insert(Int(try u32())) }
        return layout
    }

    private mutating func readEntries() throws -> [Entry] {
        let count = try length()
        guard count <= 4_000_000 else { throw Damaged() }
        var entries: [Entry] = []
        entries.reserveCapacity(count)
        for id in 0..<count {
            let path = try string()
            let rawName = try blob()
            let flags = try u8()
            let size = try u64()
            let packedSize = try u64()
            let modified = try optional()
            let depth = try u16()
            let hasTarget = try u8() == 1
            let linkTarget = hasTarget ? try string() : nil
            entries.append(Entry(
                id: id, rawName: rawName, path: path,
                isDirectory: flags & 1 != 0, isSymlink: flags & 2 != 0, isEncrypted: flags & 4 != 0,
                encodingRepaired: flags & 8 != 0, isUnsafe: flags & 16 != 0, depth: depth,
                size: size, packedSize: packedSize, modified: modified, linkTarget: linkTarget
            ))
        }
        return entries
    }
}
