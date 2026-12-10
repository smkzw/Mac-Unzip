import AppKit
import ArchiveKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label(L("通用"), systemImage: "gear") }
            AdvancedSettings()
                .tabItem { Label(L("高级"), systemImage: "wrench.and.screwdriver") }
        }
        .frame(width: 540, height: 400)
        .paperWindow()
    }
}

private struct GeneralSettings: View {
    @State private var destination = DestinationChoice.current
    @State private var defaultFormat = CreationRequest.Format.current
    @State private var handled: [UTType: Bool] = [:]

    enum DestinationChoice: Hashable {
        case beside, ask, folder(URL)

        static var current: DestinationChoice {
            return switch AppPreferences.Destination.current {
            case .besideArchive: .beside
            case .ask: .ask
            case let .folder(url): .folder(url)
            }
        }

        var setting: AppPreferences.Destination {
            switch self {
            case .beside: .besideArchive
            case .ask: .ask
            case let .folder(url): .folder(url)
            }
        }

        var tag: Int {
            return switch self {
            case .beside: 0
            case .ask: 1
            case .folder: 2
            }
        }
    }

    var body: some View {
        Form {
            Section {
                Picker(L("点按“解压”时"), selection: Binding(
                    get: { destination.tag },
                    set: { tag in
                        destination = switch tag {
                        case 0: .beside
                        case 1: .ask
                        default: destination
                        }
                        AppPreferences.Destination.set(destination.setting)
                    }
                )) {
                    Text(L("解压到压缩包所在的文件夹")).tag(0)
                    Text(L("每次询问")).tag(1)
                    Text(L("解压到指定的文件夹")).tag(2)
                }
                if case let .folder(url) = destination {
                    LabeledContent {
                        HStack {
                            Text(url.path)
                                .lineLimit(1)
                                .truncationMode(.head)
                                .foregroundStyle(Theme.ink3)
                                .frame(maxWidth: 230)
                            Button(L("选择…")) { chooseFolder() }
                        }
                    } label: {
                        Text(L("文件夹"))
                    }
                }
                Toggle(L("解压完成后在 Finder 中显示"), isOn: Binding(
                    get: { AppPreferences.revealAfterExtraction }, set: { AppPreferences.revealAfterExtraction = $0 }
                ))
            } header: {
                Text(L("解压选项"))
            }
            Section {
                Picker(L("默认格式"), selection: Binding(
                    get: { defaultFormat },
                    set: {
                        defaultFormat = $0
                        UserDefaults.standard.set($0.rawValue, forKey: AppPreferences.Key.createFormat)
                    }
                )) {
                    ForEach(CreationRequest.Format.allCases) { Text($0.displayName).tag($0) }
                }
            } header: {
                Text(L("创建选项"))
            }
            Section {
                TitledRow(L("设为默认应用")) {
                    Button(L("全部")) { setDefault() }
                        .disabled(handled.values.allSatisfy { $0 })
                }
                ForEach(ArchiveFileTypes.contentTypes, id: \.identifier) { type in
                    LabeledContent {
                        if handled[type] == true {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.ok)
                        } else {
                            Button(L("设为默认")) { setDefault([type]) }
                                .controlSize(.small)
                        }
                    } label: {
                        Text(type.localizedDescription ?? type.identifier)
                    }
                }
            } header: {
                Text(L("双击压缩包时用 Mac 解霸 打开"))
            } footer: {
                Text(L("“全部”让 Mac 解霸 接管上面列出的所有格式。"))
            }
        }
        .formStyle(.grouped)
        .task { await refresh() }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        Task { @MainActor in
            guard panel.runModal() == .OK, let url = panel.url else { return }
            destination = .folder(url)
            AppPreferences.Destination.set(.folder(url))
        }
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

private struct AdvancedSettings: View {
    @State private var cacheSize = Format.size(0)

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    HStack {
                        Text(cacheSize).foregroundStyle(Theme.ink3).monospacedDigit()
                        Button(L("清除…")) { clearCache() }
                    }
                } label: {
                    Text(L("压缩包内容的索引"))
                }
            } header: {
                Text(L("缓存"))
            } footer: {
                Text(L("打开过的压缩包会记下内容清单，下次打开时直接显示。压缩包一旦改变就会重新读取。"))
            }
            Section {
                LabeledContent(L("版本"), value: Self.version)
                LabeledContent("7-Zip", value: "26.03 · Igor Pavlov · LGPL")
                LabeledContent("libarchive", value: "3.7 · Tim Kientzle 等 · BSD")
                Link(L("项目主页与新版本"), destination: URL(string: "https://github.com/smkzw/Mac-Unzip")!)
                LabeledContent {
                    Link(L("github.com/smkzw/Mac-Unzip/issues"), destination: URL(string: "https://github.com/smkzw/Mac-Unzip/issues")!)
                } label: {
                    Text(L("反馈问题"))
                }
            } header: {
                Text(L("关于"))
            }
            Section {
                Button(L("恢复全部默认设置…"), role: .destructive) { reset() }
            }
        }
        .formStyle(.grouped)
        .task { cacheSize = Format.size(Self.folderSize(Self.cache)) }
    }

    private static var cache: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/MacUnzip/Index", isDirectory: true)
    }

    private static var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(short) (\(build))"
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

    private func reset() {
        for key in [
            AppPreferences.Key.extractionDestination, AppPreferences.Key.revealAfterExtraction, AppPreferences.Key.createFormat, AppPreferences.Key.createLevel,
            AppPreferences.Key.createEncryptNames, AppPreferences.Key.showPreview, AppPreferences.Key.viewMode, AppPreferences.Key.sort,
        ] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        cacheSize = Format.size(Self.folderSize(Self.cache))
    }
}

extension CreationRequest.Format {
    /// What a new archive is by default: the last format used.
    static var current: CreationRequest.Format {
        UserDefaults.standard.string(forKey: AppPreferences.Key.createFormat).flatMap(CreationRequest.Format.init(rawValue:)) ?? .zip
    }
}
