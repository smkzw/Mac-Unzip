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
    static func decide(_ item: ConflictItem) async -> ConflictDecision {
        guard !Task.isCancelled else { return .cancel }
        guard let parent = NSApp.keyWindow ?? NSApp.mainWindow else { return .cancel }

        @MainActor final class Box {
            var sheet: NSWindow?
            var resolved = false
        }
        let box = Box()

        let decision = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<ConflictDecision, Never>) in
                let hosting = NSHostingController(rootView: ConflictSheetView(item: item) { answer in
                    guard !box.resolved else { return }
                    box.resolved = true
                    if let sheet = box.sheet {
                        parent.endSheet(sheet)
                    }
                    continuation.resume(returning: answer)
                })
                let sheet = NSWindow(contentViewController: hosting)
                sheet.styleMask = [.titled]
                sheet.titleVisibility = .hidden
                sheet.isReleasedWhenClosed = false
                box.sheet = sheet
                parent.beginSheet(sheet) { _ in
                    guard !box.resolved else { return }
                    box.resolved = true
                    continuation.resume(returning: .cancel)
                }
            }
        } onCancel: {
            Task { @MainActor in
                if let sheet = box.sheet, sheet.sheetParent != nil {
                    parent.endSheet(sheet)
                }
            }
        }
        return Task.isCancelled ? .cancel : decision
    }
}
