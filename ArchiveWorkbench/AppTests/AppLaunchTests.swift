import XCTest
@testable import MacUnzip

/// How the app comes up.
final class AppLaunchTests: XCTestCase {
    /// The Finder extension starts the app with paths as arguments. If AppKit
    /// took those for files to open, on a first launch no window would come up.
    func testTheAppKeepsItsOwnArguments() {
        // What the app itself registered. xcodebuild hands this test host the same
        // setting as an argument, so asking for the value would prove nothing.
        let registered = UserDefaults.standard.volatileDomain(forName: UserDefaults.registrationDomain)
        XCTAssertEqual((registered["NSTreatUnknownArgumentsAsOpen"] as? NSNumber)?.boolValue, false)
    }

    func testALaunchRequestNamesItsActionAndItsPaths() {
        let request = LaunchRequest.parse([
            "MacUnzip", "-AppleLanguages", "(zh-Hans)", "--finder-action", "--finder-compress-zip", "/tmp/a", "/tmp/b c",
        ])
        XCTAssertEqual(request, LaunchRequest(action: "compress-zip", urls: [URL(fileURLWithPath: "/tmp/a"), URL(fileURLWithPath: "/tmp/b c")]))
    }

    func testEveryActionTheFinderExtensionSendsIsKnown() {
        for action in ["open", "extract", "compress", "compress-zip"] {
            XCTAssertTrue(LaunchRequest.actions.contains(action), action)
        }
    }

    func testAnActionItDoesNotKnowStillOpensThePaths() {
        let request = LaunchRequest.parse(["MacUnzip", "--finder-action", "--finder-something-else", "/tmp/a.zip"])
        XCTAssertEqual(request, LaunchRequest(action: "open", urls: [URL(fileURLWithPath: "/tmp/a.zip")]))
    }

    func testAnOrdinaryLaunchAsksForNothing() {
        XCTAssertNil(LaunchRequest.parse(["MacUnzip", "-AppleLanguages", "(en)", "/tmp/a.zip"]))
        XCTAssertNil(LaunchRequest.parse(["MacUnzip", "--finder-action"]))
    }
}
