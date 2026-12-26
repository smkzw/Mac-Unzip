import CryptoKit
import Foundation
import Security
import Synchronization

/// The bundled 7-Zip console tool (`7zz`): every format without a native reader
/// (7z, RAR, ISO, DMG, split volumes…) plus archive creation and editing.
///
/// The password never appears in argv or the environment. It is written to the
/// child's stdin as a single line, which 7-Zip reads only when it needs one.
enum SevenZip {
    static let version = "26.03"
    /// SHA-256 of the pinned official binary; anything else is refused.
    static let pinnedSHA256 = "3bdfeac2b07b2057cbc2fa3d86aef455739f253cd57733eea3d490065081163e"
    static let maximumPasswordBytes = 4_096

    // MARK: - Binary

    private struct Identity: Equatable {
        let url: URL
        let size: UInt64
        let mtimeNanoseconds: Int64
        let inode: UInt64
    }

    private final class BinaryState: @unchecked Sendable {
        var trusted: Identity?
        var failure = "The 7-Zip engine has not been located"
    }

    private static let state = BinaryState()
    private static let binaryLock = NSLock()

    /// The validated executable. The file is hashed once per process; later calls
    /// only compare its identity (size, mtime, inode), so a swapped binary is
    /// re-hashed instead of trusted.
    static func executable() throws -> URL {
        binaryLock.lock()
        defer { binaryLock.unlock() }
        for url in candidates() {
            guard let identity = try? identity(of: url) else { continue }
            if state.trusted == identity { return url }
            if verify(url) {
                state.trusted = identity
                return url
            }
        }
        throw ArchiveError.engineUnavailable(state.failure)
    }

    private static func candidates() -> [URL] {
        var urls: [URL] = []
        if let override = ProcessInfo.processInfo.environment["MACUNZIP_7ZZ"] {
            urls.append(URL(fileURLWithPath: override))
        }
        if let resources = Bundle.main.resourceURL {
            urls.append(resources.appendingPathComponent("Binaries/7zz"))
            urls.append(resources.appendingPathComponent("7zz"))
        }
        if let executable = Bundle.main.executableURL {
            urls.append(executable.deletingLastPathComponent().appendingPathComponent("7zz"))
        }
        return urls
    }

    private static func identity(of url: URL) throws -> Identity? {
        var st = stat()
        guard url.withUnsafeFileSystemRepresentation({ $0.map { stat($0, &st) } ?? -1 }) == 0,
              st.st_mode & S_IFMT == S_IFREG, st.st_size > 0 else { return nil }
        return Identity(
            url: url, size: UInt64(max(0, st.st_size)),
            mtimeNanoseconds: Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec),
            inode: UInt64(st.st_ino)
        )
    }

    static func verify(_ url: URL) -> Bool {
        if let team = developerTeam(at: Bundle.main.bundleURL) {
            guard acceptsValidatedSignature(signingInfo(at: url), team: team) else {
                state.failure = "The 7-Zip engine failed signature validation"
                return false
            }
            return true
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            state.failure = "Cannot read the 7-Zip engine"
            return false
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == pinnedSHA256 else {
            state.failure = "The 7-Zip engine failed integrity validation"
            return false
        }
        return true
    }

    /// Input must come from signingInfo, which validates before exposing metadata.
    static func acceptsValidatedSignature(_ info: [String: Any]?, team: String) -> Bool {
        guard !team.isEmpty, let info,
              info[kSecCodeInfoTeamIdentifier as String] as? String == team,
              let flags = info[kSecCodeInfoFlags as String] as? NSNumber else { return false }
        return flags.uint32Value & 0x10000 != 0 // kSecCodeSignatureRuntime, CSCommon.h
    }

    /// Only an Apple Developer ID application can select the signature trust path.
    static func developerTeam(at url: URL) -> String? {
        var requirement: SecRequirement?
        let rule = "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let info = signingInfo(at: url, requirement: requirement),
              let team = info[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty else { return nil }
        return team
    }

    private static func signingInfo(at url: URL, requirement: SecRequirement? = nil) -> [String: Any]? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess else { return nil }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess else { return nil }
        return information as? [String: Any]
    }

    // MARK: - Process runner

    struct Command: Sendable {
        var arguments: [String]
        var password: SecurePassword? = nil
        var directory: URL? = nil
        /// Called on a background thread with the latest `NN%` 7-Zip printed.
        var progress: (@Sendable (Int) -> Void)? = nil
        /// Receives stdout as it arrives (`e -so`); when nil, stdout is collected.
        var stdout: (@Sendable (Data) throws -> Void)? = nil
    }

    struct Result: Sendable {
        let exitCode: Int32
        let stdout: Data
        let stderr: String
    }

    /// Output collected from both pipes by the drain threads.
    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var out = Data()
        private var err = Data()
        private var lastPercent = -1
        private var failure: Error?

        func stdout(_ chunk: Data, consumer: (@Sendable (Data) throws -> Void)?) -> Bool {
            guard !chunk.isEmpty else { return true }
            lock.lock()
            if let percent = Self.lastPercent(in: chunk) { lastPercent = percent }
            if consumer == nil {
                guard out.count + chunk.count <= 1 << 30 else {
                    failure = ArchiveError.resourceLimit("tool output")
                    lock.unlock()
                    return false
                }
                out.append(chunk)
            }
            lock.unlock()
            if let consumer {
                do {
                    try consumer(chunk)
                } catch {
                    lock.lock()
                    if failure == nil { failure = error }
                    lock.unlock()
                    return false
                }
            }
            return true
        }

        func stderr(_ chunk: Data) {
            guard !chunk.isEmpty else { return }
            lock.lock()
            if err.count < 4 << 20 { err.append(chunk) }
            lock.unlock()
        }

        func report(_ progress: (@Sendable (Int) -> Void)?) {
            guard let progress else { return }
            lock.lock()
            let percent = lastPercent
            lock.unlock()
            if percent >= 0 { progress(percent) }
        }

        var collected: (stdout: Data, stderr: String, failure: Error?) {
            lock.lock()
            defer { lock.unlock() }
            return (out, String(decoding: err, as: UTF8.self), failure)
        }

        /// `  0M Scan    12% 3 - name` : the last percentage in a progress update.
        static func lastPercent(in bytes: Data) -> Int? {
            var i = bytes.count - 1
            while i >= 0 {
                if bytes[i] == UInt8(ascii: "%") {
                    var value = 0, factor = 1, j = i - 1
                    while j >= 0, bytes[j] >= 48, bytes[j] <= 57, factor <= 100 {
                        value += Int(bytes[j] - 48) * factor
                        factor *= 10
                        j -= 1
                    }
                    return factor > 1 ? value : nil
                }
                i -= 1
            }
            return nil
        }
    }

    private final class ExitCode: Sendable {
        let state = Mutex((value: Int32(-1), reaped: false))
        var value: Int32 { state.withLock { $0.value } }
        func finish(_ value: Int32) { state.withLock { $0 = (value, true) } }
        func signal(_ pid: pid_t, _ signal: Int32) {
            state.withLock { if !$0.reaped { kill(-pid, signal) } }
        }
    }

    private static let environment: [String] = {
        var values = ["LANG=en_US.UTF-8", "LC_ALL=en_US.UTF-8", "PATH=/usr/bin:/bin"]
        if let temporary = ProcessInfo.processInfo.environment["TMPDIR"] {
            values.append("TMPDIR=\(temporary)")
        }
        return values
    }()

    /// Runs 7-Zip and waits for it to exit. The child gets its own process group,
    /// a minimal environment and only the three standard descriptors.
    @concurrent
    static func run(_ command: Command) async throws -> Result {
        guard command.password.map({ $0.count <= maximumPasswordBytes }) ?? true else {
            throw ArchiveError.resourceLimit("password longer than \(maximumPasswordBytes) bytes")
        }
        let executablePath = try executable().path
        try Task.checkCancellation()

        var outPipe: [Int32] = [-1, -1]
        var errPipe: [Int32] = [-1, -1]
        var inPipe: [Int32] = [-1, -1]
        var handedOff = false
        defer {
            if !handedOff {
                for fd in outPipe + errPipe + inPipe where fd >= 0 { close(fd) }
            }
        }
        guard pipe(&outPipe) == 0, pipe(&errPipe) == 0, command.password == nil || pipe(&inPipe) == 0 else {
            throw ArchiveError.io("pipe")
        }
        var stdinWrite = inPipe[1]
        defer {
            if handedOff, stdinWrite >= 0 { close(stdinWrite) }
        }

        let output = Output()
        let exit = ExitCode()
        let group = DispatchGroup()
        let consumer = command.stdout
        let progress = command.progress
        let outRead = outPipe[0], errRead = errPipe[0]

        // The child writes into the pipes' write ends; the parent reads the other ends.
        let pid = try spawn(executablePath, command, out: outPipe[1], err: errPipe[1], input: inPipe[0] >= 0 ? inPipe[0] : nil)
        try await withTaskCancellationHandler {
            handedOff = true
            close(outPipe[1])
            close(errPipe[1])
            if inPipe[0] >= 0 { close(inPipe[0]) }

            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                drain(outRead) { data in
                    guard output.stdout(data, consumer: consumer) else {
                        terminate(pid, exit: exit)
                        return false
                    }
                    output.report(progress)
                    return true
                }
                group.leave()
            }
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                drain(errRead) { output.stderr($0); return true }
                group.leave()
            }
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                var status: Int32 = 0
                while waitpid(pid, &status, 0) < 0, errno == EINTR {}
                exit.finish(exitCode(status))
                group.leave()
            }

            // Creating or updating with `-p` asks twice: once to open what is
            // already there, once to set the password. Elsewhere one line is read,
            // and only when the archive turns out to need one.
            var deliveryFailure: Error?
            do { try deliver(command.password, to: stdinWrite, times: command.arguments.contains("-p") ? 2 : 1) } catch {
                deliveryFailure = error
                terminate(pid, exit: exit)
            }
            close(stdinWrite)
            stdinWrite = -1

            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                group.notify(queue: .global(qos: .userInitiated)) { done.resume() }
            }
            if let deliveryFailure { throw deliveryFailure }
        } onCancel: {
            terminate(pid, exit: exit)
        }
        try Task.checkCancellation()

        let collected = output.collected
        if let failure = collected.failure { throw failure }
        return Result(exitCode: exit.value, stdout: collected.stdout, stderr: collected.stderr)
    }

    private static func spawn(_ executablePath: String, _ command: Command, out fdOut: Int32, err fdErr: Int32, input fdIn: Int32?) throws -> pid_t {
        var actions: posix_spawn_file_actions_t? = nil
        var attributes: posix_spawnattr_t? = nil
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }
        posix_spawn_file_actions_adddup2(&actions, fdOut, 1)
        posix_spawn_file_actions_adddup2(&actions, fdErr, 2)
        if let fdIn {
            posix_spawn_file_actions_adddup2(&actions, fdIn, 0)
        } else {
            posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        }
        if let directory = command.directory {
            posix_spawn_file_actions_addchdir(&actions, directory.path)
        }
        // CLOEXEC_DEFAULT leaves exactly the three standard descriptors open.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP))

        var argv: [UnsafeMutablePointer<CChar>?] = ([executablePath] + command.arguments).map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup($0) } + [nil]
        defer {
            for pointer in argv + envp where pointer != nil { free(pointer) }
        }
        var pid: pid_t = 0
        let problem = argv.withUnsafeMutableBufferPointer { arguments in
            envp.withUnsafeMutableBufferPointer { variables in
                posix_spawn(&pid, executablePath, &actions, &attributes, arguments.baseAddress, variables.baseAddress)
            }
        }
        guard problem == 0 else { throw ArchiveError.engineUnavailable("cannot start 7-Zip (errno \(problem))") }
        return pid
    }

    private static func drain(_ fd: Int32, _ body: (Data) -> Bool) {
        let capacity = 1 << 16
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 64)
        defer {
            buffer.deallocate()
            close(fd)
        }
        while true {
            let n = read(fd, buffer, capacity)
            if n < 0 {
                if errno == EINTR { continue }
                break
            }
            if n == 0 { break }
            if !body(Data(bytes: buffer, count: n)) { break }
        }
    }

    /// Writes `password\n` to the child's stdin. SIGPIPE is blocked for the
    /// write: a child that already exited must not take the app down.
    private static func deliver(_ password: SecurePassword?, to fd: Int32, times: Int) throws {
        guard let password else { return }
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        var blocked = sigset_t()
        var previous = sigset_t()
        sigemptyset(&blocked)
        sigaddset(&blocked, SIGPIPE)
        pthread_sigmask(SIG_BLOCK, &blocked, &previous)
        defer { pthread_sigmask(SIG_SETMASK, &previous, nil) }

        var line = password.withBytes { Data($0) }
        line.append(0x0A)
        defer { line.resetBytes(in: 0..<line.count) }
        for _ in 0..<times {
            try line.withUnsafeBytes { buffer in
                guard var pointer = buffer.baseAddress else { return }
                var remaining = buffer.count
                while remaining > 0 {
                    let n = Darwin.write(fd, pointer, remaining)
                    if n < 0 {
                        if errno == EINTR { continue }
                        throw ArchiveError.io("write password pipe")
                    }
                    pointer += n
                    remaining -= n
                }
            }
        }
    }

    /// SIGTERM first, so 7-Zip can clean up its temporary files; SIGKILL if it
    /// does not exit within three seconds. The process group is signalled as a
    /// whole, and only while the pid is certainly still ours.
    private static func terminate(_ pid: pid_t, exit: ExitCode) {
        exit.signal(pid, SIGTERM)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) {
            exit.signal(pid, SIGKILL)
        }
    }

    private static func exitCode(_ status: Int32) -> Int32 {
        // waitpid(2) status bits: the low 7 bits are the signal, the next 8 the exit status.
        let signal = status & 0x7F
        if signal == 0 { return (status >> 8) & 0xFF }
        if signal != 0x7F { return 128 + signal }
        return -1
    }

    // MARK: - Decoded stream

    /// A running 7-Zip whose standard output is what it decoded, read by
    /// libarchive through a blocking callback: zstd, which the libarchive that
    /// ships with macOS cannot decode itself. Such an archive is a stream: it
    /// can only be read from its start, every time.
    final class Stream: @unchecked Sendable {
        let readEnd: Int32
        /// Where decoded bytes land before libarchive takes them.
        let scratch = UnsafeMutableRawPointer.allocate(byteCount: 1 << 16, alignment: 64)
        private let pid: pid_t
        private let lock = NSLock()
        private var errors = Data()
        private var open = true
        private let exit = ExitCode()

        init(url: URL, password: SecurePassword?, stop: TarReader.Stop? = nil) throws {
            guard password.map({ $0.count <= maximumPasswordBytes }) ?? true else {
                throw ArchiveError.resourceLimit("password longer than \(maximumPasswordBytes) bytes")
            }
            let executablePath = try executable().path
            var outPipe: [Int32] = [-1, -1]
            var errPipe: [Int32] = [-1, -1]
            var inPipe: [Int32] = [-1, -1]
            guard pipe(&outPipe) == 0, pipe(&errPipe) == 0, password == nil || pipe(&inPipe) == 0 else {
                for fd in outPipe + errPipe + inPipe where fd >= 0 { close(fd) }
                throw ArchiveError.io("pipe")
            }
            do {
                pid = try spawn(
                    executablePath,
                    Command(arguments: ["e", "-so", "-spd", "-y", "-bso0", "-bsp0", "-sccUTF-8", "--", url.path], password: password),
                    out: outPipe[1], err: errPipe[1], input: inPipe[0] >= 0 ? inPipe[0] : nil
                )
            } catch {
                for fd in outPipe + errPipe + inPipe where fd >= 0 { close(fd) }
                throw error
            }
            close(outPipe[1])
            close(errPipe[1])
            if inPipe[0] >= 0 { close(inPipe[0]) }
            readEnd = outPipe[0]
            stop?.register { [pid, exit] in terminate(pid, exit: exit) }
            // Whatever 7-Zip complains about is kept for the case that it fails.
            let errorOutput = errPipe[0]
            DispatchQueue.global(qos: .utility).async { [self] in
                drain(errorOutput) { chunk in
                    lock.lock()
                    if errors.count < 1 << 20 { errors.append(chunk) }
                    lock.unlock()
                    return true
                }
            }
            do {
                try deliver(password, to: inPipe[1], times: 1)
            } catch {
                close(inPipe[1])
                shutDown()
                throw error
            }
            close(inPipe[1])
        }

        deinit {
            shutDown()
            scratch.deallocate()
        }

        /// Reap the worker before the transaction removes its input.
        func shutDown() {
            lock.lock()
            let wasOpen = open
            open = false
            lock.unlock()
            guard wasOpen else { return }
            close(readEnd)
            terminate(pid, exit: exit)
            var code: Int32 = 0
            while waitpid(pid, &code, 0) < 0, errno == EINTR {}
            exit.finish(exitCode(code))
        }

        /// Closes the read end and lets 7-Zip finish on its own.
        func stopReading() {
            lock.lock()
            if open {
                open = false
                close(readEnd)
            }
            lock.unlock()
        }

        /// Waits for 7-Zip, which must have been allowed to write everything.
        func wait() -> Int32 {
            stopReading()
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
            exit.finish(exitCode(status))
            return exit.value
        }

        /// The first complaint on its error output.
        var failure: String? {
            lock.lock()
            defer { lock.unlock() }
            return problemLines(String(decoding: errors, as: UTF8.self)).first
        }
    }

    // MARK: - Name lists

    /// Temporary list files for `-i@` / `-x@`. Names go in files rather than
    /// argv so that selections of any size work.
    private struct NameLists {
        private var directory: URL?
        private(set) var arguments: [String] = []

        /// Builds list files unless the selection is small enough for `-i!name`.
        init(include: [String], exclude: [String]) throws {
            var arguments: [String] = []
            if !exclude.isEmpty {
                arguments += try ["-scsUTF-8", "-x@" + write(exclude).path]
            }
            if include.isEmpty {
                self.arguments = arguments
            } else if include.allSatisfy({ !$0.contains("\n") && !$0.contains("\r") }), include.count <= 96,
                      include.reduce(0, { $0 + $1.utf8.count }) < 32_768 {
                self.arguments = arguments + include.map { "-i!" + $0 }
            } else {
                arguments += try ["-scsUTF-8", "-i@" + write(include).path]
                self.arguments = arguments
            }
        }

        private mutating func write(_ names: [String]) throws -> URL {
            let parent: URL
            if let directory {
                parent = directory
            } else {
                let created = FileManager.default.temporaryDirectory
                    .appendingPathComponent("macunzip-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: created, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                directory = created
                parent = created
            }
            let url = parent.appendingPathComponent("names-\(UUID().uuidString).txt")
            // `//` toggles 7-Zip's list-file comment mode, so the first real name
            // can never be mistaken for a `#` comment marker.
            var text = "//\n//\n"
            for name in names where !name.contains("\n") && !name.contains("\r") && name != "//" {
                text += name
                text += "\n"
            }
            try Data(text.utf8).write(to: url, options: .atomic)
            return url
        }

        func cleanUp() {
            guard let directory else { return }
            try? FileManager.default.removeItem(at: directory)
        }
    }

    // MARK: - Outcome

    /// Classifies a finished run: exit 0 is a complete success; some failures
    /// are fatal; the rest leave a usable result plus problem descriptions.
    static func outcome(
        _ result: Result, password: SecurePassword?, url: URL? = nil, allowPartial: Bool
    ) throws -> [String] {
        if result.exitCode == 0 { return [] }
        if let error = fatal(result, password: password, url: url, allowPartial: allowPartial) { throw error }
        let problems = problemLines(result.stderr)
        if allowPartial, !problems.isEmpty { return problems }
        throw ArchiveError.corrupted(problems.first ?? "7-Zip exited with status \(result.exitCode)")
    }

    private static func indicatesMissingVolume(_ text: String, url: URL?) -> Bool {
        guard text.contains("unexpected end of") || text.contains("cannot find") else { return false }
        return url?.lastPathComponent.lowercased().range(
            of: #"\.(?:[0-9]{3,}|part[0-9]+\.rar)$"#, options: .regularExpression
        ) != nil
    }

    private static func fatal(_ result: Result, password: SecurePassword?, url: URL?, allowPartial: Bool) -> ArchiveError? {
        let text = result.stderr.lowercased()
        if text.contains("wrong password") || text.contains("cannot open encrypted archive") {
            return password == nil ? .passwordRequired : .wrongPassword
        }
        if result.exitCode == 255 { return password == nil ? .passwordRequired : .wrongPassword }
        if indicatesMissingVolume(text, url: url) || text.contains("volume is absent")
            || text.contains("required volume") || text.contains("cannot find volume") {
            return .missingVolume("next volume")
        }
        if text.contains("unexpected end of") {
            // Members before the cut are whole; whether they are worth a folder is
            // for the report to say, once everything that could be read has been.
            return allowPartial ? nil : .corrupted("Unexpected end of archive")
        }
        if text.contains("cannot open the file as archive") || text.contains("cannot open as archive")
            || text.contains("cannot open the file as [") || text.contains("is not archive") {
            return .unsupportedFormat
        }
        if text.contains("not enough space") || text.contains("no space left") {
            return .io("Not enough space on the disk")
        }
        if text.contains("unsupported") {
            if text.contains("compression") || text.contains("method") { return .unsupportedMethod }
            if text.contains("encrypt") { return .unsupportedEncryption }
        }
        if text.contains("e_invalidarg") || text.contains("system error") { return .corrupted("7-Zip system error") }
        return nil
    }

    /// The human-relevant lines of 7-Zip's stderr (`ERROR: CRC Failed : name`).
    static func problemLines(_ stderr: String) -> [String] {
        var lines: [String] = []
        for raw in stderr.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("---"), line != "ERRORS:", line != "Warnings:",
                  !line.hasPrefix("Sub items Errors"), !line.hasPrefix("Open ERRORS") else { continue }
            if line.hasPrefix("ERROR: ") {
                let paths = line.dropFirst("ERROR: ".count).components(separatedBy: " : ")
                if paths.count == 2, paths[0] == paths[1] { continue }
            }
            lines.append(line)
            if lines.count == 50 { break }
        }
        return lines
    }

    // MARK: - Commands

    @concurrent
    static func list(_ url: URL, password: SecurePassword?) async throws -> SevenZipListing {
        let result = try await run(Command(arguments: ["l", "-slt", "-sccUTF-8", "--", url.path], password: password))
        if var listing = SevenZipListingParser.parse(result.stdout), result.exitCode == 0 || !listing.entries.isEmpty {
            if let missing = listing.missingVolume { throw ArchiveError.missingVolume(missing) }
            if indicatesMissingVolume(listing.damage?.lowercased() ?? "", url: url) {
                throw ArchiveError.missingVolume("next volume")
            }
            if result.exitCode != 0, listing.damage == nil { listing.damage = "incomplete listing" }
            return listing
        }
        throw fatal(result, password: password, url: url, allowPartial: false)
            ?? ArchiveError.corrupted(problemLines(result.stderr).first ?? "Cannot list the archive")
    }

    /// Extracts into the existing `directory`. `include` and `exclude` hold
    /// exact stored names (no wildcards: `-spd`). Returns the problem list.
    @concurrent
    static func extract(
        _ url: URL, into directory: URL, password: SecurePassword?,
        include: [String] = [], exclude: [String] = [], progress: (@Sendable (Int) -> Void)? = nil
    ) async throws -> [String] {
        let lists = try NameLists(include: include, exclude: exclude)
        defer { lists.cleanUp() }
        let result = try await run(Command(
            // Switches must precede `--`: after it 7-Zip treats them as file names.
            arguments: ["x", "-y", "-spd", "-bso0", "-bsp1", "-sccUTF-8", "-o" + directory.path]
                + lists.arguments + ["--", url.path],
            password: password, progress: progress
        ))
        return try outcome(result, password: password, url: url, allowPartial: true)
    }

    /// Streams one entry to `consumer` (`e -so`).
    @concurrent
    static func stream(
        _ url: URL, entry: String, password: SecurePassword?,
        into consumer: @escaping @Sendable (Data) throws -> Void
    ) async throws {
        let result = try await run(Command(
            arguments: ["e", "-so", "-spd", "-y", "-bso0", "-bsp0", "-sccUTF-8", "-i!" + entry, "--", url.path],
            password: password, stdout: consumer
        ))
        _ = try outcome(result, password: password, url: url, allowPartial: false)
    }

    /// Verifies every entry's checksum (`t`). Returns the problem list.
    @concurrent
    static func test(_ url: URL, password: SecurePassword?) async throws -> [String] {
        let result = try await run(Command(
            arguments: ["t", "-y", "-bso0", "-bsp0", "-sccUTF-8", "--", url.path], password: password
        ))
        return try outcome(result, password: password, url: url, allowPartial: true)
    }

    /// Removes entries by exact stored name (`d`).
    @concurrent
    static func delete(_ url: URL, names: [String], password: SecurePassword?) async throws {
        let lists = try NameLists(include: names, exclude: [])
        defer { lists.cleanUp() }
        let result = try await run(Command(
            arguments: ["d", "-spd", "-y", "-bso0", "-bsp0", "-sccUTF-8"] + lists.arguments + ["--", url.path],
            password: password
        ))
        _ = try outcome(result, password: password, url: url, allowPartial: false)
    }

    /// Renames `from` to `to`, two stored names per pair (`rn`).
    @concurrent
    static func rename(_ url: URL, pairs: [(from: String, to: String)], password: SecurePassword?) async throws {
        // 7-Zip renames items one by one; the archive is rewritten per call, so
        // pairs are batched to stay well below ARG_MAX.
        for start in stride(from: 0, to: pairs.count, by: 2_000) {
            let batch = pairs[start..<min(start + 2_000, pairs.count)]
            let result = try await run(Command(
                arguments: ["rn", "-y", "-bso0", "-bsp0", "-sccUTF-8", "--", url.path]
                    + batch.flatMap { [$0.from, $0.to] },
                password: password
            ))
            _ = try outcome(result, password: password, url: url, allowPartial: false)
        }
    }

    /// Adds everything under `directory` (including hidden files) with paths
    /// relative to it. 7-Zip is given the password when the archive is encrypted.
    @concurrent
    static func add(_ url: URL, from directory: URL, password: SecurePassword?, encrypting: Bool, zip: Bool) async throws {
        // A bare `-p` has 7-Zip read the password from stdin and encrypt what is added.
        let result = try await run(Command(
            arguments: ["a", "-spd", "-snl", "-y", "-bso0", "-bsp0", "-sccUTF-8"] + (encrypting ? (zip ? ["-p", "-mem=AES256"] : ["-p"]) : []) + ["--", url.path, "."],
            password: password, directory: directory
        ))
        _ = try outcome(result, password: password, url: url, allowPartial: false)
    }
}
