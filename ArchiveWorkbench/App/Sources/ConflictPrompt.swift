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
    // Never grant unattended overwrite from a public URL, even if the user
    // normally prefers replacement in the interactive app.
    static var finderConflictPolicy: ConflictPolicy {
        if defaultConflictPolicy == .overwrite { return .keepBoth }
        return extractionOptions.conflictPolicy
    }

    static var extractionOptions: ExtractOptions {
        var options = ExtractOptions()
        options.skipSystemJunk = skipSystemJunk
        // When clean extraction is off, preserve even valid AppleDouble files verbatim.
        options.restoreMacMetadata = false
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
    private static var queue: [Box] = []

    @MainActor
    private final class Box {
        let item: ConflictDisplay
        weak var parent: NSWindow?
        weak var sheet: NSWindow?
        var continuation: CheckedContinuation<ConflictDecision, Never>?
        var answer: ConflictDecision?

        init(_ item: ConflictDisplay, parent: NSWindow) {
            self.item = item
            self.parent = parent
        }

        func close(_ decision: ConflictDecision) {
            guard continuation != nil, answer == nil else { return }
            answer = decision
            if let sheet, let parent {
                parent.endSheet(sheet)
            } else {
                // Cancelled while still queued.
                dismissed()
            }
        }

        func dismissed() {
            guard let continuation else { return }
            self.continuation = nil
            sheet?.contentViewController = nil
            sheet = nil
            let wasFirst = queue.first === self
            queue.removeAll { $0 === self }
            continuation.resume(returning: answer ?? .cancel)
            if wasFirst { presentNext() }
        }
    }

    static func makeSheet(for item: ConflictItem, onDecide: @escaping (ConflictDecision) -> Void) -> NSWindow {
        makeSheet(for: ConflictDisplay(item), onDecide: onDecide)
    }

    static func makeSheet(for item: ConflictDisplay, onDecide: @escaping (ConflictDecision) -> Void) -> NSWindow {
        let hosting = NSHostingController(rootView: ConflictSheetView(display: item, decide: onDecide))
        hosting.safeAreaRegions = []
        let sheet = NSWindow(contentViewController: hosting)
        sheet.styleMask = [.titled, .fullSizeContentView]
        sheet.titleVisibility = .hidden
        sheet.titlebarAppearsTransparent = true
        sheet.titlebarSeparatorStyle = .none
        sheet.standardWindowButton(.closeButton)?.isHidden = true
        sheet.standardWindowButton(.miniaturizeButton)?.isHidden = true
        sheet.standardWindowButton(.zoomButton)?.isHidden = true
        sheet.isReleasedWhenClosed = false
        return sheet
    }

    private static func presentNext() {
        guard let box = queue.first, box.sheet == nil else { return }
        guard let parent = box.parent else { box.dismissed(); return }
        if parent.isMiniaturized { parent.deminiaturize(nil) }
        parent.makeKeyAndOrderFront(nil)
        let sheet = makeSheet(for: box.item) { [weak box] in
            box?.close($0)
        }
        box.sheet = sheet
        // A batch extraction sheet can itself be waiting for this decision.
        if parent.attachedSheet != nil {
            parent.beginCriticalSheet(sheet) { _ in box.dismissed() }
        } else {
            parent.beginSheet(sheet) { _ in box.dismissed() }
        }
    }

    static func decide(_ item: ConflictItem, parent: NSWindow? = nil) async -> ConflictDecision {
        await decide(ConflictDisplay(item), parent: parent)
    }

    static func decide(_ item: ConflictDisplay, parent: NSWindow? = nil) async -> ConflictDecision {
        guard !Task.isCancelled else { return .cancel }
        let window = parent ?? MainAppWindow.document ?? NSApp.windows.first {
            !$0.isSheet && $0.identifier?.rawValue != "macOS-settings" && $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized)
        }
        guard var host = window else { return .cancel }
        while let owner = host.sheetParent { host = owner }
        let box = Box(item, parent: host)
        let decision = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                box.continuation = continuation
                queue.append(box)
                if queue.count == 1 { presentNext() }
            }
        } onCancel: {
            Task { @MainActor in box.close(.cancel) }
        }
        return Task.isCancelled ? .cancel : decision
    }
}
