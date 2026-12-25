import Foundation

/// Signals that the tar fast path cannot vouch for a member's layout.
private struct DeferredRead: Error {}

/// A counted permit that async callers wait for. Used to keep a handful of
/// file creators at a time: a disk commits each new file as a transaction, and
/// more creators only contend (measured on APFS: 28 µs per file with four,
/// 45 µs with eighteen).
final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var free: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(permits: Int) {
        free = max(1, permits)
    }

    /// Takes a permit, or parks `continuation` in the line for one.
    private func acquire(parking continuation: CheckedContinuation<Void, Never>?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard free > 0 else {
            if let continuation { waiters.append(continuation) }
            return false
        }
        free -= 1
        return true
    }

    func enter() async {
        if acquire(parking: nil) { return }
        await withCheckedContinuation { continuation in
            _ = acquire(parking: continuation)
        }
    }

    func leave() {
        lock.lock()
        defer { lock.unlock() }
        // The permit passes straight to the next in line.
        if waiters.isEmpty {
            free += 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// Lock-protected id set shared by workers.
final class WorkSet: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: Set<Int> = []

    func insert(_ id: Int) {
        lock.lock()
        ids.insert(id)
        lock.unlock()
    }

    var values: Set<Int> {
        lock.lock()
        defer { lock.unlock() }
        return ids
    }
}

/// Parallel extraction: each worker takes the next entry, decodes it and writes
/// it through the shared root. Per-entry failures are collected, not fatal.
enum ParallelExtractor {
    private enum Job {
        case file(Entry)
        case folder(Entry)
    }

    /// A ZIP member decoded through a private libarchive handle bound to its byte range.
    static func extract(
        _ zip: ZipArchive,
        entries: [Entry],
        selection: Set<Int>?,
        into root: ExtractionRoot,
        password: SecurePassword?,
        progress: @escaping ProgressHandler
    ) async throws -> ExtractionReport {
        let (jobs, links, stats, totalBytes) = classify(entries, selection: selection)
        try await run(
            jobs: jobs, totalBytes: totalBytes, root: root, stats: stats, progress: progress,
            mode: { zip.rawEntries[$0.id].unixMode & 0o111 != 0 ? 0o755 : 0o644 }
        ) { entry, writer in
            try ZipReader.stream(zip, index: entry.id, password: password) { chunk in
                try writer.write(chunk)
                stats.addBytes(UInt64(chunk.count))
            }
            if entry.isEncrypted { stats.addDecrypted() }
        }
        // ZIP stores a link's target as the entry's content.
        for link in links {
            let target = (try? ZipReader.data(zip, index: link.id, password: password, maxBytes: 4_096))
                .flatMap { String(data: $0, encoding: .utf8) }
            materialize(link, target: target, root: root, stats: stats)
        }
        if password != nil, stats.looksLikeWrongPassword { throw ArchiveError.wrongPassword }
        return finish(stats, totalBytes: totalBytes, items: jobs.count, progress: progress)
    }

    /// An uncompressed tar member copied straight from the file. Members whose
    /// on-disk layout the fast path cannot prove are returned for libarchive.
    static func copy(
        url: URL, listing: TarListing, entries: [Entry], selection: Set<Int>?, into root: ExtractionRoot,
        progress: @escaping ProgressHandler
    ) async throws -> (report: ExtractionReport, deferred: Set<Int>) {
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw ArchiveError.io("open") }
        defer { close(fd) }
        let (jobs, links, stats, totalBytes) = classify(entries, selection: selection)
        let deferred = WorkSet()
        try await run(
            jobs: jobs, totalBytes: totalBytes, root: root, stats: stats, progress: progress,
            mode: { listing.modes[$0.id] & 0o111 != 0 ? 0o755 : 0o644 },
            write: { entry, writer in
            guard let member = listing.member(of: entry, fd: fd) else {
                throw DeferredRead()
            }
            var buffer = [UInt8](repeating: 0, count: 1 << 16)
            var remaining = Int(entry.size)
            var position = member.start
            while remaining > 0 {
                try Task.checkCancellation()
                try buffer.withUnsafeMutableBytes { raw in
                    let n = pread(fd, raw.baseAddress, min(remaining, raw.count), off_t(position))
                    guard n > 0 else { throw ArchiveError.corrupted("truncated member") }
                    try writer.write(UnsafeRawBufferPointer(rebasing: raw[..<n]))
                    stats.addBytes(UInt64(n))
                    position += Int64(n)
                    remaining -= n
                }
            }
            for attribute in member.attributes { writer.setExtendedAttribute(attribute.name, attribute.value) }
        },
            deferred: deferred
        )
        for link in links {
            materialize(link, target: link.linkTarget, root: root, stats: stats)
        }
        return (finish(stats, totalBytes: totalBytes, items: jobs.count, progress: progress), deferred.values)
    }

    /// Creates `link` unless its target leaves the extraction folder.
    static func materialize(_ link: Entry, target: String?, root: ExtractionRoot, stats: ExtractionStats) {
        guard let target, link.hasInternalLinkTarget(target) else {
            stats.addSkippedLink()
            return
        }
        do {
            try root.symlink(link.path, target: target)
        } catch {
            stats.addProblem(link.path, "cannot create link")
        }
    }

    private static func classify(
        _ entries: [Entry], selection: Set<Int>?
    ) -> (jobs: [Job], links: [Entry], stats: ExtractionStats, totalBytes: UInt64) {
        var jobs: [Job] = []
        var links: [Entry] = []
        var totalBytes: UInt64 = 0
        let stats = ExtractionStats()
        for entry in entries where selection?.contains(entry.id) ?? true {
            if entry.isUnsafe {
                stats.addSkippedUnsafe()
            } else if entry.isDirectory {
                jobs.append(.folder(entry))
            } else if entry.isSymlink {
                links.append(entry)
            } else {
                jobs.append(.file(entry))
                totalBytes &+= entry.size
            }
        }
        return (jobs, links, stats, totalBytes)
    }

    private static func run(
        jobs: [Job], totalBytes: UInt64, root: ExtractionRoot, stats: ExtractionStats,
        progress: @escaping ProgressHandler, mode: @escaping @Sendable (Entry) -> mode_t,
        write: @escaping @Sendable (Entry, FileWriter) throws -> Void, deferred: WorkSet? = nil
    ) async throws {
        progress(Progress(totalBytes: totalBytes, totalItems: jobs.count))
        guard !jobs.isEmpty else { return }
        let cursor = WorkCursor()
        let finished = WorkCounter()
        let fatal = FirstError()
        let workers = min(16, max(1, ProcessInfo.processInfo.activeProcessorCount), max(1, (jobs.count + 7) / 8))
        // Creating a small file costs far more than decoding it, so how many run
        // at once matters more than how many threads there are. A large entry is
        // CPU-bound and takes as much parallelism as there is.
        let creators = Gate(permits: Self.smallFileCreators)

        // Progress is reported on its own schedule. The ticker is not part of the
        // group: a group waits for every child, and a sleeping ticker would add
        // its whole interval to every small extraction.
        let ticker = Task.detached(priority: .utility) {
            while finished.count < workers, !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(80))
                } catch {
                    return
                }
                let snapshot = stats.snapshot
                progress(Progress(completedBytes: snapshot.bytes, totalBytes: totalBytes, completedItems: snapshot.files, totalItems: jobs.count, currentEntryPath: stats.currentEntryPath))
            }
        }
        defer { ticker.cancel() }

        var stopped: Error?
        await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<workers {
                group.addTask {
                    // Workers stop taking work once one of them hit a fatal error.
                    while !Task.isCancelled, fatal.error == nil {
                        // One locked call: the index taken is the index used.
                        let index = cursor.next()
                        guard index < jobs.count else { break }
                        let entry: Entry
                        let job = jobs[index]
                        switch job {
                        case let .file(item): entry = item
                        case let .folder(item): entry = item
                        }
                        stats.setCurrentEntry(entry.path)
                        if case .folder = job {
                            do {
                                try root.ensureDirectory(entry.path)
                            } catch {
                                ParallelExtractor.record(error, path: entry.path, encrypted: false, stats: stats, fatal: fatal)
                            }
                            continue
                        }
                        if entry.size < Self.smallFileBytes { await creators.enter() }
                        do {
                            try Task.checkCancellation()
                            try root.write(entry.path, entryID: entry.id, mode: mode(entry), modified: entry.modified, stats: stats) { writer in
                                try write(entry, writer)
                            }
                            stats.addFile()
                        } catch is CancellationError {
                            if entry.size < Self.smallFileBytes { creators.leave() }
                            break
                        } catch is DeferredRead {
                            // Not a failure: the member is read through libarchive afterwards.
                            deferred?.insert(entry.id)
                        } catch {
                            record(error, path: entry.path, encrypted: entry.isEncrypted, stats: stats, fatal: fatal)
                        }
                        if entry.size < Self.smallFileBytes { creators.leave() }
                    }
                    finished.increment()
                }
            }
            while true {
                do {
                    if try await group.next() == nil { break }
                } catch is CancellationError {
                    continue
                } catch {
                    fatal.set(error)
                    group.cancelAll()
                }
            }
            // Workers stop quietly when the job is cancelled: without this the
            // half-written result would look like a complete one. The error is
            // raised only here, after the group has seen every worker out: a
            // group left by a throw cancels its children but does not wait, and
            // they would still be writing while the folder is cleaned up.
            stopped = Task.isCancelled ? ArchiveError.cancelled : fatal.error
        }
        if let stopped { throw stopped }
    }

    /// Below this, writing the file costs more than decoding its data.
    private static let smallFileBytes: UInt64 = 256 << 10
    private static let smallFileCreators = 4

    /// Disk, password and engine failures stop the job; a bad entry only costs that entry.
    static func record(_ error: Error, path: String, encrypted: Bool, stats: ExtractionStats, fatal: FirstError) {
        guard let error = error as? ArchiveError, !isFatal(error) else {
            fatal.set(error)
            return
        }
        if encrypted { stats.addDecryptionFailure() }
        stats.addProblem(path, reason(error))
    }

    private static func finish(
        _ stats: ExtractionStats, totalBytes: UInt64, items: Int, progress: @escaping ProgressHandler
    ) -> ExtractionReport {
        progress(Progress(completedBytes: totalBytes, totalBytes: totalBytes, completedItems: items, totalItems: items, currentEntryPath: stats.currentEntryPath))
        return stats.snapshot
    }

    static func isFatal(_ error: ArchiveError) -> Bool {
        switch error {
        case .io, .cancelled, .sourceChanged, .engineUnavailable, .passwordRequired, .wrongPassword: true
        case .entryFailed: false
        default: false
        }
    }

    /// Short technical reason for the problems list.
    static func reason(_ error: ArchiveError) -> String {
        switch error {
        case .unsupportedMethod: "unsupported compression method"
        case .unsupportedEncryption: "unsupported encryption"
        case .corrupted: "corrupted data"
        case .resourceLimit(let detail): "resource limit: \(detail)"
        case .unsafePath: "unsafe path"
        case .outputExists: "already exists"
        case let .io(detail), let .entryFailed(detail): detail
        case let .editRejected(detail), let .createRejected(detail): detail
        case .passwordRequired, .wrongPassword: "password"
        case .missingVolume: "missing volume"
        case .sourceChanged: "archive changed while reading"
        case .cancelled: "cancelled"
        case .unsupportedFormat: "unsupported format"
        case .engineUnavailable: "engine unavailable"
        }
    }
}

/// Reads every member to its end without writing anything, which is what
/// testing an archive means. Returns what turned out to be damaged.
enum Verifier {
    @concurrent
    static func verify(
        _ source: Source, url: URL, info: ArchiveInfo, password: SecurePassword?, progress: ProgressHandler?
    ) async throws -> [EntryProblem] {
        let handler: ProgressHandler = progress ?? { _ in }
        switch source {
        case let .zip(zip):
            return try await verifyZIP(zip, info: info, password: password, progress: handler)
        case let .library(listing):
            // Members go to /dev/null: reading them is the test, writing is not.
            let descriptor = Darwin.open("/dev/null", O_WRONLY | O_CLOEXEC)
            guard descriptor >= 0 else { throw ArchiveError.io("open /dev/null") }
            defer { close(descriptor) }
            let stats = ExtractionStats()
            let body: @Sendable (TarReader.Stop) throws -> ExtractionReport = { stop in
                try TarReader.extractSequential(
                    listing: listing, selection: nil, into: nil, stats: stats, progress: handler,
                    password: password, stop: stop, discarding: FileWriter(descriptor: descriptor)
                )
            }
            let report = listing.isPiped ? try await offPool(body) : try body(TarReader.Stop())
            return report.problems
        case .sevenZip:
            return try await SevenZip.test(url, password: password).map { line in
                EntryProblem(path: Self.subject(line), reason: line)
            }
        }
    }

    /// `ERROR: CRC Failed : dir/file` → `dir/file`.
    private static func subject(_ line: String) -> String {
        guard let separator = line.range(of: " : ") else { return "" }
        return String(line[separator.upperBound...])
    }

    private static func verifyZIP(
        _ zip: ZipArchive, info: ArchiveInfo, password: SecurePassword?, progress: @escaping ProgressHandler
    ) async throws -> [EntryProblem] {
        let entries = info.entries.filter { $0.isRegularFile }
        let total = info.totalSize
        let cursor = WorkCursor()
        let stats = ExtractionStats()
        let fatal = FirstError()
        let workers = min(16, max(1, ProcessInfo.processInfo.activeProcessorCount), max(1, (entries.count + 15) / 16))
        var stopped: Error?
        // Progress is reported on its own schedule, as with extraction.
        let ticker = Task.detached(priority: .utility) {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                progress(Progress(completedBytes: stats.snapshot.bytes, totalBytes: total))
            }
        }
        defer { ticker.cancel() }
        await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<workers {
                group.addTask {
                    while !Task.isCancelled, fatal.error == nil, let entry = next(entries, cursor) {
                        do {
                            try Task.checkCancellation()
                            try ZipReader.stream(zip, index: entry.id, password: password) { chunk in
                                stats.addBytes(UInt64(chunk.count))
                            }
                            stats.addFile()
                            if entry.isEncrypted { stats.addDecrypted() }
                        } catch is CancellationError {
                            break
                        } catch {
                            if entry.isEncrypted { stats.addDecryptionFailure() }
                            if entry.isEncrypted, let error = error as? ArchiveError, error == .wrongPassword {
                                // Decide only after all members: one damaged encrypted member
                                // does not invalidate a password that decoded another member.
                                stats.addProblem(entry.path, "corrupted data")
                            } else {
                                ParallelExtractor.record(error, path: entry.path, encrypted: false, stats: stats, fatal: fatal)
                            }
                        }
                    }
                }
            }
            while true {
                do {
                    if try await group.next() == nil { break }
                } catch is CancellationError {
                    continue
                } catch {
                    fatal.set(error)
                    group.cancelAll()
                }
            }
            stopped = Task.isCancelled ? ArchiveError.cancelled : fatal.error
        }
        if let stopped { throw stopped }
        if password != nil, stats.looksLikeWrongPassword { throw ArchiveError.wrongPassword }
        return stats.snapshot.problems
    }

    /// One locked call hands out one member; nil when they are gone.
    private static func next(_ entries: [Entry], _ cursor: WorkCursor) -> Entry? {
        let index = cursor.next()
        return index < entries.count ? entries[index] : nil
    }
}
