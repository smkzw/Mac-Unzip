import XCTest
@testable import ArchiveKit

final class TarTests: EngineTestCase {
    func testPlainTarKeepsModesLinksAndTimes() async throws {
        let opened = try await open(Fixture.tar([
            Fixture.TarMember(name: "run.sh", data: Data("#!/bin/sh\n".utf8), mode: 0o755),
            .text("docs/readme.txt", "hello\n"), .folder("docs"),
            .link("latest", to: "docs"), .link("deep/link-up", to: "../target.txt"),
            .link("outside", to: "../../elsewhere"), .link("up", to: "/etc/hosts"),
            .text("target.txt", "here"),
        ]), "plain.tar")
        XCTAssertEqual(opened.info.format, .tar)
        XCTAssertEqual(opened.info.formatName, "TAR")
        XCTAssertEqual(opened.info.unsafeCount, 0)
        XCTAssertEqual(opened.info.symlinkCount, 4)

        let outcome = try await extract(opened)
        XCTAssertEqual(Fixture.files(outcome.destination), ["deep/link-up", "docs/readme.txt", "latest", "run.sh", "target.txt"])
        XCTAssertEqual(outcome.report.files, 3)
        XCTAssertEqual(outcome.report.skippedLinks, 2)
        XCTAssertEqual(outcome.report.problems, [])
        XCTAssertEqual(Fixture.mode(of: outcome.destination.appendingPathComponent("run.sh")), 0o755)
        XCTAssertEqual(Fixture.modified(of: outcome.destination.appendingPathComponent("run.sh")), 1_720_000_000)
        XCTAssertEqual(Fixture.linkTarget(of: outcome.destination.appendingPathComponent("latest")), "docs")
        XCTAssertEqual(Fixture.linkTarget(of: outcome.destination.appendingPathComponent("deep/link-up")), "../target.txt")
        XCTAssertEqual(try Fixture.text(at: outcome.destination.appendingPathComponent("latest/readme.txt")), "hello\n")
        let readme = try await opened.read(opened.info.entries[1])
        XCTAssertEqual(readme, Data("hello\n".utf8))
    }

    func testParentTraversalIsSkipped() async throws {
        let opened = try await open(Fixture.tar([
            .text("../escape.txt", "no"), .text("/absolute.txt", "relative"), .text("ok.txt", "yes"),
        ]), "traversal.tar")
        XCTAssertEqual(opened.info.unsafeCount, 1)
        let outcome = try await extract(opened)
        XCTAssertEqual(Fixture.files(outcome.destination), ["absolute.txt", "ok.txt"])
        XCTAssertEqual(outcome.report.skippedUnsafe, 1)
        XCTAssertFalse(Fixture.exists(file("escape.txt")))
    }

    func testHardlinksShareTheirFileAndAnEscapingTargetCostsOneEntry() async throws {
        let payload = Data((0..<4_096).map { UInt8($0 % 251) })
        let opened = try await open(Fixture.tar([
            Fixture.TarMember(name: "data.bin", data: payload), Fixture.TarMember(name: "alias.bin", type: "1", link: "data.bin"),
            .folder("docs"), Fixture.TarMember(name: "docs/alias.bin", type: "1", link: "data.bin"),
            Fixture.TarMember(name: "escape.bin", type: "1", link: "../../elsewhere"),
        ]), "hard.tar")

        let outcome = try await extract(opened)
        XCTAssertEqual(outcome.report.files, 3)
        XCTAssertEqual(outcome.report.problems.map(\.path), ["escape.bin"])
        XCTAssertFalse(Fixture.exists(outcome.destination.appendingPathComponent("escape.bin")))
        // One file with three names: the same inode, the same bytes.
        let names = ["data.bin", "alias.bin", "docs/alias.bin"].map { outcome.destination.appendingPathComponent($0) }
        for name in names {
            XCTAssertEqual(try Data(contentsOf: name), payload)
            XCTAssertEqual(Fixture.inode(of: name), Fixture.inode(of: names[0]))
        }
    }

    func testALoneGzipStreamComesOutAsTheFile() async throws {
        let compressed = try Fixture.write(Fixture.gzip(Data("hello\n".utf8)), named: "notes.txt.gz", in: root)
        let opened = try await engine.open(compressed)
        XCTAssertEqual(opened.info.format, .gzip)
        XCTAssertEqual(opened.info.formatName, "GZIP")
        XCTAssertEqual(opened.info.entries.map(\.path), ["notes.txt"])
        let notes = try await opened.read(opened.info.entries[0])
        XCTAssertEqual(notes, Data("hello\n".utf8))

        let outcome = try await opened.extract(to: .besideArchive)
        XCTAssertEqual(outcome.destination.standardizedFileURL.path, file("notes.txt").standardizedFileURL.path)
        XCTAssertEqual(try Fixture.text(at: outcome.destination), "hello\n")
    }

    // MARK: zstandard, decoded by 7-Zip because Apple's libarchive cannot

    private func zstandard(_ name: String, _ ext: String) throws -> URL {
        try Fixture.requireSevenZip()
        guard let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Compressed") else {
            throw ArchiveError.io("fixture \(name) is missing")
        }
        return try Fixture.write(try Data(contentsOf: url), named: "\(name).\(ext)", in: root)
    }

    func testAZstandardTarIsListedAndExtractedLikeAnyTar() async throws {
        let opened = try await engine.open(try zstandard("fixture", "tar.zst"))
        XCTAssertEqual(opened.info.formatName, "TAR.ZST")
        XCTAssertEqual(opened.info.entries.map(\.path), ["inner.txt", "docs", "docs/readme.md"])
        let bytes = try await opened.read(opened.info.entries[2])
        XCTAssertEqual(bytes, Data("second file\n".utf8))

        let outcome = try await extract(opened)
        XCTAssertEqual(Fixture.files(outcome.destination), ["docs/readme.md", "inner.txt"])
        XCTAssertEqual(try Fixture.text(at: outcome.destination.appendingPathComponent("inner.txt")), "zstd inside\n")
        XCTAssertEqual(outcome.report.problems, [])
        let verified = try await opened.verify()
        XCTAssertEqual(verified, [])
        // Testing wrote nothing next to the archive.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(), ["fixture.tar.zst", "out"])
    }

    func testAZstandardStreamIsListedAsItsFile() async throws {
        let opened = try await engine.open(try zstandard("notes", "txt.zst"))
        XCTAssertEqual(opened.info.entries.map(\.path), ["notes.txt"])
        let bytes = try await opened.read(opened.info.entries[0])
        XCTAssertEqual(bytes, Data("hello zstd\n".utf8))
        let outcome = try await opened.extract(to: .besideArchive)
        XCTAssertEqual(try Fixture.text(at: outcome.destination), "hello zstd\n")
        let verified = try await opened.verify()
        XCTAssertEqual(verified, [])
    }
}
