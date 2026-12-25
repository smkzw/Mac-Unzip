import AppKit
import ArchiveKit
import XCTest
@testable import MacUnzip

@MainActor
final class CoreV3Tests: XCTestCase {
    func testDropPlansPreserveMixedFilesAndDeduplicateAcceptedBatch() throws {
        let router = DropRouter()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let zip = root.appendingPathComponent("test.zip")
        let text = root.appendingPathComponent("test.txt")
        try Data().write(to: zip)
        try Data().write(to: text)
        let session = UUID()
        let cases: [([URL], DropInput.Target, Bool, DropPlan.Action)] = [
            ([zip], .welcome, false, .openTabs),
            ([zip, zip], .tabBar, false, .openTabs),
            ([text], .archiveDirectory(sessionID: session, nodeID: 42), true, .append),
            ([text], .archiveDirectory(sessionID: session, nodeID: nil), false, .create),
            ([zip, text], .globalBlank, false, .mixed),
        ]
        let stale = DropInput(batchID: "stale", urls: [text], target: .archiveDirectory(sessionID: session, nodeID: nil), archiveVersion: 2)
        XCTAssertEqual(router.plan(stale, editable: true, archiveVersion: 3).action, .reject)
        XCTAssertEqual(router.plan(stale, editable: true, archiveVersion: 2).action, .append)
        XCTAssertEqual(router.plan(stale, editable: true, archiveVersion: 2).action, .append)
        for (urls, target, editable, action) in cases {
            let input = DropInput(batchID: UUID().uuidString, urls: urls, target: target, modifiers: .option)
            let plan = router.plan(input, editable: editable, archiveVersion: 7)
            XCTAssertEqual(plan.action, action)
            XCTAssertEqual(plan.affectedURLs, urls)
            XCTAssertTrue(plan.extractArchives)
            XCTAssertEqual(plan.archiveVersion, 7)
            if action == .append { XCTAssertEqual(plan.targetDirectory, 42) }
            XCTAssertEqual(router.accept(input, editable: editable).action, action)
            XCTAssertEqual(router.accept(input, editable: editable).action, .reject)
        }
    }

    func testTableRegistersNativeDragProtocol() {
        let table = EntryTableRepresentable.EntryTable()
        EntryTableRepresentable.configure(table)
        XCTAssertTrue(table.registeredDraggedTypes.contains(.fileURL))
        let selector = NSSelectorFromString("draggingSourceOperationMaskForLocal:")
        typealias Getter = @convention(c) (AnyObject, Selector, Bool) -> UInt
        let getter = unsafeBitCast(table.method(for: selector), to: Getter.self)
        XCTAssertNotEqual(getter(table, selector, false) & NSDragOperation.copy.rawValue, 0)
    }

    func testThumbnailErrorsDoNotMasqueradeAsPasswordRequests() {
        XCTAssertEqual(ThumbnailFailure.classify(CancellationError()), .cancelled)
        XCTAssertEqual(ThumbnailFailure.classify(ArchiveError.passwordRequired), .locked)
        XCTAssertEqual(ThumbnailFailure.classify(ArchiveError.corrupted("image")), .failed)
    }

    func testFormattingCacheIsStableUnderConcurrentScrolling() async {
        let expected = Format.size(123456789) + Format.date(1720000000)
        let values = await withTaskGroup(of: String.self, returning: [String].self) { group in
            for _ in 0..<32 {
                group.addTask {
                    var value = ""
                    for index in 0..<256 {
                        _ = Format.size(UInt64(index))
                        value = Format.size(123456789) + Format.date(1720000000)
                    }
                    return value
                }
            }
            var values: [String] = []
            for await value in group { values.append(value) }
            return values
        }
        XCTAssertEqual(values.count, 32)
        XCTAssertTrue(values.allSatisfy { $0 == expected })
    }

    func testMetricsUnknownStalledAndSmoothed() {
        var metrics = TransferMetrics()
        let start = ContinuousClock.now
        let id = UUID()
        XCTAssertNil(metrics.update(ArchiveKit.Progress(), operationID: id, now: start).bytesPerSecond)
        let running = metrics.update(ArchiveKit.Progress(completedBytes: 100, totalBytes: 1000), operationID: id, now: start.advanced(by: .seconds(1)))
        XCTAssertEqual(running.bytesPerSecond, 100)
        XCTAssertEqual(running.remainingSeconds, 9)
        XCTAssertNil(metrics.update(ArchiveKit.Progress(completedBytes: 100, totalBytes: 1000), operationID: id, now: start.advanced(by: .seconds(2))).bytesPerSecond)
    }

    func testReceiverRejectsCallsOutsideDraggingCallbacks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appendingPathComponent("hello.txt")
        try Data("hello".utf8).write(to: input)
        let engine = ArchiveEngine(configuration: .ephemeral)
        let created = try await engine.create(CreationRequest(folder: root, name: "fixture", format: .zip, inputs: [input]))
        let archive = try await engine.open(created.archives[0])
        let entry = try XCTUnwrap(archive.info.entries.first { !$0.isDirectory })
        let promise = EntryPromise(archive: archive, ids: [entry.id], name: entry.name, folder: false, path: entry.path)
        let provider = NSFilePromiseProvider(fileType: "public.plain-text", delegate: promise)
        provider.userInfo = promise
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.writeObjects([provider]))
        let receivers = try XCTUnwrap(board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver])
        XCTAssertEqual(receivers.count, 1)
        let destination = root.appendingPathComponent("received", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let reason = MUReceiverContextFailure(receivers[0], destination)
        XCTAssertEqual(reason, "NSInternalInconsistencyException: receivePromisedFilesAtDestination:options:operationQueue:reader: can only be called during -prepareForDragOperation:, -performDragOperation:, and -concludeDragOperation:.")
        // This is a negative AppKit lifecycle contract test, not a successful drag test.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), [])
    }
}
