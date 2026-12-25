# Signing & Notarization Runbook

> **WARNING: This is a reference document only. DO NOT execute any of these
> steps until the user explicitly authorizes signing and notarization.**
>
> 未经用户明确命令，不实际 notarize、upload、push 或 deploy。

---

## Prerequisites

- [ ] Apple Developer Program membership (active)
- [ ] Developer ID Application certificate installed in Keychain
- [ ] Xcode 26 with the Swift 6.2 toolchain and command-line tools
- [ ] `xcrun notarytool` configured with App Store Connect API key or Apple ID
- [ ] MacUnzip builds successfully in Release configuration
- [ ] All tests pass
- [ ] Bundled 7zz and release license notices have been verified

---

## The short way

With the certificate in the keychain and a profile that `notarytool` knows,
one command does Steps 2 to 10 of this document, in the order they need:

```bash
export MACUNZIP_SIGNING_IDENTITY="Developer ID Application: Your Name (TEAM_ID)"
export MACUNZIP_TEAM_ID="TEAM_ID"
export MACUNZIP_NOTARY_PROFILE="AC_NOTARY_PROFILE"
./Scripts/package_release.sh --notarize
```

It builds the signed archive, makes the DMG, has the DMG notarized, staples
the ticket to it, checks that Gatekeeper accepts it, and only then takes the
checksum, since stapling changes the file. The guide in the DMG leaves out the
two steps about Gatekeeper and ships no 放行入口, because there is nothing
to let through.

**This command has not been run yet.** As of 2026-12-10 no machine that
packages has a Developer ID certificate; only its refusals (unsigned build,
missing or unusable profile) have been exercised. The first real run needs
someone watching it, and the steps below are what to compare against.

---

## Step 1: Verify Certificate

```bash
# List available signing identities
security find-identity -v -p codesigning

# Expected output includes:
#   1) ABCDEF1234... "Developer ID Application: Your Name (TEAM_ID)"
```

Note the identity string for use in subsequent steps.

---

## Step 2: Build Release Archive

```bash
cd /path/to/ArchiveWorkbench

# Regenerate the Xcode project from project.yml (required if MacUnzip.xcodeproj is absent)
xcodegen generate

xcodebuild archive \
  -project MacUnzip.xcodeproj \
  -scheme MacUnzip \
  -configuration Release \
  -archivePath build/MacUnzip.xcarchive \
  -destination "generic/platform=macOS" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="Developer ID Application: Your Name (TEAM_ID)" \
  DEVELOPMENT_TEAM=TEAM_ID \
  ENABLE_HARDENED_RUNTIME=YES
```

---

## Step 3: Verify Hardened Runtime

Hardened runtime is already enabled in `Config/Base.xcconfig`:
```
ENABLE_HARDENED_RUNTIME = YES
```

Verify after build:
```bash
codesign -dvvv build/MacUnzip.xcarchive/Products/Applications/MacUnzip.app 2>&1 | grep -i "runtime"
# Expected: flags=0x10000(runtime)
```

---

## Step 4: Entitlements

MacUnzip itself declares no entitlements: it runs with the hardened runtime as it is. Its two extensions carry one, `com.apple.security.app-sandbox`, from the `.entitlements` file beside their sources: macOS silently ignores an app extension that does not run in the sandbox, so the Finder menu and Quick Look depend on it. Inspect the signed bundle and confirm both.

```bash
APP_PATH="build/MacUnzip.xcarchive/Products/Applications/MacUnzip.app"
codesign -d --entitlements - "$APP_PATH"                                      # nothing
codesign -d --entitlements - "$APP_PATH/Contents/PlugIns/MacUnzipFinderExtension.appex"   # app-sandbox
codesign -d --entitlements - "$APP_PATH/Contents/PlugIns/MacUnzipQLExtension.appex"       # app-sandbox
```

---

## Step 5: Sign Nested Code

If re-signing an archive, sign each plug-in and the bundled executable before signing the main app: the Quick Look extension, the Finder extension, and `Contents/Resources/Binaries/7zz`. The app starts `7zz` as its own process, so an unsigned copy fails notarization. Confirm that all three are signed.

Sign the main app last, with a secure timestamp.

```bash
IDENTITY="Developer ID Application: Your Name (TEAM_ID)"
codesign --force --timestamp --options runtime --entitlements FinderExtension/FinderExtension.entitlements \
  --sign "$IDENTITY" "$APP_PATH/Contents/PlugIns/MacUnzipFinderExtension.appex"
codesign --force --timestamp --options runtime --entitlements QLExtension/QLExtension.entitlements \
  --sign "$IDENTITY" "$APP_PATH/Contents/PlugIns/MacUnzipQLExtension.appex"
codesign --force --timestamp --options runtime --sign "$IDENTITY" "$APP_PATH/Contents/Resources/Binaries/7zz"
codesign --force --timestamp --options runtime --sign "$IDENTITY" "$APP_PATH"
```

An extension signed without its `.entitlements` file is ignored by the system, without a word.

---

## Step 6: Verify Signature

```bash
codesign --verify --deep --strict --verbose=2 "$APP_PATH"
# Expected: valid on disk, satisfies its Designated Requirement
```

---

## Step 7: Create DMG

Use the staging layout in [the packaging script](../Scripts/package_release.sh), including the MIT license, third-party notices, and Applications link. In the remaining examples, set `DMG` to the versioned release artifact.

```bash
DMG="build/MacUnzip-VERSION.dmg"
```

---

## Step 8: Notarize

```bash
# Submit for notarization (DO NOT RUN without explicit authorization)
xcrun notarytool submit "$DMG" \
  --keychain-profile "AC_NOTARY_PROFILE" \
  --wait

# Alternative: using App Store Connect API key
xcrun notarytool submit "$DMG" \
  --key ~/private_keys/AuthKey_KEYID.p8 \
  --key-id KEYID \
  --issuer ISSUER_ID \
  --wait
```

### Setting up notarytool credentials (one-time)

```bash
xcrun notarytool store-credentials "AC_NOTARY_PROFILE" \
  --apple-id "your@email.com" \
  --team-id "TEAM_ID" \
  --password "app-specific-password"
```

### Check notarization status

```bash
xcrun notarytool info SUBMISSION_ID \
  --keychain-profile "AC_NOTARY_PROFILE"
```

### View notarization log (if issues)

```bash
xcrun notarytool log SUBMISSION_ID \
  --keychain-profile "AC_NOTARY_PROFILE"
```

---

## Step 9: Staple

After notarization succeeds:

```bash
xcrun stapler staple "$DMG"

# Verify stapling
xcrun stapler validate "$DMG"
# Expected: The validate action worked!
```

---

## Step 10: Final Verification

```bash
# Verify and mount the DMG
spctl --assess --type open --context context:primary-signature --verbose "$DMG"
shasum -a 256 "$DMG"

# Use the volume path printed by hdiutil to check the enclosed app.
hdiutil attach "$DMG" -readonly
# Set VOLUME to the mount path reported above.
VOLUME="/Volumes/MacUnzip VERSION"
spctl --assess --type execute --verbose "$VOLUME/MacUnzip.app"
open "$VOLUME/MacUnzip.app"
# Quit the app before detaching.
hdiutil detach "$VOLUME"
```

---

## Troubleshooting

| Issue | Solution |
|-------|----------|
| "The signature does not include a secure timestamp" | Use `--timestamp` for Developer ID signing |
| "The binary is not signed" | Check CODE_SIGN_IDENTITY in build settings |
| Notarization fails: "The signature of the binary is invalid" | Re-sign with hardened runtime |
| Notarization fails: unsigned nested code | Sign both .appex plug-ins and the bundled 7zz before the main app |
| "The staple and validate action failed" | Wait a few minutes after notarization completes |

---

## References

- [Apple: Notarizing macOS Software](https://developer.apple.com/documentation/security/notarizing_macos_software_before_distribution)
- [Apple: Hardened Runtime](https://developer.apple.com/documentation/security/hardened_runtime)
- [Apple: Developer ID](https://developer.apple.com/developer-id/)

## Phase 3A: bundled 7zz trust modes

Before signing, `package_release.sh` verifies both the staged upstream arm64 binary
and its bundled copy against the pinned SHA-256. Developer ID packaging then signs
7zz with `--options runtime --timestamp` and reseals the main app. Post-sign checks
require a valid helper signature, Hardened Runtime, and the same nonempty Team ID
as the app and the requested team. The re-signed helper is deliberately not compared
with the upstream whole-file hash: signing changes those bytes.

At runtime, a valid Apple Developer ID signature on the main bundle selects signature
validation for the helper using Security.framework. An ad-hoc or unsigned host keeps
the pinned whole-file hash requirement. No certificate, private key, or notary profile
is stored in this repository. Local tests cover pinned acceptance/tampering and mock
release policy; actual Developer ID signing and notarization require the authorized
release environment and remain a separate acceptance step.

The main app remains unsandboxed with Hardened Runtime; both extensions remain
sandboxed. `publish_release.sh` defaults to `main`; legacy `--branch release` remains
available. No publish operation is part of Phase 3A validation.
