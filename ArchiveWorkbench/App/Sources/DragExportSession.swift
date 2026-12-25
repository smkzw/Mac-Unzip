import ArchiveKit
import Foundation

/// Owned by promise delegates, independently of the originating tab.
actor DragExportSession {
    enum State: Sendable { case waiting, extracting, ready, completed, cancelled, failed }
    let id = UUID()
    private let archive: OpenArchive
    private let selection: Set<Int>
    private var preparation: Task<URL, Error>?
    private var deliveries: [UUID: Task<Void, Error>] = [:]
    private var staging: URL?
    private var pendingPaths: Set<String>
    private(set) var state: State = .waiting
    private(set) var progress: ArchiveKit.Progress?

    init(archive: OpenArchive, selection: Set<Int>, paths: Set<String>) {
        pendingPaths = paths
        self.archive = archive
        self.selection = selection
        let entries = archive.info.entries.filter { selection.contains($0.id) && !$0.isDirectory }
        progress = ArchiveKit.Progress(totalBytes: entries.reduce(0) { $0 &+ $1.size }, totalItems: entries.count)
    }

    deinit {
        preparation?.cancel()
        for delivery in deliveries.values { delivery.cancel() }
        if let staging { try? FileManager.default.removeItem(at: staging) }
    }

    func cancel() {
        guard state == .waiting || state == .extracting || state == .ready else { return }
        state = .cancelled
        preparation?.cancel()
        for delivery in deliveries.values { delivery.cancel() }
        if let staging { try? FileManager.default.removeItem(at: staging) }
        staging = nil
    }

    struct Snapshot: Sendable { let state: State; let progress: ArchiveKit.Progress? }
    func snapshot() -> Snapshot { Snapshot(state: state, progress: progress) }
    private func update(_ value: ArchiveKit.Progress) {
        guard state == .extracting || state == .ready else { return }
        progress = value
    }

    func write(path: String, folder: Bool, to destination: URL) async throws {
        guard state != .cancelled else { throw ArchiveError.cancelled }
        if preparation == nil {
            let root = destination.deletingLastPathComponent().appendingPathComponent(".macunzip-drag-\(id.uuidString)")
            staging = root
            let archive = archive, selection = selection
            state = .extracting
            preparation = Task { [weak self] in
                do {
                    guard !selection.isEmpty else {
                        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
                        return root
                    }
                    let outcome = try await archive.extract(to: .folder(root), selection: selection) { [weak self] progress in
                        Task { await self?.update(progress) }
                    }
                    guard outcome.report.problems.isEmpty else { throw ArchiveError.corrupted("incomplete drag export") }
                    try Task.checkCancellation()
                    return outcome.destination
                } catch {
                    try? FileManager.default.removeItem(at: root)
                    throw error
                }
            }
        }
        do {
            let root = try await preparation!.value
            guard state != .cancelled else { throw ArchiveError.cancelled }
            try Task.checkCancellation()
            state = .ready
            let source = root.appendingPathComponent(path)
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
            pendingPaths.remove(path)
            if pendingPaths.isEmpty {
                try? FileManager.default.removeItem(at: root)
                staging = nil
                if var value = progress {
                    value.completedBytes = value.totalBytes
                    value.completedItems = value.totalItems
                    progress = value
                }
                state = .completed
            }
        } catch {
            if state != .cancelled { state = .failed }
            if let staging { try? FileManager.default.removeItem(at: staging) }
            staging = nil
            throw error
        }
    }
}
