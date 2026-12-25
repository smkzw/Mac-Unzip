# MacUnzip / Mac 解霸 v3.1.0 (310)

## 中文

- **常用密码本**。解锁时可将密码和备注保存到本机 macOS 钥匙串。打开加密包或批量解压时，应用会先在后台尝试已保存的密码。可在「设置 → 密码本」查看最近使用时间、修改备注或删除记录。切走设置窗口时，已显示的密码会自动隐藏。
- **解压前检查**。从状态栏打开摘要，查看风险路径、嵌套压缩包和系统文件数量。开启「干净解压」可跳过 `__MACOSX`、`.DS_Store`、`Thumbs.db` 等。过滤后若只剩一个顶层文件夹，智能建夹会避免再套一层。
- **回归与手测**。新增 5 条贯穿界面与引擎的用户流程回归测试，修复盲测发现的 8 项 P1 问题，包括加密预览重试、密码本异常记录处理和拖出文件保留。另附[一页式两分钟真机手测清单](https://github.com/smkzw/Mac-Unzip/blob/v3.1.0/ArchiveWorkbench/Distribution/MANUAL_ACCEPTANCE_2MIN.md)。

适用于 macOS 26.0 及以上版本的 Apple 芯片 Mac（arm64）。应用采用 Ad Hoc 签名，未经 Developer ID 签名和 Apple 公证。首次打开请参阅安装盘内的《安装与配置指引》。

## English

- **Password book.** Save a password and label to the local macOS Keychain when unlocking an archive. MacUnzip quietly tries saved passwords when opening encrypted archives or extracting a batch. In Settings → Password Book, check when a password was last used, edit its label or delete it. Revealed passwords hide when the window loses focus.
- **Before extraction.** Open the summary from the status bar to review unsafe paths, nested archives and system files. Clean Extraction skips entries such as `__MACOSX`, `.DS_Store` and `Thumbs.db`. If only one top-level folder remains, smart folder creation avoids wrapping it in another folder.
- **Regression coverage.** Five tests exercise user journeys across the app and engine. This release fixes eight P1 issues found in blind testing, including retries for encrypted previews, malformed password records and file handling during drag export. A [two-minute manual checklist](https://github.com/smkzw/Mac-Unzip/blob/v3.1.0/ArchiveWorkbench/Distribution/MANUAL_ACCEPTANCE_2MIN.md) is available in Chinese.

Requires macOS 26.0 or later on Apple silicon (arm64). The app is signed ad hoc, without Developer ID signing or Apple notarization. See the installation guide on the disk image before first launch.

## 下载校验 / Verify the download

将两个文件保存到同一目录，在该目录执行以下命令。Save both files in the same folder and run this command there.

```sh
shasum -a 256 -c MacUnzip-3.1.0.dmg.sha256
```
