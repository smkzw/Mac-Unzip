import AppKit
import ArchiveKit
import SwiftUI
import UniformTypeIdentifiers

/// A new archive: what goes in, on the left; what comes out, on the right.
struct CreateView: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: CreateModel
    let close: () -> Void
    @State private var targeted = false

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
        .frame(width: 740, height: 540)
        .interactiveDismissDisabled(model.isRunning)
    }

    // MARK: Done

    private func success(_ result: CreationResult) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 58))
                .foregroundStyle(Theme.ok)
            Text(L("已创建"))
                .font(.title3.weight(.semibold))
            Text(result.archives.count == 1 ? result.archives[0].lastPathComponent : L("%lld 个分卷", result.archives.count))
                .font(.callout)
                .foregroundStyle(Theme.ink3)
                .textSelection(.enabled)
            Text(Format.size(result.bytes))
                .foregroundStyle(Theme.ink3)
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
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Form

    private var form: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                inputs
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                options
                    .frame(width: 340)
            }
            Divider()
            bar
        }
    }

    private var inputs: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("要压缩的项目"))
                    .font(.headline)
                Spacer()
                if model.inputSize > 0 {
                    Text(L("共 %@", Format.size(model.inputSize)))
                        .foregroundStyle(Theme.ink3)
                        .monospacedDigit()
                }
            }
            if model.inputs.isEmpty {
                Text(L("把文件或文件夹拖到这里，或点按“添加…”"))
                    .foregroundStyle(Theme.ink3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(targeted ? Theme.accentSoft : Theme.surface3, in: .rect(cornerRadius: Theme.cardRadius))
                    .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(targeted ? Theme.accentLine : Theme.lineStrong, style: StrokeStyle(lineWidth: targeted ? 2 : 1, dash: [6])))
            } else {
                List {
                    ForEach(model.inputs, id: \.absoluteString) { url in
                        HStack(spacing: 8) {
                            Image(nsImage: Icons.icon(url.pathExtension.lowercased()))
                                .frame(width: 22, height: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(url.lastPathComponent)
                                    .lineLimit(1)
                                Text(url.deletingLastPathComponent().path)
                                    .font(.caption)
                                    .foregroundStyle(Theme.ink3)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                            }
                            Spacer()
                            Button { model.remove(url) } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.ink4)
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.vertical, 2)
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .scrollDisabled(model.inputs.count < 8)
            }
            Button(L("添加…")) { chooseInputs() }
                .padding(.top, 2)
        }
        .padding(18)
        .dropDestination(for: URL.self) { items, _ in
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
            VStack(alignment: .leading, spacing: 12) {
                Text(L("压缩包"))
                    .font(.headline)
                TextField(L("名称"), text: $model.name)
                    .textFieldStyle(.roundedBorder)
                TitledRow(L("位置")) {
                    Button(model.folder.lastPathComponent.isEmpty ? "/" : model.folder.lastPathComponent) { chooseFolder() }
                        .lineLimit(1)
                        .frame(maxWidth: 150)
                        .help(model.folder.path)
                }
                Picker(L("格式"), selection: $model.format) {
                    ForEach(CreationRequest.Format.allCases) { Text($0.displayName).tag($0) }
                }
                Text(note)
                    .font(.caption)
                    .foregroundStyle(Theme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
                Picker(L("压缩"), selection: level) {
                    ForEach(Self.levels, id: \.value) { Text($0.name).tag($0.value) }
                }
                .disabled(model.format == .tar)
                Divider()
                    .padding(.vertical, 2)
                Toggle(L("用密码保护"), isOn: $model.encrypt)
                    .disabled(!model.format.supportsPassword)
                if model.encrypt {
                    VStack(alignment: .leading, spacing: 6) {
                        SecureField(L("密码"), text: $model.password)
                            .textFieldStyle(.roundedBorder)
                        SecureField(L("确认密码"), text: $model.confirmation)
                            .textFieldStyle(.roundedBorder)
                        if model.format == .zip {
                            Picker(L("加密方式"), selection: $model.encryption) {
                                Text(L("AES-256（推荐）")).tag(CreationRequest.Encryption.aes256)
                                Text("ZipCrypto（旧软件兼容）").tag(CreationRequest.Encryption.zipCrypto)
                            }
                        } else {
                            Toggle(L("同时加密文件名"), isOn: $model.hideNames)
                        }
                    }
                    .padding(.leading, 18)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
                Toggle(L("分卷"), isOn: $model.split)
                    .disabled(!model.format.supportsVolumes)
                if model.split {
                    Picker(L("每卷大小"), selection: $model.volumeSize) {
                        Text("100 MB").tag(100)
                        Text("1 GB").tag(1_024)
                        Text("2 GB").tag(2_048)
                        Text("4 GB").tag(4_096)
                    }
                    .padding(.leading, 18)
                }
            }
            .padding(18)
            .animation(.snappy(duration: 0.18), value: model.encrypt)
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
                Label(failure.title, systemImage: "exclamationmark.circle")
                    .foregroundStyle(Theme.ink3)
                    .help(failure.message)
            } else if let problem = model.problem {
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
                    ProgressView(value: progress).frame(width: 90)
                }
                Button(L("取消")) { model.cancel() }
            } else {
                Button(L("取消")) { close() }
                    .keyboardShortcut(.cancelAction)
                Button(L("创建")) { model.start() }
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canCreate)
            }
        }
        .padding(14)
    }

    // MARK: Panels

    private func chooseInputs() {
        let panel = NSOpenPanel()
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
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = model.folder
        Task { @MainActor in
            guard panel.runModal() == .OK, let folder = panel.url else { return }
            model.folder = folder
        }
    }
}

/// Several archives, one after another.
struct QueueView: View {
    @Environment(AppModel.self) private var app
    @Bindable var queue: ExtractionQueue
    let close: () -> Void
    @State private var passwords: [Int: String] = [:]

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                Text(L("正在解压 %lld 个压缩包", queue.jobs.count))
                    .font(.title3.weight(.semibold))
                if let fraction = queue.fraction {
                    ProgressView(value: fraction)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 12)
            Divider()
            List {
                ForEach(queue.jobs.indices, id: \.self) { index in
                    row(index)
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            Divider()
            HStack {
                Text(L("每个压缩包解压到它所在的文件夹"))
                    .font(.callout)
                    .foregroundStyle(Theme.ink3)
                Spacer()
                if !queue.canClose {
                    Button(L("停止")) {
                        queue.cancel()
                    }
                }
                Button(L("完成")) { close() }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!queue.canClose)
            }
            .padding(14)
        }
        .frame(width: 580, height: 470)
        .interactiveDismissDisabled(!queue.canClose)
    }

    @ViewBuilder
    private func row(_ index: Int) -> some View {
        let job = queue.jobs[index]
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: symbol(job.state))
                    .foregroundStyle(job.state == .done(job.url) ? Theme.ok : Theme.ink3)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(job.url.lastPathComponent)
                        .lineLimit(1)
                    Text(job.url.deletingLastPathComponent().path)
                        .font(.caption)
                        .foregroundStyle(Theme.ink3)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer()
                switch job.state {
                case let .running(progress):
                    ProgressView(value: progress)
                        .frame(width: 110)
                case let .done(destination):
                    Button(L("显示")) { app.reveal(destination) }
                case let .failed(reason):
                    Text(reason)
                        .foregroundStyle(Theme.ink3)
                        .lineLimit(1)
                case .waiting:
                    EmptyView()
                case .locked:
                    EmptyView()
                }
            }
            if case let .locked(attempts) = job.state {
                HStack(spacing: 8) {
                    if attempts > 0 {
                        Text(L("密码不正确"))
                            .foregroundStyle(Theme.risk)
                    }
                    SecureField(L("密码"), text: Binding(get: { passwords[index] ?? "" }, set: { passwords[index] = $0 }))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 210)
                        .onSubmit { unlock(index) }
                    Button(L("解锁"), action: { unlock(index) })
                        .disabled((passwords[index] ?? "").isEmpty)
                    Button(L("跳过")) { queue.skip(index) }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func symbol(_ state: ExtractionQueue.State) -> String {
        switch state {
        case .waiting: "clock"
        case .running: "arrow.triangle.2.circlepath"
        case .done: "checkmark.circle.fill"
        case .locked: "lock.fill"
        case .failed: "xmark.circle"
        }
    }

    private func unlock(_ index: Int) {
        queue.unlock(index, with: passwords[index] ?? "")
        passwords[index] = nil
    }
}
