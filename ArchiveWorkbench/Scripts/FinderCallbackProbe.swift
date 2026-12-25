// Compiled only by test_finder_callbacks.sh, in a separate optimized process.
import Cocoa
import FinderSync

@main
enum CallbackProbe {
    static let key = "test.selection"
    @MainActor static var deliveries: [(FinderAction, [URL])] = []

    static func select(_ urls: [URL]) { Thread.current.threadDictionary[key] = urls }

    static func selection() -> [URL] {
        let urls = Thread.current.threadDictionary[key] as? [URL]
        Thread.current.threadDictionary.removeObject(forKey: key)
        return urls ?? []
    }

    @MainActor static func record(_ action: FinderAction, _ urls: [URL]) {
        deliveries.append((action, urls))
    }

    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let zip = root.appendingPathComponent("中文 # ? + %.zip")
        let rar = root.appendingPathComponent("sample.rar")
        let folder = root.appendingPathComponent("folder.zip", isDirectory: true)
        try Data().write(to: zip)
        try Data().write(to: rar)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let host = root.appendingPathComponent("Test.app", isDirectory: true)
        precondition(FinderSync.host(of: host.appendingPathComponent("Contents/PlugIns/MacUnzipFinderExtension.appex")) == host)
        precondition(FinderSync.host(of: host.appendingPathComponent("MacUnzipFinderExtension.appex")) == nil)
        nonisolated(unsafe) let finder = FinderSync()
        select([zip])
        let singleTitles = finder.menu(for: .contextualMenuForItems).items.map(\.title)
        for names in [["MULTI.ZIP", "MULTI.Z01"], ["C.RAR", "C.R00"]] {
            let volumes = names.map { root.appendingPathComponent($0) }
            for url in volumes { try Data().write(to: url) }
            select(volumes)
            precondition(finder.menu(for: .contextualMenuForItems).items.map(\.title) == singleTitles)
        }
        let actions = ["extractWithApp:", "extractHere:", "extractTo:", "compressAsZip:", "compressWithApp:"]
        for (urls, indices) in [([zip], [0, 1, 2]), ([zip, rar], [0, 1, 2]), ([folder], [3, 4]),
                                ([zip, folder], [1, 3, 4]), ([], [])] {
            select(urls)
            let menu = finder.menu(for: .contextualMenuForItems)
            precondition(menu.items.map { NSStringFromSelector($0.action!) } == indices.map { actions[$0] })
        }
        for kind in [FIMenuKind.contextualMenuForContainer, .contextualMenuForSidebar, .toolbarItemMenu] {
            select([zip])
            precondition(finder.menu(for: kind).items.isEmpty)
        }
        let queue = DispatchQueue(label: "test.xpc")
        for (i, name) in actions.enumerated() {
            let urls = [zip, folder, root.appendingPathComponent(String(i))]
            await withCheckedContinuation { continuation in
                queue.async {
                    dispatchPrecondition(condition: .notOnQueue(.main))
                    select(urls)
                    _ = finder.perform(NSSelectorFromString(name), with: nil)
                    precondition(Thread.current.threadDictionary[key] == nil, "Selection must be read synchronously")
                    _ = finder.perform(NSSelectorFromString(name), with: nil) // empty
                    continuation.resume()
                }
            }
            for _ in 0..<100 where deliveries.count <= i { try await Task.sleep(for: .milliseconds(5)) }
            precondition(deliveries.count == i + 1 && deliveries[i].0 == FinderAction.allCases[i] && deliveries[i].1 == urls)
        }
        print("PASS: 5/5 background Objective-C selectors, empty selections, item menus, non-item menus, host paths")
    }
}
