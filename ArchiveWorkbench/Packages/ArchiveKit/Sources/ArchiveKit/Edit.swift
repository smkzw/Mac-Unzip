import Foundation

/// One change to an editable archive (ZIP and 7z).
public enum EditOperation: Sendable {
    /// Removes entries by id; a folder goes with its children.
    case delete(Set<Int>)
    /// Changes one filename in place. Its parent is never supplied by the caller.
    case rename(id: Int, to: String)
    /// Puts files and folders at `path` inside the archive ("" is the top level).
    case add([URL], to: String)

    public static func renameComponent(_ value: String) -> String? {
        guard let name = ContainingFolderPolicy.validName(value), !name.contains(":"),
              name.unicodeScalars.count <= 255 else { return nil }
        return name
    }
}

public struct EditPlan: Sendable {
    public var operations: [EditOperation]

    public init(_ operations: [EditOperation]) {
        self.operations = operations
    }
}

/// A plan resolved against a listing: stored names, and the entry count the
/// result is verified against.
struct PlannedEdit: Sendable {
    var deletions: [String] = []
    var renames: [(from: String, to: String)] = []
    var additions: [(source: URL, path: String)] = []
    var expectedCount = 0
}

enum EditPlanner {
    /// Whether every entry can be addressed by name in the external tool: names
    /// are stored as plain UTF-8 exactly as listed.
    static func isAddressable(_ entries: [Entry]) -> Bool {
        entries.allSatisfy { entry in
            guard !entry.isUnsafe, !entry.encodingRepaired else { return false }
            let stored = String(decoding: entry.rawName, as: UTF8.self)
            return stored == entry.path || stored == entry.path + "/"
        }
    }

    /// Checks a plan against the listing, or rejects it before anything is touched.
    static func resolve(_ plan: EditPlan, entries: [Entry]) throws -> PlannedEdit {
        guard !plan.operations.isEmpty else { throw ArchiveError.editRejected("nothing to change") }
        var result = PlannedEdit()
        result.expectedCount = entries.count
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var names = Set(entries.filter { !$0.isUnsafe }.map(\.path))
        var folders = Set(entries.filter { $0.isDirectory && !$0.isUnsafe }.map(\.path))

        /// Whether an item may live at `path`: nothing may sit on it, no file
        /// may be in its way, and a file may not cover what is already there.
        /// A folder of that name is fine for something that goes inside it.
        func ensureFree(_ path: String, folder: Bool, except moving: Set<String>) throws {
            let taken = names.contains { name in
                if moving.contains(name) { return false }
                if name == path { return true }
                if path.hasPrefix(name + "/"), !folders.contains(name) { return true }
                return !folder && name.hasPrefix(path + "/")
            }
            guard !taken else { throw ArchiveError.editRejected("name already in use") }
        }

        for operation in plan.operations {
            switch operation {
            case let .delete(selection):
                var doomed: Set<String> = []
                for id in selection {
                    guard let entry = byID[id], !entry.isUnsafe else { throw ArchiveError.editRejected("entry is gone") }
                    doomed.insert(entry.path)
                    for other in entries where other.path.hasPrefix(entry.path + "/") { doomed.insert(other.path) }
                }
                guard !doomed.isEmpty else { continue }
                result.deletions += doomed.sorted()
                result.expectedCount -= doomed.count
                names.subtract(doomed)
                folders.subtract(doomed)

            case let .rename(id, input):
                guard let entry = byID[id], !entry.isUnsafe else { throw ArchiveError.editRejected("entry is gone") }
                guard let name = EditOperation.renameComponent(input) else { throw ArchiveError.editRejected("invalid name") }
                let newPath = entry.parentPath.map { $0 + "/" + name } ?? name
                guard newPath != entry.path else { continue }
                let moving = Set(entries.map(\.path).filter { $0 == entry.path || $0.hasPrefix(entry.path + "/") })
                try ensureFree(newPath, folder: entry.isDirectory, except: moving)
                let moved = moving.sorted().map { ($0, newPath + String($0.dropFirst(entry.path.count))) }
                let movedFolders = moving.filter { folders.contains($0) }.map { newPath + String($0.dropFirst(entry.path.count)) }
                result.renames += moved
                names.subtract(moving)
                folders.subtract(moving)
                moved.forEach { names.insert($0.1) }
                movedFolders.forEach { folders.insert($0) }

            case let .add(items, basePath):
                guard !items.isEmpty else { throw ArchiveError.editRejected("nothing to add") }
                if !basePath.isEmpty {
                    try validateName(basePath)
                    // Adding the staging tree also materializes implied parents.
                    var parent = ""
                    for part in basePath.split(separator: "/") {
                        parent = parent.isEmpty ? String(part) : parent + "/" + part
                        if names.insert(parent).inserted {
                            folders.insert(parent)
                            result.expectedCount += 1
                        }
                    }
                }
                let priorCount = result.additions.count
                for item in items {
                    let prefix = basePath.isEmpty ? "" : basePath + "/"
                    let original = item.lastPathComponent
                    var path = prefix + original
                    var attempt = 2
                    while names.contains(path) || names.contains(where: { $0.hasPrefix(path + "/") }) {
                        path = prefix + ExtractionRoot.uniquified(original, attempt: attempt)
                        attempt += 1
                    }
                    try validateName(path)
                    for (source, target, folder) in try inventory(of: item.standardizedFileURL, under: path) {
                        try ensureFree(target, folder: folder, except: [])
                        result.additions.append((source, target))
                        names.insert(target)
                        if folder { folders.insert(target) }
                    }
                }
                result.expectedCount += result.additions.count - priorCount
            }
        }
        return result
    }

    static func validateName(_ path: String) throws {
        guard !path.isEmpty else { throw ArchiveError.editRejected("empty name") }
        do {
            try ArchivePathPolicy().validate(path)
        } catch {
            throw ArchiveError.editRejected("invalid name")
        }
    }

    /// The item itself and everything below it, with the path each gets inside
    /// the archive and whether it is a folder.
    private static func inventory(
        of item: URL, under path: String
    ) throws -> [(source: URL, path: String, folder: Bool)] {
        var st = stat()
        guard item.withUnsafeFileSystemRepresentation({ $0.map { lstat($0, &st) } ?? -1 }) == 0 else {
            throw ArchiveError.editRejected("missing \(item.lastPathComponent)")
        }
        guard st.st_mode & S_IFMT == S_IFDIR else { return [(item, path, false)] }
        let children = try FileManager.default.contentsOfDirectory(atPath: item.path).sorted()
        var result: [(source: URL, path: String, folder: Bool)] = [(item, path, true)]
        for child in children {
            result += try inventory(of: item.appendingPathComponent(child), under: path + "/" + child)
        }
        return result
    }
}

/// Runs a resolved plan on a clone of the archive, verifies the result, and
/// only then swaps the clone in. The original is replaced by one `rename`, so
/// it is always either the old file or the new one, never a half-written mix.
enum EditApplier {
    static let commitLock = NSLock()

    private struct Journal: Codable {
        let temporary: String
    }

    @concurrent
    static func apply(
        _ edit: PlannedEdit, to original: URL, version: FileVersion, password: SecurePassword?, encrypting: Bool,
        keepsHiddenNames: Bool, journalDirectory: URL?
    ) async throws {
        let id = UUID().uuidString
        let temporary = original.deletingLastPathComponent().appendingPathComponent(".macunzip-edit-\(id)")
        guard (try? FileVersion(original)) == version else { throw ArchiveError.sourceChanged }
        try clone(original, to: temporary)

        let journal = journalDirectory?.appendingPathComponent("edit-journal-\(id).json")
        if let journal {
            try? FileManager.default.createDirectory(at: journal.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(Journal(temporary: temporary.path)).write(to: journal, options: .atomic)
        }
        do {
            if !edit.deletions.isEmpty {
                try await SevenZip.delete(temporary, names: edit.deletions, password: password)
            }
            if !edit.renames.isEmpty {
                try await SevenZip.rename(temporary, pairs: edit.renames, password: password)
            }
            if !edit.additions.isEmpty {
                let staging = FileManager.default.temporaryDirectory
                    .appendingPathComponent("macunzip-add-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                defer { TreeRemoval.remove(staging) }
                for (source, path) in edit.additions {
                    let target = staging.appendingPathComponent(path)
                    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    var st = stat()
                    if lstat(source.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR {
                        // Inventory already includes the descendants individually.
                        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                    } else {
                        try clone(source, to: target)
                    }
                }
                try await SevenZip.add(temporary, from: staging, password: password, encrypting: encrypting, zip: original.pathExtension.lowercased() == "zip")
            }

            // Read the result back before it is allowed to replace anything.
            let problems = try await SevenZip.test(temporary, password: password)
            guard problems.isEmpty else { throw ArchiveError.editRejected("verification failed") }
            let listing = try await SevenZip.list(temporary, password: password)
            guard listing.entries.count == edit.expectedCount else {
                throw ArchiveError.editRejected("the archive did not change as planned")
            }
            if encrypting, !edit.additions.isEmpty,
               !listing.fullyEncrypted {
                throw ArchiveError.editRejected("added files were not encrypted")
            }
            // An archive that hid its file names must keep hiding them.
            if keepsHiddenNames, (try? await SevenZip.list(temporary, password: nil)) != nil {
                throw ArchiveError.editRejected("file names are no longer hidden")
            }
            // The replacement keeps the quarantine record of the download.
            if let quarantine = Quarantine.value(of: original) { Quarantine.set(temporary.path, quarantine) }
            try Task.checkCancellation()
            let problem = try commitLock.withLock {
                var attributes = stat()
                guard lstat(original.path, &attributes) == 0, FileVersion(attributes) == version,
                      attributes.st_mode & S_IFMT == S_IFREG, attributes.st_nlink == 1,
                      attributes.st_mode & 0o222 != 0, access(original.path, W_OK) == 0 else { throw ArchiveError.sourceChanged }
                return replace(temporary, original)
            }
            guard problem == 0 else { throw ArchiveError.io(String(cString: strerror(problem))) }
            if let journal { try? FileManager.default.removeItem(at: journal) }
        } catch {
            _ = temporary.withUnsafeFileSystemRepresentation { $0.map { unlink($0) } ?? -1 }
            if let journal { try? FileManager.default.removeItem(at: journal) }
            throw error
        }
    }

    /// Removes what an interrupted edit left behind.
    static func recover(journalDirectory: URL?) {
        guard let journalDirectory else { return }
        let journals = (try? FileManager.default.contentsOfDirectory(at: journalDirectory, includingPropertiesForKeys: nil)) ?? []
        for journal in journals {
            let name = journal.lastPathComponent
            guard name == "edit-journal.json" || (name.hasPrefix("edit-journal-") && name.hasSuffix(".json")),
                  let data = try? Data(contentsOf: journal),
                  let record = try? JSONDecoder().decode(Journal.self, from: data) else { continue }
            let leaf = (record.temporary as NSString).lastPathComponent
            if name == "edit-journal.json" {
                guard leaf.hasPrefix("."), leaf.hasSuffix(".macunzip-edit") else { continue }
            } else {
                let id = String(name.dropFirst("edit-journal-".count).dropLast(5))
                guard UUID(uuidString: id) != nil, leaf == ".macunzip-edit-" + id else { continue }
            }
            var st = stat()
            if lstat(record.temporary, &st) == 0 {
                guard st.st_mode & S_IFMT == S_IFREG, st.st_uid == geteuid(), st.st_nlink == 1,
                      unlink(record.temporary) == 0 else { continue }
            } else if errno != ENOENT { continue }
            try? FileManager.default.removeItem(at: journal)
        }
    }

    private static func replace(_ from: URL, _ to: URL) -> Int32 {
        var problem: Int32 = 0
        from.withUnsafeFileSystemRepresentation { source in
            to.withUnsafeFileSystemRepresentation { destination in
                guard let source, let destination else {
                    problem = EINVAL
                    return
                }
                if rename(source, destination) != 0 { problem = errno }
            }
        }
        return problem
    }

    /// Copies `source` to `destination`: a clone where the volume allows it
    /// (instant on APFS, no extra space until a file changes), else byte by byte.
    static func clone(_ source: URL, to destination: URL) throws {
        var st = stat()
        guard source.withUnsafeFileSystemRepresentation({ $0.map { lstat($0, &st) } ?? -1 }) == 0 else {
            throw ArchiveError.io("missing \(source.lastPathComponent)")
        }
        switch st.st_mode & S_IFMT {
        case S_IFDIR:
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            for child in try FileManager.default.contentsOfDirectory(atPath: source.path).sorted() {
                try clone(source.appendingPathComponent(child), to: destination.appendingPathComponent(child))
            }
        case S_IFLNK:
            let target = try FileManager.default.destinationOfSymbolicLink(atPath: source.path)
            try FileManager.default.createSymbolicLink(atPath: destination.path, withDestinationPath: target)
        case S_IFREG:
            let cloned = source.withUnsafeFileSystemRepresentation { from in
                destination.withUnsafeFileSystemRepresentation { to in
                    guard let from, let to else { return Int32(-1) }
                    return clonefile(from, to, UInt32(CLONE_NOFOLLOW))
                }
            }
            if cloned != 0 {
                guard copyfile(source.path, destination.path, nil, copyfile_flags_t(COPYFILE_ALL)) == 0 else {
                    throw ArchiveError.io("copy \(source.lastPathComponent)")
                }
            }
        default:
            throw ArchiveError.editRejected("unsupported item \(source.lastPathComponent)")
        }
    }
}
