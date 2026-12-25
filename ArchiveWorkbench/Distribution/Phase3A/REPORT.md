# MacUnzip Phase 3A 本地验证与交接

代码提交：`684eab2`（本地，未 push、未开 PR）。基线 `0fcc968e`。

完成引擎、状态、QuickLook 原生列表及签名脚本修复；没有修改 Theme、Assets、官网或页面视觉。视图仅适配删除总数及统一目录统计，QuickLook 仅修正文案间的换行。

## 验证结果

以下命令从仓库根目录运行，`MACUNZIP_7ZZ` 指向当前工作区 `ArchiveWorkbench/App/Binaries/7zz`。

| 命令 | 实际结果 |
|---|---|
| `bash ArchiveWorkbench/Scripts/prepare_7zz.sh` | 下载官方 26.03，归档及 arm64 整文件 SHA-256 均通过 |
| `MACUNZIP_7ZZ="$PWD/ArchiveWorkbench/App/Binaries/7zz" swift test --package-path ArchiveWorkbench/Packages/ArchiveKit` | 71 项，0 失败，约 6.67 秒 |
| 同上加 `--sanitize=thread` | 71 项，0 失败，约 20.53 秒；未出现 TSan 数据竞争报告 |
| `xcodebuild test -project ArchiveWorkbench/MacUnzip.xcodeproj -scheme MacUnzip -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/macunzip-phase3-dd CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=` | 全量宿主 47 项，0 失败，TEST SUCCEEDED |
| `python3 ArchiveWorkbench/Scripts/check_strings.py` | `241 strings shown, 241 translated, 0 stale` |
| `bash -n ArchiveWorkbench/Scripts/package_release.sh` / `publish_release.sh` | 均通过 |
| `python3 ArchiveWorkbench/Scripts/test_release_policy.py` | 6 个实际脚本片段模拟用例通过，无真实签名或上传 |
| `git diff --check` | 通过 |

完整日志保存在 `/tmp/phase3-{swift,tsan,xcode}-final.log`；本目录保留结果摘要。宿主 xcresult 位于 `/tmp/macunzip-phase3-dd/Logs/Test/`。

本机实际为 Apple Swift 6.4.4、SDK 27.3；包声明仍为 swift-tools-version 6.2，App 保持 Swift 6 语言模式、`SWIFT_STRICT_CONCURRENCY = complete`、`SWIFT_TREAT_WARNINGS_AS_ERRORS = YES`。没有独立 Swift 6.2 编译器实测。Swift 源码编译没有警告，但 Xcode 工具仍有 `Metadata extraction skipped, no AppIntents.framework dependency found` 警告及本机 CoreDevice/CoreSimulator、linkd 服务诊断，因此不能声称整个构建日志零警告。

## 修复与对应验证

- ZIP64 Locator 改为 UInt64 读取，经 Int64 与文件边界校验；独立读取 locator，避免最大 ZIP 注释使 locator 落在尾部缓存之外。稀疏 ZIP64 的目录和 EOCD64 实际位于 4 GiB 以上，成功解析；UInt64.max 与越界偏移拒绝。
- 7zz 大小写冲突不再重复计数；仅重试当前选择中不支持的 ZIP 条目。通过已有大小写、选择解压测试及新增“原生 A.txt / 回退 a.txt”保留两份内容测试。已有暂存文件参与冲突检测，空目标集合不调用全量解压。
- `OpenArchive.write()` 增加不支持算法回退，并在重试前截断/归零输出；密码错误映射与 read 对齐。Deflate64 写出与既有 ZipCrypto 错密码样本测试通过，失败输出被删除。
- ZIP 验证器记录成功解密；个别 encrypted CRC 导致的 wrongPassword 按条目暂存，完成所有条目后判断密码。4 个加密条目中破坏 1 个，返回 1 个损坏而不抛密码错误。
- ExitCode 改用标准库 Mutex；stdout 消费者失败立即终止子进程并停止读取。16 MiB 流预算异常、20 个并发进程及全量 TSan 通过。
- CreateModel 使用 defer 恢复状态，格式切换清除不支持的加密/分卷及密码；构建请求再次按格式能力限制参数。取消、格式切换和现有创建测试通过。
- 删除提示携带独立 totalCount；10 项测试显示名称列表长度为 4、真实总数为 10。原删除确认测试通过。
- EntryTree 暴露明确计数方法，Inspector 改为与列表相同口径；目录自身排除和嵌套子目录计数测试通过。
- DefaultAppSettings 改用 NSWorkspace 的 UTType 查询；宿主编译通过。未修改真实系统默认应用、未做不同默认关联组合的交互测试。
- 运行时以有效 Apple Developer ID 主 App 签名决定信任路径，签名路径验证 helper 的有效性、runtime 位及相同 Team ID；Ad-Hoc 保持整文件 pinned hash。实际 pinned 通过、篡改副本拒绝、Ad-Hoc/缺失主程序不选 Developer ID；元数据策略覆盖同 Team、异 Team、空 Team、无 runtime、无有效签名结果。
- 打包前校验源文件和包内未重签副本，随后 helper runtime/timestamp 重签、主 App 重封装。重签后的 helper 按签名验证，Ad-Hoc 按 SHA-256 验证。脚本实际片段模拟覆盖两种成功路径及 4 种拒绝路径。publish 默认 main，兼容显式 release。

Security.framework 的使用顺序遵循 Apple 文档：先验证再读取签名信息，见 [SecCodeCopySigningInformation](https://developer.apple.com/documentation/security/seccodecopysigninginformation(_:_:_:))。真实 Developer ID 证书签名、时间戳、公证提交、staple 和 Gatekeeper 验收未执行，不能由模拟测试替代。

## QuickLook 实测

使用 `EngineConfiguration.ephemeral` 并设 `allowsExternalTools = false`，走系统 libarchive，不调用 7zz。7zz 仅用于准备真实样本。

| 样本 | 实测 |
|---|---|
| 未加密 7z | 原生列出 sample.txt |
| 加密且隐藏文件名的 7z | libarchive 返回 encrypted header 不支持；PreviewPage 通用降级 |
| 加密但不隐藏文件名的 7z | 原生条目加密标记被识别，passwordRequired；PreviewPage 通用降级 |
| libarchive 官方 RAR fixture | 原生列出 test.txt、testlink、testdir/test.txt、testdir、testemptydir |
| 损坏 RAR | PreviewPage 返回空列表及应用打开提示 |
| 82 项 TAR | PreviewPage 显示前 80 项、隐藏 2 项，脚注与打开提示间有换行 |

RAR fixture 来源和 Git blob 记录在同目录 SOURCE 文件。这里验证的是引擎与 PreviewPage 数据，不是已注册 Finder 扩展的实际窗口显示；未覆盖所有 RAR/7z 编码组合或 macOS 26 的旧系统 libarchive。

## 给 Phase 3B 的接口

- `Prompt.delete([String], totalCount: Int, confirm: () -> Void)`；`ConfirmDeleteView` 新增 totalCount。标题用真实删除条目数，names 仅用于展示。真实总数是展开目录后实际待删除的存储条目数。
- `EntryTree.fileCount(of:)`：子树内非目录条目数，包括符号链接；列表和 Inspector 均采用此口径。
- `EntryTree.descendantCount(of:)`：排除当前节点及隐含目录的已存储后代条目数；原 `descendants(of:)` 仍保留包含自身的提取/删除语义。
- `EngineConfiguration.allowsExternalTools`：打开归档时允许外部助手，默认 true；QuickLook 的 ephemeral 配置显式 false。ephemeral 自身的默认行为不改变。
- CreateModel 切换格式会同步清除不支持的选项；UI 无需重新实现这套逻辑。

## 变更文件

```
ArchiveWorkbench/App/Sources/AppModel.swift
ArchiveWorkbench/App/Sources/CreateModel.swift
ArchiveWorkbench/App/Sources/DocumentSession.swift
ArchiveWorkbench/App/Sources/EntryTree.swift
ArchiveWorkbench/App/Sources/Inspector.swift
ArchiveWorkbench/App/Sources/SettingsView.swift
ArchiveWorkbench/App/Sources/WelcomeView.swift
ArchiveWorkbench/AppTests/DocumentSessionTests.swift
ArchiveWorkbench/AppTests/EntryTreeTests.swift
ArchiveWorkbench/AppTests/PreviewPageTests.swift
ArchiveWorkbench/Distribution/SIGNING_RUNBOOK.md
ArchiveWorkbench/MacUnzip.xcodeproj/project.pbxproj
ArchiveWorkbench/Packages/ArchiveKit/Sources/ArchiveKit/Engine.swift
ArchiveWorkbench/Packages/ArchiveKit/Sources/ArchiveKit/Libarchive.swift
ArchiveWorkbench/Packages/ArchiveKit/Sources/ArchiveKit/SevenZipTool.swift
ArchiveWorkbench/Packages/ArchiveKit/Sources/ArchiveKit/ZipArchive.swift
ArchiveWorkbench/Packages/ArchiveKit/Sources/ArchiveKit/ZipExtractor.swift
ArchiveWorkbench/Packages/ArchiveKit/Tests/ArchiveKitTests/EncryptionTests.swift
ArchiveWorkbench/Packages/ArchiveKit/Tests/ArchiveKitTests/Fixtures/Compressed/native-preview-SOURCE.txt
ArchiveWorkbench/Packages/ArchiveKit/Tests/ArchiveKitTests/Fixtures/Compressed/native-preview.rar
ArchiveWorkbench/Packages/ArchiveKit/Tests/ArchiveKitTests/Phase3Tests.swift
ArchiveWorkbench/Packages/ArchiveKit/Tests/ArchiveKitTests/SevenZipTests.swift
ArchiveWorkbench/QLExtension/PreviewViewController.swift
ArchiveWorkbench/Scripts/package_release.sh
ArchiveWorkbench/Scripts/publish_release.sh
ArchiveWorkbench/Scripts/test_release_policy.py
ArchiveWorkbench/project.yml
```
