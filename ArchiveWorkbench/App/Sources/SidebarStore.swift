import AppKit
import Observation

extension AppPreferences {
    static var alwaysShowTabBar: Bool {
        get { UserDefaults.standard.object(forKey: "alwaysShowTabBar") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "alwaysShowTabBar") }
    }
    static var sidebarUserVisible: Bool {
        get { UserDefaults.standard.object(forKey: "sidebarUserVisible") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "sidebarUserVisible") }
    }
    static var sidebarWidth: CGFloat {
        get {
            let value = UserDefaults.standard.object(forKey: "sidebarWidth") as? Double ?? 224
            return min(320, max(180, value))
        }
        set { UserDefaults.standard.set(Double(min(320, max(180, newValue))), forKey: "sidebarWidth") }
    }
    static var customFavoriteFolderPaths: [String] {
        get { UserDefaults.standard.stringArray(forKey: "customFavoriteFolderPaths") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "customFavoriteFolderPaths") }
    }
}

struct SidebarLocation: Identifiable, Equatable {
    let title: String
    let url: URL?
    var id: String { url?.path ?? "recent" }
}

@MainActor @Observable
final class SidebarStore {
    private(set) var volumes: [URL] = []
    private(set) var custom = AppPreferences.customFavoriteFolderPaths
    private(set) var children: [URL:[URL]] = [:]
    private(set) var errors: [URL:String] = [:]
    private(set) var revealed: URL?
    private(set) var revealRevision = 0
    private(set) var autoCollapsed = true
    private(set) var manualNarrowOverride = false
    var userVisible = AppPreferences.sidebarUserVisible { didSet { AppPreferences.sidebarUserVisible = userVisible } }
    private var storedWidth = AppPreferences.sidebarWidth
    var width: CGFloat {
        get { storedWidth }
        set {
            storedWidth = min(320, max(180, newValue))
            AppPreferences.sidebarWidth = storedWidth
        }
    }
    var displayWidth: CGFloat { autoCollapsed ? min(width, 196) : width }
    static let bootVolumeName: String = FileManager.default.displayName(atPath: "/")

    func reset() {
        userVisible = true
        manualNarrowOverride = false
        width = 224
        custom = []
    }
    var isVisible: Bool { autoCollapsed ? manualNarrowOverride : userVisible }
    func updateWindowWidth(_ points: CGFloat) {
        if points < 960, !autoCollapsed {
            autoCollapsed = true
            manualNarrowOverride = false
        } else if points >= 1000 {
            autoCollapsed = false
            manualNarrowOverride = false
        }
    }
    func toggle() {
        if autoCollapsed {
            manualNarrowOverride.toggle()
        } else {
            userVisible.toggle()
        }
    }
    func collapseByDrag() {
        if autoCollapsed {
            manualNarrowOverride = false
        } else {
            userVisible = false
        }
    }
    @ObservationIgnored var onUnmount: ((URL) -> Void)?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var pending: [URL:UUID] = [:]
    let homeURL: URL
    private let cloudAvailable = FileManager.default.ubiquityIdentityToken != nil
    var favorites: [SidebarLocation] {
        func location(_ title: String, _ path: String) -> SidebarLocation {
            SidebarLocation(title: title, url: URL(fileURLWithPath: path, isDirectory: true))
        }
        var items = [SidebarLocation(title: L("最近打开"), url: nil), location(homeURL.lastPathComponent, homeURL.path),
                     location(L("桌面"), homeURL.path + "/Desktop"), location(L("下载"), homeURL.path + "/Downloads"),
                     location(L("文稿"), homeURL.path + "/Documents")]
        if cloudAvailable {
            items.append(location("iCloud Drive", homeURL.path + "/Library/Mobile Documents/com~apple~CloudDocs"))
        }
        for path in custom where !items.contains(where: { $0.id == path }) {
            items.append(location((path as NSString).lastPathComponent, path))
        }
        return items
    }

    var treeRoots: [URL] {
        var roots: [URL] = [homeURL]
        for path in custom {
            if path != homeURL.path && !path.hasPrefix(homeURL.path + "/") {
                let candidate = URL(fileURLWithPath: path, isDirectory: true)
                if !roots.contains(where: { $0.path == candidate.path }) {
                    roots.append(candidate)
                }
            }
        }
        for volume in volumes where volume.path != "/" {
            if !roots.contains(where: { $0.path == volume.path }) {
                roots.append(volume)
            }
        }
        if let revealed,
           !roots.contains(where: { revealed.path == $0.path || revealed.path.hasPrefix($0.path + "/") }) {
            roots.append(URL(fileURLWithPath: "/", isDirectory: true))
        }
        return roots
    }

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.homeURL = URL(fileURLWithPath: home.path, isDirectory: true)
        reloadVolumes()
        let center = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            observers.append(center.addObserver(forName: event, object: nil, queue: .main) { [weak self] notification in
                let removed = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
                MainActor.assumeIsolated {
                    if event == NSWorkspace.didUnmountNotification, let removed {
                        self?.collapse(removed)
                        self?.onUnmount?(removed)
                    }
                    self?.reloadVolumes()
                }
            })
        }
    }
    isolated deinit {
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }
    func reloadVolumes() {
        let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? []
        volumes = [URL(fileURLWithPath: "/", isDirectory: true)] + mounted.filter { $0.path.hasPrefix("/Volumes/") }
    }
    func addFavorite(_ url: URL) {
        guard url.isFileURL, !favorites.contains(where: { $0.id == url.path }) else { return }
        custom.append(url.path)
        AppPreferences.customFavoriteFolderPaths = custom
    }
    func removeFavorite(_ url: URL) {
        custom.removeAll { $0 == url.path }
        AppPreferences.customFavoriteFolderPaths = custom
    }
    func collapse(_ url: URL) {
        let prefix = url.path == "/" ? "/" : url.path + "/"
        func keep(_ key: URL) -> Bool { key.path != url.path && !key.path.hasPrefix(prefix) }
        pending = pending.filter { keep($0.key) }
        children = children.filter { keep($0.key) }
        errors = errors.filter { keep($0.key) }
        if let revealed, !keep(revealed) { self.revealed = nil }
    }

    func expand(_ url: URL) async {
        let token = UUID()
        pending[url] = token
        let result = await Task.detached(priority: .userInitiated) { try Self.subfolders(url) }.result
        guard pending[url] == token else { return }
        pending[url] = nil
        switch result {
        case let .success(urls): children[url] = urls; errors[url] = nil
        case let .failure(error): children[url] = nil; errors[url] = error.localizedDescription
        }
    }
    nonisolated private static func subfolders(_ url: URL) throws -> [URL] {
        var st = stat()
        guard lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { throw POSIXError(.ENOTDIR) }
        let device = st.st_dev
        var visited: Set<ino_t> = [st.st_ino]
        let urls = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey],
                                                               options: [.skipsHiddenFiles])
        return urls.filter { child in
            !child.lastPathComponent.hasPrefix(".") && lstat(child.path, &st) == 0 &&
                st.st_mode & S_IFMT == S_IFDIR && st.st_dev == device && visited.insert(st.st_ino).inserted
        }.map { url.appendingPathComponent($0.lastPathComponent, isDirectory: true) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
    func revealInTree(_ url: URL) async {
        let target = URL(fileURLWithPath: url.path, isDirectory: true)
        let candidates = treeRoots + [URL(fileURLWithPath: "/", isDirectory: true)]
        guard var node = candidates
            .filter({ $0.path == "/" || target.path == $0.path || target.path.hasPrefix($0.path + "/") })
            .max(by: { $0.path.count < $1.path.count }) else { return }
        for part in target.pathComponents.dropFirst(node.pathComponents.count) {
            if children[node] == nil { await expand(node) }
            guard let next = children[node]?.first(where: { $0.lastPathComponent == part }) else { return }
            node = next
        }
        revealed = node
        revealRevision += 1
    }
}
