#!/usr/bin/env bash
# =============================================================================
# ArchiveWorkbench - Release Packaging Script
# =============================================================================
#
# Builds, verifies, and packages MacUnzip for distribution. The disk image
# opens on a window that says how to install and set the app up.
#
# Usage:
#   ./Scripts/package_release.sh [--skip-sign] [--notarize] [--version X.Y.Z]
#
# Env:
#   MACUNZIP_SIGNING_IDENTITY  Developer ID Application: Name (TEAMID)
#   MACUNZIP_TEAM_ID           Apple Developer Team ID
#   MACUNZIP_NOTARY_PROFILE    keychain profile made with
#                              `xcrun notarytool store-credentials <name>`
#
# Default MARKETING_VERSION is read from project.yml.
# =============================================================================

set -euo pipefail

# -----------------------------------------------------------------------------
# Configuration
# -----------------------------------------------------------------------------

APP_NAME="MacUnzip"

# Paths — resolve first so version lookup can read project.yml.
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="${PROJECT_DIR}/build"

# Prefer MARKETING_VERSION from project.yml (single source of truth).
DEFAULT_VERSION="$(sed -n 's/.*MARKETING_VERSION: *"\([^"]*\)".*/\1/p' "${PROJECT_DIR}/project.yml" 2>/dev/null | head -1)"
VERSION="${DEFAULT_VERSION:-1.1.6}"

# The version can be overridden with --version. The signing identity and team
# come from the environment; they are never written into this file.
SIGNING_IDENTITY="${MACUNZIP_SIGNING_IDENTITY:-}"
TEAM_ID="${MACUNZIP_TEAM_ID:-}"

SKIP_SIGN=false
NOTARIZE=false
# Keychain profile the DMG is notarized from; see --notarize below.
NOTARY_PROFILE="${MACUNZIP_NOTARY_PROFILE:-}"

# -----------------------------------------------------------------------------
# Argument parsing
# -----------------------------------------------------------------------------

while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-sign)
      SKIP_SIGN=true
      shift
      ;;
    --notarize)
      NOTARIZE=true
      shift
      ;;
    --version)
      VERSION="$2"
      shift 2
      ;;
    *)
      echo "Unknown option: $1"
      echo "Usage: $0 [--skip-sign] [--version X.Y.Z]"
      exit 1
      ;;
  esac
done

# A release to be signed needs an identity; without --skip-sign there is no way around that.
if [[ "${SKIP_SIGN}" != "true" && ( -z "${SIGNING_IDENTITY}" || -z "${TEAM_ID}" ) ]]; then
  echo "ERROR: set MACUNZIP_SIGNING_IDENTITY and MACUNZIP_TEAM_ID, or pass --skip-sign."
  exit 1
fi

# Notarizing is what makes macOS open the app without a word. It needs a
# signed build and a profile that already works, both checked before the long
# build: asking for the submission history uses the profile and uploads nothing.
if [[ "${NOTARIZE}" == "true" ]]; then
  [[ "${SKIP_SIGN}" != "true" ]] || {
    echo "ERROR: --notarize needs a signed build: drop --skip-sign and set MACUNZIP_SIGNING_IDENTITY and MACUNZIP_TEAM_ID."
    exit 1
  }
  [[ -n "${NOTARY_PROFILE}" ]] || {
    echo "ERROR: set MACUNZIP_NOTARY_PROFILE to a keychain profile made with:"
    echo "  xcrun notarytool store-credentials <name>"
    exit 1
  }
  xcrun notarytool history --keychain-profile "${NOTARY_PROFILE}" --output-format json >/dev/null 2>&1 || {
    echo "ERROR: notarytool cannot use the keychain profile \"${NOTARY_PROFILE}\"."
    exit 1
  }
  echo "  Notarizing with keychain profile \"${NOTARY_PROFILE}\""
fi

# Computed after arg parsing so --version overrides are reflected in the DMG name.
OUTPUT_DMG="${BUILD_DIR}/${APP_NAME}-${VERSION}.dmg"

# -----------------------------------------------------------------------------
# Step 1: Clean & Build Release
# -----------------------------------------------------------------------------

echo "=== Step 1: Building Release archive ==="
echo "  Project: ${PROJECT_DIR}"
echo "  Version: ${VERSION}"


# Xcode registers intermediate apps too. Remove only this invocation's paths.
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/macunzip-package.XXXXXXXX")"
ARCHIVE_PATH="${WORK_DIR}/${APP_NAME}.xcarchive"
APP_PATH="${ARCHIVE_PATH}/Products/Applications/${APP_NAME}.app"
DERIVED_DATA="${WORK_DIR}/DerivedData"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
MOUNTED=""
unmount_image() {
  "${LSREGISTER}" -u "${MOUNTED}/${APP_NAME}.app" || true
  hdiutil detach "${MOUNTED}" -quiet || return 1
  MOUNTED=""
}
cleanup() {
  if [[ -n "${MOUNTED:-}" ]]; then unmount_image || true; fi
  # Xcode can move the installation build into the archive before we get here.
  local moved="${DERIVED_DATA}/Build/Intermediates.noindex/ArchiveIntermediates/${APP_NAME}/InstallationBuildProductsLocation/Applications/${APP_NAME}.app"
  if [[ ! -e "${moved}" ]]; then
    # Best effort for a stale registration. An unregistered missing path reports -10814.
    "${LSREGISTER}" -u "${moved}" >/dev/null 2>&1 || true
  fi
  find "${WORK_DIR}" -type d -name "${APP_NAME}.app" -prune -exec "${LSREGISTER}" -u '{}' \; || true
  rm -rf "${WORK_DIR}"
}
trap cleanup EXIT
mkdir -p "${BUILD_DIR}"

# Always (re)stage pinned 7zz after clean — never rely on a leftover binary alone.
PINNED_7ZZ_SHA256="3bdfeac2b07b2057cbc2fa3d86aef455739f253cd57733eea3d490065081163e"
echo "  Preparing pinned 7zz via Scripts/prepare_7zz.sh..."
"${PROJECT_DIR}/Scripts/prepare_7zz.sh"
STAGED_7ZZ="${PROJECT_DIR}/App/Binaries/7zz"
[[ -x "${STAGED_7ZZ}" ]] || { echo "ERROR: prepare_7zz.sh did not produce App/Binaries/7zz"; exit 1; }
STAGED_SHA="$(shasum -a 256 "${STAGED_7ZZ}" | awk '{print $1}')"
[[ "${STAGED_SHA}" == "${PINNED_7ZZ_SHA256}" ]] || {
  echo "ERROR: staged 7zz hash mismatch after prepare."
  echo "  expected: ${PINNED_7ZZ_SHA256}"
  echo "  actual:   ${STAGED_SHA}"
  exit 1
}
for notice in 7zz-License.txt 7zz-readme.txt 7zz-SOURCE.txt; do
  [[ -f "${PROJECT_DIR}/App/Binaries/${notice}" ]] || {
    echo "ERROR: missing ${notice} next to staged 7zz"
    exit 1
  }
done

if [[ "${SKIP_SIGN}" == "true" ]]; then
  echo "  Signing: SKIPPED (ad-hoc)"
  xcodebuild archive \
    -project "${PROJECT_DIR}/${APP_NAME}.xcodeproj" \
    -scheme "${APP_NAME}" \
    -configuration Release \
    -archivePath "${ARCHIVE_PATH}" \
    -derivedDataPath "${DERIVED_DATA}" \
    -destination "generic/platform=macOS" \
    CODE_SIGN_IDENTITY="-" \
    CODE_SIGN_STYLE=Manual \
    DEVELOPMENT_TEAM="" \
    MARKETING_VERSION="${VERSION}" \
    -quiet
else
  echo "  Signing: ${SIGNING_IDENTITY}"
  xcodebuild archive \
    -project "${PROJECT_DIR}/${APP_NAME}.xcodeproj" \
    -scheme "${APP_NAME}" \
    -configuration Release \
    -archivePath "${ARCHIVE_PATH}" \
    -derivedDataPath "${DERIVED_DATA}" \
    -destination "generic/platform=macOS" \
    CODE_SIGN_STYLE=Manual \
    CODE_SIGN_IDENTITY="${SIGNING_IDENTITY}" \
    DEVELOPMENT_TEAM="${TEAM_ID}" \
    ENABLE_HARDENED_RUNTIME=YES \
    MARKETING_VERSION="${VERSION}" \
    -quiet
fi

echo "  Build complete: ${APP_PATH}"

# The source was pinned before the build. Re-sign the nested executable first,
# then reseal the app without changing its existing entitlements.
if [[ "${SKIP_SIGN}" != "true" ]]; then
  PRE_SIGN_SHA="$(shasum -a 256 "${APP_PATH}/Contents/Resources/Binaries/7zz" | awk '{print $1}')"
  [[ "${PRE_SIGN_SHA}" == "${PINNED_7ZZ_SHA256}" ]] || { echo "ERROR: untrusted 7zz before signing"; exit 1; }
  codesign --force --sign "${SIGNING_IDENTITY}" --options runtime --timestamp "${APP_PATH}/Contents/Resources/Binaries/7zz"
  codesign --force --sign "${SIGNING_IDENTITY}" --options runtime --timestamp --preserve-metadata=entitlements "${APP_PATH}"
fi


# -----------------------------------------------------------------------------
# Step 2: Verify Architecture (arm64)
# -----------------------------------------------------------------------------

echo ""
echo "=== Step 2: Verifying arm64 architecture ==="

BINARY="${APP_PATH}/Contents/MacOS/${APP_NAME}"
ARCHS=$(lipo -info "${BINARY}" 2>/dev/null | sed 's/.*: //')

if [[ "${ARCHS}" != *"arm64"* ]]; then
  echo "ERROR: Binary does not contain arm64 architecture!"
  echo "  Found: ${ARCHS}"
  exit 1
fi

echo "  Architecture: ${ARCHS} (OK)"

# Verify no x86_64 (arm64-only distribution)
if [[ "${ARCHS}" == *"x86_64"* ]]; then
  echo "WARNING: Binary contains x86_64. Expected arm64-only."
  echo "  Consider setting ARCHS=arm64 in build settings."
fi

# -----------------------------------------------------------------------------
# Step 3: Codesign Verification
# -----------------------------------------------------------------------------

echo ""
echo "=== Step 3: Verifying code signature ==="

if [[ "${SKIP_SIGN}" == "true" ]]; then
  echo "  Signed ad hoc; verifying the signature, extensions included..."
  codesign --verify --deep --strict --verbose=2 "${APP_PATH}" || {
    echo "ERROR: the ad-hoc signature does not verify."
    exit 1
  }
  echo "  Signature: VALID (ad hoc, not notarized)"
else
  # Verify hardened runtime (capture first: grep -q in a pipe would SIGPIPE codesign under pipefail)
  CODESIGN_INFO="$(codesign -dvvv "${APP_PATH}" 2>&1)"
  if grep -q "flags=0x10000(runtime)" <<< "${CODESIGN_INFO}"; then
    echo "  Hardened runtime: YES"
  else
    echo "ERROR: Hardened runtime NOT detected on signed Release build."
    exit 1
  fi

  # Verify signature validity
  codesign --verify --deep --strict --verbose=2 "${APP_PATH}"
  echo "  Signature: VALID"
  # Whether Gatekeeper accepts the app is decided after notarization, below:
  # a Developer ID build that has not been notarized is rejected until then.
fi

# The app must stand on the system libraries alone: libarchive and zlib come
# with macOS, and nothing is copied into the bundle.
BIN_FOR_CHECK="${APP_PATH}/Contents/MacOS/${APP_NAME}"
LINKED="$(otool -L "${BIN_FOR_CHECK}")"
if grep -E '/opt/homebrew|/usr/local/opt|@rpath' <<< "${LINKED}" >/dev/null; then
  echo "ERROR: Binary links a library outside the system folders."
  echo "${LINKED}"
  exit 1
fi
if ! grep -q $'^\t/usr/lib/libarchive\.2\.dylib' <<< "${LINKED}"; then
  echo "ERROR: Binary does not link the system libarchive."
  echo "${LINKED}"
  exit 1
fi
if find "${APP_PATH}" -name '*.dylib' | grep -q .; then
  echo "ERROR: App bundle carries dylibs:"
  find "${APP_PATH}" -name '*.dylib'
  exit 1
fi
echo "  System libraries only: OK"

# Require pinned bundled 7zz + license notices (7z/RAR/DMG/ISO support).
BUNDLED_7ZZ="${APP_PATH}/Contents/Resources/Binaries/7zz"
if [[ ! -x "${BUNDLED_7ZZ}" ]]; then
  echo "ERROR: Missing bundled 7zz at Contents/Resources/Binaries/7zz."
  echo "  Scripts/prepare_7zz.sh must stage App/Binaries/7zz before packaging."
  exit 1
fi
BUNDLED_SHA="$(shasum -a 256 "${BUNDLED_7ZZ}" | awk '{print $1}')"
if [[ "${SKIP_SIGN}" == "true" && "${BUNDLED_SHA}" != "${PINNED_7ZZ_SHA256}" ]]; then
  echo "ERROR: bundled 7zz SHA-256 mismatch."
  echo "  expected: ${PINNED_7ZZ_SHA256}"
  echo "  actual:   ${BUNDLED_SHA}"
  exit 1
fi
if [[ "${SKIP_SIGN}" != "true" ]]; then
  codesign --verify --strict "${BUNDLED_7ZZ}"
  TOOL_INFO="$(codesign -dvvv "${BUNDLED_7ZZ}" 2>&1)"
  APP_TEAM="$(codesign -dvvv "${APP_PATH}" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
  TOOL_TEAM="$(sed -n 's/^TeamIdentifier=//p' <<< "${TOOL_INFO}")"
  [[ -n "${APP_TEAM}" && "${APP_TEAM}" == "${TEAM_ID}" && "${TOOL_TEAM}" == "${APP_TEAM}" ]] || { echo "ERROR: 7zz Team Identifier mismatch"; exit 1; }
  grep -Eq 'flags=.*runtime' <<< "${TOOL_INFO}" || { echo "ERROR: 7zz requires Hardened Runtime"; exit 1; }
fi
BUNDLED_MODE="$(stat -f '%Lp' "${BUNDLED_7ZZ}")"
if [[ "$((8#${BUNDLED_MODE} & 8#022))" -ne 0 ]]; then
  echo "ERROR: bundled 7zz is group/world writable (${BUNDLED_MODE})"
  exit 1
fi
BUNDLED_BANNER="$("${BUNDLED_7ZZ}" i 2>/dev/null | awk '/7-Zip/{print; exit}')"
echo "  Bundled 7zz banner: ${BUNDLED_BANNER}"
echo "${BUNDLED_BANNER}" | grep -q "26.03" || { echo "ERROR: bundled 7zz version is not 26.03"; exit 1; }
echo "${BUNDLED_BANNER}" | grep -q "arm64" || { echo "ERROR: bundled 7zz is not arm64"; exit 1; }
BUNDLED_ARCH="$(lipo -info "${BUNDLED_7ZZ}" 2>/dev/null || true)"
echo "${BUNDLED_ARCH}" | grep -q "arm64" || { echo "ERROR: lipo missing arm64 for bundled 7zz"; exit 1; }
if echo "${BUNDLED_ARCH}" | grep -q "x86_64"; then
  echo "ERROR: bundled 7zz unexpectedly contains x86_64"
  exit 1
fi
for notice in 7zz-License.txt 7zz-readme.txt 7zz-SOURCE.txt; do
  [[ -f "${APP_PATH}/Contents/Resources/Binaries/${notice}" ]] || {
    echo "ERROR: missing ${notice} in app bundle Resources/Binaries"
    exit 1
  }
done
# Resource executable must remain runnable after packaging (signature-covered path).
"${BUNDLED_7ZZ}" i >/dev/null || { echo "ERROR: bundled 7zz is not executable in-app"; exit 1; }
# Signature must cover the bundled helper when codesign is present.
if [[ "${SKIP_SIGN}" != "true" ]]; then
  codesign --verify --verbose=2 "${BUNDLED_7ZZ}" || {
    echo "ERROR: bundled 7zz is not covered by a valid code signature"
    exit 1
  }
fi
# Ad hoc or not, the helper carries a signature of its own and it must hold.
codesign --verify --strict "${BUNDLED_7ZZ}" || {
  echo "ERROR: the bundled 7zz has no valid signature"
  exit 1
}
echo "  Bundled 7zz: OK (26.03 arm64, pinned hash, notices present)"

# The system ignores an app extension that does not run in the sandbox: without
# this, the Finder menu and Quick Look never show up.
for plugin in MacUnzipFinderExtension MacUnzipQLExtension; do
  # Captured first: under pipefail a closed pipe would fail codesign.
  granted="$(codesign -d --entitlements - "${APP_PATH}/Contents/PlugIns/${plugin}.appex" 2>/dev/null)"
  if ! grep -q "com.apple.security.app-sandbox" <<< "${granted}"; then
    echo "ERROR: ${plugin}.appex is not built for the sandbox (CODE_SIGN_ENTITLEMENTS)."
    exit 1
  fi
done
echo "  Extensions: OK (sandboxed)"

# -----------------------------------------------------------------------------
# Step 4: Create DMG
# -----------------------------------------------------------------------------

echo ""
echo "=== Step 4: Creating DMG ==="

# The window is the family's installer, the one MedDRA Browser and WHO Drug
# open with: the two pages in Scripts/dmg/, rendered by headless Chrome or
# Edge, and the window's layout. make_dmg.py needs nothing that macOS does
# not bring, and reads the image back before it returns. A notarized build
# opens without a word from the system, so its guide leaves out the way past
# Gatekeeper.
DMG_FLAGS=(--app "${APP_PATH}" --target "${OUTPUT_DMG}" --version "${VERSION}")
if [[ "${NOTARIZE}" == "true" ]]; then DMG_FLAGS+=(--notarized); fi
rm -f "${OUTPUT_DMG}.sha256"
python3 "${PROJECT_DIR}/Scripts/make_dmg.py" "${DMG_FLAGS[@]}"

# Once more from outside, mounted the way a Mac mounts it: the image has to
# hold the window, the guide, the way in and the app, and nothing else.
MOUNTED="$(hdiutil attach -readonly -nobrowse -noverify -noautoopen "${OUTPUT_DMG}" 2>/dev/null | awk -F'\t' '/Volumes/{print $NF}' | tail -1)"
if [[ -z "${MOUNTED}" ]]; then
  echo "ERROR: the DMG does not mount."
  exit 1
fi
DMG_MISSING=""
DMG_ITEMS=("${APP_NAME}.app" ".DS_Store" ".background" "Applications" "安装与配置指引.pdf")
# Only a build macOS stops needs the way in to "Open Anyway".
if [[ "${NOTARIZE}" != "true" ]]; then DMG_ITEMS+=("放行入口.inetloc"); fi
for item in "${DMG_ITEMS[@]}"; do
  [[ -e "${MOUNTED}/${item}" ]] || DMG_MISSING="${DMG_MISSING} ${item}"
done
if [[ -n "${DMG_MISSING}" ]]; then
  echo "ERROR: the DMG is missing:${DMG_MISSING}"
  exit 1
fi
if ! codesign --verify --deep --strict "${MOUNTED}/${APP_NAME}.app"; then
  echo "ERROR: the app's signature does not survive inside the DMG."
  exit 1
fi
unmount_image
echo "  DMG created: ${OUTPUT_DMG}"
echo "  Size: $(du -h "${OUTPUT_DMG}" | cut -f1)"
echo "  Window: the family's installer, the guide itself in four steps; the full guide lies beside the app"

# -----------------------------------------------------------------------------
# Step 5: Notarization
# -----------------------------------------------------------------------------

echo ""
echo "=== Step 5: Notarization ==="
if [[ "${NOTARIZE}" == "true" ]]; then
  echo "  Submitting the DMG to Apple and waiting for the verdict..."
  # Captured first: the verdict is read more than once.
  SUBMISSION="$(xcrun notarytool submit "${OUTPUT_DMG}" \
    --keychain-profile "${NOTARY_PROFILE}" --wait --output-format json 2>&1)" || {
    echo "ERROR: the submission did not finish cleanly:"
    echo "${SUBMISSION}"
    exit 1
  }
  if ! grep -q '"status": "Accepted"' <<< "${SUBMISSION}"; then
    echo "ERROR: Apple did not accept the upload:"
    echo "${SUBMISSION}"
    exit 1
  fi
  # The ticket is stapled to the DMG, so the app opens without a word even
  # before the online check has heard of it. Stapling changes the file: the
  # checksum below is taken afterwards.
  xcrun stapler staple "${OUTPUT_DMG}" || { echo "ERROR: could not staple the ticket to the DMG."; exit 1; }
  xcrun stapler validate "${OUTPUT_DMG}" || { echo "ERROR: the staple does not validate."; exit 1; }
  spctl --assess --type open --context context:primary-signature --verbose "${OUTPUT_DMG}" || {
    echo "ERROR: Gatekeeper does not accept the notarized DMG."
    exit 1
  }
  echo "  Notarized, stapled and accepted by Gatekeeper: OK"
elif [[ "${SKIP_SIGN}" == "true" ]]; then
  echo "  Not done: an ad-hoc signed build cannot be notarized."
  echo "  macOS stops the app the first time; the guide in the DMG and the release notes say how to open it."
else
  echo "  Not done. Signed but not notarized, macOS still stops the app on first launch."
  echo "  Add --notarize and set MACUNZIP_NOTARY_PROFILE; see Distribution/SIGNING_RUNBOOK.md."
fi

# -----------------------------------------------------------------------------
# Step 6: Generate Checksums
# -----------------------------------------------------------------------------

echo ""
echo "=== Step 6: Generating checksums ==="

# Public checksum file must use a relative basename only (never a machine absolute path).
(
  cd "${BUILD_DIR}"
  shasum -a 256 "$(basename "${OUTPUT_DMG}")" > "$(basename "${OUTPUT_DMG}").sha256"
)
echo "  SHA-256: $(cat "${OUTPUT_DMG}.sha256")"
SHA_NAME_FIELD="$(awk '{print $2}' "${OUTPUT_DMG}.sha256")"
[[ "${SHA_NAME_FIELD}" == "$(basename "${OUTPUT_DMG}")" ]] || {
  echo "ERROR: .sha256 filename field must be the public relative DMG name (got: ${SHA_NAME_FIELD})"
  exit 1
}
case "${SHA_NAME_FIELD}" in
  /*|*/*)
    echo "ERROR: .sha256 must not contain absolute or nested paths"
    exit 1
    ;;
esac

# -----------------------------------------------------------------------------
# Summary
# -----------------------------------------------------------------------------

echo ""
echo "=== Packaging Complete ==="
echo ""
echo "  DMG:     ${OUTPUT_DMG}"
echo "  SHA-256: ${OUTPUT_DMG}.sha256"
echo "  Version: ${VERSION}"
echo "  Arch:    ${ARCHS}"
if [[ "${NOTARIZE}" == "true" ]]; then
  echo "  Signed, notarized and stapled"
elif [[ "${SKIP_SIGN}" == "true" ]]; then
  echo "  Signed ad hoc, not notarized: macOS stops the app on first launch"
else
  echo "  Signed, not notarized: macOS stops the app on first launch"
fi
echo ""
echo "  Next steps:"
echo "    1. Open the DMG and read the window once"
echo "    2. ./Scripts/publish_release.sh --version ${VERSION}   (dry run; --yes publishes)"
echo "    3. Update SBOM checksums in Distribution/SBOM.spdx.json if the helper changed"
echo ""
