import Cocoa
import FinderSync
import UniformTypeIdentifiers

@MainActor
class FinderSync: FIFinderSync {
    nonisolated private static let archiveExtensions: Set<String> = [
        "zip", "zipx", "7z", "rar", "tar", "gz", "tgz", "bz2", "tbz2", "xz", "txz", "zst", "tzst", "dmg", "iso", "cab", "jar", "001",
    ]

    /// The extension target ships no .strings resources; select copy at runtime
    /// from the user's preferred language instead of wiring a resource bundle.
    nonisolated private static func L(_ zh: String, _ en: String) -> String {
        let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
        return preferred.hasPrefix("zh") ? zh : en
    }

    override init() {
        super.init()
        // The whole disk. Inside its sandbox the extension's own home folder is
        // not the person's, so it cannot start from there.
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu {
        let menu = NSMenu(title: "")
        let selectedURLs = FIFinderSyncController.default().selectedItemURLs() ?? []
        let hasArchives = selectedURLs.contains { Self.archiveExtensions.contains($0.pathExtension.lowercased()) }
        let hasAnyItems = !selectedURLs.isEmpty

        switch menuKind {
        case .contextualMenuForItems, .contextualMenuForContainer:
            if hasArchives {
                let extractItem = NSMenuItem(
                    title: Self.L("用 Mac 解霸 打开", "Open with MacUnzip"),
                    action: #selector(extractWithApp(_:)),
                    keyEquivalent: ""
                )
                extractItem.image = NSImage(systemSymbolName: "arrow.down.doc", accessibilityDescription: nil)
                menu.addItem(extractItem)

                let extractHereItem = NSMenuItem(
                    title: Self.L("解压到当前文件夹", "Extract Here"),
                    action: #selector(extractHere(_:)),
                    keyEquivalent: ""
                )
                extractHereItem.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
                menu.addItem(extractHereItem)

                menu.addItem(.separator())
            }

            if hasAnyItems {
                let compressItem = NSMenuItem(
                    title: Self.L("用 Mac 解霸 压缩", "Compress with MacUnzip"),
                    action: #selector(compressWithApp(_:)),
                    keyEquivalent: ""
                )
                compressItem.image = NSImage(systemSymbolName: "archivebox", accessibilityDescription: nil)
                menu.addItem(compressItem)

                let zipItem = NSMenuItem(
                    title: Self.L("压缩为 ZIP…", "Compress to ZIP…"),
                    action: #selector(compressAsZip(_:)),
                    keyEquivalent: ""
                )
                zipItem.image = NSImage(systemSymbolName: "doc.zipper", accessibilityDescription: nil)
                menu.addItem(zipItem)
            }
        default:
            break
        }
        return menu
    }

    @objc private func extractWithApp(_ sender: AnyObject?) {
        let urls = (FIFinderSyncController.default().selectedItemURLs() ?? [])
            .filter { Self.archiveExtensions.contains($0.pathExtension.lowercased()) }
        guard !urls.isEmpty else { return }
        launchMainApp(with: urls, action: "open")
    }

    @objc private func extractHere(_ sender: AnyObject?) {
        let urls = (FIFinderSyncController.default().selectedItemURLs() ?? [])
            .filter { Self.archiveExtensions.contains($0.pathExtension.lowercased()) }
        guard !urls.isEmpty else { return }
        launchMainApp(with: urls, action: "extract")
    }

    @objc private func compressWithApp(_ sender: AnyObject?) {
        let urls = FIFinderSyncController.default().selectedItemURLs() ?? []
        guard !urls.isEmpty else { return }
        launchMainApp(with: urls, action: "compress")
    }

    @objc private func compressAsZip(_ sender: AnyObject?) {
        let urls = FIFinderSyncController.default().selectedItemURLs() ?? []
        guard !urls.isEmpty else { return }
        launchMainApp(with: urls, action: "compress-zip")
    }

    private func launchMainApp(with urls: [URL], action: String) {
        let requestID = UUID().uuidString
        let paths = urls.map { $0.path }
        let appID = "com.smkzw.MacUnzip"
        // Already up: it is told, and brings its own window to the front. An
        // extension cannot bring another app forward itself.
        if !NSRunningApplication.runningApplications(withBundleIdentifier: appID).isEmpty {
            Task { @MainActor in
                for delay in [0, 250, 750, 1500] {
                    if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                    DistributedNotificationCenter.default().postNotificationName(
                        NSNotification.Name("com.smkzw.MacUnzip.finderRequest"), object: nil,
                        userInfo: ["action": action, "paths": paths.joined(separator: "\0"), "requestID": requestID],
                        deliverImmediately: true
                    )
                }
            }
            return
        }

        // The paths go as arguments, one each: nothing is written to disk first.
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appID) else { return NSSound.beep() }
        let config = NSWorkspace.OpenConfiguration()
        config.arguments = ["--finder-request-id", requestID, "--finder-action", "--finder-\(action)"] + paths
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, error in
            if let error { NSLog("MacUnzip Finder launch failed: %@", error.localizedDescription) }
        }
    }
}
