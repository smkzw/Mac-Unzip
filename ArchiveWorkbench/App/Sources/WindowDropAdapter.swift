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
    private(set) var isTabBarTarget = false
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

    func update(plan: DropPlan, hoveredFolderNodeID: Int?, sessionID: UUID?, isTabBarTarget: Bool = false) {
        installObservers()
        activePlan = plan
        self.hoveredFolderNodeID = hoveredFolderNodeID
        targetSessionID = sessionID
        self.isTabBarTarget = isTabBarTarget
    }

    func reset() {
        activePlan = nil
        hoveredFolderNodeID = nil
        targetSessionID = nil
        isTabBarTarget = false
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
    private var validatedBatch: (input: DropInput, action: DropPlan.Action)?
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
            validatedBatch = nil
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
        if model.showsTabBar, let info = lastDraggingInfo, let root = window?.contentView {
            func containsTabBar(_ view: NSView) -> Bool {
                if let anchor = view as? ToolbarFrameAnchor.AnchorView, anchor.anchorID == "tabStrip" {
                    return anchor.convert(anchor.bounds, to: nil).contains(info.draggingLocation)
                }
                return view.subviews.contains(where: containsTabBar)
            }
            if containsTabBar(root) { return .tabBar }
        }
        if let session = model.current {
            return .archiveDirectory(sessionID: session.id, nodeID: session.folder)
        }
        return .welcome
    }

    private func evaluate(_ info: any NSDraggingInfo, modifiers: DropInput.Modifiers) -> NSDragOperation {
        let urls = (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let batchID = String(info.draggingSequenceNumber)
        return validateDrop(batchID: batchID, urls: urls, modifiers: modifiers) ? .copy : []
    }

    func validateDrop(batchID: String, urls: [URL], modifiers: DropInput.Modifiers) -> Bool {
        guard let model else { return false }
        let destination = target(for: model)
        let input = DropInput(
            batchID: batchID,
            urls: urls,
            target: destination,
            modifiers: modifiers,
            archiveVersion: destination == .tabBar ? nil : model.current?.archiveVersion ?? 0
        )
        let plan: DropPlan
        if input.target != .tabBar, let session = model.current {
            plan = session.planDrop(input)
        } else {
            plan = DropRouter().plan(input)
        }
        if let previous = validatedBatch?.input, previous.batchID == batchID,
           previous.target != .tabBar, input.target != .tabBar,
           previous.target != input.target || previous.archiveVersion != input.archiveVersion {
            model.dropOverlay.reset()
            return false
        }
        guard plan.action != .reject else {
            validatedBatch = nil
            model.dropOverlay.reset()
            return false
        }
        validatedBatch = (input, plan.action)
        model.dropOverlay.update(plan: plan, hoveredFolderNodeID: nil, sessionID: model.current?.id, isTabBarTarget: destination == .tabBar)
        return true
    }

    func commitDrop(batchID: String, urls: [URL], modifiers: DropInput.Modifiers) -> Bool {
        defer { validatedBatch = nil; model?.dropOverlay.reset() }
        guard let model, let validatedBatch else { return false }
        let destination = target(for: model)
        let input = DropInput(batchID: batchID, urls: urls, target: destination,
                              modifiers: modifiers, archiveVersion: destination == .tabBar ? nil : model.current?.archiveVersion ?? 0)
        guard input == validatedBatch.input else { return false }
        let plan = (input.target == .tabBar ? nil : model.current?.planDrop(input)) ?? DropRouter().plan(input)
        guard plan.action == validatedBatch.action else { return false }
        return model.receive(input)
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
        let urls = (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let batchID = String(sender.draggingSequenceNumber)
        return commitDrop(batchID: batchID, urls: urls, modifiers: NSEvent.modifierFlags.contains(.option) ? .option : [])
    }
}
