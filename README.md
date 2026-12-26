<p align="center">
  <img src="ArchiveWorkbench/Assets/logo-v2.png" alt="MacUnzip icon" width="104" height="104">
</p>

<h1 align="center">MacUnzip</h1>

<p align="center">Browse, preview, extract, and create archives on your Mac.</p>

<p align="center">
  <a href="https://github.com/smkzw/Mac-Unzip/releases"><strong>Download on GitHub</strong></a>
</p>

<p align="center">
  <a href="README_zh.md">简体中文</a> ·
  <a href="ArchiveWorkbench/README_fr.md">Français</a> ·
  <a href="ArchiveWorkbench/README_es.md">Español</a> ·
  <a href="ArchiveWorkbench/README_it.md">Italiano</a> ·
  <a href="ArchiveWorkbench/README_ja.md">日本語</a> ·
  <a href="ArchiveWorkbench/README_ko.md">한국어</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-26%2B-B4530A" alt="macOS 26 or later">
  <img src="https://img.shields.io/badge/Apple%20silicon-arm64-334155" alt="Apple silicon arm64">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-18794E" alt="MIT License"></a>
</p>

![MacUnzip browsing an example archive and previewing an image in light mode](ArchiveWorkbench/Assets/screenshots/app_media_light.png)

## One window, every archive

Press **⌥⌘S** to show or hide the Finder-style sidebar. Browse local folders alongside open archives. Double-click an archive to open a tab or return to its existing tab.

Press **⌃⌘L** to add, change, or remove a password on an eligible single-volume ZIP or 7z. Choose a copy to keep the original. Other supported formats, including RAR and TAR, can be saved as encrypted ZIP or 7z copies when their contents can be safely rebuilt.

Drop archives on the window and each opens in its own tab. Browse them as a list or as a gallery of the pictures and videos inside, move through folders with the path bar, search as you type, and sort by clicking a column header. Select an item to see it in the preview pane with Quick Look, or press Space. Drag items out to the Finder, or extract a selection or the whole archive.

Hold Option while dropping several archives to prepare a batch extraction. Cancel a file conflict to stop just that archive, or use Stop to end the batch. Selecting several parts of a split archive opens it once. ZIP and 7z archives can be changed in place: add, rename, or remove items. A change is written to a copy first and replaces the original only when that copy is sound.

[Welcome screen](ArchiveWorkbench/Assets/screenshots/app_welcome.png) · [Dark mode](ArchiveWorkbench/Assets/screenshots/app_media_dark.png) · [Create an archive](ArchiveWorkbench/Assets/screenshots/creation.png) · [Settings](ArchiveWorkbench/Assets/screenshots/app_settings.png)

The screenshots show fictional example files.

## Create archives

Drag files and folders in and pick a format: ZIP, 7z, TAR, TAR.GZ, TAR.BZ2, or TAR.XZ, with the compression level to go with it. New ZIP and 7z archives use AES-256 for password protection. Older ZipCrypto archives remain readable. The window stays responsive while the archive is written.

## A faster engine

v2.0 replaced the engine. A ZIP is listed from its central directory and extracted in parallel. 7z, RAR, and the other formats go through a bundled 7-Zip 26.03. Eligible listings are cached for faster reopening. Measured on one machine against v1.3.1, engine only ([how, and what did not get faster](ArchiveWorkbench/Distribution/RELEASE_NOTES_v2.0.md)):

| | v1.3.1 | v2.0 |
| --- | --- | --- |
| List a ZIP with 100,000 entries | 228 ms | 16 ms |
| List a 7z with 50,000 entries | 5.32 s | 106 ms |
| Open that 7z again, from the cache | 5.32 s | 7 ms |
| Extract a ZIP with 100,000 small files | 11.9 s | 4.06 s |
| Extract a 1 GB ZIP of 1000 files | 2.79 s | 248 ms |
| Extract an AES-encrypted ZIP | 2.17 s | 126 ms |
| Extract a 7z that contains folders, or a ZIP holding one 512 MB file | failed | works |

## Formats

| Format | Browse and extract | Create |
| --- | --- | --- |
| ZIP | Yes, including AES- and ZipCrypto-encrypted archives | Yes |
| 7z | Yes: solid, encrypted, and split volumes | Yes |
| TAR, TAR.GZ, TAR.BZ2, TAR.XZ, TAR.ZST | Yes | All but TAR.ZST |
| RAR | Yes: RAR 5, including encrypted file names | — |
| DMG, ISO, WIM | Yes | — |
| JAR and other ZIP-based files | Yes | — |
| A lone `.zst` or `.xz` stream | Yes | — |

Each row was tried on a sample archive. CAB, LHA, XAR, cpio, AR, and RAR 4 are read by the same two libraries and are expected to work, but no sample of them is on hand. Creating RAR and TAR.ZST was dropped in v2.0, along with the Homebrew packages and the online engine check that earlier versions needed.

## Install

MacUnzip requires **macOS 26 or later on Apple silicon (arm64)**.

1. Download [MacUnzip-3.4.0.dmg](https://github.com/smkzw/Mac-Unzip/releases/download/v3.4.0/MacUnzip-3.4.0.dmg) and its [SHA-256 checksum](https://github.com/smkzw/Mac-Unzip/releases/download/v3.4.0/MacUnzip-3.4.0.dmg.sha256) from GitHub Releases.
2. Open the DMG: its window is the install and set-up guide itself, in four steps, in Chinese as in every app of this family (the PDF beside the app says each step in English too). Drag **MacUnzip** to **Applications**.
3. The app is signed ad hoc and not notarized. If macOS refuses to open it, click **Done** (not the blue **Move to Trash** button: do not press Return); once you have made sure the download came from this repository, double-click **放行入口** (Open Anyway) in the installer window and choose **Open Anyway** under **System Settings → Privacy & Security**. Once only.

Enable the Finder extension under **System Settings → General → Login Items & Extensions**. Check its status in MacUnzip Settings. For large selections or when the extension is off, use **Finder → Services** to open archives, extract here, or create a ZIP.

[What changed in v3.4.0](ArchiveWorkbench/Distribution/RELEASE_NOTES_v3.4.0.md)

## Build from source

**Xcode 26 or later** is all it takes: no Homebrew packages, and no Swift packages to resolve.

```sh
git clone https://github.com/smkzw/Mac-Unzip.git
cd Mac-Unzip/ArchiveWorkbench
./Scripts/prepare_7zz.sh    # fetches the pinned 7-Zip and checks its SHA-256
open MacUnzip.xcodeproj
```

Select the **MacUnzip** scheme and **My Mac**, then run. [project.yml](ArchiveWorkbench/project.yml) is the XcodeGen source of the checked-in project. Tests, screenshots, packaging, and signing are covered in the [build and distribution guide](ArchiveWorkbench/Distribution/BUILD_PROFILES.md).

## Security and privacy

Everything runs on your Mac. The app contains no network code: nothing is downloaded, looked up, or sent.

An archive is treated as input to be careful with:

- A path that climbs out of the destination (`..`, or an absolute path) is not written where it points. Such entries are listed at the top, as stored.
- A link is made only where its target stays inside what is extracted. Anything else is skipped and reported.
- Extraction stops at a size budget and asks first, so a small archive cannot fill the disk unnoticed.
- A change to an archive is made on a copy. An interrupted change leaves the original as it was.
- A password handed to 7-Zip goes through a pipe, never onto the command line where other processes could read it.
- Files taken from a downloaded archive keep its quarantine mark, so Gatekeeper still checks them.
- The tags, icons, and attributes Finder stores in `__MACOSX` are put back on their files instead of being left behind as junk.

Settings, the list of recent archives, and a cache of archive listings stay on your Mac, the cache under `~/Library/Caches/MacUnzip`. Delete the cache whenever you like; it is rebuilt. The names inside an archive with encrypted file names are never written to it.

## License and feedback

MacUnzip is released under the [MIT License](LICENSE). Third-party components retain their own licenses. [Third-party notices](ArchiveWorkbench/Distribution/THIRD_PARTY_NOTICES.md) · [Source dependency inventory](ArchiveWorkbench/Distribution/SBOM.spdx.json)

Report issues on [GitHub](https://github.com/smkzw/Mac-Unzip/issues). For build and signing documentation, see the [engineering entry point](ArchiveWorkbench/README.md).
