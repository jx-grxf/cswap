#!/usr/bin/env bash
# Fails unless the app and the bundled command run on Apple Silicon and Intel.
set -euo pipefail

APP="${1:?usage: verify_universal.sh <app>}"

for binary in \
  "$APP/Contents/MacOS/CSwapBar" \
  "$APP/Contents/MacOS/cswap" \
  "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle"; do
  for arch in arm64 x86_64; do
    lipo "$binary" -verify_arch "$arch" || {
      echo "error: $binary lacks $arch, it has: $(lipo -archs "$binary")" >&2
      exit 1
    }
  done
done
echo "universal ok: $APP"
