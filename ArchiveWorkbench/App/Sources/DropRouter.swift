import Foundation

struct DropInput: Sendable {
    enum Target: Sendable {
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
}

/// Pure planning; only accepted batches are remembered. Validation never consumes a batch.
@MainActor
final class DropRouter {
    private var accepted: [String] = []

    func plan(_ input: DropInput, editable: Bool = false, archiveVersion: Int = 0) -> DropPlan {
        let urls = input.urls.filter(\.isFileURL)
        let archives = urls.filter { !AppModel.isDirectory($0) && ArchiveFileTypes.isArchive($0) }
        var directory: Int?
        var inArchive = false
        if case let .archiveDirectory(_, nodeID) = input.target { directory = nodeID; inArchive = true }
        let action: DropPlan.Action
        if urls.isEmpty || accepted.contains(input.batchID) { action = .reject }
        else if archives.count == urls.count { action = .openTabs }
        else if !archives.isEmpty { action = .mixed }
        else { action = inArchive && editable ? .append : .create }
        return DropPlan(action: action, affectedURLs: urls, targetDirectory: directory,
                        feedback: String(describing: action), reason: action == .reject ? "empty or duplicate batch" : nil,
                        archiveVersion: archiveVersion, extractArchives: input.modifiers.contains(.option))
    }

    func accept(_ input: DropInput, editable: Bool = false, archiveVersion: Int = 0) -> DropPlan {
        let result = plan(input, editable: editable, archiveVersion: archiveVersion)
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
