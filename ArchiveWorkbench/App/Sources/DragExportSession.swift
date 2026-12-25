import ArchiveKit
import Foundation

/// Owned by promise delegates, independently of the originating tab.
actor DragExportSession {
    enum State: Sendable { case waiting, extracting, ready, cancelled, failed }
    let id = UUID()
    private let archive: OpenArchive
    private let selection: Set<Int>
    private var preparation: Task<URL, Error>?
    private var staging: URL?
    private var pendingPaths: Set<String>
    private(set) var state: State = .waiting
    private(set) var progress: ArchiveKit.Progress?

    init(archive: OpenArchive, selection: Set<Int>, paths: Set<String>) {
        pendingPaths = paths
        self.archive = archive
        self.selection = selection
    }

    deinit {
        preparation?.cancel()
        if let staging { try? FileManager.default.removeItem(at: staging) }
    }

    func cancel() {
        state = .cancelled
        preparation?.cancel()
        if let staging { try? FileManager.default.removeItem(at: staging) }
        staging = nil
    }

    private func update(_ value: ArchiveKit.Progress) { progress = value }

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
            if selection.isEmpty && folder {
                try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
            } else {
                try FileManager.default.copyItem(at: source, to: temporary)
            }
            try Task.checkCancellation()
            try FileManager.default.moveItem(at: temporary, to: destination)
            pendingPaths.remove(path)
            if pendingPaths.isEmpty {
                try? FileManager.default.removeItem(at: root)
                staging = nil
            }
        } catch {
            if state != .cancelled { state = .failed }
            if let staging { try? FileManager.default.removeItem(at: staging) }
            staging = nil
            throw error
        }
    }
}
