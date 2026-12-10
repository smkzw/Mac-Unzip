# Build and distribution profiles

MacUnzip targets macOS 26 or later on Apple silicon (arm64). It needs Xcode 26
or later with its Swift 6.2 toolchain and nothing else: the engine links the
libarchive that comes with macOS, and the only other component is the pinned
7-Zip binary the script below fetches. The commands run from `ArchiveWorkbench/`.

## Local development

Fetch and verify the pinned `7zz` (it is not kept in the repository), then open
the checked-in project.

```sh
./Scripts/prepare_7zz.sh
open MacUnzip.xcodeproj
```

Select the **MacUnzip** scheme and **My Mac** in Xcode. The project has no
external Swift packages to resolve. [project.yml](../project.yml) is the
XcodeGen source of the checked-in project: after changing it, or after adding a
source file, regenerate and commit the result.

```sh
xcodegen generate
git diff -- MacUnzip.xcodeproj/project.pbxproj
```

### Tests

The engine's tests run with SwiftPM and need to be told where `7zz` is; the
ones that use it skip themselves otherwise. The app's tests run inside the app
and work on real archives, in whatever language the system is in: what the app
is expected to say is looked up with the app's own `L(…)`, so they pass on an
English runner and on a Chinese Mac alike.

```sh
cd Packages/ArchiveKit
MACUNZIP_7ZZ="$(pwd)/../../App/Binaries/7zz" swift test
cd ../..
xcodebuild -project MacUnzip.xcodeproj -scheme MacUnzip -destination 'platform=macOS' \
  -only-testing:MacUnzipTests -test-timeouts-enabled YES \
  -default-test-execution-time-allowance 90 -maximum-test-execution-time-allowance 180 test
```

The interface is written in Chinese and translated in
[Localizable.xcstrings](../App/Resources/Localizable.xcstrings). After adding
or changing a string, add its English translation there and check that nothing
is left out:

```sh
python3 Scripts/check_strings.py
```

The file types the app and its extensions name are held by the app's tests
(`AppTests/FileTypeTests.swift`). A type identifier that nobody declares
matches nothing, and Finder offers the app for a file only through a type the
app names: every identifier has to exist, and every extension the engine names
has to lead to one of them. A type that only another installed app declares
passes on a developer's Mac and fails on the build server, which has none.
When the engine learns an extension, add it to `Naming.fileExtensions` and to
`CFBundleDocumentTypes` in `App/Resources/Info.plist`; a type the system does
not declare goes in `UTExportedTypeDeclarations` there.

The system runs an app extension only once it has been enabled in System
Settings. What the Quick Look page looks like can be checked without that: the
script loads the built extension into its own process and has it prepare a
page for an archive, printing the page's text and saving a picture of it.

```sh
swift Scripts/render_quicklook.swift build/DebugDD/Build/Products/Debug/MacUnzip.app sample.zip page.png
swift Scripts/render_quicklook.swift build/DebugDD/Build/Products/Debug/MacUnzip.app sample.zip page.png -- -AppleLanguages "(zh-Hans)"
```

### The look

The app is one of a family (MedDRA Browser, WHO Drug) that share one look: a
paper background, white surfaces on it, one warm gray for text, and a single
amber accent. The values are the family's design tokens, kept in the reference
app's stylesheet. [make_theme.py](../Scripts/make_theme.py) reads its two
`:root` blocks and writes them into the asset catalog as colour sets with a
light and a dark look; after the tokens move, run it again and commit what it
wrote:

```sh
python3 Scripts/make_theme.py /path/to/frontend/src/styles.css
```

The interface names colours by meaning through `Theme`
([Theme.swift](../App/Sources/Theme.swift)) and writes no value of its own.
Its parts are the family's too, each with the measures of the reference app's
stylesheet, and they are the ones in that file:

- The window has the system's title bar and, under it, one bar (`Bar`, 52
  high, the surface with a line under it): the brand at its left, what the
  window does at its right. There is no toolbar of the system's.
- On the paper, white cards edged with a line and no shade under them
  (`card()`). A list is not one of them: the family's lists are on the second
  surface. In AppKit (`ListCard`) the list is that surface in a card edged with
  a line, its headings written over it on the paper, a line under each row but
  the last. A row under the pointer, and a chosen row, are the surface; the
  chosen ones carry the accent for a bookmark at their left and nothing more.
- A panel at the side (`InspectorPane`) is a panel (`pane()`), not a card: the
  surface, edged with a line, with the family's faint shade under it, from the
  bar to the bottom of the window, a gap of the paper between it and the list.
  The list runs to the bottom of the window as well.
- One way of saying "selected" for each kind of thing. A segment of a control
  (`Segmented`) is the surface on a track of the second paper; a row carries
  the accent; a chip, or an icon button that stays on (`IconButtonStyle(on:)`),
  takes the accent on its soft ground. The button that shows the panel at the
  side is one of those, not a third segment of the view's control.
- Buttons 30 high with corners of 8 (`PrimaryButtonStyle`,
  `SecondaryButtonStyle`, `IconButtonStyle`). The main one has a hairline of
  light along its top edge and nowhere else, and the accent's shade under it; a
  field, a drop-down and a tick box of the family's (`FamilyField`, `DropDown`,
  `CheckboxStyle`) rather than the system's, which are drawn in the system's
  greys.
- A screen's headings are in the serif, at the stylesheet's three sizes: the
  greeting a screen opens with and the name of the settings screen
  (`Theme.hero`, 22), the name of the one thing a panel is about
  (`Theme.detailTitle`, 21), a screen with nothing to show (`Theme.display`,
  24). A card's heading is 14 (`Theme.cardTitle`), a dialog's 15
  (`Theme.title`).

Where a summary of the design and the stylesheet disagree, the stylesheet is
followed. The tests hold the colours to the family's values
([ThemeTests.swift](../AppTests/ThemeTests.swift)).

The icon is drawn by [generate_app_icons.py](../Scripts/generate_app_icons.py)
on the accent's gradient, its body on 824 of 1024 from the centre as the
system's own icons have theirs.

### Screenshots

The home page's screenshots are captured from a Debug build of the app with
fictional files. The script opens the app in the background, saves the app's
preferences and clears them so the capture starts as on a first launch, and puts
them back afterwards. It drives the app through what assistive technology sees
of it: a button is found by the sentence it says when asked or by the symbol it
shows, never by its place. The files in the pictures are made up there and say
nothing that could be read as the app's own colours. The terminal running it
needs Accessibility and Screen Recording permission.

```sh
xcodebuild -project MacUnzip.xcodeproj -scheme MacUnzip -derivedDataPath build/dd build
swift Scripts/capture_screenshots.swift light
swift Scripts/capture_screenshots.swift dark
```

### Benchmarks

The numbers in the release notes come from [bench.sh](../Scripts/bench.sh). It
makes the corpus once with [bench_corpus.py](../Scripts/bench_corpus.py), which
needs `python3` and about 2.3 GB under `build/bench/corpus`, then runs the
engine's `archivekit-bench` over it and prints the median of each operation per
archive. The v1.3.1 column was measured with the harness of that version's
branch on the same corpus.

```sh
./Scripts/bench.sh 3
```

## Direct distribution

The [packaging script](../Scripts/package_release.sh) builds the app, checks it,
and makes the DMG and its checksum: `build/MacUnzip-<version>.dmg` and
`.sha256`. The version comes from [project.yml](../project.yml). The script runs
[prepare_7zz.sh](../Scripts/prepare_7zz.sh) first, so the app carries the
verified `7zz` and its notices. With `--skip-sign` the app is signed ad hoc.

```sh
./Scripts/package_release.sh --skip-sign
```

The checks it makes: the app is arm64, its signature verifies, it links only
system libraries (`/usr/lib/libarchive.2.dylib` among them) and carries no
dylib of its own, both app extensions are in the sandbox, the bundled `7zz`
has the pinned digest and runs, and the DMG holds the window, the guide, the
way in and the app.

The DMG is the family's installer, the one MedDRA Browser and WHO Drug ship
with: it opens on a window that is the guide itself, in four steps. Drag the
app into Applications; at the first launch, when macOS stops it, click 完成,
not 移到废纸篓; double-click 放行入口, which opens System Settings at Privacy &
Security, and click 仍要打开; then turn on the extensions. The whole of it,
with the system's dialogs drawn rather than photographed and the steps once
more in English, is in 安装与配置指引.pdf beside the app.

[make_dmg.py](../Scripts/make_dmg.py) makes the image from the two pages in
[Scripts/dmg](../Scripts/dmg): the family's template, with the wording of this
app. Headless Google Chrome or Microsoft Edge renders them, so the machine
that packages needs one of the two in Applications. Nothing else is
installed: the script writes the window's layout itself and reads the image
back before it returns. The folder that holds the picture is given a place
outside the window, because a Mac set to show hidden files lists it. After
changing the wording, open the DMG and read its window in Finder: nothing of
the picture may sit under an icon or its name.

For a Developer ID release, set `MACUNZIP_SIGNING_IDENTITY` and
`MACUNZIP_TEAM_ID` and follow the [signing and notarization
runbook](SIGNING_RUNBOOK.md). With `MACUNZIP_NOTARY_PROFILE` set to a keychain
profile `notarytool` already knows, `--notarize` has the DMG notarized and
stapled, and leaves the way past Gatekeeper out of the guide. That option has
not been run yet: the machine that packages has no Developer ID certificate.
Check the staged app on a clean macOS installation before publishing,
including the Finder and Quick Look extensions.

## Publishing

[publish_release.sh](../Scripts/publish_release.sh) checks that the DMG, its
checksum and `Distribution/RELEASE_NOTES_v<version>.md` are there and agree,
that nothing is left uncommitted, and that the tag is free. It only prints what
it would do until it is given `--yes`.

```sh
./Scripts/publish_release.sh --version 2.0           # dry run
./Scripts/publish_release.sh --version 2.0 --yes     # pushes and creates the release
```

The DMG holds the app, the guide and 放行入口 (left out of a notarized build,
which has nothing to let through), and a link to Applications. The
[application license](LICENSE.md) and the [third-party
notices](THIRD_PARTY_NOTICES.md) travel inside the app, in
`Contents/Resources`, so every copy of it carries them.
The repository [SPDX inventory](SBOM.spdx.json) lists what goes into a release.

## GitHub Actions

The [workflow](../../.github/workflows/build.yml) has two jobs. The first runs
the engine's tests and fails if one was skipped. The second checks that the
checked-in project lists every source file, builds the app, runs its tests, and
verifies that the build links only system libraries and carries the pinned
`7zz`; it uploads the app as an artifact. Signing, notarization and the DMG are
the release steps above.
