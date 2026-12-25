import ArchiveKit
import AppKit
import Foundation
import Observation

/// Several archives extracted one after another, each next to where it is.
@MainActor
@Observable
final class ExtractionQueue: Identifiable {
    enum State: Equatable {
        case waiting
        case running(Double)
        case done(URL)
        case skipped, manuallySkipped, partial(URL), cancelled
        /// The archive wants a password; wrong ones are counted.
        case locked(attempts: Int)
        case failed(String)
    }

    struct Job: Identifiable, Redacted {
        var autoUnlockedLabel: String?
        let id = UUID()
        let url: URL
        var state = State.waiting
        var password: SecurePassword?
        /// What the extraction had to leave out, for the record.
        var report: ExtractionReport?
        var attempts = 0

        @MainActor mutating func finish(_ outcome: ExtractionOutcome) {
            report = outcome.report
            if !AppModel.extractionToast(for: outcome).showsReveal {
                state = .skipped
            } else if !outcome.report.isComplete || outcome.report.skippedUnsafe + outcome.report.skippedLinks > 0 {
                state = .partial(outcome.destination)
            } else if outcome.report.skippedConflicts > 0 {
                state = outcome.report.publishedFiles == 0 ? .skipped : .partial(outcome.destination)
            } else {
                state = .done(outcome.destination)
            }
        }
    }

    let id = UUID()
    private(set) var jobs: [Job]
    private(set) var isRunning = false
    private(set) var isStarted = false
    private(set) var isCancelled = false
    private(set) var destination: ExtractionDestination
    private let fromFinder: Bool
    private unowned let app: AppModel
    @ObservationIgnored private var batchOptions: ExtractOptions?
    @ObservationIgnored private var worker: Task<Void, Never>?

    init(urls: [URL], in app: AppModel, destination: ExtractionDestination = .besideArchive, fromFinder: Bool = false) {
        self.fromFinder = fromFinder
        self.destination = destination
        jobs = urls.map { Job(url: $0) }
        self.app = app
    }

    func setDestination(_ next: ExtractionDestination) {
        guard !isStarted, !isCancelled else { return }
        destination = next
    }

    var doneCount: Int {
        jobs.filter {
            if case .done = $0.state { return true }
            return false
        }.count
    }

    var partialCount: Int {
        jobs.filter {
            if case .partial = $0.state { return true }
            return false
        }.count
    }

    var skippedCount: Int {
        jobs.filter {
            switch $0.state {
            case .skipped, .manuallySkipped: return true
            default: return false
            }
        }.count
    }

    var failedCount: Int {
        jobs.filter {
            if case .failed = $0.state { return true }
            return false
        }.count
    }

    var cancelledCount: Int {
        jobs.filter { $0.state == .cancelled }.count
    }

    var hasExceptions: Bool {
        partialCount > 0 || failedCount > 0 || skippedCount > 0 || cancelledCount > 0
    }

    var lockedCount: Int { needsAttention.count }
    var hasLockedItems: Bool { !needsAttention.isEmpty && !isCancelled }

    /// Nil until everything that will finish has finished.
    var fraction: Double? {
        guard isRunning else { return nil }
        var total = 0.0
        for job in jobs {
            switch job.state {
            case .done, .partial, .skipped, .manuallySkipped, .failed: total += 1
            case let .running(progress): total += progress
            default: break
            }
        }
        return jobs.isEmpty ? 1 : total / Double(jobs.count)
    }

    var needsAttention: [Int] {
        jobs.indices.filter {
            if case .locked = jobs[$0].state { return true }
            return false
        }
    }

    var canClose: Bool { !isRunning }

    func retry(at index: Int) {
        guard jobs.indices.contains(index), !isCancelled || worker == nil else { return }
        switch jobs[index].state {
        case .failed, .manuallySkipped, .cancelled:
            jobs[index].state = .waiting
            jobs[index].attempts = 0
            jobs[index].report = nil
            jobs[index].autoUnlockedLabel = nil
            isCancelled = false
            start()
        default: break
        }
    }

    func remove(at index: Int) {
        guard !isStarted, jobs.indices.contains(index), jobs[index].state == .waiting else { return }
        jobs.remove(at: index)
    }

    /// One worker at a time, whatever is unlocked while it runs.
    func start() {
        guard !isCancelled, worker == nil, jobs.contains(where: { $0.state == .waiting }) else { return }
        if !isStarted {
            batchOptions = AppPreferences.extractionOptions
            if fromFinder { batchOptions?.conflictPolicy = AppPreferences.finderConflictPolicy }
        }
        isStarted = true
        isRunning = true
        worker = Task { [self] in
            // Asked for again after each job: one unlocked meanwhile counts.
            while !Task.isCancelled, let index = jobs.firstIndex(where: { $0.state == .waiting }) {
                await run(index)
            }
            worker = nil
            isRunning = false
            if !isCancelled, doneCount == jobs.count {
                let skippedJunk = jobs.reduce(0) { $0 + ($1.report?.skippedSystemJunkCount ?? 0) }
                let base = L("已解压 %lld 个压缩包", jobs.count)
                let message = skippedJunk > 0 ? base + " · " + L("已跳过 %lld 个系统文件", skippedJunk) : base
                app.notify("checkmark.circle.fill", message)
            }
        }
    }

    private func run(_ index: Int) async {
        guard let batchOptions else { return }
        let url = jobs[index].url
        jobs[index].state = .running(0)
        let state = updateState(index)
        defer { jobs[index].password = nil }
        do {
            let (opened, label) = try await app.passwordBook.open(url, engine: app.engine, password: jobs[index].password)
            try Task.checkCancellation()
            jobs[index].autoUnlockedLabel = label
            let outcome = try await opened.extract(to: destination, options: batchOptions) { progress in
                state(progress.fraction)
            }
            jobs[index].finish(outcome)
        } catch {
            if isCancelled { jobs[index].state = .cancelled; return }
            jobs[index].autoUnlockedLabel = nil
            switch error as? ArchiveError {
            case .passwordRequired:
                jobs[index].state = .locked(attempts: 0)
            case .wrongPassword:
                jobs[index].attempts += 1
                jobs[index].state = .locked(attempts: jobs[index].attempts)
            case .cancelled:
                jobs[index].state = .cancelled
                cancel()
            default:
                jobs[index].state = .failed(Failure.from(error)?.title ?? L("失败"))
            }
        }
    }

    /// Progress arrives on the engine's threads.
    private func updateState(_ index: Int) -> @Sendable (Double) -> Void {
        { [weak self] progress in
            Task { @MainActor in
                guard let self, case .running = self.jobs[index].state else { return }
                self.jobs[index].state = .running(progress)
            }
        }
    }

    func unlock(_ index: Int, with password: String) {
        guard !password.isEmpty, !isCancelled, jobs.indices.contains(index), case .locked = jobs[index].state else { return }
        jobs[index].password = SecurePassword(password)
        jobs[index].state = .waiting
        start()
    }

    func skip(_ index: Int) {
        guard !isCancelled, jobs.indices.contains(index), case .locked = jobs[index].state else { return }
        jobs[index].state = .manuallySkipped
    }

    func cancel() {
        isCancelled = true
        for index in jobs.indices {
            jobs[index].password = nil
            switch jobs[index].state {
            case .waiting, .locked: jobs[index].state = .cancelled
            default: break
            }
        }
        worker?.cancel()
    }
}
