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

    enum PreviewState: Equatable {
        case idle, loading, waitingForUnlock, failed, cancelled, ready(URL)
    }

    private(set) var previewState: PreviewState = .idle
    @ObservationIgnored private var previewRequest = UUID()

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
        case extract(scope: ExtractionScope, target: Target, overrideLimits: Bool, overrides: ExtractionOverrides?)
        case unpack([Int], for: Purpose)
        case verify
        case edit(EditPlan)
        case rebuildProtection(ProtectionRequest, saveLabel: String?)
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
    private(set) var hideSystemJunkInBrowser = AppPreferences.hideSystemJunkInBrowser
    private(set) var hiddenSystemJunkCount = 0
    private(set) var selectionAnchorID: Int?
    var lastVisibleID: Int?
    private var selectionWasFiltered = false
    var selection: Set<Int> = [] {
        didSet {
            selectionWasFiltered = false
            if selection.count <= 1 { selectionAnchorID = selection.first }
        }
    }

    func select(_ id: Int, modifiers: NSEvent.ModifierFlags = []) {
        guard let end = rows.firstIndex(where: { $0.id == id }) else { return }
        if modifiers.contains(.shift), let anchor = selectionAnchorID,
           let start = rows.firstIndex(where: { $0.id == anchor }) {
            let range = Set(rows[min(start, end)...max(start, end)].map(\.id))
            selection = modifiers.contains(.command) ? selection.union(range) : range
            selectionAnchorID = anchor
        } else {
            selection = modifiers.contains(.command) ? selection.symmetricDifference([id]) : [id]
            selectionAnchorID = id
        }
        lastVisibleID = id
    }

    func selectAll() {
        selection = Set(rows.map(\.id))
        selectionAnchorID = rows.first?.id
    }

    func clearSelection() {
        selection = []
        selectionWasFiltered = false
        selectionAnchorID = nil
    }

    func syncTableSelection(_ ids: Set<Int>, lead: Int?, extending: Bool) {
        let anchor = selectionAnchorID
        selection = ids
        selectionAnchorID = extending ? anchor ?? lead : lead
        if let lead { lastVisibleID = lead }
    }

    func refreshBrowserPreferences() {
        let hide = AppPreferences.hideSystemJunkInBrowser
        guard hide != hideSystemJunkInBrowser else { return }
        hideSystemJunkInBrowser = hide
        if hide, let folder, tree?.systemJunk.contains(folder) == true { self.folder = nil }
        else { rebuild() }
    }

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
        }
    }
    var showsPreview = AppPreferences.showPreview {
        didSet { AppPreferences.showPreview = showsPreview }
    }
    var inspectorTab: InspectorTab = .preview
    /// The width of the right preview/info pane.
    var paneWidth: CGFloat = 340

    var isRiskPopoverPresented = false

    func toggleInspector() { showsPreview.toggle() }
    func closeInspector() { showsPreview = false }

    /// Unified unmodified-Escape priority shared by List and Icon Grid browse controls:
    /// 1. Pass through when a modal sheet (`app.prompt`) or password lock (`lock`) is active.
    /// 2. Dismiss active risk popover (`isRiskPopoverPresented`).
    /// 3. Clear active search query (`isSearching` or non-empty `searchText`).
    /// 4. Close the inspector (`showsPreview`) while preserving current selection.
    /// 5. Explicitly clear selection (`clearSelection()`).
    @discardableResult
    func handleBrowseEscape() -> Bool {
        guard app.prompt == nil, lock == nil else { return false }
        if isRiskPopoverPresented {
            isRiskPopoverPresented = false
            return true
        }
        if isSearching || !searchText.isEmpty {
            searchText = ""
            return true
        }
        if showsPreview {
            closeInspector()
            return true
        }
        if !selection.isEmpty || selectionWasFiltered {
            clearSelection()
            return true
        }
        return true
    }

    var selectedSize: UInt64 {
        guard let tree else { return 0 }
        return tree.normalizedSelection(selection).reduce(0) { $0 &+ tree.nodes[$1].size }
    }

    func canPreview(_ id: Int) -> Bool { entry(id)?.isRegularFile == true }

    /// Strict extractability check: unsafe paths, external symlinks, and any symlink
    /// (including unread targets) cannot be extracted; folders require at least one
    /// extractable descendant (or a real empty directory).
    func canExtractNode(_ id: Int) -> Bool {
        guard let tree, let node = tree.node(id) else { return false }
        if node.isUnsafe || node.isExternalSymlink || node.isSymlink { return false }
        if node.isDirectory {
            let descendants = tree.descendants(of: id).filter { $0 != id }
            if descendants.isEmpty { return !node.isImplied }
            return descendants.contains { childID in
                guard let child = tree.node(childID) else { return false }
                return !child.isUnsafe && !child.isExternalSymlink && !child.isSymlink
            }
        }
        return true
    }

    func hasExtractableItems(in ids: Set<Int>) -> Bool {
        guard canOperate else { return false }
        return ids.contains { canExtractNode($0) }
    }

    var canExtractCurrentScope: Bool {
        switch extractionScope {
        case .all:
            return canOperate
        case let .selected(ids):
            return !ids.isEmpty && hasExtractableItems(in: ids)
        }
    }

    func canDelete(_ ids: [Int]) -> Bool {
        canEdit && !ids.isEmpty && ids.allSatisfy { tree?.node($0)?.isUnsafe == false }
    }

    func canRename(_ id: Int) -> Bool { canDelete([id]) && !isImplied(id) }

    func openItems(_ ids: [Int]) {
        switch resolveOpenAction(for: ids) {
        case let .enterFolder(id): enter(id)
        case let .openNested(id):
            if let entry = entry(id) { openNested(entry) }
        case let .unpackFiles(files):
            unpack(files, for: .open) { [weak self] in self?.openExternally($0) }
        case .none: break
        }
    }

    func quickLook(_ ids: [Int]) {
        let files = ids.filter { canPreview($0) }
        guard !files.isEmpty else { return }
        unpack(files, for: .quickLook) { QuickLookPanel.shared.show($0) }
    }

    /// Adjusts the right-hand pane width from a horizontal drag delta (dragging left widens it).
    func resizePane(byDragDelta delta: CGFloat) {
        paneWidth = min(520, max(280, paneWidth - delta))
    }

    /// Resolves double-click, Return, Cmd+Down, and context-menu Open consistently.
    func resolveOpenAction(for ids: [Int]) -> OpenAction {
        guard !ids.isEmpty, let tree else { return .none }
        if ids.count == 1, tree.node(ids[0])?.isDirectory == true, tree.node(ids[0])?.isUnsafe == false {
            return .enterFolder(ids[0])
        }
        let files = ids.filter { canPreview($0) }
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
        guard canOperate else {
            return DropPlan(action: .reject, affectedURLs: input.urls, targetDirectory: nil,
                            feedback: L("请稍后再试。"), reason: "busy", archiveVersion: archiveVersion, extractArchives: false)
        }
        if case let .archiveDirectory(sessionID, nodeID) = input.target,
           sessionID != id || (nodeID != nil && tree?.node(nodeID!)?.isDirectory != true) {
            return DropPlan(action: .reject, affectedURLs: input.urls, targetDirectory: nil,
                            feedback: L("这些项目已失效或已处理，请重新拖入"), reason: "stale target", archiveVersion: archiveVersion, extractArchives: false)
        }
        return dropRouter.plan(input, editable: isEditable, archiveVersion: archiveVersion,
                        directoryName: { if case let .archiveDirectory(_, nodeID) = input.target { return nodeID.flatMap { tree?.node($0)?.name } }; return nil }())
    }
    func drop(_ items: [URL], into directory: Int? = nil, batchID: String = UUID().uuidString, expectedVersion: Int? = nil, modifiers: DropInput.Modifiers? = nil) -> Bool {
        let input = DropInput(batchID: batchID, urls: items, target: .archiveDirectory(sessionID: id, nodeID: directory ?? folder), modifiers: modifiers ?? (NSEvent.modifierFlags.contains(.option) ? .option : []), archiveVersion: expectedVersion)
        guard planDrop(input).action != .reject else { return false }
        let plan = dropRouter.accept(input, editable: isEditable, archiveVersion: archiveVersion, directoryName: directory.flatMap { tree?.node($0)?.name })
        guard plan.action != .reject else { return false }
        let files = plan.files
        if plan.extractArchives {
            app.extractAll(plan.archives)
        } else {
            for archive in plan.archives { app.open(archive) }
        }
        if !files.isEmpty {
            if isEditable { add(files, to: plan.targetDirectory) }
            else { app.receive(files) }
        }
        return true
    }

    func chooseFilesToAdd(to directory: Int? = nil) {
        guard canEdit else { return }
        let targetDirectory = directory ?? folder
        let target = snapshot(targetDirectory.map { [$0] } ?? [])
        let panel = NSOpenPanel()
        panel.appearance = NSApp.appearance
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.directoryURL = originDirectoryURL
        Task { @MainActor in
            guard panel.runModal() == .OK else { return }
            guard validate(target) else { return }
            add(panel.urls, to: targetDirectory)
        }
    }
    var name: String { url.lastPathComponent }
    var busy: Bool { activity != nil }
    var canOperate: Bool { isReady && archive != nil && !busy && lock == nil }
    var canEdit: Bool { canOperate && isEditable }
    var protectsClose: Bool {
        if isVerifyingPassword { return true }
        guard busy else { return false }
        switch operation {
        case .extract, .edit, .rebuildProtection: return true
        default: return false
        }
    }

    struct TargetSnapshot {
        let sessionID: UUID
        let archiveVersion: Int
        let ids: Set<Int>
        let wasSelection: Bool
    }

    func snapshot(_ ids: Set<Int>) -> TargetSnapshot {
        TargetSnapshot(sessionID: id, archiveVersion: archiveVersion, ids: ids, wasSelection: !ids.isEmpty && ids == selection)
    }

    private func requestReselection() {
        notify("exclamationmark.circle", L("项目已变更，请重新选择。"))
    }

    func validate(_ target: TargetSnapshot) -> Bool {
        guard target.sessionID == id, target.archiveVersion == archiveVersion, canOperate,
              !target.wasSelection || selection == target.ids,
              target.ids.allSatisfy({ tree?.contains($0) == true }) else {
            requestReselection()
            return false
        }
        return true
    }

    func validate(_ scope: ExtractionScope) -> Bool {
        guard canOperate else { return false }
        if case let .selected(ids) = scope {
            guard let tree, !ids.isEmpty, ids.allSatisfy(tree.contains),
                  !hideSystemJunkInBrowser || ids.isDisjoint(with: tree.systemJunk) else {
                requestReselection()
                return false
            }
        }
        return true
    }

    /// Only a ZIP or 7z on disk, not one nested in another archive, can be changed.
    var isEditable: Bool { archive?.info.isEditable == true && !isNested }
    var canGoBack: Bool { !history.back.isEmpty }
    /// Nothing leaves a locked archive until it is opened.
    private var passwordVerified = false
    var canDragOut: Bool { !isEditing && archive != nil && lock == nil && (info?.needsPassword != true || passwordVerified) }
    var canGoForward: Bool { !history.forward.isEmpty }
    var currentEncoding: LegacyEncodingPreference { encoding }

    // MARK: Loading

    private func load(encoding: LegacyEncodingPreference) {
        self.encoding = encoding
        start(.load(encoding: encoding))
    }

    /// The same archive again, read with another encoding for its names.
    func reopen(encoding: LegacyEncodingPreference) {
        guard lock == nil, !isVerifyingPassword else { return }
        if busy {
            guard case .load = operation else { return }
            stopOperation()
        }
        load(encoding: encoding)
    }

    /// Register the read with the same cancellation controls as extraction.
    private func openWithBook(encoding: LegacyEncodingPreference, expected: FileVersion? = nil,
                              selection: Set<Int>? = nil) async throws -> OpenArchive {
        let token = operationID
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

    private func adopt(_ opened: OpenArchive, after plan: EditPlan? = nil,
                       verifying proof: PasswordVerification? = nil) async {
        let token = operationID
        #if DEBUG
        defer { adoptionDidFinish?(token) }
        await beforeAdoption?(token)
        #endif
        if let proof, (try? checkVerification(proof)) == nil { return }
        let entries = opened.info.entries
        // Edits can renumber entries and rename a selected folder or its ancestor.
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
        let oldTree = tree, previous = selection
        let sameVersion = info?.version == opened.info.version
        let paths = plan == nil ? [] : Set(previous.compactMap(updatedPath))
        let (built, restoredFolder, restoredSelection, summary) = await Task.detached(priority: .userInitiated) {
            let safety = ArchiveSafetySummary(archive: opened)
            let built = EntryTree(entries: entries, safety: safety)
            let folder = folderPath.flatMap { path in
                built.nodes.firstIndex { $0.isDirectory && $0.path == path }
            }
            func restoreSelection() -> Set<Int> {
                guard let oldTree, !previous.isEmpty else { return [] }
                if sameVersion {
                    // ArchiveKit guarantees stable member ordinals for one FileVersion.
                    // A different decoding can still regroup a directory's members.
                    guard oldTree.entryCount == built.entryCount else { return [] }
                    for id in previous {
                        guard let old = oldTree.node(id), let new = built.node(id),
                              old.isDirectory == new.isDirectory, old.isImplied == new.isImplied else { return [] }
                        if old.isDirectory, oldTree.descendants(of: id) != built.descendants(of: id) { return [] }
                    }
                    return previous
                }
                // Only our own edits have a known path mapping. Require a unique
                // match on both sides, even if one of two duplicates was deleted.
                guard paths.count == previous.count else { return [] }
                let originals = Set(previous.compactMap { oldTree.node($0)?.path })
                guard originals.count == previous.count,
                      oldTree.nodes.count(where: { originals.contains($0.path) }) == previous.count else { return [] }
                var remaining = paths
                var selected = Set<Int>()
                for id in built.nodes.indices where paths.contains(built.nodes[id].path) {
                    guard remaining.remove(built.nodes[id].path) != nil else { return [] }
                    selected.insert(id)
                }
                return remaining.isEmpty ? selected : []
            }
            return (built, folder, restoreSelection(), safety)
        }.value
        guard operationID == token, !Task.isCancelled else { return }
        if let proof, (try? checkVerification(proof)) == nil { return }
        archiveVersion += 1
        isRiskPopoverPresented = false
        previewRequest = UUID()
        previewState = .idle
        selectionAnchorID = nil
        lastVisibleID = nil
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
        // An internal empty selection must not turn a restricted scope into .all.
        let restricted = extractionScope != .all
        selection = selection == previous ? restoredSelection : []
        selectionWasFiltered = restricted && selection.isEmpty
        navigating = false
        lock = nil
        wrongPasswords = 0
        archivePasswordVersion = passwordVersion
        if proof != nil {
            // A local unlock commits the password and its tree in one actor turn.
            adoptCredential(opened, label: nil)
            operation = nil
            phase = .ready
            rebuild()
            return
        }
        // Waited for: what comes after, the notice that a change is through and the end of the progress, says so once the list shows it.
        await relist()
        guard operationID == token, !Task.isCancelled else { return }
        phase = .ready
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
        let listing = Listing(tree: tree, folder: folder, rule: sort, query: searchText.trimmingCharacters(in: .whitespacesAndNewlines), hideJunk: hideSystemJunkInBrowser)
        listingTask?.cancel()
        listingTask = Task { [weak self] in
            let made = await listing.made()
            guard let self, self.generation == current else { return }
            self.show(made.rows, made.matches, truncated: made.truncated, visibleIDs: made.visibleIDs, hidden: made.hidden)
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
        let listing = Listing(tree: tree, folder: folder, rule: sort, query: searchText.trimmingCharacters(in: .whitespacesAndNewlines), hideJunk: hideSystemJunkInBrowser)
        let made = await listing.made()
        // A newer list was asked for while this one was made: that one is shown.
        guard generation == current else { return }
        show(made.rows, made.matches, truncated: made.truncated, visibleIDs: made.visibleIDs, hidden: made.hidden)
    }

    func show(_ rows: [Row], _ matches: Int?, truncated: Bool, visibleIDs: Set<Int>, hidden: Int = 0) {
        hiddenSystemJunkCount = hidden
        isSearchTruncated = truncated
        self.rows = rows
        rowsVersion += 1
        self.matches = matches
        if !selection.isEmpty {
            selection.formIntersection(visibleIDs)
            selectionWasFiltered = selection.isEmpty
        }
        if let anchor = selectionAnchorID, !visibleIDs.contains(anchor) { selectionAnchorID = selection.first }
        if let last = lastVisibleID, !visibleIDs.contains(last) { lastVisibleID = nil }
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

    func openNested(_ entry: Entry) {
        guard self.entry(entry.id) == entry, canPreview(entry.id) else { return }
        app.openNested(entry, from: self)
    }

    var extractionScope: ExtractionScope {
        selection.isEmpty && !selectionWasFiltered ? .all : .selected(selection)
    }

    func extract() { app.extract(self, scope: extractionScope) }
    func extractElsewhere() { app.extract(self, scope: extractionScope, askingWhere: true) }
    func extractBesideArchive() { extract(scope: extractionScope, to: .besideArchive) }
    func extractSingleElsewhere(_ id: Int) { app.extract(self, scope: .selected([id]), askingWhere: true) }
    func extractToFolder(_ folder: URL) { app.extract(self, scope: extractionScope, toFolder: folder) }
    func extractSelectedElsewhere() { app.extract(self, scope: .selected(selection), askingWhere: true) }
    func extractSelectionElsewhere(_ ids: Set<Int>) { app.extract(self, scope: .selected(ids), askingWhere: true) }
    func extractSelectionBesideArchive(_ ids: Set<Int>) { extract(scope: .selected(ids), to: .besideArchive) }

    /// Clear guidance when a user attempts to drag out of a locked archive.
    func notifyLockedDrag() {
        notify("lock.fill", L("请先输入密码解锁压缩包后再拖出"))
    }

    func askRename(_ id: Int) {
        guard app.prompt == nil, canRename(id), let node = tree?.node(id) else { return }
        let target = snapshot([id])
        app.prompt = .rename(node.name, isDirectory: node.isDirectory) { [weak self] name in
            guard let self, validate(target) else { return }
            rename(id, to: name)
        }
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
        if canOperate, !canDragOut, info?.needsPassword == true {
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
        guard !busy, lock == nil, Self.reads(next) || canOperate else { return }
        self.afterUnpack = afterUnpack
        operation = next
        run()
    }

    private func run(saveLabel: String? = nil) {
        guard let operation else { return }
        operationID = UUID()
        activeDestination = nil
        activityStartedAt = .now
        let label: String
        switch operation {
        case .load: label = L("正在读取…")
        case .rebuildProtection: label = L("正在检查压缩包…")
        case .edit: label = L("正在修改压缩包…")
        case .verify: label = L("正在校验…")
        case .extract: label = L("正在解压…")
        case .unpack: label = L("正在准备预览…")
        }
        activity = Activity(label: label)
        if case .edit = operation { isEditing = true }
        if case .rebuildProtection = operation { isEditing = true }
        transferMetrics = TransferMetrics()
        operationUpdate = nil
        let token = operationID
        task = Task { [self] in
            defer {
                if operationID == token {
                    task = nil
                    activity = nil
                    activityStartedAt = nil
                    isEditing = false
                    if case .rebuildProtection = operation, lock == nil { self.operation = nil }
                    activeDestination = nil
                    if case .unpack(_, .preview) = operation, previewState == .loading {
                        previewState = lock == nil ? .failed : .waitingForUnlock
                    }
                }
            }
            guard operationID == token, !Task.isCancelled else { return }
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
            case let .rebuildProtection(request, label):
                await rebuild(request, saveLabel: label)
            case let .edit(plan):
                await apply(plan)
            }
        }
    }

    private func passwordTargets(for operation: Operation) -> Set<Int>? {
        switch operation {
        case let .unpack(ids, _): Set(ids)
        case let .extract(.selected(ids), _, _, _): entryIDs(for: ids)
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
        if isVerifyingPassword { cancelPasswordVerification(); return }
        lock = nil
        if case .unpack(_, .preview) = operation { previewState = .cancelled }
        if phase == .loading {
            phase = archive == nil ? .failed(Failure(title: L("已取消"), message: name)) : .ready
        }
        if case .rebuildProtection = operation, let task { task.cancel(); return }
        if activity != nil { app.notify("xmark.circle", L("已取消")) }
        // Keep the write slot until the engine has finished cancellation and rollback.
        if protectsClose, let task { task.cancel(); return }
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
        cancelPasswordVerification()
        previewRequest = UUID()
        previewState = .cancelled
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
                self.start(.extract(scope: selection, target: target, overrideLimits: true, overrides: overrides))
            }
        }
        return false
    }

    /// The answer to the lock. A wrong one is told apart by the archive.
    func unlock(with text: String) { unlock(password: text) }

    func unlock(password text: String, saveToPasswordBook: Bool = false, label: String = "") {
        guard !text.isEmpty, lock != nil, !isVerifyingPassword else { return }
        passwordSaveFailed = false
        autoUnlockedLabel = nil
        passwordVerified = false
        password = SecurePassword(text)
        passwordVersion += 1
        lock = nil
        if case .unpack(_, .preview) = operation { previewState = .loading }
        if case .rebuildProtection = operation { run() }
        else { run(saveLabel: saveToPasswordBook ? label : nil) }
    }

    private func saveIfRequested(_ opened: OpenArchive, label: String?) async {
        guard let label, let password = opened.password, opened.info.needsPassword else { return }
        do { try await app.passwordBook.saveVerified(password, label: label) }
        catch { if !Task.isCancelled { passwordSaveFailed = true } }
    }

    /// Gives up waiting for a password.
    func dismissLock() {
        if isVerifyingPassword { cancelPasswordVerification(); return }
        guard lock != nil else { return }
        if case .unpack(_, .preview) = operation { previewState = .cancelled }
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

    func extract(scope: ExtractionScope = .all, to target: Target, overrides: ExtractionOverrides? = nil) {
        guard validate(scope) else { return }
        start(.extract(scope: scope, target: target, overrideLimits: false, overrides: overrides))
    }

    private func extract(_ scope: ExtractionScope, to target: Target, overrideLimits: Bool, overrides: ExtractionOverrides?) async {
        guard let archive else { return }
        let whole = scope == .all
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
        var options = AppPreferences.extractionOptions
        lastExtractionReport = nil
        if let skip = overrides?.skipSystemJunk { options.skipSystemJunk = skip }
        options.originDirectoryURL = originDirectoryURL
        if let folderPolicy = overrides?.folderPolicy { options.folderPolicy = folderPolicy }
        if let conflictPolicy = overrides?.conflictPolicy { options.conflictPolicy = conflictPolicy }
        options.overrideLimits = overrideLimits
        let ids = entryIDs(for: scope.ids)
        guard whole || !ids.isEmpty else { requestReselection(); return }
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
        guard !ids.isEmpty, ids.allSatisfy({ canPreview($0) }), lock == nil else { return }
        if needsResumableUnpack {
            guard canOperate else { return }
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
        if let running = unpacking[id] {
            let version = archiveVersion
            let result = try await running.value
            try Task.checkCancellation()
            guard version == archiveVersion else { throw ArchiveError.cancelled }
            return result
        }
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
        // The session owns the producer. Cancelling one reader must not cancel other readers.
        let file = try await task.value
        guard archiveVersion == version else { throw ArchiveError.cancelled }
        unpacked[id] = file
        try Task.checkCancellation()
        return file
    }

    func previewFile(for id: Int, onReady: @escaping @MainActor (URL) -> Void) async {
        let request = UUID()
        previewRequest = request
        guard canPreview(id) else { previewState = .idle; return }
        guard !Task.isCancelled else { previewState = .cancelled; return }
        let version = archiveVersion
        let requestedSelection = selection
        previewState = .loading
        let deliver: @MainActor (URL) -> Void = { [weak self] file in
            guard let self, previewRequest == request, archiveVersion == version else { return }
            guard requestedSelection == selection, !Task.isCancelled else { previewState = .cancelled; return }
            previewState = .ready(file)
            onReady(file)
        }
        if let file = unpacked[id], FileManager.default.fileExists(atPath: file.path) {
            deliver(file)
        } else if needsResumableUnpack {
            guard canOperate else { previewState = .cancelled; return }
            unpack([id], for: .preview) { files in
                if let file = files.first { deliver(file) }
            }
            await task?.value
            if Task.isCancelled, previewRequest == request {
                previewRequest = UUID()
                previewState = .cancelled
            }
        } else {
            do { deliver(try await scratchFile(for: id)) }
            catch {
                guard previewRequest == request else { return }
                previewState = Task.isCancelled || error is CancellationError || error as? ArchiveError == .cancelled ? .cancelled : .failed
            }
        }
    }

    // MARK: Verifying

    func verify() { start(.verify) }

    private func verify() async {
        guard let archive else { return }
        activityStartedAt = .now
        activity = Activity(label: L("正在校验…"), progress: 0)
        let token = operationID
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
        guard app.prompt == nil, canDelete(ids) else { return }
        let target = snapshot(Set(ids))
        let doomed = entryIDs(for: target.ids)
        guard !doomed.isEmpty, info != nil else { return }
        let names = ids.prefix(3).map { tree?.node($0)?.name ?? "" } + (ids.count > 3 ? [L("以及另外 %lld 个", ids.count - 3)] : [])
        app.prompt = .delete(names, totalCount: doomed.count) { [weak self] in
            guard let self, validate(target), canDelete(ids) else { return }
            start(.edit(EditPlan([.delete(doomed)])))
        }
    }

    func rename(_ id: Int, to name: String) {
        guard canRename(id) else { return }
        guard let name = EditOperation.renameComponent(name) else {
            handle(ArchiveError.editRejected("invalid name"))
            return
        }
        start(.edit(EditPlan([.rename(id: id, to: name)])))
    }

    /// Puts files and folders inside `folder` (nil is the top level).
    func add(_ urls: [URL], to folder: Int?) {
        guard canEdit else { return }
        if let folder {
            guard let node = tree?.node(folder), node.isDirectory, !node.isUnsafe else { return }
        }
        let path = folder.flatMap { tree?.node($0)?.path } ?? ""
        start(.edit(EditPlan([.add(urls, to: path)])))
    }

    var protectionCapability: ArchiveProtectionCapability? {
        if isNested { return .saveAsCopyOnly(reason: .nested) }
        return archive?.protectionCapability
    }

    var isPasswordVerifiedForProtection: Bool { passwordVerified }

    var protectionMenuTitle: String {
        if let info, info.format.isEditable, !isNested, info.volumeCount == 1 {
            return info.needsPassword ? L("修改或取消密码…") : L("加密此压缩包…")
        }
        return L("另存为加密压缩包…")
    }

    struct PasswordVerification {
        fileprivate let sessionID: UUID
        fileprivate let generation: UUID
        let archiveVersion: Int
        let fileVersion: FileVersion
    }

    @ObservationIgnored private var verificationGeneration = UUID()
    private var verificationTask: Task<PasswordVerification, Error>?
    var isVerifyingPassword: Bool { verificationTask != nil }
    #if DEBUG
    @ObservationIgnored var beforePasswordAdoption: (@MainActor () async -> Void)?
    #endif

    func cancelPasswordVerification() {
        verificationGeneration = UUID()
        verificationTask?.cancel()
    }

    private func checkVerification(_ proof: PasswordVerification) throws {
        try Task.checkCancellation()
        guard proof.generation == verificationGeneration else { throw CancellationError() }
        guard proof.sessionID == id, proof.archiveVersion == archiveVersion,
              app.sessions.contains(where: { $0 === self }),
              (try? FileVersion(url)) == proof.fileVersion else { throw ArchiveError.sourceChanged }
    }

    private func adoptCredential(_ opened: OpenArchive, label: String?) {
        archive = opened
        password = opened.password
        passwordVersion += 1
        passwordVerified = true
        archivePasswordVersion = passwordVersion
        autoUnlockedLabel = label
    }

    /// A nil key requests the password book. Neither path publishes a credential
    /// until the caller, session, on-disk version and verification are still live.
    @discardableResult
    func verifyAndAdoptPassword(_ key: SecurePassword?, expectedVersion: FileVersion? = nil) async throws -> PasswordVerification {
        try Task.checkCancellation()
        let unlocking = archive == nil && lock != nil && key != nil
        guard !busy, canOperate || unlocking, let version = expectedVersion ?? info?.version,
              unlocking || version == info?.version else { throw ArchiveError.sourceChanged }
        verificationGeneration = UUID()
        let proof = PasswordVerification(sessionID: id, generation: verificationGeneration,
                                         archiveVersion: archiveVersion, fileVersion: version)
        try checkVerification(proof)
        let worker = Task { [self] in
            try checkVerification(proof)
            let opened: OpenArchive
            let label: String?
            if let key {
                opened = try await app.engine.open(url, password: key, encoding: encoding)
                try checkVerification(proof)
                guard opened.info.version == version else { throw ArchiveError.sourceChanged }
                try await opened.validatePassword()
                label = nil
            } else {
                (opened, label) = try await app.passwordBook.open(url, engine: app.engine, password: nil, encoding: encoding)
            }
            try checkVerification(proof)
            guard opened.info.version == version else { throw ArchiveError.sourceChanged }
            guard opened.info.needsPassword, opened.password != nil else { throw ArchiveError.passwordRequired }
            #if DEBUG
            await beforePasswordAdoption?()
            try checkVerification(proof)
            #endif
            if unlocking {
                await adopt(opened, verifying: proof)
                let unlocked = PasswordVerification(sessionID: id, generation: proof.generation,
                                                    archiveVersion: proof.archiveVersion + 1, fileVersion: version)
                try checkVerification(unlocked)
                return unlocked
            }
            adoptCredential(opened, label: label)
            return proof
        }
        verificationTask = worker
        operationID = proof.generation
        operationUpdate = nil
        activityStartedAt = .now
        activity = Activity(label: L("正在校验…"))
        defer {
            verificationTask = nil
            activity = nil
            activityStartedAt = nil
        }
        let verified = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: { worker.cancel() }
        try checkVerification(verified)
        return verified
    }

    func tryUnlockCurrentWithBook() async -> Bool {
        (try? await verifyAndAdoptPassword(nil)) != nil
    }

    func rebuildProtection(_ request: ProtectionRequest, expectedArchiveVersion: Int,
                           verification: PasswordVerification? = nil,
                           saveToPasswordBook: Bool = false, label: String = "") throws {
        try Task.checkCancellation()
        if let verification { try checkVerification(verification) }
        guard canOperate, archiveVersion == expectedArchiveVersion, let info,
              app.sessions.contains(where: { $0 === self }),
              (try? FileVersion(url)) == info.version else { throw ArchiveError.sourceChanged }
        if case .replaceOriginal = request.destination, isNested { throw ArchiveError.editRejected("replacement unavailable") }
        passwordSaveFailed = false
        start(.rebuildProtection(request, saveLabel: saveToPasswordBook ? label : nil))
    }

    private func rebuild(_ request: ProtectionRequest, saveLabel: String?) async {
        guard let archive else { return }
        let token = operationID
        do {
            let result = try await archive.rebuildProtection(request) { [weak self] stage in
                Task { @MainActor in
                    guard let self, self.operationID == token, self.activity != nil else { return }
                    let label: String = switch stage {
                    case .checking: L("正在检查压缩包…")
                    case .reading: L("正在读取…")
                    case .rebuilding: L("正在重建压缩包…")
                    case .verifying: L("正在校验…")
                    case .committing: L("正在提交更改…")
                    case .cleaning: L("正在清理临时文件…")
                    }
                    self.activity = Activity(label: label, progress: Double(stage.rawValue) / 5)
                }
            }
            // Publication is final. A late cancel must not interrupt adoption or report a failed write.
            await Task { @MainActor in
                await self.didPublish(result, key: request.newPassword, saveLabel: saveLabel)
            }.value
        } catch {
            if Task.isCancelled || error is CancellationError || error as? ArchiveError == .cancelled {
                app.notify("xmark.circle", L("已取消"))
            } else { handle(error) }
        }
    }

    private func didPublish(_ result: ProtectionResult, key: SecurePassword?, saveLabel: String?) async {
        if let key, let saveLabel {
            let book = app.passwordBook
            do {
                try await Task.detached {
                    _ = try key.withBytes { try book.save(password: String(decoding: $0, as: UTF8.self),
                                                         label: saveLabel, preserveExisting: true) }
                }.value
            } catch { passwordSaveFailed = true }
        }
        if result.replacedOriginal {
            password = key
            passwordVersion += 1
            passwordVerified = false
            autoUnlockedLabel = nil
            triedBookSelection = nil
            triedBookRevision = app.passwordBook.revision
            dragExport = nil
            do {
                var config = app.engine.configuration
                config.cacheDirectory = nil
                let updated = try await ArchiveEngine(configuration: config).open(url, password: key)
                guard updated.info.version == result.version else { throw ArchiveError.sourceChanged }
                await adopt(updated, after: EditPlan([]))
            } catch {
                archive = nil
                tree = nil
                rows = []
                phase = .failed(Failure(title: L("压缩包已更新"), message: L("重新载入失败，请重新打开压缩包。")))
                return
            }
        } else {
            app.open(result.url, password: key)
        }
        if passwordSaveFailed { app.notify("info.circle", L("压缩包已更新，但密码未能保存到密码本。")) }
        else { app.notify("checkmark.circle.fill", L("压缩包已更新")) }
    }

    private func apply(_ plan: EditPlan) async {
        guard let archive else { return }
        let token = operationID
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
                folder = nil
                phase = .loading
                await load(encoding, saveLabel: nil)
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
    let hideJunk: Bool

    func made() async -> (rows: [Row], matches: Int?, truncated: Bool, visibleIDs: Set<Int>, hidden: Int) {
        let worker = Task.detached(priority: .userInitiated) {
            let result = tree.searchResult(query, hidingJunk: hideJunk)
            let children = query.isEmpty ? tree.children(of: folder) : []
            let ids = query.isEmpty ? (hideJunk ? children.filter { !tree.systemJunk.contains($0) } : children) : result.ids
            let rows = tree.rows(tree.sorted(ids, by: rule))
            let hidden = query.isEmpty && hideJunk ? children.filter(tree.systemJunk.contains).reduce(0) {
                $0 + (tree.nodes[$1].isDirectory ? tree.descendants(of: $1).count : 1)
            } : result.hiddenCount
            return (rows: rows, matches: query.isEmpty ? nil : result.totalMatches, truncated: !query.isEmpty && result.isTruncated,
                    visibleIDs: Set(ids), hidden: hideJunk ? hidden : 0)
        }
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }
}
