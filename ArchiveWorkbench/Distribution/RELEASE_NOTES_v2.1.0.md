# MacUnzip / Mac 解霸 v2.1.0 (210)

## 中文

- 按 Liquid Glass KV v1.0 重塑主窗口、设置、创建与队列界面，并统一官网和安装盘的视觉与安装说明。
- 修复 ZIP64 大偏移读取、7z 回退与文件名冲突处理、加密压缩包校验结果分类，以及创建、取消、删除与列表刷新状态。
- Quick Look 使用原生库列出支持的 7z/RAR 内容；不支持或需要密码的内容提供降级提示。
- 完善 Apple Developer ID 与 ad-hoc 两种签名校验路径及公证打包流程。**本次 DMG 为 ad-hoc 签名，未经过 Apple 公证**；真实 Developer ID 签名、公证及 Gatekeeper 验收不在本次验证范围。
- 前后端回归涵盖引擎、宿主应用、界面状态、翻译与打包签名策略；具体实测数量与限制见下方。Finder 菜单和 Quick Look 注册后的实际交互未在此次升版中重测。

适用 Apple 芯片（arm64），macOS 26 或以上。将应用拖入「应用程序」；首次被系统拦截时，请按安装盘中的《安装与配置指引》操作。

## English

- Refresh the app, settings, creation and queue interfaces with Liquid Glass KV v1.0, alongside consistent website and installer styling.
- Fix ZIP64 large offsets, 7z fallback and filename collisions, encrypted archive validation classification, and creation/cancellation/deletion/list-refresh state handling.
- List supported 7z/RAR contents through native Quick Look libraries, with fallback messaging for unsupported or password-protected content.
- Improve Developer ID and ad-hoc verification paths and notarization packaging support. **This DMG is ad-hoc signed and is not Apple-notarized.** Real Developer ID signing, notarization and Gatekeeper acceptance were not performed.
- Regression coverage spans the engine, hosted app tests, UI state, localization and packaging signature policy. Installed Finder-menu and Quick Look interaction was not repeated for this version bump.

Requires Apple silicon (arm64) and macOS 26 or later. Drag the app to Applications and follow the bilingual installation guide included in the DMG.

## Validation / 验证

- Archive engine / 压缩引擎：71 tests passed, 0 failures, 0 skipped.
- Hosted application / 宿主应用：53 tests passed, 0 failures.
- Localization / 翻译：246/246 translated, 0 stale.
- Signature policy / 签名策略：6 simulated cases passed; no real notarization submission.

## Downloads / 下载校验

Place both release assets in the same directory / 将两份资产放在同一目录：

```sh
shasum -a 256 -c MacUnzip-2.1.0.dmg.sha256
```

Expected result / 预期结果：`MacUnzip-2.1.0.dmg: OK`.
