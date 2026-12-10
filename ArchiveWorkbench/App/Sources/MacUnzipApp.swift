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
                .frame(minWidth: 720, minHeight: 460)
        }
        .defaultSize(width: 1120, height: 720)
        .windowToolbarStyle(.unified)
        .windowBackgroundDragBehavior(.enabled)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开压缩包…") { AppModel.shared.chooseArchives() }
                    .keyboardShortcut("o", modifiers: .command)
                Button("新建压缩包…") { AppModel.shared.createArchive() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandGroup(after: .saveItem) {
                Divider()
                Button("解压") { AppModel.shared.current?.extract() }
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(AppModel.shared.current?.isReady != true)
                Button("解压到…") { AppModel.shared.current?.extractElsewhere() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(AppModel.shared.current?.isReady != true)
                Button("校验完整性…") { AppModel.shared.current?.verify() }
                    .disabled(AppModel.shared.current?.isReady != true)
                Button("添加到压缩包…") { AppModel.shared.current?.chooseFilesToAdd() }
                    .disabled(AppModel.shared.current?.isEditable != true)
            }
            CommandGroup(after: .toolbar) {
                Button("下一个标签页") { AppModel.shared.step(1) }
                    .keyboardShortcut("]", modifiers: [.command, .shift])
                Button("上一个标签页") { AppModel.shared.step(-1) }
                    .keyboardShortcut("[", modifiers: [.command, .shift])
            }
        }
        Settings {
            SettingsView()
                .environment(AppModel.shared)
        }
    }
}

/// Lets AppKit open the window from outside SwiftUI.
@MainActor
enum MainAppWindow {
    static var open: OpenWindowAction?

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

    override init() {
        super.init()
        Self.shared = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = ArchiveServiceProvider()
        Scratch.prepare()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(finderRequested(_:)), name: Self.finderRequest, object: nil
        )
        handleLaunchArguments()
    }

    func applicationWillTerminate(_ notification: Notification) {
        Scratch.purge()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        AppModel.shared.receive(urls)
        MainAppWindow.show()
    }

    /// One window is the whole app: with it closed there is nothing to come back to.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { MainAppWindow.show() }
        return false
    }

    /// The Finder extension's menu commands. The notification is unauthenticated,
    /// so the extension has to be running for it to be honoured.
    @objc private func finderRequested(_ notification: Notification) {
        let extensionID = "com.smkzw.MacUnzip.finder-extension"
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: extensionID).isEmpty,
              let userInfo = notification.userInfo,
              let paths = userInfo["paths"] as? String else { return }
        let urls = paths.split(separator: "\0", omittingEmptySubsequences: true).map { URL(fileURLWithPath: String($0)) }
        guard !urls.isEmpty else { return }
        MainAppWindow.show()
        AppModel.shared.performFinderAction(userInfo["action"] as? String ?? "open", on: urls)
    }

    /// The same commands, delivered as arguments when the app is launched for them.
    private func handleLaunchArguments() {
        pending = LaunchRequest.parse(ProcessInfo.processInfo.arguments)
        runPendingLaunchRequest()
    }

    /// Told by the window's content. Which comes first, this or the end of
    /// launching, is not fixed: the request runs once both have.
    func windowContentAppeared() {
        contentAppeared = true
        runPendingLaunchRequest()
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
            // One it does not know, from a newer Finder extension, still is not a
            // path: the paths are opened.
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

/// The one window: tabs on top, the welcome screen or an archive below.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            if !model.sessions.isEmpty {
                TabBar()
                Divider()
            }
            if let session = model.current {
                DocumentView(session: session)
                    .id(session.id)
            } else {
                WelcomeView()
            }
        }
        // Everything that does not say which ink it is in takes the main one.
        .foregroundStyle(Theme.ink)
        .paperWindow(washed: true)
        .sheet(item: $model.prompt) { _ in PromptView(prompt: $model.prompt) }
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                ToastView(toast: toast) { model.toast = nil }
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: model.toast == nil)
        .onAppear {
            MainAppWindow.open = openWindow
            MacUnzipAppDelegate.shared?.windowContentAppeared()
        }
    }
}

struct TabBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(model.sessions) { session in
                        TabChip(session: session, selected: session === model.current)
                    }
                }
            }
            .scrollDisabled(model.sessions.count < 6)
            Button { model.showWelcome() } label: { Image(systemName: "house") }
                .buttonStyle(.borderless)
                .help(L("欢迎屏幕"))
                .disabled(model.current == nil)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(BarStyle.background)
    }
}

struct TabChip: View {
    @Environment(AppModel.self) private var model
    @Bindable var session: DocumentSession
    let selected: Bool
    @State private var hovering = false

    private var symbol: String {
        if session.activity != nil { return "arrow.triangle.2.circlepath" }
        if session.info?.needsPassword == true, session.password == nil, session.phase == .ready { return "lock.fill" }
        return "doc.zipper"
    }

    var body: some View {
        HStack(spacing: 6) {
            Button { model.current = session } label: {
                HStack(spacing: 6) {
                    if session.activity != nil {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: symbol).foregroundStyle(selected ? Theme.accent : Theme.ink3)
                    }
                    Text(session.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .fontWeight(selected ? .medium : .regular)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(selected ? Theme.ink : Theme.ink3)
            .help(session.url.path)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .contextMenu {
                Button(L("在 Finder 中显示")) { model.reveal(session.url) }
                Button(L("关闭标签页")) { model.close(session) }
                Button(L("关闭其他标签页")) {
                    for other in model.sessions where other !== session { model.close(other) }
                }
            }
            Button { model.close(session) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
            }
            .buttonStyle(.borderless)
            .opacity(hovering || selected ? 1 : 0)
            .help(L("关闭标签页"))
            .accessibilityLabel(L("关闭标签页"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        // The tab that is shown is a white chip on the bar, as a segment is.
        .background(
            selected ? AnyShapeStyle(Theme.surface) : (hovering ? AnyShapeStyle(Theme.surface3) : AnyShapeStyle(.clear)),
            in: .capsule
        )
        .overlay(Capsule().strokeBorder(selected ? Theme.line : Color.clear))
        .onHover { hovering = $0 }
    }
}
