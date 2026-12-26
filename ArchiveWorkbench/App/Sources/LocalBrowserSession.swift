import AppKit
import Foundation
import Observation

struct LocalRow: Identifiable, Equatable, Sendable {
    var id: URL { url }
    let url: URL
    let name: String
    let isDirectory: Bool
    let isHidden: Bool
    let size: Int
    let modified: Date?
    let archiveBadgeText: String?
    var isArchive: Bool { archiveBadgeText != nil }

    static func enumerate(_ folder: URL) throws -> [Self] {
        var st = stat()
        guard lstat(folder.path, &st) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard st.st_mode & S_IFMT == S_IFDIR else { throw POSIXError(.ENOTDIR) }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
                                          .isHiddenKey, .fileSizeKey, .contentModificationDateKey]
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
        return try urls.compactMap { url in
            try Task.checkCancellation()
            let values = try url.resourceValues(forKeys: keys)
            guard values.isSymbolicLink != true, values.isRegularFile == true || values.isDirectory == true else { return nil }
            let directory = values.isDirectory == true
            var badge: String?
            if !directory, let first = ArchiveFileTypes.firstVolume(of: url) {
                guard first.path == url.path else { return nil }
                let base = first.pathExtension == "001" ? first.deletingPathExtension() : first
                badge = base.pathExtension.isEmpty ? "001" : base.pathExtension.uppercased()
            }
            return Self(url: folder.appendingPathComponent(url.lastPathComponent, isDirectory: directory),
                        name: url.lastPathComponent, isDirectory: directory,
                        isHidden: values.isHidden == true || url.lastPathComponent.hasPrefix("."),
                        size: values.fileSize ?? 0, modified: values.contentModificationDate, archiveBadgeText: badge)
        }
    }

    static func sorted(_ rows: [Self], rule: SortRule) -> [Self] {
        rows.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            let a = rule.ascending ? lhs : rhs, b = rule.ascending ? rhs : lhs
            switch rule.key {
            case .size where a.size != b.size: return a.size < b.size
            case .modified where a.modified != b.modified: return (a.modified ?? .distantPast) < (b.modified ?? .distantPast)
            case .kind where a.url.pathExtension != b.url.pathExtension: return a.url.pathExtension < b.url.pathExtension
            default: return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
    }
}

private final class FolderWatch {
    let source: DispatchSourceFileSystemObject
    init?(url: URL, changed: @escaping @Sendable () -> Void) {
        let fd = open(url.path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW | O_DIRECTORY)
        guard fd >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .attrib, .revoke], queue: .main)
        source.setEventHandler(handler: changed)
        source.setCancelHandler { close(fd) }
        source.activate()
    }
    deinit { source.cancel() }
}

@MainActor @Observable
final class LocalBrowserSession: Identifiable {
    enum Phase: Equatable { case idle, loading, ready, denied, offline, failed(String) }
    enum Filter { case all, archivesOnly }
    enum RecoveryAction { case back, retry, chooseFolder, privacySettings }
    var recoveryActions: [RecoveryAction] {
        switch phase {
        case .denied, .offline, .failed:
            var options: [RecoveryAction] = canGoBack ? [.back] : []
            options += [.retry, .chooseFolder]
            if phase == .denied { options.append(.privacySettings) }
            return options
        default: return []
        }
    }
    let id: UUID
    private(set) var directory: URL
    private(set) var phase = Phase.idle
    private(set) var rows: [LocalRow] = []
    private(set) var snapshot: [LocalRow] = []
    var isEmptyDirectory: Bool { phase == .ready && snapshot.isEmpty }
    var isFilteredEmpty: Bool { phase == .ready && rows.isEmpty && !snapshot.isEmpty }
    var selection = Set<URL>() {
        didSet {
            if selection.count <= 1 { selectionAnchorURL = selection.first }
        }
    }
    private(set) var selectionAnchorURL: URL?
    var lastVisibleURL: URL?
    var viewMode: ViewMode = AppPreferences.viewMode {
        didSet {
            guard viewMode != oldValue else { return }
            AppPreferences.viewMode = viewMode
        }
    }
    var showsPreview: Bool = AppPreferences.showPreview {
        didSet { AppPreferences.showPreview = showsPreview }
    }
    var inspectorTab: DocumentSession.InspectorTab = .preview
    var paneWidth: CGFloat = 340
    var selectedRows: [LocalRow] { rows.filter { selection.contains($0.id) } }
    var archiveRowCount: Int { rows.count(where: \.isArchive) }
    var selectedTotalBytes: UInt64 { selectedRows.reduce(0) { $0 &+ UInt64(max(0, $1.size)) } }
    var filter = Filter.all { didSet { refilter() } }
    var showHiddenFiles = false { didSet { refilter() } }
    var searchText = "" { didSet { refilter(debounce: true) } }
    var sort = SortRule() { didSet { refilter() } }

    func toggleInspector() { showsPreview.toggle() }
    func closeInspector() { showsPreview = false }
    func resizePane(byDragDelta delta: CGFloat) {
        paneWidth = min(520, max(280, paneWidth - delta))
    }

    func select(_ url: URL, modifiers: NSEvent.ModifierFlags = []) {
        guard let end = rows.firstIndex(where: { $0.id == url }) else { return }
        if modifiers.contains(.shift), let anchor = selectionAnchorURL,
           let start = rows.firstIndex(where: { $0.id == anchor }) {
            let range = Set(rows[min(start, end)...max(start, end)].map(\.id))
            selection = modifiers.contains(.command) ? selection.union(range) : range
            selectionAnchorURL = anchor
        } else {
            selection = modifiers.contains(.command) ? selection.symmetricDifference([url]) : [url]
            selectionAnchorURL = url
        }
        lastVisibleURL = url
    }

    func selectAll() {
        selection = Set(rows.map(\.id))
        selectionAnchorURL = rows.first?.id
    }

    func clearSelection() {
        selection = []
        selectionAnchorURL = nil
    }

    func syncTableSelection(_ urls: Set<URL>, lead: URL?, extending: Bool) {
        let anchor = selectionAnchorURL
        selection = urls
        selectionAnchorURL = extending ? anchor ?? lead : lead
        if let lead { lastVisibleURL = lead }
    }

    @discardableResult
    func handleBrowseEscape(hasPrompt: Bool) -> Bool {
        guard !hasPrompt else { return false }
        if !searchText.isEmpty {
            searchText = ""
            return true
        }
        if showsPreview {
            closeInspector()
            return true
        }
        if !selection.isEmpty {
            clearSelection()
            return true
        }
        return true
    }
    private var back: [URL] = []
    private var forward: [URL] = []
    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }
    var canGoUp: Bool { directory.path != "/" }
    @ObservationIgnored private var active = false
    @ObservationIgnored private var watch: FolderWatch?
    @ObservationIgnored private var scan: Task<Void, Never>?
    @ObservationIgnored private var search: Task<Void, Never>?
    @ObservationIgnored private var refresh: Task<Void, Never>?
    var isWatching: Bool { watch != nil }

    init(directory: URL, id: UUID = UUID()) {
        self.id = id
        self.directory = directory
    }

    func setActive(_ value: Bool) {
        guard active != value else { return }
        active = value
        if value { reload() } else { stop() }
    }

    private func stop() {
        watch = nil
        scan?.cancel()
        scan = nil
        search?.cancel()
        refresh?.cancel()
    }

    func volumeRemoved(_ url: URL) {
        guard directory.path == url.path || directory.path.hasPrefix(url.path + "/") else { return }
        stop()
        rows = []
        snapshot = []
        selection = []
        phase = .offline
    }

    func navigate(to url: URL) {
        guard directory.path != url.path else { reload(); return }
        back.append(directory)
        forward.removeAll()
        move(to: url)
    }
    func goBack() {
        guard let url = back.popLast() else { return }
        forward.append(directory)
        move(to: url)
    }
    func goForward() {
        guard let url = forward.popLast() else { return }
        back.append(directory)
        move(to: url)
    }
    func goUp() { if canGoUp { navigate(to: directory.deletingLastPathComponent()) } }
    private func move(to url: URL) {
        stop()
        directory = url
        selection = []
        snapshot = []
        rows = []
        phase = .idle
        searchText = ""
        reload()
    }

    private func changed(_ folder: URL) {
        guard active, directory == folder, watch != nil else { return }
        refresh?.cancel()
        refresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            if !Task.isCancelled { self?.reload() }
        }
    }

    func reload() {
        guard active else { return }
        scan?.cancel()
        search?.cancel()
        phase = .loading
        let folder = directory
        if watch == nil {
            watch = FolderWatch(url: folder) { [weak self] in
                Task { @MainActor in self?.changed(folder) }
            }
        }
        scan = Task { [weak self] in
            let reader = Task.detached(priority: .userInitiated) { try LocalRow.enumerate(folder) }
            let result = await withTaskCancellationHandler { await reader.result } onCancel: { reader.cancel() }
            guard let self, !Task.isCancelled else { return }
            scan = nil
            switch result {
            case let .success(value):
                snapshot = value
                refilter()
            case let .failure(error):
                watch = nil
                snapshot = []
                rows = []
                selection = []
                let failure = error as NSError
                let posix = failure.domain == NSPOSIXErrorDomain ? failure.code : (failure.userInfo[NSUnderlyingErrorKey] as? NSError)?.code
                if failure.code == NSFileReadNoPermissionError || posix == Int(EACCES) || posix == Int(EPERM) {
                    phase = .denied
                } else if posix == Int(ENXIO) || posix == Int(ENODEV) ||
                            (folder.path.hasPrefix("/Volumes/") && posix == Int(ENOENT)) {
                    phase = .offline
                } else { phase = .failed(error.localizedDescription) }
            }
        }
    }

    private func refilter(debounce: Bool = false) {
        search?.cancel()
        guard active, scan == nil, phase == .loading || phase == .ready else { return }
        let input = snapshot, query = searchText, rule = sort, hidden = showHiddenFiles, mode = filter
        search = Task { [weak self] in
            if debounce { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) {
                LocalRow.sorted(input.filter {
                    (hidden || !$0.isHidden) && (mode == .all || $0.isArchive) &&
                    (query.isEmpty || $0.name.localizedStandardContains(query))
                }, rule: rule)
            }.value
            guard let self, !Task.isCancelled else { return }
            rows = result
            selection.formIntersection(result.map(\.id))
            phase = .ready
        }
    }
}
