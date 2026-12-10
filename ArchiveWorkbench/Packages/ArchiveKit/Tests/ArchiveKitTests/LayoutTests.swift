import XCTest
@testable import ArchiveKit

/// Where an extraction ends up: what a double-click should feel like.
final class LayoutTests: EngineTestCase {
    private func archive(_ members: [Fixture.ZipMember], _ name: String) async throws -> OpenArchive {
        try await open(Fixture.zip(members), name)
    }

    private var trip: [Fixture.ZipMember] {
        [.folder("Trip"), .text("Trip/day1.txt", "a"), .text("Trip/day2.txt", "b")]
    }

    private func id(_ path: String, in archive: OpenArchive) -> Int {
        archive.info.entries.first { $0.path == path }!.id
    }

    func testAFolderNamedLikeTheArchiveComesOutDirectly() async throws {
        let outcome = try await archive(trip, "Trip.zip").extract(to: .besideArchive)
        XCTAssertEqual(outcome.destination.path, file("Trip").path)
        XCTAssertEqual(Fixture.contents(outcome.destination), ["day1.txt", "day2.txt"])
    }

    func testALoneFileComesOutAsThatFile() async throws {
        let outcome = try await archive([.text("data.csv", "x,y")], "data.csv.zip").extract(to: .besideArchive)
        XCTAssertEqual(outcome.destination.path, file("data.csv").path)
        XCTAssertEqual(try Fixture.text(at: outcome.destination), "x,y")
    }

    func testAnythingElseGoesIntoAFolderNamedAfterTheArchive() async throws {
        let outcome = try await archive([.text("a.txt", "a"), .text("b.txt", "b")], "Notes.zip").extract(to: .besideArchive)
        XCTAssertEqual(outcome.destination.path, file("Notes").path)
        XCTAssertEqual(Fixture.contents(outcome.destination), ["a.txt", "b.txt"])
    }

    func testATakenNameGetsANumberNeverAReplacement() async throws {
        _ = try Fixture.folder("Trip", in: root)
        try Data("keep".utf8).write(to: file("Trip/keep.txt"))
        try Data("old".utf8).write(to: file("data.csv"))
        let outcome = try await archive(trip, "Trip.zip").extract(to: .besideArchive)
        XCTAssertEqual(outcome.destination.path, file("Trip 2").path)
        XCTAssertEqual(Fixture.contents(outcome.destination), ["day1.txt", "day2.txt"])
        XCTAssertEqual(try Fixture.text(at: file("Trip/keep.txt")), "keep")

        let single = try await archive([.text("data.csv", "new")], "data.csv.zip").extract(to: .besideArchive)
        XCTAssertEqual(single.destination.path, file("data 2.csv").path)
        XCTAssertEqual(try Fixture.text(at: file("data.csv")), "old")
    }

    func testTopLevelItemsCanComeOutLoose() async throws {
        let outcome = try await archive([.text("a.txt", "a"), .text("b.txt", "b")], "Notes.zip").extract(to: .looseBesideArchive)
        XCTAssertEqual(outcome.destination.path, root.path)
        XCTAssertEqual(try Fixture.text(at: file("a.txt")), "a")
        XCTAssertEqual(try Fixture.text(at: file("b.txt")), "b")
    }

    func testASelectionComesOutAsStored() async throws {
        let opened = try await archive(trip, "Trip.zip")
        let outcome = try await opened.extract(to: .besideArchive, selection: [id("Trip/day1.txt", in: opened)])
        XCTAssertEqual(outcome.destination.path, root.path)
        XCTAssertEqual(Fixture.contents(file("Trip")), ["day1.txt"])
    }

    func testSelectedItemsJoinAnExistingFolderWithoutReplacingAnything() async throws {
        _ = try Fixture.folder("Trip", in: root)
        try Data("old".utf8).write(to: file("Trip/day1.txt"))
        try Data("keep".utf8).write(to: file("Trip/keep.txt"))
        let opened = try await archive(trip, "Trip.zip")
        let selection = [id("Trip/day1.txt", in: opened), id("Trip/day2.txt", in: opened)]

        let outcome = try await opened.extract(to: .besideArchive, selection: Set(selection))
        XCTAssertEqual(outcome.destination.path, root.path)
        XCTAssertEqual(Fixture.contents(file("Trip")), ["day1 2.txt", "day1.txt", "day2.txt", "keep.txt"])
        XCTAssertEqual(try Fixture.text(at: file("Trip/day1.txt")), "old")
        XCTAssertEqual(try Fixture.text(at: file("Trip/day1 2.txt")), "a")
        XCTAssertEqual(try Fixture.text(at: file("Trip/day2.txt")), "b")
        XCTAssertEqual(try Fixture.text(at: file("Trip/keep.txt")), "keep")
        XCTAssertEqual(leftovers(), [])
    }

    func testNothingIsTouchedOutsideTheRequestedFolder() async throws {
        // `.folder` means exactly that folder: its parent must exist and nothing is created beside it.
        let missing = root.appendingPathComponent("nowhere/out", isDirectory: true)
        do {
            _ = try await archive(trip, "Trip.zip").extract(to: .folder(missing))
            XCTFail("expected the missing parent to be refused")
        } catch ArchiveError.io { }
        XCTAssertEqual(Fixture.contents(root), ["Trip.zip"])
    }

    func testItemsCanBePutStraightIntoAFolderThatIsThere() async throws {
        let out = try Fixture.folder("out", in: root)
        try Data("old".utf8).write(to: out.appendingPathComponent("a.txt"))
        let outcome = try await archive(trip + [.text("a.txt", "new")], "Notes.zip").extract(to: .into(out))
        XCTAssertEqual(outcome.destination.path, out.path)
        XCTAssertEqual(Fixture.contents(out), ["Trip", "Trip/day1.txt", "Trip/day2.txt", "a 2.txt", "a.txt"])
        XCTAssertEqual(try Fixture.text(at: out.appendingPathComponent("a.txt")), "old")
        XCTAssertEqual(try Fixture.text(at: out.appendingPathComponent("a 2.txt")), "new")
        XCTAssertEqual(Fixture.contents(out.appendingPathComponent("Trip")), ["day1.txt", "day2.txt"])
        XCTAssertEqual(leftovers(), [])
    }

    func testAFolderThatIsNotThereIsRefused() async throws {
        let missing = root.appendingPathComponent("nowhere", isDirectory: true)
        do {
            _ = try await archive(trip, "Trip.zip").extract(to: .into(missing))
            XCTFail("expected the missing folder to be refused")
        } catch ArchiveError.io { }
        XCTAssertEqual(Fixture.contents(root), ["Trip.zip"])
    }
}
