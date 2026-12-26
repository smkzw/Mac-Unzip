import ArchiveKit
import AppKit
import Foundation
import Observation
import FinderSync
import SwiftUI

/// What the user chose, kept in `UserDefaults`.
enum AppPreferences {
    enum AppearanceMode: String, CaseIterable { case system, light, dark }

    static var appearanceMode: AppearanceMode {
        get { UserDefaults.standard.string(forKey: Key.appearance).flatMap(AppearanceMode.init(rawValue:)) ?? .system }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Key.appearance) }
    }

    static var hideSystemJunkInBrowser: Bool {
        get { UserDefaults.standard.object(forKey: Key.hideSystemJunk) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Key.hideSystemJunk) }
    }

    enum Key {
        static let appearance = "app.appearance"
        static let hideSystemJunk = "browser.hideSystemJunk"
        static let extractionDestination = "extraction.destination"
        static let skipSystemJunk = "extraction.skipSystemJunk"
        static let revealAfterExtraction = "extraction.reveal"
        static let createFormat = "create.format"
        static let createLevel = "create.level"
        static let createEncryptNames = "create.encryptNames"
        static let showPreview = "browse.showPreview"
        static let viewMode = "browse.viewMode"
        static let sort = "browse.sort"
        static let kindColumnVisibility = "browse.kindColumnVisibility"
    }

    enum KindColumnVisibility: String, Sendable {
        case auto, show, hide
    }

    static var kindColumnVisibility: KindColumnVisibility {
        get {
            UserDefaults.standard.string(forKey: Key.kindColumnVisibility)
                .flatMap(KindColumnVisibility.init(rawValue:)) ?? .auto
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Key.kindColumnVisibility) }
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

    static var skipSystemJunk: Bool {
        get { UserDefaults.standard.object(forKey: Key.skipSystemJunk) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Key.skipSystemJunk) }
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
        get {
            let value = UserDefaults.standard.string(forKey: Key.viewMode)
            return value == "gallery" ? .grid : value.flatMap(ViewMode.init(rawValue:)) ?? .list
        }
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
            Key.extractionDestination, Key.skipSystemJunk, Key.revealAfterExtraction, Key.createFormat, Key.createLevel,
            Key.appearance, Key.hideSystemJunk, Key.createEncryptNames, Key.showPreview, Key.viewMode, Key.sort, Key.kindColumnVisibility,
            "alwaysShowTabBar", "sidebarUserVisible", "sidebarWidth", "customFavoriteFolderPaths",
            "extraction.recent", "extraction.conflict", "extraction.container",
        ] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}

/// Optional per-extraction overrides chosen inside the enhanced NSOpenPanel or quick destination menu.
struct ExtractionOverrides: Sendable {
    var folderPolicy: ContainingFolderPolicy?
    var conflictPolicy: ConflictPolicy?
    var skipSystemJunk: Bool?
    var revealAfterExtraction: Bool?

    init(
        folderPolicy: ContainingFolderPolicy? = nil,
        conflictPolicy: ConflictPolicy? = nil,
        skipSystemJunk: Bool? = nil,
        revealAfterExtraction: Bool? = nil
    ) {
        self.folderPolicy = folderPolicy
        self.conflictPolicy = conflictPolicy
        self.skipSystemJunk = skipSystemJunk
        self.revealAfterExtraction = revealAfterExtraction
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
    case grid
}

enum ExtractionScope: Equatable, Sendable {
    case all
    case selected(Set<Int>)

    var ids: Set<Int> {
        if case let .selected(ids) = self { return ids }
        return []
    }
}

/// Archives opened lately, for the welcome screen. Paths only: the app is not
/// sandboxed and every one of them is on this disk.
enum RecentArchives {
    private static let key = "recent.archives"
    static let limit = 12

    private static func canonical(_ url: URL) -> URL {
        let path = url.path
        let alias = path.hasPrefix("/private/tmp/") || path.hasPrefix("/private/var/")
        return URL(fileURLWithPath: alias ? String(path.dropFirst(8)) : path, isDirectory: false)
    }

    private static func stored() -> [URL] {
        let paths = UserDefaults.standard.stringArray(forKey: key) ?? []
        var seen = Set<URL>()
        let urls = paths.map { canonical(URL(fileURLWithPath: $0, isDirectory: false)) }
            .filter { seen.insert($0).inserted }
        let normalized = urls.map(\.path)
        if normalized != paths { UserDefaults.standard.set(normalized, forKey: key) }
        return urls
    }

    static func list() -> [URL] {
        stored()
    }

    static func note(_ url: URL) {
        let first = canonical(url)
        let urls = [first] + stored().filter { $0 != first }
        UserDefaults.standard.set(urls.prefix(limit).map(\.path), forKey: key)
    }

    static func remove(_ url: URL) {
        let target = canonical(url)
        UserDefaults.standard.set(stored().filter { $0 != target }.map(\.path), forKey: key)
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

@MainActor
enum ProtectionSheetTarget: Identifiable {
    case session(DocumentSession, archiveVersion: Int)
    case localURL(URL)

    nonisolated var id: String {
        switch self {
        case let .session(session, version): "protection-session-\(ObjectIdentifier(session))-\(version)"
        case let .localURL(url): "protection-local-\(url.path)"
        }
    }
}

/// What the window asks or tells, one at a time, as a sheet.
@MainActor
enum Prompt: Identifiable {
    case failure(Failure, recovery: ((Failure.Recovery) -> Void)?)
    case delete([String], totalCount: Int, confirm: () -> Void)
    case rename(String, isDirectory: Bool = false, apply: (String) -> Void)
    case create(CreateModel)
    case queue(ExtractionQueue)
    case protection(ProtectionSheetTarget)

    nonisolated var id: String {
        switch self {
        case .failure: "failure"
        case .delete: "delete"
        case .rename: "rename"
        case let .create(create): create.id.uuidString
        case let .queue(queue): queue.id.uuidString
        case let .protection(target): target.id
        }
    }
}

/// Custom `NSButtonCell` rendering the KV v1.1 amber checkbox with dark ink checkmark (`#0F1115`, AAA).
final class AmberCheckboxCell: NSButtonCell {
    private let boxSize: CGFloat = 16
    private let spacing: CGFloat = 7

    private func labelAttributes(isEnabled: Bool) -> [NSAttributedString.Key: Any] {
        [
            .font: font ?? NSFont.systemFont(ofSize: 12.5),
            .foregroundColor: isEnabled ? Theme.ns("ink") : Theme.disabledInkNS,
        ]
    }

    override var cellSize: NSSize {
        let attrs = labelAttributes(isEnabled: isEnabled)
        let titleSize = (title as NSString).size(withAttributes: attrs)
        let w = boxSize + (title.isEmpty ? 0 : spacing + ceil(titleSize.width)) + 2
        let h = max(20, ceil(titleSize.height) + 4)
        return NSSize(width: w, height: h)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        controlView.effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = controlView.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let checked = state == .on
            let enabled = isEnabled
            let boxRect = NSRect(
                x: cellFrame.minX,
                y: cellFrame.midY - boxSize / 2,
                width: boxSize,
                height: boxSize
            )
            let boxPath = NSBezierPath(roundedRect: boxRect, xRadius: Theme.radiusXS, yRadius: Theme.radiusXS)
            let fill: NSColor = enabled
                ? (checked ? Theme.ns("accent") : (isDark ? Theme.ns("dataSubtle") : Theme.ns("dataSurface")))
                : Theme.disabledFillNS
            let border: NSColor = enabled
                ? (checked ? Theme.ns("accent") : Theme.checkboxBorderNS)
                : Theme.disabledBorderNS
            fill.setFill()
            boxPath.fill()
            border.setStroke()
            boxPath.lineWidth = 1
            boxPath.stroke()

            if checked {
                let mark = NSBezierPath()
                mark.move(to: NSPoint(x: boxRect.minX + 4.1, y: boxRect.midY + 0.1))
                mark.line(to: NSPoint(x: boxRect.minX + 6.9, y: boxRect.midY + 3.0))
                mark.line(to: NSPoint(x: boxRect.maxX - 3.9, y: boxRect.midY - 3.1))
                mark.lineWidth = 1.9
                mark.lineCapStyle = .round
                mark.lineJoinStyle = .round
                (enabled ? Theme.ns("inkOnAccent") : Theme.disabledInkNS).setStroke()
                mark.stroke()
            }

            if !title.isEmpty {
                let attrs = labelAttributes(isEnabled: enabled)
                let size = (title as NSString).size(withAttributes: attrs)
                let textRect = NSRect(
                    x: boxRect.maxX + spacing,
                    y: cellFrame.midY - size.height / 2,
                    width: max(0, cellFrame.maxX - (boxRect.maxX + spacing)),
                    height: size.height
                )
                (title as NSString).draw(in: textRect, withAttributes: attrs)
            }
        }
    }
}

/// `NSButton` subclass preserving standard AppKit API (`.state`, `.sendAction`, Auto Layout)
/// while drawing KV v1.1 amber checkboxes with dark ink checkmarks across Light and Dark modes.
final class AmberCheckboxButton: NSButton {
    override class var cellClass: AnyClass? {
        get { AmberCheckboxCell.self }
        set {}
    }

    init(title: String) {
        super.init(frame: .zero)
        let customCell = AmberCheckboxCell(textCell: title)
        customCell.setButtonType(.switch)
        customCell.title = title
        customCell.font = .systemFont(ofSize: 12.5)
        customCell.isBordered = false
        customCell.focusRingType = .none
        self.cell = customCell
        setButtonType(.switch)
        self.title = title
        font = .systemFont(ofSize: 12.5)
        controlSize = .regular
        isBordered = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { false }

    override var state: NSControl.StateValue {
        didSet { needsDisplay = true }
    }

    override var intrinsicContentSize: NSSize {
        cell?.cellSize ?? super.intrinsicContentSize
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// Target helper for the enhanced `NSOpenPanel` accessory view.
@MainActor
final class OpenPanelAccessoryController: NSObject, NSOpenSavePanelDelegate, NSTextFieldDelegate {
    private var smartDefault: ((Bool) -> Bool)?
    private var folderChoiceEdited = false
    var skipSystemJunk = AppPreferences.skipSystemJunk {
        didSet {
            let expected: NSControl.StateValue = skipSystemJunk ? .on : .off
            if skipSystemJunkCheckbox.state != expected {
                skipSystemJunkCheckbox.state = expected
            }
            guard !folderChoiceEdited, let smartDefault else { return }
            let create = smartDefault(skipSystemJunk)
            createFolderCheckbox.state = create ? .on : .off
            folderNameField.isEnabled = create
            validateName()
        }
    }
    let createFolderCheckbox: NSButton
    let folderNameField: NSTextField
    let skipSystemJunkCheckbox: NSButton
    let revealCheckbox: NSButton
    let conflictPopup: NSPopUpButton
    let view: NSView

    private static let policyChoices: [AppPreferences.DefaultConflictPolicy] = [.ask, .keepBoth, .overwrite, .skip]

    init(
        archiveName: String,
        selectionEmpty: Bool,
        defaultCreateFolder: Bool? = nil,
        defaultFolderName: String? = nil
    ) {
        createFolderCheckbox = AmberCheckboxButton(title: L("自动创建文件夹"))
        let shouldCreate = defaultCreateFolder ?? (selectionEmpty && AppPreferences.createContainingFolder)
        createFolderCheckbox.state = shouldCreate ? .on : .off

        folderNameField = NSTextField(string: defaultFolderName ?? Naming.stem(of: archiveName))
        folderNameField.controlSize = .regular
        folderNameField.font = .systemFont(ofSize: 12.5)
        folderNameField.isEnabled = shouldCreate
        folderNameField.placeholderAttributedString = NSAttributedString(
            string: L("文件夹名称"),
            attributes: [.foregroundColor: Theme.ns("ink3")]
        )
        folderNameField.translatesAutoresizingMaskIntoConstraints = false
        folderNameField.widthAnchor.constraint(greaterThanOrEqualToConstant: 210).isActive = true

        skipSystemJunkCheckbox = AmberCheckboxButton(title: L("忽略系统隐藏文件（.DS_Store、__MACOSX 等）"))
        skipSystemJunkCheckbox.state = AppPreferences.skipSystemJunk ? .on : .off
        skipSystemJunkCheckbox.setAccessibilityIdentifier("openPanel.skipSystemJunk")

        revealCheckbox = AmberCheckboxButton(title: L("完成后在 Finder 中显示"))
        revealCheckbox.state = AppPreferences.revealAfterExtraction ? .on : .off

        conflictPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        conflictPopup.controlSize = .regular
        conflictPopup.font = .systemFont(ofSize: 12.5)
        let labels = [L("每次询问"), L("保留两者"), L("覆盖已有"), L("跳过已有")]
        conflictPopup.addItems(withTitles: labels)
        if let idx = Self.policyChoices.firstIndex(of: AppPreferences.defaultConflictPolicy) {
            conflictPopup.selectItem(at: idx)
        }

        let conflictLabel = NSTextField(labelWithString: L("文件冲突时"))
        conflictLabel.font = .systemFont(ofSize: 12.5)
        conflictLabel.textColor = .secondaryLabelColor

        let row1 = NSStackView(views: [createFolderCheckbox, folderNameField])
        row1.orientation = .horizontal
        row1.alignment = .centerY
        row1.spacing = 8

        let row2Spacer = NSView()
        row2Spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row2 = NSStackView(views: [skipSystemJunkCheckbox, row2Spacer])
        row2.orientation = .horizontal
        row2.alignment = .centerY
        row2.spacing = 8

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row3 = NSStackView(views: [revealCheckbox, spacer, conflictLabel, conflictPopup])
        row3.orientation = .horizontal
        row3.alignment = .centerY
        row3.spacing = 8

        let stack = NSStackView(views: [row1, row2, row3])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 104))
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            row1.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            row2.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            row3.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
        ])
        container.layoutSubtreeIfNeeded()
        let fit = container.fittingSize
        container.frame = NSRect(x: 0, y: 0, width: max(480, fit.width), height: max(104, fit.height))
        view = container

        super.init()
        folderNameField.delegate = self
        createFolderCheckbox.target = self
        createFolderCheckbox.action = #selector(toggleFolderField)
        skipSystemJunkCheckbox.target = self
        skipSystemJunkCheckbox.action = #selector(toggleSkipSystemJunk)
    }

    convenience init(session: DocumentSession, selection: Set<Int>) {
        let stem = Naming.stem(of: session.url.lastPathComponent)
        switch AppModel.smartFolderPolicy(for: session, selection: selection) {
        case let .alwaysCreate(named):
            self.init(
                archiveName: session.url.lastPathComponent,
                selectionEmpty: selection.isEmpty,
                defaultCreateFolder: true,
                defaultFolderName: named
            )
        case .extractLoose:
            self.init(
                archiveName: session.url.lastPathComponent,
                selectionEmpty: selection.isEmpty,
                defaultCreateFolder: false,
                defaultFolderName: stem
            )
        case .automaticSmart:
            self.init(
                archiveName: session.url.lastPathComponent,
                selectionEmpty: selection.isEmpty,
                defaultCreateFolder: selection.isEmpty && AppPreferences.createContainingFolder,
                defaultFolderName: stem
            )
        }
        smartDefault = { [weak session] skip in
            guard let session else { return false }
            if case .alwaysCreate = AppModel.smartFolderPolicy(for: session, selection: selection, skipSystemJunk: skip) { return true }
            return false
        }
    }

    @objc private func toggleFolderField() {
        folderChoiceEdited = true
        folderNameField.isEnabled = createFolderCheckbox.state == .on
        validateName()
        if folderNameField.isEnabled {
            folderNameField.window?.makeFirstResponder(folderNameField)
        }
    }

    @objc private func toggleSkipSystemJunk() {
        skipSystemJunk = (skipSystemJunkCheckbox.state == .on)
    }

    private var invalidName: Bool {
        createFolderCheckbox.state == .on && ContainingFolderPolicy.validName(folderNameField.stringValue) == nil
    }

    func controlTextDidChange(_ notification: Notification) {
        folderChoiceEdited = true
        validateName()
    }

    private func validateName() {
        (view.window as? NSOpenPanel)?.message = invalidName ? L("请输入有效的文件夹名称，不能使用 /、. 或 ..。") : ""
    }

    func panel(_ sender: Any, validate url: URL) throws {
        if invalidName {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteInvalidFileNameError,
                          userInfo: [NSLocalizedDescriptionKey: L("请输入有效的文件夹名称，不能使用 /、. 或 ..。")])
        }
    }

    func makeOverrides() -> ExtractionOverrides? {
        let folderPolicy: ContainingFolderPolicy
        if createFolderCheckbox.state == .on {
            guard let name = ContainingFolderPolicy.validName(folderNameField.stringValue) else { return nil }
            folderPolicy = .alwaysCreate(named: name)
        } else {
            folderPolicy = .extractLoose
        }
        let selectedIndex = conflictPopup.indexOfSelectedItem
        let choice = Self.policyChoices.indices.contains(selectedIndex) ? Self.policyChoices[selectedIndex] : .ask
        let conflictPolicy: ConflictPolicy
        switch choice {
        case .ask: conflictPolicy = .ask { await ConflictPrompt.decide($0) }
        case .keepBoth: conflictPolicy = .keepBoth
        case .overwrite: conflictPolicy = .overwrite
        case .skip: conflictPolicy = .skip
        }
        return ExtractionOverrides(
            folderPolicy: folderPolicy,
            conflictPolicy: conflictPolicy,
            skipSystemJunk: skipSystemJunk,
            revealAfterExtraction: revealCheckbox.state == .on
        )
    }
}

struct LocalProtectionProbe: Sendable {
    let firstVolumeURL: URL
    let fileVersion: FileVersion
    let capability: ArchiveProtectionCapability

    func checkSource() throws {
        try Task.checkCancellation()
        guard (try? FileVersion(firstVolumeURL)) == fileVersion else { throw ArchiveError.sourceChanged }
    }

    @concurrent
    fileprivate static func read(_ url: URL, password: SecurePassword?) async throws -> Self {
        try Task.checkCancellation()
        guard let first = ArchiveFileTypes.firstVolume(of: url)?.standardizedFileURL else { throw ArchiveError.unsupportedFormat }
        let version = try FileVersion(first)
        let opened = try await ArchiveEngine(configuration: .ephemeral).open(first, password: password)
        try Task.checkCancellation()
        guard opened.info.version == version else { throw ArchiveError.sourceChanged }
        let probe = Self(firstVolumeURL: first, fileVersion: version, capability: opened.protectionCapability)
        if opened.info.needsPassword {
            if password != nil { try await opened.validatePassword() }
            else if case .saveAsCopyOnly = probe.capability { throw ArchiveError.passwordRequired }
        }
        try probe.checkSource()
        return probe
    }
}

@MainActor
@Observable
final class AppModel {
    static let shared: AppModel = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-showcase") {
            return AppModel(passwordBook: PasswordBookStore(backend: InMemoryPasswordStorageBackend()))
        }
        #endif
        return AppModel()
    }()

    private let dropRouter = DropRouter()
    let dropOverlay = DropOverlayState()
    let passwordBook: PasswordBookStore
    let engine: ArchiveEngine
    private(set) var dragExports: [DragExportTaskView] = []
    func trackDragExport(_ session: DragExportSession, title: String, isEstimated: Bool) {
        dragExports.removeAll { !$0.isCancellable }
        dragExports.append(DragExportTaskView(title: title, session: session, isEstimated: isEstimated) { [weak self] id in
            self?.dismissDragExport(id)
        })
    }
    func dismissDragExport(_ id: UUID) {
        dragExports.removeAll { $0.id == id && !$0.isCancellable }
    }
    let sidebar = SidebarStore()
    private(set) var tabs: [WorkspaceTab]
    private(set) var selectedID: UUID
    private(set) var lastActiveID: UUID?
    private var lastActiveSessionID: UUID?
    var selectedTab: WorkspaceTab? { tabs.first { $0.id == selectedID } }
    var sessions: [DocumentSession] { tabs.compactMap(\.archive) }
    var currentBrowser: LocalBrowserSession? { selectedTab?.browser }
    var isWelcome: Bool { selectedTab?.isHome == true }
    var alwaysShowTabBar: Bool {
        get { _ = preferencesVersion; return AppPreferences.alwaysShowTabBar }
        set { AppPreferences.alwaysShowTabBar = newValue; preferencesVersion += 1 }
    }
    var showsTabBar: Bool {
        tabs.count > 1 || alwaysShowTabBar
    }
    var current: DocumentSession? {
        get { selectedTab?.archive }
        set {
            if let newValue { select(id: newValue.id) }
            else { showWelcome() }
        }
    }
    private var openSequence: Task<Void, Never>?
    private var protectionProbes: [UUID: Task<LocalProtectionProbe, Error>] = [:]
    private var fileIDs: [UUID: FileVersion] = [:]
    /// The most recently active open session, falling back to the last tab.
    var mostRecentSession: DocumentSession? {
        if let lastActiveSessionID, let match = sessions.first(where: { $0.id == lastActiveSessionID }) {
            return match
        }
        return sessions.last
    }
    /// Incremented whenever preferences read by toolbar menus/buttons mutate.
    private(set) var preferencesVersion = 0
    var appearanceMode: AppPreferences.AppearanceMode {
        _ = preferencesVersion
        return AppPreferences.appearanceMode
    }

    func setAppearance(_ mode: AppPreferences.AppearanceMode) {
        AppPreferences.appearanceMode = mode
        notifyPreferencesChanged()
        applyAppearance()
    }

    func toggleAppearance() {
        let current = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
        setAppearance(current == .darkAqua ? .light : .dark)
    }

    func applyAppearance() {
        let args = ProcessInfo.processInfo.arguments
        var mode = appearanceMode
        if let i = args.firstIndex(of: "-AppleInterfaceStyle"), args.indices.contains(i + 1),
           let override = AppPreferences.AppearanceMode(rawValue: args[i + 1].lowercased()) {
            mode = override
        }
        switch mode {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        for window in NSApp.windows {
            if let panel = window as? NSOpenPanel {
                panel.appearance = NSApp.appearance
                panel.accessoryView?.appearance = NSApp.appearance
            }
            window.contentView?.needsDisplay = true
            window.invalidateShadow()
        }
    }

    var hideSystemJunkInBrowser: Bool {
        get {
            _ = preferencesVersion
            return AppPreferences.hideSystemJunkInBrowser
        }
        set {
            AppPreferences.hideSystemJunkInBrowser = newValue
            notifyPreferencesChanged()
        }
    }

    func notifyPreferencesChanged() {
        preferencesVersion += 1
        for session in sessions { session.refreshBrowserPreferences() }
    }

    func resetAllPreferences() {
        AppPreferences.resetAll()
        sidebar.reset()
        notifyPreferencesChanged()
        applyAppearance()
    }
    @ObservationIgnored var didShowTempOpenHint = false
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
        if prompt == nil && pendingPrompts.isEmpty { prompt = next } else { pendingPrompts.append(next) }
    }
    var toast: Toast?
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    #if DEBUG
    var debugShowcaseCapsule: ShowcaseCapsuleState?
    var debugShowcaseConflict: ConflictDisplay?
    var debugShowcaseLockRemember: (save: Bool, label: String)?
    #endif

    init(engine: ArchiveEngine = ArchiveEngine(), passwordBook: PasswordBookStore = PasswordBookStore()) {
        self.passwordBook = passwordBook
        self.engine = engine
        let home = WorkspaceTab()
        tabs = [home]
        selectedID = home.id
        sidebar.onUnmount = { [weak self] url in
            for tab in self?.tabs ?? [] { tab.browser?.volumeRemoved(url) }
        }
        engine.recoverInterruptedEdits()
    }

    // MARK: Tabs

    func open(_ url: URL, password: SecurePassword? = nil, retryFailed: Bool = false) {
        let first = ArchiveFileTypes.firstVolume(of: url) ?? url
        openResolved(first, identity: try? FileVersion(first), password: password, retryFailed: retryFailed)
    }

    @discardableResult
    func openArchives(_ urls: [URL]) -> Task<Void, Never> {
        let previous = openSequence
        let task = Task { [weak self] in
            let resolved = await Task.detached(priority: .userInitiated) {
                ArchiveFileTypes.archives(in: urls).map { ($0, try? FileVersion($0)) }
            }.value
            await previous?.value
            guard !Task.isCancelled else { return }
            for (url, identity) in resolved {
                self?.openResolved(url, identity: identity, password: nil, retryFailed: true)
            }
        }
        openSequence = task
        return task
    }

    private func openResolved(_ url: URL, identity: FileVersion?, password: SecurePassword?, retryFailed: Bool) {
        ensureDocumentWindow()
        RecentArchives.note(url)
        if let existing = sessions.first(where: { session in
            if session.url.standardizedFileURL.path == url.standardizedFileURL.path { return true }
            guard !session.isNested, let prior = session.info?.version ?? fileIDs[session.id], let identity else { return false }
            return prior.device == identity.device && prior.inode == identity.inode
        }) {
            select(id: existing.id)
            if retryFailed, case .failed = existing.phase, !existing.busy, existing.lock == nil {
                existing.reopen(encoding: existing.currentEncoding)
            }
            return
        }
        let session = DocumentSession(url: url, in: self, password: password)
        fileIDs[session.id] = identity
        appendArchive(session)
    }

    private func appendArchive(_ session: DocumentSession) {
        if tabs.count == 1, isWelcome { tabs.removeAll() }
        tabs.append(WorkspaceTab(.archive(session)))
        select(id: session.id)
    }

    func newHomeTab() {
        let tab = WorkspaceTab()
        tabs.append(tab)
        select(id: tab.id)
    }

    func showWelcome() {
        if let home = tabs.first(where: \.isHome) { select(id: home.id) }
        else { newHomeTab() }
    }

    func openFolderInWorkspace(_ url: URL, forceNewTab: Bool = false) {
        guard url.isFileURL else { return }
        if !forceNewTab {
            if let browser = currentBrowser { browser.navigate(to: url); return }
            if current != nil, let existing = tabs.compactMap(\.browser).first(where: { $0.directory.path == url.path }) {
                select(id: existing.id)
                return
            }
        }
        let reuse = !forceNewTab && isWelcome
        let browser = LocalBrowserSession(directory: url, id: reuse ? selectedID : UUID())
        let tab = WorkspaceTab(.folder(browser))
        if reuse, let index = tabs.firstIndex(where: { $0.id == selectedID }) { tabs[index] = tab }
        else { tabs.append(tab) }
        select(id: tab.id)
    }

    func select(id: UUID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        if selectedID != id {
            current?.isRiskPopoverPresented = false
            currentBrowser?.setActive(false)
            if tabs.contains(where: { $0.id == selectedID }) { lastActiveID = selectedID }
            selectedID = id
        }
        currentBrowser?.setActive(true)
        if current != nil { lastActiveSessionID = id }
    }

    func selectTab(at index: Int) {
        if tabs.indices.contains(index) { select(id: tabs[index].id) }
    }
    func stepTab(delta: Int) {
        guard let i = tabs.firstIndex(where: { $0.id == selectedID }) else { return }
        selectTab(at: (i + delta % tabs.count + tabs.count) % tabs.count)
    }
    func stepFromCommand(_ direction: Int, event: NSEvent? = NSApp.currentEvent) {
        let responder = (event?.window ?? NSApp.keyWindow ?? MainAppWindow.document)?.firstResponder
        guard !Self.shouldSuppressArchiveShortcut(firstResponder: responder, event: event) else { return }
        stepTab(delta: direction)
    }
    func moveTab(fromOffsets indices: IndexSet, toOffset destination: Int) {
        guard indices.allSatisfy(tabs.indices.contains), (0...tabs.count).contains(destination) else { return }
        tabs.move(fromOffsets: indices, toOffset: destination)
    }
    func closeOthers(_ kept: DocumentSession) { closeOthers(keeping: kept.id) }
    func closeOthers(keeping id: UUID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        for tab in tabs where tab.id != id { close(id: tab.id) }
    }
    func closeTabsToRight(of id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        for tab in tabs.dropFirst(index + 1) { close(id: tab.id) }
    }
    private func notifyProtectedClose() {
        notify("info.circle", L("正在解压或修改压缩包，请等待完成或先取消任务。"))
    }
    func close(_ session: DocumentSession) { close(id: session.id) }
    func close(id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs[index]
        guard !tab.protectsClose else { notifyProtectedClose(); return }
        if tab.isHome && tabs.count == 1 { MainAppWindow.document?.performClose(nil); return }
        tab.browser?.setActive(false)
        tab.archive?.close()
        fileIDs[id] = nil
        tabs.remove(at: index)
        if tabs.isEmpty { tabs.append(WorkspaceTab()) }
        if selectedID == id { selectTab(at: min(index, tabs.count - 1)) }
        if lastActiveID == id { lastActiveID = nil }
        if lastActiveSessionID == id { lastActiveSessionID = current?.id }
    }

    enum CloseCommandOutcome: Equatable {
        case closedOtherWindow
        case protectedTab
        case closedTab
        case returnedToTab
        case closedMainWindow
    }

    @discardableResult
    func handleCloseCommand(
        keyWindow: NSWindow? = NSApp.keyWindow,
        closeWindow: ((NSWindow) -> Void)? = nil
    ) -> CloseCommandOutcome {
        let performClose = closeWindow ?? { $0.performClose(nil) }
        if let keyWindow, let docWindow = MainAppWindow.document, keyWindow !== docWindow {
            performClose(keyWindow)
            return .closedOtherWindow
        }
        if let current {
            close(current)
            return current.protectsClose ? .protectedTab : .closedTab
        }
        if currentBrowser != nil {
            close(id: selectedID)
            return .closedTab
        }
        if tabs.count > 1 {
            let resume = lastActiveID
            close(id: selectedID)
            if let resume { select(id: resume) }
            return .returnedToTab
        }
        if let target = keyWindow ?? MainAppWindow.document {
            performClose(target)
        }
        return .closedMainWindow
    }

    /// All sessions currently executing a foreground operation (across both active and background tabs).
    var activeSessionTasks: [DocumentSession] {
        sessions.filter { $0.activity != nil }
    }

    var hasActiveTasks: Bool {
        if zipTask != nil || !protectionProbes.isEmpty || sessions.contains(where: \.busy) { return true }
        if dragExports.contains(where: \.isCancellable) { return true }
        switch prompt {
        case let .queue(queue): return queue.isRunning
        case let .create(create): return create.isRunning
        default: return false
        }
    }

    func cancelAllActiveTasks() {
        for probe in protectionProbes.values { probe.cancel() }
        for job in zipJobs { job.worker.cancel() }
        for session in sessions where session.busy {
            session.cancel()
        }
        for export in dragExports where export.isCancellable {
            export.cancel()
        }
        switch prompt {
        case let .queue(queue): queue.cancel()
        case let .create(create): create.cancel()
        default: break
        }
    }

    // Write operations retain their busy state until ArchiveKit has rolled back
    // publication and removed its staging directories. Keep the main actor free.
    func cancelAndWaitForActiveTasks(timeout: Duration = .seconds(5)) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        cancelAllActiveTasks()
        while hasActiveTasks {
            guard ContinuousClock.now < deadline, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    static func isTextInputResponder(_ responder: NSResponder?) -> Bool {
        responder is NSTextView || responder is NSTextField
    }

    static func shouldSuppressArchiveShortcut(
        firstResponder: NSResponder? = NSApp.keyWindow?.firstResponder,
        event: NSEvent? = NSApp.currentEvent
    ) -> Bool {
        guard isTextInputResponder(firstResponder) else { return false }
        guard let event else { return true }
        return event.type == .keyDown && event.modifierFlags.contains(.command)
    }

    /// Something dropped on the window: archives open, anything else is to be archived.
    func receiveFiles(_ urls: [URL]) async {
        let batch = await Task.detached(priority: .userInitiated) { ArchiveFileTypes.classify(urls) }.value
        await openArchives(batch.archives).value
        if !batch.files.isEmpty { createArchive(inputs: batch.files) }
    }

    func receive(_ urls: [URL]) {
        _ = receive(DropInput(batchID: UUID().uuidString, urls: urls, target: .globalBlank))
    }

    @discardableResult
    func receive(_ input: DropInput) -> Bool {
        ensureDocumentWindow()
        if case let .archiveDirectory(id, nodeID) = input.target {
            guard let session = sessions.first(where: { $0.id == id }) else { return false }
            return session.drop(input.urls, into: nodeID, batchID: input.batchID, expectedVersion: input.archiveVersion, modifiers: input.modifiers)
        }
        let plan = dropRouter.accept(input)
        guard plan.action != .reject else { return false }
        if input.target == .tabBar {
            var files: [URL] = []
            for url in plan.files {
                if (try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])).map({ $0.isDirectory == true && $0.isSymbolicLink != true }) == true {
                    openFolderInWorkspace(url, forceNewTab: true)
                } else { files.append(url) }
            }
            if plan.extractArchives { extractAll(plan.archives) }
            else { for archive in plan.archives { open(archive) } }
            if !files.isEmpty { createArchive(inputs: files) }
            return true
        }
        if plan.extractArchives { extractAll(plan.archives) }
        else { for archive in plan.archives { open(archive) } }
        if !plan.files.isEmpty { createArchive(inputs: plan.files) }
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
        enqueuePrompt(.failure(failure, recovery: recovery))
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: Extraction

    /// Smart containing folder policy for explicit folder targets (`folder:`):
    /// avoids double-folder nesting when an archive already has a single top-level directory.
    static func smartFolderPolicy(for session: DocumentSession, selection: Set<Int>, skipSystemJunk: Bool = AppPreferences.skipSystemJunk) -> ContainingFolderPolicy {
        guard selection.isEmpty, AppPreferences.createContainingFolder, let info = session.info else {
            return .extractLoose
        }
        if info.topLevelItems(skippingSystemJunk: skipSystemJunk).count <= 1 {
            return .extractLoose
        }
        return .alwaysCreate(named: Naming.stem(of: session.url.lastPathComponent))
    }

    /// The Extract button: to the place the setting names, or wherever is picked.
    func extract(_ session: DocumentSession, scope: ExtractionScope, askingWhere: Bool = false) {
        guard session.validate(scope) else { return }
        switch askingWhere ? AppPreferences.Destination.ask : AppPreferences.Destination.current {
        case .besideArchive:
            session.extract(scope: scope, to: .besideArchive)
        case let .folder(url):
            extract(session, scope: scope, toFolder: url)
        case .ask:
            askDestination(for: session, scope: scope)
        }
    }

    /// Quick extraction into a chosen folder (Desktop, Downloads, Documents, recent 3, or fixed folder).
    func extract(_ session: DocumentSession, scope: ExtractionScope, toFolder folder: URL) {
        guard session.validate(scope) else { return }
        AppPreferences.recordExtractionDestination(folder)
        notifyPreferencesChanged()
        let overrides = ExtractionOverrides(folderPolicy: Self.smartFolderPolicy(for: session, selection: scope.ids))
        session.extract(scope: scope, to: .folder(folder), overrides: overrides)
    }

    struct DestinationPanelConfig: Equatable {
        let title: String
        let prompt: String
        let canChooseDirectories: Bool
        let canChooseFiles: Bool
        let canCreateDirectories: Bool
        let allowsMultipleSelection: Bool
        let directoryURL: URL
        let isAccessoryViewDisclosed: Bool
    }

    func destinationPanelConfig(for session: DocumentSession) -> DestinationPanelConfig {
        let directory = FileManager.default.fileExists(atPath: session.originDirectoryURL.path)
            ? session.originDirectoryURL
            : FileManager.default.homeDirectoryForCurrentUser
        return DestinationPanelConfig(
            title: L("解压到…"),
            prompt: L("解压"),
            canChooseDirectories: true,
            canChooseFiles: false,
            canCreateDirectories: true,
            allowsMultipleSelection: false,
            directoryURL: directory,
            isAccessoryViewDisclosed: true
        )
    }

    func makeDestinationPanel(for session: DocumentSession, selection: Set<Int>) -> (panel: NSOpenPanel, accessory: OpenPanelAccessoryController) {
        let config = destinationPanelConfig(for: session)
        let panel = NSOpenPanel()
        panel.appearance = NSApp.appearance
        panel.title = config.title
        panel.prompt = config.prompt
        panel.canChooseDirectories = config.canChooseDirectories
        panel.canChooseFiles = config.canChooseFiles
        panel.canCreateDirectories = config.canCreateDirectories
        panel.allowsMultipleSelection = config.allowsMultipleSelection
        panel.directoryURL = config.directoryURL

        let accessory = OpenPanelAccessoryController(session: session, selection: selection)
        panel.accessoryView = accessory.view
        panel.isAccessoryViewDisclosed = config.isAccessoryViewDisclosed
        panel.delegate = accessory
        return (panel, accessory)
    }

    /// Enhanced directory picker pre-positioned at the archive's parent folder with inline container, reveal, and conflict controls.
    private func askDestination(for session: DocumentSession, scope: ExtractionScope) {
        let target = session.snapshot(scope.ids)
        let (panel, accessory) = makeDestinationPanel(for: session, selection: scope.ids)

        Task { @MainActor in
            let response: NSApplication.ModalResponse
            if let window = MainAppWindow.document ?? NSApp.keyWindow ?? NSApp.mainWindow {
                response = await panel.beginSheetModal(for: window)
            } else {
                response = panel.runModal()
            }
            guard response == .OK, let folder = panel.url, let overrides = accessory.makeOverrides() else { return }
            guard session.validate(target), session.validate(scope) else { return }
            AppPreferences.recordExtractionDestination(folder)
            notifyPreferencesChanged()
            session.extract(scope: scope, to: .folder(folder), overrides: overrides)
        }
    }

    /// Builds the user-facing toast summary for an extraction report, including skipped system junk counts.
    static func extractionToast(for report: ExtractionReport, destination: URL) -> (symbol: String, text: String, showsReveal: Bool) {
        let name = destination.lastPathComponent
        let junkSuffix = report.skippedSystemJunkCount > 0
            ? " · " + L("已跳过 %lld 个系统文件", report.skippedSystemJunkCount)
            : ""
        if report.isComplete, report.publishedFiles == 0, report.skippedConflicts > 0 {
            return ("info.circle", L("已跳过全部同名文件") + junkSuffix, false)
        }
        if report.isComplete, report.publishedFiles == 0, report.skippedUnsafe + report.skippedLinks > 0 {
            return ("info.circle", L("没有可安全解压的项目") + junkSuffix, false)
        }
        if report.isComplete, report.publishedFiles == 0, report.skippedSystemJunkCount > 0 {
            return ("info.circle", L("已跳过 %lld 个系统文件", report.skippedSystemJunkCount), false)
        }
        if report.isComplete {
            let skipped = report.skippedUnsafe + report.skippedLinks
            var text = skipped > 0
                ? L("已解压 %@，其中 %lld 个不安全的项目已跳过", name, skipped)
                : L("已解压 %lld 个项目到“%@”", report.publishedFiles, name)
            if report.skippedConflicts > 0 { text += L("，跳过 %lld 个同名文件", report.skippedConflicts) }
            text += junkSuffix
            return ("checkmark.circle.fill", text, true)
        }
        return ("exclamationmark.triangle.fill", L("部分项目未能解压") + junkSuffix, true)
    }

    static func extractionToast(for outcome: ExtractionOutcome) -> (symbol: String, text: String, showsReveal: Bool) {
        extractionToast(for: outcome.report, destination: outcome.destination)
    }

    /// What became of an extraction: a word of success, and the problems if any.
    func extracted(_ outcome: ExtractionOutcome, revealOverride: Bool? = nil) {
        let report = outcome.report
        let toastInfo = Self.extractionToast(for: outcome)
        if !toastInfo.showsReveal {
            notify(toastInfo.symbol, toastInfo.text)
            return
        }
        if revealOverride ?? AppPreferences.revealAfterExtraction { reveal(outcome.destination) }
        if report.isComplete {
            notify(toastInfo.symbol, toastInfo.text, actionTitle: L("在 Finder 中显示")) { [reveal] in reveal(outcome.destination) }
        } else {
            var failure = Failure(
                title: L("已解压 %lld 个项目，%lld 个未能解压", report.publishedFiles, report.problems.count),
                message: L("压缩包可能有损坏，或磁盘空间不足。"), severity: .warning,
                details: report.problems.prefix(12).map { Failure.problem(path: $0.path, reason: $0.reason) }
            )
            if report.problems.count > 12 { failure.details.append(L("以及另外 %lld 个", report.problems.count - 12)) }
            show(failure)
            notify(toastInfo.symbol, toastInfo.text, actionTitle: L("在 Finder 中显示")) { [reveal] in reveal(outcome.destination) }
        }
    }

    private func ensureDocumentWindow() {
        if self === AppModel.shared { MainAppWindow.showIfNeeded() }
    }

    // A content-type whitelist alone cannot admit an arbitrary numbered part.
    @MainActor private final class ArchivePanelFilter: NSObject, NSOpenSavePanelDelegate {
        static let shared = ArchivePanelFilter()
        func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
            url.hasDirectoryPath || ArchiveFileTypes.isArchive(url)
        }
    }

    func chooseArchives() {
        ensureDocumentWindow()
        let panel = NSOpenPanel()
        panel.appearance = NSApp.appearance
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.delegate = ArchivePanelFilter.shared
        panel.directoryURL = recentsFolder()
        Task { @MainActor in
            guard panel.runModal() == .OK else { return }
            receive(panel.urls)
        }
    }

    /// Archives picked to be extracted all at once, without being opened.
    func chooseToExtract() {
        ensureDocumentWindow()
        let panel = NSOpenPanel()
        panel.appearance = NSApp.appearance
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.delegate = ArchivePanelFilter.shared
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

    func createArchive(inputs: [URL] = [], format: CreationRequest.Format? = nil, folder: URL? = nil) {
        ensureDocumentWindow()
        enqueuePrompt(.create(CreateModel(inputs: inputs, in: self, format: format, folder: folder)))
    }

    func toggleSidebarFromCommand() {
        guard let window = MainAppWindow.document, window.isVisible,
              NSApp.keyWindow == nil || NSApp.keyWindow === window,
              window.attachedSheet == nil, NSApp.modalWindow == nil else { return }
        withAnimation(.snappy(duration: 0.2)) {
            toggleSidebar(windowWidth: window.contentLayoutRect.width)
        }
    }

    func toggleSidebar(windowWidth: CGFloat = 1120) {
        sidebar.updateWindowWidth(windowWidth)
        sidebar.toggle()
        if sidebar.isVisible && windowWidth < 960 {
            current?.closeInspector()
            currentBrowser?.closeInspector()
        }
        NotificationCenter.default.post(name: .macUnzipRelayoutToolbar, object: nil)
    }

    func presentProtectionSheet(for session: DocumentSession) {
        guard session.canOperate else { return }
        enqueuePrompt(.protection(.session(session, archiveVersion: session.archiveVersion)))
    }

    func presentLocalProtectionSheet(for url: URL) {
        ensureDocumentWindow()
        enqueuePrompt(.protection(.localURL(url)))
    }

    var currentProtectionMenuTitle: String {
        if let session = current { return session.protectionMenuTitle }
        if let browser = currentBrowser, browser.selectedRows.count == 1, let row = browser.selectedRows.first, row.isArchive {
            let ext = row.url.pathExtension.lowercased()
            return (ext == "zip" || ext == "7z") ? L("加密或修改密码…") : L("另存为加密压缩包…")
        }
        return L("加密此压缩包…")
    }

    var canInvokeProtectionCommand: Bool {
        if current?.canOperate == true { return true }
        if let browser = currentBrowser, browser.selectedRows.count == 1, browser.selectedRows.first?.isArchive == true {
            return true
        }
        return false
    }

    func invokeCurrentProtectionCommand() {
        if let session = current {
            presentProtectionSheet(for: session)
        } else if let browser = currentBrowser, browser.selectedRows.count == 1, let row = browser.selectedRows.first, row.isArchive {
            presentLocalProtectionSheet(for: row.url)
        }
    }

    func openLocalArchivesInTabs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if urls.count > 10 {
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = L("确定要在新标签页打开 %lld 个压缩包吗？", urls.count)
            alert.informativeText = L("一次打开过多标签页可能会占用较多内存。")
            alert.addButton(withTitle: L("打开"))
            alert.addButton(withTitle: L("取消"))
            if let window = MainAppWindow.document, window.isVisible {
                window.makeKeyAndOrderFront(nil)
            }
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        openArchives(urls)
    }

    private(set) var finderExtensionStatus = FinderExtensionStatus()
    @ObservationIgnored private var finderRefresh: Task<Void, Never>?

    func refreshFinderExtensionStatus(
        query: @escaping @Sendable () -> (Bool, String?) = FinderExtensionStatus.query
    ) {
        finderRefresh?.cancel()
        let pending = FinderExtensionStatus()
        finderExtensionStatus = pending
        finderRefresh = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let updated = await Task.detached(priority: .userInitiated) {
                var result = pending
                let (enabled, output) = query()
                result.resolve(systemEnabled: enabled, output: output)
                return result
            }.value
            guard !Task.isCancelled else { return }
            self?.finderExtensionStatus = updated
        }
    }

    func openFinderExtensionSettings() { FIFinderSyncController.showExtensionManagementInterface() }

    func receiveFinderRequest(_ request: FinderActionPayload) async {
        let selection = await Task.detached(priority: .userInitiated) { () -> [URL]? in
            guard let urls = request.validatedURLs() else { return nil }
            switch request.action {
            case .compress, .compressZip: return urls
            case .open, .extractHere, .extractTo:
                let archives = ArchiveFileTypes.archives(in: urls)
                return archives.isEmpty ? nil : archives
            }
        }.value
        guard let selection else { show(MacUnzipAppDelegate.invalidSelection); return }
        UserDefaults.standard.set(Date(), forKey: FinderExtensionStatus.lastRequestKey)
        refreshFinderExtensionStatus()
        await performFinderAction(request.action, on: selection)
    }

    // The delegate serializes actions. A second sheet is never presented
    // underneath the first. Keep the session's own password retry and cancel UI.
    func performFinderAction(_ action: FinderAction, on urls: [URL]) async {
        guard let first = urls.first else { return }
        switch action {
        case .compress:
            createArchive(inputs: urls)
        case .compressZip:
            await quickZip(urls, folder: first.deletingLastPathComponent())
        case .open:
            await openArchives(urls).value
        case .extractHere, .extractTo:
            if urls.count == 1 {
                open(first, retryFailed: true)
                guard let session = current else { return }
                await waitForSession(session)
                guard sessions.contains(where: { $0 === session }), session.canOperate else { return }
                if action == .extractTo {
                    let target = session.snapshot([])
                    let (panel, accessory) = makeDestinationPanel(for: session, selection: [])
                    if AppPreferences.defaultConflictPolicy == .overwrite { accessory.conflictPopup.selectItem(at: 0) }
                    guard let folder = await chooseFinderDestination(panel),
                          let overrides = accessory.makeOverrides(), session.validate(target) else { return }
                    AppPreferences.recordExtractionDestination(folder)
                    notifyPreferencesChanged()
                    session.extract(scope: .all, to: .folder(folder), overrides: overrides)
                } else {
                    session.extract(scope: .all, to: .besideArchive,
                                    overrides: ExtractionOverrides(conflictPolicy: AppPreferences.finderConflictPolicy))
                }
                await waitForSession(session)
            } else {
                var destination = ExtractionDestination.besideArchive
                if action == .extractTo {
                    let panel = NSOpenPanel()
                    panel.title = L("统一解压到…")
                    panel.prompt = L("解压")
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.canCreateDirectories = true
                    panel.allowsMultipleSelection = false
                    panel.directoryURL = first.deletingLastPathComponent()
                    guard let folder = await chooseFinderDestination(panel) else { return }
                    AppPreferences.recordExtractionDestination(folder)
                    notifyPreferencesChanged()
                    destination = .into(folder)
                }
                let queue = ExtractionQueue(urls: urls, in: self, destination: destination, fromFinder: true)
                enqueuePrompt(.queue(queue))
                queue.start()
            }
        }
    }

    private func waitForSession(_ session: DocumentSession) async {
        let ready = Observations { !session.busy && session.lock == nil }
        for await idle in ready where idle { return }
    }

    #if DEBUG
    @ObservationIgnored var finderDestinationPicker: ((NSOpenPanel) -> URL?)?
    #endif
    private func chooseFinderDestination(_ panel: NSOpenPanel) async -> URL? {
        #if DEBUG
        if let finderDestinationPicker { return finderDestinationPicker(panel) }
        #endif
        guard let window = MainAppWindow.document, await panel.beginSheetModal(for: window) == .OK else { return nil }
        return panel.url
    }

    struct ZipTask: Identifiable {
        let id = UUID()
        let folder: URL
        let name: String
        let format: CreationRequest.Format
        var fraction: Double?
    }
    private var zipJobs: [(job: ZipTask, worker: Task<Void, Never>)] = []
    var zipTask: ZipTask? { zipJobs.first?.job }
    func cancelQuickZip() { zipJobs.first?.worker.cancel() }

    private func quickZip(_ urls: [URL], folder: URL) async {
        await quickCompress(urls, format: .zip, folder: folder)
    }

    func quickCompress(_ urls: [URL], format: CreationRequest.Format = .zip, folder: URL) async {
        let name = CreateModel.suggestedName(for: urls)
        let request = CreationRequest(folder: folder, name: name, format: format, inputs: urls)
        let job = ZipTask(folder: folder, name: name, format: format)
        let previous = zipJobs.last?.worker
        let worker = Task { [self] in
            await previous?.value
            defer { zipJobs.removeFirst() }
            guard !Task.isCancelled else { return }
            do {
                // ArchiveKit chooses a unique stem, tests the temporary archive and
                // publishes exclusively, including if another writer races us.
                let result = try await engine.create(request) { [weak self] update in
                    Task { @MainActor [weak self] in
                        if self?.zipTask?.id == job.id { self?.zipJobs[0].job.fraction = update.fraction }
                    }
                }
                let output = result.archives[0]
                RecentArchives.note(output)
                notify("checkmark.circle.fill", L("已创建「%@」", output.lastPathComponent),
                       actionTitle: L("在 Finder 中显示")) { [reveal] in reveal(output) }
            } catch {
                if let failure = Failure.from(error) { show(failure) }
                else { notify("xmark.circle", L("已取消")) }
            }
        }
        zipJobs.append((job, worker))
        await worker.value
    }

    /// Several archives, one after another, each next to where it is.
    func extractAll(_ urls: [URL], destination: ExtractionDestination = .besideArchive) {
        let archives = ArchiveFileTypes.archives(in: urls)
        guard !archives.isEmpty else { return }
        ensureDocumentWindow()
        enqueuePrompt(.queue(ExtractionQueue(urls: archives, in: self, destination: destination)))
    }

    /// An archive stored inside another one: unpacked for a moment, opened in its own tab.
    func openNested(_ entry: Entry, from session: DocumentSession) {
        let origin = session.originDirectoryURL
        session.unpack([entry.id], for: .nested) { [weak self] files in
            guard let self, let file = files.first else { return }
            do {
                let source = try NestedSource(file: file, name: entry.name)
                let nested = DocumentSession(source: source, origin: origin, in: self)
                appendArchive(nested)
            } catch {
                if let failure = Failure.from(error) { show(failure) }
            }
        }
    }
}

extension AppModel {
    enum LocalAction { case quickZip, compress, compressEncrypted, extractHere, extractTo }

    func openLocalRow(_ row: LocalRow) {
        guard currentBrowser?.rows.contains(row) == true else { return }
        if row.isDirectory { currentBrowser?.navigate(to: row.url) }
        else if row.isArchive { openArchives([row.url]) }
    }

    func performLocalAction(_ action: LocalAction) async {
        guard let browser = currentBrowser else { return }
        let rows = browser.selectedRows
        guard !rows.isEmpty else { return }
        let urls = rows.map(\.url)
        switch action {
        case .quickZip: await quickZip(urls, folder: browser.directory)
        case .compress: createArchive(inputs: urls)
        case .compressEncrypted:
            let create = CreateModel(inputs: urls, in: self, format: .zip)
            create.encrypt = true
            enqueuePrompt(.create(create))
        case .extractHere, .extractTo:
            guard rows.allSatisfy(\.isArchive) else { return }
            await performFinderAction(action == .extractHere ? .extractHere : .extractTo, on: urls)
        }
    }

    func probeProtection(_ url: URL, password: SecurePassword? = nil) async throws -> LocalProtectionProbe {
        try Task.checkCancellation()
        let id = UUID()
        let task = Task { try await LocalProtectionProbe.read(url, password: password) }
        protectionProbes[id] = task
        defer { protectionProbes[id] = nil }
        let probe = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
        if task.isCancelled { throw CancellationError() }
        try probe.checkSource()
        return probe
    }

    func rebuildLocalProtection(_ probe: LocalProtectionProbe, currentPassword: SecurePassword? = nil,
                                request: ProtectionRequest, saveToPasswordBook: Bool = false, label: String = "") async throws {
        try probe.checkSource()
        if case .unavailable = probe.capability { throw ArchiveError.editRejected("replacement unavailable") }
        if case .replaceOriginal = request.destination, case .saveAsCopyOnly = probe.capability {
            throw ArchiveError.editRejected("replacement unavailable")
        }
        // Never re-resolve a volume from the user's original path on submit.
        openResolved(probe.firstVolumeURL, identity: probe.fileVersion, password: nil, retryFailed: true)
        guard let session = current, !session.isNested,
              (session.info?.version ?? fileIDs[session.id]) == probe.fileVersion else { throw ArchiveError.sourceChanged }
        // A hidden-header archive stops at a lock. Waiting for lock == nil here
        // would require a second password prompt, even with a verified key.
        let operation = session.operationID
        if session.busy {
            for await idle in Observations({ !session.busy }) where idle { break }
        }
        try probe.checkSource()
        guard sessions.contains(where: { $0 === session }), session.operationID == operation,
              (session.info?.version ?? fileIDs[session.id]) == probe.fileVersion else { throw ArchiveError.sourceChanged }
        var verification: DocumentSession.PasswordVerification?
        if session.lock != nil || (session.info?.needsPassword == true &&
            (currentPassword != nil || !session.isPasswordVerifiedForProtection)) {
            guard let currentPassword else { throw ArchiveError.passwordRequired }
            verification = try await session.verifyAndAdoptPassword(currentPassword, expectedVersion: probe.fileVersion)
        }
        try probe.checkSource()
        guard session.info?.version == probe.fileVersion else { throw ArchiveError.sourceChanged }
        try session.rebuildProtection(request, expectedArchiveVersion: session.archiveVersion, verification: verification,
                                      saveToPasswordBook: saveToPasswordBook, label: label)
    }

    func chooseLocalFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = L("选择文件夹…")
        if panel.runModal() == .OK, let url = panel.url { openFolderInWorkspace(url) }
    }
    func openFilesPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
            NSWorkspace.shared.open(url)
        }
    }
}
