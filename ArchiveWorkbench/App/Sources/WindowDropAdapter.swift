import AppKit
import Foundation
import Observation
import SwiftUI

/// Shared observable state driving the 4-state Liquid Glass Drop Shield and folder row focus ring.
@MainActor
@Observable
final class DropOverlayState {
    private(set) var activePlan: DropPlan?
    private(set) var hoveredFolderNodeID: Int?
    private(set) var targetSessionID: UUID?
    @ObservationIgnored private var observersInstalled = false

    func installObservers() {
        guard !observersInstalled else { return }
        observersInstalled = true
        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reset() }
        }
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reset() }
        }
    }

    func update(plan: DropPlan, hoveredFolderNodeID: Int?, sessionID: UUID?) {
        installObservers()
        activePlan = plan
        self.hoveredFolderNodeID = hoveredFolderNodeID
        targetSessionID = sessionID
    }

    func reset() {
        activePlan = nil
        hoveredFolderNodeID = nil
        targetSessionID = nil
    }
}

/// Thin AppKit `NSDraggingDestination` adapter installed across the window so drags
/// over Welcome, blank areas, Tab Strip, Status Bar, and Gallery share the exact same
/// `draggingSequenceNumber` batch ID and `archiveVersion` capture as `EntryTable`.
struct WindowDropAdapter: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> WindowDropCatcherView {
        let view = WindowDropCatcherView()
        view.model = model
        return view
    }

    func updateNSView(_ view: WindowDropCatcherView, context: Context) {
        view.model = model
    }
}

final class WindowDropCatcherView: NSView {
    weak var model: AppModel?
    private var validatedBatch: (id: String, version: Int)?
    private var lastDraggingInfo: (any NSDraggingInfo)?
    private var flagsMonitor: Any?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { nil }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let newWindow, model === AppModel.shared {
            MainAppWindow.document = newWindow
            MacUnzipAppDelegate.shared?.installCloseGuard(on: newWindow)
        }
        if newWindow == nil {
            removeFlagsMonitor()
            model?.dropOverlay.reset()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private func installFlagsMonitor() {
        guard flagsMonitor == nil else { return }
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            if let self, let info = self.lastDraggingInfo {
                _ = self.evaluate(info, modifiers: event.modifierFlags.contains(.option) ? .option : [])
            }
            return event
        }
    }

    private func removeFlagsMonitor() {
        if let monitor = flagsMonitor {
            NSEvent.removeMonitor(monitor)
            flagsMonitor = nil
        }
        lastDraggingInfo = nil
    }

    private func target(for model: AppModel) -> DropInput.Target {
        if let session = model.current {
            return .archiveDirectory(sessionID: session.id, nodeID: session.folder)
        }
        return .welcome
    }

    private func evaluate(_ info: any NSDraggingInfo, modifiers: DropInput.Modifiers) -> NSDragOperation {
        guard let model else { return [] }
        let urls = (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let batchID = String(info.draggingSequenceNumber)
        let currentVersion = model.current?.archiveVersion ?? 0
        if validatedBatch?.id != batchID {
            validatedBatch = (batchID, currentVersion)
        }
        let input = DropInput(
            batchID: batchID,
            urls: urls,
            target: target(for: model),
            modifiers: modifiers,
            archiveVersion: validatedBatch?.version
        )
        let plan: DropPlan
        if let session = model.current {
            plan = session.planDrop(input)
        } else {
            plan = DropRouter().plan(input)
        }
        guard plan.action != .reject else {
            model.dropOverlay.reset()
            return []
        }
        model.dropOverlay.update(plan: plan, hoveredFolderNodeID: nil, sessionID: model.current?.id)
        return .copy
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        lastDraggingInfo = sender
        installFlagsMonitor()
        return evaluate(sender, modifiers: NSEvent.modifierFlags.contains(.option) ? .option : [])
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        lastDraggingInfo = sender
        return evaluate(sender, modifiers: NSEvent.modifierFlags.contains(.option) ? .option : [])
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        removeFlagsMonitor()
        validatedBatch = nil
        model?.dropOverlay.reset()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        removeFlagsMonitor()
        validatedBatch = nil
        model?.dropOverlay.reset()
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer {
            removeFlagsMonitor()
            validatedBatch = nil
            model?.dropOverlay.reset()
        }
        guard let model else { return false }
        let urls = (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let batchID = String(sender.draggingSequenceNumber)
        let expected = validatedBatch?.id == batchID ? validatedBatch?.version : nil
        let input = DropInput(
            batchID: batchID,
            urls: urls,
            target: target(for: model),
            modifiers: NSEvent.modifierFlags.contains(.option) ? .option : [],
            archiveVersion: expected
        )
        return model.receive(input)
    }
}
