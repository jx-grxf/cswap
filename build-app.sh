#!/usr/bin/env bash
# Build a release binary and wrap it into a double-clickable .app bundle.
#
# Usage:
#   ./build-app.sh                          # universal, ad-hoc signed
#   ./build-app.sh --native                 # this Mac's architecture only, faster
#   SIGN_IDENTITY="Developer ID Application: ..." ./build-app.sh
set -euo pipefail
cd "$(dirname "$0")"

ARCHS=(arm64 x86_64)
case "${1:-}" in
  "") ;;
  --native) ARCHS=("$(uname -m)") ;;
  *) echo "usage: $0 [--native]" >&2; exit 2 ;;
esac

# Executable and SwiftPM target; the bundle itself is CSwap.app.
APP_NAME="CSwapBar"
BUNDLE_ID="me.johannesgrof.cswap"
VERSION="${APP_VERSION:-$(tr -d '[:space:]' < VERSION)}"
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
SPARKLE_PUBLIC_KEY="${SPARKLE_PUBLIC_KEY:-+Rtqjb/eDLmt9i/NR3ol6BrFRjku/usKzGxQSXNmOSI=}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

echo "▶ Building release for ${ARCHS[*]}…"
BUILD_FLAGS=(-c release)
for arch in "${ARCHS[@]}"; do BUILD_FLAGS+=(--arch "${arch}"); done
swift build "${BUILD_FLAGS[@]}"

BIN_DIR="$(swift build "${BUILD_FLAGS[@]}" --show-bin-path)"
BIN="${BIN_DIR}/${APP_NAME}"
RESOURCE_BUNDLE="${BIN_DIR}/${APP_NAME}_${APP_NAME}.bundle"
SPARKLE_FRAMEWORK="${BIN_DIR}/Sparkle.framework"
APP="CSwap.app"
CONTENTS="${APP}/Contents"

rm -rf "${APP}"
mkdir -p "${CONTENTS}/MacOS" "${CONTENTS}/Resources" "${CONTENTS}/Frameworks"
cp "${BIN}" "${CONTENTS}/MacOS/${APP_NAME}"
# The cswap command-line tool ships next to the app binary; `cswap setup`
# links it to ~/.local/bin/cswap.
cp "${BIN_DIR}/cswap" "${CONTENTS}/MacOS/cswap"

# SwiftPM records the deployment target as the SDK too, and macOS picks the
# system appearance by that field: without this there is no Liquid Glass.
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
for binary in "${APP_NAME}" cswap; do
  vtool -set-build-version macos 14.0 "${SDK_VERSION}" -replace \
    -output "${CONTENTS}/MacOS/${binary}" "${CONTENTS}/MacOS/${binary}" 2>/dev/null
  for arch in "${ARCHS[@]}"; do
    lipo "${CONTENTS}/MacOS/${binary}" -verify_arch "${arch}" || {
      echo "error: ${binary} lacks ${arch}" >&2; exit 1;
    }
  done
done

if [ -d "${SPARKLE_FRAMEWORK}" ]; then
  cp -R "${SPARKLE_FRAMEWORK}" "${CONTENTS}/Frameworks/"
else
  echo "Missing Sparkle framework: ${SPARKLE_FRAMEWORK}" >&2
  exit 1
fi

# SwiftPM links binary frameworks against @rpath but only adds @loader_path.
# Packaged macOS apps keep frameworks in Contents/Frameworks.
if ! otool -l "${CONTENTS}/MacOS/${APP_NAME}" \
    | grep -q '@executable_path/../Frameworks'; then
  install_name_tool -add_rpath '@executable_path/../Frameworks' \
    "${CONTENTS}/MacOS/${APP_NAME}"
fi

# Flatten SwiftPM resources into the standard macOS app resource directory.
# MenuBarIcon checks Bundle.main first and falls back to Bundle.module when the
# executable is launched directly during SwiftPM development.
# Newer SwiftPM toolchains emit a full bundle (Contents/Resources/…) instead
# of a flat folder; copy the resources themselves either way.
if [ -d "${RESOURCE_BUNDLE}/Contents/Resources" ]; then
  cp -R "${RESOURCE_BUNDLE}/Contents/Resources/." "${CONTENTS}/Resources/"
elif [ -d "${RESOURCE_BUNDLE}" ]; then
  cp -R "${RESOURCE_BUNDLE}/." "${CONTENTS}/Resources/"
else
  echo "Missing SwiftPM resource bundle: ${RESOURCE_BUNDLE}" >&2
  exit 1
fi

cp Resources/AppIcon.icns "${CONTENTS}/Resources/AppIcon.icns"

cat > "${CONTENTS}/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>CSwap</string>
    <key>CFBundleDisplayName</key><string>CSwap</string>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundleExecutable</key><string>${APP_NAME}</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>© 2026 Johannes Grof</string>
    <key>SUFeedURL</key><string>https://github.com/jx-grxf/cswap/releases/latest/download/appcast.xml</string>
    <key>SUPublicEDKey</key><string>${SPARKLE_PUBLIC_KEY}</string>
    <key>SUEnableInstallerLauncherService</key><true/>
    <key>SUEnableAutomaticChecks</key><true/>
    <key>SUScheduledCheckInterval</key><integer>3600</integer>
</dict>
</plist>
PLIST

SPARKLE="${CONTENTS}/Frameworks/Sparkle.framework"
SIGN_TARGETS=(
  "${SPARKLE}/Versions/B/XPCServices/Downloader.xpc"
  "${SPARKLE}/Versions/B/XPCServices/Installer.xpc"
  "${SPARKLE}/Versions/B/Autoupdate"
  "${SPARKLE}/Versions/B/Updater.app"
  "${CONTENTS}/MacOS/cswap"
)

if [ "${SIGN_IDENTITY}" = "-" ]; then
  echo "▶ Ad-hoc signing…"
  for target in "${SIGN_TARGETS[@]}"; do
    [ -e "${target}" ] || continue
    codesign --force --sign - --preserve-metadata=entitlements "${target}"
  done
  codesign --force --sign - "${SPARKLE}"
  codesign --force --sign - "${APP}"
else
  echo "▶ Signing with: ${SIGN_IDENTITY}"
  for target in "${SIGN_TARGETS[@]}"; do
    [ -e "${target}" ] || continue
    codesign --force --options runtime --timestamp \
      --preserve-metadata=entitlements --sign "${SIGN_IDENTITY}" "${target}"
  done
  codesign --force --options runtime --timestamp --sign "${SIGN_IDENTITY}" "${SPARKLE}"
  codesign --force --options runtime --timestamp \
    --preserve-metadata=entitlements --sign "${SIGN_IDENTITY}" "${APP}"
fi
codesign --verify --deep --strict "${APP}"

echo "✓ Built ${APP}"
echo "  Launch with:  open ${APP}"
echo "  Install with: cp -R ${APP} /Applications/"
