import AppKit
import ArchiveKit
import SwiftUI

/// View-facing snapshot of a file/folder conflict so previews and showcase never touch ArchiveKit internals.
struct ConflictDisplay: Sendable {
    let sourceName: String
    let sourceSize: UInt64
    let sourceModified: Date?
    let destination: URL
    let destinationSize: UInt64
    let destinationModified: Date?
    let isDirectory: Bool
    let sourceIsDirectory: Bool
    let sourceItemCount: Int?
    let destinationItemCount: Int?

    init(
        sourceName: String,
        sourceSize: UInt64,
        sourceModified: Date?,
        destination: URL,
        destinationSize: UInt64,
        destinationModified: Date?,
        isDirectory: Bool,
        sourceIsDirectory: Bool? = nil,
        sourceItemCount: Int? = nil,
        destinationItemCount: Int? = nil
    ) {
        self.sourceName = sourceName
        self.sourceSize = sourceSize
        self.sourceModified = sourceModified
        self.destination = destination
        self.destinationSize = destinationSize
        self.destinationModified = destinationModified
        self.isDirectory = isDirectory
        self.sourceIsDirectory = sourceIsDirectory ?? isDirectory
        self.sourceItemCount = sourceItemCount
        self.destinationItemCount = destinationItemCount
    }

    init(_ item: ConflictItem) {
        self.init(
            sourceName: item.sourceName,
            sourceSize: item.sourceSize,
            sourceModified: item.sourceModified,
            destination: item.destination,
            destinationSize: item.destinationSize,
            destinationModified: item.destinationModified,
            isDirectory: item.isDirectory,
            sourceIsDirectory: item.sourceIsDirectory,
            sourceItemCount: item.sourceItemCount,
            destinationItemCount: item.destinationItemCount
        )
    }
}

/// Side-by-side file/folder conflict comparison sheet (replaces legacy `NSAlert`).
/// Default safe focus & Return belong to `保留两者` — never `覆盖`.
struct ConflictSheetView: View {
    let item: ConflictDisplay
    let decide: (ConflictDecision) -> Void
    @State private var applyToRemaining = false

    init(item: ConflictItem, decide: @escaping (ConflictDecision) -> Void) {
        self.item = ConflictDisplay(item)
        self.decide = decide
    }

    init(display: ConflictDisplay, decide: @escaping (ConflictDecision) -> Void) {
        self.item = display
        self.decide = decide
    }

    private var destinationFolderName: String {
        item.destination.deletingLastPathComponent().lastPathComponent
    }

    private var destinationIsNewer: Bool {
        guard let dest = item.destinationModified, let src = item.sourceModified else { return false }
        return dest > src
    }

    private var sourceIsNewer: Bool {
        guard let dest = item.destinationModified, let src = item.sourceModified else { return false }
        return src > dest
    }

    private var isTypeMismatch: Bool {
        item.isDirectory != item.sourceIsDirectory
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(Theme.warn)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("目标文件夹中已存在同名项目"))
                            .font(Theme.title)
                            .foregroundStyle(Theme.ink)
                        Text(L("“%@”已存在于“%@”", item.sourceName, destinationFolderName))
                            .font(Theme.caption)
                            .foregroundStyle(Theme.ink3)
                            .lineLimit(2)
                    }
                }

                HStack(spacing: 12) {
                    compareCard(
                        heading: item.isDirectory ? L("目标中已有文件夹") : L("目标中已有文件"),
                        isDirectory: item.isDirectory,
                        size: item.destinationSize,
                        itemCount: item.destinationItemCount,
                        modified: item.destinationModified,
                        isNewer: destinationIsNewer
                    )
                    compareCard(
                        heading: item.sourceIsDirectory ? L("压缩包中的文件夹") : L("压缩包中的文件"),
                        isDirectory: item.sourceIsDirectory,
                        size: item.sourceSize,
                        itemCount: item.sourceItemCount,
                        modified: item.sourceModified,
                        isNewer: sourceIsNewer
                    )
                }
                .fixedSize(horizontal: false, vertical: true)

                if isTypeMismatch {
                    Text(L("两侧分别为文件与文件夹，无法覆盖；可选择“保留两者”或“跳过”。"))
                        .font(Theme.caption)
                        .foregroundStyle(Theme.warn)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Toggle(L("全部应用到本次剩余冲突"), isOn: $applyToRemaining)
                    .toggleStyle(CheckboxStyle())
                    .font(Theme.body)
                    .foregroundStyle(Theme.ink2)
            }
            .padding(20)

            HStack(spacing: 8) {
                Button(L("取消")) {
                    decide(.cancel)
                }
                .keyboardShortcut(.cancelAction)
                .background(ToolbarFrameAnchor(id: "conflict.cancel"))

                Gap()

                Button(L("跳过")) {
                    decide(ConflictDecision(.skip, applyToRemaining: applyToRemaining))
                }
                .background(ToolbarFrameAnchor(id: "conflict.skip"))
                if !isTypeMismatch {
                    Button(L("覆盖")) {
                        decide(ConflictDecision(.overwrite, applyToRemaining: applyToRemaining))
                    }
                    .background(ToolbarFrameAnchor(id: "conflict.overwrite"))
                }
                Button(L("保留两者")) {
                    decide(ConflictDecision(.keepBoth, applyToRemaining: applyToRemaining))
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .background(ToolbarFrameAnchor(id: "conflict.keepBoth"))
            }
            .dialogFoot()
        }
        .frame(width: 476)
        .buttonStyle(SecondaryButtonStyle())
        .dialogSheet()
    }

    private func compareCard(heading: String, isDirectory: Bool, size: UInt64, itemCount: Int?, modified: Date?, isNewer: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radiusMD, style: .continuous)
        let ext = item.sourceName.pathExtensionLowercased
        let icon = Icons.icon(isDirectory ? "folder" : ext)
        let primaryText: String = {
            if isDirectory {
                if let count = itemCount {
                    return size > 0 ? L("文件夹 · %lld 项 · %@", count, Format.size(size)) : L("文件夹 · %lld 项", count)
                }
                return size > 0 ? L("文件夹 · %@", Format.size(size)) : L("文件夹")
            }
            return Format.detailedSize(size)
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(heading)
                    .font(Theme.caption.weight(.semibold))
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if isNewer {
                    Badge(L("较新"), tone: .info)
                }
            }

            HStack(spacing: 10) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(primaryText)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .monospacedDigit()
                        .lineLimit(1)
                    if !isDirectory, size >= 1_000 {
                        Text(L("%@ 字节", Format.groupedUInt64(size)))
                            .font(Theme.micro)
                            .foregroundStyle(Theme.ink3)
                            .monospacedDigit()
                    }
                    Text(modified.map { Format.date(Int64($0.timeIntervalSince1970)) } ?? "—")
                        .font(Theme.micro)
                        .foregroundStyle(Theme.ink3)
                        .monospacedDigit()
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.dataSubtle, in: shape)
        .overlay(shape.strokeBorder(isNewer ? Theme.infoLine : Theme.line, lineWidth: 1))
    }
}
