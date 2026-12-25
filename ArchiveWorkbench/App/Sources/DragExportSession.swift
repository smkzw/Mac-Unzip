import ArchiveKit
import Foundation
import Synchronization

/// Owned by promise delegates, independently of the originating tab.
actor DragExportSession {
    enum State: Sendable { case waiting, extracting, ready, completed, cancelled, failed }
    let id = UUID()
    private let archive: OpenArchive
    private let selection: Set<Int>
    private var preparation: Task<(URL, [Int: String]), Error>?
    private var deliveries: [UUID: Task<Void, Error>] = [:]
    private static let roots = Mutex<Set<URL>>([])
    private var staging: URL?
    private var activeWrites = 0
    private var ended = false
    private var abandoned = false
    private var failed = false
    private var idleTimer: Task<Void, Never>?
    struct Abandoned: Error {}

    nonisolated static func cleanUpOnTermination() {
        let paths = roots.withLock { $0 }
        for path in paths { try? FileManager.default.removeItem(at: path) }
    }

    nonisolated static func makeRoot(beside destination: URL) throws -> URL {
        let root = destination.deletingLastPathComponent().appendingPathComponent(".macunzip-drag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        roots.withLock { _ = $0.insert(root) }
        return root
    }

    nonisolated static func remove(_ root: URL?) {
        guard let root else { return }
        try? FileManager.default.removeItem(at: root)
        roots.withLock { _ = $0.remove(root) }
    }

    private var pendingIDs: Set<Int>
    private let nestedSource: NestedSource?
    private(set) var state: State = .waiting
    private(set) var progress: ArchiveKit.Progress?

    init(archive: OpenArchive, selection: Set<Int>, promises: Set<Int>, source: NestedSource?) {
        pendingIDs = promises
        nestedSource = source
        self.archive = archive
        self.selection = selection
        let entries = archive.info.entries.filter { selection.contains($0.id) && !$0.isDirectory }
        progress = ArchiveKit.Progress(totalBytes: entries.reduce(0) { $0 &+ $1.size }, totalItems: entries.count)
    }

    deinit {
        preparation?.cancel()
        for delivery in deliveries.values { delivery.cancel() }
        idleTimer?.cancel()
        Self.remove(staging)
    }

    func cancel() {
        guard state == .waiting || state == .extracting || state == .ready else { return }
        state = .cancelled
        preparation?.cancel()
        for delivery in deliveries.values { delivery.cancel() }
        idleTimer?.cancel()
        finishIfIdle()
    }

    /// Finder may start promises after the drag animation, or accept only a
    /// subset. A running extraction/copy is never subject to the idle timeout.
    func endDrag(cancelled: Bool) {
        ended = true
        if cancelled && activeWrites == 0 { cancel() }
        else { finishIfIdle() }
    }

    private func finishIfIdle() {
        guard activeWrites == 0 else { return }
        if !pendingIDs.isEmpty && state != .cancelled {
            guard ended, idleTimer == nil else { return }
            idleTimer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self else { return }
                await self.expire()
            }
            return
        }
        Self.remove(staging)
        staging = nil
        if state != .cancelled {
            state = failed ? .failed : .completed
            if !failed, var value = progress {
                value.completedBytes = value.totalBytes
                value.completedItems = value.totalItems
                progress = value
            }
        }
    }

    private func expire() {
        guard !Task.isCancelled, activeWrites == 0 else { return }
        abandoned = true
        cancel()
    }

    struct Snapshot: Sendable { let state: State; let progress: ArchiveKit.Progress? }
    func snapshot() -> Snapshot { Snapshot(state: state, progress: progress) }
    private func update(_ value: ArchiveKit.Progress) {
        guard state == .extracting || state == .ready else { return }
        progress = value
    }

    func write(id nodeID: Int, path: String, folder: Bool, to destination: URL) async throws {
        if abandoned { throw Abandoned() }
        guard state != .cancelled, pendingIDs.contains(nodeID) else { throw ArchiveError.cancelled }
        idleTimer?.cancel()
        idleTimer = nil
        activeWrites += 1
        var delivered = false
        defer {
            if !delivered { failed = true }
            activeWrites -= 1
            pendingIDs.remove(nodeID)
            finishIfIdle()
        }
        if preparation == nil {
            let root = try Self.makeRoot(beside: destination)
            staging = root
            let archive = archive, selection = selection
            state = .extracting
            preparation = Task { [weak self] in
                guard !selection.isEmpty else { return (root, [:]) }
                var options = ExtractOptions()
                options.restoreMacMetadata = false
                let outcome = try await archive.extract(to: .folder(root.appendingPathComponent("payload")),
                                                        selection: selection, options: options) { [weak self] progress in
                    Task { await self?.update(progress) }
                }
                guard outcome.report.problems.isEmpty else { throw ArchiveError.corrupted("incomplete drag export") }
                try Task.checkCancellation()
                return (outcome.destination, outcome.report.renamedPaths)
            }
        }
        let (root, renamed) = try await preparation!.value
        guard state != .cancelled else { throw ArchiveError.cancelled }
        try Task.checkCancellation()
        state = .ready
        let source = root.appendingPathComponent(renamed[nodeID] ?? path)
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".macunzip-promise-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let deliveryID = UUID()
        let empty = selection.isEmpty && folder
        let copying = Task.detached {
            try Task.checkCancellation()
            if empty { try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false) }
            else { try FileManager.default.copyItem(at: source, to: temporary) }
            try Task.checkCancellation()
        }
        deliveries[deliveryID] = copying
        defer { deliveries[deliveryID] = nil }
        try await withTaskCancellationHandler { try await copying.value } onCancel: { copying.cancel() }
        guard state != .cancelled else { throw ArchiveError.cancelled }
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: temporary, to: destination)
        delivered = true
    }
}
