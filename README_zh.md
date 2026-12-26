<p align="center">
  <img src="ArchiveWorkbench/Assets/logo-v2.png" alt="Mac 解霸图标" width="104" height="104">
</p>

<h1 align="center">Mac 解霸</h1>

<p align="center">在 macOS 上浏览、预览、解压和创建压缩包。</p>

<p align="center">
  <a href="https://github.com/smkzw/Mac-Unzip/releases"><strong>前往 GitHub 下载</strong></a>
</p>

<p align="center">
  <a href="README.md">English</a> ·
  <a href="ArchiveWorkbench/README_fr.md">Français</a> ·
  <a href="ArchiveWorkbench/README_es.md">Español</a> ·
  <a href="ArchiveWorkbench/README_it.md">Italiano</a> ·
  <a href="ArchiveWorkbench/README_ja.md">日本語</a> ·
  <a href="ArchiveWorkbench/README_ko.md">한국어</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-26%2B-B4530A" alt="macOS 26 或以上">
  <img src="https://img.shields.io/badge/Apple%20silicon-arm64-334155" alt="Apple 芯片 arm64">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-18794E" alt="MIT 许可证"></a>
</p>

![Mac 解霸浅色界面，在示例压缩包内预览图片](ArchiveWorkbench/Assets/screenshots/app_media_light.png)

## 一个窗口，打开所有压缩包

按 **⌥⌘S** 展开或收起 Finder 式侧栏。浏览本地目录时，已打开的压缩包会保留在原标签。双击压缩包可新开标签或切回已有标签。

按 **⌃⌘L** 为符合条件的单卷 ZIP 或 7z 设置、修改或移除密码。想保留原件时可另存副本。RAR、TAR 等其他支持读取的格式，在内容可安全重建时可另存为加密 ZIP 或 7z。

把压缩包拖到窗口里，每个各占一个标签页。可以用列表浏览，也可以用画廊查看里面的图片和视频；用路径栏进出文件夹，边输入边搜索，点一下表头就能排序。选中一个项目，右侧面板会用快速预览显示它，按空格键也可以。项目可以拖到 Finder，也可以解压选中的项目或整个压缩包。

按住 Option 拖入多个压缩包即可准备批量解压。遇到同名文件时，点「取消」只取消当前包，点队列的「停止」才会停止整批任务。同一压缩包的多个分卷只打开一次。ZIP 和 7z 可以直接修改：添加、重新命名、移除项目。修改先在副本上完成，副本核对无误后才替换原文件。

[欢迎页](ArchiveWorkbench/Assets/screenshots/app_welcome.png) · [深色模式](ArchiveWorkbench/Assets/screenshots/app_media_dark.png) · [创建压缩包](ArchiveWorkbench/Assets/screenshots/creation.png) · [设置](ArchiveWorkbench/Assets/screenshots/app_settings.png)

截图中的文件均为虚构示例。

## 创建压缩包

把文件和文件夹拖进来，选一种格式：ZIP、7z、TAR、TAR.GZ、TAR.BZ2 或 TAR.XZ，压缩级别随意。新建 ZIP 和 7z 使用 AES-256 加密，仍可读取旧式 ZipCrypto 压缩包。写压缩包的过程中窗口不会卡住。

## 更快的引擎

v2.0 重写了引擎。ZIP 只读中央目录就能列出，解压时并行进行。7z、RAR 和其他格式交给随应用附带的 7-Zip 26.03。符合条件的目录清单会缓存，方便再次打开。以下是在同一台机器上只对引擎计时、与 v1.3.1 对比的结果（[怎么测的，以及没有变快的地方](ArchiveWorkbench/Distribution/RELEASE_NOTES_v2.0.md)）：

| | v1.3.1 | v2.0 |
| --- | --- | --- |
| 列出 10 万项的 ZIP | 228 ms | 16 ms |
| 列出 5 万项的 7z | 5.32 s | 106 ms |
| 再次打开这个 7z（读缓存） | 5.32 s | 7 ms |
| 解压含 10 万个小文件的 ZIP | 11.9 s | 4.06 s |
| 解压 1 GB、1000 个文件的 ZIP | 2.79 s | 248 ms |
| 解压 AES 加密的 ZIP | 2.17 s | 126 ms |
| 解压带文件夹的 7z，或含单个 512 MB 文件的 ZIP | 失败 | 可以 |

## 支持的格式

| 格式 | 浏览与解压 | 创建 |
| --- | --- | --- |
| ZIP | 支持，包括 AES 和 ZipCrypto 加密压缩包 | 支持 |
| 7z | 支持：固实压缩、加密、分卷 | 支持 |
| TAR、TAR.GZ、TAR.BZ2、TAR.XZ、TAR.ZST | 支持 | 除 TAR.ZST 外都支持 |
| RAR | 支持：RAR 5，包括加密文件名的压缩包 | — |
| DMG、ISO、WIM | 支持 | — |
| JAR 及其他基于 ZIP 的文件 | 支持 | — |
| 单独的 `.zst` 或 `.xz` 流 | 支持 | — |

表中每一行都用样例压缩包试过。CAB、LHA、XAR、cpio、AR 和 RAR 4 由同样的两个库读取，预期可用，但手头没有样例。v2.0 去掉了创建 RAR 和 TAR.ZST 的功能，也去掉了旧版本需要的 Homebrew 软件包和联网引擎检查。

## 安装

需要搭载 **Apple 芯片（arm64）**、运行 **macOS 26 或以上版本**的 Mac。

1. 从 GitHub Releases 下载 [MacUnzip-3.4.0.dmg](https://github.com/smkzw/Mac-Unzip/releases/download/v3.4.0/MacUnzip-3.4.0.dmg) 和 [SHA-256 校验文件](https://github.com/smkzw/Mac-Unzip/releases/download/v3.4.0/MacUnzip-3.4.0.dmg.sha256)。
2. 打开 DMG：窗口里就是分四步的安装与配置指引，和同一作者的其他 App 是同一套安装窗口；旁边的《安装与配置指引》有中英文的详细步骤。将 **Mac 解霸**拖入 **应用程序**。
3. 此版本采用 ad-hoc 签名，未经过 Apple 公证。macOS 拦截时点「完成」（不要点蓝色的「移到废纸篓」，也别直接按回车），确认下载来源是本仓库，再双击安装窗口里的「放行入口」，在「系统设置 → 隐私与安全」选择「仍要打开」。只需一次。

在「系统设置 → 通用 → 登录项与扩展」启用 Finder 扩展后，可在 Mac 解霸设置页查看状态。扩展未启用或选中文件过多时，可从 Finder 的「服务」菜单打开压缩包、解压到当前文件夹或快速压缩为 ZIP。

[查看 v3.4.0 更新说明](ArchiveWorkbench/Distribution/RELEASE_NOTES_v3.4.0.md)

## 从源码构建

只需要 **Xcode 26 或以上版本**：不用装 Homebrew 软件包，也没有 Swift 包需要解析。

```sh
git clone https://github.com/smkzw/Mac-Unzip.git
cd Mac-Unzip/ArchiveWorkbench
./Scripts/prepare_7zz.sh    # 下载固定版本的 7-Zip 并校验 SHA-256
open MacUnzip.xcodeproj
```

在 Xcode 中选择 **MacUnzip** scheme 和 **My Mac**，然后运行。[project.yml](ArchiveWorkbench/project.yml) 是仓库中 Xcode 工程的 XcodeGen 源文件。测试、截图、打包和签名见[构建与分发指南](ArchiveWorkbench/Distribution/BUILD_PROFILES.md)。

## 安全与隐私

所有处理都在你的 Mac 上完成。应用里没有任何网络代码：不下载、不查询、不上传。

压缩包被当作需要小心的输入：

- 试图越出目标文件夹的路径（`..` 或绝对路径）不会被写到它指向的位置。这类项目列在最上方，按原样显示。
- 只有目标仍在解压内容之内时才会创建链接，其余的会跳过并报告。
- 解压有大小上限，超过时会先询问，小压缩包无法悄悄塞满磁盘。
- 对压缩包的修改在副本上进行，中途中断时原文件保持原样。
- 交给 7-Zip 的密码通过管道传递，不会出现在其他进程能读到的命令行里。
- 从下载的压缩包里取出的文件保留隔离标记，Gatekeeper 仍会检查它们。
- Finder 存在 `__MACOSX` 里的标签、图标和属性会写回到对应的文件上，不会留下垃圾文件。

设置、最近打开记录和压缩包目录的缓存都保存在本机，缓存位于 `~/Library/Caches/MacUnzip`。随时可以删除，它会自动重建。文件名经过加密的压缩包，其中的文件名从不写入缓存。

## 许可与反馈

Mac 解霸采用 [MIT 许可证](LICENSE)，第三方组件适用各自的许可证。 [第三方许可声明](ArchiveWorkbench/Distribution/THIRD_PARTY_NOTICES.md) · [源码依赖清单](ArchiveWorkbench/Distribution/SBOM.spdx.json)

欢迎在 [GitHub](https://github.com/smkzw/Mac-Unzip/issues) 提交问题。构建与签名文档见[工程入口](ArchiveWorkbench/README_zh.md)。
