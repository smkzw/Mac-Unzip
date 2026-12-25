import Foundation

struct DropInput: Sendable, Equatable {
    enum Target: Sendable, Equatable {
        case welcome, globalBlank, tabBar
        case archiveDirectory(sessionID: UUID, nodeID: Int?)
    }
    struct Modifiers: OptionSet, Sendable {
        let rawValue: Int
        static let option = Self(rawValue: 1)
    }
    let batchID: String
    let urls: [URL]
    let target: Target
    var modifiers: Modifiers = []
    var archiveVersion: Int? = nil
}

struct DropPlan: Sendable {
    enum Action: Sendable { case openTabs, append, create, mixed, reject }
    let action: Action
    let affectedURLs: [URL]
    let targetDirectory: Int?
    let feedback: String
    let reason: String?
    let archiveVersion: Int
    let extractArchives: Bool
    var archives: [URL] = []
    var files: [URL] = []
}

/// Pure planning; only accepted batches are remembered. Validation never consumes a batch.
@MainActor
final class DropRouter {
    private var accepted: [String] = []

    func plan(_ input: DropInput, editable: Bool = false, archiveVersion: Int = 0, directoryName: String? = nil) -> DropPlan {
        let urls = input.urls.filter(\.isFileURL)
        let (archives, files) = ArchiveFileTypes.classify(urls)
        var directory: Int?
        var inArchive = false
        if case let .archiveDirectory(_, nodeID) = input.target { directory = nodeID; inArchive = true }
        let action: DropPlan.Action
        if urls.isEmpty || urls.count != input.urls.count || urls.contains(where: { !FileManager.default.fileExists(atPath: $0.path) }) || (input.archiveVersion != nil && input.archiveVersion != archiveVersion) || accepted.contains(input.batchID) { action = .reject }
        else if files.isEmpty { action = .openTabs }
        else if !archives.isEmpty { action = .mixed }
        else { action = inArchive && editable ? .append : .create }
        let feedback: String
        switch action {
        case .reject: feedback = L("这些项目已失效或已处理，请重新拖入")
        case .openTabs:
            if input.modifiers.contains(.option) { feedback = L("释放以批量解压 %lld 个压缩包", archives.count) }
            else if archives.count == 1 { feedback = L("释放以打开「%@」", archives[0].lastPathComponent) }
            else { feedback = L("释放以在新标签打开 %lld 个压缩包", archives.count) }
        case .append:
            feedback = directoryName.map { L("释放以添加到文件夹「%@」", $0) } ?? L("释放以添加到当前目录")
        case .create:
            feedback = inArchive ? L("当前格式仅支持只读浏览，释放将用这 %lld 个项目创建新压缩包", urls.count) : L("释放以用这 %lld 个项目创建压缩包", urls.count)
        case .mixed:
            feedback = input.modifiers.contains(.option)
                ? L("释放以先批量解压 %lld 个压缩包，再处理 %lld 个普通项目", archives.count, files.count)
                : L("释放以打开 %lld 个压缩包，并处理 %lld 个普通项目", archives.count, files.count)
        }
        return DropPlan(action: action, affectedURLs: urls, targetDirectory: directory,
                        feedback: feedback, reason: action == .reject ? "empty or duplicate batch" : nil,
                        archiveVersion: archiveVersion, extractArchives: input.modifiers.contains(.option),
                        archives: archives, files: files)
    }

    func accept(_ input: DropInput, editable: Bool = false, archiveVersion: Int = 0, directoryName: String? = nil) -> DropPlan {
        let result = plan(input, editable: editable, archiveVersion: archiveVersion, directoryName: directoryName)
        if result.action != .reject {
            accepted.append(input.batchID)
            if accepted.count > 128 { accepted.removeFirst() }
        }
        return result
    }
}

extension AppPreferences {
    enum DefaultExtractAction: Equatable { case askDestination, besideArchive, fixedFolder(URL) }
    static var defaultExtractAction: DefaultExtractAction {
        get {
            switch Destination.current {
            case .ask: .askDestination
            case .besideArchive: .besideArchive
            case let .folder(url): .fixedFolder(url)
            }
        }
        set {
            switch newValue {
            case .askDestination: Destination.set(.ask)
            case .besideArchive: Destination.set(.besideArchive)
            case let .fixedFolder(url): Destination.set(.folder(url))
            }
        }
    }
    static var recentExtractionDestinations: [URL] {
        (UserDefaults.standard.stringArray(forKey: "extraction.recent") ?? [])
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .prefix(3).map { $0 }
    }
    static func recordExtractionDestination(_ url: URL) {
        let normalized = url.standardizedFileURL
        let list = [normalized] + recentExtractionDestinations.filter { $0.standardizedFileURL != normalized }
        UserDefaults.standard.set(list.prefix(3).map(\.path), forKey: "extraction.recent")
    }
}
