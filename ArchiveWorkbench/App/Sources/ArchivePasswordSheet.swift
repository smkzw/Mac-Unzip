import AppKit
import ArchiveKit
import Observation
import SwiftUI

/// Unified `34pt / 8pt` password input with inline reveal toggle (GEOM-01).
struct PasswordInputField: View {
    @Binding var text: String
    let prompt: String
    var autofocus = false
    var anchorID: String? = nil
    var onSubmit: (() -> Void)? = nil

    @State private var revealed = false
    @FocusState private var focused: Bool

    var body: some View {
        FieldChrome(focused: focused) {
            HStack(spacing: 6) {
                Group {
                    if revealed {
                        TextField("", text: $text, prompt: Text(prompt).foregroundStyle(Theme.ink3))
                    } else {
                        SecureField("", text: $text, prompt: Text(prompt).foregroundStyle(Theme.ink3))
                    }
                }
                .accessibilityLabel(prompt)
                .focused($focused)
                .focusEffectDisabled()
                .onSubmit { onSubmit?() }

                Button {
                    revealed.toggle()
                } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.ink3)
                        .frame(width: 24, height: 24)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(revealed ? L("隐藏密码") : L("显示密码"))
                .accessibilityLabel(revealed ? L("隐藏密码") : L("显示密码"))
                .accessibilityIdentifier("sheet.password.revealToggle")
            }
        }
        .background {
            if let anchorID { ToolbarFrameAnchor(id: anchorID) }
        }
        .onAppear { if autofocus { focused = true } }
    }
}

/// Pure validation helper shared between `ArchivePasswordSheet` and unit tests.
enum ProtectionValidator {
    struct Validation: Equatable {
        var newPasswordError: String?
        var confirmError: String?
        var outputNameError: String?
        var zipASCIIWarning: String?
        var isValid: Bool {
            newPasswordError == nil && confirmError == nil && outputNameError == nil
        }
    }

    static func validate(
        newPassword: String,
        confirmPassword: String,
        targetIsZIP: Bool,
        isSaveAs: Bool,
        outputName: String,
        requireNewPassword: Bool = true
    ) -> Validation {
        var result = Validation()
        if requireNewPassword {
            if newPassword.isEmpty {
                result.newPasswordError = L("请输入新密码。")
            } else {
                do {
                    try SecurePassword(newPassword).validateForWriting(zip: targetIsZIP)
                } catch let ArchiveError.createRejected(detail) {
                    if detail == "asciiPassword" {
                        result.zipASCIIWarning = L("ZIP 密码仅支持可见英文字符与符号。")
                        result.newPasswordError = L("ZIP 密码仅支持可见英文字符与符号。")
                    } else {
                        result.newPasswordError = Failure.worded(detail)
                    }
                } catch {
                    result.newPasswordError = error.localizedDescription
                }
            }
            if !confirmPassword.isEmpty && !newPassword.utf8.elementsEqual(confirmPassword.utf8) {
                result.confirmError = L("两次输入的密码不一致。")
            } else if confirmPassword.isEmpty {
                result.confirmError = L("请再次输入密码以确认。")
            }
        }
        if isSaveAs {
            if outputName.trimmingCharacters(in: .whitespaces).isEmpty {
                result.outputNameError = L("请输入文件名称。")
            } else if CreationRequest.validName(outputName) == nil {
                result.outputNameError = L("名称里有不能用的字符。")
            }
        }
        return result
    }

    static func copyOnlyReasonText(_ reason: ArchiveProtectionCapability.Reason, formatName: String?) -> String {
        switch reason {
        case .format:
            if let formatName, !formatName.isEmpty {
                return L("%@ 格式不支持直接修改密码，将为您另存为一个加密的新压缩包，原文件保持不变。", formatName)
            }
            return L("当前格式不支持直接修改密码，将为您另存为一个加密的新压缩包，原文件保持不变。")
        case .volumes:
            return L("分卷压缩包不支持直接修改原文件，将为您另存为新的加密压缩包，原分卷保持不变。")
        case .nested:
            return L("嵌套在压缩包内的文件不支持直接修改原文件，将为您另存为新的加密压缩包。")
        case .readOnly:
            return L("当前位置为只读或受系统限制，将为您另存为新的加密压缩包，原文件保持不变。")
        case .linked:
            return L("检测到硬链接文件，为避免影响其他链接副本，将为您另存为新的加密压缩包。")
        case .metadata:
            return L("该压缩包包含特殊头部结构，不支持安全原地替换，将为您另存为新的加密压缩包。")
        case .unsafeMembers, .damaged, .empty:
            return L("无法直接修改此压缩包，将尝试另存为新压缩包。")
        }
    }

    static func unavailableReasonText(_ reason: ArchiveProtectionCapability.Reason) -> String {
        switch reason {
        case .damaged:
            return L("压缩包可能已损坏、不完整或与打开时发生变化，无法安全修改或转换。请重新下载或先校验完整性。")
        case .unsafeMembers:
            return L("压缩包包含不安全路径或无法安全重建的特殊成员（如软链接或重名项），出于安全考虑已禁止转换。")
        case .empty:
            return Failure.noProtectedContent
        default:
            return L("当前压缩包暂不支持修改加密保护。")
        }
    }
}

/// Redacted transient state for the protection sheet; wiped on submit, cancel, and disappear.
struct ProtectionDraft: Equatable, Redacted {
    enum Mode: Hashable { case change, remove }
    enum DestinationMode: Hashable { case replaceOriginal, saveAsCopy }

    var currentPassword = ""
    var newPassword = ""
    var confirmPassword = ""
    var mode: Mode = .change
    var destinationMode: DestinationMode = .replaceOriginal
    var targetFormat: CreationRequest.Format = .zip
    var encryptFileNames = true
    var outputName = ""
    var destinationFolder = FileManager.default.homeDirectoryForCurrentUser
    var saveToPasswordBook = false
    var bookLabel = ""

    mutating func clearSecrets() {
        currentPassword = ""
        newPassword = ""
        confirmPassword = ""
    }

    mutating func clearAll() {
        clearSecrets()
        saveToPasswordBook = false
        bookLabel = ""
    }
}

/// Owns all async task handles and lifecycle generation for `ArchivePasswordSheet`.
/// Guarantees cancellation immediately stops probing/verification without ever cancelling
/// a rebuild that the owning `DocumentSession` has already accepted.
@MainActor @Observable
final class ProtectionSheetController {
    struct ReadyState: Equatable {
        var capability: ArchiveProtectionCapability
        var formatName: String
        var displayName: String
        var verified: Bool
        var sourceURL: URL
    }

    enum LoadState: Equatable {
        case probing
        case needsCurrentPassword(wrongAttempts: Int)
        case ready(ReadyState)
        case failed(String)
    }

    let target: ProtectionSheetTarget
    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private let onClose: () -> Void

    var loadState: LoadState = .probing
    var localProbe: LocalProtectionProbe?
    @ObservationIgnored private var knownLocalPassword: SecurePassword?
    var draft = ProtectionDraft()
    var inlineError: String?
    var submitting = false
    var checkingBook = false
    var sourceStale = false
    var requiresReconfirmation = false

    private(set) var generation = UUID()
    private(set) var acceptedRebuild = false
    private(set) var closed = false
    @ObservationIgnored private var hasStartedInitialProbe = false
    @ObservationIgnored private var hasInitializedDefaults = false
    @ObservationIgnored private var probeTask: Task<Void, Never>?
    @ObservationIgnored private var bookTask: Task<Void, Never>?
    @ObservationIgnored private var submitTask: Task<Void, Never>?

    init(target: ProtectionSheetTarget, app: AppModel, onClose: @escaping () -> Void) {
        self.target = target
        self.app = app
        self.onClose = onClose
    }

    var sourceFileName: String {
        switch target {
        case let .session(session, _): session.name
        case let .localURL(url): url.lastPathComponent
        }
    }

    var sourceParent: URL {
        switch target {
        case let .session(session, _): session.originDirectoryURL
        case let .localURL(url): url.deletingLastPathComponent()
        }
    }

    private func isAlive(_ token: UUID) -> Bool {
        !closed && !acceptedRebuild && generation == token && !Task.isCancelled
    }

    private func applyInitialDefaultsIfNeeded(for capability: ArchiveProtectionCapability) {
        guard !hasInitializedDefaults else { return }
        hasInitializedDefaults = true
        draft.destinationFolder = sourceParent
        draft.outputName = Naming.stem(of: sourceFileName) + L("_加密")
        if case let .inPlace(format, currentlyEncrypted, hasEncryptedHeaders) = capability {
            draft.targetFormat = format == .sevenZip ? .sevenZip : .zip
            draft.encryptFileNames = currentlyEncrypted ? hasEncryptedHeaders : true
            draft.destinationMode = .replaceOriginal
            draft.mode = .change
        } else {
            draft.targetFormat = .zip
            draft.encryptFileNames = true
            draft.destinationMode = .saveAsCopy
        }
    }

    func startInitialProbe() {
        guard !hasStartedInitialProbe, !closed, !acceptedRebuild else { return }
        hasStartedInitialProbe = true
        if !hasInitializedDefaults {
            draft.destinationFolder = sourceParent
            draft.outputName = Naming.stem(of: sourceFileName) + L("_加密")
        }
        let token = generation
        probeTask?.cancel()
        probeTask = Task { [weak self] in
            guard let self else { return }
            await self.performInitialProbe(token: token)
        }
    }

    private func performInitialProbe(token: UUID) async {
        switch target {
        case let .session(session, expectedVersion):
            guard isAlive(token) else { return }
            guard session.archiveVersion == expectedVersion, let opened = session.archive else {
                sourceStale = true
                loadState = .failed(L("原压缩包已发生变化，请关闭此窗口并重新打开后再试。"))
                return
            }
            let isNested = session.isNested
            let verified = session.isPasswordVerifiedForProtection
            let formatName = opened.info.formatName
            let displayName = session.name
            let sourceURL = session.url
            let cap: ArchiveProtectionCapability = await Task.detached(priority: .userInitiated) {
                isNested ? .saveAsCopyOnly(reason: .nested) : opened.protectionCapability
            }.value
            guard isAlive(token) else { return }
            guard session.archiveVersion == expectedVersion else {
                sourceStale = true
                loadState = .failed(L("原压缩包已发生变化，请关闭此窗口并重新打开后再试。"))
                return
            }
            applyInitialDefaultsIfNeeded(for: cap)
            loadState = .ready(ReadyState(
                capability: cap,
                formatName: formatName,
                displayName: displayName,
                verified: verified,
                sourceURL: sourceURL
            ))

        case let .localURL(url):
            await runLocalProbe(url, with: nil, attempts: 0, token: token)
        }
    }

    private func runLocalProbe(_ url: URL, with key: SecurePassword?, attempts: Int, token: UUID) async {
        do {
            let probe = try await app.probeProtection(url, password: key)
            guard isAlive(token) else { return }
            localProbe = probe
            knownLocalPassword = key
            let cap = probe.capability
            applyInitialDefaultsIfNeeded(for: cap)
            let isVerified: Bool = {
                if case .inPlace(_, let currentlyEncrypted, _) = cap { return !currentlyEncrypted || key != nil }
                return true
            }()
            loadState = .ready(ReadyState(
                capability: cap,
                formatName: url.pathExtension.uppercased(),
                displayName: url.lastPathComponent,
                verified: isVerified,
                sourceURL: url
            ))
        } catch is CancellationError {
            return
        } catch ArchiveError.cancelled {
            return
        } catch ArchiveError.passwordRequired {
            guard isAlive(token) else { return }
            loadState = .needsCurrentPassword(wrongAttempts: attempts)
        } catch ArchiveError.wrongPassword {
            guard isAlive(token) else { return }
            loadState = .needsCurrentPassword(wrongAttempts: attempts + 1)
        } catch ArchiveError.sourceChanged {
            guard isAlive(token) else { return }
            sourceStale = true
            loadState = .failed(L("原压缩包已发生变化，请关闭此窗口并重新打开后再试。"))
        } catch {
            guard isAlive(token) else { return }
            loadState = .failed(Failure.from(error)?.message ?? error.localizedDescription)
        }
    }

    func submitLocalUnlock() {
        guard case let .localURL(url) = target,
              !closed, !acceptedRebuild, !submitting, !draft.currentPassword.isEmpty else { return }
        let key = SecurePassword(draft.currentPassword)
        draft.currentPassword = ""
        submitting = true
        let token = generation
        let previousAttempts: Int = {
            if case let .needsCurrentPassword(count) = loadState { return count }
            return 0
        }()
        probeTask?.cancel()
        probeTask = Task { [weak self] in
            guard let self else { return }
            await self.runLocalProbe(url, with: key, attempts: previousAttempts, token: token)
            guard self.isAlive(token) else { return }
            self.submitting = false
        }
    }

    func tryUnlockWithPasswordBook() {
        guard case let .session(session, expectedVersion) = target,
              case let .ready(current) = loadState,
              !closed, !acceptedRebuild, !submitting, !checkingBook, !sourceStale else { return }
        inlineError = nil
        checkingBook = true
        let token = generation
        bookTask?.cancel()
        bookTask = Task { [weak self] in
            guard let self else { return }
            let unlocked = await session.tryUnlockCurrentWithBook()
            guard self.isAlive(token) else { return }
            guard session.archiveVersion == expectedVersion, let opened = session.archive else {
                self.checkingBook = false
                self.sourceStale = true
                self.inlineError = L("原压缩包已发生变化，请关闭此窗口并重新打开后再试。")
                return
            }
            if !unlocked {
                self.checkingBook = false
                self.inlineError = L("密码本中未匹配到当前密码。")
                return
            }
            let isNested = session.isNested
            let refreshedCap: ArchiveProtectionCapability = await Task.detached(priority: .userInitiated) {
                isNested ? .saveAsCopyOnly(reason: .nested) : opened.protectionCapability
            }.value
            guard self.isAlive(token) else { return }
            guard session.archiveVersion == expectedVersion else {
                self.checkingBook = false
                self.sourceStale = true
                self.inlineError = L("原压缩包已发生变化，请关闭此窗口并重新打开后再试。")
                return
            }
            self.checkingBook = false
            self.draft.currentPassword = ""
            self.inlineError = nil
            // Never re-initialize the draft here; preserve destination mode, folder,
            // output name, target format, new/confirm passwords, and toggles.
            var updated = current
            updated.verified = true
            updated.capability = refreshedCap
            updated.formatName = opened.info.formatName
            self.loadState = .ready(updated)
            if refreshedCap != current.capability {
                if case .unavailable = refreshedCap {
                    return
                }
                self.requiresReconfirmation = true
                self.inlineError = L("压缩包保护条件已变化，请确认下方设置后再继续。")
            }
        }
    }

    func confirmSettingsAfterCapabilityChange() {
        guard !closed, !acceptedRebuild else { return }
        requiresReconfirmation = false
        inlineError = nil
    }

    var primaryButtonTitle: String? {
        guard case let .ready(ready) = loadState else { return nil }
        switch ready.capability {
        case let .inPlace(_, currentlyEncrypted, _):
            if currentlyEncrypted && draft.mode == .remove { return L("移除密码") }
            if draft.mode == .change && draft.destinationMode == .saveAsCopy { return L("另存为加密副本") }
            return currentlyEncrypted ? L("更新密码") : L("开始加密")
        case .saveAsCopyOnly:
            return L("另存为加密压缩包")
        case .unavailable:
            return L("无法继续")
        }
    }

    func submit() {
        guard !closed, !acceptedRebuild, !submitting, !checkingBook, !sourceStale, !requiresReconfirmation,
              case let .ready(ready) = loadState else { return }
        inlineError = nil

        let capability = ready.capability
        let isRemove: Bool
        let isSaveAs: Bool
        let targetFormat: CreationRequest.Format
        switch capability {
        case let .inPlace(format, currentlyEncrypted, _):
            isRemove = currentlyEncrypted && draft.mode == .remove
            isSaveAs = !isRemove && draft.destinationMode == .saveAsCopy
            targetFormat = isSaveAs ? draft.targetFormat : (format == .sevenZip ? .sevenZip : .zip)
        case .saveAsCopyOnly:
            isRemove = false
            isSaveAs = true
            targetFormat = draft.targetFormat
        case .unavailable:
            return
        }

        let newKey: SecurePassword? = isRemove ? nil : SecurePassword(draft.newPassword)
        if let newKey {
            do { try newKey.validateForWriting(zip: targetFormat == .zip) }
            catch { inlineError = Failure.from(error)?.message ?? error.localizedDescription; return }
        }

        let destination: ProtectionRequest.Destination
        if isSaveAs {
            guard let stem = CreationRequest.validName(draft.outputName) else {
                inlineError = L("名称里有不能用的字符。")
                return
            }
            destination = .saveAs(
                destinationFolder: draft.destinationFolder,
                outputName: stem,
                targetFormat: targetFormat
            )
        } else {
            destination = .replaceOriginal
        }

        let encryptNames: Bool? = isRemove ? nil : (targetFormat == .sevenZip ? draft.encryptFileNames : false)
        let request = ProtectionRequest(newPassword: newKey, encryptFileNames: encryptNames, destination: destination)
        let shouldSave = !isRemove && draft.saveToPasswordBook
        let label = shouldSave ? draft.bookLabel.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let currentPW = draft.currentPassword.isEmpty ? nil : SecurePassword(draft.currentPassword)
        let token = generation

        switch target {
        case let .session(session, expectedVersion):
            guard session.canOperate, session.archiveVersion == expectedVersion else {
                sourceStale = true
                inlineError = L("原压缩包已发生变化，请关闭此窗口并重新打开后再试。")
                return
            }
            let needsVerification: Bool = {
                if case .inPlace(_, true, _) = capability { return !session.isPasswordVerifiedForProtection }
                return currentPW != nil && !session.isPasswordVerifiedForProtection
            }()
            if needsVerification {
                guard let currentPW else {
                    inlineError = L("请输入当前密码。")
                    return
                }
                submitting = true
                submitTask?.cancel()
                submitTask = Task { [weak self] in
                    guard let self else { return }
                    do {
                        let proof = try await session.verifyAndAdoptPassword(currentPW)
                        guard self.isAlive(token) else { return }
                        try session.rebuildProtection(
                            request,
                            expectedArchiveVersion: expectedVersion,
                            verification: proof,
                            saveToPasswordBook: shouldSave,
                            label: label
                        )
                        self.markAcceptedAndClose()
                    } catch {
                        self.handleSubmitError(error, token: token)
                    }
                }
            } else {
                do {
                    try session.rebuildProtection(
                        request,
                        expectedArchiveVersion: expectedVersion,
                        saveToPasswordBook: shouldSave,
                        label: label
                    )
                    markAcceptedAndClose()
                } catch {
                    handleSubmitError(error, token: token)
                }
            }

        case .localURL:
            guard let localProbe else {
                sourceStale = true
                inlineError = L("原压缩包已发生变化，请关闭此窗口并重新打开后再试。")
                return
            }
            submitting = true
            let keyForSubmit = currentPW ?? knownLocalPassword
            submitTask?.cancel()
            submitTask = Task { [weak self] in
                guard let self else { return }
                do {
                    try await self.app.rebuildLocalProtection(
                        localProbe,
                        currentPassword: keyForSubmit,
                        request: request,
                        saveToPasswordBook: shouldSave,
                        label: label
                    )
                    guard self.isAlive(token) else { return }
                    self.markAcceptedAndClose()
                } catch {
                    self.handleSubmitError(error, token: token)
                }
            }
        }
    }

    private func markAcceptedAndClose() {
        acceptedRebuild = true
        generation = UUID()
        let p = probeTask; probeTask = nil; p?.cancel()
        let b = bookTask; bookTask = nil; b?.cancel()
        submitTask = nil
        submitting = false
        checkingBook = false
        draft.clearAll()
        knownLocalPassword = nil
        if !closed {
            closed = true
            onClose()
        }
    }

    private func handleSubmitError(_ error: Error, token: UUID) {
        guard isAlive(token) else { return }
        submitting = false
        if error is CancellationError || (error as? ArchiveError) == .cancelled {
            return
        }
        if (error as? ArchiveError) == .sourceChanged {
            sourceStale = true
            inlineError = L("原压缩包已发生变化，请关闭此窗口并重新打开后再试。")
            return
        }
        switch error as? ArchiveError {
        case .wrongPassword, .passwordRequired:
            inlineError = L("当前密码不正确，请重试。")
        default:
            inlineError = Failure.from(error)?.message ?? Failure.from(error)?.title ?? error.localizedDescription
        }
    }

    func handleDisappear() {
        cancel(dismiss: false)
    }

    func cancel(dismiss: Bool) {
        draft.clearAll()
        knownLocalPassword = nil
        if acceptedRebuild {
            if dismiss, !closed {
                closed = true
                onClose()
            }
            return
        }
        guard !closed else { return }
        closed = true
        generation = UUID()
        let p = probeTask; probeTask = nil; p?.cancel()
        let b = bookTask; bookTask = nil; b?.cancel()
        let s = submitTask; submitTask = nil; s?.cancel()
        submitting = false
        checkingBook = false
        cancelOwningSessionVerification()
        if dismiss {
            onClose()
        }
    }

    private func cancelOwningSessionVerification() {
        switch target {
        case let .session(session, _):
            session.cancelPasswordVerification()
        case .localURL:
            if let firstURL = localProbe?.firstVolumeURL,
               let matching = app.sessions.first(where: {
                   $0.url.standardizedFileURL.path == firstURL.standardizedFileURL.path && $0.isVerifyingPassword
               }) {
                matching.cancelPasswordVerification()
            }
        }
    }
}

/// All-format Encrypt / Change Password / Remove Password / Save-As Encrypted sheet (`460pt`, `GEOM-01` `34pt`).
struct ArchivePasswordSheet: View, Redacted {
    @Environment(AppModel.self) private var app
    let target: ProtectionSheetTarget
    let close: () -> Void
    private let injectedController: ProtectionSheetController?
    @State private var ownedController: ProtectionSheetController?

    init(target: ProtectionSheetTarget, controller: ProtectionSheetController? = nil, close: @escaping () -> Void) {
        self.target = target
        self.injectedController = controller
        self.close = close
    }

    private var activeController: ProtectionSheetController? {
        injectedController ?? ownedController
    }

    var body: some View {
        Group {
            if let controller = activeController {
                sheetContent(controller: controller)
            } else {
                probingView
            }
        }
        .frame(width: 460)
        .onAppear {
            let controller = ensureController()
            controller.startInitialProbe()
        }
        .onExitCommand {
            activeController?.cancel(dismiss: true)
        }
        .onDisappear {
            activeController?.handleDisappear()
        }
    }

    private func ensureController() -> ProtectionSheetController {
        if let injectedController { return injectedController }
        if let ownedController { return ownedController }
        let created = ProtectionSheetController(target: target, app: app, onClose: close)
        ownedController = created
        return created
    }

    private var probingView: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.regular)
            Text(L("正在检查压缩包加密能力…"))
                .font(Theme.body)
                .foregroundStyle(Theme.ink2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .padding(.horizontal, 20)
    }

    @ViewBuilder
    private func sheetContent(controller: ProtectionSheetController) -> some View {
        VStack(spacing: 0) {
            switch controller.loadState {
            case .probing:
                probingView
            case let .needsCurrentPassword(attempts):
                localUnlockStep(controller: controller, wrongAttempts: attempts)
            case let .failed(message):
                failedStep(controller: controller, message: message)
            case let .ready(ready):
                readyStep(controller: controller, ready: ready)
            }
        }
    }

    // MARK: Step — Local Unlock Before Probe

    private func localUnlockStep(controller: ProtectionSheetController, wrongAttempts: Int) -> some View {
        @Bindable var controller = controller
        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                sheetHeader(symbol: "lock.fill", tint: Theme.warn, bg: Theme.warnSoft, title: L("输入当前密码"), subtitle: controller.sourceFileName)
                if wrongAttempts > 0 {
                    Text(L("当前密码不正确，请重试。"))
                        .font(Theme.caption)
                        .foregroundStyle(Theme.risk)
                } else {
                    Text(L("此压缩包已加密，请先输入当前密码以继续修改或另存。"))
                        .font(Theme.caption)
                        .foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                PasswordInputField(
                    text: $controller.draft.currentPassword,
                    prompt: L("当前密码"),
                    autofocus: true,
                    anchorID: "sheet.password.currentField",
                    onSubmit: { controller.submitLocalUnlock() }
                )
            }
            .padding(20)

            HStack {
                cancelButton(controller: controller, title: L("取消"))
                Gap()
                Button(L("验证并继续")) { controller.submitLocalUnlock() }
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(controller.draft.currentPassword.isEmpty || controller.submitting)
                    .background(ToolbarFrameAnchor(id: "sheet.password.submitButton"))
                    .accessibilityIdentifier("sheet.password.submitButton")
            }
            .dialogFoot()
        }
    }

    // MARK: Step — Failed

    private func failedStep(controller: ProtectionSheetController, message: String) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                sheetHeader(symbol: "exclamationmark.triangle.fill", tint: Theme.risk, bg: Theme.riskSoft, title: L("无法检查压缩包"), subtitle: controller.sourceFileName)
                Text(message)
                    .font(Theme.body)
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
            HStack {
                Spacer()
                cancelButton(controller: controller, title: L("关闭"))
            }
            .dialogFoot()
        }
    }

    // MARK: Step — Ready

    @ViewBuilder
    private func readyStep(controller: ProtectionSheetController, ready: ProtectionSheetController.ReadyState) -> some View {
        switch ready.capability {
        case let .inPlace(format, currentlyEncrypted, hasEncryptedHeaders):
            inPlaceBody(
                controller: controller,
                format: format,
                formatName: ready.formatName,
                displayName: ready.displayName,
                currentlyEncrypted: currentlyEncrypted,
                hasEncryptedHeaders: hasEncryptedHeaders,
                verified: ready.verified
            )
        case let .saveAsCopyOnly(reason):
            saveAsBody(
                controller: controller,
                reason: reason,
                formatName: ready.formatName,
                displayName: ready.displayName
            )
        case let .unavailable(reason):
            unavailableBody(
                controller: controller,
                reason: reason,
                displayName: ready.displayName
            )
        }
    }

    // MARK: In-Place ZIP / 7Z

    private func inPlaceBody(
        controller: ProtectionSheetController,
        format: ArchiveFormat,
        formatName: String,
        displayName: String,
        currentlyEncrypted: Bool,
        hasEncryptedHeaders: Bool,
        verified: Bool
    ) -> some View {
        @Bindable var controller = controller
        let isSevenZip = format == .sevenZip
        let isSaveAs = controller.draft.mode == .change && controller.draft.destinationMode == .saveAsCopy
        let targetIsZIP = isSaveAs ? (controller.draft.targetFormat == .zip) : !isSevenZip
        let requiresNewPassword = !(currentlyEncrypted && controller.draft.mode == .remove)
        let needsCurrentPrompt = currentlyEncrypted && !verified
        let validation = ProtectionValidator.validate(
            newPassword: controller.draft.newPassword,
            confirmPassword: controller.draft.confirmPassword,
            targetIsZIP: targetIsZIP,
            isSaveAs: isSaveAs,
            outputName: controller.draft.outputName,
            requireNewPassword: requiresNewPassword
        )
        let canSubmit = !controller.submitting
            && !controller.checkingBook
            && !controller.sourceStale
            && !controller.requiresReconfirmation
            && validation.isValid
            && (!needsCurrentPrompt || !controller.draft.currentPassword.isEmpty)
        let primaryLabel = controller.primaryButtonTitle ?? L("更新密码")

        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                sheetHeader(
                    symbol: currentlyEncrypted ? "key.fill" : "lock.fill",
                    tint: Theme.accentTextOnSubtle,
                    bg: Theme.accentSoft,
                    title: currentlyEncrypted ? L("修改或取消密码") : L("加密压缩包"),
                    subtitle: "\(displayName) · \(formatName)"
                )

                if currentlyEncrypted {
                    Segmented(
                        selection: $controller.draft.mode,
                        choices: [ProtectionDraft.Mode.change, .remove],
                        name: { $0 == .change ? L("修改密码") : L("移除密码") },
                        height: Theme.formControlHeight,
                        anchorID: { $0 == .change ? "sheet.password.mode.change" : "sheet.password.mode.remove" }
                    ) { mode in
                        Text(mode == .change ? L("修改密码") : L("移除密码"))
                            .frame(maxWidth: .infinity)
                    }
                    .frame(maxWidth: .infinity)
                    .background(ToolbarFrameAnchor(id: "sheet.password.modeSegmented"))
                    .accessibilityIdentifier("sheet.password.modeSegmented")

                    if verified {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.ok)
                            Text(L("已验证当前密码，无需重复输入"))
                                .font(Theme.caption)
                                .foregroundStyle(Theme.ok)
                        }
                    } else if needsCurrentPrompt {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(L("当前密码"))
                                    .font(Theme.caption.weight(.medium))
                                    .foregroundStyle(Theme.ink2)
                                Spacer()
                                if case .session = controller.target {
                                    Button(L("尝试密码本")) {
                                        controller.tryUnlockWithPasswordBook()
                                    }
                                    .buttonStyle(.plain)
                                    .font(Theme.micro.weight(.medium))
                                    .foregroundStyle(Theme.textAccent)
                                    .disabled(controller.checkingBook || controller.submitting || controller.sourceStale)
                                    .background(ToolbarFrameAnchor(id: "sheet.password.tryBookButton"))
                                    .accessibilityIdentifier("sheet.password.tryBookButton")
                                }
                            }
                            PasswordInputField(
                                text: $controller.draft.currentPassword,
                                prompt: L("输入当前密码"),
                                autofocus: true,
                                anchorID: "sheet.password.currentField"
                            )
                        }
                    }
                }

                if controller.draft.mode == .remove && currentlyEncrypted {
                    infoBanner(
                        text: L("移除密码后，将先生成一份不加密的新副本并校验完整，再替换原文件。之后打开此压缩包将不再需要密码。"),
                        fg: Theme.ink2,
                        bg: Theme.dataSubtle,
                        border: Theme.line
                    )
                } else {
                    newPasswordSection(
                        controller: controller,
                        targetIsZIP: targetIsZIP,
                        validation: validation,
                        autofocus: !needsCurrentPrompt
                    )

                    if isSaveAs {
                        saveAsDestinationFields(controller: controller, outputNameError: validation.outputNameError)
                    }

                    if isSevenZip {
                        VStack(alignment: .leading, spacing: 3) {
                            Toggle(L("同时加密文件名（推荐）"), isOn: $controller.draft.encryptFileNames)
                                .toggleStyle(CheckboxStyle())
                                .font(Theme.caption)
                                .accessibilityIdentifier("sheet.password.encryptNames")
                            Text(currentlyEncrypted && hasEncryptedHeaders
                                 ? L("默认沿用原包设置；开启后未输入密码前无法看到包内文件列表。")
                                 : L("开启后，未输入密码前无法看到包内文件列表。"))
                                .font(Theme.micro)
                                .foregroundStyle(Theme.ink3)
                                .padding(.leading, 22)
                        }
                    } else {
                        Text(L("采用 AES-256 加密；ZIP 密码仅支持可见英文字符与符号，文件名仍可见。"))
                            .font(Theme.micro)
                            .foregroundStyle(Theme.ink3)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 12) {
                        Text(L("写入方式"))
                            .font(Theme.caption)
                            .foregroundStyle(Theme.ink2)
                        Spacer()
                        Segmented(
                            selection: $controller.draft.destinationMode,
                            choices: [ProtectionDraft.DestinationMode.replaceOriginal, .saveAsCopy],
                            name: { $0 == .replaceOriginal ? L("替换原文件") : L("另存为副本") },
                            height: Theme.formControlHeight,
                            anchorID: { $0 == .replaceOriginal ? "sheet.password.destination.replace" : "sheet.password.destination.copy" }
                        ) { dest in
                            Text(dest == .replaceOriginal ? L("替换原文件") : L("另存为副本"))
                        }
                    }

                    passwordBookSection(controller: controller)

                    if !isSaveAs {
                        infoBanner(
                            text: L("先校验副本完整再替换原文件，中途取消不损坏原包。"),
                            fg: Theme.ink2,
                            bg: Theme.dataSubtle,
                            border: Theme.line
                        )
                    }
                }

                reconfirmationAndErrorSection(controller: controller)
            }
            .padding(20)

            HStack(spacing: 8) {
                cancelButton(controller: controller, title: L("取消"))
                Gap()
                Button(primaryLabel) {
                    controller.submit()
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
                .background(ToolbarFrameAnchor(id: "sheet.password.submitButton"))
                .accessibilityIdentifier("sheet.password.submitButton")
                .accessibilityLabel(primaryLabel)
            }
            .dialogFoot()
        }
    }

    // MARK: Save-As-Copy Only

    private func saveAsBody(
        controller: ProtectionSheetController,
        reason: ArchiveProtectionCapability.Reason,
        formatName: String,
        displayName: String
    ) -> some View {
        @Bindable var controller = controller
        let targetIsZIP = controller.draft.targetFormat == .zip
        let validation = ProtectionValidator.validate(
            newPassword: controller.draft.newPassword,
            confirmPassword: controller.draft.confirmPassword,
            targetIsZIP: targetIsZIP,
            isSaveAs: true,
            outputName: controller.draft.outputName
        )
        let canSubmit = !controller.submitting
            && !controller.checkingBook
            && !controller.sourceStale
            && !controller.requiresReconfirmation
            && validation.isValid

        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                sheetHeader(
                    symbol: "lock.fill",
                    tint: Theme.accentTextOnSubtle,
                    bg: Theme.accentSoft,
                    title: L("另存为加密压缩包"),
                    subtitle: displayName
                )

                infoBanner(
                    text: ProtectionValidator.copyOnlyReasonText(reason, formatName: formatName),
                    fg: Theme.info,
                    bg: Theme.infoSoft,
                    border: Theme.infoLine,
                    symbol: "info.circle.fill"
                )

                HStack(spacing: 12) {
                    Text(L("导出格式"))
                        .font(Theme.caption)
                        .foregroundStyle(Theme.ink2)
                    Spacer()
                    Segmented(
                        selection: $controller.draft.targetFormat,
                        choices: [CreationRequest.Format.zip, .sevenZip],
                        name: { $0 == .zip ? "ZIP (AES-256)" : "7Z (AES-256)" },
                        height: Theme.formControlHeight,
                        anchorID: { $0 == .zip ? "sheet.saveEncrypted.format.zip" : "sheet.saveEncrypted.format.7z" }
                    ) { fmt in
                        Text(fmt == .zip ? "ZIP (AES-256)" : "7Z (AES-256)")
                    }
                    .background(ToolbarFrameAnchor(id: "sheet.saveEncrypted.formatSegmented"))
                    .accessibilityIdentifier("sheet.saveEncrypted.formatSegmented")
                }

                saveAsDestinationFields(controller: controller, outputNameError: validation.outputNameError)

                Rule()

                newPasswordSection(
                    controller: controller,
                    targetIsZIP: targetIsZIP,
                    validation: validation,
                    autofocus: true
                )

                if targetIsZIP {
                    Text(L("采用 AES-256 加密；ZIP 密码仅支持可见英文字符与符号，文件名仍可见。"))
                        .font(Theme.micro)
                        .foregroundStyle(Theme.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Toggle(L("同时加密文件名（推荐）"), isOn: $controller.draft.encryptFileNames)
                        .toggleStyle(CheckboxStyle())
                        .font(Theme.caption)
                        .accessibilityIdentifier("sheet.password.encryptNames")
                }

                passwordBookSection(controller: controller)

                reconfirmationAndErrorSection(controller: controller)
            }
            .padding(20)

            HStack(spacing: 8) {
                cancelButton(controller: controller, title: L("取消"))
                Gap()
                Button(L("另存为加密压缩包")) {
                    controller.submit()
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
                .background(ToolbarFrameAnchor(id: "sheet.password.submitButton"))
                .accessibilityIdentifier("sheet.password.submitButton")
                .accessibilityLabel(L("另存为加密压缩包"))
            }
            .dialogFoot()
        }
    }

    // MARK: Unavailable

    private func unavailableBody(controller: ProtectionSheetController, reason: ArchiveProtectionCapability.Reason, displayName: String) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                sheetHeader(
                    symbol: "exclamationmark.triangle.fill",
                    tint: Theme.risk,
                    bg: Theme.riskSoft,
                    title: L("无法修改加密保护"),
                    subtitle: displayName
                )
                infoBanner(
                    text: ProtectionValidator.unavailableReasonText(reason),
                    fg: Theme.risk,
                    bg: Theme.riskSoft,
                    border: Theme.riskLine,
                    symbol: "xmark.octagon.fill"
                )
            }
            .padding(20)

            HStack(spacing: 8) {
                cancelButton(controller: controller, title: L("关闭"))
                Gap()
                Button(L("无法继续")) {}
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(true)
                    .background(ToolbarFrameAnchor(id: "sheet.password.submitButton"))
                    .accessibilityIdentifier("sheet.password.submitButton")
            }
            .dialogFoot()
        }
    }

    // MARK: Reusable Sections

    private func cancelButton(controller: ProtectionSheetController, title: String) -> some View {
        Button(title) {
            controller.cancel(dismiss: true)
        }
        .keyboardShortcut(.cancelAction)
        .background(ToolbarFrameAnchor(id: "sheet.password.cancelButton"))
        .accessibilityIdentifier("sheet.password.cancelButton")
    }

    @ViewBuilder
    private func reconfirmationAndErrorSection(controller: ProtectionSheetController) -> some View {
        if let inlineError = controller.inlineError {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(inlineError)
                    .font(Theme.caption)
                    .foregroundStyle(controller.requiresReconfirmation ? Theme.warn : Theme.risk)
                    .fixedSize(horizontal: false, vertical: true)
                if controller.requiresReconfirmation {
                    Spacer(minLength: 4)
                    Button(L("确认设置")) {
                        controller.confirmSettingsAfterCapabilityChange()
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .accessibilityIdentifier("sheet.password.confirmSettingsButton")
                }
            }
        }
    }

    private func sheetHeader(symbol: String, tint: Color, bg: Color, title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 36, height: 36)
                .background(bg, in: .circle)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.title)
                    .foregroundStyle(Theme.ink)
                Text(subtitle)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
    }

    private func newPasswordSection(
        controller: ProtectionSheetController,
        targetIsZIP: Bool,
        validation: ProtectionValidator.Validation,
        autofocus: Bool
    ) -> some View {
        @Bindable var controller = controller
        return VStack(alignment: .leading, spacing: 8) {
            PasswordInputField(
                text: $controller.draft.newPassword,
                prompt: L("新密码"),
                autofocus: autofocus,
                anchorID: "sheet.password.newField"
            )
            if let warn = validation.zipASCIIWarning {
                Text(warn)
                    .font(Theme.micro)
                    .foregroundStyle(Theme.warn)
            } else if !controller.draft.newPassword.isEmpty, let error = validation.newPasswordError {
                Text(error)
                    .font(Theme.micro)
                    .foregroundStyle(Theme.risk)
            }
            PasswordInputField(
                text: $controller.draft.confirmPassword,
                prompt: L("确认新密码"),
                anchorID: "sheet.password.confirmField"
            )
            if !controller.draft.confirmPassword.isEmpty, let error = validation.confirmError {
                Text(error)
                    .font(Theme.micro)
                    .foregroundStyle(Theme.risk)
            }
        }
    }

    private func saveAsDestinationFields(controller: ProtectionSheetController, outputNameError: String?) -> some View {
        @Bindable var controller = controller
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(L("文件名称"))
                    .font(Theme.caption)
                    .foregroundStyle(Theme.ink2)
                    .frame(width: 56, alignment: .leading)
                FamilyField {
                    TextField("", text: $controller.draft.outputName, prompt: Text(L("新文件名")).foregroundStyle(Theme.ink3))
                        .accessibilityLabel(L("文件名称"))
                        .accessibilityIdentifier("sheet.password.outputNameField")
                }
                .background(ToolbarFrameAnchor(id: "sheet.password.outputNameField"))
                Text(".\(controller.draft.targetFormat.fileExtension)")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Theme.ink3)
            }
            if let outputNameError, !controller.draft.outputName.isEmpty {
                Text(outputNameError)
                    .font(Theme.micro)
                    .foregroundStyle(Theme.risk)
                    .padding(.leading, 66)
            }
            HStack(spacing: 10) {
                Text(L("保存位置"))
                    .font(Theme.caption)
                    .foregroundStyle(Theme.ink2)
                    .frame(width: 56, alignment: .leading)
                Text(Format.abbreviatedPath(controller.draft.destinationFolder))
                    .font(Theme.caption)
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(controller.draft.destinationFolder.path)
                Button(L("更改…")) { chooseDestinationFolder(controller: controller) }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
    }

    private func passwordBookSection(controller: ProtectionSheetController) -> some View {
        @Bindable var controller = controller
        return VStack(alignment: .leading, spacing: 6) {
            Toggle(L("同时保存到本机密码本（仅存钥匙串）"), isOn: $controller.draft.saveToPasswordBook)
                .toggleStyle(CheckboxStyle())
                .font(Theme.caption)
                .accessibilityIdentifier("sheet.password.saveToBook")
            if controller.draft.saveToPasswordBook {
                FamilyField {
                    TextField("", text: $controller.draft.bookLabel, prompt: Text(L("备注（可选），如：某 CRO / 项目代号")).foregroundStyle(Theme.ink3))
                        .accessibilityLabel(L("备注（可选），如：某 CRO / 项目代号"))
                }
                .padding(.leading, 22)
                Text(L("改密或移除密码不会自动改写或删除已有密码本条目。"))
                    .font(Theme.micro)
                    .foregroundStyle(Theme.ink3)
                    .padding(.leading, 22)
            }
        }
    }

    private func infoBanner(text: String, fg: Color, bg: Color, border: Color, symbol: String? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous)
        return HStack(alignment: .top, spacing: 8) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(fg)
                    .padding(.top, 1)
            }
            Text(text)
                .font(Theme.caption)
                .foregroundStyle(fg)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(bg, in: shape)
        .overlay(shape.strokeBorder(border, lineWidth: 0.75))
    }

    private func chooseDestinationFolder(controller: ProtectionSheetController) {
        let panel = NSOpenPanel()
        panel.appearance = NSApp.appearance
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = controller.draft.destinationFolder
        if panel.runModal() == .OK, let folder = panel.url {
            controller.draft.destinationFolder = folder
        }
    }
}
