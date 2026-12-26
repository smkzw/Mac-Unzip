import CryptoKit
import Foundation

public enum ArchiveProtectionCapability: Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        case format, volumes, nested, readOnly, linked, unsafeMembers, damaged, metadata, empty
    }
    case inPlace(format: ArchiveFormat, currentlyEncrypted: Bool, hasEncryptedHeaders: Bool)
    case saveAsCopyOnly(reason: Reason)
    case unavailable(reason: Reason)
}

public struct ProtectionRequest: Sendable {
    public enum Destination: Sendable {
        case replaceOriginal
        case saveAs(destinationFolder: URL, outputName: String, targetFormat: CreationRequest.Format)
    }
    public let destination: Destination
    public let newPassword: SecurePassword?
    public let encryptFileNames: Bool?
    /// nil password removes protection. nil header choice preserves existing 7z protection.
    public init(newPassword: SecurePassword?, encryptFileNames: Bool? = nil, destination: Destination = .replaceOriginal) {
        self.newPassword = newPassword
        self.encryptFileNames = encryptFileNames
        self.destination = destination
    }
}

public enum ProtectionStage: Int, CaseIterable, Sendable {
    case checking, reading, rebuilding, verifying, committing, cleaning
}

public struct ProtectionResult: Sendable {
    public let url: URL
    public let version: FileVersion
    public let replacedOriginal: Bool
}

extension SecurePassword {
    public func validateForWriting(zip: Bool) throws {
        guard count <= Self.maximumSevenZipBytes else { throw ArchiveError.createRejected("password too long") }
        guard !isEmpty, withBytes({ bytes in
            !bytes.contains(0) && !bytes.contains(10) && !bytes.contains(13) &&
                String(validating: bytes, as: UTF8.self) != nil
        }) else { throw ArchiveError.createRejected("invalid password") }
        if zip && !withBytes({ $0.allSatisfy { (32...126).contains($0) } }) {
            throw ArchiveError.createRejected("asciiPassword")
        }
    }
}

extension ArchiveInfo {
    fileprivate var hasProtectableContent: Bool {
        entries.contains { $0.isRegularFile && $0.size > 0 }
    }

    var replacementRestriction: ArchiveProtectionCapability.Reason? {
        guard format.isEditable else { return .format }
        let parent = url.deletingLastPathComponent()
        let ext = url.pathExtension.lowercased()
        guard volumeCount == 1, compressedSize == version.size, Int(ext) == nil,
              !["z01","Z01"].contains(where: { format == .zip && access(url.deletingPathExtension().appendingPathExtension($0).path, F_OK) == 0 }),
              access(url.path + ".001", F_OK) != 0 else { return .volumes }
        guard ext == (format == .zip ? "zip" : "7z") else { return .format }
        var st = stat()
        guard lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1 else { return .linked }
        guard st.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND) == 0,
              st.st_uid == geteuid(), st.st_mode & 0o222 != 0,
              access(url.path, W_OK) == 0, access(parent.path, W_OK | X_OK) == 0,
              ProtectionWorkspace.local(parent) else { return .readOnly }
        return nil
    }

    public var protectionCapability: ArchiveProtectionCapability {
        if (try? FileVersion(url)) != version { return .unavailable(reason: .damaged) }
        if warning != nil { return .unavailable(reason: .damaged) }
        if entries.isEmpty { return .unavailable(reason: .empty) }
        guard (try? ProtectionManifest.validate(entries)) != nil else { return .unavailable(reason: .unsafeMembers) }
        guard hasProtectableContent else { return .unavailable(reason: .empty) }
        if let restriction = replacementRestriction { return .saveAsCopyOnly(reason: restriction) }
        if url.pathExtension.lowercased() == "7z" {
            guard let fd = try? FileHandle(forReadingFrom: url) else { return .saveAsCopyOnly(reason: .readOnly) }
            defer { try? fd.close() }
            guard let header = try? fd.read(upToCount: 32), header.count == 32,
                  header.prefix(6).elementsEqual([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) else { return .saveAsCopyOnly(reason: .metadata) }
            let bytes = Array(header)
            guard bytes.u64(12) <= version.size - 32,
                  bytes.u64(20) == version.size - 32 - bytes.u64(12) else { return .saveAsCopyOnly(reason: .metadata) }
        }
        if format == .zip {
            guard let zip = try? ZipArchive(url: url) else { return .saveAsCopyOnly(reason: .metadata) }
            guard zip.hasSafeProtectionModes else { return .unavailable(reason: .unsafeMembers) }
            guard (try? zip.safeForReplacement()) == true else { return .saveAsCopyOnly(reason: .metadata) }
        }
        return .inPlace(format: format, currentlyEncrypted: needsPassword, hasEncryptedHeaders: hasEncryptedHeaders)
    }
}

extension OpenArchive {
    public var protectionCapability: ArchiveProtectionCapability { info.protectionCapability }

    func checkProtectionBudget(_ entries: [Entry]) throws {
        var size: UInt64 = 0
        for entry in entries {
            guard entry.size <= UInt64.max - size else { throw ArchiveError.resourceLimit("size") }
            size += entry.size
        }
        guard configuration.budget.evaluate(.init(compressedBytes: info.compressedSize, expandedBytes: size,
            entries: UInt64(entries.count), depth: UInt64(entries.map(\.depth).max() ?? 0))) == .allow else {
            throw ArchiveError.resourceLimit("protection")
        }
    }

    @concurrent
    public func rebuildProtection(_ request: ProtectionRequest,
                                  progress: (@Sendable (ProtectionStage) -> Void)? = nil) async throws -> ProtectionResult {
        progress?(.checking)
        try Task.checkCancellation()
        guard (try? FileVersion(url)) == info.version else { throw ArchiveError.sourceChanged }
        guard info.hasProtectableContent else { throw ArchiveError.editRejected("no protected content") }
        let format: CreationRequest.Format, parent: URL, name: String, replace: Bool
        let key = request.newPassword
        switch request.destination {
        case .replaceOriginal:
            guard case .inPlace = protectionCapability, key != nil || info.needsPassword else {
                throw ArchiveError.editRejected("replacement unavailable")
            }
            format = info.format == .zip ? .zip : .sevenZip
            parent = url.deletingLastPathComponent()
            name = url.lastPathComponent
            replace = true
        case let .saveAs(folder, base, target):
            guard let safe = CreationRequest.validName(base), key != nil, target.supportsPassword,
                  folder.isFileURL else { throw ArchiveError.createRejected("invalid destination") }
            format = target
            parent = folder
            name = safe + "." + target.fileExtension
            replace = false
        }
        try key?.validateForWriting(zip: format == .zip)
        guard configuration.allowsExternalTools, info.warning == nil else { throw ArchiveError.unsupportedFormat }
        if info.needsPassword && password == nil { throw ArchiveError.passwordRequired }
        try ProtectionManifest.validate(info.entries)
        try checkProtectionBudget(info.entries)
        let work = try ProtectionWorkspace(parent: parent, journal: configuration.journalDirectory)
        defer { progress?(.cleaning); work.finish() }
        progress?(.reading)
        let originals = try work.snapshot(info)
        let sourceURL = originals[0].copy
        let source = try await ArchiveEngine(configuration: .ephemeral).open(sourceURL, password: password, encoding: encoding)
        guard source.info.warning == nil, source.info.format == info.format,
              source.info.volumeCount == info.volumeCount, source.info.entries == info.entries else { throw ArchiveError.sourceChanged }
        if replace {
            guard case .inPlace = source.protectionCapability else { throw ArchiveError.sourceChanged }
        }
        let manifest = try await ProtectionManifest.read(source, into: work.tree)
        progress?(.rebuilding)
        let hidden = key != nil && format == .sevenZip &&
            (request.encryptFileNames ?? (info.format == .sevenZip && info.needsPassword ? info.hasEncryptedHeaders : true))
        var args = ["a", "-sae", format == .zip ? "-tzip" : "-t7z", "-y", "-spd", "-snl", "-bso0", "-bsp0", "-sccUTF-8"]
        if format == .zip { args.append("-mcu=on") }
        else { args += [hidden ? "-mhe=on" : "-mhe=off", info.isSolid ? "-ms=on" : "-ms=off"] }
        if key != nil {
            args.append("-p")
            if format == .zip { args.append("-mem=AES256") }
        }
        let result = try await SevenZip.run(.init(arguments: args + ["--", work.candidate.path, "."],
                                                  password: key, directory: work.tree))
        guard result.exitCode == 0 else { throw ArchiveError.createRejected("rebuild") }
        let version = try work.prepareCandidate(original: url, replace: replace)
        progress?(.verifying)
        try await manifest.verify(work.candidate, format: format, key: key, hidden: hidden)
        progress?(.committing)
        let output = try work.publish(name: name, originals: originals, version: version, replace: replace, info: info)
        if replace {
            for preference in LegacyEncodingPreference.allCases { cache.remove(url, version: info.version, encoding: preference) }
        }
        return ProtectionResult(url: output, version: version, replacedOriginal: replace)
    }
}
