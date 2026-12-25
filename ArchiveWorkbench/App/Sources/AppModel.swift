import ArchiveKit
import AppKit
import Foundation
import Observation

/// What the user chose, kept in `UserDefaults`.
enum AppPreferences {
    enum Key {
        static let extractionDestination = "extraction.destination"
        static let revealAfterExtraction = "extraction.reveal"
        static let createFormat = "create.format"
        static let createLevel = "create.level"
        static let createEncryptNames = "create.encryptNames"
        static let showPreview = "browse.showPreview"
        static let viewMode = "browse.viewMode"
        static let sort = "browse.sort"
    }

    /// Where the Extract button puts things: next to the archive, in a folder
    /// picked every time, or in a folder picked once.
    enum Destination: Equatable {
        case besideArchive
        case ask
        case folder(URL)

        static var current: Destination {
            let value = UserDefaults.standard.string(forKey: Key.extractionDestination) ?? "ask"
            if value == "ask" { return .ask }
            if value.hasPrefix("/") { return .folder(URL(fileURLWithPath: value, isDirectory: true)) }
            return .besideArchive
        }

        static func set(_ destination: Destination) {
            let value: String
            switch destination {
            case .besideArchive: value = ""
            case .ask: value = "ask"
            case let .folder(url): value = url.path
            }
            UserDefaults.standard.set(value, forKey: Key.extractionDestination)
        }
    }

    static var revealAfterExtraction: Bool {
        get { UserDefaults.standard.bool(forKey: Key.revealAfterExtraction) }
        set { UserDefaults.standard.set(newValue, forKey: Key.revealAfterExtraction) }
    }

    static var showPreview: Bool {
        get { UserDefaults.standard.bool(forKey: Key.showPreview) }
        set { UserDefaults.standard.set(newValue, forKey: Key.showPreview) }
    }

    static var viewMode: ViewMode {
        get { UserDefaults.standard.string(forKey: Key.viewMode).flatMap(ViewMode.init(rawValue:)) ?? .list }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Key.viewMode) }
    }

    static var sort: SortRule {
        get {
            guard let data = UserDefaults.standard.data(forKey: Key.sort), let rule = try? JSONDecoder().decode(SortRule.self, from: data) else { return SortRule() }
            return rule
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: Key.sort) }
    }

    /// Removes all configurable preference keys, returning every control to its default value.
    static func resetAll() {
        for key in [
            Key.extractionDestination, Key.revealAfterExtraction, Key.createFormat, Key.createLevel,
            Key.createEncryptNames, Key.showPreview, Key.viewMode, Key.sort,
            "extraction.recent", "extraction.conflict", "extraction.container",
        ] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}

/// Where the Extract button sends an archive or a selection.
enum Target: Equatable {
    case besideArchive
    /// Into a folder that is there already; the items come out as stored.
    case folder(URL)
    /// As a new folder of this name inside the folder picked.
    case newFolder(URL)
}

enum ViewMode: String, Sendable {
    case list
    case gallery
}

/// Archives opened lately, for the welcome screen. Paths only: the app is not
/// sandboxed and every one of them is on this disk.
enum RecentArchives {
    private static let key = "recent.archives"
    static let limit = 12

    static func list() -> [URL] {
        let paths = UserDefaults.standard.stringArray(forKey: key) ?? []
        return paths.map { URL(fileURLWithPath: $0, isDirectory: false) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func note(_ url: URL) {
        var paths = (UserDefaults.standard.stringArray(forKey: key) ?? []).filter { $0 != url.path }
        paths.insert(url.path, at: 0)
        UserDefaults.standard.set(Array(paths.prefix(limit)), forKey: key)
    }

    static func remove(_ url: URL) {
        let paths = (UserDefaults.standard.stringArray(forKey: key) ?? []).filter { $0 != url.path }
        UserDefaults.standard.set(paths, forKey: key)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

/// A message that appears at the bottom of the window for a moment.
@MainActor
final class Toast: Identifiable {
    let id = UUID()
    let symbol: String
    let text: String
    let actionTitle: String?
    let action: (() -> Void)?

    init(_ symbol: String, _ text: String, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        self.symbol = symbol
        self.text = text
        self.actionTitle = actionTitle
        self.action = action
    }
}

/// What the window asks or tells, one at a time, as a sheet.
@MainActor
enum Prompt: Identifiable {
    case failure(Failure, recovery: ((Failure.Recovery) -> Void)?)
    case delete([String], totalCount: Int, confirm: () -> Void)
    case rename(String, apply: (String) -> Void)
    case create(CreateModel)
    case queue(ExtractionQueue)
    /// Several archives arrived: open them, or extract them all.
    case severalArchives([URL])

    nonisolated var id: String {
        switch self {
        case .failure: "failure"
        case .delete: "delete"
        case .rename: "rename"
        case .create: "create"
        case .queue: "queue"
        case .severalArchives: "several"
        }
    }
}

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    private let dropRouter = DropRouter()
    let engine: ArchiveEngine
    private(set) var dragExports: [DragExportTaskView] = []
    func trackDragExport(_ session: DragExportSession, title: String, isEstimated: Bool) {
        dragExports.removeAll { !$0.isCancellable }
        dragExports.append(DragExportTaskView(title: title, session: session, isEstimated: isEstimated))
    }
    func dismissDragExport(_ id: UUID) {
        dragExports.removeAll { $0.id == id && !$0.isCancellable }
    }
    private(set) var sessions: [DocumentSession] = []
    /// The tab in front; nil shows the welcome screen.
    var current: DocumentSession?
    @ObservationIgnored private var pendingPrompts: [Prompt] = []
    var prompt: Prompt? {
        didSet {
            if prompt == nil, !pendingPrompts.isEmpty {
                Task { @MainActor [weak self] in
                    await Task.yield()
                    guard let self, self.prompt == nil, !self.pendingPrompts.isEmpty else { return }
                    self.prompt = self.pendingPrompts.removeFirst()
                }
            }
        }
    }
    func enqueuePrompt(_ next: Prompt) {
        if prompt == nil { prompt = next } else { pendingPrompts.append(next) }
    }
    var toast: Toast?
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    init(engine: ArchiveEngine = ArchiveEngine()) {
        self.engine = engine
        engine.recoverInterruptedEdits()
    }

    // MARK: Tabs

    func open(_ url: URL, password: SecurePassword? = nil) {
        RecentArchives.note(url)
        if let existing = sessions.first(where: { $0.url.standardizedFileURL.path == url.standardizedFileURL.path }) {
            current = existing
            return
        }
        let session = DocumentSession(url: url, in: self, password: password)
        sessions.append(session)
        current = session
    }

    func showWelcome() {
        current = nil
    }

    /// The tab `direction` places away from the one in front, around the end.
    func step(_ direction: Int) {
        guard !sessions.isEmpty else { return }
        let index = current.flatMap { front in sessions.firstIndex { $0 === front } } ?? 0
        current = sessions[(index + direction + sessions.count) % sessions.count]
    }

    func close(_ session: DocumentSession) {
        session.close()
        sessions.removeAll { $0 === session }
        if current === session { current = sessions.last }
        if sessions.isEmpty { current = nil }
    }

    /// Something dropped on the window: archives open, anything else is to be archived.
    func receive(_ urls: [URL]) {
        _ = receive(DropInput(batchID: UUID().uuidString, urls: urls, target: .globalBlank,
                             modifiers: NSEvent.modifierFlags.contains(.option) ? .option : []))
    }

    @discardableResult
    func receive(_ input: DropInput) -> Bool {
        if case let .archiveDirectory(id, nodeID) = input.target {
            guard let session = sessions.first(where: { $0.id == id }) else { return false }
            return session.drop(input.urls, into: nodeID, batchID: input.batchID, expectedVersion: input.archiveVersion, modifiers: input.modifiers)
        }
        let plan = dropRouter.accept(input)
        guard plan.action != .reject else { return false }
        let archives = plan.affectedURLs.filter { !Self.isDirectory($0) && ArchiveFileTypes.isArchive($0) }
        if plan.extractArchives && !archives.isEmpty { extractAll(archives) }
        else { for archive in archives { open(archive) } }
        let files = plan.affectedURLs.filter { !archives.contains($0) }
        if !files.isEmpty { enqueuePrompt(.create(CreateModel(inputs: files, in: self))) }
        return true
    }

    // MARK: Talked to

    func notify(_ symbol: String, _ text: String, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        toastTask?.cancel()
        toast = Toast(symbol, text, actionTitle: actionTitle, action: action)
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(action == nil ? 4 : 8))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    func show(_ failure: Failure, recovery: ((Failure.Recovery) -> Void)? = nil) {
        guard prompt == nil else { return }
        prompt = .failure(failure, recovery: recovery)
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func isDirectory(_ url: URL) -> Bool {
        var info = stat()
        return url.withUnsafeFileSystemRepresentation { $0.map { lstat($0, &info) } ?? -1 } == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    // MARK: Extraction

    /// The Extract button: to the place the setting names, or wherever is picked.
    func extract(_ session: DocumentSession, selection: Set<Int>, askingWhere: Bool = false) {
        switch askingWhere ? AppPreferences.Destination.ask : AppPreferences.Destination.current {
        case .besideArchive:
            session.extract(selection: selection, to: .besideArchive)
        case let .folder(url):
            session.extract(selection: selection, to: .folder(url))
        case .ask:
            askDestination(for: session, selection: selection) { target in session.extract(selection: selection, to: target) }
        }
    }

    /// Asks for a folder: the archive goes into a new one named after it inside
    /// the folder picked, a selection into the folder picked itself.
    private func askDestination(for session: DocumentSession, selection: Set<Int>, then completion: @escaping (Target) -> Void) {
        let panel = NSOpenPanel()
        panel.title = L("解压到…")
        panel.prompt = L("解压")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = session.url.deletingLastPathComponent()
        panel.nameFieldLabel = L("解压到")
        panel.nameFieldStringValue = Naming.stem(of: session.url.lastPathComponent)
        Task { @MainActor in
            guard panel.runModal() == .OK, let folder = panel.url else { return }
            AppPreferences.recordExtractionDestination(folder)
            let name = panel.nameFieldStringValue.trimmingCharacters(in: .whitespaces)
            completion(name.isEmpty || !selection.isEmpty ? .folder(folder) : .newFolder(folder.appendingPathComponent(name, isDirectory: true)))
        }
    }

    /// What became of an extraction: a word of success, and the problems if any.
    func extracted(_ outcome: ExtractionOutcome) {
        if AppPreferences.revealAfterExtraction { reveal(outcome.destination) }
        let report = outcome.report
        let name = outcome.destination.lastPathComponent
        if report.isComplete {
            let skipped = report.skippedUnsafe + report.skippedLinks
            var text = skipped > 0
                ? L("已解压 %@，其中 %lld 个不安全的项目已跳过", name, skipped)
                : L("已解压 %lld 个项目到“%@”", report.publishedFiles, name)
            if report.skippedConflicts > 0 { text += L("，跳过 %lld 个同名文件", report.skippedConflicts) }
            notify("checkmark.circle.fill", text, actionTitle: L("在 Finder 中显示")) { [reveal] in reveal(outcome.destination) }
        } else {
            var failure = Failure(
                title: L("已解压 %lld 个项目，%lld 个未能解压", report.publishedFiles, report.problems.count),
                message: L("压缩包可能有损坏，或磁盘空间不足。"), severity: .warning,
                details: report.problems.prefix(12).map { $0.path.isEmpty ? $0.reason : "\($0.path)：\($0.reason)" }
            )
            if report.problems.count > 12 { failure.details.append(L("以及另外 %lld 个", report.problems.count - 12)) }
            show(failure)
            notify("exclamationmark.triangle.fill", L("部分项目未能解压"), actionTitle: L("在 Finder 中显示")) { [reveal] in reveal(outcome.destination) }
        }
    }

    func chooseArchives() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = ArchiveFileTypes.contentTypes
        panel.directoryURL = recentsFolder()
        Task { @MainActor in
            guard panel.runModal() == .OK else { return }
            receive(panel.urls)
        }
    }

    /// Archives picked to be extracted all at once, without being opened.
    func chooseToExtract() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = ArchiveFileTypes.contentTypes
        panel.directoryURL = recentsFolder()
        panel.message = L("选中的压缩包会各自解压到所在的文件夹。")
        Task { @MainActor in
            guard panel.runModal() == .OK else { return }
            extractAll(panel.urls)
        }
    }

    private func recentsFolder() -> URL? {
        RecentArchives.list().first?.deletingLastPathComponent()
    }

    func createArchive(inputs: [URL] = [], format: CreationRequest.Format? = nil) {
        prompt = .create(CreateModel(inputs: inputs, in: self, format: format))
    }

    /// What the Finder's menu asked for.
    func performFinderAction(_ action: String, on urls: [URL]) {
        let archives = urls.filter { ArchiveFileTypes.isArchive($0) }
        switch action {
        case "extract":
            extractAll(archives)
        case "compress", "compress-zip":
            createArchive(inputs: urls, format: action == "compress-zip" ? .zip : nil)
        default:
            archives.forEach { open($0) }
        }
    }

    /// Several archives, one after another, each next to where it is.
    func extractAll(_ urls: [URL], destination: ExtractionDestination = .besideArchive) {
        enqueuePrompt(.queue(ExtractionQueue(urls: urls, in: self, destination: destination)))
    }

    /// An archive stored inside another one: unpacked for a moment, opened in its own tab.
    func openNested(_ entry: Entry, from session: DocumentSession) {
        session.unpack([entry.id], for: .nested) { [weak self] files in
            guard let self, let file = files.first else { return }
            let nested = DocumentSession(url: file, nestedIn: self, password: nil)
            sessions.append(nested)
            current = nested
        }
    }
}
