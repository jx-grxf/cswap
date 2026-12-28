#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

: "${CSWAPBAR_VERSION:?CSWAPBAR_VERSION is required}"
: "${CSWAPBAR_BUILD:?CSWAPBAR_BUILD is required}"
: "${CSWAPBAR_UPDATE_CHANNEL:?CSWAPBAR_UPDATE_CHANNEL is required}"
: "${CSWAPBAR_RELEASE_TAG:?CSWAPBAR_RELEASE_TAG is required}"
: "${CSWAPBAR_SPARKLE_PUBLIC_KEY:?CSWAPBAR_SPARKLE_PUBLIC_KEY is required}"

APP="dist/CSwap.app"
ZIP="dist/sparkle/CSwap-${CSWAPBAR_VERSION}.zip"
APPCAST="dist/sparkle/appcast.xml"

for path in "$APP" "$ZIP" "$APPCAST"; do
  [[ -e "$path" ]] || { echo "error: missing release artifact: $path" >&2; exit 1; }
done

INFO="$APP/Contents/Info.plist"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INFO")" == "me.johannesgrof.cswap" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO")" == "$CSWAPBAR_VERSION" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$INFO")" == "$CSWAPBAR_BUILD" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$INFO")" == "https://github.com/jx-grxf/cswap/releases/latest/download/appcast.xml" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$INFO")" == "$CSWAPBAR_SPARKLE_PUBLIC_KEY" ]]

# Installed copies only accept updates signed for the key they shipped with.
grep -qF "SPARKLE_PUBLIC_KEY:-$CSWAPBAR_SPARKLE_PUBLIC_KEY}" build-app.sh || {
  echo "error: the Sparkle key differs from the one in build-app.sh" >&2
  exit 1
}

codesign --verify --deep --strict "$APP"
./script/verify_universal.sh "$APP"
test -d "$APP/Contents/Frameworks/Sparkle.framework"
unzip -tq "$ZIP"

./script/verify_appcast.swift \
  "$APPCAST" \
  "https://github.com/${GITHUB_REPOSITORY:-jx-grxf/cswap}/releases/download/${CSWAPBAR_RELEASE_TAG}/CSwap-${CSWAPBAR_VERSION}.zip" \
  "$CSWAPBAR_UPDATE_CHANNEL" \
  "$CSWAPBAR_VERSION" \
  "$CSWAPBAR_BUILD" \
  "$ZIP" \
  "$CSWAPBAR_SPARKLE_PUBLIC_KEY"

if [[ "${CSWAPBAR_NOTARY_ENABLED:-}" == "true" ]]; then
  xcrun stapler validate "$APP"
  spctl --assess --type execute --verbose "$APP"
fi

(
  cd dist/sparkle
  shasum -a 256 "CSwap-${CSWAPBAR_VERSION}.zip" appcast.xml
) > dist/SHA256SUMS

echo "release artifacts ok"
