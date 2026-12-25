import ArchiveKit
import Foundation

struct OperationUpdate: Sendable {
    let operationID: UUID
    let currentEntry: String?
    let completedItems: Int
    let totalItems: Int
    let completedBytes: UInt64
    let totalBytes: UInt64
    let bytesPerSecond: Double?
    let remainingSeconds: Double?
    let cancellable: Bool
    let isEstimated: Bool
}

struct TransferMetrics {
    private var last: ContinuousClock.Instant?
    private var bytes: UInt64 = 0
    private var rate: Double?

    mutating func update(_ progress: ArchiveKit.Progress, operationID: UUID, isEstimated: Bool = false, now: ContinuousClock.Instant = .now) -> OperationUpdate {
        var speed: Double?
        if let last {
            let duration = last.duration(to: now).components
            let seconds = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
            if seconds >= 0.5 {
                if progress.completedBytes > bytes {
                    let instant = Double(progress.completedBytes - bytes) / seconds
                    let alpha = 1 - exp(-seconds / 0.5)
                    rate = rate.map { $0 + alpha * (instant - $0) } ?? instant
                } else { rate = nil }
                self.last = now
                bytes = progress.completedBytes
            }
            speed = rate
        } else { last = now; bytes = progress.completedBytes }
        if progress.totalBytes == 0 { speed = nil }
        let remaining = progress.totalBytes > progress.completedBytes && progress.totalBytes > 0
            ? speed.map { Double(progress.totalBytes - progress.completedBytes) / $0 } : nil
        return OperationUpdate(operationID: operationID, currentEntry: progress.currentEntryPath,
            completedItems: progress.completedItems, totalItems: progress.totalItems,
            completedBytes: progress.completedBytes, totalBytes: progress.totalBytes,
            bytesPerSecond: speed, remainingSeconds: remaining, cancellable: true, isEstimated: isEstimated)
    }
}
