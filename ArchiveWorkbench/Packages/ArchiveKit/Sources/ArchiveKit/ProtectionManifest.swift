import CryptoKit
import Foundation

private let invalid = ArchiveError.editRejected("incomplete or unsafe manifest")

/// Strict SLT parsing is separate from the tolerant browser. No partial stdout,
/// duplicate fields, unknown entry boundaries or unaddressable names.
private struct StrictListing {
    let listing: SevenZipListing
    let fields: [[String: String]]

    static func load(_ url: URL, key: SecurePassword?) async throws -> Self {
        let result = try await SevenZip.run(.init(arguments: ["l", "-slt", "-sccUTF-8", "--", url.path], password: key))
        guard result.exitCode == 0, let listing = SevenZipListingParser.parse(result.stdout),
              listing.damage == nil, listing.missingVolume == nil,
              let text = String(data: result.stdout, encoding: .utf8), text.hasSuffix("\n\n"),
              let separator = text.range(of: "\n----------\n") else { throw invalid }
        let blocks = text[separator.upperBound...].components(separatedBy: "\n\n").dropLast()
        guard blocks.count == listing.entries.count else { throw invalid }
        let fields = try zip(blocks, listing.entries).map { block, entry in
            var row: [String:String] = [:]
            for line in block.split(separator: "\n") {
                guard let split = line.range(of: " = "),
                      row.updateValue(String(line[split.upperBound...]), forKey: String(line[..<split.lowerBound])) == nil
                else { throw invalid }
            }
            guard row["Path"] == entry.path, row["Size"].flatMap(UInt64.init) == entry.size,
                  (row["Hard Link"] ?? "").isEmpty, (row["Symbolic Link"] ?? "").isEmpty,
                  row["Anti"] != "+", row["Alternate Stream"] != "+" else { throw invalid }
            return row
        }
        return Self(listing: listing, fields: fields)
    }
}

struct ProtectionManifest {
    private struct Member {
        let entry: Entry
        let mode: mode_t?
        let nanos: Int
        var digest: SHA256.Digest?

        init(_ entry: Entry, fields: [String:String], mode explicit: mode_t? = nil, zipMode: mode_t? = nil) throws {
            self.entry = entry
            let attributes = fields["Mode"] ?? fields["Attributes"] ?? ""
            if let permissions = attributes.split(separator: " ").first(where: { $0.count == 10 }) {
                let typeless = permissions.first == "0" && entry.isRegularFile && zipMode != nil
                guard typeless || permissions.first == (entry.isDirectory ? "d" : "-") else { throw invalid }
                var bits: mode_t = 0
                for (i, c) in permissions.dropFirst().enumerated() {
                    guard c == "-" || c == Array("rwx")[i % 3] else { throw invalid }
                    if c != "-" { bits |= 1 << (8 - i) }
                }
                if typeless && zipMode != bits { throw invalid }
                mode = bits
            } else { mode = explicit }
            if let mode {
                let required: mode_t = entry.isDirectory ? 0o500 : 0o400
                guard mode & 0o7000 == 0, mode & required == required else { throw invalid }
            }
            let fraction = fields["Modified"]?.split(separator: ".").dropFirst().first ?? ""
            guard let ns = Int((String(fraction) + "000000000").prefix(9)) else { throw invalid }
            nanos = ns
        }

        func restore(_ file: URL) throws {
            if let time = entry.modified {
                let stamp = timespec(tv_sec: Int(time), tv_nsec: nanos)
                guard utimensat(AT_FDCWD, file.path, [stamp, stamp], AT_SYMLINK_NOFOLLOW) == 0 else { throw invalid }
            }
            if let mode, chmod(file.path, mode) != 0 { throw invalid }
        }
    }

    /// Exactly one pipe drain (or libarchive reader) writes, then its caller
    /// finalizes after join. No untrusted archive name is passed to an extractor as a destination.
    private final class Sink: @unchecked Sendable {
        let fd: Int32
        var remaining: UInt64
        var hash = SHA256()
        init(size: UInt64, fd: Int32) { remaining = size; self.fd = fd }
        func put(_ bytes: UnsafeRawBufferPointer) throws {
            guard bytes.count <= remaining else { throw invalid }
            remaining -= UInt64(bytes.count)
            if fd >= 0 { try FileWriter(descriptor: fd).write(bytes) }
            hash.update(bufferPointer: bytes)
        }
        func receive(_ data: Data) throws { try data.withUnsafeBytes(put) }
    }

    private var members: [String: Member] = [:]

    static func validate(_ entries: [Entry]) throws {
        var files = Set<String>(), names = Set<String>(), directories = [String:String]()
        for e in entries {
            guard !e.isUnsafe, !e.isSymlink, e.linkTarget == nil, !e.encodingRepaired,
                  !e.path.contains("\u{fffd}"), !e.path.contains("\\"), !e.path.contains(":"),
                  let raw = String(bytes: e.rawName, encoding: .utf8),
                  raw == e.path || (e.isDirectory && raw == e.path + "/"),
                  names.insert(e.path.lowercased()).inserted else { throw invalid }
            try ArchivePathPolicy().validate(e.path)
            if !e.isDirectory { files.insert(e.path.lowercased()) }
            var prefix = ""
            for component in e.path.split(separator: "/").dropLast(e.isDirectory ? 0 : 1) {
                prefix += (prefix.isEmpty ? "" : "/") + component
                let key = prefix.lowercased()
                if let original = directories[key], original != prefix { throw invalid }
                directories[key] = prefix
            }
        }
        guard !entries.isEmpty, files.isDisjoint(with: directories.keys) else { throw invalid }
    }

    static func read(_ source: OpenArchive, into tree: URL) async throws -> Self {
        var result = Self()
        let url = source.url
        let items: [Member]
        let library: TarListing?
        switch source.source {
        case let .library(visible):
            let list = try await offPool { stop in
                try TarReader.list(url: url, password: source.password, stop: stop, literalMetadata: true)
            }
            guard list.format == visible.format, list.hardlinks.isEmpty, list.damage == nil, !list.skippedUnsafeHeaders else { throw invalid }
            try validate(list.entries)
            try source.checkProtectionBudget(list.entries)
            library = list
            items = try list.entries.map { try Member($0, fields: [:], mode: list.modes[$0.id]) }
        default:
            library = nil
            if case let .zip(zip) = source.source, !zip.hasSafeProtectionModes { throw invalid }
            let strict = try await StrictListing.load(url, key: source.password)
            guard strict.listing.entries.count == source.info.entries.count,
                  strict.listing.format == source.info.format, strict.listing.volumeCount == source.info.volumeCount else { throw invalid }
            try validate(strict.listing.entries)
            items = try strict.listing.entries.map { e in
                let other = source.info.entries[e.id]
                guard e.path == other.path, e.isDirectory == other.isDirectory, e.size == other.size else { throw invalid }
                let zipMode: mode_t?
                if case let .zip(zip) = source.source {
                    zipMode = zip.rawEntries[e.id].unixMode
                } else { zipMode = nil }
                return try Member(e, fields: strict.fields[e.id], zipMode: zipMode)
            }
            try await test(url, key: source.password)
        }
        for var item in items {
            try Task.checkCancellation()
            let entry = item.entry
            let file = tree.appendingPathComponent(entry.path, isDirectory: entry.isDirectory)
            try FileManager.default.createDirectory(at: entry.isDirectory ? file : file.deletingLastPathComponent(),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if !entry.isDirectory {
                let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                guard fd >= 0 else { throw invalid }
                defer { close(fd) }
                let sink = Sink(size: entry.size, fd: fd)
                if let library {
                    try await offPool { stop in
                        try TarReader.stream(url: url, listing: library, entry: entry, maxBytes: entry.size,
                                             password: source.password, stop: stop, sink.put)
                    }
                } else {
                    try await SevenZip.stream(url, entry: entry.path, password: source.password, into: sink.receive)
                }
                guard sink.remaining == 0 else { throw invalid }
                item.digest = sink.hash.finalize()
                try item.restore(file)
            }
            result.members[entry.path] = item
        }
        for item in items.reversed() where item.entry.isDirectory {
            try item.restore(tree.appendingPathComponent(item.entry.path, isDirectory: true))
        }
        return result
    }

    private static func test(_ url: URL, key: SecurePassword?) async throws {
        let test = try await SevenZip.run(.init(arguments: ["t", "-y", "-bso0", "-bsp0", "--", url.path], password: key))
        guard test.exitCode == 0 else {
            _ = try SevenZip.outcome(test, password: key, url: url, allowPartial: false)
            throw invalid
        }
    }

    func verify(_ url: URL, format: CreationRequest.Format, key: SecurePassword?, hidden: Bool) async throws {
        try await Self.test(url, key: key)
        let strict = try await StrictListing.load(url, key: key)
        let listing = strict.listing
        try Self.validate(listing.entries)
        guard listing.volumeCount == 1, listing.format == (format == .zip ? .zip : .sevenZip),
              key == nil ? !listing.entries.contains(where: \.isEncrypted) : listing.fullyEncrypted else { throw invalid }
        if format == .zip {
            try ZipArchive(url: url).validateProtection(encrypted: key != nil)
        } else if key != nil {
            if hidden {
                let probe = try await SevenZip.run(.init(arguments: ["l", "-slt", "--", url.path]))
                let output = String(decoding: probe.stdout, as: UTF8.self)
                guard probe.exitCode == 255, output.contains("Enter password:"), !output.contains("Path = ") else { throw invalid }
            } else {
                let probe = try await StrictListing.load(url, key: nil)
                guard probe.listing.entries == listing.entries else { throw invalid }
            }
        }
        var missing = members
        var parents = Set<String>()
        for entry in members.values {
            var path = entry.entry.path[...]
            while let slash = path.lastIndex(of: "/") {
                path = path[..<slash]
                parents.insert(String(path))
            }
        }
        for e in listing.entries {
            try Task.checkCancellation()
            guard let original = missing.removeValue(forKey: e.path) else {
                if e.isDirectory && parents.contains(e.path) { continue }
                throw invalid
            }
            let fields = strict.fields[e.id]
            let actual = try Member(e, fields: fields)
            guard original.entry.isDirectory == e.isDirectory, original.entry.size == e.size,
                  original.mode == nil || original.mode == actual.mode,
                  original.entry.modified == nil || (original.entry.modified == e.modified && original.nanos == actual.nanos)
            else { throw invalid }
            if e.isDirectory { continue }
            if key != nil && e.isEncrypted {
                guard fields["Method"]?.contains(format == .zip ? "AES-256" : "7zAES") == true else { throw invalid }
            }
            let sink = Sink(size: e.size, fd: -1)
            try await SevenZip.stream(url, entry: e.path, password: key, into: sink.receive)
            guard sink.remaining == 0, sink.hash.finalize() == original.digest else { throw invalid }
        }
        guard missing.isEmpty else { throw invalid }
    }
}
