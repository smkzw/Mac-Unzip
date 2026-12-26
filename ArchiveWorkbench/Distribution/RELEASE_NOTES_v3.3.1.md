# MacUnzip / Mac 解霸 v3.3.1 (331)

## 中文

- **Finder 右键扩展**。修复已启用却显示「未启用」的问题。设置页在后台用 `pluginkit` 核对当前应用内的扩展路径，区分正在检查、已启用且收到过操作、已启用待首次使用、未启用和其他副本已启用。无法确认时会提示到系统设置核对。
- **启动正确的应用**。构建和打包使用临时目录，退出前自动向 LaunchServices 注销临时副本，避免 macOS 误启动旧构建。
- **顶栏无障碍**。修复列表和图标视图切换按钮的重复朗读，让辅助功能更稳定地定位两个按钮。

适用于 Apple 芯片 Mac，需 macOS 26 或更高版本。此版本采用 Ad Hoc 签名，未经 Apple 公证。请核对来源与校验值，按安装盘内的《安装与配置指引》安装到「应用程序」。

## English

- **Finder extension.** Settings now checks the exact extension path in the background with `pluginkit`, fixing a false “Disabled” message. It distinguishes checking, enabled with a recent action, enabled before first use, disabled, and enabled in another copy. If the result is uncertain, Settings directs you to System Settings.
- **App launch.** Builds and packaging use temporary directories and unregister temporary copies from LaunchServices before cleanup to prevent macOS from opening an old build.
- **Toolbar accessibility.** The list and icon view buttons have distinct, stable accessibility targets. Screen readers no longer repeat their labels.

Requires macOS 26 or later on Apple silicon. This build is signed ad hoc and has no Apple notarization. Verify the source and checksum, then follow the guide on the disk image to install MacUnzip in Applications.

## 下载校验 / Verify the download

将两个文件保存到同一目录后运行以下命令。Save both files in one folder and run this command there.

```sh
shasum -a 256 -c MacUnzip-3.3.1.dmg.sha256
```
