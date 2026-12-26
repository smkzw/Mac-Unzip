import Foundation
import Synchronization

public struct EngineConfiguration: Sendable {
    /// Where listings are cached. Nil disables the cache.
    public var cacheDirectory: URL?
    /// Where the one-line journal of an edit in progress is kept.
    public var journalDirectory: URL?
    /// Allow external helpers while opening archives; disable in extension processes.
    public var allowsExternalTools = true
    public var budget: ResourceBudget = .extractionDefault

    public init(cacheDirectory: URL?, journalDirectory: URL?) {
        self.cacheDirectory = cacheDirectory
        self.journalDirectory = journalDirectory
    }

    public init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.init(
            cacheDirectory: home.appendingPathComponent("Library/Caches/MacUnzip/Index", isDirectory: true),
            journalDirectory: home.appendingPathComponent("Library/Application Support/MacUnzip", isDirectory: true)
        )
    }

    /// Writes nothing outside the extraction folders (tests, benchmarks).
    public static let ephemeral = EngineConfiguration(cacheDirectory: nil, journalDirectory: nil)
}

/// Where an extraction ends up.
public enum ExtractionDestination: Sendable {
    /// Next to the archive: a lone file, or a single folder named like the
    /// archive, comes out directly; anything else goes into a new folder named
    /// after the archive. This is what people expect from a double-click.
    /// A selection comes out as stored (see below).
    case besideArchive
    /// The archive's top-level items come out next to it, exactly as stored: a
    /// file never replaces one that is there (`Name 2` instead), a folder joins
    /// one of the same name.
    case looseBesideArchive
    /// A new folder inside an existing one; its parent must exist.
    case folder(URL)
    /// Into a folder that is there already: the archive's top-level items come
    /// out as stored, by the rules above. The folder must exist.
    case into(URL)
}

public struct ExtractOptions: Sendable {
    /// Persistent parent when the opened archive itself is temporary.
    public var originDirectoryURL: URL?
    public var folderPolicy: ContainingFolderPolicy = .automaticSmart
    public var conflictPolicy: ConflictPolicy = .keepBoth
    /// Go ahead although the archive exceeds the safety budget.
    public var overrideLimits = false
    /// Apply Finder tags, icons and attributes from `__MACOSX` / `._` sidecars
    /// to their files instead of leaving the sidecars around.
    public var restoreMacMetadata = true
    public var skipSystemJunk = false

    public init() {}
}

public struct ExtractionOutcome: Sendable {
    public let destination: URL
    public let report: ExtractionReport
}

/// Entry point of the engine. Every operation runs off the caller's thread and
/// reports progress from a background thread.
public final class ArchiveEngine: Sendable {
    public let configuration: EngineConfiguration
    let cache: IndexCache

    public init(configuration: EngineConfiguration = EngineConfiguration()) {
        self.configuration = configuration
        cache = IndexCache(directory: configuration.cacheDirectory)
    }

    /// Removes what an edit interrupted by a crash or force quit left behind. Call once at launch.
    public func recoverInterruptedEdits() {
        EditApplier.recover(journalDirectory: configuration.journalDirectory)
        ProtectionWorkspace.recover(in: configuration.journalDirectory)
    }

    /// Lists an archive. A password is needed only when the archive asks for
    /// one (thrown as `.passwordRequired` / `.wrongPassword`); entry ids stay
    /// the same before and after unlocking, so a selection survives it.
    @concurrent
    public func open(
        _ url: URL, password: SecurePassword? = nil, encoding: LegacyEncodingPreference = .automatic
    ) async throws -> OpenArchive {
        try await ArchiveLister.open(
            url.standardizedFileURL, password: password, encoding: encoding,
            configuration: configuration, cache: cache
        )
    }

    @concurrent
    public func create(_ request: CreationRequest, progress: ProgressHandler? = nil) async throws -> CreationResult {
        try await ArchiveCreator.create(request, progress: progress)
    }
}

/// An archive that is open: its listing and the reader behind it. A value type:
/// pass it anywhere, share it freely.
public struct OpenArchive: Sendable {
    public var info: ArchiveInfo
    let source: Source
    /// The password this archive was unlocked with.
    public let password: SecurePassword?
    let encoding: LegacyEncodingPreference
    let configuration: EngineConfiguration
    let cache: IndexCache

    public var url: URL { info.url }
    public var compressedSize: UInt64 { info.compressedSize }

    /// Opens the same archive again with another password or encoding; ids are unchanged.
    @concurrent
    public func reopened(password: SecurePassword? = nil, encoding: LegacyEncodingPreference? = nil) async throws -> OpenArchive {
        try await ArchiveLister.open(
            url, password: password, encoding: encoding ?? self.encoding,
            configuration: configuration, cache: cache
        )
    }

    // MARK: Reading

    /// A visible listing alone proves nothing about the content password.
    /// Validate an encrypted payload when present, even after unlocking the header.
    @concurrent
    public func validatePassword(selection: Set<Int>? = nil) async throws {
        guard info.needsPassword else { return }
        guard password != nil else { throw ArchiveError.passwordRequired }
        if case .zip = source { return try await validateZIPPassword(selection: selection) }
        // Updating a plain 7z with -mhe=on can encrypt the directory alone.
        // Its successful password-challenged listing is the only evidence available.
        if info.format == .sevenZip, info.hasEncryptedHeaders,
           !info.entries.contains(where: { $0.isEncrypted && $0.size > 0 }) { return }
        try await validateThroughSevenZip(passwordProbe(selection))
    }

    /// A ZIP may use different passwords for different members.
    private func passwordProbe(_ selection: Set<Int>?) throws -> Entry {
        // Empty stored ZipCrypto members have no payload to authenticate: their
        // empty CRC matches even when the password is wrong. Prefer a complete
        // selected stream, otherwise use another nonempty encrypted member.
        let safe = info.entries.lazy.filter { $0.isEncrypted && $0.isRegularFile && $0.size > 0 }
        if let selection, let chosen = safe.filter({ selection.contains($0.id) }).min(by: { $0.size < $1.size }) {
            return chosen
        }
        guard let entry = safe.min(by: { $0.size < $1.size }) else {
            throw ArchiveError.editRejected("no protected content")
        }
        return entry
    }

    private func validateThroughSevenZip(_ entry: Entry) async throws {
        let count = Mutex<UInt64>(0)
        try await SevenZip.stream(url, entry: toolName(entry), password: password) { chunk in
            count.withLock { $0 += UInt64(chunk.count) }
        }
        guard count.withLock({ $0 }) == entry.size else { throw ArchiveError.corrupted("size mismatch") }
    }

    /// ZIP central directories can be listed even with a wrong password.
    @concurrent
    public func validateZIPPassword(selection: Set<Int>? = nil) async throws {
        guard case let .zip(zip) = source, info.needsPassword else { return }
        let entry = try passwordProbe(selection)
        do {
            try ZipReader.stream(zip, index: entry.id, password: password) { _ in try Task.checkCancellation() }
        } catch let error as ArchiveError where error == .unsupportedMethod || error == .unsupportedEncryption {
            try await validateThroughSevenZip(entry)
        }
    }

    /// The entry's bytes, for preview and Quick Look. Larger than `maxBytes` is refused.
    @concurrent
    public func read(_ entry: Entry, maxBytes: UInt64 = 256 << 20) async throws -> Data {
        try await cancelledAsError {
            try checkReadable(entry)
            switch source {
        case let .zip(zip):
            do {
                return try ZipReader.data(zip, index: entry.id, password: password, maxBytes: maxBytes)
            } catch ArchiveError.corrupted where entry.isEncrypted && password != nil {
                // ZipCrypto checks one byte of the password: with a wrong one that
                // slipped through, the data comes out as garbage.
                throw ArchiveError.wrongPassword
            } catch let error as ArchiveError where error == .unsupportedMethod || error == .unsupportedEncryption {
                // A method libarchive lacks (Shrink, Implode…): 7-Zip still has it.
                return try await throughSevenZip(entry, maxBytes: maxBytes)
            }
        case let .library(listing):
            return try await offPoolWhenPiped(listing) { stop in
                try TarReader.data(url: url, listing: listing, entry: entry, maxBytes: maxBytes, password: password, stop: stop)
            }
        case .sevenZip:
            return try await throughSevenZip(entry, maxBytes: maxBytes)
        }
        }
    }

    /// A piped archive is read through blocking pipe calls, which belong on a
    /// dispatch thread, not on the task pool. Everything else stays where it is.
    private func offPoolWhenPiped<T: Sendable>(
        _ listing: TarListing, _ body: @escaping @Sendable (TarReader.Stop) throws -> T
    ) async throws -> T {
        guard listing.isPiped else { return try body(TarReader.Stop()) }
        return try await offPool(body)
    }

    private func cancelledAsError<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch is CancellationError {
            throw ArchiveError.cancelled
        }
    }

    private func checkReadable(_ entry: Entry) throws {
        guard !entry.isUnsafe, entry.isRegularFile else { throw ArchiveError.unsafePath(entry.path) }
        if entry.isEncrypted || info.hasEncryptedHeaders, password == nil { throw ArchiveError.passwordRequired }
    }

    private func throughSevenZip(_ entry: Entry, maxBytes: UInt64) async throws -> Data {
        let collector = ByteCollector()
        try await SevenZip.stream(url, entry: toolName(entry), password: password) { chunk in
            guard collector.count + chunk.count <= maxBytes else {
                throw ArchiveError.resourceLimit("entry larger than \(maxBytes) bytes")
            }
            collector.append(chunk)
        }
        return collector.data
    }

    /// Reads the whole archive through without writing anything and reports
    /// every member that turned out damaged. Throws when nothing could be
    /// tested (no password, a wrong one, a job cancelled).
    @concurrent
    public func verify(progress: ProgressHandler? = nil) async throws -> [EntryProblem] {
        try await cancelledAsError {
            try await Verifier.verify(source, url: url, info: info, password: password, progress: progress)
        }
    }

    /// Streams one entry into a new file, for drag-out and Quick Look of large
    /// entries. A failed or cancelled write leaves no file behind.
    @concurrent
    public func write(_ entry: Entry, to destination: URL) async throws {
        try await cancelledAsError {
        try checkReadable(entry)
        guard entry.size <= UInt64(Int.max) else { throw ArchiveError.resourceLimit("entry too large") }
        let created = destination.withUnsafeFileSystemRepresentation {
            $0.map { open($0, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o644) } ?? -1
        }
        guard created >= 0 else { throw ArchiveError.io("create \(destination.lastPathComponent)") }
        // A download's quarantine record follows its contents wherever they go.
        if let quarantine = Quarantine.value(of: url) { Quarantine.tag(created, quarantine) }
        var openDescriptor: Int32? = created
        defer {
            if let fd = openDescriptor {
                close(fd)
                _ = destination.withUnsafeFileSystemRepresentation { $0.map { unlink($0) } ?? -1 }
            }
        }
        let writer = FileWriter(descriptor: created)
        switch source {
        case let .zip(zip):
            do {
                try ZipReader.stream(zip, index: entry.id, password: password) { try writer.write($0) }
            } catch ArchiveError.corrupted where entry.isEncrypted && password != nil {
                throw ArchiveError.wrongPassword
            } catch let error as ArchiveError where error == .unsupportedMethod || error == .unsupportedEncryption {
                guard ftruncate(created, 0) == 0, lseek(created, 0, SEEK_SET) >= 0 else { throw ArchiveError.io("reset output") }
                try await SevenZip.stream(url, entry: toolName(entry), password: password) { try writer.write($0) }
            }
        case let .library(listing):
            try await offPoolWhenPiped(listing) { stop in
                try TarReader.stream(
                    url: url, listing: listing, entry: entry, maxBytes: UInt64.max, password: password, stop: stop
                ) { try writer.write($0) }
            }
        case .sevenZip:
            try await SevenZip.stream(url, entry: toolName(entry), password: password) { try writer.write($0) }
        }
        if let modified = entry.modified {
            var times = [timespec(tv_sec: 0, tv_nsec: 0), timespec(tv_sec: Int(modified), tv_nsec: 0)]
            futimens(created, &times)
        }
        guard close(created) == 0 else {
            openDescriptor = nil
            _ = destination.withUnsafeFileSystemRepresentation { $0.map { unlink($0) } ?? -1 }
            throw ArchiveError.io("close \(destination.lastPathComponent)")
        }
        openDescriptor = nil
        }
    }

    /// The stored name, which is how 7-Zip addresses an entry.
    private func toolName(_ entry: Entry) -> String {
        String(decoding: entry.rawName, as: UTF8.self)
    }

    // MARK: Extraction

    /// An explicit empty selection is never interpreted as the whole archive.
    public func extract(
        to destination: ExtractionDestination = .besideArchive,
        selection: ExtractSelection,
        options: ExtractOptions = ExtractOptions(),
        progress: ProgressHandler? = nil
    ) async throws -> ExtractionOutcome {
        let ids: Set<Int>?
        switch selection {
        case .all: ids = nil
        case let .entries(selected):
            guard !selected.isEmpty else { throw ArchiveError.entryFailed("empty selection") }
            ids = selected
        }
        return try await extract(to: destination, selection: ids, options: options, progress: progress)
    }

    /// Extracts the whole archive or a selection.
    ///
    /// Stage first, resolve all conflicts, then publish each top-level object
    /// with an exclusive rename or an atomic swap.
    @concurrent
    public func extract(
        to destination: ExtractionDestination = .besideArchive,
        selection: Set<Int>? = nil,
        options: ExtractOptions = ExtractOptions(),
        progress: ProgressHandler? = nil
    ) async throws -> ExtractionOutcome {
        try await cancelledAsError {
        try Task.checkCancellation()
        var layout = try Self.layout(destination, info: info, selection: selection, options: options)
        let restore = options.restoreMacMetadata && !options.skipSystemJunk
        let selected = restore ? Self.withSidecars(selection, in: info.entries) : selection
        let (entries, expandedBytes, skipped) = try checkBudget(selected, options: options)
        if skipped > 0 && entries.isEmpty {
            var report = ExtractionReport()
            report.skippedSystemJunkCount = skipped
            return ExtractionOutcome(destination: layout.parent, report: report)
        }
        let effective = skipped > 0 ? Set(entries.map(\.id)) : selected
        let quarantine = Quarantine.value(of: url)
        let staging = layout.parent.appendingPathComponent(
            ".macunzip-partial-\(UUID().uuidString)"
        )
        do {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        } catch {
            throw ArchiveError.io("create folder \(layout.name)")
        }
        var report: ExtractionReport
        do {
            report = try await extract(
                into: staging, entries: entries, selection: effective, expandedBytes: expandedBytes,
                options: options, quarantine: quarantine, progress: progress
            )
        } catch {
            // Cancelled, out of space, wrong password…: nothing half-done is left behind.
            TreeRemoval.remove(staging)
            throw error
        }
        var cleanUp = true
        defer {
            if cleanUp {
                TreeRemoval.remove(staging)
            }
        }
        // Native writers abandon the failed member before recording its problem.
        // Publish the surviving entries under the same conflict policy.
        let items = try TreeWalk.children(in: staging)
        report.skippedSystemJunkCount = skipped
        if items.isEmpty {
            // Junk was filtered before extraction, so only the remaining entries count here.
            guard report.isComplete, !entries.isEmpty, report.skippedUnsafe + report.skippedLinks == entries.count else {
                throw ArchiveError.corrupted(report.problems.first?.reason ?? "nothing was extracted")
            }
            return ExtractionOutcome(destination: layout.parent, report: report)
        }
        if layout.mode == .single, items.count != 1 {
            layout.mode = .folder
            layout.name = Naming.stem(of: info.fileName)
        }
        let count = try ConflictResolver.fileCount(staging)
        let final: (destination: URL, skipped: Int)
        do {
            final = try await publishWithPolicy(staging, items: items, layout: layout, policy: options.conflictPolicy)
        } catch is ConflictResolver.RollbackFailed {
            cleanUp = false // Never discard an original that could not be restored.
            throw ArchiveError.io("recover original items in \(staging.path)")
        }
        report.skippedConflicts = final.skipped
        report.publishedFiles = count - final.skipped
        return ExtractionOutcome(destination: final.destination, report: report)
        }
    }

    private func checkBudget(_ selection: Set<Int>?, options: ExtractOptions) throws -> (entries: [Entry], bytes: UInt64, skipped: Int) {
        var skipped = 0
        var entries: [Entry] = []
        var bytes: UInt64 = 0
        for entry in info.entries where selection?.contains(entry.id) ?? true {
            if options.skipSystemJunk && SystemJunkFilter.matches(entry) {
                skipped += 1
                continue
            }
            entries.append(entry)
            bytes &+= entry.size
        }
        try Task.checkCancellation()
        if skipped > 0 && entries.isEmpty { return ([], 0, skipped) }
        if info.needsPassword, password == nil { throw ArchiveError.passwordRequired }
        let estimate = ResourceEstimate(
            compressedBytes: compressedSize, expandedBytes: bytes, entries: UInt64(entries.count), depth: UInt64(info.maximumDepth)
        )
        switch configuration.budget.evaluate(estimate) {
        case .allow:
            break
        case .blockOverrideable(let reason):
            guard options.overrideLimits else { throw ArchiveError.resourceLimit(String(describing: reason)) }
        case .blockNonOverrideable(let reason):
            throw ArchiveError.resourceLimit(String(describing: reason))
        }
        return (entries, bytes, skipped)
    }

    /// A selection with what it is missing of itself: the sidecars Finder keeps
    /// for its files and folders (`__MACOSX/._name`), so that what comes out
    /// keeps its tags, icons and attributes. The whole archive has them already.
    private static func withSidecars(_ selection: Set<Int>?, in entries: [Entry]) -> Set<Int>? {
        guard let selection else { return nil }
        let chosen = Set(selection.filter { entries.indices.contains($0) }.map { entries[$0].path })
        var complete = selection
        for (id, entry) in entries.enumerated()
        where entry.isMacMetadataSidecar && !entry.isUnsafe && !complete.contains(id) {
            guard let target = entry.macMetadataTarget, chosen.contains(target) || chosen.contains(target + "/") else { continue }
            complete.insert(id)
        }
        return complete
    }

    private static func layout(
        _ destination: ExtractionDestination, info: ArchiveInfo, selection: Set<Int>?, options: ExtractOptions
    ) throws -> Layout {
        var layout = Layout(parent: options.originDirectoryURL ?? info.url.deletingLastPathComponent(), name: Naming.stem(of: info.fileName), mode: .folder)
        switch options.folderPolicy {
        case .automaticSmart: break
        case .extractLoose:
            switch destination {
            case let .into(url): layout.parent = url
            case let .folder(url): layout.parent = url.deletingLastPathComponent()
            default: break
            }
            layout.mode = .loose
            return layout
        case let .alwaysCreate(name):
            switch destination {
            case let .into(url): layout.parent = url
            case let .folder(url): layout.parent = url.deletingLastPathComponent()
            default: break
            }
            guard let valid = ContainingFolderPolicy.validName(name) else { throw ArchiveError.unsafePath(name) }
            layout.name = valid
            return layout
        }
        switch destination {
        case let .folder(url):
            layout.parent = url.deletingLastPathComponent()
            layout.name = url.lastPathComponent
            return layout
        case let .into(url):
            layout.parent = url
            layout.mode = .loose
            return layout
        case .looseBesideArchive:
            layout.mode = .loose
            return layout
        case .besideArchive:
            break
        }
        guard selection == nil else {
            // A selection has no single "container" name: its items come out as stored.
            layout.mode = .loose
            return layout
        }
        if !options.skipSystemJunk && !options.restoreMacMetadata && info.entries.contains(where: \.isMacMetadataSidecar) {
            return layout
        }
        let items = info.topLevelItems(skippingSystemJunk: options.skipSystemJunk, restoringMacMetadata: options.restoreMacMetadata)
        guard items.count == 1, let item = items.first else { return layout }
        let exact = info.entries.first { $0.path == item }
        let isFolder = exact?.isDirectory ?? true
        if !isFolder {
            // A lone file (`data.csv.gz`, or an archive holding one document) comes out as that file.
            layout.name = item
            layout.mode = .single
        } else if options.skipSystemJunk || item.caseInsensitiveCompare(layout.name) == .orderedSame {
            // `Trip.zip` holding `Trip/`: the folder comes out directly, as Finder does.
            layout.name = item
            layout.mode = .single
        }
        return layout
    }

    private struct Layout {
        var parent: URL
        var name: String
        var mode: Mode

        enum Mode {
            /// The staging folder itself becomes `parent/name`.
            case folder
            /// Staging holds one item, which becomes `parent/name`.
            case single
            /// Every item of staging moves next to the archive under its own name.
            case loose
        }
    }

    private func publishWithPolicy(
        _ staging: URL, items: [URL], layout: Layout, policy: ConflictPolicy
    ) async throws -> (destination: URL, skipped: Int) {
        let sources: [URL]
        switch layout.mode {
        case .folder: sources = [staging]
        case .single: sources = items
        case .loose:
            sources = items.sorted { $0.path < $1.path }
        }
        var resolver = ConflictResolver(policy: policy, mergeKeepBothFolders: layout.mode == .loose)
        var placements: [ConflictResolver.Placement] = []
        for source in sources {
            let name = layout.mode == .loose ? source.lastPathComponent : layout.name
            try await resolver.plan(source, at: layout.parent.appendingPathComponent(name), into: &placements)
        }
        // After all prompts, commit without cancellation points. Swapped objects
        // stay in staging until the entire batch has been published.
        try Task.checkCancellation()
        let urls = try resolver.commit(placements, protecting: info)
        let target = layout.parent.appendingPathComponent(layout.name)
        let destination = resolver.merged[target] == nil ? urls.first ?? layout.parent : target
        return (layout.mode == .loose ? layout.parent : destination, resolver.skippedConflicts)
    }

    private func extract(
        into staging: URL, entries: [Entry], selection: Set<Int>?, expandedBytes: UInt64,
        options: ExtractOptions, quarantine: Data?, progress: ProgressHandler?
    ) async throws -> ExtractionReport {
        let handler: ProgressHandler = progress ?? { _ in }
        var report: ExtractionReport
        switch source {
        case let .zip(zip):
            let root = try ExtractionRoot(url: staging, quarantine: quarantine)
            report = try await ParallelExtractor.extract(
                zip, entries: info.entries, selection: selection, into: root, password: password, progress: handler
            )
            let unsupported = Set(report.problems.filter { $0.reason.hasPrefix("unsupported") }.map(\.path))
            if !unsupported.isEmpty {
                // A method or cipher libarchive lacks (Deflate64, Implode…):
                // only those members are read again, through 7-Zip.
                let retry = Set(entries.filter { unsupported.contains($0.path) }.map(\.id))
                report.problems.removeAll { $0.reason.hasPrefix("unsupported") }
                let recovered = try await extractThroughSevenZip(
                    staging, entries: info.entries.filter { retry.contains($0.id) }, selection: retry, expandedBytes: 0, quarantine: quarantine, progress: nil
                )
                report.files = recovered.files
                report.bytes = recovered.bytes
                report.renamed += recovered.renamed
                report.renamedPaths.merge(recovered.renamedPaths) { _, actual in actual }
                report.skippedLinks += recovered.skippedLinks
                report.problems += recovered.problems
            }
        case let .library(listing):
            let root = try ExtractionRoot(url: staging, quarantine: quarantine)
            if listing.allowsDirectCopy(of: selection) {
                let copied = try await ParallelExtractor.copy(
                    url: url, listing: listing, entries: info.entries, selection: selection, into: root, progress: handler
                )
                report = copied.report
                if !copied.deferred.isEmpty {
                    // Sparse, hardlinked or unusually laid-out members: libarchive reads them sequentially.
                    let rest = try TarReader.extractSequential(
                        listing: listing, selection: copied.deferred, into: root, stats: ExtractionStats(), progress: handler
                    )
                    report.files += rest.files
                    report.bytes += rest.bytes
                    report.problems += rest.problems
                    report.renamedPaths.merge(rest.renamedPaths) { _, actual in actual }
                    report.skippedLinks += rest.skippedLinks
                    report.unpackedMetadata += rest.unpackedMetadata
                }
            } else if listing.isPiped {
                report = try await offPool { stop in
                    try TarReader.extractSequential(
                        listing: listing, selection: selection, into: root, stats: ExtractionStats(), progress: handler,
                        password: password, stop: stop
                    )
                }
            } else {
                report = try TarReader.extractSequential(
                    listing: listing, selection: selection, into: root, stats: ExtractionStats(), progress: handler
                )
            }
        case .sevenZip:
            report = try await extractThroughSevenZip(
                staging, entries: entries, selection: selection, expandedBytes: expandedBytes, quarantine: quarantine,
                progress: progress
            )
        }
        if options.restoreMacMetadata && !options.skipSystemJunk {
            report.unpackedMetadata = MacMetadata.unpack(in: staging, entries: entries, quarantine: quarantine)
        }
        return report
    }

    /// 7-Zip writes the regular files and folders. The engine makes every link
    /// itself and keeps what the path policy refuses away from the tool
    /// altogether: given such a name, 7-Zip resolves a leading `..` against the
    /// output folder and writes outside it. What ended up on disk is counted.
    private func extractThroughSevenZip(
        _ staging: URL, entries: [Entry], selection: Set<Int>?, expandedBytes: UInt64, quarantine: Data?,
        progress: ProgressHandler?
    ) async throws -> ExtractionReport {
        var include: [String] = []
        var exclude: [String] = []
        var written: [Entry] = []
        var links: [Entry] = []
        var solo: [Entry] = []
        let existing = TreeWalk.items(in: staging, removingLinks: false).filter { !$0.isDirectory }
        var taken = Set(existing.map { Self.diskKey($0.path) })
        let stats = ExtractionStats()
        for entry in entries where selection?.contains(entry.id) ?? true {
            let name = toolName(entry)
            if entry.isUnsafe {
                stats.addSkippedUnsafe()
                // A selection never reaches the tool; a whole archive must be told to skip it.
                guard selection == nil else { continue }
                // A name with a line break fits no list file: refuse rather than let it loose.
                guard !Self.hasLineBreak(name) else { throw ArchiveError.unsafePath(entry.path) }
                exclude.append(name)
            } else if entry.isSymlink {
                links.append(entry)
                if selection == nil, !Self.hasLineBreak(name) { exclude.append(name) }
            } else {
                written.append(entry)
                // Names this disk tells apart less finely than the archive (case,
                // Unicode form) would overwrite each other: all but the first are
                // written one by one and get an alternative name, as everywhere else.
                if !entry.isDirectory {
                    let key = Self.diskKey(entry.path)
                    if taken.contains(key) { solo.append(entry) } else { taken.insert(key) }
                }
            }
        }
        let soloIDs = Set(solo.map(\.id))
        if selection != nil {
            // A directory include makes 7zz recursively include unselected children.
            // Create explicit folders ourselves, even when all their children were skipped.
            let root = try ExtractionRoot(url: staging, quarantine: quarantine)
            for directory in written where directory.isDirectory { try root.ensureDirectory(directory.path) }
            include = written.filter { !$0.isDirectory && !soloIDs.contains($0.id) }.map(toolName)
        }
        if selection == nil { exclude += solo.map(toolName).filter { !Self.hasLineBreak($0) } }

        let files = written.filter { !$0.isDirectory }.count
        let total = expandedBytes
        let needsTool = selection == nil ? written.count > solo.count : !include.isEmpty
        let problems = !needsTool ? [] : try await SevenZip.extract(url, into: staging, password: password, include: include, exclude: exclude) { percent in
            progress?(
                Progress(completedBytes: total / 100 * UInt64(percent), totalBytes: total, totalItems: files)
            )
        }

        let root = try ExtractionRoot(url: staging, quarantine: quarantine)
        if !problems.isEmpty {
            // 7zz may leave partial files on disk. An absent closing record alone
            // does not invalidate earlier members with their full payload.
            let earlier = Set(existing.map { Self.diskKey($0.path) })
            let ordinary = written.filter { !$0.isDirectory && !soloIDs.contains($0.id) }
            let sizes = Dictionary(uniqueKeysWithValues: ordinary.map { (Self.diskKey($0.path), $0.size) })
            let failed = Set(problems.map(Self.subject).filter { !$0.isEmpty }.map(Self.diskKey))
            let ambiguous = problems.count >= 50 || problems.contains {
                $0 != "Unexpected end of archive" && sizes[Self.diskKey(Self.subject($0))] == nil
            }
            for item in TreeWalk.items(in: staging, removingLinks: true) where !item.isDirectory {
                let key = Self.diskKey(item.path)
                guard !earlier.contains(key), ambiguous || failed.contains(key) || sizes[key] != item.size else { continue }
                guard unlink(staging.appendingPathComponent(item.path).path) == 0 else {
                    throw ArchiveError.io("discard partial output")
                }
            }
            // Unattributed or truncated diagnostics require per-entry verification.
            if ambiguous { solo += ordinary }
        }
        for entry in solo {
            do {
                let file = try root.create(entry.path, stats: stats)
                defer { file.abandon() }
                try await SevenZip.stream(url, entry: toolName(entry), password: password) { chunk in
                    try file.writer.write(chunk)
                }
                var st = stat()
                guard fstat(file.writer.descriptor, &st) == 0, st.st_size >= 0, UInt64(st.st_size) == entry.size else {
                    throw ArchiveError.corrupted("size mismatch")
                }
                _ = try file.finish(modified: entry.modified, entryID: entry.id)
                stats.addFile()
                stats.addBytes(entry.size)
            } catch is CancellationError {
                throw ArchiveError.cancelled
            } catch let error as ArchiveError {
                if ParallelExtractor.isFatal(error) { throw error }
                stats.addProblem(entry.path, ParallelExtractor.reason(error))
            }
        }

        // No link was asked of the tool: any found here came from a name with a
        // line break and goes, before the engine makes the links it approves of.
        var filesOnDisk = 0
        var bytes: UInt64 = 0
        for item in TreeWalk.items(in: staging, removingLinks: true) where !item.isDirectory {
            filesOnDisk += 1
            bytes += item.size
        }
        // Fewer files than entries, with no error from 7-Zip: they overwrote each other.
        if filesOnDisk < existing.count + files, problems.isEmpty {
            stats.addProblem("", "\(existing.count + files - filesOnDisk) files are missing after extraction")
        }
        for link in links {
            // ZIP and 7z keep a link's target as the entry's content; 7-Zip's
            // listing spells it out for RAR only.
            var target = link.linkTarget
            if target == nil { target = await Self.linkContent(of: link, in: url, password: password) }
            ParallelExtractor.materialize(link, target: target, root: root, stats: stats)
        }
        if let quarantine { await Quarantine.apply(quarantine, to: staging) }

        var report = stats.snapshot
        report.files = filesOnDisk
        report.bytes = bytes
        let reported = Set(report.problems.map(\.path))
        report.problems.insert(
            contentsOf: problems.filter { !reported.contains(Self.subject($0)) }
                .map { EntryProblem(path: Self.subject($0), reason: $0) }, at: 0
        )
        return report
    }

    /// The text a link entry holds, which is its target. A few bytes at most.
    private static func linkContent(of entry: Entry, in url: URL, password: SecurePassword?) async -> String? {
        let collector = ByteCollector()
        do {
            try await SevenZip.stream(url, entry: String(decoding: entry.rawName, as: UTF8.self), password: password) { chunk in
                guard collector.count + chunk.count <= 4_096 else { throw ArchiveError.resourceLimit("link target too long") }
                collector.append(chunk)
            }
        } catch {
            return nil
        }
        let target = String(decoding: collector.data, as: UTF8.self)
        return target.isEmpty || target.contains("\0") ? nil : target
    }

    /// `ERROR: CRC Failed : dir/file` → `dir/file`.
    private static func subject(_ line: String) -> String {
        guard let separator = line.range(of: " : ") else { return "" }
        return String(line[separator.upperBound...])
    }

    private static func hasLineBreak(_ name: String) -> Bool {
        name.contains("\n") || name.contains("\r")
    }

    /// How this disk tells names apart: case and Unicode form do not count.
    /// ASCII names, the common case, are folded without going through ICU.
    private static func diskKey(_ path: String) -> [UInt8] {
        var bytes = [UInt8]()
        bytes.reserveCapacity(path.utf8.count)
        for byte in path.utf8 {
            if byte >= 0x80 { return Array(path.precomposedStringWithCanonicalMapping.lowercased().utf8) }
            bytes.append(byte >= 65 && byte <= 90 ? byte + 32 : byte)
        }
        return bytes
    }

    // MARK: Editing

    /// Changes the archive itself (add, delete, rename). The work happens on a
    /// clone that replaces the original only after it was read back and counted.
    @concurrent
    public func apply(_ plan: EditPlan) async throws -> OpenArchive {
        guard (try? FileVersion(url)) == info.version else { throw ArchiveError.sourceChanged }
        guard info.isEditable, EditPlanner.isAddressable(info.entries) else {
            throw ArchiveError.editRejected("this archive cannot be edited")
        }
        if info.needsPassword, password == nil { throw ArchiveError.passwordRequired }
        let edit = try EditPlanner.resolve(plan, entries: info.entries)
        try await EditApplier.apply(
            edit, to: url, version: info.version, password: password,
            encrypting: info.needsPassword, keepsHiddenNames: info.hasEncryptedHeaders,
            journalDirectory: configuration.journalDirectory
        )
        // The archive is a new file now; its old cache record is already dead.
        return try await reopened(password: password)
    }
}

/// Everything the engine needs to list any archive, in the order that serves
/// it best: the ZIP reader, then libarchive (cached when that was expensive),
/// then 7-Zip.
enum ArchiveLister {
    @concurrent
    static func open(
        _ url: URL, password: SecurePassword?, encoding: LegacyEncodingPreference,
        configuration: EngineConfiguration, cache: IndexCache
    ) async throws -> OpenArchive {
        do {
            return try await list(url, password: password, encoding: encoding, configuration: configuration, cache: cache)
        } catch is CancellationError {
            throw ArchiveError.cancelled
        }
    }

    private static func list(
        _ url: URL, password: SecurePassword?, encoding: LegacyEncodingPreference,
        configuration: EngineConfiguration, cache: IndexCache
    ) async throws -> OpenArchive {
        let version = try FileVersion(url)
        // One lookup by file identity: an unchanged archive skips listing altogether.
        if let cached = cache.load(url, version: version, encoding: encoding) {
            var archive = Self.archive(from: cached, url: url, version: version, password: password, encoding: encoding, configuration: configuration, cache: cache)
            archive.info.fromCache = true
            return archive
        }
        switch FormatDetector.signature(of: url) {
        case .sevenZip, .rar:
            if !configuration.allowsExternalTools {
                let listing = try TarReader.list(url: url)
                if let damage = listing.damage { throw ArchiveError.corrupted(damage) }
                return Self.archive(from: listing, url: url, version: version, password: password,
                                    encoding: encoding, configuration: configuration, cache: cache)
            }
            return try await throughSevenZip(url, version: version, password: password, encoding: encoding, configuration: configuration, cache: cache)
        case .other:
            break
        }
        // ZIP has the fastest reader of all: only its directory is read.
        if let zip = try? ZipArchive(url: url, version: version) {
            return OpenArchive(
                info: Self.info(url: url, version: version, format: .zip, formatName: "ZIP", entries: ZipEntryDecoder.entries(zip, encodingOverride: encoding)),
                source: .zip(zip), password: password, encoding: encoding, configuration: configuration, cache: cache
            )
        }
        // zstd is decoded by 7-Zip while it is read: a pipe, and a dispatch thread.
        let piped = TarReader.isZstandard(url)
        guard !piped || configuration.allowsExternalTools else { throw ArchiveError.unsupportedMethod }
        let library: TarListing? = piped
            ? try await offPool { stop in try TarReader.list(url: url, password: password, stop: stop) }
            : try? TarReader.list(url: url)
        if let listing = library, !listing.entries.isEmpty || listing.isStream {
            // Listing a compressed or piped stream means decoding all of it,
            // and a large tar still costs a full pass: both are worth remembering.
            if !listing.uncompressed || listing.isPiped || listing.entries.count >= 2_000 {
                cache.store(
                    CachedIndex(kind: .library, tarListing: listing, sevenZip: nil, hasEncryptedHeaders: false, formatName: listing.displayFormat),
                    for: url, version: version, encoding: encoding
                )
            }
            return Self.archive(
                from: listing, url: url, version: version, password: password, encoding: encoding, configuration: configuration, cache: cache
            )
        }
        guard configuration.allowsExternalTools else { throw ArchiveError.unsupportedMethod }
        return try await throughSevenZip(url, version: version, password: password, encoding: encoding, configuration: configuration, cache: cache)
    }

    /// 7z and RAR go to 7-Zip first: it handles solid archives, encrypted file
    /// names and volume sets better than anyone. It is also the last resort for
    /// everything neither native reader understands (DMG, ISO, CAB, a damaged ZIP).
    private static func throughSevenZip(
        _ url: URL, version: FileVersion, password: SecurePassword?, encoding: LegacyEncodingPreference,
        configuration: EngineConfiguration, cache: IndexCache
    ) async throws -> OpenArchive {
        // Compressed and encrypted 7z headers share the same marker. Only a
        // password challenge while listing means the names were hidden.
        let listing: SevenZipListing
        let encryptedHeaders: Bool
        do {
            listing = try await SevenZip.list(url, password: nil)
            encryptedHeaders = false
        } catch ArchiveError.passwordRequired where password != nil {
            listing = try await SevenZip.list(url, password: password)
            encryptedHeaders = true
        }
        // A listing that needed a password is not written to disk: encrypted
        // file names are meant to stay hidden.
        // A single file identity cannot validate a set of volumes.
        if password == nil, listing.volumeCount == 1, !listing.entries.isEmpty {
            cache.store(
                CachedIndex(kind: .sevenZip, tarListing: nil, sevenZip: listing, hasEncryptedHeaders: false, formatName: Naming.displayType(listing.typeName)),
                for: url, version: version, encoding: encoding
            )
        }
        return OpenArchive(
            info: Self.info(
                url: url, version: version, format: listing.format, formatName: Naming.displayType(listing.typeName),
                entries: listing.entries, volumeCount: listing.volumeCount, isSolid: listing.isSolid,
                hasEncryptedHeaders: encryptedHeaders, warning: listing.damage, compressedSize: listing.totalPhysicalSize
            ),
            source: .sevenZip(typeName: listing.typeName), password: password, encoding: encoding,
            configuration: configuration, cache: cache
        )
    }

    private static func archive(
        from listing: TarListing, url: URL, version: FileVersion, password: SecurePassword?,
        encoding: LegacyEncodingPreference, configuration: EngineConfiguration, cache: IndexCache
    ) -> OpenArchive {
        OpenArchive(
            info: Self.info(
                url: url, version: version, format: listing.format, formatName: listing.displayFormat, entries: listing.entries,
                warning: listing.damage
            ),
            source: .library(listing), password: password, encoding: encoding, configuration: configuration, cache: cache
        )
    }

    private static func archive(
        from index: CachedIndex, url: URL, version: FileVersion, password: SecurePassword?,
        encoding: LegacyEncodingPreference, configuration: EngineConfiguration, cache: IndexCache
    ) -> OpenArchive {
        if let listing = index.tarListing {
            return Self.archive(
                from: listing, url: url, version: version, password: password, encoding: encoding, configuration: configuration, cache: cache
            )
        }
        let listing = index.sevenZip ?? SevenZipListing(typeName: "", entries: [], volumeCount: 1, isSolid: false, damage: nil)
        return OpenArchive(
            info: Self.info(
                url: url, version: version, format: listing.format, formatName: index.formatName, entries: listing.entries,
                volumeCount: listing.volumeCount, isSolid: listing.isSolid, hasEncryptedHeaders: index.hasEncryptedHeaders, warning: listing.damage
            ),
            source: .sevenZip(typeName: listing.typeName), password: password, encoding: encoding,
            configuration: configuration, cache: cache
        )
    }

    private static func info(
        url: URL, version: FileVersion, format: ArchiveFormat, formatName: String, entries: [Entry],
        volumeCount: Int = 1, isSolid: Bool = false, hasEncryptedHeaders: Bool = false, warning: String? = nil, compressedSize: UInt64? = nil
    ) -> ArchiveInfo {
        var info = ArchiveInfo(
            url: url, version: version, format: format, formatName: formatName, entries: entries,
            volumeCount: volumeCount, isSolid: isSolid, hasEncryptedHeaders: hasEncryptedHeaders, compressedSize: compressedSize
        )
        info.warning = warning
        return info
    }
}

/// Runs a blocking reader on a dispatch thread rather than on the task pool.
/// The thread has no task of its own, so the reader is told through `Stop`
/// when the caller was cancelled.
func offPool<T: Sendable>(_ body: @escaping @Sendable (TarReader.Stop) throws -> T) async throws -> T {
    let stop = TarReader.Stop()
    return try await withTaskCancellationHandler {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try body(stop))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    } onCancel: {
        stop.stop()
    }
}

/// Names shown to the user and used for new folders.
public enum Naming {
    /// 7-Zip's type names as a badge: "Rar5" → "RAR5", "Cab" → "CAB".
    static func displayType(_ name: String) -> String {
        switch name.lowercased() {
        case "zip": "ZIP"
        case "7z": "7Z"
        case "rar5": "RAR5"
        case "rar", "rar4": "RAR4"
        case "dmg": "DMG"
        case "iso", "udf": "ISO"
        default: name.uppercased()
        }
    }

    /// The file extensions the engine is named by. The app declares every one
    /// of them as a document type; a test of the app holds the two together.
    public static let fileExtensions: [String] = [
        ".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst", ".tar.zstd", ".tgz", ".tbz2", ".txz", ".tzst",
        ".zip", ".7z", ".rar", ".tar", ".gz", ".bz2", ".xz", ".zst", ".zstd", ".cab", ".iso", ".dmg", ".ar", ".cpio", ".lha", ".lzh",
    ]

    /// `Backup.7z.001`, `photos.tar.gz`, `Report.zip` → `Backup`, `photos`, `Report`.
    public static func stem(of fileName: String) -> String {
        var name = fileName
        if let last = name.split(separator: ".").last, last.count == 3, last.allSatisfy({ $0.isNumber }) {
            name = String(name.dropLast(4))
        }
        let lower = name.lowercased()
        for suffix in fileExtensions where lower.hasSuffix(suffix) {
            return String(name.dropLast(suffix.count))
        }
        return (name as NSString).deletingPathExtension
    }
}

enum Source: Sendable {
    case zip(ZipArchive)
    case library(TarListing)
    case sevenZip(typeName: String)
}

/// Accumulates bytes on the drain thread of a 7-Zip stream.
final class ByteCollector: @unchecked Sendable {
    private(set) var data = Data()

    var count: Int { data.count }

    func append(_ chunk: Data) {
        data.append(chunk)
    }
}

enum FormatDetector {
    enum Signature: Sendable {
        case sevenZip, rar, other
    }

    /// Only the formats 7-Zip handles strictly better than libarchive are told apart.
    static func signature(of url: URL) -> Signature {
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return .other }
        defer { close(fd) }
        var buffer = [UInt8](repeating: 0, count: 8)
        guard buffer.withUnsafeMutableBytes({ pread(fd, $0.baseAddress, 8, 0) }) == 8 else { return .other }
        if buffer[0] == 0x37, buffer[1] == 0x7A, buffer[2] == 0xBC, buffer[3] == 0xAF, buffer[4] == 0x27, buffer[5] == 0x1C {
            return .sevenZip
        }
        if buffer[0] == 0x52, buffer[1] == 0x61, buffer[2] == 0x72, buffer[3] == 0x21, buffer[4] == 0x1A, buffer[5] == 0x07 {
            return .rar
        }
        return .other
    }
}
