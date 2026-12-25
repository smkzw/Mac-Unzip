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

    func testPublishedAndSkippedCountsAndCancellationCleanup() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let zip = root.appendingPathComponent("archive.zip")
        try Fixture.zip([.text("a.txt", "new"), .text("b.txt", "other")]).write(to: zip)
        let archive = try await ArchiveEngine(configuration: .ephemeral).open(zip)
        for (index, policy) in [ConflictPolicy.skip, .ask { _ in .skip }, .ask { _ in .cancel }].enumerated() {
            let destination = root.appendingPathComponent("out\(index)")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            try Data("old".utf8).write(to: destination.appendingPathComponent("a.txt"))
            var options = ExtractOptions()
            options.conflictPolicy = policy
            do {
                let result = try await archive.extract(to: .into(destination), options: options)
                XCTAssertNotEqual(index, 2)
                XCTAssertEqual(result.report.files, 2)
                XCTAssertEqual(result.report.publishedFiles, 1)
                XCTAssertEqual(result.report.skippedConflicts, 1)
            } catch { XCTAssertEqual(index, 2); XCTAssertEqual(error as? ArchiveError, .cancelled) }
            XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("a.txt"), encoding: .utf8), "old")
            XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: destination.path).contains { $0.contains("macunzip-partial") })
        }
    }

    func testPartialDamagePublishesOnlyHealthyMembersUnderAskAndOverwrite() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var data = Fixture.zip([.text("a.txt", "first"), .text("b.txt", "second")])
        let signature: [UInt8] = [0x50, 0x4b, 0x01, 0x02]
        let index = try XCTUnwrap((0..<(data.count - 4)).first { Array(data[$0..<$0+4]) == signature })
        data[index + 16] ^= 0xff
        let zip = root.appendingPathComponent("bad.zip")
        try data.write(to: zip)
        let archive = try await ArchiveEngine(configuration: .ephemeral).open(zip)
        for (i, policy) in [ConflictPolicy.overwrite, .ask { item in
            XCTAssertEqual(item.sourceName, "b.txt")
            return .overwrite
        }].enumerated() {
            let destination = try Fixture.folder("output\(i)", in: root)
            for name in ["a.txt", "b.txt"] { try Data("old".utf8).write(to: destination.appendingPathComponent(name)) }
            var options = ExtractOptions()
            options.conflictPolicy = policy
            let result = try await archive.extract(to: .folder(destination), options: options)
            XCTAssertEqual(result.report.problems.map(\.path), ["a.txt"])
            XCTAssertEqual(result.report.publishedFiles, 1)
            XCTAssertEqual(try Fixture.text(at: destination.appendingPathComponent("a.txt")), "old")
            XCTAssertEqual(try Fixture.text(at: destination.appendingPathComponent("b.txt")), "second")
        }
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.contains("macunzip-partial") })
    }

    func testSevenZipCRCFailureCannotReplaceAnExistingFile() async throws {
        try Fixture.requireSevenZip()
        let (root, engine) = try Fixture.workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data("corrupt-this-payload".utf8)
        let bad = try Fixture.write(payload, named: "bad", in: root)
        let good = try Fixture.write(Data("healthy".utf8), named: "good", in: root)
        var request = CreationRequest(folder: root, name: "damaged", format: .sevenZip, inputs: [bad, good])
        request.level = 0
        let archive = try await engine.create(request).archives[0]
        var bytes = try Data(contentsOf: archive)
        let offset = try XCTUnwrap(bytes.range(of: payload)).lowerBound
        bytes[offset] ^= 1 // Same length, wrong CRC. 7zz leaves these bytes on disk.
        try bytes.write(to: archive)
        try Data("private".utf8).write(to: bad)
        try Data("old".utf8).write(to: good)
        var options = ExtractOptions()
        options.folderPolicy = .extractLoose
        options.conflictPolicy = .ask {
            XCTAssertEqual($0.sourceName, "good")
            return .overwrite
        }
        let result = try await engine.open(archive).extract(options: options)
        XCTAssertEqual(result.report.problems.map(\.path), ["bad"])
        XCTAssertEqual(result.report.publishedFiles, 1)
        XCTAssertEqual(try Fixture.text(at: bad), "private")
        XCTAssertEqual(try Fixture.text(at: good), "healthy")
    }

    func testRecursiveOverwriteKeepsPrivateFilesAndPromptsOnlyForLeaves() async throws {
        let (root, engine) = try Fixture.workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let zip = try Fixture.write(Fixture.zip([.text("docs/sub/shared", "new"), .text("docs/fresh", "fresh")]), named: "docs.zip", in: root)
        let opened = try await engine.open(zip)
        for (i, policy) in [ConflictPolicy.overwrite, .ask { item in
            XCTAssertEqual(item.sourceName, "shared")
            XCTAssertFalse(item.sourceIsDirectory)
            XCTAssertFalse(item.isDirectory)
            return .overwrite
        }].enumerated() {
            let dest = try Fixture.folder("dest\(i)", in: root)
            let docs = try Fixture.folder("docs", in: dest)
            let sub = try Fixture.folder("sub", in: docs)
            for folder in [docs, sub] { try Data("private".utf8).write(to: folder.appendingPathComponent("private")) }
            try Data("old".utf8).write(to: sub.appendingPathComponent("shared"))
            let inode = Fixture.inode(of: docs)
            var options = ExtractOptions()
            options.conflictPolicy = policy
            options.folderPolicy = .extractLoose
            let result = try await opened.extract(to: .into(dest), options: options)
            XCTAssertEqual(result.report.publishedFiles, 2)
            XCTAssertEqual(Fixture.inode(of: docs), inode)
            XCTAssertEqual(try Fixture.text(at: sub.appendingPathComponent("shared")), "new")
            XCTAssertEqual(try Fixture.text(at: docs.appendingPathComponent("fresh")), "fresh")
            for folder in [docs, sub] { XCTAssertEqual(try Fixture.text(at: folder.appendingPathComponent("private")), "private") }
        }
    }

    func testFileConflictCannotErasePrivateDirectory() async throws {
        let (root, engine) = try Fixture.workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let zip = try Fixture.write(Fixture.zip([.text("docs", "data")]), named: "archive.zip", in: root)
        let docs = try Fixture.folder("docs", in: root)
        let personal = try Fixture.write(Data("mine".utf8), named: "private", in: docs)
        var options = ExtractOptions()
        options.conflictPolicy = .ask {
            XCTAssertFalse($0.sourceIsDirectory)
            XCTAssertNil($0.sourceItemCount)
            XCTAssertTrue($0.isDirectory)
            XCTAssertEqual($0.destinationItemCount, 1)
            return .overwrite
        }
        let result = try await engine.open(zip).extract(options: options)
        XCTAssertEqual(try Fixture.text(at: personal), "mine")
        XCTAssertEqual(try Fixture.text(at: result.destination), "data")
    }

    func testIncomingDirectoryDoesNotSwapOutAFile() async throws {
        let (root, engine) = try Fixture.workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let zip = try Fixture.write(Fixture.zip([.text("folder/item", "new")]), named: "folder.zip", in: root)
        let existing = try Fixture.write(Data("mine".utf8), named: "folder", in: root)
        var options = ExtractOptions()
        options.folderPolicy = .extractLoose
        options.conflictPolicy = .ask {
            XCTAssertTrue($0.sourceIsDirectory)
            XCTAssertEqual($0.sourceItemCount, 1)
            XCTAssertFalse($0.isDirectory)
            XCTAssertNil($0.destinationItemCount)
            return .overwrite
        }
        _ = try await engine.open(zip).extract(options: options)
        XCTAssertEqual(try Fixture.text(at: existing), "mine")
        XCTAssertEqual(try Fixture.text(at: root.appendingPathComponent("folder 2/item")), "new")
    }

    func testLibarchiveProgressIncludesCurrentEntry() async throws {
        final class Paths: @unchecked Sendable {
            private let lock = NSLock()
            private var storage: [String] = []
            func record(_ progress: ArchiveKit.Progress) { lock.lock(); defer { lock.unlock() }; if let path = progress.currentEntryPath { storage.append(path) } }
            var values: [String] { lock.lock(); defer { lock.unlock() }; return storage }
        }
        let (root, engine) = try Fixture.workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try Fixture.write(Fixture.gzip(Fixture.tar([.text("one.txt", "one"), .text("two.txt", "two")])), named: "test.tar.gz", in: root)
        let archive = try await engine.open(url)
        let paths = Paths()
        _ = try await archive.extract(to: .folder(root.appendingPathComponent("out")), progress: { paths.record($0) })
        XCTAssertEqual(paths.values.last, "two.txt")
        XCTAssertFalse(paths.values.isEmpty)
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
