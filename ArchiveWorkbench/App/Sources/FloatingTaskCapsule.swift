import AppKit
import ArchiveKit
import SwiftUI

#if DEBUG
struct ShowcaseCapsuleState: Equatable {
    var expanded: Bool
    var title: String = "MG-K10_CRSwNP_V5.2.zip"
    var currentEntry: String = "MG-K10_CRSwNP/03_Clinical_Protocol_V5.2.pdf"
    var destination: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/MG-K10")
    var completedItems: Int = 34
    var totalItems: Int = 81
    var completedBytes: UInt64 = 11_744_051
    var totalBytes: UInt64 = 17_196_646
    var bytesPerSecond: Double = 148_897_792
    var remainingSeconds: Double = 4
    var fraction: Double = 0.68
}
#endif

/// Unified floating Liquid Glass task capsule & toast overlay consuming BOTH
/// `DocumentSession.activity` / `operationUpdate` (debounced 200ms) and
/// `AppModel.dragExports` (debounced 250ms, surviving tab close).
struct FloatingTaskOverlay: View {
    @Environment(AppModel.self) private var model
    @State private var expandedTaskIDs: Set<UUID> = []
    @State private var visibleSessionTaskIDs: Set<UUID> = []
    @State private var visibleDragTaskIDs: Set<UUID> = []

    var body: some View {
        let runningSessions = model.activeSessionTasks
        let activeSessions = runningSessions.filter { visibleSessionTaskIDs.contains($0.operationID) }

        let activeDragExports = model.dragExports.filter { task in
            task.isCancellable && visibleDragTaskIDs.contains(task.id)
        }

        VStack(spacing: 8) {
            #if DEBUG
            if let demo = model.debugShowcaseCapsule {
                TaskCapsuleCard(
                    title: L("正在解压…"),
                    subtitle: demo.currentEntry,
                    fraction: demo.fraction,
                    completedItems: demo.completedItems,
                    totalItems: demo.totalItems,
                    completedBytes: demo.completedBytes,
                    totalBytes: demo.totalBytes,
                    bytesPerSecond: demo.bytesPerSecond,
                    remainingSeconds: demo.remainingSeconds,
                    destination: demo.destination,
                    isEstimated: false,
                    expanded: demo.expanded,
                    onToggleExpand: { model.debugShowcaseCapsule?.expanded.toggle() },
                    onCancel: { model.debugShowcaseCapsule = nil },
                    onRevealDestination: { model.reveal(demo.destination) }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            #endif

            if let job = model.zipTask {
                TaskCapsuleCard(
                    title: job.format == .sevenZip ? L("正在压缩为 7Z…") : L("正在压缩为 ZIP…"), subtitle: job.name, fraction: job.fraction,
                    completedItems: 0, totalItems: 0, completedBytes: 0, totalBytes: 0,
                    bytesPerSecond: nil, remainingSeconds: nil, destination: job.folder,
                    isEstimated: true, expanded: expandedTaskIDs.contains(job.id),
                    onToggleExpand: { expandedTaskIDs.formSymmetricDifference([job.id]) },
                    onCancel: { model.cancelQuickZip() }, onRevealDestination: { model.reveal(job.folder) }
                )
            }

            ForEach(activeSessions) { session in
                if let activity = session.activity {
                    let update = session.operationUpdate
                    let opID = session.operationID
                    let isBackground = session !== model.current
                    let isExpanded = expandedTaskIDs.contains(opID)
                    TaskCapsuleCard(
                        title: activity.label,
                        subtitle: update?.currentEntry,
                        fraction: activity.progress,
                        completedItems: update?.completedItems ?? 0,
                        totalItems: update?.totalItems ?? 0,
                        completedBytes: update?.completedBytes ?? 0,
                        totalBytes: update?.totalBytes ?? 0,
                        bytesPerSecond: update?.bytesPerSecond,
                        remainingSeconds: update?.remainingSeconds,
                        destination: session.activeDestination,
                        isEstimated: update?.isEstimated ?? false,
                        expanded: isExpanded,
                        archiveName: session.name,
                        isBackgroundSession: isBackground,
                        onSwitchToSession: isBackground ? { model.current = session } : nil,
                        onToggleExpand: {
                            withAnimation(.snappy(duration: 0.2)) {
                                if expandedTaskIDs.contains(opID) {
                                    expandedTaskIDs.remove(opID)
                                } else {
                                    expandedTaskIDs.insert(opID)
                                }
                            }
                        },
                        onCancel: { session.cancel() },
                        onRevealDestination: {
                            if let dest = session.activeDestination { model.reveal(dest) }
                        }
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }

            ForEach(activeDragExports) { exportTask in
                let isExpanded = expandedTaskIDs.contains(exportTask.id)
                TaskCapsuleCard(
                    title: L("正在拖出「%@」", exportTask.title),
                    subtitle: exportTask.state == .extracting ? L("正在准备拖出内容…") : L("正在写入目标位置…"),
                    fraction: exportTask.fraction,
                    completedItems: 0,
                    totalItems: 0,
                    completedBytes: exportTask.completedBytes,
                    totalBytes: exportTask.totalBytes,
                    bytesPerSecond: exportTask.bytesPerSecond,
                    remainingSeconds: exportTask.remainingSeconds,
                    destination: nil,
                    isEstimated: exportTask.isEstimated,
                    expanded: isExpanded,
                    onToggleExpand: {
                        withAnimation(.snappy(duration: 0.2)) {
                            if expandedTaskIDs.contains(exportTask.id) {
                                expandedTaskIDs.remove(exportTask.id)
                            } else {
                                expandedTaskIDs.insert(exportTask.id)
                            }
                        }
                    },
                    onCancel: { exportTask.cancel() },
                    onRevealDestination: nil
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if let toast = model.toast {
                ToastView(toast: toast) { model.toast = nil }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.22), value: activeSessions.map(\.operationID))
        .animation(.snappy(duration: 0.22), value: activeDragExports.map(\.id))
        .animation(.snappy(duration: 0.22), value: model.toast?.id)
        .task(id: runningSessions.map(\.operationID)) {
            let running = Set(runningSessions.map(\.operationID))
            visibleSessionTaskIDs = visibleSessionTaskIDs.intersection(running)
            let runningDrag = Set(model.dragExports.filter(\.isCancellable).map(\.id))
            expandedTaskIDs = expandedTaskIDs.intersection(running.union(runningDrag))
            let pending = running.subtracting(visibleSessionTaskIDs)
            guard !pending.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            let stillRunning = Set(model.activeSessionTasks.map(\.operationID))
            visibleSessionTaskIDs.formUnion(pending.intersection(stillRunning))
        }
        .task(id: model.dragExports.filter(\.isCancellable).map(\.id)) {
            let running = Set(model.dragExports.filter(\.isCancellable).map(\.id))
            visibleDragTaskIDs = visibleDragTaskIDs.intersection(running)
            let runningSessionsIDs = Set(model.activeSessionTasks.map(\.operationID))
            expandedTaskIDs = expandedTaskIDs.intersection(running.union(runningSessionsIDs))
            let pending = running.subtracting(visibleDragTaskIDs)
            guard !pending.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let stillRunning = Set(model.dragExports.filter(\.isCancellable).map(\.id))
            visibleDragTaskIDs.formUnion(pending.intersection(stillRunning))
        }
    }
}

private struct TaskCapsuleCard: View {
    let title: String
    let subtitle: String?
    let fraction: Double?
    let completedItems: Int
    let totalItems: Int
    let completedBytes: UInt64
    let totalBytes: UInt64
    let bytesPerSecond: Double?
    let remainingSeconds: Double?
    let destination: URL?
    let isEstimated: Bool
    let expanded: Bool
    var archiveName: String? = nil
    var isBackgroundSession: Bool = false
    var onSwitchToSession: (() -> Void)? = nil
    let onToggleExpand: () -> Void
    let onCancel: () -> Void
    let onRevealDestination: (() -> Void)?

    private var headerText: String {
        let base = title.hasSuffix("…") ? String(title.dropLast()) : title
        var parts: [String] = []
        if totalItems > 0 {
            parts.append("\(base) \(completedItems)/\(totalItems)")
        } else {
            parts.append(title)
        }
        if let fraction {
            parts.append("\(Int((min(1, max(0, fraction)) * 100).rounded()))%")
        }
        return parts.joined(separator: " · ")
    }

    private var metricText: String? {
        var parts: [String] = []
        if let bytesPerSecond, bytesPerSecond > 0 {
            parts.append(Format.rate(bytesPerSecond))
        }
        if let remainingSeconds, remainingSeconds > 0 {
            parts.append(Format.eta(remainingSeconds))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var fallbackSubtitle: String? {
        if let subtitle, !subtitle.isEmpty { return subtitle }
        if totalBytes > 0 {
            return "\(Format.size(completedBytes)) / \(Format.size(totalBytes))"
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                ProgressRing(fraction: fraction)
                    .frame(width: 22, height: 22)

                VStack(alignment: .leading, spacing: 2) {
                    if isBackgroundSession, let archiveName {
                        HStack(spacing: 6) {
                            Image(systemName: "doc.zipper")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(Theme.textAccent)
                            Text(archiveName)
                                .font(Theme.micro.weight(.medium))
                                .foregroundStyle(Theme.ink2)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 4)
                            Text(L("切回标签"))
                                .font(Theme.micro.weight(.semibold))
                                .foregroundStyle(Theme.textAccent)
                                .padding(.horizontal, 6)
                                .frame(height: 16)
                                .background(Theme.accentSoft, in: .capsule)
                        }
                    }

                    HStack(spacing: 8) {
                        Text(headerText)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                            .monospacedDigit()
                            .lineLimit(1)
                            .layoutPriority(1)
                        Spacer(minLength: 6)
                        if let metricText {
                            Text(metricText)
                                .font(Theme.micro)
                                .foregroundStyle(Theme.ink3)
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                    }

                    if let line = fallbackSubtitle {
                        Text(line)
                            .font(Theme.micro)
                            .foregroundStyle(Theme.ink3)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .contentShape(.rect)
                .onTapGesture {
                    if let onSwitchToSession {
                        onSwitchToSession()
                    } else {
                        onToggleExpand()
                    }
                }

                HStack(spacing: 4) {
                    Button(action: onToggleExpand) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.up")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.ink3)
                            .frame(width: 22, height: 22)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .help(expanded ? L("收起详情") : L("展开详情"))

                    Button(action: onCancel) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.ink2)
                            .frame(width: 22, height: 22)
                            .background(Theme.rowHover, in: .circle)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .help(L("取消"))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            if expanded {
                Rule()
                VStack(alignment: .leading, spacing: 7) {
                    if isBackgroundSession, let archiveName {
                        HStack(spacing: 8) {
                            Text(L("压缩包"))
                                .font(Theme.micro)
                                .foregroundStyle(Theme.ink3)
                                .frame(width: 56, alignment: .leading)
                            Text(archiveName)
                                .font(Theme.micro.weight(.medium))
                                .foregroundStyle(Theme.ink2)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 0)
                        }
                    }

                    if let destination, let onRevealDestination {
                        HStack(spacing: 8) {
                            Text(L("目标位置"))
                                .font(Theme.micro)
                                .foregroundStyle(Theme.ink3)
                                .frame(width: 56, alignment: .leading)
                            Button(action: onRevealDestination) {
                                HStack(spacing: 4) {
                                    Image(systemName: "folder")
                                        .font(.system(size: 10))
                                    Text(Format.abbreviatedPath(destination))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                .font(Theme.micro.weight(.medium))
                                .foregroundStyle(Theme.textAccent)
                            }
                            .buttonStyle(.plain)
                            .help(destination.path)
                            Spacer(minLength: 0)
                        }
                    }

                    if totalBytes > 0 {
                        HStack(spacing: 8) {
                            Text(L("进度"))
                                .font(Theme.micro)
                                .foregroundStyle(Theme.ink3)
                                .frame(width: 56, alignment: .leading)
                            Text("\(Format.size(completedBytes)) / \(Format.size(totalBytes))")
                                .font(Theme.micro.weight(.medium))
                                .foregroundStyle(Theme.ink2)
                                .monospacedDigit()
                            if isEstimated {
                                Badge(L("估算"), tone: .plain)
                            }
                            Spacer(minLength: 0)
                            if let metricText {
                                Text(metricText)
                                    .font(Theme.micro)
                                    .foregroundStyle(Theme.ink3)
                                    .monospacedDigit()
                            }
                        }
                    }

                    if let subtitle, !subtitle.isEmpty {
                        HStack(alignment: .top, spacing: 8) {
                            Text(L("当前项目"))
                                .font(Theme.micro)
                                .foregroundStyle(Theme.ink3)
                                .frame(width: 56, alignment: .leading)
                            Text(subtitle)
                                .font(Theme.micro)
                                .foregroundStyle(Theme.ink2)
                                .lineLimit(2)
                                .truncationMode(.middle)
                            Spacer(minLength: 0)
                        }
                    }

                    HStack {
                        Spacer()
                        Button(L("取消"), action: onCancel)
                            .buttonStyle(SecondaryButtonStyle(small: true, danger: true))
                    }
                    .padding(.top, 2)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            if let fraction {
                Meter(value: fraction, height: 3)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
            }
        }
        .frame(width: expanded ? 456 : 440)
        .floatingGlassSurface(radius: Theme.radiusLG)
    }
}

struct ProgressRing: View {
    let fraction: Double?
    @State private var spinning = false

    var body: some View {
        ZStack {
            Circle()
                .stroke(Theme.well, lineWidth: 2.2)
            if let fraction {
                Circle()
                    .trim(from: 0, to: min(1, max(0.04, fraction)))
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.16), value: fraction)
            } else {
                Circle()
                    .trim(from: 0, to: 0.28)
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .rotationEffect(.degrees(spinning ? 360 : 0))
                    .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: spinning)
                    .onAppear { spinning = true }
            }
        }
    }
}

/// Refined Liquid Glass toast notification with optional action pill.
struct ToastView: View {
    let toast: Toast
    let dismiss: () -> Void

    private var isWarning: Bool {
        ["exclamationmark", "xmark", "triangle"].contains(where: toast.symbol.hasPrefix)
    }

    private var accentColor: Color {
        if toast.symbol.hasPrefix("info") { return Theme.info }
        return isWarning ? Theme.risk : Theme.ok
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(accentColor)
            Text(toast.text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.ink)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if let title = toast.actionTitle, let action = toast.action {
                Button(title) {
                    action()
                    dismiss()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.textAccent)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(Theme.accentSoft, in: .capsule)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, toast.actionTitle == nil ? 16 : 8)
        .padding(.vertical, 8)
        .frame(maxWidth: 620)
        .floatingGlassSurface(radius: Theme.radiusLG, border: isWarning ? Theme.riskLine : nil)
        .contentShape(.rect)
        .onTapGesture(perform: dismiss)
    }
}
