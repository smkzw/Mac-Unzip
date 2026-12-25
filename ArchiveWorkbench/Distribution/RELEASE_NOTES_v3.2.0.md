# MacUnzip / Mac 解霸 v3.2.0 (320)

## 中文

- **解压按钮与外观**。康哲 KV v1.1 的分体式「解压到…」按钮采用亮琥珀渐变和深墨色文字，左侧留出 14 pt 间距，悬停和聚焦时边框贴合胶囊轮廓。按 GEOM-01 统一控件高度，工具栏为 30 pt，表单和对话框为 34 pt。浅色、深色和跟随系统可即时切换，设置窗口和原生面板同步更新。
- **像在 Finder 中一样浏览**。图标视图与列表显示相同的文件和文件夹，切换时保留搜索和选中项。整个分段胶囊都可点击，包括两端边缘。
- **按需查看详情**。默认不显示 .DS_Store、__MACOSX 等系统隐藏文件，精简底栏信息。遇到高危路径时，点「风险」即可查看弹窗提示。检查器合并重复信息，按 Esc 或点关闭按钮即可收起。「校验完整性」移至「更多」菜单。
- **解锁与解压**。密码锁屏完整遮住检查器。重新读取压缩包后，解压仍限于原选集，无法准确匹配时停止操作。互相冲突的任务不能同时执行。

适用于搭载 Apple 芯片的 Mac（arm64），需 macOS 26.0 或更高版本。本版采用 Ad Hoc 签名，未经 Developer ID 签名及 Apple 公证。首次打开请参阅安装盘内的《安装与配置指引》。

## English

- **Extract controls and appearance.** The KV v1.1 split Extract To button pairs a bright amber gradient with dark ink text and 14 pt of space on the left. Hover and focus outlines follow the capsule. GEOM-01 aligns toolbar controls at 30 pt and form and dialog controls at 34 pt. Light, Dark and System changes apply immediately across the app, including Settings and native panels.
- **Finder-style browsing.** Icon and list views show the same files and folders. Switching preserves your search and selection. The entire view switcher responds to clicks, right out to its rounded edges.
- **Details on demand.** System files are hidden by default. Click the risk badge in the simplified status bar to review high-risk paths in a popover. The inspector removes duplicate information and closes with Esc or its close button. Verify Archive… now lives in the More menu.
- **Unlocking and extraction.** The password screen fully covers the inspector. After a reload, extraction stays within the original selection and stops if entries cannot be matched exactly. Conflicting operations cannot run simultaneously.

Requires macOS 26.0 or later on Apple silicon (arm64). This build is signed ad hoc, without Developer ID signing or Apple notarization. See the installation guide on the disk image before first launch.

## 下载校验 / Verify the download

将两个文件保存到同一目录后执行以下命令。Save both files in the same folder and run the following command there.

```sh
shasum -a 256 -c MacUnzip-3.2.0.dmg.sha256
```
