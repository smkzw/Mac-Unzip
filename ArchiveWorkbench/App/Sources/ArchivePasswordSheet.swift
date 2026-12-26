import AppKit
import ArchiveKit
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

/// All-format Encrypt / Change Password / Remove Password / Save-As Encrypted sheet (`460pt`, `GEOM-01` `34pt`).
struct ArchivePasswordSheet: View, Redacted {
    @Environment(AppModel.self) private var app
    let target: ProtectionSheetTarget
    let close: () -> Void

    private enum LoadState {
        case probing
        case needsCurrentPassword(wrongAttempts: Int)
        case ready(ArchiveProtectionCapability, formatName: String, displayName: String, verified: Bool, sourceURL: URL, knownPassword: SecurePassword?)
        case failed(String)
    }

    @State private var loadState: LoadState = .probing
    @State private var localProbe: LocalProtectionProbe?
    @State private var draft = ProtectionDraft()
    @State private var inlineError: String?
    @State private var submitting = false

    private var sourceFileName: String {
        switch target {
        case let .session(session, _): session.name
        case let .localURL(url): url.lastPathComponent
        }
    }

    private var sourceParent: URL {
        switch target {
        case let .session(session, _): session.originDirectoryURL
        case let .localURL(url): url.deletingLastPathComponent()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch loadState {
                case .probing:
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.regular)
                        Text(L("正在检查压缩包加密能力…"))
                            .font(Theme.body)
                            .foregroundStyle(Theme.ink2)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 44)
                    .padding(.horizontal, 20)

                case let .needsCurrentPassword(attempts):
                    localUnlockStep(wrongAttempts: attempts)

                case let .failed(message):
                    failedStep(message: message)

                case let .ready(capability, formatName, displayName, verified, sourceURL, _):
                    readyStep(
                        capability: capability,
                        formatName: formatName,
                        displayName: displayName,
                        verified: verified,
                        sourceURL: sourceURL
                    )
                }
            }
        }
        .frame(width: 460)
        .task { await probeInitialCapability() }
        .onDisappear { draft.clearAll() }
    }

    // MARK: Probing

    private func probeInitialCapability() async {
        draft.destinationFolder = sourceParent
        draft.outputName = Naming.stem(of: sourceFileName) + L("_加密")
        switch target {
        case let .session(session, expectedVersion):
            guard session.archiveVersion == expectedVersion, let opened = session.archive else {
                loadState = .failed(L("压缩包状态已变化，请关闭后重试。"))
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
            if case let .inPlace(format, currentlyEncrypted, hasEncryptedHeaders) = cap {
                draft.targetFormat = format == .sevenZip ? .sevenZip : .zip
                draft.encryptFileNames = currentlyEncrypted ? hasEncryptedHeaders : true
                draft.destinationMode = .replaceOriginal
                draft.mode = .change
            } else {
                draft.targetFormat = .zip
                draft.encryptFileNames = true
                draft.destinationMode = .saveAsCopy
            }
            loadState = .ready(cap, formatName: formatName, displayName: displayName, verified: verified, sourceURL: sourceURL, knownPassword: nil)

        case let .localURL(url):
            await probeLocal(url, with: nil, attempts: 0)
        }
    }

    private func probeLocal(_ url: URL, with key: SecurePassword?, attempts: Int) async {
        do {
            let probe = try await app.probeProtection(url, password: key)
            localProbe = probe
            let cap = probe.capability
            let ext = url.pathExtension.uppercased()
            if case let .inPlace(format, currentlyEncrypted, hasEncryptedHeaders) = cap {
                draft.targetFormat = format == .sevenZip ? .sevenZip : .zip
                draft.encryptFileNames = currentlyEncrypted ? hasEncryptedHeaders : true
                draft.destinationMode = .replaceOriginal
                draft.mode = .change
            } else {
                draft.targetFormat = .zip
                draft.encryptFileNames = true
                draft.destinationMode = .saveAsCopy
            }
            let isVerified: Bool = {
                if case .inPlace(_, let currentlyEncrypted, _) = cap { return !currentlyEncrypted || key != nil }
                return true
            }()
            loadState = .ready(cap, formatName: ext, displayName: url.lastPathComponent, verified: isVerified, sourceURL: url, knownPassword: key)
        } catch ArchiveError.passwordRequired {
            loadState = .needsCurrentPassword(wrongAttempts: attempts)
        } catch ArchiveError.wrongPassword {
            loadState = .needsCurrentPassword(wrongAttempts: attempts + 1)
        } catch {
            loadState = .failed(Failure.from(error)?.message ?? error.localizedDescription)
        }
    }

    // MARK: Step — Local Unlock Before Probe

    private func localUnlockStep(wrongAttempts: Int) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                sheetHeader(symbol: "lock.fill", tint: Theme.warn, bg: Theme.warnSoft, title: L("输入当前密码"), subtitle: sourceFileName)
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
                    text: $draft.currentPassword,
                    prompt: L("当前密码"),
                    autofocus: true,
                    anchorID: "sheet.password.currentField",
                    onSubmit: { submitLocalUnlock() }
                )
            }
            .padding(20)

            HStack {
                Button(L("取消")) {
                    draft.clearAll()
                    close()
                }
                .keyboardShortcut(.cancelAction)
                Gap()
                Button(L("验证并继续")) { submitLocalUnlock() }
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.currentPassword.isEmpty || submitting)
                    .background(ToolbarFrameAnchor(id: "sheet.password.submitButton"))
            }
            .dialogFoot()
        }
    }

    private func submitLocalUnlock() {
        guard case let .localURL(url) = target, !draft.currentPassword.isEmpty, !submitting else { return }
        let key = SecurePassword(draft.currentPassword)
        draft.currentPassword = ""
        submitting = true
        Task {
            await probeLocal(url, with: key, attempts: 0)
            submitting = false
        }
    }

    // MARK: Step — Failed

    private func failedStep(message: String) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                sheetHeader(symbol: "exclamationmark.triangle.fill", tint: Theme.risk, bg: Theme.riskSoft, title: L("无法检查压缩包"), subtitle: sourceFileName)
                Text(message)
                    .font(Theme.body)
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
            HStack {
                Spacer()
                Button(L("关闭")) { draft.clearAll(); close() }
                    .keyboardShortcut(.cancelAction)
            }
            .dialogFoot()
        }
    }

    // MARK: Step — Ready

    @ViewBuilder
    private func readyStep(
        capability: ArchiveProtectionCapability,
        formatName: String,
        displayName: String,
        verified: Bool,
        sourceURL: URL
    ) -> some View {
        switch capability {
        case let .inPlace(format, currentlyEncrypted, hasEncryptedHeaders):
            inPlaceBody(
                format: format,
                formatName: formatName,
                displayName: displayName,
                currentlyEncrypted: currentlyEncrypted,
                hasEncryptedHeaders: hasEncryptedHeaders,
                verified: verified,
                sourceURL: sourceURL
            )
        case let .saveAsCopyOnly(reason):
            saveAsBody(
                reason: reason,
                formatName: formatName,
                displayName: displayName,
                sourceURL: sourceURL
            )
        case let .unavailable(reason):
            unavailableBody(
                reason: reason,
                displayName: displayName
            )
        }
    }

    // MARK: In-Place ZIP / 7Z

    private func inPlaceBody(
        format: ArchiveFormat,
        formatName: String,
        displayName: String,
        currentlyEncrypted: Bool,
        hasEncryptedHeaders: Bool,
        verified: Bool,
        sourceURL: URL
    ) -> some View {
        let isSevenZip = format == .sevenZip
        let isSaveAs = draft.mode == .change && draft.destinationMode == .saveAsCopy
        let targetIsZIP = isSaveAs ? (draft.targetFormat == .zip) : !isSevenZip
        let requiresNewPassword = !(currentlyEncrypted && draft.mode == .remove)
        let needsCurrentPrompt = currentlyEncrypted && !verified
        let validation = ProtectionValidator.validate(
            newPassword: draft.newPassword,
            confirmPassword: draft.confirmPassword,
            targetIsZIP: targetIsZIP,
            isSaveAs: isSaveAs,
            outputName: draft.outputName,
            requireNewPassword: requiresNewPassword
        )
        let canSubmit = !submitting && validation.isValid && (!needsCurrentPrompt || !draft.currentPassword.isEmpty)
        let primaryLabel: String = {
            if currentlyEncrypted && draft.mode == .remove { return L("移除密码") }
            if isSaveAs { return L("另存为加密副本") }
            return currentlyEncrypted ? L("更新密码") : L("开始加密")
        }()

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
                        selection: $draft.mode,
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
                                if case let .session(session, _) = target {
                                    Button(L("尝试密码本")) {
                                        Task {
                                            if await session.tryUnlockCurrentWithBook() {
                                                inlineError = nil
                                                await probeInitialCapability()
                                            } else {
                                                inlineError = L("密码本中未匹配到当前密码。")
                                            }
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .font(Theme.micro.weight(.medium))
                                    .foregroundStyle(Theme.textAccent)
                                }
                            }
                            PasswordInputField(
                                text: $draft.currentPassword,
                                prompt: L("输入当前密码"),
                                autofocus: true,
                                anchorID: "sheet.password.currentField"
                            )
                        }
                    }
                }

                if draft.mode == .remove && currentlyEncrypted {
                    infoBanner(
                        text: L("移除密码后，将先生成一份不加密的新副本并校验完整，再替换原文件。之后打开此压缩包将不再需要密码。"),
                        fg: Theme.ink2,
                        bg: Theme.dataSubtle,
                        border: Theme.line
                    )
                } else {
                    newPasswordSection(
                        targetIsZIP: targetIsZIP,
                        validation: validation,
                        autofocus: !needsCurrentPrompt
                    )

                    if isSaveAs {
                        saveAsDestinationFields(outputNameError: validation.outputNameError)
                    }

                    if isSevenZip {
                        VStack(alignment: .leading, spacing: 3) {
                            Toggle(L("同时加密文件名（推荐）"), isOn: $draft.encryptFileNames)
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
                            selection: $draft.destinationMode,
                            choices: [ProtectionDraft.DestinationMode.replaceOriginal, .saveAsCopy],
                            name: { $0 == .replaceOriginal ? L("替换原文件") : L("另存为副本") },
                            height: Theme.formControlHeight
                        ) { dest in
                            Text(dest == .replaceOriginal ? L("替换原文件") : L("另存为副本"))
                        }
                    }

                    passwordBookSection

                    if !isSaveAs {
                        infoBanner(
                            text: L("先校验副本完整再替换原文件，中途取消不损坏原包。"),
                            fg: Theme.ink2,
                            bg: Theme.dataSubtle,
                            border: Theme.line
                        )
                    }
                }

                if let inlineError {
                    Text(inlineError)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.risk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(20)

            HStack(spacing: 8) {
                Button(L("取消")) {
                    draft.clearAll()
                    close()
                }
                .keyboardShortcut(.cancelAction)
                Gap()
                Button(primaryLabel) {
                    submit(capability: .inPlace(format: format, currentlyEncrypted: currentlyEncrypted, hasEncryptedHeaders: hasEncryptedHeaders), sourceURL: sourceURL)
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
                .background(ToolbarFrameAnchor(id: "sheet.password.submitButton"))
                .accessibilityIdentifier("sheet.password.submitButton")
            }
            .dialogFoot()
        }
    }

    // MARK: Save-As-Copy Only

    private func saveAsBody(
        reason: ArchiveProtectionCapability.Reason,
        formatName: String,
        displayName: String,
        sourceURL: URL
    ) -> some View {
        let targetIsZIP = draft.targetFormat == .zip
        let validation = ProtectionValidator.validate(
            newPassword: draft.newPassword,
            confirmPassword: draft.confirmPassword,
            targetIsZIP: targetIsZIP,
            isSaveAs: true,
            outputName: draft.outputName
        )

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
                        selection: $draft.targetFormat,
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

                saveAsDestinationFields(outputNameError: validation.outputNameError)

                Rule()

                newPasswordSection(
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
                    Toggle(L("同时加密文件名（推荐）"), isOn: $draft.encryptFileNames)
                        .toggleStyle(CheckboxStyle())
                        .font(Theme.caption)
                        .accessibilityIdentifier("sheet.password.encryptNames")
                }

                passwordBookSection

                if let inlineError {
                    Text(inlineError)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.risk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(20)

            HStack(spacing: 8) {
                Button(L("取消")) {
                    draft.clearAll()
                    close()
                }
                .keyboardShortcut(.cancelAction)
                Gap()
                Button(L("另存为加密压缩包")) {
                    submit(capability: .saveAsCopyOnly(reason: reason), sourceURL: sourceURL)
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(submitting || !validation.isValid)
                .background(ToolbarFrameAnchor(id: "sheet.password.submitButton"))
                .accessibilityIdentifier("sheet.password.submitButton")
            }
            .dialogFoot()
        }
    }

    // MARK: Unavailable

    private func unavailableBody(reason: ArchiveProtectionCapability.Reason, displayName: String) -> some View {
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
                Button(L("关闭")) { draft.clearAll(); close() }
                    .keyboardShortcut(.cancelAction)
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

    private func newPasswordSection(targetIsZIP: Bool, validation: ProtectionValidator.Validation, autofocus: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            PasswordInputField(
                text: $draft.newPassword,
                prompt: L("新密码"),
                autofocus: autofocus,
                anchorID: "sheet.password.newField"
            )
            if let warn = validation.zipASCIIWarning {
                Text(warn)
                    .font(Theme.micro)
                    .foregroundStyle(Theme.warn)
            } else if !draft.newPassword.isEmpty, let error = validation.newPasswordError {
                Text(error)
                    .font(Theme.micro)
                    .foregroundStyle(Theme.risk)
            }
            PasswordInputField(
                text: $draft.confirmPassword,
                prompt: L("确认新密码"),
                anchorID: "sheet.password.confirmField"
            )
            if !draft.confirmPassword.isEmpty, let error = validation.confirmError {
                Text(error)
                    .font(Theme.micro)
                    .foregroundStyle(Theme.risk)
            }
        }
    }

    private func saveAsDestinationFields(outputNameError: String?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(L("文件名称"))
                    .font(Theme.caption)
                    .foregroundStyle(Theme.ink2)
                    .frame(width: 56, alignment: .leading)
                FamilyField {
                    TextField("", text: $draft.outputName, prompt: Text(L("新文件名")).foregroundStyle(Theme.ink3))
                        .accessibilityLabel(L("文件名称"))
                }
                Text(".\(draft.targetFormat.fileExtension)")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Theme.ink3)
            }
            if let outputNameError, !draft.outputName.isEmpty {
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
                Text(Format.abbreviatedPath(draft.destinationFolder))
                    .font(Theme.caption)
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(draft.destinationFolder.path)
                Button(L("更改…")) { chooseDestinationFolder() }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
    }

    private var passwordBookSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(L("同时保存到本机密码本（仅存钥匙串）"), isOn: $draft.saveToPasswordBook)
                .toggleStyle(CheckboxStyle())
                .font(Theme.caption)
                .accessibilityIdentifier("sheet.password.saveToBook")
            if draft.saveToPasswordBook {
                FamilyField {
                    TextField("", text: $draft.bookLabel, prompt: Text(L("备注（可选），如：某 CRO / 项目代号")).foregroundStyle(Theme.ink3))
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

    private func chooseDestinationFolder() {
        let panel = NSOpenPanel()
        panel.appearance = NSApp.appearance
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = draft.destinationFolder
        if panel.runModal() == .OK, let folder = panel.url {
            draft.destinationFolder = folder
        }
    }

    // MARK: Submit

    private func submit(capability: ArchiveProtectionCapability, sourceURL: URL) {
        guard !submitting else { return }
        inlineError = nil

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

        switch target {
        case let .session(session, expectedVersion):
            guard session.canOperate, session.archiveVersion == expectedVersion else {
                inlineError = L("压缩包状态已变化，请关闭后重试。")
                return
            }
            if let currentPW, !session.isPasswordVerifiedForProtection {
                submitting = true
                Task {
                    do {
                        let proof = try await session.verifyAndAdoptPassword(currentPW)
                        try session.rebuildProtection(request, expectedArchiveVersion: expectedVersion, verification: proof,
                                                      saveToPasswordBook: shouldSave, label: label)
                        draft.clearAll()
                        close()
                    } catch {
                        submitting = false
                        inlineError = Failure.from(error)?.title ?? L("当前密码不正确，请重试。")
                    }
                }
            } else {
                do {
                    try session.rebuildProtection(request, expectedArchiveVersion: expectedVersion,
                                                  saveToPasswordBook: shouldSave, label: label)
                    draft.clearAll()
                    close()
                } catch { inlineError = Failure.from(error)?.title }
            }

        case .localURL:
            guard let localProbe else { return }
            let knownKey: SecurePassword? = {
                if case let .ready(_, _, _, _, _, key) = loadState { return key }
                return nil
            }()
            submitting = true
            Task {
                do {
                    try await app.rebuildLocalProtection(localProbe, currentPassword: currentPW ?? knownKey,
                                                         request: request, saveToPasswordBook: shouldSave, label: label)
                    draft.clearAll()
                    close()
                } catch {
                    submitting = false
                    inlineError = Failure.from(error)?.title ?? L("当前密码不正确，请重试。")
                }
            }
        }
    }
}
