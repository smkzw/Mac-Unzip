import Foundation

public enum ExtractSelection: Sendable {
    case all
    case entries(Set<Int>)
}

public enum ContainingFolderPolicy: Sendable {
    case automaticSmart, alwaysCreate(named: String), extractLoose

    public static func validName(_ input: String) -> String? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
              input.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return name
    }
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

/// Protect both names and hard-link aliases, including sibling split volumes.
struct ProtectedSources {
    private var paths: Set<String> = []
    private var identities: Set<Identity> = []
    private struct Identity: Hashable {
        let device: Int32
        let inode: UInt64
        init(_ version: FileVersion) { device = version.device; inode = version.inode }
    }

    init(_ info: ArchiveInfo) throws {
        let url = info.url
        var urls = [url]
        identities.insert(Identity(info.version))
        let name = url.lastPathComponent.lowercased()
        if info.volumeCount > 1 || Int(url.pathExtension) != nil || ["zip", "rar"].contains(url.pathExtension.lowercased()) {
            let family = Self.family(name)
            let siblings = try FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            urls += siblings.filter { Self.family($0.lastPathComponent.lowercased()) == family }
        }
        for source in urls {
            paths.insert(source.resolvingSymlinksInPath().standardizedFileURL.path)
            if let version = try? FileVersion(source) { identities.insert(Identity(version)) }
        }
    }

    private static func family(_ name: String) -> String {
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        if Int(ext) != nil { return base }
        if ext.count >= 3, Int(ext.dropFirst()) != nil {
            if ext.first == "z" { return base + ".zip" }
            if ext.first == "r" { return base + ".rar" }
        }
        if ext == "rar", let part = base.range(of: ".part", options: .backwards),
           Int(base[part.upperBound...]) != nil { return String(base[..<part.lowerBound]) + ".rar" }
        return name
    }

    func contains(_ target: URL) -> Bool {
        let path = target.resolvingSymlinksInPath().standardizedFileURL.path
        if paths.contains(path) || paths.contains(where: { $0.hasPrefix(path + "/") }) { return true }
        guard let version = try? FileVersion(target) else { return false }
        return identities.contains(Identity(version))
    }
}

/// Per extraction, serial publication decisions. No global preference or shared continuation.
struct ConflictResolver {
    let policy: ConflictPolicy
    var remaining: ConflictDecision.Action?
    private(set) var skippedConflicts = 0

    static func fileCount(_ url: URL) throws -> Int {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw ArchiveError.io("cannot count publication") }
        if info.st_mode & S_IFMT == S_IFDIR {
            return try TreeWalk.children(in: url)
                .reduce(0) { try $0 + fileCount($1) }
        }
        return info.st_mode & S_IFMT == S_IFREG ? 1 : 0
    }

    struct Placement {
        let source: URL
        let target: URL
        let action: ConflictDecision.Action
    }

    @discardableResult
    mutating func place(_ source: URL, at destination: URL) async throws -> URL? {
        guard let placement = try await plan(source, at: destination) else { return nil }
        return try commit([placement]).first
    }

    mutating func plan(_ source: URL, at destination: URL) async throws -> Placement? {
        try Task.checkCancellation()
        var existing = stat()
        guard lstat(destination.path, &existing) == 0 else {
            return Placement(source: source, target: destination, action: .keepBoth)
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
            return nil
        case .keepBoth, .overwrite:
            return Placement(source: source, target: destination, action: decision)
        }
    }

    struct RollbackFailed: Error {}

    func commit(_ plans: [Placement], protecting archive: ArchiveInfo? = nil) throws -> [URL] {
        let protected = try plans.contains { $0.action == .overwrite } ? archive.map(ProtectedSources.init) : nil
        var moved: [Placement] = []
        do {
            for plan in plans {
                if plan.action == .overwrite, protected?.contains(plan.target) != true {
                    try swap(plan.source, plan.target)
                    moved.append(plan)
                } else {
                    let target = try keepBoth(plan.source, at: plan.target)
                    moved.append(Placement(source: plan.source, target: target, action: .keepBoth))
                }
            }
            return moved.map(\.target)
        } catch {
            var restored = true
            for plan in moved.reversed() {
                if plan.action == .overwrite {
                    do { try swap(plan.source, plan.target) } catch { restored = false }
                } else if renameExclusive(plan.target, to: plan.source) != 0 { restored = false }
            }
            if !restored { throw RollbackFailed() }
            throw error
        }
    }

    private func swap(_ source: URL, _ target: URL) throws {
        guard renameatx_np(AT_FDCWD, source.path, AT_FDCWD, target.path, UInt32(RENAME_SWAP)) == 0 else {
            throw ArchiveError.io(String(cString: strerror(errno)))
        }
    }

    private func keepBoth(_ source: URL, at destination: URL) throws -> URL {
        for attempt in 1...10_000 {
            let name = attempt == 1 ? destination.lastPathComponent : ExtractionRoot.uniquified(destination.lastPathComponent, attempt: attempt)
            let target = destination.deletingLastPathComponent().appendingPathComponent(name)
            let result = renameExclusive(source, to: target)
            if result == 0 { return target }
            guard result == EEXIST else { throw ArchiveError.io(String(cString: strerror(result))) }
        }
        throw ArchiveError.outputExists
    }
}
