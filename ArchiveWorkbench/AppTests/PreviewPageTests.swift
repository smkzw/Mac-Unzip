import AppKit
import XCTest
import ArchiveKit

final class PreviewPageTests: XCTestCase {
    func testFootnoteSeparatesTruncationAndOpenHint() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var inputs: [URL] = []
        for n in 0..<82 {
            let url = root.appendingPathComponent("\(n).txt")
            try Data("preview".utf8).write(to: url)
            inputs.append(url)
        }
        let engine = ArchiveEngine(configuration: .ephemeral)
        let result = try await engine.create(CreationRequest(folder: root, name: "preview", format: .tar, inputs: inputs))
        let page = await PreviewPage.read(result.archives[0])
        XCTAssertEqual(page.lines.count, 80)
        XCTAssertEqual(page.hidden, 2)
        XCTAssertTrue(page.footnote.contains("\n"))
        let bad = root.appendingPathComponent("broken.rar")
        try Data("Rar!".utf8).write(to: bad)
        let fallback = await PreviewPage.read(bad)
        XCTAssertTrue(fallback.lines.isEmpty)
        XCTAssertFalse(fallback.footnote.isEmpty)
    }

    @MainActor
    func testRAR5ChildrenListedBeforeParentsUseTreeOrderAndDynamicLabelColors() async throws {
        // Local RAR5 fixture: "rar a -m0 demo.rar tree", tree/leaf/text contains "hi\n".
        let data = try XCTUnwrap(Data(base64Encoded:
            "UmFyIRoHAQAzkrXlCgEFBgAFAQGAgACNSLgjLAIDC4MABIMApIMCenpv7YAAAQ50cmVlL2xlYWYvdGV4dAoDE+s6LmuXE44xaGkKoHBk2SECAwsAAQDtgwGAAAEJdHJlZS9sZWFmCgMT6zoua4FbjTHm/jTjHAIDCwABAO2DAYAAAQR0cmVlCgMT6zoua96cijEdd1ZRAwUEAA=="))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".rar")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let page = await PreviewPage.read(url)
        XCTAssertEqual(page.lines.map(\.name), ["tree", "leaf", "text"])
        XCTAssertEqual(page.lines.map(\.depth), [0, 1, 2])
        let appearance = try XCTUnwrap(NSAppearance(named: .darkAqua))
        appearance.performAsCurrentDrawingAppearance {
            let output = page.attributed()
            for line in page.lines {
                let range = (output.string as NSString).range(of: " " + line.name)
                guard range.location != NSNotFound else { return XCTFail(line.name) }
                XCTAssertEqual(output.attribute(.foregroundColor, at: range.location + 1, effectiveRange: nil) as? NSColor, .labelColor)
            }
        }
    }

    func testDataEncryptedSevenZipShowsVisibleNamesAndEncryptionBadge() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appendingPathComponent("preview.txt")
        try Data("preview".utf8).write(to: input)
        var request = CreationRequest(folder: root, name: "preview", format: .sevenZip, inputs: [input])
        request.password = SecurePassword("test")
        request.encryptFileNames = false
        let archive = try await ArchiveEngine(configuration: .ephemeral).create(request)
        let page = await PreviewPage.read(archive.archives[0])
        XCTAssertEqual(page.lines.map(\.name), ["preview.txt"])
        XCTAssertTrue(page.headline.contains(L("已加密", "encrypted")))
    }
}
