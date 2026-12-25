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
    @Bindable var session: DocumentSession

    private var crumbs: [(id: Int?, name: String)] {
        session.tree?.breadcrumb(to: session.folder) ?? []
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

            Spacer(minLength: 12)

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

/// Password unlock dialog using cool Liquid Glass.
struct LockView: View, Redacted {
    @Bindable var session: DocumentSession
    @State private var password = ""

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
                FamilyField(autofocus: true) {
                    SecureField(L("密码"), text: $password)
                        .onSubmit { session.unlock(with: password) }
                }
                .frame(maxWidth: 280)
                .padding(.top, 4)
                HStack(spacing: 8) {
                    Button(L("取消")) { session.dismissLock() }
                        .keyboardShortcut(.cancelAction)
                    Button(L("解锁")) { session.unlock(with: password) }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(password.isEmpty)
                }
                .padding(.top, 6)
            }
            .padding(24)
            .glassCard(radius: Theme.radiusLG)
            .frame(maxWidth: 400)
        }
    }

    private var subtitle: String {
        if (session.lock?.attempts ?? 0) > 0 { return L("密码不正确，请重试。") }
        return session.phase == .loading
            ? L("“%@”受密码保护。", session.name)
            : L("这个压缩包里的项目已加密。")
    }
}
