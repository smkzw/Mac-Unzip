import Foundation

/// What `7zz l -slt` says about an archive.
struct SevenZipListing: Sendable, Codable {
    /// 7-Zip's own type name: "zip", "7z", "Rar5", "Dmg", "Cab"…
    var typeName: String
    var entries: [Entry]
    var volumeCount: Int
    var isSolid: Bool
    /// Non-fatal damage 7-Zip reported while listing (truncated download, trailing data…).
    var damage: String?
    var totalPhysicalSize: UInt64?
    var missingVolume: String?
    // Transient validation evidence, never inferred from a cached size alone.
    var noStreamIDs: Set<Int>? = nil
    var fullyEncrypted: Bool {
        entries.contains { !$0.isDirectory && $0.isEncrypted } && entries.allSatisfy {
            if format == .sevenZip {
                return $0.isEncrypted || (($0.isRegularFile || $0.isDirectory) && !$0.isSymlink &&
                    $0.size == 0 && noStreamIDs?.contains($0.id) == true)
            }
            return $0.isDirectory || $0.isEncrypted
        }
    }

    var format: ArchiveFormat {
        switch typeName.lowercased() {
        case "zip": .zip
        case "7z": .sevenZip
        case "rar", "rar5", "rar4": .rar
        case "tar": .tar
        case "gzip": .gzip
        case "bzip2": .bzip2
        case "xz": .xz
        case "zstd": .zstandard
        case "dmg": .dmg
        case "iso", "udf": .iso
        case let other: .other(other)
        }
    }
}

/// Parses the `l -slt` output: blocks of `Key = Value` lines, the archive
/// description between `--` and `----------`, then one block per entry.
///
/// 7-Zip prints about a dozen lines per entry; a 50,000-entry archive is close
/// to ten megabytes and half a million lines. The text is therefore scanned as
/// bytes, and a `String` is made only for what ends up in the listing.
enum SevenZipListingParser {
    static func parse(_ data: Data) -> SevenZipListing? {
        guard !data.isEmpty else { return nil }
        var listing: SevenZipListing?
        data.withUnsafeBytes { raw in listing = parse(raw) }
        return listing
    }

    private static func parse(_ b: UnsafeRawBufferPointer) -> SevenZipListing? {
        let zone = TimeFormat.Zone.shared
        var typeName: [UInt8] = []
        var volumeCount = 1
        var isSolid = false
        var damage: String?
        var readingDamage = false
        var totalPhysicalSize: UInt64?
        var missingVolume: String?
        var entries: [Entry] = []
        var fields = Fields()
        var empty = Set<Int>()
        var inInfo = false
        var inEntries = false

        func flush() {
            if let entry = fields.makeEntry(b, id: entries.count) {
                if fields.emptyBlock && fields.emptyMethod && fields.zeroSize { empty.insert(entry.id) }
                entries.append(entry)
            }
            fields = Fields()
        }

        var i = 0
        let count = b.count
        while i < count {
            var end = i
            while end < count, b[end] != 0x0A { end += 1 }
            var stop = end
            if stop > i, b[stop - 1] == 0x0D { stop -= 1 }
            let length = stop - i

            if length == 0 {
                flush()
            } else if length == 2, b[i] == UInt8(ascii: "-"), b[i + 1] == UInt8(ascii: "-") {
                flush()
                inInfo = true
            } else if length == 10, (i..<stop).allSatisfy({ b[$0] == UInt8(ascii: "-") }) {
                flush()
                inInfo = false
                inEntries = true
            } else if let separator = Self.separator(in: b, from: i, to: stop) {
                // The key ends where " = " starts; the value is the rest of the line.
                let value = separator + 3
                let keyLength = separator - i
                if inInfo {
                    readingDamage = false
                    switch String(decoding: b[i..<separator], as: UTF8.self) {
                    case "Type":
                        typeName = Array(b[value..<stop])
                    case "Volumes":
                        volumeCount = max(volumeCount, Int(clamping: Self.number(b, value, stop) ?? 1))
                    case "Total Physical Size":
                        totalPhysicalSize = Self.number(b, value, stop)
                    case "Solid":
                        isSolid = value < stop && b[value] == UInt8(ascii: "+")
                    case "ERROR":
                        let error = String(decoding: b[value..<stop], as: UTF8.self)
                        let prefix = "Missing volume : "
                        if error.hasPrefix(prefix) { missingVolume = String(error.dropFirst(prefix.count)) }
                    default:
                        break
                    }
                } else if inEntries {
                    fields.set(b, keyStart: i, keyLength: keyLength, value: value, stop: stop, zone: zone)
                }
            } else if inInfo, damage == nil {
                let line = String(decoding: b[i..<stop], as: UTF8.self).trimmingCharacters(in: .whitespaces)
                switch line.lowercased() {
                case "errors:", "warnings:": readingDamage = true
                case "", "----", "{", "}": readingDamage = false
                default:
                    if readingDamage { damage = line }
                }
            }
            i = end + 1
        }
        flush()
        guard inEntries else { return nil }
        return SevenZipListing(
            typeName: String(decoding: typeName, as: UTF8.self), entries: entries, volumeCount: volumeCount,
            isSolid: isSolid, damage: damage, totalPhysicalSize: totalPhysicalSize, missingVolume: missingVolume, noStreamIDs: empty
        )
    }

    /// Offset of the ` = ` that ends the key, if the line has one.
    private static func separator(in b: UnsafeRawBufferPointer, from start: Int, to stop: Int) -> Int? {
        var i = start + 1
        while i + 2 < stop {
            if b[i] == 0x20, b[i + 1] == UInt8(ascii: "="), b[i + 2] == 0x20 { return i }
            i += 1
        }
        return nil
    }

    private static func number(_ b: UnsafeRawBufferPointer, _ start: Int, _ stop: Int) -> UInt64? {
        guard start < stop else { return nil }
        var value: UInt64 = 0
        for i in start..<stop {
            let digit = b[i]
            guard digit >= 48, digit <= 57 else { return nil }
            value = value &* 10 &+ UInt64(digit - 48)
        }
        return value
    }

    /// Walks space-separated tokens: a lone `D` marks a folder, and a Unix mode
    /// is the ten-character token whose first letter is the file type.
    private static func attributeTypes(_ b: UnsafeRawBufferPointer, _ range: Range<Int>) -> (folder: Bool, letter: UInt8?) {
        var folder = false
        var letter: UInt8?
        var start = range.lowerBound
        var i = start
        while i <= range.upperBound {
            if i == range.upperBound || b[i] == 0x20 {
                let length = i - start
                if length == 1, b[start] == UInt8(ascii: "D") { folder = true }
                if length == 10, letter == nil { letter = b[start] }
                start = i + 1
            }
            i += 1
        }
        return (folder, letter)
    }

    /// One entry block while it is being read; ranges point into the output buffer.
    private struct Fields {
        var path: Range<Int>?
        var packedSize: UInt64 = 0
        var folder = false
        var size: UInt64 = 0
        var modified: Int64?
        var encrypted = false
        var emptyBlock = false, emptyMethod = false, zeroSize = false
        /// `D drwxr-xr-x`: Windows attribute letters, then the Unix mode.
        var attributes: Range<Int>?
        var symbolicLink: Range<Int>?
        var mode: Range<Int>?

        mutating func set(
            _ b: UnsafeRawBufferPointer, keyStart: Int, keyLength: Int, value: Int, stop: Int, zone: TimeFormat.Zone
        ) {
            guard value <= stop else { return }
            if keyLength == 5 && b[keyStart] == UInt8(ascii: "B") { emptyBlock = value == stop && b[keyStart..<keyStart+5].elementsEqual("Block".utf8) }
            if keyLength == 6 && b[keyStart] == UInt8(ascii: "M") { emptyMethod = value == stop && b[keyStart..<keyStart+6].elementsEqual("Method".utf8) }
            switch b[keyStart] {
            case UInt8(ascii: "P"):
                if keyLength == 4 {
                    path = value..<stop
                } else if keyLength == 11 {
                    packedSize = SevenZipListingParser.number(b, value, stop) ?? 0
                }
            case UInt8(ascii: "S"):
                if keyLength == 4 {
                    zeroSize = stop == value + 1 && b[value] == UInt8(ascii: "0") && b[keyStart..<keyStart+4].elementsEqual("Size".utf8)
                    size = SevenZipListingParser.number(b, value, stop) ?? 0
                } else if keyLength == 13 {
                    symbolicLink = value..<stop
                }
            case UInt8(ascii: "F") where keyLength == 6:
                folder = value < stop && b[value] == UInt8(ascii: "+")
            case UInt8(ascii: "M"):
                if keyLength == 8 {
                    modified = TimeFormat.unixTime(b, at: value, zone: zone)
                } else if keyLength == 4 {
                    mode = value..<stop
                }
            case UInt8(ascii: "A") where keyLength == 10:
                attributes = value..<stop
            case UInt8(ascii: "E") where keyLength == 9:
                encrypted = value < stop && b[value] == UInt8(ascii: "+")
            default:
                break
            }
        }

        func makeEntry(_ b: UnsafeRawBufferPointer, id: Int) -> Entry? {
            guard let path else { return nil }
            let attributes = SevenZipListingParser.attributeTypes(b, self.attributes ?? 0..<0)
            let letter = mode.map { SevenZipListingParser.attributeTypes(b, $0).letter } ?? attributes.letter
            // 7z lists no `Folder` line: its directories show `Attributes = D drwxr-xr-x`.
            let isDirectory = folder || attributes.folder || letter == UInt8(ascii: "d")
            let hasLink = symbolicLink.map { !$0.isEmpty } ?? false
            let isSymlink = hasLink || letter == UInt8(ascii: "l")
            let rawName = Array(b[path])
            let (normalized, safe, depth) = PathNormalizer.normalize(
                String(decoding: rawName, as: UTF8.self), isDirectory: isDirectory
            )
            guard !normalized.isEmpty else { return nil }
            return Entry(
                id: id, rawName: rawName, path: normalized,
                isDirectory: isDirectory, isSymlink: isSymlink, isEncrypted: encrypted,
                encodingRepaired: false, isUnsafe: !safe, depth: depth,
                size: isDirectory || isSymlink ? 0 : size,
                packedSize: packedSize, modified: modified,
                linkTarget: hasLink ? String(decoding: b[symbolicLink!], as: UTF8.self) : nil
            )
        }
    }
}
