# MacUnzip / Mac 解霸 v3.0.0 (300)

## 中文

- **浏览压缩包**。主窗口采用 macOS 26 原生统一工具栏，沿用四款应用共用的 Liquid Glass 视觉规范 KV v1.0。四列列表由原生 NSTableView 铺满内容区，各列文字垂直居中（偏移 0 pt），底部 28 pt 路径栏显示当前位置。
- **选择解压位置**。深钴蓝色「解压到…」分体按钮提供常用目的地，增强的 NSOpenPanel 可用于选择其他文件夹。悬浮任务胶囊显示进度，遇到同名文件时可在弹窗中并排比较后再决定如何处理。
- **拖放文件**。整个窗口都可接收拖入的文件。列表和画廊均重写了原生拖出流程，可将选中条目直接拖到 Finder。
- **处理大压缩包**。优化十万级条目的浏览与检索，重构固实 7z 的批量解压流程，减少重复解码。
- **保护文件**。覆盖前再次核对目标文件，降低确认后文件发生变化时误覆盖的风险。改进嵌套压缩包的临时文件管理、加密 7z 编辑保护和 Quick Look 目录预览。

需要 macOS 26.0 或更高版本及 Apple 芯片（arm64）。**本次 DMG 内的应用采用 Ad Hoc 签名，未经 Developer ID 签名和 Apple 公证。** 将应用拖入「应用程序」，首次打开请参阅安装盘内的《安装与配置指引》。

## English

- **Browse archives.** A native macOS 26 unified toolbar follows the Liquid Glass KV v1.0 design shared across four apps. The full-bleed, four-column NSTableView centers text vertically with a 0 pt offset. A 28 pt path bar shows your location at the bottom of the window.
- **Choose where to extract.** The deep cobalt Extract To… split button offers quick destinations and an enhanced NSOpenPanel for choosing another folder. A floating progress capsule tracks the job. When names collide, compare the files side by side before deciding which to keep.
- **Drag and drop.** Drop files anywhere in the window. Rewritten native drag support lets you drag selected entries from either the list or the gallery into Finder.
- **Work with large archives.** Browsing and search have been optimized for archives with 100,000 entries. Batch extraction from solid 7z archives reduces repeated decoding.
- **Protect files.** MacUnzip rechecks overwrite targets immediately before replacing them to reduce the risk of overwriting changes made after confirmation. This release also improves temporary file handling for nested archives, safeguards edits to encrypted 7z archives and corrects Quick Look listings.

Requires macOS 26.0 or later on Apple silicon (arm64). **The app in this DMG is signed ad hoc, without Developer ID signing or Apple notarization.** Drag it to Applications and consult the installer’s bilingual guide before first launch.

## Verify the download / 下载校验

Save both files in the same directory and run the following command there. 请将两个文件放在同一目录，在该目录执行以下命令。

```sh
shasum -a 256 -c MacUnzip-3.0.0.dmg.sha256
```

Expected output / 预期结果 `MacUnzip-3.0.0.dmg: OK`
