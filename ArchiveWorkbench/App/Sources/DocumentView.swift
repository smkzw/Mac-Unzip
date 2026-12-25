import AppKit
import ArchiveKit
import SwiftUI

/// Full-bleed document workspace: seamless list/gallery + optional inspector split
/// by a `1px line` hairline (with `8pt` invisible drag zone & hover grip handle) +
/// `28pt` native bottom path status bar.
struct DocumentView: View {
    @Environment(AppModel.self) private var model
    @Bindable var session: DocumentSession
    @State private var width: CGFloat = 0
    @State private var dismissedNotice: SessionNoticeKind?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                content
                    .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
                if session.showsPreview {
                    Rule(vertical: true)
                        .overlay {
                            PaneHandle { session.resizePane(byDragDelta: $0) }
                                .frame(width: 8)
                        }
                        .zIndex(2)
                    InspectorPane(session: session)
                        .frame(width: paneWidth)
                        .frame(maxHeight: .infinity)
                        .background(Theme.dataSurface)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if session.phase == .ready {
                Rule()
                BottomStatusBar(session: session)
            }
        }
        .background(Theme.dataSurface)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onChange(of: session.id) { _, _ in dismissedNotice = nil }
        .onChange(of: session.autoUnlockedLabel != nil) { _, _ in dismissedNotice = nil }
        .onChange(of: session.passwordSaveFailed) { _, _ in dismissedNotice = nil }
        .overlay {
            if session.lock != nil { LockView(session: session) }
        }
        .navigationTitle(session.name)
    }

    private var paneWidth: CGFloat {
        width == 0 ? session.paneWidth : min(session.paneWidth, max(280, width - 1 - 300))
    }

    @ViewBuilder
    private var content: some View {
        switch session.phase {
        case .loading:
            if session.lock != nil {
                Theme.dataSurface
            } else {
                StateView(symbol: "doc.zipper", title: L("正在读取…"), subtitle: session.name)
                    .background(Theme.dataSurface)
            }
        case let .failed(failure):
            StateView(
                symbol: "exclamationmark.triangle", title: failure.title, subtitle: failure.message,
                actionTitle: L("关闭标签页"), action: { model.close(session) }
            )
            .background(Theme.dataSurface)
        case .ready:
            VStack(spacing: 0) {
                if let warning = session.info?.warning, !warning.isEmpty {
                    ArchiveWarningBanner(warning: warning, canVerify: !session.busy) {
                        session.verify()
                    }
                }
                if let notice = SessionNoticeKind.resolve(
                    autoUnlockedLabel: session.autoUnlockedLabel,
                    passwordSaveFailed: session.passwordSaveFailed
                ), dismissedNotice != notice {
                    SessionNoticeBanner(kind: notice) {
                        dismissedNotice = notice
                    }
                }
                if session.rows.isEmpty {
                    StateView(
                        symbol: session.isSearching ? "magnifyingglass" : (session.viewMode == .gallery ? "photo.on.rectangle" : "folder"),
                        title: session.isSearching ? L("没有匹配的项目") : (session.viewMode == .gallery ? L("这个文件夹里没有图片或视频") : L("这个文件夹是空的")),
                        actionTitle: session.isSearching ? L("清除搜索") : nil,
                        action: session.isSearching ? { session.searchText = "" } : nil
                    )
                    .background(Theme.dataSurface)
                } else if session.viewMode == .list {
                    EntryListView(session: session)
                } else {
                    GalleryView(session: session)
                        .background(Theme.dataSurface)
                }
            }
        }
    }
}

/// Non-blocking soft amber warning strip for truncated or damaged listings (LG-02: no thick edge bars).
struct ArchiveWarningBanner: View {
    let warning: String
    let canVerify: Bool
    let onVerify: () -> Void

    static func message(for warning: String) -> String {
        let worded = Failure.worded(warning).trimmingCharacters(in: .whitespacesAndNewlines)
        if worded == L("压缩包不完整。") {
            return L("此压缩包不完整或已被截断，部分内容可能无法解压。")
        }
        return L("此压缩包可能不完整或存在异常：%@", worded)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.warn)
                Text(Self.message(for: warning))
                    .font(Theme.caption)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(L("校验完整性"), action: onVerify)
                    .buttonStyle(.plain)
                    .font(Theme.caption.weight(.medium))
                    .foregroundStyle(Theme.warn)
                    .disabled(!canVerify)
                    .opacity(canVerify ? 1 : 0.45)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Theme.warnSoft, in: shape)
            .overlay(shape.strokeBorder(Theme.warnLine, lineWidth: 0.75))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Theme.dataSurface)
            Rule()
        }
        .accessibilityIdentifier("document.warningBanner")
    }
}

struct EncodingMenu {
    struct Option {
        let preference: LegacyEncodingPreference
        let name: String
    }

    /// What a garbled name may have been stored as.
    static let options = [
        Option(preference: .automatic, name: L("自动")),
        Option(preference: .utf8, name: "UTF-8"),
        Option(preference: .gbk, name: L("简体中文（GBK）")),
        Option(preference: .shiftJIS, name: L("日文（Shift-JIS）")),
        Option(preference: .eucKR, name: L("韩文（EUC-KR）")),
        Option(preference: .cp437, name: L("西文（CP437）")),
    ]
}

// MARK: - 28pt Bottom Native Path Status Bar

struct BottomStatusBar: View {
    @Environment(AppModel.self) private var model
    @Bindable var session: DocumentSession

    private var crumbs: [(id: Int?, name: String)] {
        session.tree?.breadcrumb(to: session.folder) ?? []
    }

    private var safetyPresentation: SafetySummaryPresentation? {
        _ = model.preferencesVersion
        guard let summary = session.safetySummary else { return nil }
        let presentation = SafetySummaryPresentation(summary: summary, skipSystemJunk: AppPreferences.skipSystemJunk)
        return presentation.hasBottomBadge ? presentation : nil
    }

    var body: some View {
        HStack(spacing: 6) {
            if session.isSearching {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Theme.accent)
                    Text(L("搜索结果"))
                        .foregroundStyle(Theme.ink2)
                    Text("“\(session.searchText.trimmingCharacters(in: .whitespacesAndNewlines))”")
                        .foregroundStyle(Theme.ink3)
                        .lineLimit(1)
                    Button(L("清除")) { session.searchText = "" }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.accent)
                        .font(Theme.micro.weight(.medium))
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        Button {
                            session.enter(nil)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "doc.zipper")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(crumbs.count == 1 ? Theme.accent : Theme.ink3)
                                Text(session.name)
                                    .fontWeight(crumbs.count == 1 ? .medium : .regular)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: 260, alignment: .leading)
                            }
                            .padding(.horizontal, 5)
                            .frame(height: 20)
                            .contentShape(.rect)
                        }
                        .buttonStyle(PathSegmentButtonStyle(active: crumbs.count == 1))

                        let deeper = Array(crumbs.dropFirst())
                        ForEach(Array(deeper.enumerated()), id: \.offset) { index, crumb in
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(Theme.ink4)
                            let isLast = index == deeper.count - 1
                            Button {
                                if !isLast { session.enter(crumb.id) }
                            } label: {
                                Text(crumb.name)
                                    .fontWeight(isLast ? .medium : .regular)
                                    .lineLimit(1)
                                    .padding(.horizontal, 5)
                                    .frame(height: 20)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(PathSegmentButtonStyle(active: isLast))
                        }
                    }
                }
            }

            Spacer(minLength: 8)

            if let safety = safetyPresentation {
                Button {
                    session.showSafetyInspector()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: safety.pillSymbol)
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(safety.pillText)
                            .font(Theme.micro.weight(.medium))
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    .foregroundStyle(safety.pillTone.colors.ink)
                    .padding(.horizontal, 7)
                    .frame(height: 20)
                    .background(
                        safety.pillTone == .plain ? Theme.dataSurface : safety.pillTone.colors.ground,
                        in: .capsule
                    )
                    .overlay(Capsule().strokeBorder(safety.pillTone.colors.border, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .help(L("查看解压前检查摘要"))
                .background(ToolbarFrameAnchor(id: "statusBar.safetyPill"))
                .accessibilityIdentifier("statusBar.safetyPill")
            }

            Text(summaryText)
                .font(Theme.micro)
                .monospacedDigit()
                .foregroundStyle(Theme.ink3)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .font(Theme.micro)
        .padding(.horizontal, 12)
        .frame(height: Theme.statusBarHeight)
        .background(Theme.dataSubtle)
        .accessibilityIdentifier("statusBar")
    }

    private var summaryText: String {
        if let matches = session.matches {
            if session.isSearchTruncated {
                return L("显示前 %@ / 共 %@ 项", Format.groupedInt(session.rows.count), Format.groupedInt(matches))
            }
            return L("找到 %lld 个项目", matches)
        }
        guard let info = session.info else { return "" }
        if !session.selection.isEmpty {
            let selectedBytes = session.selection.reduce(UInt64(0)) { total, id in
                total &+ (session.tree?.node(id)?.size ?? 0)
            }
            return L("已选 %lld 项 · 共 %@ · %@", session.selection.count, Format.size(selectedBytes), info.formatName)
        }
        if session.viewMode == .gallery {
            let mediaCount = session.rows.filter { !$0.isDirectory }.count
            let folderCount = session.rows.filter(\.isDirectory).count
            if folderCount > 0 && mediaCount == 0 {
                return L("画廊 · 显示 %lld 个媒体文件夹 · %@", folderCount, info.formatName)
            } else if folderCount > 0 {
                return L("画廊 · 显示 %lld 个媒体项目，%lld 个文件夹 · %@", mediaCount, folderCount, info.formatName)
            }
            return L("画廊 · 显示 %lld 个媒体项目 · %@", mediaCount, info.formatName)
        }
        if session.folder == nil {
            return L("%lld 个项目 · 共 %@ · %@", info.fileCount + info.directoryCount, Format.size(info.totalSize), info.formatName)
        }
        let folders = session.rows.filter(\.isDirectory).count
        let files = session.rows.count - folders
        let folderBytes = session.folder.map { session.tree?.node($0)?.size ?? 0 } ?? info.totalSize
        let countLabel = files == 0 ? L("%lld 个文件夹", folders) : (folders == 0 ? L("%lld 个文件", files) : L("%lld 个文件夹，%lld 个文件", folders, files))
        return L("%@ · 共 %@ · %@", countLabel, Format.size(folderBytes), info.formatName)
    }
}

private struct PathSegmentButtonStyle: ButtonStyle {
    let active: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(active ? Theme.ink : (hovering ? Theme.ink : Theme.ink3))
            .background(hovering && !active ? Theme.rowHover : .clear, in: .rect(cornerRadius: Theme.radiusXS, style: .continuous))
            .onHover { hovering = $0 }
    }
}

/// Invisible `8pt` resize zone centered on the `1px` hairline divider between List and Inspector.
/// On hover or drag, reveals a gentle `2×32pt` rounded cobalt micro-grip handle.
private struct PaneHandle: NSViewRepresentable {
    let resize: (CGFloat) -> Void

    func makeNSView(context: Context) -> Handle {
        let handle = Handle()
        handle.resize = resize
        return handle
    }

    func updateNSView(_ handle: Handle, context: Context) {
        handle.resize = resize
    }

    final class Handle: NSView {
        var resize: ((CGFloat) -> Void)?
        private var lastX: CGFloat = 0
        private var dragging = false
        private var hovering = false
        private var tracking: NSTrackingArea?

        override var acceptsFirstResponder: Bool { false }
        override var isOpaque: Bool { false }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .columnResize)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            guard tracking == nil else { return }
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
            addTrackingArea(area)
            tracking = area
        }

        override func draw(_ dirtyRect: NSRect) {
            guard hovering || dragging else { return }
            Theme.ns("accent").withAlphaComponent(dragging ? 0.95 : 0.72).setFill()
            let grip = NSRect(x: bounds.midX - 1, y: bounds.midY - 16, width: 2, height: 32)
            NSBezierPath(roundedRect: grip, xRadius: 1, yRadius: 1).fill()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }

        override func mouseEntered(with event: NSEvent) {
            hovering = true
            needsDisplay = true
        }

        override func mouseExited(with event: NSEvent) {
            hovering = false
            needsDisplay = true
        }

        override func mouseDown(with event: NSEvent) {
            dragging = true
            lastX = event.locationInWindow.x
            needsDisplay = true
        }

        override func mouseDragged(with event: NSEvent) {
            let x = event.locationInWindow.x
            resize?(x - lastX)
            lastX = x
        }

        override func mouseUp(with event: NSEvent) {
            dragging = false
            needsDisplay = true
        }
    }
}

// MARK: - States

struct StateView: View {
    let symbol: String
    let title: String
    var subtitle: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(Theme.ink4)
                .padding(.bottom, 2)
            Text(title)
                .font(Theme.title)
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.center)
            if let subtitle {
                Text(subtitle)
                    .font(Theme.body)
                    .foregroundStyle(Theme.ink3)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(SecondaryButtonStyle())
                    .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}

/// Notice state shown below the archive warning banner after unlocking.
enum SessionNoticeKind: Equatable, Sendable {
    case passwordSaveFailed
    case autoUnlocked

    static func resolve(autoUnlockedLabel: String?, passwordSaveFailed: Bool) -> SessionNoticeKind? {
        if passwordSaveFailed { return .passwordSaveFailed }
        if autoUnlockedLabel != nil { return .autoUnlocked }
        return nil
    }
}

/// Non-blocking notice banner with uniform border and soft semantic tint (LG-02 compliant).
struct SessionNoticeBanner: View {
    let kind: SessionNoticeKind
    let dismiss: () -> Void

    private var isWarning: Bool { kind == .passwordSaveFailed }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous)
        let tint = isWarning ? Theme.warnSoft : Theme.accentSoft
        let border = isWarning ? Theme.warnLine : Theme.accentLine
        let iconColor = isWarning ? Theme.warn : Theme.accent
        let symbol = isWarning ? "exclamationmark.triangle.fill" : "key.fill"
        let text = isWarning ? L("已解锁，但未能保存密码") : L("已用密码本自动解锁")

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(iconColor)
                Text(text)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Theme.ink3)
                        .frame(width: 18, height: 18)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("关闭提示"))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(tint, in: shape)
            .overlay(shape.strokeBorder(border, lineWidth: 0.75))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Theme.dataSurface)
            Rule()
        }
        .accessibilityIdentifier("document.sessionNotice")
    }
}

/// One-shot password submission handed from `LockDraft` to `DocumentSession`.
struct LockSubmission: Equatable, Redacted {
    let password: String
    let saveToPasswordBook: Bool
    let label: String
}

/// Local transient lock-screen state wiped immediately on submit, cancel, or disappear.
struct LockDraft: Equatable, Redacted {
    var password = ""
    var saveToPasswordBook = false
    var label = ""

    var canSubmit: Bool { !password.isEmpty }

    mutating func takeSubmission() -> LockSubmission? {
        guard !password.isEmpty else { return nil }
        let submittedPassword = password
        let shouldSave = saveToPasswordBook
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        clearSecret()
        return LockSubmission(
            password: submittedPassword,
            saveToPasswordBook: shouldSave,
            label: shouldSave ? trimmedLabel : ""
        )
    }

    mutating func clearSecret() {
        password = ""
    }

    mutating func clearAll() {
        password = ""
        saveToPasswordBook = false
        label = ""
    }
}

/// Password unlock dialog using cool Liquid Glass.
struct LockView: View, Redacted {
    @Bindable var session: DocumentSession
    @State private var draft = LockDraft()

    var body: some View {
        ZStack {
            Rectangle().fill(Theme.canvas.opacity(0.76)).ignoresSafeArea()
            VStack(spacing: 12) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(Theme.ink2)
                    .frame(width: 56, height: 56)
                    .background(Theme.dataSubtle, in: .circle)
                Text(L("需要密码"))
                    .font(Theme.title)
                Text(subtitle)
                    .font(Theme.body)
                    .foregroundStyle(Theme.ink3)
                    .multilineTextAlignment(.center)
                VStack(alignment: .leading, spacing: 8) {
                    FamilyField(autofocus: true) {
                        SecureField(L("密码"), text: $draft.password)
                            .onSubmit { submit() }
                    }
                    .accessibilityIdentifier("lock.passwordField")
                    Toggle(L("保存到本机密码本（仅存钥匙串）"), isOn: $draft.saveToPasswordBook)
                        .toggleStyle(CheckboxStyle())
                        .font(Theme.caption)
                        .foregroundStyle(Theme.ink2)
                        .accessibilityIdentifier("lock.saveToggle")
                    if draft.saveToPasswordBook {
                        FamilyField {
                            TextField(L("备注（可选），如：某 CRO / 项目代号"), text: $draft.label)
                                .onSubmit { submit() }
                        }
                        .accessibilityIdentifier("lock.labelField")
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .frame(maxWidth: 300)
                .padding(.top, 4)
                .animation(.easeOut(duration: 0.14), value: draft.saveToPasswordBook)
                HStack(spacing: 8) {
                    Button(L("取消")) {
                        draft.clearAll()
                        session.dismissLock()
                    }
                    .keyboardShortcut(.cancelAction)
                    Button(L("解锁")) { submit() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(!draft.canSubmit)
                }
                .padding(.top, 6)
            }
            .padding(24)
            .glassCard(radius: Theme.radiusLG)
            .frame(maxWidth: 400)
        }
        .onAppear {
            #if DEBUG
            if let preset = AppModel.shared.debugShowcaseLockRemember {
                draft.saveToPasswordBook = preset.save
                draft.label = preset.label
            }
            #endif
        }
        .onDisappear { draft.clearAll() }
    }

    private func submit() {
        guard let submission = draft.takeSubmission() else { return }
        session.unlock(
            password: submission.password,
            saveToPasswordBook: submission.saveToPasswordBook,
            label: submission.label
        )
    }

    private var subtitle: String {
        if (session.lock?.attempts ?? 0) > 0 { return L("密码不正确，请重试。") }
        return session.phase == .loading
            ? L("“%@”受密码保护。", session.name)
            : L("这个压缩包里的项目已加密。")
    }
}
