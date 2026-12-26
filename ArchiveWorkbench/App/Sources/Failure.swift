import ArchiveKit
import Foundation

/// An operation that failed, worded for the person at the screen, with the
/// way out when there is one.
struct Failure: Identifiable, Sendable, Equatable {
    enum Severity: Sendable, Equatable {
        case warning
        case critical
    }

    /// What the one extra button does.
    enum Recovery: Sendable, Equatable {
        case overrideLimits
    }

    let id = UUID()
    var title: String
    var message: String
    var severity: Severity = .critical
    var recovery: Recovery? = nil
    /// More lines, shown under the message (the entries that failed…).
    var details: [String] = []

    init(title: String, message: String, severity: Severity = .critical, recovery: Recovery? = nil, details: [String] = []) {
        self.title = title
        self.message = message
        self.severity = severity
        self.recovery = recovery
        self.details = details
    }

    static func == (left: Failure, right: Failure) -> Bool {
        left.title == right.title && left.message == right.message && left.severity == right.severity
            && left.recovery == right.recovery && left.details == right.details
    }

    /// Worded from what the engine (or the system) threw.
    ///
    /// Password errors are left alone: they are not failures, the session asks.
    static func from(_ error: Error) -> Failure? {
        switch error {
        case is CancellationError:
            return nil
        case let error as ArchiveError:
            switch error {
            case .passwordRequired, .wrongPassword, .cancelled:
                return nil
            case let .corrupted(detail):
                return Failure(
                    title: L("压缩包已损坏或没有下载完整"),
                    message: L("内容与归档时的记录对不上。请重新下载，或向提供者索取完好的文件。"),
                    details: detail == "nothing was extracted" ? [] : [worded(detail)]
                )
            case .resourceLimit("protection"), .resourceLimit("tool output"), .resourceLimit("volumes"):
                return Failure(title: L("无法修改压缩包"), message: L("压缩包超出安全处理范围，未写入更改。"))
            case let .resourceLimit(reason):
                return Failure(
                    title: L("为保护这台电脑，已停止解压"),
                    message: Self.limitExplanation(reason),
                    recovery: .overrideLimits
                )
            case let .missingVolume(detail):
                return Failure(title: L("缺少分卷"), message: L("这个压缩包由多个文件组成，其中一部分不在这里。"), details: [worded(detail)])
            case .unsupportedFormat:
                return Failure(title: L("这不是压缩包"), message: L("或者它使用的格式无法识别。"))
            case .unsupportedMethod:
                return Failure(title: L("无法读取这个压缩包"), message: L("它使用的压缩方式尚不支持。"))
            case .unsupportedEncryption:
                return Failure(title: L("无法读取这个压缩包"), message: L("它使用的加密方式尚不支持。"))
            case let .engineUnavailable(detail):
                return Failure(title: L("7-Zip 引擎不可用"), message: L("请重新安装 Mac 解霸。"), details: [detail])
            case .io("file not found"):
                return Failure(title: L("找不到该文件或它已被移动"), message: L("请重新选择文件。"))
            case let .io(detail):
                return Failure(title: L("磁盘操作失败"), message: L("磁盘可能已满、只读，或目标位置没有写入权限。"), details: [detail])
            case .sourceChanged:
                return Failure(title: L("压缩包在读取时被修改"), message: L("请等它写完后重试。"))
            case .outputExists:
                return Failure(title: L("目标位置已有同名项目"), message: L("没有替换任何文件。"))
            case let .unsafePath(detail):
                return Failure(title: L("压缩包里有不安全的路径"), message: L("这些项目不会被解压。"), severity: .warning, details: [detail])
            case let .entryFailed(detail):
                return Failure(title: L("有项目无法写入"), message: L("其余项目已经解压。"), severity: .warning, details: [detail])
            case .createRejected("all inputs excluded"):
                return Failure(title: L("无法创建压缩包"), message: L("所选项目均为已排除的系统文件，请选择其他文件。"))
            case let .createRejected(detail):
                return Failure(title: L("无法创建压缩包"), message: L("没有留下任何文件。"), details: [Self.worded(detail)])
            case .editRejected("no protected content"):
                return Failure(title: L("无法修改压缩包"), message: Self.noProtectedContent)
            case let .editRejected(detail):
                return Failure(title: L("无法修改压缩包"), message: L("压缩包保持原样。"), details: [Self.worded(detail)])
            }
        case let error as CocoaError:
            let reason = (error as NSError).localizedFailureReason
            return Failure(title: L("操作失败"), message: error.localizedDescription, details: [reason].compactMap { $0 })
        case let error as POSIXError:
            return Failure(title: L("操作失败"), message: error.localizedDescription, details: [String(cString: strerror(error.code.rawValue))])
        default:
            return Failure(title: L("操作失败"), message: error.localizedDescription)
        }
    }

    /// The engine's short reasons, said in full.
    static func problem(path: String, reason: String) -> String {
        path.isEmpty ? worded(reason) : "\(path)：\(worded(reason))"
    }

    static func worded(_ detail: String) -> String {
        switch detail {
        case "Unexpected end of archive": L("压缩包不完整。")
        case "corrupted data": L("文件数据已损坏。")
        case "next volume": L("请将所有分卷放在同一文件夹中。")
        case "this archive cannot be edited": L("此压缩包不支持编辑。")
        case "entry is gone": L("要修改的项目已不存在。")
        case "verification failed": L("修改后的压缩包未通过校验。")
        case "the archive did not change as planned": L("修改后的压缩包与预期不符。")
        case "added files were not encrypted": L("新添加的文件未能加密。")
        case "file names are no longer hidden": L("修改后无法继续隐藏文件名。")
        case let reason where reason.hasPrefix("missing "): L("找不到“%@”。", String(reason.dropFirst("missing ".count)))
        case let reason where reason.hasPrefix("unsupported item "): L("不支持添加“%@”。", String(reason.dropFirst("unsupported item ".count)))
        case "invalid password", "password too long": L("密码不能含换行或空字符，且最多为 4096 字节。")
        case "incomplete or unsafe manifest", "rebuild", "encryption": L("修改后的压缩包未通过校验。")
        case "replacement unavailable", "local disk required": L("此压缩包不支持编辑。")
        case "invalid destination": L("名称里有不能用的字符。")
        case "asciiPassword": L("ZIP 的密码只能使用英文字母、数字和符号。")
        case "name already in use": L("压缩包里已经有同名的项目。")
        case "invalid name": L("名称里有不能用的字符。")
        case "empty name": L("名称不能为空。")
        case "nothing to change": L("没有任何改动。")
        case "nothing to add": L("没有选择要添加的项目。")
        case "cannot move a folder into itself": L("不能把文件夹移动到它自己里面。")
        default: detail
        }
    }

    static var noProtectedContent: String {
        L("压缩包中没有可用于验证密码的非空文件，无法设置或修改密码。")
    }

    private static let limits = ResourceBudget.extractionDefault

    /// Why a budget stopped it, by the engine's name for the budget.
    private static func limitExplanation(_ reason: String) -> String {
        let cause: String
        switch reason {
        case "totalBytes": cause = L("解压后的内容超过 %@。", Format.size(limits.maxExpandedBytes))
        case "entryCount": cause = L("项目数量超过 %@ 个。", Self.grouped(limits.maxEntries))
        case "depth": cause = L("文件夹嵌套超过 %lld 层。", limits.maxDepth)
        case "compressionRatio": cause = L("压缩比超过 %lld 倍，可能是“压缩炸弹”。", limits.maxRatio)
        default: cause = reason
        }
        return cause + " " + L("如果你信任这个文件，可以仍然解压。")
    }

    private static func grouped(_ value: UInt64) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }
}
