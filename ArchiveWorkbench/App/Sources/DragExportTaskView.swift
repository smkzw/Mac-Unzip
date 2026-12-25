import ArchiveKit
import Foundation
import Observation

/// A small observable projection; the export actor and its providers own the actual work.
@MainActor
@Observable
final class DragExportTaskView: Identifiable {
    nonisolated let batchID: UUID
    nonisolated var id: UUID { batchID }
    let title: String
    private(set) var completedBytes: UInt64 = 0
    private(set) var totalBytes: UInt64 = 0
    private(set) var fraction: Double = 0
    private(set) var bytesPerSecond: Double?
    private(set) var remainingSeconds: Double?
    private(set) var state = DragExportSession.State.waiting
    var isCancellable: Bool { state == .waiting || state == .extracting || state == .ready }
    let isEstimated: Bool
    @ObservationIgnored private let session: DragExportSession
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private var metrics = TransferMetrics()

    init(title: String, session: DragExportSession, isEstimated: Bool, finished: @escaping @MainActor (UUID) -> Void) {
        batchID = session.id
        self.title = title
        self.session = session
        self.isEstimated = isEstimated
        monitor = Task { [weak self, session] in
            while !Task.isCancelled {
                let snapshot = await session.snapshot()
                guard let self else { return }
                self.state = snapshot.state
                if let progress = snapshot.progress {
                    let update = self.metrics.update(progress, operationID: self.batchID, isEstimated: self.isEstimated)
                    self.completedBytes = progress.completedBytes
                    self.totalBytes = progress.totalBytes
                    self.fraction = snapshot.state == .completed ? 1 : min(0.99, progress.fraction)
                    self.bytesPerSecond = update.bytesPerSecond
                    self.remainingSeconds = update.remainingSeconds
                }
                if !self.isCancellable {
                    if self.state == .completed { self.fraction = 1 }
                    self.bytesPerSecond = nil
                    self.remainingSeconds = nil
                    finished(self.id)
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    deinit { monitor?.cancel() }

    func cancel() { Task { await session.cancel() } }
}
