import AppKit
import ArchiveKit
import SwiftUI
import UniformTypeIdentifiers

/// Single-page preferences window aligned to Visual KV v1.0.
struct SettingsView: View {
    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 14) {
                    ExtractionSettings()
                    CreationSettings()
                    CacheSettings()
                }
                VStack(spacing: 14) {
                    DefaultAppSettings()
                    AboutSettings()
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(width: 820, height: 540)
        .foregroundStyle(Theme.ink)
        .buttonStyle(SecondaryButtonStyle())
        .canvasWindow()
    }
}

/// Settings card with opaque reading surface, optional header action, and footer note.
private struct Card<Content: View>: View {
    let heading: String
    var trailing: AnyView? = nil
    var note: String? = nil
    @ViewBuilder let content: () -> Content

    init(_ heading: String, note: String? = nil, trailing: AnyView? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.heading = heading
        self.note = note
        self.trailing = trailing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(heading)
                    .font(Theme.cardTitle)
                Spacer()
                trailing
            }
            .padding(.horizontal, 14)
            .padding(.top, 13)
            .padding(.bottom, 4)
            content()
            if let note {
                Rule()
                Text(note)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
        .padding(.vertical, 7)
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
            )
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

    init(_ title: String, to: URL) {
        self.title = title
        self.to = to
    }

    var body: some View {
        Button(title) { NSWorkspace.shared.open(to) }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.accent)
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
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 14)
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
