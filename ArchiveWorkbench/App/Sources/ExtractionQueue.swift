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
        /// The archive wants a password; wrong ones are counted.
        case locked(attempts: Int)
        case failed(String)
    }

    struct Job: Identifiable {
        let id = UUID()
        let url: URL
        var state = State.waiting
        var password: SecurePassword?
        /// What the extraction had to leave out, for the record.
        var problems = 0
    }

    let id = UUID()
    private(set) var jobs: [Job]
    private(set) var isRunning = false
    private(set) var destination: ExtractionDestination
    private unowned let app: AppModel
    @ObservationIgnored private var worker: Task<Void, Never>?

    init(urls: [URL], in app: AppModel, destination: ExtractionDestination = .besideArchive) {
        self.destination = destination
        jobs = urls.map { Job(url: $0) }
        self.app = app
        start()
    }

    func setDestination(_ next: ExtractionDestination) {
        destination = next
    }

    var doneCount: Int {
        jobs.filter {
            if case .done = $0.state { return true }
            return false
        }.count
    }

    /// Nil until everything that will finish has finished.
    var fraction: Double? {
        guard isRunning else { return nil }
        var total = 0.0
        for job in jobs {
            switch job.state {
            case .done: total += 1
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

    /// One worker at a time, whatever is unlocked while it runs.
    private func start() {
        guard worker == nil else { return }
        isRunning = true
        worker = Task { [self] in
            // Asked for again after each job: one unlocked meanwhile counts.
            while !Task.isCancelled, let index = jobs.firstIndex(where: { $0.state == .waiting }) {
                await run(index)
            }
            worker = nil
            isRunning = false
            if doneCount == jobs.count, jobs.allSatisfy({ $0.problems == 0 }) {
                app.notify("checkmark.circle.fill", L("已解压 %lld 个压缩包", jobs.count))
            }
        }
    }

    private func run(_ index: Int) async {
        let url = jobs[index].url
        jobs[index].state = .running(0)
        let state = updateState(index)
        do {
            let opened = try await app.engine.open(url, password: jobs[index].password)
            let outcome = try await opened.extract(to: destination, options: AppPreferences.extractionOptions) { progress in
                state(progress.fraction)
            }
            jobs[index].state = .done(outcome.destination)
            jobs[index].problems = outcome.report.problems.count
        } catch {
            switch error as? ArchiveError {
            case .passwordRequired:
                jobs[index].state = .locked(attempts: 0)
            case .wrongPassword:
                if case let .locked(attempts) = jobs[index].state {
                    jobs[index].state = .locked(attempts: attempts + 1)
                } else {
                    jobs[index].state = .locked(attempts: 1)
                }
            case .cancelled:
                jobs[index].state = .failed(L("已取消"))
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
        jobs[index].password = SecurePassword(password)
        jobs[index].state = .waiting
        start()
    }

    func skip(_ index: Int) {
        jobs[index].state = .failed(L("已跳过"))
        if needsAttention.isEmpty { start() }
    }

    func cancel() {
        worker?.cancel()
    }
}
