import AppKit
import ArchiveKit
import Security
import SwiftUI
import XCTest
@testable import MacUnzip

@MainActor
final class V31UIAndInteractionTests: XCTestCase {
    private var root: URL!
    private var savedDefaults: [String: Any?] = [:]
    private var savedAppearance: NSAppearance?

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MacUnzipV31UI-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for key in [
            AppPreferences.Key.showPreview,
            AppPreferences.Key.viewMode,
            AppPreferences.Key.skipSystemJunk,
            AppPreferences.Key.extractionDestination,
            "extraction.container",
            "extraction.conflict",
            "recent.archives",
        ] {
            savedDefaults[key] = UserDefaults.standard.object(forKey: key)
            UserDefaults.standard.removeObject(forKey: key)
        }
        AppPreferences.showPreview = false
        AppPreferences.viewMode = .list
        savedAppearance = NSApp.appearance
    }

    override func tearDown() async throws {
        let model = AppModel.shared
        for session in model.sessions {
            model.close(session)
        }
        model.showWelcome()
        NSApp.appearance = savedAppearance
        for window in NSApp.windows { window.appearance = nil }
        for (key, value) in savedDefaults {
            if let value {
                UserDefaults.standard.set(value, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        model.notifyPreferencesChanged()
        try? FileManager.default.removeItem(at: root)
    }

    private func settle(_ timeout: TimeInterval = 15, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
        while !condition() {
            if ContinuousClock.now > deadline {
                XCTFail("Timed out waiting for condition")
                return
            }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private func pumpLayout(_ window: NSWindow, duration: TimeInterval = 0.25) {
        let end = Date().addingTimeInterval(duration)
        repeat {
            window.toolbar?.validateVisibleItems()
            window.contentView?.layoutSubtreeIfNeeded()
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        } while Date() < end
    }

    private func findView(identifier: String, in view: NSView?) -> NSView? {
        guard let view else { return nil }
        if view.accessibilityIdentifier() == identifier, view.bounds.width > 0, view.bounds.height > 0 {
            return view
        }
        for child in view.subviews {
            if let found = findView(identifier: identifier, in: child) { return found }
        }
        return nil
    }

    private func screenFrame(of view: NSView, in window: NSWindow) -> CGRect {
        window.convertToScreen(view.convert(view.bounds, to: nil))
    }

    private func makeRiskArchive() throws -> URL {
        let source = root.appendingPathComponent("risk-bundle.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", """
        import io, stat, sys, zipfile
        nested = io.BytesIO()
        with zipfile.ZipFile(nested, 'w') as z:
            z.writestr('inner.txt', b'nested')
        with zipfile.ZipFile(sys.argv[1], 'w') as z:
            z.writestr('Report/', b'')
            z.writestr('Report/doc.txt', b'hello world')
            z.writestr('__MACOSX/Report/._doc.txt', b'fork')
            z.writestr('Report/.DS_Store', b'ds')
            z.writestr('Report/Thumbs.db', b'tb')
            z.writestr('Report/sub.zip', nested.getvalue())
            z.writestr('../escape.txt', b'bad')
            s = zipfile.ZipInfo('Report/link')
            s.create_system = 3
            s.external_attr = (stat.S_IFLNK | 0o777) << 16
            z.writestr(s, b'../../outside')
        """, source.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return source
    }

    func testLockDraftSubmissionClearingAndRedaction() {
        var draft = LockDraft()
        XCTAssertFalse(draft.saveToPasswordBook)
        XCTAssertFalse(draft.canSubmit)
        XCTAssertNil(draft.takeSubmission())

        let secret = "s3cr3t-\(UUID().uuidString)"
        draft.password = secret
        draft.saveToPasswordBook = true
        draft.label = "  Project Alpha  "
        XCTAssertTrue(draft.canSubmit)
        XCTAssertEqual(String(describing: draft), "<redacted>")
        XCTAssertFalse(String(reflecting: draft).contains(secret))

        let submission = draft.takeSubmission()
        XCTAssertEqual(submission?.password, secret)
        XCTAssertEqual(submission?.saveToPasswordBook, true)
        XCTAssertEqual(submission?.label, "Project Alpha")
        XCTAssertEqual(String(describing: submission!), "<redacted>")
        XCTAssertFalse(String(reflecting: submission!).contains(secret))
        XCTAssertEqual(draft.password, "")
        XCTAssertFalse(draft.canSubmit)

        draft.password = secret
        draft.saveToPasswordBook = false
        draft.label = "Ignored"
        let nonSaved = draft.takeSubmission()
        XCTAssertEqual(nonSaved?.saveToPasswordBook, false)
        XCTAssertEqual(nonSaved?.label, "")
        XCTAssertEqual(draft.password, "")

        draft.password = secret
        draft.saveToPasswordBook = true
        draft.label = "ClearMe"
        draft.clearAll()
        XCTAssertEqual(draft.password, "")
        XCTAssertFalse(draft.saveToPasswordBook)
        XCTAssertEqual(draft.label, "")
    }

    func testSessionNoticeResolutionEmptyLabelAndSaveFailed() {
        XCTAssertNil(SessionNoticeKind.resolve(autoUnlockedLabel: nil, passwordSaveFailed: false))
        XCTAssertEqual(SessionNoticeKind.resolve(autoUnlockedLabel: "", passwordSaveFailed: false), .autoUnlocked)
        XCTAssertEqual(SessionNoticeKind.resolve(autoUnlockedLabel: "Vendor", passwordSaveFailed: false), .autoUnlocked)
        XCTAssertEqual(SessionNoticeKind.resolve(autoUnlockedLabel: nil, passwordSaveFailed: true), .passwordSaveFailed)
        XCTAssertEqual(SessionNoticeKind.resolve(autoUnlockedLabel: "", passwordSaveFailed: true), .passwordSaveFailed)
    }

    func testPasswordBookViewModelCRUDRevealEditDeleteAndWipe() throws {
        let store = PasswordBookStore(backend: InMemoryPasswordStorageBackend())
        XCTAssertTrue(store.usesMemoryBackend)
        let vm = PasswordBookViewModel(store: store)
        let secretA = "pw-a-\(UUID().uuidString)"
        let secretB = "pw-b-\(UUID().uuidString)"

        // Reject empty password
        vm.newPassword = ""
        vm.addEntry()
        XCTAssertNotNil(vm.errorMessage)
        XCTAssertTrue(vm.entries.isEmpty)

        // Add two entries and verify inputs clear + redaction
        vm.newPassword = secretA
        vm.newLabel = "  Alpha  "
        vm.addEntry()
        XCTAssertEqual(vm.newPassword, "")
        XCTAssertEqual(vm.newLabel, "")
        XCTAssertNil(vm.errorMessage)

        vm.newPassword = secretB
        vm.newLabel = ""
        vm.addEntry()
        XCTAssertEqual(vm.entries.count, 2)

        let alpha = try XCTUnwrap(vm.entries.first { $0.label == "Alpha" })
        let unnamed = try XCTUnwrap(vm.entries.first { $0.label.isEmpty })

        // Reveal single entry, switch to another, then hide
        vm.toggleReveal(for: alpha.id)
        XCTAssertEqual(vm.revealedID, alpha.id)
        XCTAssertEqual(vm.revealedSecret, secretA)
        XCTAssertEqual(String(describing: vm), "<redacted>")
        XCTAssertFalse(String(reflecting: vm).contains(secretA))

        vm.toggleReveal(for: unnamed.id)
        XCTAssertEqual(vm.revealedID, unnamed.id)
        XCTAssertEqual(vm.revealedSecret, secretB)

        vm.toggleReveal(for: unnamed.id)
        XCTAssertNil(vm.revealedID)
        XCTAssertNil(vm.revealedSecret)

        // Edit label
        vm.beginEdit(unnamed)
        vm.editingLabel = "  CRO Beta  "
        vm.commitEdit()
        XCTAssertNil(vm.editingID)
        XCTAssertEqual(vm.entries.first { $0.id == unnamed.id }?.label, "CRO Beta")

        // Delete clears revealed secret
        vm.toggleReveal(for: alpha.id)
        vm.delete(id: alpha.id)
        XCTAssertNil(vm.revealedID)
        XCTAssertNil(vm.revealedSecret)
        XCTAssertEqual(vm.entries.count, 1)

        // Transient wipe clears revealed secret and draft password
        vm.toggleReveal(for: unnamed.id)
        vm.newPassword = "draft-secret"
        vm.clearTransientSecrets()
        XCTAssertNil(vm.revealedID)
        XCTAssertNil(vm.revealedSecret)
        XCTAssertEqual(vm.newPassword, "")
    }

    func testSettingsCleanExtractionToggleAndPasswordBookLiveRender() throws {
        let model = AppModel.shared
        XCTAssertTrue(AppPreferences.skipSystemJunk)
        let hosting = NSHostingController(rootView: SettingsView().environment(model))
        let window = NSWindow(contentViewController: hosting)
        window.setContentSize(NSSize(width: 820, height: 616))
        window.orderFront(nil)
        defer { window.close() }
        pumpLayout(window, duration: 0.35)

        let junkAnchor = try XCTUnwrap(findView(identifier: "settings.skipSystemJunk", in: window.contentView))
        XCTAssertEqual(junkAnchor.accessibilityValue() as? String, "1")
        _ = try XCTUnwrap(findView(identifier: "settings.passwordBook", in: window.contentView))

        AppPreferences.skipSystemJunk = false
        model.notifyPreferencesChanged()
        pumpLayout(window, duration: 0.25)
        let updatedJunk = try XCTUnwrap(findView(identifier: "settings.skipSystemJunk", in: window.contentView))
        XCTAssertEqual(updatedJunk.accessibilityValue() as? String, "0")
    }

    func testOpenPanelAccessorySkipSystemJunkCheckboxSyncAndManualOverride() async throws {
        let archive = try makeRiskArchive()
        let model = AppModel(
            engine: ArchiveEngine(configuration: .ephemeral),
            passwordBook: PasswordBookStore(backend: InMemoryPasswordStorageBackend())
        )
        model.open(archive)
        let session = try XCTUnwrap(model.current)
        try await settle { session.isReady && session.safetySummary != nil }
        defer { model.close(session) }

        AppPreferences.skipSystemJunk = true
        let (_, accessory) = model.makeDestinationPanel(for: session, selection: [])
        XCTAssertEqual(accessory.skipSystemJunkCheckbox.state, .on)
        XCTAssertEqual(accessory.skipSystemJunkCheckbox.accessibilityIdentifier(), "openPanel.skipSystemJunk")
        XCTAssertEqual(accessory.makeOverrides()?.skipSystemJunk, true)

        // Programmatic change syncs checkbox state
        accessory.skipSystemJunk = false
        XCTAssertEqual(accessory.skipSystemJunkCheckbox.state, .off)
        XCTAssertEqual(accessory.makeOverrides()?.skipSystemJunk, false)

        // Clicking checkbox updates skipSystemJunk
        accessory.skipSystemJunkCheckbox.state = .on
        accessory.skipSystemJunkCheckbox.sendAction(accessory.skipSystemJunkCheckbox.action, to: accessory.skipSystemJunkCheckbox.target)
        XCTAssertTrue(accessory.skipSystemJunk)
        XCTAssertEqual(accessory.makeOverrides()?.skipSystemJunk, true)

        // Manual folder edit prevents subsequent toggle from overwriting folder checkbox
        accessory.createFolderCheckbox.state = .on
        accessory.createFolderCheckbox.sendAction(accessory.createFolderCheckbox.action, to: accessory.createFolderCheckbox.target)
        accessory.folderNameField.stringValue = "ManualName"
        accessory.skipSystemJunkCheckbox.state = .off
        accessory.skipSystemJunkCheckbox.sendAction(accessory.skipSystemJunkCheckbox.action, to: accessory.skipSystemJunkCheckbox.target)
        XCTAssertEqual(accessory.createFolderCheckbox.state, .on)
        XCTAssertEqual(accessory.folderNameField.stringValue, "ManualName")
        XCTAssertEqual(accessory.makeOverrides()?.skipSystemJunk, false)
    }

    func testSafetyPopoverIndependentOfInspectorToastAndQueueBadges() async throws {
        let archive = try makeRiskArchive()
        let model = AppModel(
            engine: ArchiveEngine(configuration: .ephemeral),
            passwordBook: PasswordBookStore(backend: InMemoryPasswordStorageBackend())
        )
        model.open(archive)
        let session = try XCTUnwrap(model.current)
        try await settle { session.isReady && session.safetySummary != nil }
        defer { model.close(session) }

        let summary = try XCTUnwrap(session.safetySummary)
        let riskPresentation = SafetySummaryPresentation(summary: summary, skipSystemJunk: true)
        XCTAssertTrue(riskPresentation.hasBottomBadge)
        XCTAssertEqual(riskPresentation.statusTone, .risk)
        XCTAssertEqual(riskPresentation.pillTone, .risk)
        XCTAssertTrue(riskPresentation.summary.unsafePathCount > 0)
        XCTAssertTrue(riskPresentation.summary.externalSymlinkCount > 0)
        XCTAssertTrue(riskPresentation.pillText.contains(L("风险 %lld", summary.unsafePathCount + summary.externalSymlinkCount)))
        XCTAssertTrue(riskPresentation.quietSummary.contains(L("嵌套 %lld", summary.nestedArchiveCount)))
        XCTAssertTrue(riskPresentation.quietSummary.contains(L("系统文件 %lld", summary.systemJunkCount)))
        XCTAssertEqual(riskPresentation.junkStatusText, L("解压时自动跳过"))

        let cleanFile = root.appendingPathComponent("readme.txt")
        try Data("clean".utf8).write(to: cleanFile)
        let cleanZip = try await model.engine.create(CreationRequest(folder: root, name: "clean-only", format: .zip, inputs: [cleanFile])).archives[0]
        let cleanArchive = try await model.engine.open(cleanZip)
        let cleanSummary = ArchiveSafetySummary(entries: cleanArchive.info.entries)
        let cleanPresentation = SafetySummaryPresentation(summary: cleanSummary, skipSystemJunk: false)
        XCTAssertFalse(cleanPresentation.hasBottomBadge)
        XCTAssertEqual(cleanPresentation.statusTone, .ok)
        XCTAssertEqual(cleanPresentation.junkStatusText, L("干净解压已关闭"))

        session.showsPreview = false
        session.inspectorTab = .preview
        session.isRiskPopoverPresented.toggle()
        XCTAssertFalse(session.showsPreview)
        XCTAssertFalse(AppPreferences.showPreview)
        XCTAssertEqual(session.inspectorTab, .preview)
        model.showWelcome()
        XCTAssertFalse(session.isRiskPopoverPresented)
        session.toggleInspector()
        session.inspectorTab = .info
        session.closeInspector()
        session.toggleInspector()
        XCTAssertTrue(session.showsPreview)
        XCTAssertEqual(session.inspectorTab, .info)
        session.closeInspector()

        // Extraction toast reports skipped system junk and preserves clean zero-junk text
        let out = root.appendingPathComponent("dest", isDirectory: true)
        var junkReport = ExtractionReport()
        junkReport.publishedFiles = 2
        junkReport.skippedSystemJunkCount = 3
        let junkToast = AppModel.extractionToast(for: junkReport, destination: out)
        XCTAssertTrue(junkToast.showsReveal)
        XCTAssertTrue(junkToast.text.contains(L("已跳过 %lld 个系统文件", 3)))

        var allJunkReport = ExtractionReport()
        allJunkReport.publishedFiles = 0
        allJunkReport.skippedSystemJunkCount = 4
        let allJunkToast = AppModel.extractionToast(for: allJunkReport, destination: out)
        XCTAssertFalse(allJunkToast.showsReveal)
        XCTAssertEqual(allJunkToast.text, L("已跳过 %lld 个系统文件", 4))

        var plainReport = ExtractionReport()
        plainReport.publishedFiles = 3
        let plainToast = AppModel.extractionToast(for: plainReport, destination: out)
        XCTAssertEqual(plainToast.text, L("已解压 %lld 个项目到“%@”", 3, "dest"))

        // Queue badges: empty label "" still counts as auto-unlocked hit
        var job = ExtractionQueue.Job(url: archive)
        XCTAssertFalse(QueueView.isAutoUnlocked(job))
        XCTAssertNil(QueueView.skippedJunkNotice(for: job))
        job.autoUnlockedLabel = ""
        job.report = junkReport
        XCTAssertTrue(QueueView.isAutoUnlocked(job))
        XCTAssertEqual(QueueView.skippedJunkNotice(for: job), L("已跳过 %lld 个系统文件", 3))
    }

    func testNormalJunkAndNestedArchiveHasNoBottomSafetyPill() async throws {
        let normal = root.appendingPathComponent("normal-junk.zip")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-c", """
        import io, sys, zipfile
        nested = io.BytesIO()
        with zipfile.ZipFile(nested, 'w') as z:
            z.writestr('inner.txt', b'ok')
        with zipfile.ZipFile(sys.argv[1], 'w') as z:
            z.writestr('docs/report.pdf', b'%PDF-1.4')
            z.writestr('docs/sub.zip', nested.getvalue())
            for i in range(10):
                z.writestr(f'docs/.DS_Store_{i}' if i > 0 else 'docs/.DS_Store', b'ds')
                z.writestr(f'__MACOSX/docs/._file{i}', b'fork')
        """, normal.path]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)

        let model = AppModel.shared
        model.open(normal)
        try await settle { model.current?.isReady == true && model.current?.safetySummary != nil }
        let window = try XCTUnwrap(NSApp.windows.first { $0.identifier?.rawValue != "macOS-settings" && $0.contentView != nil })
        window.orderFront(nil)
        window.setContentSize(NSSize(width: 1120, height: 720))
        pumpLayout(window, duration: 0.3)
        XCTAssertNil(findView(identifier: "statusBar.safetyPill", in: window.contentView))
        XCTAssertEqual(SafetySummaryPresentation(summary: try XCTUnwrap(model.current?.safetySummary), skipSystemJunk: true).hasBottomBadge, false)
    }

    func testSafetyPillAt840x480KeepsTrafficLightsAndToolbarZeroRegression() async throws {
        let archive = try makeRiskArchive()
        let model = AppModel.shared
        model.open(archive)
        try await settle { model.current?.isReady == true && model.current?.safetySummary != nil }
        model.current?.showsPreview = false

        let window = try XCTUnwrap(MainAppWindow.document ?? NSApp.windows.first { $0.identifier?.rawValue != "macOS-settings" && $0.contentView != nil })
        window.orderFront(nil)
        let closeButton = try XCTUnwrap(window.standardWindowButton(.closeButton))

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            window.setContentSize(NSSize(width: 840, height: 480))
            pumpLayout(window, duration: 0.45)

            let rootView = window.contentView?.superview
            let closeScreen = screenFrame(of: closeButton, in: window)
            let ctaView = try XCTUnwrap(findView(identifier: "toolbar.extractSplit", in: rootView))
            let ctaScreen = screenFrame(of: ctaView, in: window)
            XCTAssertLessThanOrEqual(abs(closeScreen.midY - ctaScreen.midY), 1.0)
            XCTAssertLessThanOrEqual(abs(ctaScreen.height - 30.0), 1.0)
            XCTAssertLessThanOrEqual(ctaScreen.maxX, window.frame.maxX + 0.5)

            let pillView = try XCTUnwrap(findView(identifier: "statusBar.safetyPill", in: window.contentView))
            let pillScreen = screenFrame(of: pillView, in: window)
            XCTAssertGreaterThanOrEqual(pillScreen.minX, window.frame.minX)
            XCTAssertLessThanOrEqual(pillScreen.maxX, window.frame.maxX + 0.5)
            XCTAssertLessThanOrEqual(pillScreen.height, 28.0)
        }
    }

    private struct SnapshotFaultBackend: PasswordStorageBackend {
        enum Mode {
            case loaded
            case partial(corruptedCount: Int)
            case unavailable
        }

        var memory = InMemoryPasswordStorageBackend()
        var mode: Mode = .loaded

        func load() throws -> PasswordBookSnapshot {
            switch mode {
            case .loaded:
                return PasswordBookSnapshot(entries: memory.entries(), status: .loaded)
            case .partial(let corruptedCount):
                return PasswordBookSnapshot(entries: memory.entries(), status: .partial(corruptedEntryCount: corruptedCount))
            case .unavailable:
                throw PasswordBookError.keychain(errSecInteractionNotAllowed)
            }
        }

        func entries() throws -> [PasswordBookEntry] { try load().entries }
        func password(for id: UUID) throws -> String? { memory.password(for: id) }
        mutating func add(_ entry: PasswordBookEntry, password: String) throws {
            if case .unavailable = mode { throw PasswordBookError.keychain(errSecInteractionNotAllowed) }
            memory.add(entry, password: password)
        }
        mutating func update(_ entry: PasswordBookEntry) throws {
            if case .unavailable = mode { throw PasswordBookError.keychain(errSecInteractionNotAllowed) }
            try memory.update(entry)
        }
        mutating func delete(id: UUID) throws {
            if case .unavailable = mode { throw PasswordBookError.keychain(errSecInteractionNotAllowed) }
            try memory.delete(id: id)
        }
    }

    func testPasswordBookSnapshotLoadedPartialAndUnavailableStates() throws {
        let hostWindow = NSWindow(contentViewController: NSHostingController(rootView: AnyView(EmptyView())))
        hostWindow.setContentSize(NSSize(width: 792, height: 380))
        hostWindow.orderFront(nil)
        defer { hostWindow.close() }

        func render(_ vm: PasswordBookViewModel) {
            hostWindow.contentViewController = NSHostingController(rootView: AnyView(
                PasswordBookCard(viewModel: vm)
                    .padding(14)
                    .frame(width: 792)
            ))
            pumpLayout(hostWindow, duration: 0.2)
        }

        // .loaded empty
        let emptyStore = PasswordBookStore(backend: SnapshotFaultBackend(mode: .loaded))
        let emptyVM = PasswordBookViewModel(store: emptyStore)
        XCTAssertEqual(emptyVM.snapshot.status, .loaded)
        render(emptyVM)
        XCTAssertNotNil(findView(identifier: "settings.passwordBook.emptyState", in: hostWindow.contentView))
        XCTAssertNil(findView(identifier: "settings.passwordBook.partialNotice", in: hostWindow.contentView))
        XCTAssertNil(findView(identifier: "settings.passwordBook.unavailableNotice", in: hostWindow.contentView))

        // .loaded non-empty
        var loadedBackend = SnapshotFaultBackend(mode: .loaded)
        try loadedBackend.add(PasswordBookEntry(id: UUID(), label: "Alpha", createdAt: Date()), password: "pw-1")
        let loadedVM = PasswordBookViewModel(store: PasswordBookStore(backend: loadedBackend))
        render(loadedVM)
        let loadedAnchor = try XCTUnwrap(findView(identifier: "settings.passwordBook", in: hostWindow.contentView))
        XCTAssertEqual(loadedAnchor.accessibilityValue() as? String, "1")
        XCTAssertNil(findView(identifier: "settings.passwordBook.emptyState", in: hostWindow.contentView))
        XCTAssertNil(findView(identifier: "settings.passwordBook.partialNotice", in: hostWindow.contentView))
        XCTAssertNil(findView(identifier: "settings.passwordBook.unavailableNotice", in: hostWindow.contentView))

        // .partial with healthy entry
        var partialBackend = SnapshotFaultBackend(mode: .partial(corruptedCount: 2))
        try partialBackend.add(PasswordBookEntry(id: UUID(), label: "Healthy", createdAt: Date()), password: "pw-2")
        let partialVM = PasswordBookViewModel(store: PasswordBookStore(backend: partialBackend))
        XCTAssertEqual(partialVM.snapshot.status, .partial(corruptedEntryCount: 2))
        render(partialVM)
        let partialNotice = try XCTUnwrap(findView(identifier: "settings.passwordBook.partialNotice", in: hostWindow.contentView))
        XCTAssertEqual(partialNotice.accessibilityValue() as? String, "2")
        XCTAssertNil(findView(identifier: "settings.passwordBook.emptyState", in: hostWindow.contentView))
        XCTAssertNil(findView(identifier: "settings.passwordBook.unavailableNotice", in: hostWindow.contentView))

        // .partial with 0 healthy entries must NOT masquerade as empty book
        let allCorruptVM = PasswordBookViewModel(store: PasswordBookStore(backend: SnapshotFaultBackend(mode: .partial(corruptedCount: 1))))
        XCTAssertTrue(allCorruptVM.snapshot.entries.isEmpty)
        XCTAssertEqual(allCorruptVM.snapshot.status, .partial(corruptedEntryCount: 1))
        render(allCorruptVM)
        let corruptOnlyNotice = try XCTUnwrap(findView(identifier: "settings.passwordBook.partialNotice", in: hostWindow.contentView))
        XCTAssertEqual(corruptOnlyNotice.accessibilityValue() as? String, "1")
        XCTAssertNil(findView(identifier: "settings.passwordBook.emptyState", in: hostWindow.contentView))
        XCTAssertNil(findView(identifier: "settings.passwordBook.unavailableNotice", in: hostWindow.contentView))

        // .unavailable shows unavailable notice and blocks blind add
        let unavailableVM = PasswordBookViewModel(store: PasswordBookStore(backend: SnapshotFaultBackend(mode: .unavailable)))
        XCTAssertEqual(unavailableVM.snapshot.status, .unavailable)
        render(unavailableVM)
        XCTAssertNotNil(findView(identifier: "settings.passwordBook.unavailableNotice", in: hostWindow.contentView))
        XCTAssertNil(findView(identifier: "settings.passwordBook.emptyState", in: hostWindow.contentView))
        XCTAssertNil(findView(identifier: "settings.passwordBook.partialNotice", in: hostWindow.contentView))
        unavailableVM.newPassword = "pw"
        unavailableVM.addEntry()
        XCTAssertNotNil(unavailableVM.errorMessage)
    }

    func testPasswordBookDeleteConfirmationStateFlow() throws {
        let store = PasswordBookStore(backend: InMemoryPasswordStorageBackend())
        let vm = PasswordBookViewModel(store: store)
        let alpha = try store.save(password: "pw-alpha-\(UUID().uuidString)", label: "Alpha")
        let unnamed = try store.save(password: "pw-unnamed-\(UUID().uuidString)", label: "")

        XCTAssertEqual(PasswordBookViewModel.displayLabel(for: alpha), "Alpha")
        XCTAssertEqual(PasswordBookViewModel.displayLabel(for: unnamed), L("未命名"))

        // Request sets pending entry without deleting
        vm.requestDelete(alpha)
        XCTAssertEqual(vm.pendingDeletion, alpha)
        XCTAssertEqual(vm.snapshot.entries.count, 2)

        // Cancel preserves entry
        vm.cancelDelete()
        XCTAssertNil(vm.pendingDeletion)
        XCTAssertEqual(vm.snapshot.entries.count, 2)

        // Resign-key secret clearing keeps confirmation state intact
        vm.toggleReveal(for: alpha.id)
        vm.requestDelete(alpha)
        vm.clearRevealedSecret()
        XCTAssertNil(vm.revealedID)
        XCTAssertNil(vm.revealedSecret)
        XCTAssertEqual(vm.pendingDeletion, alpha)

        // Confirm with explicit presenting entry deletes alpha
        vm.confirmDelete(alpha)
        XCTAssertNil(vm.pendingDeletion)
        XCTAssertEqual(vm.snapshot.entries.map(\.id), [unnamed.id])

        // Transient wipe cancels pending confirmation without deleting
        vm.requestDelete(unnamed)
        vm.clearTransientSecrets()
        XCTAssertNil(vm.pendingDeletion)
        XCTAssertEqual(vm.snapshot.entries.map(\.id), [unnamed.id])

        // Confirm using stored pendingDeletion removes unnamed
        vm.requestDelete(unnamed)
        vm.confirmDelete()
        XCTAssertNil(vm.pendingDeletion)
        XCTAssertTrue(vm.snapshot.entries.isEmpty)
    }

    func testPasswordBookWindowFocusAndCloseClearingIsolation() throws {
        let store = PasswordBookStore(backend: InMemoryPasswordStorageBackend())
        let secret = "focus-secret-\(UUID().uuidString)"
        let entry = try store.save(password: secret, label: "FocusEntry")
        let vm = PasswordBookViewModel(store: store)

        let settingsWindow = NSWindow(contentViewController: NSHostingController(rootView: PasswordBookCard(viewModel: vm).padding(14).frame(width: 792)))
        settingsWindow.setContentSize(NSSize(width: 792, height: 340))
        settingsWindow.orderFront(nil)

        let otherWindow = NSWindow(contentViewController: NSHostingController(rootView: Color.clear.frame(width: 300, height: 200)))
        otherWindow.setContentSize(NSSize(width: 300, height: 200))
        otherWindow.orderFront(nil)

        defer {
            if settingsWindow.isVisible { settingsWindow.close() }
            if otherWindow.isVisible { otherWindow.close() }
        }
        pumpLayout(settingsWindow, duration: 0.2)

        vm.toggleReveal(for: entry.id)
        vm.newPassword = "draft-secret"
        vm.newLabel = "DraftLabel"

        // Unrelated window resigning key and closing must NOT clear Settings state
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: otherWindow)
        otherWindow.close()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(vm.revealedID, entry.id)
        XCTAssertEqual(vm.revealedSecret, secret)
        XCTAssertEqual(vm.newPassword, "draft-secret")
        XCTAssertEqual(vm.newLabel, "DraftLabel")

        // Settings window resigning key hides revealed plaintext but preserves draft
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: settingsWindow)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertNil(vm.revealedID)
        XCTAssertNil(vm.revealedSecret)
        XCTAssertEqual(vm.newPassword, "draft-secret")
        XCTAssertEqual(vm.newLabel, "DraftLabel")

        // App resignation hides revealed plaintext while preserving draft
        vm.toggleReveal(for: entry.id)
        NotificationCenter.default.post(name: NSApplication.willResignActiveNotification, object: NSApp)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertNil(vm.revealedID)
        XCTAssertNil(vm.revealedSecret)
        XCTAssertEqual(vm.newPassword, "draft-secret")

        // Closing the Settings window clears plaintext, draft, and pending deletion
        vm.toggleReveal(for: entry.id)
        vm.requestDelete(entry)
        settingsWindow.close()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertNil(vm.revealedID)
        XCTAssertNil(vm.revealedSecret)
        XCTAssertEqual(vm.newPassword, "")
        XCTAssertEqual(vm.newLabel, "")
        XCTAssertNil(vm.pendingDeletion)
    }
}
