# MacUnzip / Mac 解霸 v3.4.0 (340)

## 中文

- **给已有压缩包设置、修改或移除密码。** 按 `⌃⌘L` 打开密码选项。符合条件的单卷 ZIP 和 7z 默认在完整校验后原子替换原件，也可另存副本。RAR、TAR 等格式以及分卷、嵌套或只读包，在内容可安全重建时可另存为加密 ZIP 或 7z，保留原件。ZIP 加密写入仅使用 AES-256，仍可读取旧式 ZipCrypto。7z 新设密码默认隐藏文件名。
- **在同一窗口浏览本地目录。** 按 `⌥⌘S` 收起或展开全高 Liquid Glass 侧栏。通过 Finder 式收藏夹、磁盘和目录树定位文件夹，筛选压缩包或直接压缩、解压。
- **独立标签栏默认常显，高 30 pt。** 从压缩包切到本地目录时保留原标签。双击压缩包会新开标签，已打开的包则直接激活。用 `⌘T` 新建标签，`⌘W` 关闭，`⇧⌘[` 和 `⇧⌘]` 前后切换，`⌘1–8` 按序选择，`⌘9` 跳到最后一个。单标签时可用 `⇧⌘T` 切换标签栏显隐。
- **验证。** 两轮独立盲测发现的问题已修复并复测，包括取消验证、源文件被替换、仅目录头加密的 7z 和侧栏快捷键。371 项自动化测试通过。

适用于 Apple 芯片 Mac，需 macOS 26 或以上版本。**本版采用 Ad Hoc 签名，未经 Apple 公证。** 核对下载来源和下方校验值后，将应用拖入「应用程序」。若首次打开被拦截，点「完成」，确认信任该下载后到「系统设置 → 隐私与安全」选择「仍要打开」。

## English

- **Add, change, or remove an archive password** with `⌃⌘L`. Eligible single-volume ZIP and 7z archives are fully verified before atomic replacement by default. You can also save a copy. Other formats such as RAR and TAR, split archives, nested archives, and read-only sources can be saved as encrypted ZIP or 7z copies when the contents can be safely rebuilt. New ZIP encryption uses AES-256 only. ZipCrypto remains readable. Setting a 7z password hides file names by default.
- **Browse local folders** with a full-height Liquid Glass sidebar. Press `⌥⌘S` to toggle it. Use Finder-style favorites, volumes, and the folder tree to find files, filter archives, compress, or extract.
- **Keep folders and archives in separate tabs.** The 30 pt tab bar is visible by default. Browsing a folder keeps the archive tab open. Double-click an archive to open a tab or activate its existing tab. Use `⌘T` to open a tab, `⌘W` to close it, `⇧⌘[` and `⇧⌘]` to move between tabs, `⌘1–8` to select by position, and `⌘9` for the last tab. With one tab, `⇧⌘T` toggles the bar.
- **Validation.** Issues found in two independent test rounds were fixed and retested, including cancellation, source replacement, header-only encrypted 7z files, and the sidebar shortcut. All 371 automated tests passed.

Requires macOS 26 or later on Apple silicon. **This release is signed ad hoc and has no Apple notarization.** Verify the source and checksum, then drag the app to Applications. If macOS blocks the first launch, click Done. Only if you trust the download, choose Open Anyway in System Settings → Privacy & Security.

## 下载校验 / Verify the download

将两个文件放在同一目录后运行以下命令。Save both files in one folder and run this command there.

```sh
shasum -a 256 -c MacUnzip-3.4.0.dmg.sha256
```
