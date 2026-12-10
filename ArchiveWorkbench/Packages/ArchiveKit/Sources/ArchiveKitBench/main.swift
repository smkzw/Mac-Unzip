import ArchiveKit
import Foundation

// Benchmark harness for the v2 engine. Prints one JSON line per measurement, in
// the same shape as the v1.3.1 harness, so the two can be compared line by line.
// usage: archivekit-bench <op> <archive> [password]   op = list | read | extract | all | reopen
// env:   REPEAT=n (default 3), MACUNZIP_7ZZ=<path to the pinned binary>

func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

func emit(_ fields: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
}

func tempRoot() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("bench-extract-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return url
}

func dirSize(_ url: URL) -> UInt64 {
    guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
    var total: UInt64 = 0
    for case let file as URL in enumerator {
        let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        if values?.isRegularFile == true { total += UInt64(values?.fileSize ?? 0) }
    }
    return total
}

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    print("usage: archivekit-bench <list|read|extract|all|reopen> <archive> [password]")
    exit(2)
}
let op = arguments[1]
let url = URL(fileURLWithPath: arguments[2])
let password = arguments.count > 3 ? SecurePassword(arguments[3]) : nil
let repeats = Int(ProcessInfo.processInfo.environment["REPEAT"] ?? "3") ?? 3
let name = url.lastPathComponent
let configuration = op == "reopen"
    ? EngineConfiguration(
        cacheDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("bench-index-\(UUID().uuidString)"),
        journalDirectory: nil
    )
    : .ephemeral
let engine = ArchiveEngine(configuration: configuration)
let semaphore = DispatchSemaphore(value: 0)

Task.detached {
    // Seconds per operation over the runs; their medians are the last line.
    var times: [String: [Double]] = [:]
    do {
        for run in 0..<repeats {
            var start = now()
            var archive = try await engine.open(url, password: password)
            let listed = now() - start
            emit([
                "op": "list", "archive": name, "run": run, "entries": archive.info.entries.count,
                "seconds": listed, "cached": archive.info.fromCache,
            ])
            times[archive.info.fromCache ? "reopen" : "list", default: []].append(listed)

            if op == "read" || op == "all" {
                start = now()
                archive = try await engine.open(url, password: password)
                let files = archive.info.entries.filter { !$0.isDirectory }
                guard !files.isEmpty else { continue }
                let middle = files[files.count / 2]
                // `read` is the preview path and refuses entries past its size limit.
                let bytes = (try? await archive.read(middle))?.count ?? -1
                let read = now() - start
                emit([
                    "op": "read", "archive": name, "run": run, "entry": files.count / 2,
                    "bytes": bytes, "seconds_incl_list": read,
                ])
                times["read", default: []].append(read)
            }

            if op == "extract" || op == "all" {
                let root = tempRoot()
                let extractionStart = now()
                let outcome = try await archive.extract(to: .folder(root.appendingPathComponent("out")))
                let seconds = now() - extractionStart
                let bytes = dirSize(outcome.destination)
                emit([
                    "op": "extract", "archive": name, "run": run, "bytes": bytes, "seconds": seconds,
                    "MBps": Double(bytes) / 1e6 / seconds, "files": outcome.report.files, "links": outcome.report.skippedLinks, "unsafe": outcome.report.skippedUnsafe,
                    "problems": outcome.report.problems.count,
                    "first_problem": outcome.report.problems.first.map { "\($0.path): \($0.reason)" } ?? "",
                    "destination": outcome.destination.path,
                ])
                if ProcessInfo.processInfo.environment["KEEP"] == nil { try? FileManager.default.removeItem(at: root) }
                times["extract", default: []].append(seconds)
            }
        }
        var medians: [String: Any] = ["op": "median", "archive": name, "runs": repeats]
        for (operation, values) in times {
            let ordered = values.sorted()
            let middle = ordered.count / 2
            medians[operation] = ordered.count % 2 == 1 ? ordered[middle] : (ordered[middle - 1] + ordered[middle]) / 2
        }
        emit(medians)
        var line: [String] = []
        for operation in ["list", "reopen", "read", "extract"] {
            if let median = medians[operation] { line.append("\(operation) \(Int((median as? Double ?? 0) * 1000)) ms") }
        }
        print("median \(name): " + line.joined(separator: ", "))
    } catch {
        emit(["op": "error", "archive": name, "error": "\(error)"])
    }
    semaphore.signal()
}
semaphore.wait()
