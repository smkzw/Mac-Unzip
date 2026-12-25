import AppKit
import ArchiveKit

extension AppPreferences {
    enum DefaultConflictPolicy: String { case ask, keepBoth, overwrite, skip }
    static var defaultConflictPolicy: DefaultConflictPolicy {
        get { UserDefaults.standard.string(forKey: "extraction.conflict").flatMap(DefaultConflictPolicy.init(rawValue:)) ?? .ask }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "extraction.conflict") }
    }
    static var createContainingFolder: Bool {
        get { UserDefaults.standard.object(forKey: "extraction.container") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "extraction.container") }
    }
    static var extractionOptions: ExtractOptions {
        var options = ExtractOptions()
        options.folderPolicy = createContainingFolder ? .automaticSmart : .extractLoose
        switch defaultConflictPolicy {
        case .ask: options.conflictPolicy = .ask { await ConflictPrompt.decide($0) }
        case .keepBoth: options.conflictPolicy = .keepBoth
        case .overwrite: options.conflictPolicy = .overwrite
        case .skip: options.conflictPolicy = .skip
        }
        return options
    }
}

@MainActor
enum ConflictPrompt {
    static func decide(_ item: ConflictItem) async -> ConflictDecision {
        guard !Task.isCancelled else { return .cancel }
        let alert = NSAlert()
        alert.messageText = L("目标已存在同名项目")
        alert.informativeText = item.destination.path
        alert.addButton(withTitle: L("保留两者"))
        alert.addButton(withTitle: L("跳过"))
        alert.addButton(withTitle: L("覆盖"))
        alert.addButton(withTitle: L("取消"))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = L("应用到剩余冲突")
        let response: NSApplication.ModalResponse
        if let window = NSApp.keyWindow {
            response = await withTaskCancellationHandler {
                await alert.beginSheetModal(for: window)
            } onCancel: {
                Task { @MainActor in
                    if let parent = alert.window.sheetParent { parent.endSheet(alert.window, returnCode: .cancel) }
                }
            }
        } else { return .cancel }
        guard !Task.isCancelled else { return .cancel }
        let action: ConflictDecision.Action
        switch response {
        case .alertFirstButtonReturn: action = .keepBoth
        case .alertSecondButtonReturn: action = .skip
        case .alertThirdButtonReturn: action = .overwrite
        default: action = .cancel
        }
        return ConflictDecision(action, applyToRemaining: alert.suppressionButton?.state == .on)
    }
}
