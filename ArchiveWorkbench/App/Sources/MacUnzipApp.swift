import AppKit
import ArchiveKit
import SwiftUI

@main
struct MacUnzipApp: App {
    @NSApplicationDelegateAdaptor(MacUnzipAppDelegate.self) private var appDelegate

    init() {
        // The Finder extension starts the app with paths as arguments. Left to
        // itself, AppKit takes arguments it does not know for files to open, and
        // then the window never comes up: on a first launch, nothing would.
        UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": false])
    }

    var body: some Scene {
        Window("MacUnzip", id: "main") {
            RootView()
                .environment(AppModel.shared)
                .frame(minWidth: 840, minHeight: 480)
        }
        .defaultSize(width: 1120, height: 720)
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            MacUnzipCommands()
        }
        Settings {
            SettingsView()
                .environment(AppModel.shared)
        }
    }
}

private struct MacUnzipCommands: Commands {
    let model = AppModel.shared

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("打开压缩包…") { model.chooseArchives() }
                .keyboardShortcut("o", modifiers: .command)
            Button("新建压缩包…") { model.createArchive() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .saveItem) {
            Button(model.current != nil ? L("关闭标签页") : (!model.sessions.isEmpty ? L("关闭欢迎页") : L("关闭窗口"))) {
                model.handleCloseCommand()
            }
            .keyboardShortcut("w", modifiers: .command)
        }
        CommandGroup(after: .saveItem) {
            Divider()
            Button("快速解压到压缩包所在目录") {
                guard !AppModel.shouldSuppressArchiveShortcut() else { return }
                model.current?.extractBesideArchive()
            }
            .keyboardShortcut("e", modifiers: [.command, .option])
            .disabled(model.current?.canOperate != true)
            Button("解压到指定文件夹…") {
                guard !AppModel.shouldSuppressArchiveShortcut() else { return }
                model.current?.extractElsewhere()
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(model.current?.canOperate != true)
            Button("校验完整性…") { model.current?.verify() }
                .disabled(model.current?.canOperate != true)
            Button("添加到压缩包…") { model.current?.chooseFilesToAdd() }
                .disabled(model.current?.canEdit != true)
        }
        CommandGroup(after: .textEditing) {
            Button("搜索") { NotificationCenter.default.post(name: .macUnzipFocusSearch, object: nil) }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(model.current?.isReady != true)
        }
        CommandGroup(after: .toolbar) {
            Button("切换浅色与深色外观") { model.toggleAppearance() }
            Button("跟随系统外观") { model.setAppearance(.system) }
            Divider()
            Button("显示或隐藏预览面板") { model.current?.toggleInspector() }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(model.current == nil)
            Divider()
            Button("下一个标签页") { model.step(1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
            Button("上一个标签页") { model.step(-1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
        }
    }
}

/// Lets AppKit open the window from outside SwiftUI.
@MainActor
enum MainAppWindow {
    static var open: OpenWindowAction?
    static weak var document: NSWindow?

    static func show() {
        if let window = NSApp.windows.first(where: { $0.isVisible && $0.identifier?.rawValue != "macOS-settings" }) {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            open?(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

@MainActor
final class MacUnzipAppDelegate: NSObject, NSApplicationDelegate {
    static let finderRequest = Notification.Name("com.smkzw.MacUnzip.finderRequest")
    private(set) static weak var shared: MacUnzipAppDelegate?
    /// Asked for at launch, to run once the window is there to show what it asks.
    private var pending: LaunchRequest?
    private var contentAppeared = false
    var allowImmediateTermination = false
    var closeGuard: MainWindowCloseGuard?

    override init() {
        super.init()
        Self.shared = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppModel.shared.applyAppearance()
        NSApp.servicesProvider = ArchiveServiceProvider()
        Scratch.prepare()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(finderRequested(_:)), name: Self.finderRequest, object: nil
        )
        handleLaunchArguments()
    }

    func applicationWillTerminate(_ notification: Notification) {
        DragExportSession.cleanUpOnTermination()
        Scratch.purge()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        AppModel.shared.receive(urls)
        MainAppWindow.show()
    }

    /// One window is the whole app: with it closed there is nothing to come back to.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if allowImmediateTermination {
            allowImmediateTermination = false
            return .terminateNow
        }
        guard AppModel.shared.hasActiveTasks else { return .terminateNow }
        if Self.confirmDiscardActiveTasks(forQuit: true, window: MainAppWindow.document) {
            AppModel.shared.cancelAllActiveTasks()
            return .terminateNow
        }
        return .terminateCancel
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
        if !flag { MainAppWindow.show() }
        return false
    }

    /// The Finder extension's menu commands. The notification is unauthenticated,
    /// so the extension has to be running for it to be honoured.
    private var finderRequestIDs: Set<String> = []

    @objc private func finderRequested(_ notification: Notification) {
        let extensionID = "com.smkzw.MacUnzip.finder-extension"
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: extensionID).isEmpty,
              let userInfo = notification.userInfo,
              let paths = userInfo["paths"] as? String else { return }
        if let id = userInfo["requestID"] as? String {
            guard finderRequestIDs.insert(id).inserted else { return }
            if finderRequestIDs.count > 256 { finderRequestIDs = [id] }
        }
        let urls = paths.split(separator: "\0", omittingEmptySubsequences: true).map { URL(fileURLWithPath: String($0)) }
        guard !urls.isEmpty else { return }
        MainAppWindow.show()
        AppModel.shared.performFinderAction(userInfo["action"] as? String ?? "open", on: urls)
    }

    /// The same commands, delivered as arguments when the app is launched for them.
    private func handleLaunchArguments() {
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "--finder-request-id"), arguments.indices.contains(index + 1) { finderRequestIDs.insert(arguments[index + 1]) }
        pending = LaunchRequest.parse(arguments)
        runPendingLaunchRequest()
    }

    /// Told by the window's content. Which comes first, this or the end of
    /// launching, is not fixed: the request runs once both have.
    func windowContentAppeared() {
        contentAppeared = true
        runPendingLaunchRequest()
        #if DEBUG
        applyDebugShowcase()
        #endif
    }

    /// Asked any sooner, a sheet that is the answer has no window to come out
    /// of and never shows.
    private func runPendingLaunchRequest() {
        guard pending != nil, contentAppeared else { return }
        Task { @MainActor in
            for _ in 0..<100 where !NSApp.windows.contains(where: \.isVisible) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            // On its way in, still, when it was only just made.
            try? await Task.sleep(for: .milliseconds(150))
            guard let request = pending else { return }
            pending = nil
            AppModel.shared.performFinderAction(request.action, on: request.urls)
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
                        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                        try? await Task.sleep(for: .milliseconds(550))
                        for win in NSApp.windows where win !== MainAppWindow.document && win.isVisible {
                            win.appearance = NSApp.appearance
                            win.makeKeyAndOrderFront(nil)
                        }
                    }
                }
            }
        }
    }
    #endif
}

@MainActor
final class MainWindowCloseGuard: NSObject, NSWindowDelegate {
    private let lock = NSLock()
    private nonisolated(unsafe) var originalDelegate: (any NSWindowDelegate)?
    weak var guardedWindow: NSWindow?

    init(wrapping original: (any NSWindowDelegate)?, for window: NSWindow) {
        self.originalDelegate = original
        self.guardedWindow = window
        super.init()
    }

    private nonisolated func delegate() -> (any NSWindowDelegate)? {
        lock.lock()
        defer { lock.unlock() }
        return originalDelegate
    }

    override func responds(to aSelector: Selector!) -> Bool {
        if super.responds(to: aSelector) { return true }
        return delegate()?.responds(to: aSelector) == true
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if aSelector != #selector(NSWindowDelegate.windowShouldClose(_:)),
           aSelector != #selector(NSWindowDelegate.windowWillClose(_:)),
           let target = delegate(), target.responds(to: aSelector) {
            return target
        }
        return super.forwardingTarget(for: aSelector)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if AppModel.shared.hasActiveTasks {
            guard MacUnzipAppDelegate.confirmDiscardActiveTasks(forQuit: false, window: sender) else {
                return false
            }
            AppModel.shared.cancelAllActiveTasks()
            MacUnzipAppDelegate.shared?.allowImmediateTermination = true
        }
        return delegate()?.windowShouldClose?(sender) ?? true
    }

    func windowWillClose(_ notification: Notification) {
        let current = delegate()
        current?.windowWillClose?(notification)
        lock.lock()
        originalDelegate = nil
        lock.unlock()
        if MacUnzipAppDelegate.shared?.closeGuard === self {
            MacUnzipAppDelegate.shared?.closeGuard = nil
        }
    }
}

/// What the Finder extension asked for when it started the app.
struct LaunchRequest: Equatable {
    let action: String
    let urls: [URL]

    /// `--finder-action --finder-<action> <path>…`. The names are the Finder
    /// extension's, which sends the same ones as a notification once the app is up.
    static let actions: Set<String> = ["open", "extract", "compress", "compress-zip"]

    static func parse(_ arguments: [String]) -> LaunchRequest? {
        guard let flag = arguments.firstIndex(of: "--finder-action") else { return nil }
        var action = "open"
        var urls: [URL] = []
        for argument in arguments.dropFirst(flag + 1) {
            if argument.hasPrefix("--finder-") {
                let named = String(argument.dropFirst(9))
                if actions.contains(named) { action = named }
            } else {
                urls.append(URL(fileURLWithPath: argument))
            }
        }
        return urls.isEmpty ? nil : LaunchRequest(action: action, urls: urls)
    }
}

/// Finder's Services menu: "Open with MacUnzip".
@MainActor
final class ArchiveServiceProvider: NSObject {
    @objc func openArchiveFromService(
        _ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else {
            error.pointee = L("无法读取所选文件。") as NSString
            return
        }
        MainAppWindow.show()
        AppModel.shared.receive(urls)
    }
}

// MARK: - Window

/// The single application window powered by macOS 26 native Unified Toolbar,
/// seamless full-bleed content, optional 32pt tab strip (>=2 documents),
/// full-window AppKit drop routing, and floating Liquid Glass task overlays.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var windowWidth: CGFloat = 1120

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            if model.current != nil || model.sessions.count >= 2 {
                Rule()
            }
            if model.sessions.count >= 2 {
                MinimalTabStrip()
                    .layoutPriority(1)
                    .transition(.move(edge: .top).combined(with: .opacity))
                Rule()
            }
            if let current = model.current {
                DocumentView(session: current)
                    .id(current.id)
            } else {
                WelcomeView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            WindowDropAdapter(model: model)
        }
        .overlay {
            DropShieldOverlay(state: model.dropOverlay, hasStatusBar: model.current != nil)
        }
        .overlay(alignment: .bottom) {
            FloatingTaskOverlay()
                .padding(.bottom, model.current != nil ? Theme.statusBarHeight + 14 : 18)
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
        .animation(.snappy(duration: 0.22), value: model.sessions.count >= 2)
        .animation(.snappy(duration: 0.24), value: model.toast == nil)
        .foregroundStyle(Theme.ink)
        .buttonStyle(SecondaryButtonStyle())
        .toolbar {
            RootToolbar(windowWidth: windowWidth)
        }
        .canvasWindow(unifiedToolbar: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .onChange(of: windowWidth < 960) { _, _ in relayoutToolbar() }
        .onChange(of: windowWidth < 1080) { _, _ in relayoutToolbar() }
        .onReceive(NotificationCenter.default.publisher(for: .macUnzipRelayoutToolbar)) { _ in relayoutToolbar() }
        .sheet(item: $model.prompt) { _ in PromptView(prompt: $model.prompt) }
        .onAppear {
            MainAppWindow.open = openWindow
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
