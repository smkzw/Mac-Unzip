import Cocoa
import FinderSync

@MainActor
final class FinderSync: FIFinderSync {
    override init() {
        super.init()
        #if !FINDER_CALLBACK_TEST
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
        #endif
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu {
        let menu = NSMenu(title: "")
        guard menuKind == .contextualMenuForItems else { return menu }
        let urls = Self.selection()
        guard !urls.isEmpty else { return menu }
        let archives = urls.filter(ArchiveFileTypes.isArchiveFile)
        func add(_ title: String, _ symbol: String, _ action: Selector) {
            let item = NSMenuItem(title: NSLocalizedString(title, comment: ""), action: action, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        if archives.count == urls.count {
            let single = ArchiveFileTypes.archives(in: archives).count == 1
            add("用 Mac 解霸打开", "doc.zipper", #selector(extractWithApp(_:)))
            add(single ? "解压到当前文件夹" : "各自解压到当前文件夹", "arrow.down.doc", #selector(extractHere(_:)))
            add(single ? "解压到…" : "统一解压到…", "folder.badge.plus", #selector(extractTo(_:)))
        } else {
            if !archives.isEmpty {
                add("解压所选压缩包到当前文件夹", "arrow.down.doc", #selector(extractHere(_:)))
            }
            add(archives.isEmpty ? "快速压缩为 ZIP" : "压缩为 ZIP", "archivebox", #selector(compressAsZip(_:)))
            add("用 Mac 解霸压缩…", "archivebox.fill", #selector(compressWithApp(_:)))
        }
        return menu
    }

    // Finder invokes these Objective-C entry points on an XPC queue. Its
    // selection is valid only until the callback returns.
    @objc nonisolated func extractWithApp(_ sender: AnyObject?) { Self.capture(.open) }
    @objc nonisolated func extractHere(_ sender: AnyObject?) { Self.capture(.extractHere) }
    @objc nonisolated func extractTo(_ sender: AnyObject?) { Self.capture(.extractTo) }
    @objc nonisolated func compressAsZip(_ sender: AnyObject?) { Self.capture(.compressZip) }
    @objc nonisolated func compressWithApp(_ sender: AnyObject?) { Self.capture(.compress) }

    nonisolated private static func selection() -> [URL] {
        #if FINDER_CALLBACK_TEST
        CallbackProbe.selection()
        #else
        FIFinderSyncController.default().selectedItemURLs() ?? []
        #endif
    }

    nonisolated private static func capture(_ action: FinderAction) {
        let urls = selection()
        guard !urls.isEmpty else { return }
        Task { @MainActor in FinderSync.deliver(action, urls: urls) }
    }

    nonisolated static func host(of bundle: URL) -> URL? {
        let plugins = bundle.deletingLastPathComponent()
        let contents = plugins.deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        guard bundle.lastPathComponent == "MacUnzipFinderExtension.appex",
              plugins.lastPathComponent == "PlugIns", contents.lastPathComponent == "Contents",
              app.pathExtension == "app" else { return nil }
        return app
    }

    private static func deliver(_ action: FinderAction, urls: [URL]) {
        #if FINDER_CALLBACK_TEST
        CallbackProbe.record(action, urls)
        #else
        // The sandbox can deny reads of the containing app's Info.plist.
        // Derive the exact destination from our own embedded bundle only.
        guard let host = host(of: Bundle.main.bundleURL) else { NSSound.beep(); return }
        let request = FinderActionPayload(action: action, paths: urls.map(\.path))
        send(request.encodedURL() ?? FinderActionPayload.fallback, to: host)
        #endif
    }

    private static func send(_ url: URL, to host: URL) {
        let config = NSWorkspace.OpenConfiguration()
        config.addsToRecentItems = false
        NSWorkspace.shared.open([url], withApplicationAt: host, configuration: config) { running, error in
            guard error != nil || running?.bundleURL?.resolvingSymlinksInPath() != host.resolvingSymlinksInPath() else { return }
            Task { @MainActor in
                if url == FinderActionPayload.unavailable { NSSound.beep() }
                else { send(FinderActionPayload.unavailable, to: host) }
            }
        }
    }
}
