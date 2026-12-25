import XCTest
@testable import ArchiveKit

final class CleanExtractionTests: EngineTestCase {
    private var clean: ExtractOptions {
        var options = ExtractOptions()
        options.skipSystemJunk = true
        return options
    }

    func testSafetySummaryCountsOnlyStoredFilesAndExactJunkNames() async throws {
        let extensions = "ZIP 7z rar tar tgz tbz2 txz tzst gz bz2 xz zst cab iso dmg".split(separator: " ")
        var members = extensions.map { Fixture.ZipMember.text("a.\($0)", "") }
        members += [.link("link.zip", to: "a.rar"), .folder("folder.zip"), .text("../unsafe", ""),
                    .text("._", ""), .text("Thumbs.db.txt", ""), .text("desktop.ini.bak", ""),
                    .text("other__MACOSX/file", ""), .text(".DS_StoreX", ""),
                    .folder("__MACOSX"), .text("x/__MACOSX/y", ""), .text("._x", ""),
                    .text(".DS_Store", ""), .text("THUMBS.DB", ""), .text("Desktop.INI", "")]
        let info = try await open(Fixture.zip(members), "check.zip").info
        let summary = ArchiveSafetySummary(entries: info.entries)
        XCTAssertEqual(summary.totalEntries, members.count)
        XCTAssertEqual(summary.nestedArchiveCount, 15)
        XCTAssertEqual(summary.folderCount, 2)
        XCTAssertEqual(summary.fileCount, members.count - 3)
        XCTAssertEqual(summary.systemJunkCount, 6)
        XCTAssertEqual(summary.unsafePathCount, 1)
        XCTAssertEqual(summary.symlinkCount, 1)
    }

    func testOnlyUnsafeAndJunkReportsPolicySkipsWithoutOutput() async throws {
        let archive = try await open(Fixture.zip([.text("../bad", "unsafe"), .text(".DS_Store", "junk")]), "mix.zip")
        for selection: Set<Int>? in [nil, [0]] {
            let outcome = try await archive.extract(to: .folder(file("out")), selection: selection, options: clean)
            XCTAssertTrue(outcome.report.isComplete)
            XCTAssertEqual(outcome.report.skippedUnsafe, 1)
            XCTAssertEqual(outcome.report.skippedSystemJunkCount, selection == nil ? 1 : 0)
            XCTAssertEqual(outcome.report.publishedFiles, 0)
            XCTAssertFalse(Fixture.exists(file("out")))
            XCTAssertFalse(Fixture.exists(file("bad")))
            XCTAssertEqual(leftovers(), [])
        }
    }

    func testDamagedContentAlongsidePolicySkipsStillFails() async throws {
        var zip = Fixture.zip([.text("a.txt", "bad"), .text("../bad", "unsafe"), .text(".DS_Store", "junk")])
        zip[35] ^= 0xff // damage the first payload, leaving the directory intact
        let archive = try await open(zip, "broken.zip")
        do {
            _ = try await archive.extract(to: .folder(file("out")), options: clean)
            XCTFail("Policy skips cannot explain a failed member")
        } catch ArchiveError.corrupted {}
        XCTAssertFalse(Fixture.exists(file("out")))
        XCTAssertEqual(leftovers(), [])
    }

    func testJunkOnlyAndSelectedJunkNeverPromptOrPublish() async throws {
        let archive = try await open(Fixture.zip([.text(".DS_Store", ""), .text("Thumbs.db", "")]), "all.zip")
        var options = clean
        options.conflictPolicy = .ask { _ in XCTFail("unexpected conflict"); return .cancel }
        try Data("old".utf8).write(to: file(".DS_Store"))
        for selection: Set<Int>? in [nil, [0]] {
            let outcome = try await archive.extract(to: .into(root), selection: selection, options: options)
            XCTAssertEqual(outcome.report.skippedSystemJunkCount, selection?.count ?? 2)
            XCTAssertEqual(outcome.report.publishedFiles, 0)
            XCTAssertEqual(try Fixture.text(at: file(".DS_Store")), "old")
        }
        XCTAssertFalse(Fixture.exists(file("Thumbs.db")))
        XCTAssertEqual(leftovers(), [])
    }

    func testSmartFolderAndDefaultRetentionAcrossReaders() async throws {
        for format: CreationRequest.Format in [.zip, .sevenZip, .tar, .tarGzip] {
            let base = try Fixture.folder(format.rawValue, in: root)
            let input = try Fixture.folder("Report", in: base)
            _ = try Fixture.write(Data([1]), named: "a.txt", in: input)
            _ = try Fixture.write(Data([2]), named: "desktop.ini", in: input)
            let junk = try Fixture.write(Data([3]), named: "Thumbs.db", in: base)
            let request = CreationRequest(folder: base, name: "bundle", format: format, inputs: [input, junk])
            let url = try await engine.create(request).archives[0]
            let opened = try await engine.open(url)
            let out = try Fixture.folder("out", in: base)
            var options = clean
            options.originDirectoryURL = out
            let result = try await opened.extract(options: options)
            XCTAssertEqual(result.destination.lastPathComponent, "Report")
            XCTAssertEqual(result.report.skippedSystemJunkCount, 2)
            XCTAssertEqual(Fixture.files(out), ["Report/a.txt"])
            let raw = try await opened.extract(to: .folder(base.appendingPathComponent("raw")))
            XCTAssertEqual(raw.report.skippedSystemJunkCount, 0)
            XCTAssertEqual(raw.report.publishedFiles, 3)
        }
    }
}
