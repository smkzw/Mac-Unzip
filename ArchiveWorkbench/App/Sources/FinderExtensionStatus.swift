import FinderSync
import Foundation

struct FinderExtensionStatus: Sendable {
    enum State { case checking, disabled, otherCopyEnabled, awaitingFirstRequest, enabled }
    enum Registration { case enabled, disabled, unselected, notRegistered, unavailable }

    static let lastRequestKey = "finder.lastRequestAt"
    static let extensionID = (Bundle.main.bundleIdentifier ?? "com.smkzw.MacUnzip") + ".finder-extension"
    let currentAppPath: String
    var lastFinderRequestAt: Date?
    private(set) var isChecking = true
    private(set) var registration: Registration = .unavailable
    private(set) var isExtensionEnabled = false
    private var anotherCopyEnabled = false

    var isInstalledInApplications: Bool { currentAppPath.hasPrefix("/Applications/") }
    var state: State {
        if isChecking { return .checking }
        if isExtensionEnabled { return lastFinderRequestAt == nil ? .awaitingFirstRequest : .enabled }
        return anotherCopyEnabled ? .otherCopyEnabled : .disabled
    }

    init(appURL: URL = Bundle.main.bundleURL) {
        currentAppPath = appURL.path
        lastFinderRequestAt = UserDefaults.standard.object(forKey: Self.lastRequestKey) as? Date
    }

    /// A host API false negative must not override a '+' for this exact embedded extension.
    mutating func resolve(systemEnabled: Bool, output: String?) {
        isChecking = false
        isExtensionEnabled = systemEnabled
        anotherCopyEnabled = false
        registration = .unavailable
        guard let output else { return }
        registration = .notRegistered
        let target = URL(fileURLWithPath: currentAppPath)
            .appendingPathComponent("Contents/PlugIns/MacUnzipFinderExtension.appex")
            .resolvingSymlinksInPath().standardizedFileURL.path
        for line in output.split(whereSeparator: \.isNewline) {
            // Verbose records are tab-delimited. Paths may contain spaces.
            let fields = line.split(separator: "\t")
            guard fields.count >= 2, let header = fields.first, let path = fields.last, path.hasPrefix("/") else { continue }
            let marker: Registration
            switch header.first {
            case "+": marker = .enabled
            case "-": marker = .disabled
            case " ": marker = .unselected
            default: continue
            }
            let name = header.dropFirst().trimmingCharacters(in: .whitespaces)
            guard name == Self.extensionID || name.hasPrefix(Self.extensionID + "(") else { continue }
            if URL(fileURLWithPath: String(path)).resolvingSymlinksInPath().standardizedFileURL.path == target {
                registration = marker
                if marker == .enabled { isExtensionEnabled = true; return }
            } else if marker == .enabled {
                anotherCopyEnabled = true
            }
        }
    }

    static func query() -> (Bool, String?) {
        (FIFinderSyncController.isExtensionEnabled,
         run(URL(fileURLWithPath: "/usr/bin/pluginkit"), arguments: ["-m", "-A", "-D", "-v", "-i", extensionID]))
    }

    static func run(_ executable: URL, arguments: [String], timeout: TimeInterval = 2) -> String? {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let deadline = DispatchWorkItem {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        defer { deadline.cancel() }
        // Drain while the child runs, even when duplicate records fill the pipe.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
