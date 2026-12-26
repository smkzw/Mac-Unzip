import AppKit
import ArchiveKit
import SwiftUI

@main
struct MacUnzipApp: App {
    @NSApplicationDelegateAdaptor(MacUnzipAppDelegate.self) private var appDelegate

    init() {
        UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": false])
    }

    var body: some Scene {
        Window("MacUnzip", id: "main") {
            RootView()
                .environment(AppModel.shared)
                .frame(minWidth: 840, minHeight: 480)
        }
        .defaultLaunchBehavior(.presented)
        .defaultSize(width: 1120, height: 720)
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            MacUnzipCommands()
        }
        Settings {
            SettingsView()
                .background(SettingsWindowBridge())
                .environment(AppModel.shared)
        }
    }
}

private struct SettingsWindowBridge: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Color.clear.onAppear {
            MainAppWindow.open = openWindow
            MacUnzipAppDelegate.shared?.wake()
        }
    }
}

private struct MacUnzipCommands: Commands {
    let model = AppModel.shared

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新建标签页") { model.newHomeTab() }
                .keyboardShortcut("t", modifiers: .command)
            Button("打开压缩包…") { model.chooseArchives() }
                .keyboardShortcut("o", modifiers: .command)
            Button("新建压缩包…") { model.createArchive() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .saveItem) {
            Button(!model.isWelcome ? L("关闭标签页") : (model.tabs.count > 1 ? L("关闭欢迎页") : L("关闭窗口"))) {
                model.handleCloseCommand()
            }
            .keyboardShortcut("w", modifiers: .command)
        }
        CommandGroup(after: .saveItem) {
            Divider()
            Button("快速解压到压缩包所在目录") {
                guard !AppModel.shouldSuppressArchiveShortcut() else { return }
                if let session = model.current {
                    session.extractBesideArchive()
                } else if model.currentBrowser?.selectedRows.isEmpty == false,
                          model.currentBrowser?.selectedRows.allSatisfy(\.isArchive) == true {
                    Task { await model.performLocalAction(.extractHere) }
                }
            }
            .keyboardShortcut("e", modifiers: [.command, .option])
            .disabled(model.current?.canExtractCurrentScope != true &&
                      !(model.currentBrowser?.selectedRows.isEmpty == false && model.currentBrowser?.selectedRows.allSatisfy(\.isArchive) == true))
            Button("解压到指定文件夹…") {
                guard !AppModel.shouldSuppressArchiveShortcut() else { return }
                if let session = model.current {
                    session.extractElsewhere()
                } else if model.currentBrowser?.selectedRows.isEmpty == false,
                          model.currentBrowser?.selectedRows.allSatisfy(\.isArchive) == true {
                    Task { await model.performLocalAction(.extractTo) }
                }
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(model.current?.canExtractCurrentScope != true &&
                      !(model.currentBrowser?.selectedRows.isEmpty == false && model.currentBrowser?.selectedRows.allSatisfy(\.isArchive) == true))
            Button("校验完整性…") { model.current?.verify() }
                .disabled(model.current?.canOperate != true)
            Button("添加到压缩包…") { model.current?.chooseFilesToAdd() }
                .disabled(model.current?.canEdit != true)
            Button(model.currentProtectionMenuTitle) {
                guard !AppModel.shouldSuppressArchiveShortcut() else { return }
                model.invokeCurrentProtectionCommand()
            }
            .keyboardShortcut("l", modifiers: [.command, .control])
            .disabled(!model.canInvokeProtectionCommand)
        }
        CommandGroup(after: .textEditing) {
            Button(model.currentBrowser != nil ? L("筛选当前文件夹") : L("搜索")) {
                NotificationCenter.default.post(name: .macUnzipFocusSearch, object: nil)
            }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(model.current?.isReady != true && model.currentBrowser == nil)
        }
        CommandGroup(replacing: .sidebar) {
            Button(model.sidebar.isVisible ? L("隐藏边栏") : L("显示边栏")) {
                model.toggleSidebarFromCommand()
            }
            .keyboardShortcut("s", modifiers: [.command, .option])
        }
        CommandGroup(after: .toolbar) {
            Button("切换浅色与深色外观") { model.toggleAppearance() }
            Button("跟随系统外观") { model.setAppearance(.system) }
            Divider()
            Button(model.alwaysShowTabBar ? L("隐藏标签栏") : L("显示标签栏")) {
                guard !AppModel.shouldSuppressArchiveShortcut() else { return }
                model.alwaysShowTabBar.toggle()
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(model.tabs.count > 1)
            Button("显示或隐藏预览面板") {
                if let session = model.current { session.toggleInspector() }
                else if let browser = model.currentBrowser { browser.toggleInspector() }
            }
            .keyboardShortcut("p", modifiers: [.command, .option])
            .disabled((model.current == nil || model.current?.lock != nil) && model.currentBrowser == nil)
            Divider()
            Button("刷新当前文件夹") {
                guard !AppModel.shouldSuppressArchiveShortcut() else { return }
                model.currentBrowser?.reload()
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(model.currentBrowser == nil)
            Button("显示隐藏文件") {
                guard !AppModel.shouldSuppressArchiveShortcut() else { return }
                model.currentBrowser?.showHiddenFiles.toggle()
            }
            .keyboardShortcut(".", modifiers: [.command, .shift])
            .disabled(model.currentBrowser == nil)
            Divider()
            Button("后退") {
                guard !AppModel.shouldSuppressArchiveShortcut() else { return }
                if let session = model.current { session.goBack() }
                else { model.currentBrowser?.goBack() }
            }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(model.current?.canGoBack != true && model.currentBrowser?.canGoBack != true)
            Button("前进") {
                guard !AppModel.shouldSuppressArchiveShortcut() else { return }
                if let session = model.current { session.goForward() }
                else { model.currentBrowser?.goForward() }
            }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(model.current?.canGoForward != true && model.currentBrowser?.canGoForward != true)
            Divider()
            Button("下一个标签页") { model.stepFromCommand(1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled(model.tabs.count < 2)
            Button("上一个标签页") { model.stepFromCommand(-1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled(model.tabs.count < 2)
            ForEach(1..<10, id: \.self) { index in
                Button(L("切换到第 %lld 个标签页", index)) {
                    guard !AppModel.shouldSuppressArchiveShortcut() else { return }
                    if index == 9 { model.selectTab(at: model.tabs.count - 1) }
                    else { model.selectTab(at: index - 1) }
                }
                .keyboardShortcut(KeyEquivalent(Character("\(index)")), modifiers: .command)
                .disabled(model.tabs.count < 2 || (index != 9 && index > model.tabs.count))
            }
        }
    }
}

/// Lets AppKit open the window from outside SwiftUI.
@MainActor
enum MainAppWindow {
    static var open: OpenWindowAction?
    #if DEBUG
    static var openSettings: OpenSettingsAction?
    #endif
    private static weak var attachedDocument: NSWindow?
    // On a URL launch SwiftUI can create its scene before the drop adapter
    // attaches. Match the actual Window(id:) and never a settings or panel window.
    static var document: NSWindow? {
        get {
            attachedDocument ?? NSApp.windows.first { $0.identifier?.rawValue == "main" && ($0.isVisible || $0.isMiniaturized) }
        }
        set { attachedDocument = newValue }
    }

    static func showIfNeeded() {
        if document?.isVisible != true || document?.isMiniaturized == true { show() }
    }

    static func show() {
        NSApp.unhide(nil)
        if let window = document, window.isVisible || window.isMiniaturized {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            window.attachedSheet?.makeKeyAndOrderFront(nil)
        } else {
            open?(id: "main")
            // A cached scene may be ordered back in without moving the drop view.
            if let window = document { MacUnzipAppDelegate.shared?.installCloseGuard(on: window) }
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}

@MainActor
final class MacUnzipAppDelegate: NSObject, NSApplicationDelegate {
    private(set) static weak var shared: MacUnzipAppDelegate?
    private enum Request {
        case files([URL]), finder(FinderActionPayload), failure(Failure)
    }
    private var pending: [Request] = []
    private var history = FinderRequestHistory(defaults: .standard)
    private var launched = false
    private var draining = false
    private let services = ArchiveServiceProvider()
    fileprivate private(set) var terminationPending = false
    var closeGuard: MainWindowCloseGuard?
    private var sidebarKeyMonitor: Any?

    @objc func toggleSidebar(_ sender: Any?) {
        AppModel.shared.toggleSidebarFromCommand()
    }

    override init() {
        super.init()
        Self.shared = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppModel.shared.applyAppearance()
        // AppKit may remap the shortcut to its hidden toggleSidebar: menu
        // item on refresh. Consume a matching key before either menu fires.
        sidebarKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.modifierFlags.intersection([.command, .option, .shift, .control]) == [.command, .option],
                  event.keyCode == 1 || event.charactersIgnoringModifiers?.lowercased() == "s",
                  let self, let window = MainAppWindow.document, (event.window ?? NSApp.keyWindow) === window,
                  window.attachedSheet == nil, NSApp.modalWindow == nil else { return event }
            // An untargeted toggleSidebar: is swallowed by SwiftUI's window.
            if !event.isARepeat { self.toggleSidebar(event) }
            return nil
        }
        NSApp.servicesProvider = services
        Scratch.prepare()
        launched = true
        NotificationCenter.default.addObserver(self, selector: #selector(windowStateChanged(_:)),
            name: NSWindow.didEndSheetNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(windowStateChanged(_:)),
            name: NSWindow.didBecomeKeyNotification, object: nil)
        wake()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        AppModel.shared.refreshFinderExtensionStatus()
        windowReady()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let sidebarKeyMonitor { NSEvent.removeMonitor(sidebarKeyMonitor) }
        DragExportSession.cleanUpOnTermination()
        Scratch.purge()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        if !files.isEmpty { pending.append(.files(files)) }
        for url in urls where url.scheme == "macunzip" {
            if let request = FinderActionPayload.decode(url) {
                if history.accept(request) { pending.append(.finder(request)) }
            } else if url == FinderActionPayload.fallback || url == FinderActionPayload.unavailable {
                pending.append(.failure(Failure(
                    title: url == FinderActionPayload.fallback ? L("所选文件数量过多") : L("无法传送所选文件"),
                    message: L("请在 Finder 右键选择「服务 → 用 Mac 解霸…」整批处理。"))))
            } else {
                pending.append(.failure(Self.invalidSelection))
            }
        }
        wake()
    }

    static var invalidSelection: Failure {
        Failure(title: L("无法读取所选文件。"), message: L("请在 Finder 中重新选择本地文件或文件夹后再试。"))
    }

    func receiveService(_ request: FinderActionPayload) {
        pending.append(.finder(request))
        Task { @MainActor in wake() }
    }

    /// One window is the whole app: with it closed there is nothing to come back to.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if terminationPending { return .terminateLater }
        if closeGuard?.isClosing == true { return .terminateCancel }
        guard AppModel.shared.hasActiveTasks else { return .terminateNow }
        guard Self.confirmDiscardActiveTasks(forQuit: true, window: MainAppWindow.document) else {
            return .terminateCancel
        }
        terminationPending = true
        Task { @MainActor in
            let cleaned = await AppModel.shared.cancelAndWaitForActiveTasks()
            terminationPending = false
            sender.reply(toApplicationShouldTerminate: cleaned)
            if !cleaned { wake() }
        }
        return .terminateLater
    }

    func installCloseGuard(on window: NSWindow) {
        if window.delegate is MainWindowCloseGuard { return }
        let guardProxy = MainWindowCloseGuard(wrapping: window.delegate, for: window)
        closeGuard = guardProxy
        window.delegate = guardProxy
    }

    static func confirmDiscardActiveTasks(forQuit: Bool, window: NSWindow?) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("仍有任务正在进行")
        alert.informativeText = forQuit
            ? L("现在退出会中断正在进行的任务，并清理未完成的临时文件。")
            : L("关闭窗口会中断正在进行的任务，并清理未完成的临时文件。")
        alert.addButton(withTitle: L("继续运行"))
        let confirmButton = alert.addButton(withTitle: forQuit ? L("仍然退出") : L("仍然关闭"))
        confirmButton.hasDestructiveAction = true
        if let window, window.isVisible {
            window.makeKeyAndOrderFront(nil)
        }
        return alert.runModal() == .alertSecondButtonReturn
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainAppWindow.showIfNeeded()
        return false
    }

    func windowContentAppeared() {
        wake()
        #if DEBUG
        applyDebugShowcase()
        #endif
    }

    fileprivate func wake() {
        guard launched, !pending.isEmpty else { return }
        MainAppWindow.show()
        windowReady()
    }

    // Wait for a real document window and for the previous sheet to dismiss.
    // Window notifications resume the FIFO without a launch timeout.
    @objc private func windowStateChanged(_ notification: Notification) { windowReady() }

    func windowReady() {
        guard launched, !draining, !pending.isEmpty else { return }
        draining = true
        Task { @MainActor in
            defer { draining = false }
            let model = AppModel.shared
            while !terminationPending, closeGuard?.isClosing != true, !pending.isEmpty, let window = MainAppWindow.document,
                  window.isVisible, !window.isMiniaturized, window.attachedSheet == nil,
                  model.prompt == nil {
                installCloseGuard(on: window)
                switch pending.removeFirst() {
                case let .files(files): await model.receiveFiles(files)
                case let .failure(failure): model.show(failure)
                case let .finder(request):
                    await model.receiveFinderRequest(request)
                }
            }
        }
    }

    #if DEBUG
    private func applyDebugShowcase() {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "--ui-showcase") else { return }
        let flags = Array(args.dropFirst(idx + 1))
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            let model = AppModel.shared
            for flag in flags {
                if flag.hasPrefix("lock-remember=") {
                    model.debugShowcaseLockRemember = (true, String(flag.dropFirst(14)))
                }
            }
            for flag in flags {
                if flag.hasPrefix("open=") {
                    let paths = flag.dropFirst(5).split(separator: ",").map { URL(fileURLWithPath: String($0)) }
                    for path in paths where FileManager.default.fileExists(atPath: path.path) {
                        model.open(path)
                    }
                    if let first = paths.first {
                        model.current = model.sessions.first { $0.url.standardizedFileURL.path == first.standardizedFileURL.path }
                    }
                }
            }
            if let session = model.current {
                for _ in 0..<60 where !session.isReady && session.lock == nil {
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
            for flag in flags {
                if flag == "no-preview" { model.current?.showsPreview = false }
                else if flag == "open-preview" { model.current?.showsPreview = true }
                else if flag == "gallery" || flag == "grid" { model.current?.viewMode = .grid }
                else if flag == "show-welcome" { model.showWelcome() }
                else if flag == "select-last-tab" { model.current = model.sessions.last }
                else if flag == "sidebar=show" { model.sidebar.userVisible = true }
                else if flag == "sidebar=hide" { model.sidebar.userVisible = false }
                else if flag.hasPrefix("select-tab="), let idx = Int(flag.dropFirst(11)) {
                    model.selectTab(at: idx)
                } else if flag.hasPrefix("open-folder=") {
                    let folderPath = String(flag.dropFirst(12))
                    let folderURL = URL(fileURLWithPath: folderPath, isDirectory: true)
                    model.openFolderInWorkspace(folderURL)
                    if let browser = model.currentBrowser {
                        for _ in 0..<80 where browser.phase != .ready {
                            try? await Task.sleep(for: .milliseconds(40))
                        }
                    }
                } else if flag == "local-filter=archives" {
                    model.currentBrowser?.filter = .archivesOnly
                } else if flag.hasPrefix("local-select="), let browser = model.currentBrowser {
                    let needle = String(flag.dropFirst(13))
                    for _ in 0..<40 where browser.phase != .ready {
                        try? await Task.sleep(for: .milliseconds(40))
                    }
                    if let row = browser.rows.first(where: { $0.name.contains(needle) }) {
                        browser.selection = [row.id]
                    }
                } else if flag == "local-preview" {
                    model.currentBrowser?.showsPreview = true
                } else if flag == "open-password-sheet" {
                    if let session = model.current {
                        for _ in 0..<60 where !session.canOperate {
                            try? await Task.sleep(for: .milliseconds(40))
                        }
                        model.presentProtectionSheet(for: session)
                    } else if let browser = model.currentBrowser, let row = browser.selectedRows.first, row.isArchive {
                        model.presentLocalProtectionSheet(for: row.url)
                    }
                }
                else if flag == "conflict-real" {
                    let item = ConflictDisplay(
                        sourceName: "01_Clinical_Protocol_V5.2.pdf",
                        sourceSize: 5_033_164,
                        sourceModified: Date(timeIntervalSince1970: 1_796_636_100),
                        destination: FileManager.default.homeDirectoryForCurrentUser
                            .appendingPathComponent("Downloads/MG-K10/01_Clinical_Protocol_V5.2.pdf"),
                        destinationSize: 4_823_449,
                        destinationModified: Date(timeIntervalSince1970: 1_796_134_800),
                        isDirectory: false,
                        sourceIsDirectory: false,
                        sourceItemCount: nil,
                        destinationItemCount: nil
                    )
                    Task { @MainActor in
                        _ = await ConflictPrompt.decide(item)
                    }
                }
                else if flag.hasPrefix("select="), let session = model.current {
                    let needle = String(flag.dropFirst(7))
                    if let row = session.rows.first(where: { $0.name.contains(needle) }) {
                        session.selection = [row.id]
                    }
                } else if flag == "capsule" {
                    model.debugShowcaseCapsule = ShowcaseCapsuleState(expanded: false)
                } else if flag == "capsule-expanded" {
                    model.debugShowcaseCapsule = ShowcaseCapsuleState(expanded: true)
                } else if flag == "drop-shield" {
                    let sample = model.current?.url ?? URL(fileURLWithPath: "/tmp/archive.zip")
                    let plan = DropPlan(
                        action: .openTabs,
                        affectedURLs: [sample],
                        targetDirectory: nil,
                        feedback: L("释放以打开「%@」", sample.lastPathComponent),
                        reason: nil,
                        archiveVersion: 0,
                        extractArchives: false
                    )
                    model.dropOverlay.update(plan: plan, hoveredFolderNodeID: nil, sessionID: model.current?.id)
                } else if flag.hasPrefix("size=") {
                    let parts = flag.dropFirst(5).split(separator: "x").compactMap { Double($0) }
                    if parts.count == 2, let win = NSApp.windows.first(where: { $0.isVisible && $0.identifier?.rawValue != "macOS-settings" }) {
                        win.makeKeyAndOrderFront(nil)
                        NSApp.activate(ignoringOtherApps: true)
                        win.setContentSize(NSSize(width: parts[0], height: parts[1]))
                        win.center()
                        try? await Task.sleep(for: .milliseconds(150))
                        win.setContentSize(NSSize(width: parts[0] + 1, height: parts[1]))
                        win.setContentSize(NSSize(width: parts[0], height: parts[1]))
                        win.toolbar?.validateVisibleItems()
                        win.contentView?.superview?.needsLayout = true
                        win.contentView?.superview?.layoutSubtreeIfNeeded()
                    }
                } else if flag == "extract-menu" {
                    AppPreferences.recordExtractionDestination(
                        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
                    )
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(300))
                        NotificationCenter.default.post(name: .macUnzipOpenExtractMenu, object: nil)
                    }
                } else if flag == "conflict" {
                    model.debugShowcaseConflict = ConflictDisplay(
                        sourceName: "01_Clinical_Protocol_V5.2.pdf",
                        sourceSize: 5_033_164,
                        sourceModified: Date(timeIntervalSince1970: 1_796_636_100),
                        destination: FileManager.default.homeDirectoryForCurrentUser
                            .appendingPathComponent("Downloads/MG-K10/01_Clinical_Protocol_V5.2.pdf"),
                        destinationSize: 4_823_449,
                        destinationModified: Date(timeIntervalSince1970: 1_796_134_800),
                        isDirectory: false
                    )
                } else if flag == "conflict-mixed" {
                    model.debugShowcaseConflict = ConflictDisplay(
                        sourceName: "01_Clinical_Protocol_V5.2",
                        sourceSize: 5_033_164,
                        sourceModified: Date(timeIntervalSince1970: 1_796_636_100),
                        destination: FileManager.default.homeDirectoryForCurrentUser
                            .appendingPathComponent("Downloads/MG-K10/01_Clinical_Protocol_V5.2"),
                        destinationSize: 4_823_449,
                        destinationModified: Date(timeIntervalSince1970: 1_796_134_800),
                        isDirectory: true,
                        sourceIsDirectory: false,
                        sourceItemCount: nil,
                        destinationItemCount: 12
                    )
                } else if flag.hasPrefix("fixed-folder=") {
                    let path = String(flag.dropFirst(13))
                    AppPreferences.defaultExtractAction = .fixedFolder(URL(fileURLWithPath: path, isDirectory: true))
                    model.notifyPreferencesChanged()
                } else if flag == "select-multi", let session = model.current {
                    if session.rows.count == 1, session.rows[0].isDirectory {
                        session.enter(session.rows[0].id)
                        for _ in 0..<40 where session.rows.count < 2 {
                            try? await Task.sleep(for: .milliseconds(25))
                        }
                    }
                    session.selection = Set(session.rows.prefix(2).map(\.id))
                } else if flag == "open-panel" {
                    Task { @MainActor in
                        MainAppWindow.show()
                        try? await Task.sleep(for: .milliseconds(350))
                        model.current?.extractElsewhere()
                    }
                } else if flag == "show-info" {
                    model.current?.inspectorTab = .info
                    model.current?.showsPreview = true
                } else if flag == "open-risk-popover" {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(350))
                        model.current?.isRiskPopoverPresented = true
                    }
                } else if flag == "focus-extract-menu" {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(350))
                        NotificationCenter.default.post(name: .macUnzipFocusExtractMenu, object: nil)
                    }
                } else if flag.hasPrefix("open-create=") {
                    let paths = flag.dropFirst(12).split(separator: ",").map { URL(fileURLWithPath: String($0)) }.filter { FileManager.default.fileExists(atPath: $0.path) }
                    if !paths.isEmpty {
                        model.createArchive(inputs: paths)
                    }
                } else if flag.hasPrefix("open-queue=") {
                    let paths = flag.dropFirst(11).split(separator: ",").map { URL(fileURLWithPath: String($0)) }.filter { FileManager.default.fileExists(atPath: $0.path) }
                    if !paths.isEmpty {
                        model.extractAll(paths)
                    }
                } else if flag == "queue-start" {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(250))
                        if case let .queue(queue) = model.prompt {
                            queue.start()
                        }
                    }
                } else if flag.hasPrefix("lock-remember=") {
                    continue
                } else if flag.hasPrefix("seed-book=") {
                    guard model.passwordBook.usesMemoryBackend else { continue }
                    let rawLabels = String(flag.dropFirst(10)).split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                    for (index, label) in rawLabels.enumerated() {
                        if let entry = try? model.passwordBook.save(password: "demo-secret-\(index + 1)", label: label),
                           index == 0 {
                            try? model.passwordBook.recordHit(id: entry.id, at: Date(timeIntervalSinceNow: -120))
                        }
                    }
                } else if flag == "open-settings" {
                    Task { @MainActor in
                        NSApp.activate(ignoringOtherApps: true)
                        try? await Task.sleep(for: .milliseconds(150))
                        if let openSettings = MainAppWindow.openSettings {
                            openSettings()
                        } else {
                            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                        }
                        for _ in 0..<25 {
                            if let settingsWin = NSApp.windows.first(where: { $0 !== MainAppWindow.document && $0.isVisible && abs($0.frame.width - 820) < 40 }) {
                                settingsWin.appearance = NSApp.appearance
                                settingsWin.makeKeyAndOrderFront(nil)
                                break
                            }
                            try? await Task.sleep(for: .milliseconds(100))
                        }
                    }
                } else if flag == "create-empty-tar" {
                    let cm = CreateModel(inputs: [], in: model, format: .tar)
                    model.enqueuePrompt(.create(cm))
                } else if flag == "queue-mixed" {
                    let paths = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("queue-paths=") }
                        .map { $0.dropFirst(12).split(separator: ",").map { URL(fileURLWithPath: String($0)) } } ?? []
                    if !paths.isEmpty {
                        let q = ExtractionQueue(urls: paths, in: model, destination: .besideArchive)
                        model.enqueuePrompt(.queue(q))
                        q.start()
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(900))
                            if let lockedIdx = q.jobs.firstIndex(where: { if case .locked = $0.state { return true }; return false }) {
                                if let secondLocked = q.jobs.indices.last(where: { idx in
                                    guard idx != lockedIdx else { return false }
                                    if case .locked = q.jobs[idx].state { return true }
                                    return false
                                }) {
                                    q.skip(secondLocked)
                                }
                            }
                        }
                    }
                } else if flag.hasPrefix("ctx-list-row="), let session = model.current {
                    let needle = String(flag.dropFirst(13))
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(600))
                        guard let win = MainAppWindow.document,
                              let table = Self.findTable(in: win.contentView),
                              let idx = session.rows.firstIndex(where: { $0.name.contains(needle) }) else { return }
                        session.select(session.rows[idx].id)
                        table.reloadData()
                        win.contentView?.layoutSubtreeIfNeeded()
                        let rect = table.rect(ofRow: idx)
                        let pt = NSPoint(x: rect.minX + 140, y: rect.midY)
                        if let menu = ArchiveContextMenuBuilder.itemMenu(for: session, ids: [session.rows[idx].id]) {
                            menu.popUp(positioning: nil, at: pt, in: table)
                        }
                    }
                } else if flag == "ctx-list-blank", let session = model.current {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(600))
                        guard let win = MainAppWindow.document,
                              let table = Self.findTable(in: win.contentView),
                              let first = session.rows.first else { return }
                        session.select(first.id)
                        table.reloadData()
                        win.contentView?.layoutSubtreeIfNeeded()
                        let lastRowMaxY = table.rect(ofRow: max(0, session.rows.count - 1)).maxY
                        let pt = NSPoint(x: 160, y: min(table.bounds.maxY - 24, max(lastRowMaxY + 40, 180)))
                        if let event = NSEvent.mouseEvent(
                            with: .rightMouseDown,
                            location: table.convert(pt, to: nil),
                            modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime,
                            windowNumber: win.windowNumber,
                            context: nil,
                            eventNumber: 99,
                            clickCount: 1,
                            pressure: 1
                        ), let menu = table.menu(for: event) {
                            menu.popUp(positioning: nil, at: pt, in: table)
                        }
                    }
                } else if flag.hasPrefix("ctx-unsafe="), let session = model.current {
                    let needle = String(flag.dropFirst(11))
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(600))
                        guard let win = MainAppWindow.document,
                              let table = Self.findTable(in: win.contentView),
                              let idx = session.rows.firstIndex(where: { $0.name.contains(needle) }) else { return }
                        session.select(session.rows[idx].id)
                        table.reloadData()
                        win.contentView?.layoutSubtreeIfNeeded()
                        let rect = table.rect(ofRow: idx)
                        let pt = NSPoint(x: rect.minX + 140, y: rect.midY)
                        if let menu = ArchiveContextMenuBuilder.itemMenu(for: session, ids: [session.rows[idx].id]) {
                            menu.popUp(positioning: nil, at: pt, in: table)
                        }
                    }
                }
            }
        }
    }

    private static func findTable(in view: NSView?) -> NSTableView? {
        guard let view else { return nil }
        if let table = view as? NSTableView { return table }
        for child in view.subviews {
            if let found = findTable(in: child) { return found }
        }
        return nil
    }
    #endif
}

@MainActor
final class MainWindowCloseGuard: NSObject, NSWindowDelegate {
    // Keep forwarding any callbacks AppKit already registered until the proxy is released.
    private nonisolated(unsafe) let originalDelegate: (any NSWindowDelegate)?
    weak var guardedWindow: NSWindow?

    init(wrapping original: (any NSWindowDelegate)?, for window: NSWindow) {
        self.originalDelegate = original
        self.guardedWindow = window
        super.init()
    }

    override func responds(to aSelector: Selector!) -> Bool {
        if super.responds(to: aSelector) { return true }
        return originalDelegate?.responds(to: aSelector) == true
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if aSelector != #selector(NSWindowDelegate.windowShouldClose(_:)),
           aSelector != #selector(NSWindowDelegate.windowWillClose(_:)),
           let target = originalDelegate, target.responds(to: aSelector) {
            return target
        }
        return super.forwardingTarget(for: aSelector)
    }

    private(set) var isClosing = false

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !isClosing, MacUnzipAppDelegate.shared?.terminationPending != true else { return false }
        guard AppModel.shared.hasActiveTasks else {
            return originalDelegate?.windowShouldClose?(sender) ?? true
        }
        guard MacUnzipAppDelegate.confirmDiscardActiveTasks(forQuit: false, window: sender) else { return false }
        isClosing = true
        Task { @MainActor in
            let cleaned = await AppModel.shared.cancelAndWaitForActiveTasks()
            isClosing = false
            if cleaned, sender.delegate === self { sender.performClose(nil) }
            MacUnzipAppDelegate.shared?.wake()
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        if MainAppWindow.document === guardedWindow { MainAppWindow.document = nil }
        if guardedWindow?.delegate === self { guardedWindow?.delegate = originalDelegate }
        originalDelegate?.windowWillClose?(notification)
        if MacUnzipAppDelegate.shared?.closeGuard === self {
            MacUnzipAppDelegate.shared?.closeGuard = nil
        }
    }
}

/// Copy the entire selection before returning to Services. Validation and
/// filesystem work happen later, in the same FIFO as FinderSync.
@MainActor
final class ArchiveServiceProvider: NSObject {
    private let submit: (FinderActionPayload) -> Void

    init(submit: @escaping (FinderActionPayload) -> Void = { MacUnzipAppDelegate.shared?.receiveService($0) }) {
        self.submit = submit
    }

    @objc(openArchiveFromService:userData:error:)
    func openArchiveFromService(_ board: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>?) {
        receive(.open, board, error)
    }

    @objc(extractHereFromService:userData:error:)
    func extractHereFromService(_ board: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>?) {
        receive(.extractHere, board, error)
    }

    @objc(compressZipFromService:userData:error:)
    func compressZipFromService(_ board: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>?) {
        receive(.compressZip, board, error)
    }

    private func receive(_ action: FinderAction, _ board: NSPasteboard, _ error: AutoreleasingUnsafeMutablePointer<NSString?>?) {
        guard let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty, board.pasteboardItems?.count == urls.count,
              urls.allSatisfy({ $0.isFileURL && ($0.host ?? "").isEmpty }) else {
            error?.pointee = L("无法读取所选文件。") as NSString
            return
        }
        submit(FinderActionPayload(action: action, paths: urls.map(\.path)))
    }
}

// MARK: - Window

/// The single application window powered by macOS 26 native Unified Toolbar,
/// seamless full-bleed content, optional 32pt tab strip (>=2 documents),
/// full-window AppKit drop routing, and floating Liquid Glass task overlays.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    #if DEBUG
    @Environment(\.openSettings) private var openSettings
    #endif
    @State private var windowWidth: CGFloat = 1120

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            if model.sidebar.isVisible {
                SidebarView(sidebar: model.sidebar)
                    .frame(width: model.sidebar.displayWidth)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                SidebarResizeDivider(sidebar: model.sidebar)
                    .zIndex(2)
            }
            VStack(spacing: 0) {
                if model.showsTabBar {
                    Rule()
                    WorkspaceTabBar()
                        .layoutPriority(1)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    Rule()
                } else if model.current != nil || model.currentBrowser != nil {
                    Rule()
                }
                if let current = model.current {
                    DocumentView(session: current)
                        .id(current.id)
                } else if let browser = model.currentBrowser {
                    LocalFolderView(browser: browser)
                        .id(browser.id)
                } else {
                    WelcomeView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                Theme.canvas.ignoresSafeArea(.container, edges: .top)
            }
            .overlay(alignment: .bottom) {
                FloatingTaskOverlay()
                    .padding(.bottom, (model.current != nil || model.currentBrowser != nil) ? Theme.statusBarHeight + 14 : 18)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            WindowDropAdapter(model: model)
        }
        .overlay {
            DropShieldOverlay(state: model.dropOverlay, hasStatusBar: model.current != nil || model.currentBrowser != nil)
        }
        .overlay {
            #if DEBUG
            if let item = model.debugShowcaseConflict {
                ZStack {
                    Color.black.opacity(0.28)
                    ConflictSheetView(display: item) { _ in
                        model.debugShowcaseConflict = nil
                    }
                    .clipShape(.rect(cornerRadius: Theme.radiusLG, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.radiusLG, style: .continuous).strokeBorder(Theme.rimBorder, lineWidth: 1))
                    .shadow(color: Color.black.opacity(0.32), radius: 28, y: 14)
                }
            }
            #endif
        }
        .animation(.snappy(duration: 0.22), value: model.showsTabBar)
        .animation(.snappy(duration: 0.20), value: model.sidebar.isVisible)
        .animation(.snappy(duration: 0.24), value: model.toast == nil)
        .foregroundStyle(Theme.ink)
        .buttonStyle(SecondaryButtonStyle())
        .toolbar {
            RootToolbar(windowWidth: windowWidth)
        }
        .canvasWindow(unifiedToolbar: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
            windowWidth = $0
            model.sidebar.updateWindowWidth($0)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didHideNotification)) { _ in
            model.currentBrowser?.setActive(false)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didUnhideNotification)) { _ in
            model.currentBrowser?.setActive(true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMiniaturizeNotification)) { event in
            if event.object as? NSWindow === MainAppWindow.document { model.currentBrowser?.setActive(false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didDeminiaturizeNotification)) { event in
            if event.object as? NSWindow === MainAppWindow.document { model.currentBrowser?.setActive(true) }
        }
        .onDisappear { model.currentBrowser?.setActive(false) }
        .onAppear { model.currentBrowser?.setActive(true) }
        .onChange(of: windowWidth < 960) { _, _ in relayoutToolbar() }
        .onChange(of: windowWidth < 1080) { _, _ in relayoutToolbar() }
        .onChange(of: windowWidth < 1160) { _, _ in relayoutToolbar() }
        .onChange(of: model.sidebar.isVisible) { _, _ in relayoutToolbar() }
        .onChange(of: model.sidebar.width) { _, _ in relayoutToolbar() }
        .onReceive(NotificationCenter.default.publisher(for: .macUnzipRelayoutToolbar)) { _ in relayoutToolbar() }
        .sheet(item: $model.prompt, onDismiss: {
            MacUnzipAppDelegate.shared?.windowReady()
        }) { _ in PromptView(prompt: $model.prompt) }
        .onAppear {
            MainAppWindow.open = openWindow
            #if DEBUG
            MainAppWindow.openSettings = openSettings
            #endif
            MacUnzipAppDelegate.shared?.windowContentAppeared()
        }
    }

    private func relayoutToolbar() {
        Task { @MainActor in
            await Task.yield()
            guard let win = MainAppWindow.document ?? NSApp.windows.first(where: { $0.isVisible && $0.identifier?.rawValue != "macOS-settings" }) else { return }
            win.toolbar?.validateVisibleItems()
            win.contentView?.superview?.needsLayout = true
            win.contentView?.superview?.layoutSubtreeIfNeeded()
        }
    }
}
