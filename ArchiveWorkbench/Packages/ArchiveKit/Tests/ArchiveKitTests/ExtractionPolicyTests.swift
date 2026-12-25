import XCTest
@testable import ArchiveKit

final class ExtractionPolicyTests: XCTestCase {
    func testConflictPolicies() async throws {
        for action in [ConflictDecision.Action.keepBoth, .overwrite, .skip, .cancel] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let source = root.appendingPathComponent("source")
            let target = root.appendingPathComponent("target")
            try Data("new".utf8).write(to: source)
            try Data("old".utf8).write(to: target)
            var resolver = ConflictResolver(policy: .ask { item in
                XCTAssertEqual(item.sourceName, "target")
                return ConflictDecision(action, applyToRemaining: true)
            })
            do {
                try await resolver.place(source, at: target)
                XCTAssertNotEqual(action, .cancel)
            } catch { XCTAssertEqual(action, .cancel) }
            XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), action == .overwrite ? "new" : "old")
            XCTAssertEqual(resolver.remaining, action)
            if action == .keepBoth { XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("target 2"), encoding: .utf8), "new") }
        }
    }

    func testApplyToRemainingCallsHandlerOnlyOnce() async throws {
        actor Counter {
            var count = 0
            func decide() -> ConflictDecision { count += 1; return ConflictDecision(.skip, applyToRemaining: true) }
        }
        let count = Counter()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var resolver = ConflictResolver(policy: .ask { _ in await count.decide() })
        for i in 0..<2 {
            let source = root.appendingPathComponent("source\(i)")
            let target = root.appendingPathComponent("target\(i)")
            try Data("new".utf8).write(to: source)
            try Data("old".utf8).write(to: target)
            try await resolver.place(source, at: target)
            XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "old")
        }
        let calls = await count.count
        XCTAssertEqual(calls, 1)
    }

    func testExplicitOverwriteReplacesSymlinkWithoutFollowingIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let external = root.appendingPathComponent("protected")
        let source = root.appendingPathComponent("new")
        let target = root.appendingPathComponent("link")
        try Data("protected".utf8).write(to: external)
        try Data("new".utf8).write(to: source)
        try FileManager.default.createSymbolicLink(at: target, withDestinationURL: external)
        var resolver = ConflictResolver(policy: .overwrite)
        try await resolver.place(source, at: target)
        XCTAssertEqual(try String(contentsOf: external, encoding: .utf8), "protected")
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "new")
    }

    func testFolderPolicies() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let zip = root.appendingPathComponent("sample.zip")
        try Fixture.zip([.text("a.txt", "a"), .text("b.txt", "b")]).write(to: zip)
        let archive = try await ArchiveEngine(configuration: .ephemeral).open(zip)
        var options = ExtractOptions()
        options.folderPolicy = .alwaysCreate(named: "chosen")
        let result = try await archive.extract(to: .into(root), options: options)
        XCTAssertEqual(result.destination.lastPathComponent, "chosen")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("chosen/a.txt").path))
        options.folderPolicy = .extractLoose
        _ = try await archive.extract(to: .into(root), options: options)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("a.txt").path))
    }
}
