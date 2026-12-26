# MacUnzip / Mac 解霸 v3.3.0 (330)

## 中文

- **Finder 右键与服务**。修复扩展从后台线程响应菜单时的崩溃。沙盒扩展通过 URL 将选择交给所属的 Mac 解霸应用。扩展未启用或选择过大时，可从 Finder「服务」打开压缩包、解压到当前文件夹或快速压缩为 ZIP。设置页可查看扩展状态和最近操作时间。
- **右键菜单与可读性（UX-02 / VIS-01）**。列表、图标、空白区域和批量队列根据当前选择提供操作。浅色和深色下都能辨认禁用按钮、风险标记与辅助文字。列表与图标切换按钮两端向内 2 pt 也可点按。
- **三路独立盲测的终审修复**。4 项 P1 涉及分卷误入新建面板、只留设置窗后恢复主窗、单包冲突取消误停整批，以及退出前等待临时文件清理。5 项 P2 涉及连续快速压缩、最近记录重复、长路径遮挡提示、英文设置标题截断和分段按钮边缘点按。

适用于 Apple 芯片 Mac，需 macOS 26 或更高版本。此版本采用 Ad Hoc 签名，未经 Apple 公证。核对下载来源和下方校验值后，将应用拖入「应用程序」。若首次打开时 macOS 无法验证开发者，请仅在信任此下载的情况下前往「系统设置 → 隐私与安全」选择「仍要打开」。详见安装盘内的《安装与配置指引》。

## English

- **Finder and Services.** Fixed a crash when Finder invoked menu actions on a background thread. The sandboxed extension sends selections to its containing app by URL. If the extension is off or a selection is too large, use Finder’s Services menu (NSServices) to open archives, extract here, or create a ZIP. Settings shows extension status and the last request time.
- **Context menus and contrast (UX-02 / VIS-01).** Menus adapt to the selection in list and icon views, empty space, and the extraction queue. Disabled controls, risk indicators, and secondary text stay legible in light and dark modes. The view switcher responds 2 pt inside either edge.
- **Final fixes from three independent test passes.** Four P1 fixes cover split archive handling, reopening the main window while Settings stays open, cancelling a single conflict without stopping the batch, and waiting for temporary files to clear before quitting. Five P2 fixes cover consecutive Quick ZIP requests, duplicate recents, long destination paths, the English Settings heading, and view switcher edges.

Requires macOS 26 or later on Apple silicon. This build is signed ad hoc and has no Apple notarization. Check the source and checksum, then drag MacUnzip to Applications. If macOS cannot verify the developer on first launch, choose **Open Anyway** under **System Settings → Privacy & Security** only if you trust the download. See the guide on the disk image or [Apple’s instructions](https://support.apple.com/en-us/102445).

## 下载校验 / Verify the download

将两个文件保存到同一目录，在该目录中运行以下命令。Save both files in one folder and run this command there.

```sh
shasum -a 256 -c MacUnzip-3.3.0.dmg.sha256
```
