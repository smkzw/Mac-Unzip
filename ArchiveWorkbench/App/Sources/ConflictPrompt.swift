import AppKit
import ArchiveKit
import SwiftUI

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
    @MainActor
    private final class Box {
        weak var sheet: NSWindow?
        var continuation: CheckedContinuation<ConflictDecision, Never>?

        func finish(_ decision: ConflictDecision, dismissed: Bool = false) {
            guard let continuation else { return }
            self.continuation = nil
            let window = sheet
            sheet = nil
            if let window, !dismissed { window.sheetParent?.endSheet(window) }
            continuation.resume(returning: decision)
        }
    }

    static func decide(_ item: ConflictItem, parent: NSWindow? = nil) async -> ConflictDecision {
        guard !Task.isCancelled, let parent = parent ?? NSApp.keyWindow ?? NSApp.mainWindow else { return .cancel }
        let box = Box()
        let decision = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                box.continuation = continuation
                let hosting = NSHostingController(rootView: ConflictSheetView(item: item) { [weak box] in
                    box?.finish($0)
                })
                let sheet = NSWindow(contentViewController: hosting)
                sheet.styleMask = [.titled]
                sheet.titleVisibility = .hidden
                sheet.isReleasedWhenClosed = false
                box.sheet = sheet
                parent.beginSheet(sheet) { [weak sheet] _ in
                    sheet?.contentViewController = nil
                    box.finish(.cancel, dismissed: true)
                }
            }
        } onCancel: {
            Task { @MainActor in box.finish(.cancel) }
        }
        return Task.isCancelled ? .cancel : decision
    }
}
