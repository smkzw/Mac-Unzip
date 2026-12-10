# MacUnzip engineering guide

See the [project homepage](../README.md) for downloads, format support, and usage. The application is distributed under the [MIT License](../LICENSE).

- Run `./Scripts/prepare_7zz.sh` once: it fetches the pinned `7zz` 26.03 (arm64) and checks its digest. Then open [MacUnzip.xcodeproj](MacUnzip.xcodeproj) in Xcode 26 or later and select the **MacUnzip** scheme for the app and its tests. Nothing from Homebrew is needed.
- [ArchiveKit](Packages/ArchiveKit/Package.swift) is the engine: its own ZIP reader, the libarchive that comes with macOS, and 7-Zip for the rest. It links system libraries only.
- [project.yml](project.yml) is the XcodeGen source. After adding a source file or changing it, regenerate and commit the checked-in project.
- [Build profiles](Distribution/BUILD_PROFILES.md) cover tests, screenshots, local builds and direct distribution. See also the [signing runbook](Distribution/SIGNING_RUNBOOK.md) and [third-party notices](Distribution/THIRD_PARTY_NOTICES.md).
- The [website source](../store/README-zh.md) lives in the repository's `store/` directory.

[简体中文](README_zh.md)
