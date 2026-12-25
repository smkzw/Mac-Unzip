import AppKit
import ArchiveKit
import SwiftUI
import UniformTypeIdentifiers

/// A new archive, on the paper: what goes in in a card on the left, what comes
/// out in a card on the right, and the buttons along the bottom.
struct CreateView: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: CreateModel
    let close: () -> Void
    @State private var targeted = false
    @State private var showFailureDetails = false

    private static let levels: [(value: Int, name: String)] = [
        (0, L("不压缩")), (3, L("快速")), (5, L("标准")), (7, L("高")), (9, L("最高")),
    ]

    var body: some View {
        Group {
            if let result = model.result {
                success(result)
            } else {
                form
            }
        }
        .frame(width: 740, height: 600)
        .buttonStyle(SecondaryButtonStyle())
        .interactiveDismissDisabled(model.isRunning)
        .onChange(of: model.failure) { _, next in
            if next == nil { showFailureDetails = false }
        }
    }

    // MARK: Done

    private func success(_ result: CreationResult) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 52))
                .foregroundStyle(Theme.ok)
            Text(L("已创建"))
                .font(Theme.title)
                .padding(.top, 4)
            Text(result.archives.count == 1 ? result.archives[0].lastPathComponent : L("%lld 个分卷", result.archives.count))
                .foregroundStyle(Theme.ink2)
                .textSelection(.enabled)
            Text(Format.size(result.bytes))
                .font(Theme.caption)
                .foregroundStyle(Theme.ink3)
                .monospacedDigit()
            HStack {
                Button(L("完成"), action: close)
                    .keyboardShortcut(.cancelAction)
                Button(L("在 Finder 中显示")) {
                    app.reveal(result.archives[0])
                    close()
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Form

    private var form: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                inputs
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .card()
                options
                    .padding(16)
                    .frame(width: 340)
                    .card()
            }
            .disabled(model.isRunning)
            .padding(14)
            bar
                .dialogFoot()
        }
    }

    private var inputs: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("要压缩的项目"))
                    .font(Theme.cardTitle)
                Spacer()
                if model.inputSize > 0 {
                    Text(L("共 %@", Format.size(model.inputSize)))
                        .font(Theme.caption)
                        .foregroundStyle(Theme.ink3)
                        .monospacedDigit()
                }
            }
                if model.inputs.isEmpty {
                    Text(L("把文件或文件夹拖到这里，或点按“添加…”"))
                        .foregroundStyle(Theme.ink3)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(targeted ? Theme.accentSoft : Theme.dataSubtle, in: .rect(cornerRadius: Theme.radiusMD, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous)
                                .strokeBorder(targeted ? Theme.accent : Theme.lineStrong, style: StrokeStyle(lineWidth: targeted ? 2 : 1.5, dash: [7]))
                        )
                } else {
                    List {
                        ForEach(model.inputs, id: \.absoluteString) { url in
                            HStack(spacing: 8) {
                                Image(nsImage: Icons.fileIcon(at: url))
                                    .resizable()
                                    .frame(width: 22, height: 22)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(url.lastPathComponent)
                                        .lineLimit(1)
                                    Text(url.deletingLastPathComponent().path)
                                        .font(Theme.caption)
                                        .foregroundStyle(Theme.ink3)
                                        .lineLimit(1)
                                        .truncationMode(.head)
                                }
                                Spacer()
                                RemoveInputRowButton { model.remove(url) }
                            }
                            .padding(.vertical, 2)
                            .contentShape(.rect)
                            .contextMenu {
                                Button(L("在 Finder 中显示")) { app.reveal(url) }
                                Button(L("拷贝路径")) { ArchiveContextMenuBuilder.copyToPasteboard(url.path) }
                                Divider()
                                Button(L("从列表移除")) { model.remove(url) }
                                    .disabled(model.isRunning)
                            }
                            .listRowBackground(Theme.dataSubtle)
                        }
                    }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
                    .scrollDisabled(model.inputs.count < 8)
                    .background(Theme.dataSubtle, in: .rect(cornerRadius: Theme.radiusMD, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous).strokeBorder(Theme.line))
                }
                Button(L("添加…")) { chooseInputs() }
                    .buttonStyle(SecondaryButtonStyle())
        }
        .dropDestination(for: URL.self) { items, _ in
            guard !model.isRunning else { return false }
            model.add(items)
            return true
        } isTargeted: { targeted = $0 }
    }

    private var level: Binding<Int> {
        Binding(
            get: { Self.levels.map(\.value).contains(model.level) ? model.level : 5 },
            set: { model.level = $0 }
        )
    }

    private var options: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(L("压缩包"))
                    .font(Theme.cardTitle)
                HStack(spacing: 12) {
                    Text(L("名称"))
                        .foregroundStyle(Theme.ink2)
                    FamilyField {
                        TextField("", text: $model.name, prompt: Text(L("名称")).foregroundStyle(Theme.ink3))
                            .accessibilityLabel(L("名称"))
                    }
                    .background(ToolbarFrameAnchor(id: "create.nameField"))
                }
                OptionRow(L("位置")) {
                    Button(model.folder.lastPathComponent.isEmpty ? "/" : model.folder.lastPathComponent) { chooseFolder() }
                        .buttonStyle(SecondaryButtonStyle())
                        .lineLimit(1)
                        .frame(maxWidth: 190, alignment: .trailing)
                        .help(model.folder.path)
                }
                OptionRow(L("格式")) {
                    DropDown(selection: $model.format, options: CreationRequest.Format.allCases, title: \.displayName, anchorID: "create.formatDropdown")
                }
                Text(note)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
                OptionRow(L("压缩")) {
                    DropDown(selection: level, options: Self.levels.map(\.value)) { value in
                        Self.levels.first { $0.value == value }?.name ?? ""
                    }
                }
                .disabled(model.format == .tar)

                Rule()
                Toggle(L("用密码保护"), isOn: $model.encrypt)
                    .toggleStyle(CheckboxStyle())
                    .foregroundStyle(Theme.ink2)
                    .disabled(!model.format.supportsPassword)
                if model.encrypt {
                    VStack(alignment: .leading, spacing: 8) {
                        FamilyField {
                            SecureField("", text: $model.password, prompt: Text(L("密码")).foregroundStyle(Theme.ink3))
                                .accessibilityLabel(L("密码"))
                        }
                        FamilyField {
                            SecureField("", text: $model.confirmation, prompt: Text(L("确认密码")).foregroundStyle(Theme.ink3))
                                .accessibilityLabel(L("确认密码"))
                        }
                        if model.format == .zip {
                            Text(L("ZIP 仅支持英文、数字和符号密码"))
                                .font(Theme.micro)
                                .foregroundStyle(Theme.ink3)
                                .fixedSize(horizontal: false, vertical: true)
                            OptionRow(L("加密方式")) {
                                DropDown(selection: $model.encryption, options: [CreationRequest.Encryption.aes256, .zipCrypto]) { way in
                                    way == .aes256 ? L("AES-256（推荐）") : L("ZipCrypto（旧软件兼容）")
                                }
                            }
                        } else {
                            Toggle(L("同时加密文件名"), isOn: $model.hideNames)
                                .toggleStyle(CheckboxStyle())
                                .foregroundStyle(Theme.ink2)
                        }
                    }
                    .padding(.leading, 20)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
                Toggle(L("分卷"), isOn: $model.split)
                    .toggleStyle(CheckboxStyle())
                    .foregroundStyle(Theme.ink2)
                    .disabled(!model.format.supportsVolumes)
                if model.split {
                    OptionRow(L("每卷大小")) {
                        DropDown(selection: $model.volumeSize, options: [100, 1_024, 2_048, 4_096]) { size in
                            size < 1_024 ? "\(size) MB" : "\(size / 1_024) GB"
                        }
                    }
                    .padding(.leading, 20)
                }
            }
            .animation(.snappy(duration: 0.18), value: model.encrypt)
            .animation(.snappy(duration: 0.18), value: model.split)
        }
    }

    private var note: String {
        switch model.format {
        case .zip: L("Windows、macOS 和 Linux 都能直接打开。")
        case .sevenZip: L("压缩率最高，适合备份和大文件。")
        case .tar, .tarGzip, .tarBzip2, .tarXZ: L("保留权限、链接和扩展属性，适合在类 Unix 系统之间传递。")
        }
    }

    private var bar: some View {
        HStack {
            if let failure = model.failure {
                HStack(spacing: 6) {
                    Label(failure.title, systemImage: "exclamationmark.circle")
                        .foregroundStyle(Theme.risk)
                        .lineLimit(1)
                    if !failure.message.isEmpty || !failure.details.isEmpty {
                        Button(L("详情")) { showFailureDetails.toggle() }
                            .buttonStyle(SecondaryButtonStyle(small: true))
                            .popover(isPresented: $showFailureDetails, arrowEdge: .top) {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(failure.title)
                                        .font(Theme.section)
                                        .foregroundStyle(Theme.ink)
                                    if !failure.message.isEmpty {
                                        Text(failure.message)
                                            .font(Theme.caption)
                                            .foregroundStyle(Theme.ink2)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    if !failure.details.isEmpty {
                                        ScrollView {
                                            VStack(alignment: .leading, spacing: 3) {
                                                ForEach(Array(failure.details.enumerated()), id: \.offset) { _, line in
                                                    Text(line)
                                                        .font(.system(size: 11.5, design: .monospaced))
                                                        .foregroundStyle(Theme.ink2)
                                                        .textSelection(.enabled)
                                                        .frame(maxWidth: .infinity, alignment: .leading)
                                                }
                                            }
                                            .padding(8)
                                        }
                                        .frame(maxHeight: 160)
                                        .background(Theme.dataSubtle, in: .rect(cornerRadius: Theme.radiusSM, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous).strokeBorder(Theme.line))
                                    }
                                }
                                .padding(14)
                                .frame(width: 360, alignment: .leading)
                            }
                    }
                }
            } else if !model.isRunning, let problem = model.problem {
                Text(problem)
                    .foregroundStyle(Theme.ink3)
            } else {
                Text(L("将创建：%@", model.fileName))
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(1)
            }
            Spacer()
            if model.isRunning {
                if let progress = model.progress {
                    Meter(value: progress)
                        .frame(width: 90)
                }
                Button(L("取消")) { model.cancel() }
            } else {
                Button(L("取消")) { model.cancel(); close() }
                    .keyboardShortcut(.cancelAction)
                    .background(ToolbarFrameAnchor(id: "create.cancelButton"))
                Button(L("创建")) { model.start() }
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canCreate)
                    .background(ToolbarFrameAnchor(id: "create.createButton"))
            }
        }
    }

    // MARK: Panels

    private func chooseInputs() {
        let panel = NSOpenPanel()
        panel.appearance = NSApp.appearance
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.directoryURL = model.folder
        Task { @MainActor in
            guard panel.runModal() == .OK else { return }
            model.add(panel.urls)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.appearance = NSApp.appearance
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = model.folder
        Task { @MainActor in
            guard panel.runModal() == .OK, let folder = panel.url else { return }
            guard !model.isRunning else { return }
            model.folder = folder
        }
    }
}

/// Remove button for CreateView input rows with WCAG-compliant resting/hover contrast.
private struct RemoveInputRowButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(hovering ? Theme.risk : Theme.ink3)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(L("移除"))
    }
}

/// A form's line: what is set, and on the right the way to set it.
private struct OptionRow<Control: View>: View {
    let label: String
    @ViewBuilder let control: () -> Control

    init(_ label: String, @ViewBuilder control: @escaping () -> Control) {
        self.label = label
        self.control = control
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(label)
                .foregroundStyle(Theme.ink2)
            Spacer(minLength: 0)
            control()
        }
    }
}

/// Several archives, one after another.
struct QueueView: View, Redacted {
    @Environment(AppModel.self) private var app
    @Bindable var queue: ExtractionQueue
    let close: () -> Void
    @State private var passwords: [UUID: String] = [:]
    @State private var expandedRows: Set<UUID> = []
    @State private var confirmingCloseLocked = false

    private enum Mode: Hashable { case beside, unified }

    private var mode: Mode {
        switch queue.destination {
        case .besideArchive, .looseBesideArchive: .beside
        case .into, .folder: .unified
        }
    }

    private var unifiedFolder: URL? {
        switch queue.destination {
        case let .into(url), let .folder(url): url
        default: nil
        }
    }

    static func headerTitle(for queue: ExtractionQueue) -> String {
        if queue.isRunning {
            return L("正在解压 %lld 个压缩包", queue.jobs.count)
        }
        if queue.isCancelled {
            return L("批量解压已停止")
        }
        if !queue.isStarted {
            return L("准备解压 %lld 个压缩包", queue.jobs.count)
        }
        if !queue.needsAttention.isEmpty {
            return L("等待密码")
        }
        return queue.hasExceptions ? L("解压完成（含例外）") : L("解压完成")
    }

    static func countsSummary(for queue: ExtractionQueue) -> String {
        var parts = [
            L("已完成 %lld · 跳过 %lld · 失败 %lld · 待解锁 %lld",
              queue.doneCount, queue.skippedCount, queue.failedCount, queue.lockedCount)
        ]
        if queue.partialCount > 0 {
            parts.append(L("部分完成 %lld", queue.partialCount))
        }
        if queue.cancelledCount > 0 {
            parts.append(L("已取消 %lld", queue.cancelledCount))
        }
        return parts.joined(separator: " · ")
    }

    static func isAutoUnlocked(_ job: ExtractionQueue.Job) -> Bool {
        job.autoUnlockedLabel != nil
    }

    static func skippedJunkNotice(for job: ExtractionQueue.Job) -> String? {
        guard let count = job.report?.skippedSystemJunkCount, count > 0 else { return nil }
        return L("已跳过 %lld 个系统文件", count)
    }

    private var headerTitle: String { Self.headerTitle(for: queue) }
    private var countsSummary: String { Self.countsSummary(for: queue) }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                Text(headerTitle)
                    .font(Theme.title)
                if let fraction = queue.fraction {
                    Meter(value: fraction)
                }
                destinationBar.disabled(queue.isStarted || queue.isCancelled)
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 12)

            List {
                ForEach(queue.jobs) { job in
                    row(job)
                        .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.dataSurface)
            .clipShape(.rect(cornerRadius: Theme.radiusMD, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous).strokeBorder(Theme.line))
            .padding(.horizontal, 14)

            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(footerSummary)
                        .font(Theme.micro)
                        .foregroundStyle(Theme.ink3)
                        .lineLimit(1)
                        .truncationMode(.head)
                    if queue.isStarted || queue.isCancelled {
                        Text(countsSummary)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.ink2)
                            .monospacedDigit()
                            .lineLimit(2)
                    }
                }
                Spacer()
                if !queue.canClose {
                    Button(L("停止")) {
                        passwords.removeAll()
                        queue.cancel()
                    }
                }
                if !queue.isStarted && !queue.isCancelled {
                    Button(L("取消")) { queue.cancel(); close() }
                    Button(L("开始解压")) { queue.start() }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(queue.jobs.isEmpty)
                } else {
                    Button(L("完成")) {
                        if queue.hasLockedItems {
                            confirmingCloseLocked = true
                        } else {
                            close()
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!queue.canClose)
                }
            }
            .padding(.top, 14)
            .dialogFoot()
        }
        .frame(width: 600, height: 500)
        .buttonStyle(SecondaryButtonStyle())
        .interactiveDismissDisabled(!queue.canClose || queue.hasLockedItems)
        .onDisappear { passwords.removeAll() }
        .alert(L("还有 %lld 个加密压缩包未解锁", queue.lockedCount), isPresented: $confirmingCloseLocked) {
            Button(L("返回解锁"), role: .cancel) {}
            Button(L("仍然关闭"), role: .destructive) {
                queue.cancel()
                close()
            }
        } message: {
            Text(L("现在关闭会放弃这些尚未解锁的压缩包，已完成的项目不受影响。"))
        }
    }

    private var destinationBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Segmented(
                    selection: Binding(
                        get: { mode },
                        set: { chosen in
                            if chosen == .beside {
                                queue.setDestination(.besideArchive)
                            } else {
                                chooseUnifiedFolder()
                            }
                        }
                    ),
                    choices: [Mode.beside, .unified],
                    name: { $0 == .beside ? L("各自解压到原目录") : L("统一解压到指定文件夹…") },
                    height: Theme.formControlHeight,
                    anchorID: { $0 == .beside ? "queue.dest.beside" : "queue.dest.unified" }
                ) { choice in
                    Text(choice == .beside ? L("各自解压到原目录") : L("统一解压到指定文件夹…"))
                }
                .background(ToolbarFrameAnchor(id: "queue.destSegmented"))
                if unifiedFolder != nil {
                    Button(L("更改…")) { chooseUnifiedFolder() }
                        .buttonStyle(SecondaryButtonStyle())
                        .background(ToolbarFrameAnchor(id: "queue.destChangeButton"))
                }
            }
            if let folder = unifiedFolder {
                Text(Format.abbreviatedPath(folder))
                    .font(Theme.micro)
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(folder.path)
            }
        }
    }

    private var footerSummary: String {
        if let folder = unifiedFolder {
            return L("解压到：%@", Format.abbreviatedPath(folder))
        }
        return L("每个压缩包解压到它所在的文件夹")
    }

    private func chooseUnifiedFolder() {
        let panel = NSOpenPanel()
        panel.appearance = NSApp.appearance
        panel.title = L("解压到…")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = unifiedFolder ?? queue.jobs.first?.url.deletingLastPathComponent()
        Task { @MainActor in
            guard panel.runModal() == .OK, let folder = panel.url else { return }
            AppPreferences.recordExtractionDestination(folder)
            app.notifyPreferencesChanged()
            queue.setDestination(.into(folder))
        }
    }

    private func destinationLine(prefix: String, destination: URL, jobID: UUID) -> some View {
        let abbreviated = Format.abbreviatedPath(destination)
        return HStack(spacing: 0) {
            Text(prefix)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
                .background(ToolbarFrameAnchor(id: "queue.row.\(jobID.uuidString).prefix", value: prefix))
            Text(abbreviated)
                .lineLimit(1)
                .truncationMode(.head)
                .background(ToolbarFrameAnchor(id: "queue.row.\(jobID.uuidString).path", value: abbreviated))
        }
        .font(Theme.caption)
        .foregroundStyle(Theme.ink3)
        .help(destination.path)
    }

    @ViewBuilder
    private func row(_ job: ExtractionQueue.Job) -> some View {
        let jobID = job.id
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: symbol(job.state))
                    .foregroundStyle(symbolColor(job.state))
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(job.url.lastPathComponent)
                            .lineLimit(1)
                        if Self.isAutoUnlocked(job) {
                            Badge(L("密码本解锁"), tone: .accent)
                        }
                    }
                    switch job.state {
                    case let .done(destination), let .partial(destination):
                        destinationLine(prefix: L("已解压至："), destination: destination, jobID: jobID)
                    default:
                        let target = unifiedFolder ?? job.url.deletingLastPathComponent()
                        destinationLine(prefix: L("将解压至："), destination: target, jobID: jobID)
                    }
                    if job.state != .skipped, let skippedJunk = Self.skippedJunkNotice(for: job) {
                        Text(skippedJunk)
                            .font(Theme.micro)
                            .foregroundStyle(Theme.ink3)
                            .monospacedDigit()
                    }
                }
                Spacer()
                switch job.state {
                case let .running(progress):
                    Meter(value: progress)
                        .frame(width: 110)
                case .cancelled:
                    Text(L("已取消"))
                        .font(Theme.caption)
                        .foregroundStyle(Theme.ink3)
                case .manuallySkipped:
                    Text(L("已跳过"))
                        .font(Theme.caption)
                        .foregroundStyle(Theme.ink3)
                case .skipped:
                    Text(job.report.map { AppModel.extractionToast(for: $0, destination: job.url).text } ?? L("已跳过"))
                        .font(Theme.caption)
                        .foregroundStyle(Theme.ink3)
                case let .partial(destination):
                    if let report = job.report {
                        HStack(spacing: 6) {
                            if !report.problems.isEmpty {
                                Button(expandedRows.contains(jobID) ? L("收起明细") : L("查看 %lld 条明细", report.problems.count)) {
                                    if expandedRows.contains(jobID) {
                                        expandedRows.remove(jobID)
                                    } else {
                                        expandedRows.insert(jobID)
                                    }
                                }
                                .buttonStyle(SecondaryButtonStyle(small: true))
                            }
                            if report.publishedFiles > 0 {
                                Button(L("显示")) { app.reveal(destination) }
                                    .buttonStyle(SecondaryButtonStyle(small: true))
                            }
                        }
                    }
                case let .done(destination):
                    Button(L("显示")) { app.reveal(destination) }
                        .buttonStyle(SecondaryButtonStyle(small: true))
                case let .failed(reason):
                    Text(reason)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.risk)
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                        .help(reason)
                case .waiting:
                    EmptyView()
                case .locked:
                    EmptyView()
                }
            }
            if case .partial = job.state, let report = job.report {
                Text(L("已解压 %lld，跳过 %lld，失败 %lld", report.publishedFiles,
                       report.skippedConflicts + report.skippedLinks + report.skippedUnsafe, report.problems.count))
                    .font(Theme.caption)
                    .foregroundStyle(report.problems.isEmpty ? Theme.ink2 : Theme.warn)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 28)
            }
            if case .partial = job.state,
               let report = job.report,
               !report.problems.isEmpty,
               expandedRows.contains(jobID) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(report.problems.enumerated()), id: \.offset) { _, problem in
                            Text(Failure.problem(path: problem.path, reason: problem.reason))
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(Theme.ink2)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(8)
                }
                .frame(maxHeight: 110)
                .background(Theme.dataSubtle, in: .rect(cornerRadius: Theme.radiusSM, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.radiusSM, style: .continuous).strokeBorder(Theme.line))
                .padding(.leading, 28)
            }
            if case let .locked(attempts) = job.state {
                HStack(spacing: 8) {
                    if attempts > 0 {
                        Text(L("密码不正确"))
                            .font(Theme.caption)
                            .foregroundStyle(Theme.risk)
                    }
                    FamilyField {
                        SecureField("", text: Binding(get: { passwords[jobID] ?? "" }, set: { passwords[jobID] = $0 }), prompt: Text(L("密码")).foregroundStyle(Theme.ink3))
                            .accessibilityLabel(L("密码"))
                            .onSubmit { unlock(jobID) }
                    }
                    .frame(width: 210)
                    .background(ToolbarFrameAnchor(id: "queue.lockPassword"))
                    Button(L("解锁"), action: { unlock(jobID) })
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled((passwords[jobID] ?? "").isEmpty)
                        .background(ToolbarFrameAnchor(id: "queue.lockUnlock"))
                    Button(L("跳过")) {
                        passwords[jobID] = nil
                        if let idx = queue.jobs.firstIndex(where: { $0.id == jobID }) {
                            queue.skip(idx)
                        }
                    }
                        .buttonStyle(SecondaryButtonStyle())
                        .background(ToolbarFrameAnchor(id: "queue.lockSkip"))
                }
            }
        }
        .padding(.vertical, 6)
        .contentShape(.rect)
        .contextMenu {
            rowContextMenu(job)
        }
    }

    @ViewBuilder
    private func rowContextMenu(_ job: ExtractionQueue.Job) -> some View {
        let jobID = job.id
        switch job.state {
        case let .done(destination), let .partial(destination):
            Button(L("在 Finder 中显示解压结果")) { app.reveal(destination) }
        default:
            EmptyView()
        }
        Button(L("在 Finder 中显示压缩包")) { app.reveal(job.url) }
        Button(L("拷贝压缩包路径")) { ArchiveContextMenuBuilder.copyToPasteboard(job.url.path) }

        let canSkip: Bool = {
            if case .locked = job.state, !queue.isCancelled { return true }
            return false
        }()
        let canRetry: Bool = {
            switch job.state {
            case .failed, .manuallySkipped, .cancelled: return true
            default: return false
            }
        }()
        let canRemove = !queue.isStarted && job.state == .waiting

        if canSkip || canRetry || canRemove {
            Divider()
        }
        if canSkip {
            Button(L("跳过")) {
                passwords[jobID] = nil
                if let idx = queue.jobs.firstIndex(where: { $0.id == jobID }) {
                    queue.skip(idx)
                }
            }
        }
        if canRetry {
            Button(L("重试")) {
                passwords[jobID] = nil
                if let idx = queue.jobs.firstIndex(where: { $0.id == jobID }) {
                    queue.retry(at: idx)
                }
            }
            .disabled(queue.isCancelled && queue.isRunning)
        }
        if canRemove {
            Button(L("从队列移除")) {
                passwords[jobID] = nil
                expandedRows.remove(jobID)
                if let idx = queue.jobs.firstIndex(where: { $0.id == jobID }) {
                    queue.remove(at: idx)
                }
            }
        }
    }

    private func symbolColor(_ state: ExtractionQueue.State) -> Color {
        switch state {
        case .done: Theme.ok
        case .partial: Theme.warn
        case .failed: Theme.risk
        default: Theme.ink3
        }
    }

    private func symbol(_ state: ExtractionQueue.State) -> String {
        switch state {
        case .waiting: "clock"
        case .running: "arrow.triangle.2.circlepath"
        case .done: "checkmark.circle.fill"
        case .partial: "exclamationmark.triangle"
        case .skipped, .manuallySkipped, .cancelled: "minus.circle"
        case .locked: "lock.fill"
        case .failed: "xmark.circle"
        }
    }

    private func unlock(_ jobID: UUID) {
        let secret = passwords[jobID] ?? ""
        passwords[jobID] = nil
        if let idx = queue.jobs.firstIndex(where: { $0.id == jobID }) {
            queue.unlock(idx, with: secret)
        }
    }
}
