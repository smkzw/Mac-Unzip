import Foundation

public enum ExtractSelection: Sendable {
    case all
    case entries(Set<Int>)
}

public enum ContainingFolderPolicy: Sendable {
    case automaticSmart, alwaysCreate(named: String), extractLoose
}

public struct ConflictItem: Sendable {
    public let sourceName: String
    public let sourceSize: UInt64
    public let sourceModified: Date?
    public let destination: URL
    public let destinationSize: UInt64
    public let destinationModified: Date?
    public let isDirectory: Bool
}

public struct ConflictDecision: Sendable {
    public enum Action: Sendable { case keepBoth, overwrite, skip, cancel }
    public let action: Action
    public var applyToRemaining: Bool
    public init(_ action: Action, applyToRemaining: Bool = false) {
        self.action = action
        self.applyToRemaining = applyToRemaining
    }
    public static let keepBoth = Self(.keepBoth)
    public static let overwrite = Self(.overwrite)
    public static let skip = Self(.skip)
    public static let cancel = Self(.cancel)
}

public enum ConflictPolicy: Sendable {
    case keepBoth, overwrite, skip
    case ask(@Sendable (ConflictItem) async -> ConflictDecision)
}

/// Per extraction, serial publication decisions. No global preference or shared continuation.
struct ConflictResolver {
    let policy: ConflictPolicy
    var remaining: ConflictDecision.Action?
    private(set) var skippedConflicts = 0

    private static func fileCount(_ url: URL) throws -> Int {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw ArchiveError.io("cannot count publication") }
        if info.st_mode & S_IFMT == S_IFDIR {
            return try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                .reduce(0) { try $0 + fileCount($1) }
        }
        return info.st_mode & S_IFMT == S_IFREG ? 1 : 0
    }

    mutating func place(_ source: URL, at destination: URL) async throws {
        try Task.checkCancellation()
        var existing = stat()
        let exists = lstat(destination.path, &existing) == 0
        guard exists else {
            let result = renameExclusive(source, to: destination)
            guard result == 0 else { throw ArchiveError.outputExists }
            return
        }
        let sourceAttributes = try FileManager.default.attributesOfItem(atPath: source.path)
        let targetAttributes = try FileManager.default.attributesOfItem(atPath: destination.path)
        let decision: ConflictDecision.Action
        if let remaining { decision = remaining }
        else {
            switch policy {
            case .keepBoth: decision = .keepBoth
            case .overwrite: decision = .overwrite
            case .skip: decision = .skip
            case let .ask(handler):
                let answer = await handler(ConflictItem(
                    sourceName: destination.lastPathComponent,
                    sourceSize: (sourceAttributes[.size] as? NSNumber)?.uint64Value ?? 0,
                    sourceModified: sourceAttributes[.modificationDate] as? Date,
                    destination: destination,
                    destinationSize: (targetAttributes[.size] as? NSNumber)?.uint64Value ?? 0,
                    destinationModified: targetAttributes[.modificationDate] as? Date,
                    isDirectory: existing.st_mode & S_IFMT == S_IFDIR
                ))
                decision = answer.action
                if answer.applyToRemaining { remaining = decision }
            }
        }
        try Task.checkCancellation()
        switch decision {
        case .cancel: throw ArchiveError.cancelled
        case .skip:
            skippedConflicts += try Self.fileCount(source)
            TreeRemoval.remove(source)
        case .keepBoth:
            for attempt in 2...10_000 {
                let name = ExtractionRoot.uniquified(destination.lastPathComponent, attempt: attempt)
                let result = renameExclusive(source, to: destination.deletingLastPathComponent().appendingPathComponent(name))
                if result == 0 { return }
                guard result == EEXIST else { throw ArchiveError.io(String(cString: strerror(result))) }
            }
            throw ArchiveError.outputExists
        case .overwrite:
            // Swap directory entries atomically; never follow a destination symlink.
            // The replaced object moves into our staging tree for cleanup.
            guard renameatx_np(AT_FDCWD, source.path, AT_FDCWD, destination.path, UInt32(RENAME_SWAP)) == 0 else {
                throw ArchiveError.io(String(cString: strerror(errno)))
            }
            TreeRemoval.remove(source)
        }
    }
}
