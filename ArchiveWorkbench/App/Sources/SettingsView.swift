import AppKit
import ArchiveKit
import SwiftUI
import UniformTypeIdentifiers

/// Single-page preferences window aligned to Visual KV v1.1 + GEOM-01.
struct SettingsView: View {
    static let defaultSize = CGSize(width: 820, height: 880)
    var finderStatusOverride: FinderExtensionStatus? = nil

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                HStack(alignment: .top, spacing: 14) {
                    ExtractionSettings()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .background(ToolbarFrameAnchor(id: "settings.extractionCard"))
                    VStack(spacing: 10) {
                        AppearanceSettings()
                        DefaultAppSettings()
                            .frame(maxHeight: .infinity, alignment: .top)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background(ToolbarFrameAnchor(id: "settings.rightTopColumn"))
                }
                .fixedSize(horizontal: false, vertical: true)
                FinderExtensionSettings(statusOverride: finderStatusOverride)
                PasswordBookSettings()
                HStack(alignment: .top, spacing: 14) {
                    VStack(spacing: 10) {
                        CreationSettings()
                        CacheSettings()
                            .frame(maxHeight: .infinity, alignment: .top)
                            .background(ToolbarFrameAnchor(id: "settings.cacheCard"))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    AboutSettings()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .background(ToolbarFrameAnchor(id: "settings.aboutCard"))
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(width: Self.defaultSize.width, height: Self.defaultSize.height)
        .foregroundStyle(Theme.ink)
        .buttonStyle(SecondaryButtonStyle())
        .canvasWindow()
    }
}

struct FinderExtensionPresentation: Equatable {
    let badgeText: String
    let badgeTone: Badge.Tone
    let detailText: String
    let showsLastRequestRow: Bool
    let lastRequestTimestamp: String?
    let showsInstallLocationNote: Bool

    var detailAccessibilityValue: String {
        if showsLastRequestRow, let lastRequestTimestamp {
            return "\(L("最近一次收到操作")) \(lastRequestTimestamp)"
        }
        return detailText
    }

    init(status: FinderExtensionStatus) {
        let awaitingDetail = L("已启用，在 Finder 中右键文件即可直接使用")
        switch status.state {
        case .checking:
            badgeText = L("正在检查…")
            badgeTone = .plain
            detailText = L("正在检查 Finder 扩展状态…")
            showsLastRequestRow = false
            lastRequestTimestamp = nil
        case .enabled:
            badgeText = L("已启用")
            badgeTone = .ok
            if let date = status.lastFinderRequestAt {
                detailText = ""
                showsLastRequestRow = true
                lastRequestTimestamp = Format.date(Int64(date.timeIntervalSince1970))
            } else {
                detailText = awaitingDetail
                showsLastRequestRow = false
                lastRequestTimestamp = nil
            }
        case .awaitingFirstRequest:
            badgeText = L("已启用")
            badgeTone = .ok
            detailText = awaitingDetail
            showsLastRequestRow = false
            lastRequestTimestamp = nil
        case .otherCopyEnabled:
            badgeText = L("其他副本已启用")
            badgeTone = .warn
            detailText = L("当前副本未启用，系统当前启用的是另一份副本")
            showsLastRequestRow = false
            lastRequestTimestamp = nil
        case .disabled:
            if status.registration == .unavailable {
                badgeText = L("状态未确认")
                badgeTone = .plain
                detailText = L("未能确认扩展状态，可在系统设置中核对")
            } else {
                badgeText = L("未启用")
                badgeTone = .warn
                detailText = L("在系统设置中开启后，即可在 Finder 右键使用")
            }
            showsLastRequestRow = false
            lastRequestTimestamp = nil
        }
        showsInstallLocationNote = !status.isInstalledInApplications
    }
}

private struct FinderExtensionSettings: View {
    @Environment(AppModel.self) private var model
    var statusOverride: FinderExtensionStatus? = nil

    private var resolvedStatus: FinderExtensionStatus {
        #if DEBUG
        statusOverride ?? Self.debugShowcaseStatus() ?? model.finderExtensionStatus
        #else
        statusOverride ?? model.finderExtensionStatus
        #endif
    }

    var body: some View {
        let presentation = FinderExtensionPresentation(status: resolvedStatus)
        Card(
            L("Finder 右键扩展"),
            trailing: AnyView(
                Badge(presentation.badgeText, tone: presentation.badgeTone)
                    .background(
                        ToolbarFrameAnchor(id: "settings.finder.badge", value: presentation.badgeText)
                            .accessibilityHidden(true)
                    )
                    .accessibilityIdentifier("settings.finder.badge")
            )
        ) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Group {
                        if presentation.showsLastRequestRow, let timestamp = presentation.lastRequestTimestamp {
                            HStack(spacing: 6) {
                                Text(L("最近一次收到操作"))
                                    .font(Theme.caption)
                                    .foregroundStyle(Theme.ink3)
                                    .lineLimit(1)
                                Text(timestamp)
                                    .font(Theme.caption.weight(.medium))
                                    .foregroundStyle(Theme.ink2)
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }
                        } else {
                            Text(presentation.detailText)
                                .font(Theme.caption)
                                .foregroundStyle(resolvedStatus.state == .checking ? Theme.ink3 : Theme.ink2)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .background(
                        ToolbarFrameAnchor(id: "settings.finder.detail", value: presentation.detailAccessibilityValue)
                            .accessibilityHidden(true)
                    )
                    if presentation.showsInstallLocationNote {
                        Text(L("当前未安装到“应用程序”文件夹，建议移至 /Applications 后再启用 Finder 扩展。"))
                            .font(Theme.micro)
                            .foregroundStyle(Theme.ink3)
                            .fixedSize(horizontal: false, vertical: true)
                            .background(
                                ToolbarFrameAnchor(id: "settings.finder.installNote")
                                    .accessibilityHidden(true)
                            )
                    }
                }
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    Button(L("刷新")) {
                        model.refreshFinderExtensionStatus()
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .background(ToolbarFrameAnchor(id: "settings.finder.refresh").accessibilityHidden(true))
                    .accessibilityIdentifier("settings.finder.refresh")
                    Button(L("在系统设置中打开…")) {
                        model.openFinderExtensionSettings()
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .background(ToolbarFrameAnchor(id: "settings.finder.openSystemSettings").accessibilityHidden(true))
                    .accessibilityIdentifier("settings.finder.openSystemSettings")
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 10)
        }
        .background(ToolbarFrameAnchor(id: "settings.finderExtensionCard").accessibilityHidden(true))
        .accessibilityIdentifier("settings.finderExtensionCard")
        .onAppear {
            #if DEBUG
            guard statusOverride == nil, Self.debugShowcaseStatus() == nil else { return }
            #else
            guard statusOverride == nil else { return }
            #endif
            model.refreshFinderExtensionStatus()
        }
    }

    #if DEBUG
    private static func debugShowcaseStatus() -> FinderExtensionStatus? {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("--ui-showcase"),
              let flag = args.first(where: { $0.hasPrefix("finder-status=") }) else {
            return nil
        }
        let mode = String(flag.dropFirst("finder-status=".count))
        let appURL = URL(fileURLWithPath: "/Applications/MacUnzip.app")
        let appex = appURL.appendingPathComponent("Contents/PlugIns/MacUnzipFinderExtension.appex").path
        let otherAppex = "/tmp/OtherCopy/MacUnzip.app/Contents/PlugIns/MacUnzipFinderExtension.appex"
        var status = FinderExtensionStatus(appURL: appURL)
        status.lastFinderRequestAt = nil
        let extID = FinderExtensionStatus.extensionID
        switch mode {
        case "checking":
            return status
        case "awaitingFirstRequest":
            status.resolve(systemEnabled: false, output: "+    \(extID)(3.3.0)\tID\t2026-12-26\t\(appex)")
            return status
        case "enabled":
            status.lastFinderRequestAt = Date(timeIntervalSince1970: 1_798_257_600)
            status.resolve(systemEnabled: true, output: "+    \(extID)(3.3.0)\tID\t2026-12-26\t\(appex)")
            return status
        case "otherCopyEnabled":
            status.resolve(systemEnabled: false, output: "+    \(extID)(3.3.0)\tID\t2026-12-26\t\(otherAppex)")
            return status
        case "unavailable":
            status.resolve(systemEnabled: false, output: nil)
            return status
        case "disabled":
            status.resolve(systemEnabled: false, output: "-    \(extID)(3.3.0)\tID\t2026-12-26\t\(appex)")
            return status
        default:
            return nil
        }
    }
    #endif
}

private struct AppearanceSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card(L("外观")) {
            Setting(L("界面主题")) {
                Segmented(
                    selection: Binding(
                        get: { model.appearanceMode },
                        set: { model.setAppearance($0) }
                    ),
                    choices: AppPreferences.AppearanceMode.allCases,
                    name: Self.label,
                    height: Theme.formControlHeight,
                    anchorID: { "settings.appearance.\($0.rawValue)" }
                ) { mode in
                    Text(Self.label(mode))
                }
                .background(ToolbarFrameAnchor(id: "settings.appearance"))
                .accessibilityIdentifier("settings.appearance")
            }
            .padding(.bottom, 6)
        }
    }

    private static func label(_ mode: AppPreferences.AppearanceMode) -> String {
        switch mode {
        case .system: L("跟随系统")
        case .light: L("浅色")
        case .dark: L("深色")
        }
    }
}

/// Settings card with opaque reading surface, optional header action, and footer note.
private struct Card<Content: View>: View {
    let heading: String
    var headingAnchorID: String? = nil
    var trailing: AnyView? = nil
    var note: String? = nil
    @ViewBuilder let content: () -> Content

    init(_ heading: String, note: String? = nil, trailing: AnyView? = nil, headingAnchorID: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.heading = heading
        self.note = note
        self.trailing = trailing
        self.headingAnchorID = headingAnchorID
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(heading)
                    .font(Theme.cardTitle)
                    .lineLimit(1)
                    .background {
                        if let headingAnchorID {
                            ToolbarFrameAnchor(id: headingAnchorID, value: heading)
                        }
                    }
                Spacer()
                trailing
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 3)
            content()
            if let note {
                Rule()
                Text(note)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card(radius: Theme.radiusMD)
    }
}

private struct Setting<Control: View>: View {
    let label: String
    @ViewBuilder let control: () -> Control

    init(_ label: String, @ViewBuilder control: @escaping () -> Control) {
        self.label = label
        self.control = control
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(label)
                .foregroundStyle(Theme.ink2)
            Spacer(minLength: 12)
            control()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5.5)
    }
}

private struct Figure: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .monospacedDigit()
            .foregroundStyle(Theme.ink2)
            .textSelection(.enabled)
    }
}

private struct ExtractionSettings: View {
    @AppStorage(AppPreferences.Key.extractionDestination) private var rawDestination = "ask"
    @AppStorage(AppPreferences.Key.skipSystemJunk) private var skipSystemJunk = true
    @AppStorage(AppPreferences.Key.revealAfterExtraction) private var revealAfterExtraction = false
    @AppStorage("extraction.container") private var createContainingFolder = true
    @AppStorage("extraction.conflict") private var rawConflictPolicy = AppPreferences.DefaultConflictPolicy.ask.rawValue

    private enum Destination: Hashable {
        case ask, beside, folder
    }

    private var destination: Destination {
        if rawDestination == "ask" { return .ask }
        if rawDestination.hasPrefix("/") { return .folder }
        return .beside
    }

    private var conflictPolicy: AppPreferences.DefaultConflictPolicy {
        AppPreferences.DefaultConflictPolicy(rawValue: rawConflictPolicy) ?? .ask
    }

    private var customFolderURL: URL? {
        guard rawDestination.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: rawDestination, isDirectory: true)
    }

    var body: some View {
        Card(L("解压选项")) {
            Setting(L("点按“解压”时")) {
                DropDown(
                    selection: Binding(
                        get: { destination },
                        set: { chosen in
                            switch chosen {
                            case .ask:
                                rawDestination = "ask"
                                AppModel.shared.notifyPreferencesChanged()
                            case .beside:
                                rawDestination = ""
                                AppModel.shared.notifyPreferencesChanged()
                            case .folder:
                                if customFolderURL == nil {
                                    chooseFolder()
                                }
                            }
                        }
                    ),
                    options: [Destination.ask, .beside, .folder],
                    title: Self.name
                )
            }
            if let url = customFolderURL {
                Setting(L("文件夹")) {
                    HStack(spacing: 8) {
                        Text(Format.abbreviatedPath(url))
                            .lineLimit(1)
                            .truncationMode(.head)
                            .foregroundStyle(Theme.ink3)
                            .frame(maxWidth: 160, alignment: .trailing)
                            .help(url.path)
                        Button(L("选择…")) { chooseFolder() }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                }
            }
            Setting(L("文件冲突处理")) {
                DropDown(
                    selection: Binding(
                        get: { conflictPolicy },
                        set: {
                            rawConflictPolicy = $0.rawValue
                            AppModel.shared.notifyPreferencesChanged()
                        }
                    ),
                    options: [.ask, .keepBoth, .overwrite, .skip],
                    title: Self.conflictName
                )
            }
            Setting(L("智能创建同名文件夹")) {
                Toggle(L("智能创建同名文件夹"), isOn: Binding(
                    get: { createContainingFolder },
                    set: {
                        createContainingFolder = $0
                        AppModel.shared.notifyPreferencesChanged()
                    }
                ))
                .toggleStyle(CheckboxStyle(showsLabel: false))
            }
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("干净解压"))
                        .foregroundStyle(Theme.ink2)
                    Text(L("自动跳过 __MACOSX、.DS_Store、Thumbs.db 等系统文件"))
                        .font(Theme.micro)
                        .foregroundStyle(Theme.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Toggle(L("干净解压"), isOn: Binding(
                    get: { skipSystemJunk },
                    set: {
                        skipSystemJunk = $0
                        AppModel.shared.notifyPreferencesChanged()
                    }
                ))
                .toggleStyle(CheckboxStyle(showsLabel: false))
                .background(ToolbarFrameAnchor(id: "settings.skipSystemJunk", value: skipSystemJunk ? "1" : "0"))
                .accessibilityIdentifier("settings.skipSystemJunk")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            Setting(L("解压完成后在 Finder 中显示")) {
                Toggle(L("解压完成后在 Finder 中显示"), isOn: Binding(
                    get: { revealAfterExtraction },
                    set: {
                        revealAfterExtraction = $0
                        AppModel.shared.notifyPreferencesChanged()
                    }
                ))
                .toggleStyle(CheckboxStyle(showsLabel: false))
            }
            .padding(.bottom, 4)
        }
    }

    private static func name(_ destination: Destination) -> String {
        switch destination {
        case .ask: L("每次询问")
        case .beside: L("解压到压缩包所在的文件夹")
        case .folder: L("解压到指定的文件夹")
        }
    }

    private static func conflictName(_ policy: AppPreferences.DefaultConflictPolicy) -> String {
        switch policy {
        case .ask: L("每次询问")
        case .keepBoth: L("保留两者")
        case .overwrite: L("覆盖已有")
        case .skip: L("跳过已有")
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.appearance = NSApp.appearance
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if let current = customFolderURL {
            panel.directoryURL = current
        }
        Task { @MainActor in
            guard panel.runModal() == .OK, let url = panel.url else { return }
            rawDestination = url.path
            AppPreferences.recordExtractionDestination(url)
            AppModel.shared.notifyPreferencesChanged()
        }
    }
}

/// View model backing the Settings Password Book section; keeps revealed secrets transient and redacted.
@MainActor
@Observable
final class PasswordBookViewModel: Redacted {
    private let store: PasswordBookStore
    var newPassword = ""
    var newLabel = ""
    private(set) var revealedID: UUID?
    private(set) var revealedSecret: String?
    var editingID: UUID?
    var editingLabel = ""
    var pendingDeletion: PasswordBookEntry?
    private(set) var errorMessage: String?

    init(store: PasswordBookStore) {
        self.store = store
    }

    var snapshot: PasswordBookSnapshot { store.snapshot }
    var entries: [PasswordBookEntry] { snapshot.entries }
    var canAdd: Bool { !newPassword.isEmpty }

    static func displayLabel(for entry: PasswordBookEntry) -> String {
        entry.label.isEmpty ? L("未命名") : entry.label
    }

    func addEntry() {
        let candidate = newPassword
        guard !candidate.isEmpty else {
            errorMessage = L("请输入密码。")
            return
        }
        let trimmedLabel = newLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try store.save(password: candidate, label: trimmedLabel)
            newPassword = ""
            newLabel = ""
            errorMessage = nil
        } catch {
            errorMessage = Self.describe(error)
        }
    }

    func toggleReveal(for id: UUID) {
        if revealedID == id {
            clearRevealedSecret()
            return
        }
        clearRevealedSecret()
        do {
            guard let secret = try store.password(for: id) else {
                errorMessage = L("无法读取该密码，它可能已被删除。")
                return
            }
            revealedID = id
            revealedSecret = secret
            errorMessage = nil
        } catch {
            errorMessage = Self.describe(error)
        }
    }

    func beginEdit(_ entry: PasswordBookEntry) {
        editingID = entry.id
        editingLabel = entry.label
        errorMessage = nil
    }

    func cancelEdit() {
        editingID = nil
        editingLabel = ""
    }

    func commitEdit() {
        guard let id = editingID else { return }
        let trimmed = editingLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try store.updateLabel(id: id, label: trimmed)
            cancelEdit()
            errorMessage = nil
        } catch {
            errorMessage = Self.describe(error)
        }
    }

    func requestDelete(_ entry: PasswordBookEntry) {
        pendingDeletion = entry
    }

    func cancelDelete() {
        pendingDeletion = nil
    }

    func confirmDelete(_ entry: PasswordBookEntry? = nil) {
        guard let target = entry ?? pendingDeletion else { return }
        pendingDeletion = nil
        delete(id: target.id)
    }

    func delete(id: UUID) {
        if revealedID == id { clearRevealedSecret() }
        if editingID == id { cancelEdit() }
        if pendingDeletion?.id == id { pendingDeletion = nil }
        do {
            try store.delete(id: id)
            errorMessage = nil
        } catch {
            errorMessage = Self.describe(error)
        }
    }

    func clearRevealedSecret() {
        revealedID = nil
        revealedSecret = nil
    }

    func clearTransientSecrets() {
        clearRevealedSecret()
        newPassword = ""
        newLabel = ""
        pendingDeletion = nil
        errorMessage = nil
    }

    private static func describe(_ error: Error) -> String {
        switch error as? PasswordBookError {
        case .emptyPassword: L("请输入密码。")
        case .missingEntry: L("找不到该条目，可能已被删除。")
        case .invalidData: L("钥匙串中的数据格式无效。")
        case .keychain: L("无法访问系统钥匙串，请稍后重试。")
        case nil: L("操作失败，请稍后重试。")
        }
    }
}

/// Observes key-focus loss and closure of the hosting `NSWindow` only.
private struct WindowLifecycleObserver: NSViewRepresentable {
    let onResignKey: () -> Void
    let onWillClose: () -> Void

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onResignKey = onResignKey
        view.onWillClose = onWillClose
        return view
    }

    func updateNSView(_ view: ObserverView, context: Context) {
        view.onResignKey = onResignKey
        view.onWillClose = onWillClose
        view.attach(to: view.window)
    }

    static func dismantleNSView(_ view: ObserverView, coordinator: ()) {
        view.detach()
    }

    final class ObserverView: NSView {
        var onResignKey: (() -> Void)?
        var onWillClose: (() -> Void)?
        private weak var observedWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach(to: window)
        }

        func attach(to target: NSWindow?) {
            guard observedWindow !== target else { return }
            detach()
            guard let target else { return }
            observedWindow = target
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(windowDidResignKey(_:)), name: NSWindow.didResignKeyNotification, object: target)
            center.addObserver(self, selector: #selector(windowWillClose(_:)), name: NSWindow.willCloseNotification, object: target)
        }

        func detach() {
            NotificationCenter.default.removeObserver(self)
            observedWindow = nil
        }

        @objc private func windowDidResignKey(_ notification: Notification) {
            onResignKey?()
        }

        @objc private func windowWillClose(_ notification: Notification) {
            onWillClose?()
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }
    }
}

private struct PasswordBookSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        PasswordBookCard(store: app.passwordBook)
    }
}

struct PasswordBookCard: View {
    @State private var viewModel: PasswordBookViewModel

    init(store: PasswordBookStore) {
        self.init(viewModel: PasswordBookViewModel(store: store))
    }

    init(viewModel: PasswordBookViewModel) {
        _viewModel = State(initialValue: viewModel)
    }

    var body: some View {
        let snapshot = viewModel.snapshot
        let entries = snapshot.entries
        let status = snapshot.status
        let badge: Badge = switch status {
        case .unavailable:
            Badge(L("不可用"), tone: .warn)
        case .partial:
            Badge(L("%lld 条", entries.count), tone: entries.isEmpty ? .warn : .accent)
        case .loaded:
            Badge(L("%lld 条", entries.count), tone: entries.isEmpty ? .plain : .accent)
        }
        Card(
            L("密码本"),
            trailing: AnyView(badge.monospacedDigit())
        ) {
            VStack(alignment: .leading, spacing: 10) {
                Text(L("密码仅保存在本机 macOS 钥匙串，不写入偏好或日志。"))
                    .font(Theme.caption)
                    .foregroundStyle(Theme.ink3)

                HStack(spacing: 8) {
                    FamilyField {
                        SecureField("", text: $viewModel.newPassword, prompt: Text(L("新密码")).foregroundStyle(Theme.ink3))
                            .accessibilityLabel(L("新密码"))
                            .onSubmit { viewModel.addEntry() }
                    }
                    .frame(maxWidth: 240)
                    .background(ToolbarFrameAnchor(id: "settings.pb.addPassword"))
                    FamilyField {
                        TextField("", text: $viewModel.newLabel, prompt: Text(L("备注（可选）")).foregroundStyle(Theme.ink3))
                            .accessibilityLabel(L("备注（可选）"))
                            .onSubmit { viewModel.addEntry() }
                    }
                    .background(ToolbarFrameAnchor(id: "settings.pb.addLabel"))
                    Button(L("添加")) { viewModel.addEntry() }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(!viewModel.canAdd)
                        .background(ToolbarFrameAnchor(id: "settings.pb.addButton"))
                }

                if let errorMessage = viewModel.errorMessage {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.risk)
                        Text(errorMessage)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.risk)
                    }
                }

                let listShape = RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous)
                switch status {
                case .unavailable:
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.warn)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L("暂时无法访问本机钥匙串密码本"))
                                .font(Theme.caption.weight(.medium))
                                .foregroundStyle(Theme.ink)
                            Text(L("请确认系统钥匙串已解锁且未拒绝访问，随后重新打开设置重试。"))
                                .font(Theme.micro)
                                .foregroundStyle(Theme.ink2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Theme.warnSoft, in: listShape)
                    .overlay(listShape.strokeBorder(Theme.warnLine, lineWidth: 0.75))
                    .background(ToolbarFrameAnchor(id: "settings.passwordBook.unavailableNotice"))
                    .accessibilityIdentifier("settings.passwordBook.unavailableNotice")
                case .partial(let corruptedCount):
                    HStack(alignment: .center, spacing: 7) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Theme.warn)
                        Text(L("已跳过 %lld 条损坏记录，其余密码仍可正常使用。", corruptedCount))
                            .font(Theme.caption)
                            .foregroundStyle(Theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Theme.warnSoft, in: listShape)
                    .overlay(listShape.strokeBorder(Theme.warnLine, lineWidth: 0.75))
                    .background(ToolbarFrameAnchor(id: "settings.passwordBook.partialNotice", value: "\(corruptedCount)"))
                    .accessibilityIdentifier("settings.passwordBook.partialNotice")
                    if !entries.isEmpty {
                        entriesList(entries, shape: listShape)
                    }
                case .loaded:
                    if entries.isEmpty {
                        Text(L("还没有保存的密码。解锁加密压缩包时勾选保存，或在此直接添加。"))
                            .font(Theme.caption)
                            .foregroundStyle(Theme.ink3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 12)
                            .background(Theme.dataSubtle, in: listShape)
                            .overlay(listShape.strokeBorder(Theme.line, lineWidth: 0.75))
                            .background(ToolbarFrameAnchor(id: "settings.passwordBook.emptyState"))
                            .accessibilityIdentifier("settings.passwordBook.emptyState")
                    } else {
                        entriesList(entries, shape: listShape)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 12)
        }
        .background {
            ToolbarFrameAnchor(id: "settings.passwordBook", value: "\(entries.count)")
            WindowLifecycleObserver(
                onResignKey: { viewModel.clearRevealedSecret() },
                onWillClose: { viewModel.clearTransientSecrets() }
            )
        }
        .accessibilityIdentifier("settings.passwordBook")
        .onDisappear { viewModel.clearTransientSecrets() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
            viewModel.clearRevealedSecret()
        }
        .confirmationDialog(
            viewModel.pendingDeletion.map { L("删除密码“%@”？", PasswordBookViewModel.displayLabel(for: $0)) } ?? "",
            isPresented: Binding(
                get: { viewModel.pendingDeletion != nil },
                set: { if !$0 { viewModel.cancelDelete() } }
            ),
            titleVisibility: .visible,
            presenting: viewModel.pendingDeletion
        ) { entry in
            Button(L("删除"), role: .destructive) {
                viewModel.confirmDelete(entry)
            }
            Button(L("取消"), role: .cancel) {
                viewModel.cancelDelete()
            }
        } message: { entry in
            Text(L("将从本机 macOS 钥匙串中移除“%@”，后续打开对应加密压缩包时需要重新输入密码。", PasswordBookViewModel.displayLabel(for: entry)))
        }
    }

    private func entriesList(_ entries: [PasswordBookEntry], shape: RoundedRectangle) -> some View {
        let listContent = VStack(spacing: 0) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                entryRow(entry)
                if index < entries.count - 1 {
                    Rule()
                }
            }
        }
        return Group {
            if entries.count > 3 {
                ScrollView { listContent }
                    .frame(maxHeight: 152)
            } else {
                listContent
            }
        }
        .background(Theme.dataSubtle, in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.line, lineWidth: 0.75))
    }

    @ViewBuilder
    private func entryRow(_ entry: PasswordBookEntry) -> some View {
        let isRevealed = viewModel.revealedID == entry.id
        let isEditing = viewModel.editingID == entry.id

        if isEditing {
            HStack(spacing: 10) {
                FamilyField(autofocus: true) {
                    TextField("", text: $viewModel.editingLabel, prompt: Text(L("备注（可选）")).foregroundStyle(Theme.ink3))
                        .accessibilityLabel(L("备注（可选）"))
                        .onSubmit { viewModel.commitEdit() }
                }
                .frame(maxWidth: 260)
                .background(ToolbarFrameAnchor(id: "settings.pb.editField"))
                Spacer(minLength: 4)
                Button(L("保存")) { viewModel.commitEdit() }
                    .buttonStyle(SecondaryButtonStyle())
                    .background(ToolbarFrameAnchor(id: "settings.pb.editSave"))
                Button(L("取消")) { viewModel.cancelEdit() }
                    .buttonStyle(SecondaryButtonStyle())
                    .background(ToolbarFrameAnchor(id: "settings.pb.editCancel"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        } else {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(PasswordBookViewModel.displayLabel(for: entry))
                        .font(Theme.body.weight(.medium))
                        .foregroundStyle(entry.label.isEmpty ? Theme.ink3 : Theme.ink)
                        .lineLimit(1)
                    Text(lastUsedText(for: entry))
                        .font(Theme.micro)
                        .foregroundStyle(Theme.ink3)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isRevealed {
                    Text(viewModel.revealedSecret ?? "")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 220, alignment: .trailing)
                } else {
                    Text("••••••••")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.ink3)
                }

                HStack(spacing: 5) {
                    Button {
                        viewModel.toggleReveal(for: entry.id)
                    } label: {
                        Image(systemName: isRevealed ? "eye.slash" : "eye")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(SecondaryButtonStyle(small: true, on: isRevealed))
                    .help(isRevealed ? L("隐藏密码") : L("显示密码"))
                    .accessibilityLabel(isRevealed ? L("隐藏密码") : L("显示密码"))

                    Button {
                        viewModel.beginEdit(entry)
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(SecondaryButtonStyle(small: true))
                    .help(L("编辑备注"))
                    .accessibilityLabel(L("编辑备注"))

                    Button(role: .destructive) {
                        viewModel.requestDelete(entry)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(SecondaryButtonStyle(small: true, danger: true))
                    .help(L("删除"))
                    .accessibilityLabel(L("删除"))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .contentShape(.rect)
            .contextMenu {
                Button(isRevealed ? L("隐藏密码") : L("显示密码")) {
                    viewModel.toggleReveal(for: entry.id)
                }
                Button(L("编辑备注")) {
                    viewModel.beginEdit(entry)
                }
                Divider()
                Button(L("删除"), role: .destructive) {
                    viewModel.requestDelete(entry)
                }
            }
        }
    }

    private func lastUsedText(for entry: PasswordBookEntry) -> String {
        guard let date = entry.lastHitAt else { return L("尚未使用") }
        return L("最近使用：%@", Format.date(Int64(date.timeIntervalSince1970)))
    }
}

private struct CreationSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(AppPreferences.Key.createFormat) private var rawFormat = CreationRequest.Format.zip.rawValue

    private var format: CreationRequest.Format {
        CreationRequest.Format(rawValue: rawFormat) ?? .zip
    }

    var body: some View {
        let _ = model.preferencesVersion
        Card(L("创建选项")) {
            Setting(L("默认格式")) {
                DropDown(
                    selection: Binding(
                        get: { format },
                        set: {
                            rawFormat = $0.rawValue
                            model.notifyPreferencesChanged()
                        }
                    ),
                    options: CreationRequest.Format.allCases,
                    title: \.displayName,
                    anchorID: "settings.createFormat"
                )
                .accessibilityIdentifier("settings.createFormat")
            }
            .padding(.bottom, 4)
        }
    }
}

enum DefaultAppAssociation {
    static func isCurrentApp(_ appURL: URL?, currentBundleID: String? = Bundle.main.bundleIdentifier) -> Bool {
        guard let appURL else { return false }
        let expectedID = currentBundleID ?? "com.smkzw.MacUnzip"
        if let candidateID = Bundle(url: appURL)?.bundleIdentifier, !candidateID.isEmpty {
            return candidateID == expectedID
        }
        return appURL.lastPathComponent == "MacUnzip.app"
    }

    static func currentAppURL() -> URL? {
        if Bundle.main.bundleURL.pathExtension.lowercased() == "app" {
            return Bundle.main.bundleURL
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "com.smkzw.MacUnzip")
    }
}

/// Default application associations using native UTType probing.
private struct DefaultAppSettings: View {
    private struct PendingDefaultChange: Identifiable {
        let id = UUID()
        let types: [UTType]
        let isAll: Bool

        var title: String {
            if isAll { return L("将全部压缩包格式默认设为 Mac 解霸？") }
            return L("将 %@ 格式默认设为 Mac 解霸？", ArchiveFileTypes.formatLabel(for: types[0]))
        }

        var message: String {
            if isAll {
                return L("之后在 Finder 中双击这 %lld 种压缩包时，都会默认使用 Mac 解霸 打开。", types.count)
            }
            return L("之后在 Finder 中双击 %@ 文件时，将默认使用 Mac 解霸 打开。", ArchiveFileTypes.formatLabel(for: types[0]))
        }
    }

    @State private var handled: [UTType: Bool] = [:]
    @State private var pendingChange: PendingDefaultChange?

    var body: some View {
        Card(
            L("双击压缩包时用 Mac 解霸 打开"),
            note: L("“全部”让 Mac 解霸 接管上面列出的所有格式。"),
            trailing: AnyView(
                Button(L("全部")) {
                    pendingChange = PendingDefaultChange(types: ArchiveFileTypes.contentTypes, isAll: true)
                }
                .buttonStyle(SecondaryButtonStyle(small: true))
                .disabled(handled.count == ArchiveFileTypes.contentTypes.count && handled.values.allSatisfy { $0 })
                .background(ToolbarFrameAnchor(id: "settings.defaultAppCard.allButton"))
            ),
            headingAnchorID: "settings.defaultAppCard.heading"
        ) {
            Flow(spacing: 6) {
                ForEach(ArchiveFileTypes.contentTypes, id: \.identifier) { type in
                    let isDefault = handled[type] == true
                    Button {
                        guard !isDefault else { return }
                        pendingChange = PendingDefaultChange(types: [type], isAll: false)
                    } label: {
                        HStack(spacing: 4) {
                            Text(ArchiveFileTypes.formatLabel(for: type))
                                .monospacedDigit()
                            if isDefault {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(Theme.ok)
                            }
                        }
                    }
                    .buttonStyle(ChipButtonStyle(selected: isDefault))
                    .help(L("设为默认"))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .task { await refresh() }
        .alert(
            pendingChange?.title ?? "",
            isPresented: Binding(
                get: { pendingChange != nil },
                set: { if !$0 { pendingChange = nil } }
            ),
            presenting: pendingChange
        ) { change in
            Button(L("取消"), role: .cancel) {}
            Button(L("设为默认")) {
                setDefault(change.types)
            }
        } message: { change in
            Text(change.message)
        }
    }

    private func refresh() async {
        for type in ArchiveFileTypes.contentTypes {
            handled[type] = DefaultAppAssociation.isCurrentApp(NSWorkspace.shared.urlForApplication(toOpen: type))
        }
    }

    private func setDefault(_ types: [UTType] = ArchiveFileTypes.contentTypes) {
        guard let application = DefaultAppAssociation.currentAppURL() else { return }
        Task { @MainActor in
            for type in types {
                handled[type] = (try? await NSWorkspace.shared.setDefaultApplication(at: application, toOpen: type)) != nil
            }
            await refresh()
        }
    }
}

private struct CacheSettings: View {
    @State private var cacheSize = Format.size(0)
    @State private var cleared = false
    @State private var clearTask: Task<Void, Never>?

    var body: some View {
        Card(L("缓存"), note: L("打开过的压缩包会记下内容清单，下次打开时直接显示。压缩包一旦改变就会重新读取。")) {
            Setting(L("压缩包内容的索引")) {
                HStack(spacing: 8) {
                    if cleared {
                        Label(L("已清除"), systemImage: "checkmark.circle.fill")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.ok)
                    } else {
                        Figure(cacheSize)
                    }
                    Button(L("清除")) { clearCache() }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
            .padding(.bottom, 4)
        }
        .task { cacheSize = Format.size(Self.folderSize(Self.cache)) }
    }

    private static var cache: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/MacUnzip/Index", isDirectory: true)
    }

    private static func folderSize(_ url: URL) -> UInt64 {
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey], options: []) else { return 0 }
        var total: UInt64 = 0
        for case let file as URL in enumerator {
            total &+= UInt64((try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    private func clearCache() {
        try? FileManager.default.removeItem(at: Self.cache)
        cacheSize = Format.size(0)
        cleared = true
        clearTask?.cancel()
        clearTask = Task {
            try? await Task.sleep(for: .milliseconds(2500))
            guard !Task.isCancelled else { return }
            cleared = false
        }
    }
}

private struct Link: View {
    let title: String
    let to: URL
    @State private var hovering = false

    init(_ title: String, to: URL) {
        self.title = title
        self.to = to
    }

    var body: some View {
        Button(title) { NSWorkspace.shared.open(to) }
            .buttonStyle(.plain)
            .foregroundStyle(hovering ? Theme.textAccentHover : Theme.textAccent)
            .onHover { hovering = $0 }
    }
}

private struct AboutSettings: View {
    private static let page = URL(string: "https://github.com/smkzw/Mac-Unzip")!
    @State private var confirmingReset = false

    var body: some View {
        Card(L("关于")) {
            Setting(L("版本")) { Figure(Self.version) }
            Setting("7-Zip") { Figure("26.03 · Igor Pavlov · LGPL") }
            Setting("libarchive") { Figure("3.7 · Tim Kientzle 等 · BSD") }
            Setting(L("项目主页与新版本")) { Link("github.com/smkzw/Mac-Unzip", to: Self.page) }
            Setting(L("反馈问题")) { Link("github.com/smkzw/Mac-Unzip/issues", to: Self.page.appendingPathComponent("issues")) }
            HStack {
                Button(L("恢复全部默认设置…"), role: .destructive) { confirmingReset = true }
                    .buttonStyle(SecondaryButtonStyle(danger: true))
                    .background(ToolbarFrameAnchor(id: "settings.resetDefaultsButton"))
                    .accessibilityIdentifier("settings.resetDefaultsButton")
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 12)
        }
        .sheet(isPresented: $confirmingReset) {
            ResetDefaultsConfirmView {
                AppModel.shared.resetAllPreferences()
                confirmingReset = false
            } cancel: {
                confirmingReset = false
            }
        }
    }

    private static var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(short) (\(build))"
    }
}

private struct ResetDefaultsConfirmView: View {
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Label(L("恢复全部默认设置？"), systemImage: "arrow.counterclockwise")
                    .font(Theme.title)
                    .foregroundStyle(Theme.ink)
                Text(L("解压位置、默认格式、列表排序与预览面板开关将恢复为初始值。最近打开的压缩包和缓存不受影响。"))
                    .font(Theme.body)
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Button(L("取消"), action: cancel)
                    .keyboardShortcut(.cancelAction)
                Gap()
                Button(L("恢复默认"), action: confirm)
                    .buttonStyle(DangerPrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .dialogFoot()
        }
        .frame(width: 400)
        .buttonStyle(SecondaryButtonStyle())
        .dialogSheet()
    }
}

extension CreationRequest.Format {
    static var current: CreationRequest.Format {
        UserDefaults.standard.string(forKey: AppPreferences.Key.createFormat).flatMap(CreationRequest.Format.init(rawValue:)) ?? .zip
    }
}
