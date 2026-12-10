import AppKit
import ArchiveKit
import SwiftUI
import UniformTypeIdentifiers

/// The settings, as the family's are: cards of the surface on the paper, side
/// by side, each holding what belongs together.
struct SettingsView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 9) {
                    Image(nsImage: Icons.appIcon)
                        .resizable()
                        .frame(width: 20, height: 20)
                    Text(L("设置"))
                        .font(Theme.hero)
                }
                .padding(.bottom, 2)
                HStack(alignment: .top, spacing: 14) {
                    VStack(spacing: 14) {
                        ExtractionSettings()
                        CreationSettings()
                        DefaultAppSettings()
                    }
                    VStack(spacing: 14) {
                        CacheSettings()
                        AboutSettings()
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(width: 880, height: 640)
        .foregroundStyle(Theme.ink)
        .buttonStyle(SecondaryButtonStyle())
        .paperWindow(washed: true)
    }
}

/// A card of the settings: its heading, its lines with a line between each,
/// and what there is to know about them under the last.
private struct Card<Content: View>: View {
    let heading: String
    /// What there is to do with all the lines, at the right of the heading.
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
            .padding(.top, 14)
            .padding(.bottom, 4)
            content()
            if let note {
                Rule()
                Text(note)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(14)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

/// One thing set: its name on the left, the way to set it on the right.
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

/// What is set in words, at the right of its name.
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
    @State private var destination = Destination.current

    private enum Destination: Hashable {
        case beside, ask, folder

        static var current: Destination {
            if case .folder = AppPreferences.Destination.current { return .folder }
            return AppPreferences.Destination.current == .besideArchive ? .beside : .ask
        }
    }

    /// Whether a folder of one's own is set.
    private var hasFolder: Bool {
        if case .folder = AppPreferences.Destination.current { return true }
        return false
    }

    var body: some View {
        Card(L("解压选项")) {
            Setting(L("点按“解压”时")) {
                DropDown(selection: Binding(get: { destination }, set: { chosen in
                    destination = chosen
                    // A folder of one's own is picked where it is: nothing is set until it is.
                    if chosen == .folder, !hasFolder {
                        chooseFolder()
                        return
                    }
                    AppPreferences.Destination.set(setting)
                }), options: [Destination.beside, .ask, .folder], title: Self.name)
            }
            if hasFolder, case let .folder(url) = AppPreferences.Destination.current {
                Setting(L("文件夹")) {
                    HStack(spacing: 8) {
                        Text(url.path)
                            .lineLimit(1)
                            .truncationMode(.head)
                            .foregroundStyle(Theme.ink3)
                            .frame(maxWidth: 200)
                        Button(L("选择…")) { chooseFolder() }
                            .buttonStyle(SecondaryButtonStyle(small: true))
                    }
                }
            }
            Setting(L("解压完成后在 Finder 中显示")) {
                Toggle(L("解压完成后在 Finder 中显示"), isOn: Binding(
                    get: { AppPreferences.revealAfterExtraction }, set: { AppPreferences.revealAfterExtraction = $0 }
                ))
                .toggleStyle(CheckboxStyle(showsLabel: false))
            }
        }
    }

    private var setting: AppPreferences.Destination {
        switch destination {
        case .beside: .besideArchive
        case .ask: .ask
        case .folder: AppPreferences.Destination.current
        }
    }

    private static func name(_ destination: Destination) -> String {
        switch destination {
        case .beside: L("解压到压缩包所在的文件夹")
        case .ask: L("每次询问")
        case .folder: L("解压到指定的文件夹")
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        Task { @MainActor in
            // Not chosen after all: back to what is set.
            guard panel.runModal() == .OK, let url = panel.url else { return destination = Destination.current }
            AppPreferences.Destination.set(.folder(url))
            destination = .folder
        }
    }
}

private struct CreationSettings: View {
    @State private var format = CreationRequest.Format.current

    var body: some View {
        Card(L("创建选项")) {
            Setting(L("默认格式")) {
                DropDown(selection: Binding(get: { format }, set: { chosen in
                    format = chosen
                    UserDefaults.standard.set(chosen.rawValue, forKey: AppPreferences.Key.createFormat)
                }), options: CreationRequest.Format.allCases, title: \.displayName)
            }
        }
    }
}

/// Which files open in the app when they are double-clicked: one chip for each
/// kind, marked where the app is the one that opens it.
private struct DefaultAppSettings: View {
    @State private var handled: [UTType: Bool] = [:]

    var body: some View {
        Card(
            L("双击压缩包时用 Mac 解霸 打开"), note: L("“全部”让 Mac 解霸 接管上面列出的所有格式。"),
            trailing: AnyView(
                Button(L("全部")) { setDefault() }
                    .buttonStyle(SecondaryButtonStyle(small: true))
                    .disabled(handled.values.allSatisfy { $0 })
            )
        ) {
            Flow(spacing: 8) {
                ForEach(ArchiveFileTypes.contentTypes, id: \.identifier) { type in
                    Button { setDefault([type]) } label: {
                        HStack(spacing: 4) {
                            Text(Self.name(of: type))
                            if handled[type] == true {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(Theme.ok)
                            }
                        }
                    }
                    .buttonStyle(ChipButtonStyle())
                    .help(L("设为默认"))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
        .task { await refresh() }
    }

    /// A kind's name as the Finder says it. Some kinds have no name of their
    /// own, only the system's private identifier: the extension they stand for is the name then.
    private static func name(of type: UTType) -> String {
        if type.identifier.hasPrefix("dyn."), let ext = type.preferredFilenameExtension { return ext.uppercased() }
        return type.localizedDescription ?? type.identifier
    }

    private func refresh() async {
        for type in ArchiveFileTypes.contentTypes {
            handled[type] = NSWorkspace.shared.urlForApplication(toOpen: reference(for: type))?.lastPathComponent == "MacUnzip.app"
        }
    }

    /// The system needs a file to look the handler up by; a name is enough.
    private func reference(for type: UTType) -> URL {
        URL(fileURLWithPath: "/tmp/macunzip-default-check.\(type.preferredFilenameExtension ?? "zip")")
    }

    private func setDefault(_ types: [UTType] = ArchiveFileTypes.contentTypes) {
        guard let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "com.smkzw.MacUnzip") else { return }
        Task { @MainActor in
            for type in types {
                handled[type] = (try? await NSWorkspace.shared.setDefaultApplication(at: application, toOpen: type)) != nil
            }
        }
    }
}

private struct CacheSettings: View {
    @State private var cacheSize = Format.size(0)

    var body: some View {
        Card(L("缓存"), note: L("打开过的压缩包会记下内容清单，下次打开时直接显示。压缩包一旦改变就会重新读取。")) {
            Setting(L("压缩包内容的索引")) {
                HStack(spacing: 8) {
                    Figure(cacheSize)
                    Button(L("清除…")) { clearCache() }
                        .buttonStyle(SecondaryButtonStyle(small: true))
                }
            }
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
    }
}

/// A link as the family writes one: the accent, under nothing. The system's
/// own link is a button of the system's.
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

    var body: some View {
        Card(L("关于")) {
            Setting(L("版本")) { Figure(Self.version) }
            Setting("7-Zip") { Figure("26.03 · Igor Pavlov · LGPL") }
            Setting("libarchive") { Figure("3.7 · Tim Kientzle 等 · BSD") }
            Setting(L("项目主页与新版本")) { Link("github.com/smkzw/Mac-Unzip", to: Self.page) }
            Setting(L("反馈问题")) { Link("github.com/smkzw/Mac-Unzip/issues", to: Self.page.appendingPathComponent("issues")) }
            HStack {
                Button(L("恢复全部默认设置…"), role: .destructive) { reset() }
                    .buttonStyle(SecondaryButtonStyle(danger: true))
                Spacer()
            }
            .padding(14)
        }
    }

    private static var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(short) (\(build))"
    }

    private func reset() {
        for key in [
            AppPreferences.Key.extractionDestination, AppPreferences.Key.revealAfterExtraction, AppPreferences.Key.createFormat, AppPreferences.Key.createLevel,
            AppPreferences.Key.createEncryptNames, AppPreferences.Key.showPreview, AppPreferences.Key.viewMode, AppPreferences.Key.sort,
        ] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}

extension CreationRequest.Format {
    /// What a new archive is by default: the last format used.
    static var current: CreationRequest.Format {
        UserDefaults.standard.string(forKey: AppPreferences.Key.createFormat).flatMap(CreationRequest.Format.init(rawValue:)) ?? .zip
    }
}
