import AppKit
import ArchiveKit
import Foundation
import Observation
import UniformTypeIdentifiers

/// One open archive in its own tab: what is shown of it, and everything the
/// person can do with it. The engine is only ever awaited here, never run on
/// the main thread.
///
/// An operation that needs a password is kept, not lost: it runs again on its
/// own once the password arrives.
@MainActor
@Observable
final class DocumentSession: Redacted {
    private(set) var safetySummary: ArchiveSafetySummary?
    private(set) var autoUnlockedLabel: String?
    private(set) var lastExtractionReport: ExtractionReport?
    private(set) var passwordSaveFailed = false

    enum Phase: Equatable {
        case loading
        case ready
        case failed(Failure)
    }

    /// The archive wants a password; `attempts` counts the wrong ones so far.
    struct Lock: Equatable {
        var attempts = 0
    }

    struct Activity: Equatable {
        var label: String
        /// Nil when there is no measure of it.
        var progress: Double?
    }

    enum Purpose: Equatable {
        case open, quickLook, nested, preview
    }

    enum OpenAction: Equatable {
        case enterFolder(Int)
        case openNested(Int)
        case unpackFiles([Int])
        case none
    }

    enum InspectorTab: Hashable {
        case preview, info
    }

    private enum Operation {
        case load(encoding: LegacyEncodingPreference)
        case extract(selection: Set<Int>, target: Target, overrideLimits: Bool, overrides: ExtractionOverrides?)
        case unpack([Int], for: Purpose)
        case verify
        case edit(EditPlan)
    }

    let id = UUID()
    let url: URL
    /// An archive from inside another one, unpacked into a temporary file.
    let originDirectoryURL: URL
    let nestedSource: NestedSource?
    var isNested: Bool { nestedSource != nil }
    private unowned let app: AppModel

    private(set) var phase: Phase = .loading
    private(set) var lock: Lock?
    private(set) var archive: OpenArchive?
    private(set) var tree: EntryTree?
    /// What the list shows: the folder, in the order asked for, or the matches.
    private(set) var rows: [Row] = []
    /// Counted up whenever `rows` is replaced, so the list tells a change from a redraw.
    private(set) var rowsVersion = 0
    /// Nil while browsing, the number of matches while searching.
    private(set) var matches: Int?
    private(set) var isSearchTruncated = false
    private(set) var archiveVersion = 0
    @ObservationIgnored private var dragExport: (version: Int, selection: Set<Int>, session: DragExportSession)?
    private(set) var operationID = UUID()
    private(set) var operationUpdate: OperationUpdate?
    private(set) var activeDestination: URL?
    private(set) var activityStartedAt: ContinuousClock.Instant?
    @ObservationIgnored private var transferMetrics = TransferMetrics()
    private(set) var activity: Activity?
    private(set) var password: SecurePassword?
    private(set) var isEditing = false

    /// Nil is the top level.
    var folder: Int? = nil {
        didSet {
            guard folder != oldValue else { return }
            if !navigating {
                history.back.append(oldValue)
                history.forward.removeAll()
            }
            rebuild()
        }
    }
    var selection: Set<Int> = []
    var sort = AppPreferences.sort {
        didSet {
            guard sort != oldValue else { return }
            AppPreferences.sort = sort
            rebuild()
        }
    }
    var searchText = "" {
        didSet {
            guard searchText != oldValue else { return }
            generation += 1
            listingTask?.cancel()
            searchTask?.cancel()
            let text = searchText
            searchTask = Task { [weak self] in
                if !text.isEmpty {
                    try? await Task.sleep(for: .milliseconds(120))
                    guard !Task.isCancelled else { return }
                }
                self?.rebuild()
            }
        }
    }
    var viewMode: ViewMode = AppPreferences.viewMode {
        didSet {
            guard viewMode != oldValue else { return }
            AppPreferences.viewMode = viewMode
            rebuild()
        }
    }
    var showsPreview = AppPreferences.showPreview {
        didSet { AppPreferences.showPreview = showsPreview }
    }
    var inspectorTab: InspectorTab = .preview
    /// The width of the right preview/info pane.
    var paneWidth: CGFloat = 340

    func showSafetyInspector() {
        inspectorTab = .info
        showsPreview = true
    }

    /// Adjusts the right-hand pane width from a horizontal drag delta (dragging left widens it).
    func resizePane(byDragDelta delta: CGFloat) {
        paneWidth = min(520, max(280, paneWidth - delta))
    }

    /// Resolves double-click, Return, Cmd+Down, and context-menu Open consistently.
    func resolveOpenAction(for ids: [Int]) -> OpenAction {
        guard !ids.isEmpty, let tree else { return .none }
        if ids.count == 1, tree.node(ids[0])?.isDirectory == true {
            return .enterFolder(ids[0])
        }
        let files = ids.filter { tree.node($0)?.isDirectory == false && tree.node($0)?.isSymlink == false }
        guard !files.isEmpty else { return .none }
        if ids.count == 1, files.count == 1,
           ArchiveFileTypes.isArchive(path: tree.node(files[0])?.path ?? ""),
           entry(files[0]) != nil {
            return .openNested(files[0])
        }
        return .unpackFiles(files)
    }

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var listingTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var navigating = false
    @ObservationIgnored private var history: (back: [Int?], forward: [Int?]) = ([], [])
    @ObservationIgnored private var encoding: LegacyEncodingPreference = .automatic
    @ObservationIgnored private var operation: Operation?
    /// Wrong passwords given since the archive was last read.
    @ObservationIgnored private var wrongPasswords = 0
    /// Counted up with every password given; the archive's own count tells
    /// whether it was read with the one given now.
    @ObservationIgnored private var triedBookRevision = 0
    @ObservationIgnored private var triedBookSelection: Set<Int>?
    @ObservationIgnored private var passwordVersion = 0
    @ObservationIgnored private var archivePasswordVersion = 0
    @ObservationIgnored private var afterUnpack: (([URL]) -> Void)?
    /// Files unpacked for a moment, by entry id.
    @ObservationIgnored private var unpacked: [Int: URL] = [:]
    @ObservationIgnored private var unpacking: [Int: Task<URL, Error>] = [:]

    init(source: NestedSource, origin: URL, in app: AppModel) {
        self.url = source.url
        self.nestedSource = source
        self.originDirectoryURL = origin
        self.app = app
        load(encoding: .automatic)
    }

    init(url: URL, in app: AppModel, password: SecurePassword? = nil) {
        self.url = url
        self.nestedSource = nil
        self.originDirectoryURL = url.deletingLastPathComponent()
        self.app = app
        self.password = password
        load(encoding: .automatic)
    }

    var info: ArchiveInfo? { archive?.info }
    var isReady: Bool { phase == .ready }

    /// Files dropped on the list: archives open in tabs, anything else joins
    /// this archive when it can be changed.
    private let dropRouter = DropRouter()
    func planDrop(_ input: DropInput) -> DropPlan {
        if case let .archiveDirectory(sessionID, nodeID) = input.target,
           sessionID != id || (nodeID != nil && tree?.node(nodeID!)?.isDirectory != true) {
            return DropPlan(action: .reject, affectedURLs: input.urls, targetDirectory: nil,
                            feedback: L("这些项目已失效或已处理，请重新拖入"), reason: "stale target", archiveVersion: archiveVersion, extractArchives: false)
        }
        return dropRouter.plan(input, editable: isEditable && !busy, archiveVersion: archiveVersion,
                        directoryName: { if case let .archiveDirectory(_, nodeID) = input.target { return nodeID.flatMap { tree?.node($0)?.name } }; return nil }())
    }
    func drop(_ items: [URL], into directory: Int? = nil, batchID: String = UUID().uuidString, expectedVersion: Int? = nil, modifiers: DropInput.Modifiers? = nil) -> Bool {
        let input = DropInput(batchID: batchID, urls: items, target: .archiveDirectory(sessionID: id, nodeID: directory ?? folder), modifiers: modifiers ?? (NSEvent.modifierFlags.contains(.option) ? .option : []), archiveVersion: expectedVersion)
        guard planDrop(input).action != .reject else { return false }
        let plan = dropRouter.accept(input, editable: isEditable && !busy, archiveVersion: archiveVersion, directoryName: directory.flatMap { tree?.node($0)?.name })
        guard plan.action != .reject else { return false }
        let archives = plan.affectedURLs.filter { !AppModel.isDirectory($0) && ArchiveFileTypes.isArchive($0) }
        let files = plan.affectedURLs.filter { !archives.contains($0) }
        if !archives.isEmpty {
            if plan.extractArchives { app.extractAll(archives) }
            else { app.receive(archives) }
        }
        if !files.isEmpty {
            if isEditable && !busy { add(files, to: plan.targetDirectory) }
            else { app.receive(files) }
        }
        return true
    }

    func chooseFilesToAdd() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.directoryURL = originDirectoryURL
        Task { @MainActor in
            guard panel.runModal() == .OK else { return }
            add(panel.urls, to: folder)
        }
    }
    var name: String { url.lastPathComponent }
    var busy: Bool { activity != nil }
    /// Only a ZIP or 7z on disk, not one nested in another archive, can be changed.
    var isEditable: Bool { archive?.info.isEditable == true && !isNested }
    var canGoBack: Bool { !history.back.isEmpty }
    /// Nothing leaves a locked archive until it is opened.
    private var passwordVerified = false
    var canDragOut: Bool { archive != nil && lock == nil && (info?.needsPassword != true || passwordVerified) }
    var canGoForward: Bool { !history.forward.isEmpty }
    var currentEncoding: LegacyEncodingPreference { encoding }

    // MARK: Loading

    private func load(encoding: LegacyEncodingPreference) {
        self.encoding = encoding
        start(.load(encoding: encoding))
    }

    /// The same archive again, read with another encoding for its names.
    func reopen(encoding: LegacyEncodingPreference) {
        load(encoding: encoding)
    }

    /// Register the read with the same cancellation controls as extraction.
    private func openWithBook(encoding: LegacyEncodingPreference, expected: FileVersion? = nil,
                              selection: Set<Int>? = nil) async throws -> OpenArchive {
        let token = operationID
        activity = Activity(label: L("正在读取…"), progress: nil)
        activityStartedAt = .now
        defer {
            if operationID == token { activity = nil; activityStartedAt = nil }
        }
        triedBookRevision = app.passwordBook.revision
        triedBookSelection = selection
        let (opened, label) = try await app.passwordBook.open(url, engine: app.engine, password: expected == nil ? password : nil,
                                                             encoding: encoding, selection: selection)
        guard operationID == token, !Task.isCancelled else { throw ArchiveError.cancelled }
        if let expected {
            guard expected == opened.info.version else { throw ArchiveError.sourceChanged }
            // A book miss must not discard a working session password (e.g. after deletion).
            if opened.password == nil, passwordVerified, let archive { return archive }
        }
        password = opened.password
        autoUnlockedLabel = label
        return opened
    }

    private func load(_ encoding: LegacyEncodingPreference, saveLabel: String?) async {
        let token = operationID
        phase = .loading
        do {
            let opened = try await openWithBook(encoding: encoding)
            await saveIfRequested(opened, label: saveLabel)
            guard operationID == token, !Task.isCancelled else { return }
            await adopt(opened)
        } catch {
            guard operationID == token, !Task.isCancelled else { return }
            if handle(error) { return }
            phase = .failed(Failure.from(error) ?? Failure(title: L("无法打开"), message: L("发生未知错误。")))
        }
    }

    /// Takes a listing as it is now: after opening, unlocking or an edit.
    #if DEBUG
    @ObservationIgnored var beforeAdoption: (@MainActor (UUID) async -> Void)?
    @ObservationIgnored var adoptionDidFinish: (@MainActor (UUID) -> Void)?
    #endif

    private func adopt(_ opened: OpenArchive, after plan: EditPlan? = nil) async {
        let token = operationID
        #if DEBUG
        defer { adoptionDidFinish?(token) }
        await beforeAdoption?(token)
        #endif
        let entries = opened.info.entries
        // Entry IDs (including implied directory IDs) belong to one listing.
        // Remember selected nodes themselves, never their expanded descendants.
        func updatedPath(_ id: Int) -> String? {
            guard let path = tree?.node(id)?.path else { return nil }
            for case let .rename(item, name) in plan?.operations ?? [] {
                guard let old = tree?.node(item),
                      path == old.path || path.hasPrefix(old.path + "/") else { continue }
                return String(old.path.dropLast(old.name.count)) + name + path.dropFirst(old.path.count)
            }
            return path
        }
        let folderPath = folder.flatMap(updatedPath)
        let paths = Set(selection.compactMap(updatedPath))
        let (built, restoredFolder, restoredSelection, summary) = await Task.detached(priority: .userInitiated) {
            let built = EntryTree(entries: entries)
            let folder = folderPath.flatMap { path in
                built.nodes.firstIndex { $0.isDirectory && $0.path == path }
            }
            let selected = paths.isEmpty ? Set<Int>() : Set(built.nodes.indices.filter { paths.contains(built.nodes[$0].path) })
            return (built, folder, selected, ArchiveSafetySummary(entries: entries))
        }.value
        guard operationID == token, !Task.isCancelled else { return }
        archiveVersion += 1
        for child in unpacking.values { child.cancel() }
        unpacking.removeAll()
        archive = opened
        passwordVerified = opened.password != nil
        safetySummary = summary
        tree = built
        unpacked.removeAll()
        history = ([], [])
        navigating = true
        folder = restoredFolder
        selection = restoredSelection
        navigating = false
        lock = nil
        wrongPasswords = 0
        archivePasswordVersion = passwordVersion
        operation = nil
        phase = .ready
        // Waited for: what comes after, the notice that a change is through and the end of the progress, says so once the list shows it.
        await relist()
    }

    // MARK: The list

    func rebuild() {
        generation += 1
        let current = generation
        guard let tree else {
            rows = []
            matches = nil
            isSearchTruncated = false
            return
        }
        let listing = Listing(tree: tree, folder: folder, rule: sort, query: searchText.trimmingCharacters(in: .whitespacesAndNewlines), gallery: viewMode == .gallery)
        listingTask?.cancel()
        listingTask = Task { [weak self] in
            let made = await listing.made()
            guard let self, self.generation == current else { return }
            self.show(made.rows, made.matches, truncated: made.truncated, visibleIDs: made.visibleIDs)
        }
    }

    /// `rebuild()`, and waited for.
    private func relist() async {
        generation += 1
        let current = generation
        guard let tree else {
            rows = []
            matches = nil
            isSearchTruncated = false
            return
        }
        let listing = Listing(tree: tree, folder: folder, rule: sort, query: searchText.trimmingCharacters(in: .whitespacesAndNewlines), gallery: viewMode == .gallery)
        let made = await listing.made()
        // A newer list was asked for while this one was made: that one is shown.
        guard generation == current else { return }
        show(made.rows, made.matches, truncated: made.truncated, visibleIDs: made.visibleIDs)
    }

    func show(_ rows: [Row], _ matches: Int?, truncated: Bool, visibleIDs: Set<Int>) {
        isSearchTruncated = truncated
        self.rows = rows
        rowsVersion += 1
        self.matches = matches
        if !selection.isEmpty { selection = selection.intersection(visibleIDs) }
    }

    var isSearching: Bool { matches != nil }

    /// Shows what is in `folder`; nil is the archive's top level.
    func enter(_ folder: Int?) {
        searchText = ""
        selection = []
        self.folder = folder
    }

    /// Back to the folder before this one; false when there is none.
    @discardableResult
    func goBack() -> Bool {
        guard let previous = history.back.popLast() else { return false }
        history.forward.append(folder)
        move(to: previous)
        return true
    }

    /// Forward again after going back; false when there is none.
    @discardableResult
    func goForward() -> Bool {
        guard let next = history.forward.popLast() else { return false }
        history.back.append(folder)
        move(to: next)
        return true
    }

    /// One folder up, to the archive's top level included; false when already
    /// there.
    var canGoUp: Bool { !isSearching && folder != nil }

    @discardableResult
    func goUp() -> Bool {
        guard let folder else { return false }
        enter(tree?.parent(of: folder))
        return true
    }

    private func move(to folder: Int?) {
        navigating = true
        enter(folder)
        navigating = false
    }

    /// The stored entry behind an id, when it is one.
    func entry(_ id: Int) -> Entry? {
        guard let info, info.entries.indices.contains(id) else { return nil }
        return info.entries[id]
    }

    func openNested(_ entry: Entry) { app.openNested(entry, from: self) }

    /// The Extract button, to the place the setting names.
    func extract() { app.extract(self, selection: selection) }

    /// The same, after asking where.
    func extractElsewhere() { app.extract(self, selection: selection, askingWhere: true) }

    /// Quick extract directly beside the archive (`⌥⌘E`).
    func extractBesideArchive() { extract(selection: selection, to: .besideArchive) }

    /// Extract a single item via the enhanced directory picker (used by Inspector).
    func extractSingleElsewhere(_ id: Int) { app.extract(self, selection: [id], askingWhere: true) }

    /// Extract current selection (or whole archive) directly into a specific folder.
    func extractToFolder(_ folder: URL) { app.extract(self, selection: selection, toFolder: folder) }

    /// Clear guidance when a user attempts to drag out of a locked archive.
    func notifyLockedDrag() {
        notify("lock.fill", L("请先输入密码解锁压缩包后再拖出"))
    }

    func askRename(_ id: Int) {
        guard let node = tree?.node(id), !node.isImplied else { return }
        app.prompt = .rename(node.name, isDirectory: node.isDirectory) { [weak self] name in self?.rename(id, to: name) }
    }

    func openExternally(_ files: [URL]) {
        var openedAny = false
        for file in files {
            if NSWorkspace.shared.open(file) {
                openedAny = true
            } else {
                notify("exclamationmark.circle", L("没有能打开“%@”的应用", file.lastPathComponent))
            }
        }
        if openedAny, !app.didShowTempOpenHint {
            app.didShowTempOpenHint = true
            app.notify("info.circle", L("已打开临时副本，修改不会写回压缩包"))
        }
    }

    func notify(_ symbol: String, _ text: String) { app.notify(symbol, text) }

    /// The path an item is stored at.
    func path(of id: Int) -> String? { tree?.node(id)?.path }

    /// True for a folder the archive only implied: it has nothing of its own to rename or delete.
    func isImplied(_ id: Int) -> Bool { tree?.node(id)?.isImplied == true }

    /// The stored entries a selection stands for: a folder stands for what is below it.
    func entryIDs(for selection: Set<Int>) -> Set<Int> {
        guard let tree else { return [] }
        var ids = Set<Int>()
        for id in selection {
            guard let node = tree.node(id) else { continue }
            if node.isDirectory {
                ids.formUnion(tree.descendants(of: id))
            } else if !node.isImplied {
                ids.insert(id)
            }
        }
        return ids
    }

    /// What a row hands the Finder when it is dragged out of the list. Nil for
    /// what cannot be written as it is: a link, an entry stored at an unsafe
    /// path, or anything of an archive still waiting for its password.
    func promise(for id: Int) -> NSFilePromiseProvider? {
        if !canDragOut, info?.needsPassword == true {
            lock = Lock(attempts: wrongPasswords)
            operation = .load(encoding: encoding)
        }
        if selection.contains(id), tree?.normalizedSelection(selection).contains(id) != true { return nil }
        guard canDragOut, let archive, let node = tree?.node(id), !node.isUnsafe, !node.isSymlink else { return nil }
        let chosen = Set((selection.contains(id) ? selection : [id]).filter { candidate in
            guard let node = tree?.node(candidate) else { return false }
            return !node.isUnsafe && !node.isSymlink
        })
        if dragExport?.version != archiveVersion || dragExport?.selection != chosen {
            endDrag()
            dragExport = (archiveVersion, chosen, DragExportSession(archive: archive, selection: entryIDs(for: chosen), promises: tree?.normalizedSelection(chosen) ?? [], source: nestedSource))
        }
        if let export = dragExport?.session, !app.dragExports.contains(where: { $0.id == export.id }) {
            app.trackDragExport(export, title: name, isEstimated: info?.format == .sevenZip)
        }
        let promise = EntryPromise(
            archive: archive, ids: entryIDs(for: [id]), name: node.name, folder: node.isDirectory, path: node.path, nodeID: id, exportSession: dragExport?.session
        )
        let type: UTType = node.isDirectory ? .folder : (UTType(filenameExtension: node.name.pathExtensionLowercased) ?? .data)
        let provider = NSFilePromiseProvider(fileType: type.identifier, delegate: promise)
        // The provider holds its delegate weakly. This is what keeps it until the drop is over.
        provider.userInfo = promise
        return provider
    }

    func endDrag(cancelled: Bool = false) {
        if let export = dragExport?.session { Task { await export.endDrag(cancelled: cancelled) } }
        dragExport = nil
    }

    // MARK: Operations

    private func start(_ next: Operation, afterUnpack: (([URL]) -> Void)? = nil) {
        self.afterUnpack = afterUnpack
        operation = next
        run()
    }

    private func run(saveLabel: String? = nil) {
        guard let operation else { return }
        task?.cancel()
        operationID = UUID()
        activity = nil
        activeDestination = nil
        activityStartedAt = nil
        isEditing = false
        transferMetrics = TransferMetrics()
        operationUpdate = nil
        let token = operationID
        task = Task { [self] in
            guard operationID == token, !Task.isCancelled else { return }
            defer { if operationID == token { task = nil } }
            let targets = info?.needsPassword == true ? passwordTargets(for: operation) : nil
            // A saved password can arrive after listing, or belong to a different member.
            if !Self.reads(operation), let current = archive, current.info.needsPassword,
               shouldTryBook(for: targets, in: current.info) {
                do {
                    let opened = try await openWithBook(encoding: encoding, expected: current.info.version, selection: targets)
                    guard operationID == token, !Task.isCancelled else { return }
                    archive = opened
                    passwordVerified = password != nil
                    archivePasswordVersion = passwordVersion
                } catch {
                    handle(error)
                    return
                }
            }
            // An archive whose listing needed no password was read without one:
            // before anything is taken out of it, it is read again with the password.
            if let password, let current = archive, archivePasswordVersion != passwordVersion, !Self.reads(operation) {
                do {
                    let reopened = try await current.reopened(password: password)
                    guard operationID == token, !Task.isCancelled else { return }
                    guard reopened.info.version == current.info.version else { throw ArchiveError.sourceChanged }
                    try await reopened.validatePassword(selection: targets)
                    guard operationID == token, !Task.isCancelled else { return }
                    await saveIfRequested(reopened, label: saveLabel)
                    guard operationID == token, !Task.isCancelled else { return }
                    archive = reopened
                    passwordVerified = true
                    archivePasswordVersion = passwordVersion
                } catch {
                    handle(error)
                    return
                }
            }
            switch operation {
            case let .load(encoding):
                await load(encoding, saveLabel: saveLabel)
            case let .extract(selection, target, overrideLimits, overrides):
                await extract(selection, to: target, overrideLimits: overrideLimits, overrides: overrides)
            case let .unpack(ids, purpose):
                await unpack(ids, for: purpose)
            case .verify:
                await verify()
            case let .edit(plan):
                await apply(plan)
            }
        }
    }

    private func passwordTargets(for operation: Operation) -> Set<Int>? {
        switch operation {
        case let .unpack(ids, _): Set(ids)
        case let .extract(selection, _, _, _) where !selection.isEmpty: entryIDs(for: selection)
        default: nil
        }
    }

    private func shouldTryBook(for targets: Set<Int>?, in info: ArchiveInfo) -> Bool {
        if password == nil, triedBookRevision != app.passwordBook.revision { return true }
        guard info.format == .zip, info.encryptedCount > 1, targets != triedBookSelection else { return false }
        return password == nil || (targets != nil && autoUnlockedLabel != nil)
    }

    /// Whether an operation reads the archive itself, and so brings the password.
    private static func reads(_ operation: Operation) -> Bool {
        if case .load = operation { return true }
        return false
    }

    func cancel() {
        if phase == .loading {
            lock = nil
            phase = archive == nil ? .failed(Failure(title: L("已取消"), message: name)) : .ready
        }
        if activity != nil { app.notify("xmark.circle", L("已取消")) }
        stopOperation()
    }

    private func stopOperation() {
        afterUnpack = nil
        operationID = UUID()
        task?.cancel()
        task = nil
        operation = nil
        activity = nil
        activeDestination = nil
        activityStartedAt = nil
        isEditing = false
    }

    func close() {
        stopOperation()
        archive = nil
        password = nil
        passwordVerified = false
        autoUnlockedLabel = nil
        lock = nil
        generation += 1
        archiveVersion += 1
        searchTask?.cancel()
        listingTask?.cancel()
        let children = Array(unpacking.values)
        for child in children { child.cancel() }
        unpacking.removeAll()
        unpacked.removeAll()
        endDrag()
        let root = Scratch.root.appendingPathComponent("session-\(id.uuidString)")
        Task {
            for child in children { _ = try? await child.value }
            try? FileManager.default.removeItem(at: root)
        }
    }

    /// What went wrong, said in words. True when the answer is a password.
    @discardableResult
    private func handle(_ error: Error) -> Bool {
        guard !Task.isCancelled else { return false }
        switch error as? ArchiveError {
        case .passwordRequired, .wrongPassword:
            autoUnlockedLabel = nil
            passwordVerified = false
            password = nil
            if case ArchiveError.wrongPassword = error { wrongPasswords += 1 }
            lock = Lock(attempts: wrongPasswords)
            return true
        default:
            break
        }
        guard let failure = Failure.from(error) else { return false }
        let token = operationID
        app.show(failure) { [weak self] recovery in
            // A queued prompt must never grant an override to a newer extraction.
            guard let self, self.operationID == token, recovery == .overrideLimits else { return }
            if case let .extract(selection, target, _, overrides) = self.operation {
                self.start(.extract(selection: selection, target: target, overrideLimits: true, overrides: overrides))
            }
        }
        return false
    }

    /// The answer to the lock. A wrong one is told apart by the archive.
    func unlock(with text: String) { unlock(password: text) }

    func unlock(password text: String, saveToPasswordBook: Bool = false, label: String = "") {
        guard !text.isEmpty, lock != nil else { return }
        passwordSaveFailed = false
        autoUnlockedLabel = nil
        passwordVerified = false
        password = SecurePassword(text)
        passwordVersion += 1
        lock = nil
        run(saveLabel: saveToPasswordBook ? label : nil)
    }

    private func saveIfRequested(_ opened: OpenArchive, label: String?) async {
        guard let label, let password = opened.password, opened.info.needsPassword else { return }
        do { try await app.passwordBook.saveVerified(password, label: label) }
        catch { if !Task.isCancelled { passwordSaveFailed = true } }
    }

    /// Gives up waiting for a password.
    func dismissLock() {
        afterUnpack = nil
        lock = nil
        wrongPasswords = 0
        operation = nil
        if phase == .loading { phase = .failed(Failure(title: L("需要密码"), message: L("这个压缩包没有密码就打不开。"))) }
    }

    private var progress: ProgressHandler {
        let token = operationID
        return { [weak self] update in
            Task { @MainActor in
                guard let self, self.operationID == token, var activity = self.activity else { return }
                self.operationUpdate = self.transferMetrics.update(update, operationID: token, isEstimated: self.info?.format == .sevenZip)
                if let done = activity.progress, abs(done - update.fraction) < 0.004 { return }
                activity.progress = update.fraction
                self.activity = activity
            }
        }
    }

    // MARK: Extracting

    func extract(selection: Set<Int> = [], to target: Target, overrides: ExtractionOverrides? = nil) {
        start(.extract(selection: selection, target: target, overrideLimits: false, overrides: overrides))
    }

    private func extract(_ selection: Set<Int>, to target: Target, overrideLimits: Bool, overrides: ExtractionOverrides?) async {
        guard let archive else { return }
        let whole = selection.isEmpty
        activityStartedAt = .now
        switch target {
        case .besideArchive:
            activeDestination = originDirectoryURL
        case let .folder(dest):
            if case let .alwaysCreate(raw)? = overrides?.folderPolicy, let name = ContainingFolderPolicy.validName(raw) {
                activeDestination = dest.appendingPathComponent(name, isDirectory: true)
            } else {
                activeDestination = dest
            }
        case let .newFolder(dest):
            activeDestination = dest
        }
        activity = Activity(label: whole ? L("正在解压…") : L("正在解压选中的项目…"), progress: 0)
        let token = operationID
        defer {
            if operationID == token {
                activity = nil
                activeDestination = nil
                activityStartedAt = nil
            }
        }
        var options = AppPreferences.extractionOptions
        lastExtractionReport = nil
        if let skip = overrides?.skipSystemJunk { options.skipSystemJunk = skip }
        options.originDirectoryURL = originDirectoryURL
        if let folderPolicy = overrides?.folderPolicy { options.folderPolicy = folderPolicy }
        if let conflictPolicy = overrides?.conflictPolicy { options.conflictPolicy = conflictPolicy }
        options.overrideLimits = overrideLimits
        let ids = entryIDs(for: selection)
        guard whole || !ids.isEmpty else { return }
        let destination: ExtractionDestination
        switch target {
        case .besideArchive: destination = .besideArchive
        case let .folder(url): destination = .into(url)
        case let .newFolder(url): destination = .folder(url)
        }
        do {
            let outcome = try await archive.extract(
                to: destination, selection: whole ? ExtractSelection.all : .entries(ids), options: options, progress: progress
            )
            guard operationID == token, !Task.isCancelled else { return }
            lastExtractionReport = outcome.report
            app.extracted(outcome, revealOverride: overrides?.revealAfterExtraction)
        } catch ArchiveError.cancelled {
            guard operationID == token, !Task.isCancelled else { return }
            app.notify("xmark.circle", L("已取消解压"))
        } catch {
            handle(error)
        }
    }

    // MARK: Unpacking for a moment

    // One accepted ZIP password does not guarantee access to another member.
    private var needsResumableUnpack: Bool {
        guard let info, info.needsPassword else { return false }
        return !passwordVerified || (info.format == .zip && info.encryptedCount > 1)
    }

    /// Unpacks entries into the scratch folder and hands the files to `use`.
    func unpack(_ ids: [Int], for purpose: Purpose, then use: @escaping ([URL]) -> Void) {
        if needsResumableUnpack {
            guard lock == nil else { return }
            if task != nil, let operation {
                guard case .unpack(_, .preview) = operation else { return }
            }
            start(.unpack(ids, for: purpose), afterUnpack: use)
            return
        }
        let version = archiveVersion
        Task { [weak self] in
            guard let self, version == archiveVersion else { return }
            do {
                var files: [URL] = []
                for id in ids {
                    files.append(try await scratchFile(for: id))
                    guard version == archiveVersion else { return }
                }
                use(files)
            } catch {
                if version == archiveVersion { handle(error) }
            }
        }
    }

    private func unpack(_ ids: [Int], for purpose: Purpose) async {
        guard archive != nil else { return }
        activityStartedAt = .now
        activity = Activity(
            label: purpose == .quickLook ? L("正在准备预览…") : L("正在取出项目…"), progress: ids.count > 1 ? 0 : nil
        )
        let token = operationID
        defer { if operationID == token { activity = nil; activityStartedAt = nil } }
        var files: [URL] = []
        do {
            for id in ids {
                files.append(try await scratchFile(for: id))
            }
            guard operationID == token, !Task.isCancelled else { return }
            afterUnpack?(files)
        } catch {
            handle(error)
        }
        if operationID == token, lock == nil { afterUnpack = nil }
    }

    /// The entry as a file on disk, unpacked once. Safe to ask for from
    /// anywhere; it never interrupts the session's own operation.
    func scratchFile(for id: Int) async throws -> URL {
        guard let archive, archive.info.entries.indices.contains(id) else { throw ArchiveError.corrupted("entry is gone") }
        if let file = unpacked[id], FileManager.default.fileExists(atPath: file.path) { return file }
        if let running = unpacking[id] { return try await running.value }
        let entry = archive.info.entries[id]
        let version = archiveVersion
        let group = "session-\(self.id.uuidString)/v\(version)"
        let task = Task { [weak self] () throws -> URL in
            guard let self, self.archiveVersion == version else { throw ArchiveError.cancelled }
            let file = Scratch.file("\(id)-\(entry.name.replacingOccurrences(of: "/", with: "_"))", under: group)
            try? FileManager.default.removeItem(at: file)
            try await ScratchWork.run { try await archive.write(entry, to: file) }
            return file
        }
        unpacking[id] = task
        defer { if archiveVersion == version { unpacking[id] = nil } }
        let file = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try Task.checkCancellation()
        guard archiveVersion == version else { throw ArchiveError.cancelled }
        unpacked[id] = file
        return file
    }

    /// For a preview: the file if it is there, otherwise a request for it.
    func previewFile(for id: Int, onReady: @escaping @MainActor (URL) -> Void) async {
        guard let node = tree?.node(id), !node.isDirectory, !node.isSymlink, !node.isUnsafe else { return }
        if let file = unpacked[id], FileManager.default.fileExists(atPath: file.path) {
            onReady(file)
            return
        }
        if needsResumableUnpack {
            let version = archiveVersion
            let requestedSelection = selection
            let previous = operationID
            unpack([id], for: .preview) { [weak self] files in
                guard let self, archiveVersion == version, selection == requestedSelection,
                      let file = files.first else { return }
                onReady(file)
            }
            if previous != operationID { await task?.value }
            return
        }
        do {
            onReady(try await scratchFile(for: id))
        } catch {
            handle(error)
        }
    }

    // MARK: Verifying

    func verify() { start(.verify) }

    private func verify() async {
        guard let archive else { return }
        activityStartedAt = .now
        activity = Activity(label: L("正在校验…"), progress: 0)
        let token = operationID
        defer { if operationID == token { activity = nil; activityStartedAt = nil } }
        do {
            let problems = try await archive.verify(progress: progress)
            guard operationID == token, !Task.isCancelled else { return }
            if problems.isEmpty {
                app.notify("checkmark.seal.fill", L("校验通过，所有项目完好"))
            } else {
                app.show(Failure(
                    title: L("%lld 个项目已损坏", problems.count),
                    message: L("其余项目完好。压缩包可能在下载或拷贝时出了问题。"),
                    severity: .warning, details: problems.prefix(20).map { Failure.problem(path: $0.path, reason: $0.reason) }
                ))
            }
        } catch {
            handle(error)
        }
    }

    // MARK: Changing the archive

    func delete(_ ids: [Int]) {
        let doomed = entryIDs(for: Set(ids))
        guard !doomed.isEmpty, info != nil else { return }
        let names = ids.prefix(3).map { tree?.node($0)?.name ?? "" } + (ids.count > 3 ? [L("以及另外 %lld 个", ids.count - 3)] : [])
        app.prompt = .delete(names, totalCount: doomed.count) { [weak self] in self?.start(.edit(EditPlan([.delete(doomed)]))) }
    }

    func rename(_ id: Int, to name: String) {
        guard let node = tree?.node(id), !node.isImplied else { return }
        guard let name = EditOperation.renameComponent(name) else {
            handle(ArchiveError.editRejected("invalid name"))
            return
        }
        start(.edit(EditPlan([.rename(id: id, to: name)])))
    }

    /// Puts files and folders inside `folder` (nil is the top level).
    func add(_ urls: [URL], to folder: Int?) {
        let path = folder.flatMap { tree?.node($0)?.path } ?? ""
        start(.edit(EditPlan([.add(urls, to: path)])))
    }

    private func apply(_ plan: EditPlan) async {
        guard let archive else { return }
        isEditing = true
        activityStartedAt = .now
        activity = Activity(label: L("正在修改压缩包…"), progress: nil)
        let token = operationID
        defer {
            if operationID == token { activity = nil; activityStartedAt = nil; isEditing = false }
        }
        do {
            let edited = try await archive.apply(plan)
            guard operationID == token, !Task.isCancelled else { return }
            await adopt(edited, after: plan)
            guard operationID == token, !Task.isCancelled else { return }
            app.notify("checkmark.circle.fill", L("压缩包已更新"))
        } catch {
            guard operationID == token, !Task.isCancelled else { return }
            handle(error)
            if error as? ArchiveError == .sourceChanged {
                selection = []
                folder = nil
                load(encoding: encoding)
            }
        }
    }
}

/// A private link survives deletion of the parent preview. Outstanding file
/// promises share ownership even after their tab is closed.
final class NestedSource: Sendable {
    let url: URL

    init(file: URL, name: String) throws {
        url = Scratch.file(name, under: "nested-\(UUID().uuidString)")
        do { try FileManager.default.linkItem(at: file, to: url) }
        catch {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
}

/// What the list is asked for, once: the folder in the rule's order, or the
/// matches of a search.
private struct Listing {
    let tree: EntryTree
    let folder: Int?
    let rule: SortRule
    let query: String
    let gallery: Bool

    func made() async -> (rows: [Row], matches: Int?, truncated: Bool, visibleIDs: Set<Int>) {
        let worker = Task.detached(priority: .userInitiated) {
            let result = tree.searchResult(query)
            let ids = query.isEmpty ? tree.children(of: folder) : result.ids
            let rows = tree.rows(tree.sorted(gallery ? ids.filter(tree.isGalleryItem) : ids, by: rule))
            return (rows: rows, matches: query.isEmpty ? nil : result.totalMatches, truncated: !query.isEmpty && result.isTruncated, visibleIDs: Set(rows.map(\.id)))
        }
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }
}
