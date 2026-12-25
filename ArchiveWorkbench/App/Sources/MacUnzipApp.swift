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
        .windowStyle(.hiddenTitleBar)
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
        if ProcessInfo.processInfo.arguments.contains("-AppleInterfaceStyle"),
           UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" {
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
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

/// The one window: the family's bar on top, with the brand, the tabs and what
/// the window does; the welcome screen or an archive on the paper below it.
/// There is no toolbar of the system's: everything the window does stands in
/// the bar, as it does in the family's other apps.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    /// The window's width, and what the brand and the actions take of the bar:
    /// what is left is the tabs'.
    @State private var windowWidth: CGFloat = 0
    @State private var brandWidth: CGFloat = 0
    @State private var pillWidth: CGFloat = 0
    @State private var actionsWidth: CGFloat = 0

    var body: some View {
        @Bindable var model = model
        let current = model.current
        VStack(spacing: 0) {
            Bar(mergedTitleBar: true) {
                Brand()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { brandWidth = $0 }
                if let current, let format = current.info?.formatName {
                    Pill(text: format, accent: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pillWidth = $0 }
                }
                if !model.sessions.isEmpty {
                    Tabs(limit: tabsLimit)
                }
                Spacer(minLength: 0)
                Group {
                    if let current {
                        DocumentActions(session: current)
                    } else {
                        WelcomeActions()
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { actionsWidth = $0 }
            }
            if let current {
                DocumentView(session: current)
                    .id(current.id)
            } else {
                WelcomeView()
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .foregroundStyle(Theme.ink)
        .buttonStyle(SecondaryButtonStyle())
        .canvasWindow(mergedTitleBar: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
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

    /// What the bar has for the tabs: the window less its edges, the brand, the
    /// pill and its gap when there is one, the actions, and the gaps between
    /// them, and never more than a track of 560.
    private var tabsLimit: CGFloat {
        max(0, min(560, windowWidth - (Theme.trafficLightInset + 14) - brandWidth - actionsWidth - 48 - 38 - (pillWidth > 0 ? pillWidth + 12 : 0)))
    }
}

/// The open archives, each in a segment of a track, the one shown lifted out of
/// it. The track is as wide as its tabs, or as wide as `limit` when they do not
/// all fit, and then it scrolls.
struct Tabs: View {
    let limit: CGFloat
    @Environment(AppModel.self) private var model
    /// The width the tabs need, as wide as they are.
    @State private var needed: CGFloat = 0

    var body: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(model.sessions) { session in
                        TabChip(session: session, selected: session === model.current)
                    }
                }
                .padding(3)
                .background(Theme.dataSubtle, in: .rect(cornerRadius: Theme.radiusMD))
                .overlay(RoundedRectangle(cornerRadius: Theme.radiusMD).strokeBorder(Theme.line))
                .clipShape(.rect(cornerRadius: Theme.radiusMD))
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { needed = $0 }
            }
            .scrollDisabled(needed <= limit)
            .frame(width: min(limit, needed))

            Button { model.showWelcome() } label: { Image(systemName: "house") }
                .buttonStyle(IconButtonStyle())
                .help(L("欢迎屏幕"))
                .disabled(model.current == nil)
        }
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
        HStack(spacing: 2) {
            Button { model.current = session } label: {
                HStack(spacing: 6) {
                    if session.activity != nil {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: symbol)
                            .foregroundStyle(selected ? Theme.accent : Theme.ink3)
                    }
                    Text(session.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 220)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(selected ? Theme.ink : (hovering ? Theme.ink : Theme.ink2))
            .help(session.url.path)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .contextMenu {
                Button(L("在 Finder 中显示")) { model.reveal(session.url) }
                Button(L("关闭标签页")) { model.close(session) }
                Button(L("关闭其他标签页")) {
                    for other in model.sessions where other !== session { model.close(other) }
                }
            }
            // Found when it is wanted: the pointer is over the tab, or the tab is the one shown.
            Button { model.close(session) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .frame(width: 16, height: 16)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.ink3)
            .opacity(hovering || selected ? 1 : 0)
            .allowsHitTesting(hovering || selected)
            .help(L("关闭标签页"))
            .accessibilityLabel(L("关闭标签页"))
        }
        .font(Theme.body.weight(.medium))
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        // The tab that is shown is a segment lifted out of the track, as the chosen one of a control is.
        .background(selected ? Theme.elevated : .clear, in: .rect(cornerRadius: Theme.radiusSM))
        .shadow(color: selected ? Theme.shadow.opacity(0.12) : .clear, radius: 1.5, y: 1)
        .onHover { hovering = $0 }
    }
}
