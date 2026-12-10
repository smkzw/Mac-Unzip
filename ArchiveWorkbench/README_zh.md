# Mac 解霸工程入口

[项目首页](../README_zh.md)提供下载、格式说明和使用介绍。应用采用 [MIT 许可证](../LICENSE)。

- 先运行一次 `./Scripts/prepare_7zz.sh`：它下载固定版本的 `7zz` 26.03（arm64）并校验摘要。然后在 Xcode 26 或以上版本中打开 [MacUnzip.xcodeproj](MacUnzip.xcodeproj)，选择 **MacUnzip** scheme 开发应用和运行测试。不需要 Homebrew 的任何软件包。
- [ArchiveKit](Packages/ArchiveKit/Package.swift) 是引擎：自带的 ZIP 读取器、macOS 自带的 libarchive，其余交给 7-Zip。只链接系统库。
- [project.yml](project.yml) 是 XcodeGen 工程源。新增源文件或修改它之后，重新生成 Xcode 工程并一并提交。
- 测试、截图、本地构建和分发见[构建指南](Distribution/BUILD_PROFILES.md)、[签名与公证指南](Distribution/SIGNING_RUNBOOK.md)及[第三方许可声明](Distribution/THIRD_PARTY_NOTICES.md)。
- [网站源码](../store/README-zh.md)位于仓库的 `store/` 目录。

[English](README.md)
