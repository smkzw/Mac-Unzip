import ArchiveKit
import XCTest
@testable import MacUnzip

final class EntryTreeTests: XCTestCase {
    /// Entries as the engine lists them, built by decoding: `Entry` has no public initializer.
    private func entries(_ specs: [(path: String, directory: Bool)], modified: [Int64]? = nil) throws -> [Entry] {
        let json: [[String: Any]] = specs.enumerated().map { index, spec in
            [
                "id": index, "rawName": Array(spec.path.utf8), "path": spec.path, "isDirectory": spec.directory,
                "isSymlink": false, "isEncrypted": false, "encodingRepaired": false, "isUnsafe": false, "depth": 1,
                "size": 10, "packedSize": 10, "modified": Self.stamp(modified, at: index), "linkTarget": NSNull(),
            ]
        }
        return try JSONDecoder().decode([Entry].self, from: JSONSerialization.data(withJSONObject: json))
    }

    private static func stamp(_ modified: [Int64]?, at index: Int) -> Any {
        guard let modified, modified.indices.contains(index) else { return NSNull() }
        return modified[index]
    }

    func testSearchCountsBeyondDisplayLimitAndNormalizesParents() throws {
        let tree = EntryTree(entries: try entries((0..<1500).map { ("folder/file\($0).txt", false) }))
        let result = tree.searchResult("file")
        XCTAssertEqual(result.totalMatches, 1500)
        XCTAssertEqual(result.ids.count, 1000)
        XCTAssertTrue(result.isTruncated)
        let parent = try XCTUnwrap(tree.parent(of: 0))
        XCTAssertEqual(tree.normalizedSelection([parent, 0, 1]), [parent])
        XCTAssertEqual(tree.totalSize(of: parent), 15000)
    }

    func testCountContractsExcludeFolderItself() throws {
        let tree = EntryTree(entries: try entries([
            ("folder", directory: true), ("folder/sub", directory: true),
            ("folder/sub/a.txt", directory: false), ("folder/b.txt", directory: false),
        ]))
        XCTAssertEqual(tree.fileCount(of: 0), 2)
        XCTAssertEqual(tree.descendantCount(of: 0), 3)
        XCTAssertEqual(tree.rows([0])[0].count, tree.fileCount(of: 0))
    }

    func testFoldersTheArchiveLeftOutAppearAndCountWhatIsBelowThem() throws {
        let tree = EntryTree(entries: try entries([
            ("readme.txt", directory: false), ("docs/guide.pdf", directory: false), ("docs/images/a.png", directory: false),
            ("src", directory: true), ("src/main.swift", directory: false),
        ]))
        // Stored entries keep their ids; folders the archive left out come after them.
        XCTAssertEqual(tree.topLevel, [0, 5, 3])
        XCTAssertEqual(tree.sorted(tree.topLevel, by: SortRule()).map { tree.node($0)?.name }, ["docs", "src", "readme.txt"])
        XCTAssertTrue(tree.node(5)!.isImplied)
        XCTAssertTrue(tree.node(6)!.isImplied)
        XCTAssertFalse(tree.node(3)!.isImplied)
        XCTAssertEqual(tree.node(5)?.name, "docs")
        XCTAssertEqual(tree.counts[5], 2)
        XCTAssertEqual(tree.node(5)?.size, 20)
        XCTAssertEqual(tree.children(of: 5), [1, 6])
        XCTAssertEqual(tree.parent(of: 1), 5)
        XCTAssertEqual(tree.parent(of: 2), 6)
        XCTAssertEqual(tree.parent(of: 6), 5)
        XCTAssertEqual(tree.parent(of: 4), 3)
        XCTAssertEqual(Set(tree.descendants(of: 5)), [1, 2])
        XCTAssertEqual(Set(tree.descendants(of: 3)), [3, 4])
    }

    func testNamesSortTheWayPeopleReadThem() throws {
        let tree = EntryTree(entries: try entries([
            ("file10.txt", directory: false), ("File2.txt", directory: false), ("b", directory: true), ("a.txt", directory: false),
        ]))
        XCTAssertEqual(tree.sorted(tree.topLevel, by: SortRule()).map { tree.node($0)?.name }, ["b", "a.txt", "File2.txt", "file10.txt"])
        let descending = SortRule(key: .name, ascending: false)
        XCTAssertEqual(tree.sorted(tree.topLevel, by: descending).map { tree.node($0)?.name }, ["b", "file10.txt", "File2.txt", "a.txt"])
    }

    func testOtherOrders() throws {
        let tree = EntryTree(entries: try entries(
            [("big.bin", false), ("small.bin", false), ("old.txt", false), ("new.txt", false)], modified: [10, 20, 1_000, 5]
        ))
        // new.txt (5), big.bin (10), small.bin (20), old.txt (1,000).
        XCTAssertEqual(tree.sorted(tree.topLevel, by: SortRule(key: .modified)).map { tree.node($0)?.name }, ["new.txt", "big.bin", "small.bin", "old.txt"])
        // All four are the same size here, so the name decides.
        XCTAssertEqual(tree.sorted(tree.topLevel, by: SortRule(key: .size)).map { tree.node($0)?.name }, ["big.bin", "new.txt", "old.txt", "small.bin"])
        XCTAssertEqual(tree.search("bin").count, 2)
        XCTAssertEqual(tree.search("zzz"), [])
    }

    func testSearchPutsNameMatchesBeforePathsAndSkipsImpliedFolders() throws {
        let tree = EntryTree(entries: try entries([
            ("photos/report.txt", directory: false), ("report-final.txt", directory: false), ("notes/report/draft.txt", directory: false),
        ]))
        let ids = tree.search("report")
        XCTAssertEqual(ids.count, 3)
        XCTAssertEqual(tree.node(ids[0])?.name, "report-final.txt")
        XCTAssertEqual(tree.search(" report "), ids)
        XCTAssertEqual(tree.search("PHOTOS").count, 1)
    }

    func testUnsafePathsStayAtTheTopAsStored() throws {
        let json: [[String: Any]] = [
            ["id": 0, "rawName": [1], "path": "folder", "isDirectory": true, "isSymlink": false, "isEncrypted": false,
             "encodingRepaired": false, "isUnsafe": false, "depth": 1, "size": 0, "packedSize": 0, "modified": NSNull(), "linkTarget": NSNull()],
            ["id": 1, "rawName": [1], "path": "../escape.txt", "isDirectory": false, "isSymlink": false, "isEncrypted": false,
             "encodingRepaired": false, "isUnsafe": true, "depth": 1, "size": 1, "packedSize": 1, "modified": NSNull(), "linkTarget": NSNull()],
        ]
        let tree = EntryTree(entries: try JSONDecoder().decode([Entry].self, from: JSONSerialization.data(withJSONObject: json)))
        XCTAssertEqual(tree.topLevel, [0, 1])
        for key in SortRule.Key.allCases {
            for ascending in [true, false] {
                let rows = tree.rows(tree.sorted(tree.topLevel, by: SortRule(key: key, ascending: ascending)))
                XCTAssertTrue(rows[0].isUnsafe)
                XCTAssertEqual(rows[0].icon, "unsafe")
                XCTAssertEqual(rows[0].name, "../escape.txt")
            }
        }
    }

    func testMediaIsFoundForTheGallery() throws {
        let tree = EntryTree(entries: try entries([
            ("a.jpg", directory: false), ("b.txt", directory: false), ("c/mov.MP4", directory: false),
        ]))
        XCTAssertEqual(tree.media.count, 2)
        XCTAssertTrue(tree.hasMedia(below: nil))
        // `c` is the folder the archive left out: the third entry, so the fourth node.
        XCTAssertEqual(tree.parent(of: 2), 3)
        XCTAssertTrue(tree.hasMedia(below: 3))
        XCTAssertTrue(tree.isGalleryItem(3))
        XCTAssertFalse(tree.isGalleryItem(1))
        // The gallery lists the picture and the folder holding the video, not the text.
        XCTAssertEqual(tree.topLevel.filter(tree.isGalleryItem), [0, 3])
    }

    func testTheBreadcrumbRunsFromTheTopDownToTheFolder() throws {
        let tree = EntryTree(entries: try entries([
            ("a/b/c.txt", directory: false), ("a", directory: true),
        ]))
        XCTAssertEqual(tree.breadcrumb(to: nil).map(\.name), [""])
        let stored = tree.topLevel[0]
        let implied = tree.children(of: stored)[0]
        XCTAssertEqual(tree.node(implied)?.name, "b")
        XCTAssertEqual(tree.breadcrumb(to: stored).map(\.name), ["", "a"])
        XCTAssertEqual(tree.breadcrumb(to: implied).map(\.name), ["", "a", "b"])
        XCTAssertEqual(tree.breadcrumb(to: implied).map(\.id), [nil, stored, implied])
    }
}
