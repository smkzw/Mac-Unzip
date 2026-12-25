import AppKit
import XCTest
@testable import MacUnzip

final class AppLaunchTests: XCTestCase {
    func testTheAppKeepsItsOwnArguments() {
        let registered = UserDefaults.standard.volatileDomain(forName: UserDefaults.registrationDomain)
        XCTAssertEqual((registered["NSTreatUnknownArgumentsAsOpen"] as? NSNumber)?.boolValue, false)
    }

    func testFinderPayloadRoundTripAndLimit() throws {
        for n in [1, 20, 50] {
            let paths = (0..<n).map { "/tmp/中文 # ? & % + () 🧳/\($0)\n合成e\u{301}.7z.001" }
            for action in FinderAction.allCases {
                let payload = FinderActionPayload(action: action, paths: paths)
                let url = try XCTUnwrap(payload.encodedURL())
                XCTAssertLessThanOrEqual(url.absoluteString.utf8.count, FinderActionPayload.byteLimit)
                let decoded = try XCTUnwrap(FinderActionPayload.decode(url))
                XCTAssertEqual(decoded, payload)
                XCTAssertEqual(decoded.paths.map { Data($0.utf8) }, paths.map { Data($0.utf8) })
            }
        }
        XCTAssertNil(FinderActionPayload(action: .compressZip, paths: Array(repeating: "/tmp/一二三", count: 2000)).encodedURL())
    }

    func testFinderRejectsBadVersionTimeActionAndReplay() throws {
        let now = Date()
        for (version, offset) in [(2, 0.0), (1, -121.0), (1, 11.0)] {
            let payload = FinderActionPayload(version: version, action: .open, createdAt: now.timeIntervalSince1970 + offset, paths: ["/tmp/x"])
            XCTAssertNil(FinderActionPayload.decode(try XCTUnwrap(payload.encodedURL()), now: now))
        }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var history = FinderRequestHistory(defaults: defaults)
        let valid = FinderActionPayload(action: .open, paths: ["/tmp/x"])
        XCTAssertTrue(history.accept(valid))
        XCTAssertFalse(history.accept(valid))
        var restarted = FinderRequestHistory(defaults: defaults)
        XCTAssertFalse(restarted.accept(valid))
        XCTAssertTrue(history.accept(FinderActionPayload(action: .open, paths: valid.paths)))
        let unknown = String(decoding: try JSONEncoder().encode(valid), as: UTF8.self).replacingOccurrences(of: "open", with: "unknown")
        let encoded = Data(unknown.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        for text in ["macunzip://finder/v1?data=" + encoded, "macunzip://finder/v2?data=a", "macunzip://finder/v1?data=!!!",
                     try XCTUnwrap(valid.encodedURL()).absoluteString + "&other=x"] {
            XCTAssertNil(FinderActionPayload.decode(try XCTUnwrap(URL(string: text))))
        }
    }

    func testFilesVolumesSpoofedDirectoriesAndRejectedBatch() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ["a.7z.001", "a.7z.002", "b.part01.rar", "b.part02.rar", "doc.txt"].map { root.appendingPathComponent($0) }
        for file in files { try Data().write(to: file) }
        XCTAssertEqual(ArchiveFileTypes.archives(in: files), [files[0], files[2]])
        let hardLink = root.appendingPathComponent("same.001")
        try FileManager.default.linkItem(at: files[0], to: hardLink)
        XCTAssertEqual(ArchiveFileTypes.archives(in: [hardLink, files[2], files[1]]), [hardLink, files[2]])
        let alternate = root.appendingPathComponent("A.7z.001")
        if FileManager.default.fileExists(atPath: alternate.path) {
            XCTAssertEqual(ArchiveFileTypes.archives(in: [files[0], alternate]), [files[0]])
        } else {
            try Data().write(to: alternate)
            XCTAssertEqual(ArchiveFileTypes.archives(in: [files[0], alternate]), [files[0], alternate])
        }
        for name in ["foo.zip", "bar.pkg"] {
            let dir = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            XCTAssertFalse(ArchiveFileTypes.isArchiveFile(dir))
        }
        let orphan = root.appendingPathComponent("orphan.002")
        try Data().write(to: orphan)
        let link = root.appendingPathComponent("link.zip")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: files[0])
        XCTAssertTrue(ArchiveFileTypes.archives(in: [link, orphan]).isEmpty)
        let alias = root.appendingPathComponent("directoryAlias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
        XCTAssertEqual(FinderActionPayload(action: .open, paths: files.map(\.path)).validatedURLs(), files)
        for path in ["relative", "/", "//server/a", "https://example.org", root.path + "/../" + files[0].path,
                     alias.appendingPathComponent("doc.txt").path, root.path + "/missing.zip", files[0].path + "\0.txt", link.path] {
            XCTAssertNil(FinderActionPayload(action: .compressZip, paths: [files[0].path, path]).validatedURLs())
        }
    }

    @MainActor func testServicesCopyWholeBatchWithNilUserData() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let files = (1...65).map { URL(fileURLWithPath: "/tmp/所选文件\($0).zip") }
        XCTAssertTrue(board.writeObjects(files as [NSURL]))
        var calls = [FinderActionPayload]()
        let services = ArchiveServiceProvider { calls.append($0) }
        var error: NSString?
        services.openArchiveFromService(board, userData: nil, error: &error)
        services.extractHereFromService(board, userData: nil, error: &error)
        services.compressZipFromService(board, userData: nil, error: &error)
        XCTAssertNil(error)
        XCTAssertEqual(calls.map(\.action), [.open, .extractHere, .compressZip])
        XCTAssertTrue(calls.allSatisfy { $0.paths == files.map(\.path) })
        let entries = try XCTUnwrap(Bundle.main.infoDictionary?["NSServices"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 3)
        for entry in entries {
            XCTAssertTrue(services.responds(to: NSSelectorFromString((try XCTUnwrap(entry["NSMessage"] as? String)) + ":userData:error:")))
        }
        board.clearContents()
        services.compressZipFromService(board, userData: nil, error: &error)
        XCTAssertNotNil(error)
        XCTAssertEqual(calls.count, 3)
    }
}
