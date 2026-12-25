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
}
