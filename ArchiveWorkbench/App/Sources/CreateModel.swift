import ArchiveKit
import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

/// A new archive being defined and written.
@MainActor
@Observable
final class CreateModel: Identifiable, Redacted {
    let id = UUID()
    private(set) var inputs: [URL]
    private(set) var nameEdited = false
    var name: String { didSet { nameEdited = true } }
    private(set) var folderEdited = false
    var folder: URL { didSet { folderEdited = true } }
    var format: CreationRequest.Format {
        didSet {
            if !format.supportsPassword { encrypt = false }
            if !format.supportsVolumes { split = false }
        }
    }
    var level: Int
    var encrypt = false {
        didSet { if !encrypt { clearPassword() } }
    }
    var password = ""
    var confirmation = ""
    var hideNames: Bool
    var split = false
    /// Megabytes per volume.
    var volumeSize = 1_024
    private(set) var isRunning = false
    private(set) var progress: Double?
    private(set) var result: CreationResult?
    private(set) var failure: Failure?
    private unowned let app: AppModel
    @ObservationIgnored private var runID = UUID()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var sizeTask: Task<Void, Never>?

    init(inputs: [URL], in app: AppModel, format: CreationRequest.Format? = nil, folder: URL? = nil) {
        self.app = app
        let sorted = inputs.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        self.inputs = sorted
        let format = format ?? UserDefaults.standard.string(forKey: AppPreferences.Key.createFormat)
            .flatMap(CreationRequest.Format.init(rawValue:)) ?? .zip
        self.format = format
        level = UserDefaults.standard.object(forKey: AppPreferences.Key.createLevel) as? Int ?? 5
        hideNames = UserDefaults.standard.object(forKey: AppPreferences.Key.createEncryptNames) as? Bool ?? true
        name = Self.suggestedName(for: sorted)
        self.folder = folder ?? sorted.first?.deletingLastPathComponent() ?? FileManager.default.homeDirectoryForCurrentUser
        measureInputs()
    }

    /// One item keeps its own name; several share the folder's, or "Archive".
    static func suggestedName(for inputs: [URL]) -> String {
        if inputs.count == 1 { return inputs[0].deletingPathExtension().lastPathComponent }
        let folder = inputs.first?.deletingLastPathComponent().lastPathComponent ?? ""
        if folder.isEmpty || folder == "/" || folder == "Users" { return L("归档") }
        return folder
    }

    var fileName: String {
        let name = CreationRequest.validName(self.name) ?? self.name
        return split ? "\(name).\(format.fileExtension).001" : "\(name).\(format.fileExtension)"
    }

    /// Why the archive cannot be written yet, if it cannot.
    var problem: String? {
        if inputs.isEmpty { return L("把要压缩的文件或文件夹拖到这里。") }
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return L("请给压缩包起个名字。") }
        if CreationRequest.validName(name) == nil { return L("名称里有不能用的字符。") }
        if encrypt && format.supportsPassword {
            if password.isEmpty { return L("请输入密码。") }
            if password.utf8.count > SecurePassword.maximumSevenZipBytes || password.utf8.contains(where: { [0,10,13].contains($0) }) {
                return L("密码不能含换行或空字符，且最多为 4096 字节。")
            }
            if !password.utf8.elementsEqual(confirmation.utf8) { return L("两次输入的密码不一致。") }
            if format == .zip, !password.utf8.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E }) {
                return L("ZIP 的密码只能使用英文字母、数字和符号。")
            }
        }
        return nil
    }

    var canCreate: Bool { problem == nil && !isRunning && result == nil }

    /// Everything below the inputs, for a word on the size.
    private(set) var inputSize: UInt64 = 0

    /// Counted off the main thread, and again when the inputs change: a folder
    /// of a hundred thousand files must not hold the sheet on every redraw.
    private func measureInputs() {
        sizeTask?.cancel()
        let inputs = inputs
        sizeTask = Task { [weak self] in
            let size = await Task.detached { inputs.reduce(UInt64(0)) { $0 + Self.size(of: $1) } }.value
            guard !Task.isCancelled else { return }
            self?.inputSize = size
        }
    }

    nonisolated private static func size(of url: URL) -> UInt64 {
        var info = stat()
        let status = url.withUnsafeFileSystemRepresentation { $0.map { lstat($0, &info) } ?? -1 }
        guard status == 0 else { return 0 }
        if info.st_mode & S_IFMT != S_IFDIR { return UInt64(max(0, info.st_size)) }
        var total: UInt64 = 0
        if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]) {
            for case let file as URL in enumerator {
                let values = try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
                if values?.isRegularFile == true { total &+= UInt64(values?.totalFileAllocatedSize ?? 0) }
            }
        }
        return total
    }

    func remove(_ url: URL) {
        guard !isRunning else { return }
        inputs.removeAll { $0.standardizedFileURL.path == url.standardizedFileURL.path }
        updateSuggestedName()
        measureInputs()
    }

    private func updateSuggestedName() {
        guard !nameEdited else { return }
        name = Self.suggestedName(for: inputs)
        nameEdited = false
    }

    func add(_ urls: [URL]) {
        guard !isRunning else { return }
        if inputs.isEmpty, !folderEdited, let first = urls.first {
            folder = first.deletingLastPathComponent()
            folderEdited = false
        }
        for url in urls where !inputs.contains(where: { $0.standardizedFileURL.path == url.standardizedFileURL.path }) {
            inputs.append(url)
        }
        inputs.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        updateSuggestedName()
        measureInputs()
    }

    func start() {
        guard canCreate else { return }
        var request = CreationRequest(folder: folder, name: name, format: format, inputs: inputs)
        request.level = level
        request.password = encrypt && format.supportsPassword ? SecurePassword(password) : nil
        clearPassword()
        request.encryptFileNames = hideNames
        request.volumeMegabytes = split && format.supportsVolumes ? volumeSize : nil
        UserDefaults.standard.set(format.rawValue, forKey: AppPreferences.Key.createFormat)
        UserDefaults.standard.set(level, forKey: AppPreferences.Key.createLevel)
        UserDefaults.standard.set(hideNames, forKey: AppPreferences.Key.createEncryptNames)
        app.notifyPreferencesChanged()

        let token = UUID()
        runID = token
        progress = nil
        isRunning = true
        failure = nil
        task = Task { [self] in
            defer { isRunning = false }
            do {
                let result = try await app.engine.create(request) { update in
                    Task { @MainActor [weak self] in
                        guard let self, isRunning, runID == token else { return }
                        progress = update.fraction
                    }
                }
                clearPassword()
                self.result = result
                RecentArchives.note(result.archives[0])
            } catch {
                if case ArchiveError.cancelled = error {
                    return
                }
                failure = Failure.from(error)
            }
        }
    }

    private func clearPassword() {
        password = ""
        confirmation = ""
    }

    func cancel() {
        clearPassword()
        task?.cancel()
    }
}
