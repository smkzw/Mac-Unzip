import AppKit
import ArchiveKit
import XCTest
@testable import MacUnzip

@MainActor
final class CoreV3Tests: XCTestCase {
    func testDropPlansPreserveMixedFilesAndDeduplicateAcceptedBatch() {
        let router = DropRouter()
        let zip = URL(fileURLWithPath: "/tmp/test.zip")
        let text = URL(fileURLWithPath: "/tmp/test.txt")
        let session = UUID()
        let cases: [([URL], DropInput.Target, Bool, DropPlan.Action)] = [
            ([zip], .welcome, false, .openTabs),
            ([zip, zip], .tabBar, false, .openTabs),
            ([text], .archiveDirectory(sessionID: session, nodeID: 42), true, .append),
            ([text], .archiveDirectory(sessionID: session, nodeID: nil), false, .create),
            ([zip, text], .globalBlank, false, .mixed),
        ]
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

    func testPromisePasteboardReceiverProtocol() async throws {
        guard ProcessInfo.processInfo.environment["MACUNZIP_RUN_RECEIVER_PROBE"] == "1" else {
            throw XCTSkip("AppKit receiver asserts without a live dragging session on this OS; opt-in probe retained, live drag integration remains required")
        }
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
        let done = expectation(description: "promise received")
        let queue = OperationQueue()
        receivers[0].receivePromisedFiles(atDestination: destination, options: [:], operationQueue: queue) { url, error in
            XCTAssertNil(error)
            XCTAssertEqual(try? Data(contentsOf: url), Data("hello".utf8))
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 10)
    }
}
