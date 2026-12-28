#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-run}"
APP_NAME="CSwapBar"
BUNDLE_ID="me.johannesgrof.cswap"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_BUNDLE="$ROOT_DIR/CSwap.app"
APP_BINARY="$APP_BUNDLE/Contents/MacOS/$APP_NAME"

case "$MODE" in
  run|--debug|debug|--logs|logs|--telemetry|telemetry|--verify|verify) ;;
  *)
    echo "usage: $0 [run|--debug|--logs|--telemetry|--verify]" >&2
    exit 2
    ;;
esac

# Only the copy this script builds; an installed CSwap keeps running.
quit_own_copy() {
  local pid command
  while read -r pid command; do
    [[ "$pid" =~ ^[0-9]+$ && "$pid" -gt 1 && "$command" == "$APP_BINARY" ]] || continue
    kill -TERM "$pid" 2>/dev/null || true
  done < <(ps -axo pid=,comm=)
}

quit_own_copy
"$ROOT_DIR/build-app.sh" --native

open_app() {
  /usr/bin/open -n "$APP_BUNDLE"
}

case "$MODE" in
  run)
    open_app
    ;;
  --debug|debug)
    lldb -- "$APP_BINARY"
    ;;
  --logs|logs)
    open_app
    /usr/bin/log stream --info --style compact --predicate "process == \"$APP_NAME\""
    ;;
  --telemetry|telemetry)
    open_app
    /usr/bin/log stream --info --style compact --predicate "subsystem == \"$BUNDLE_ID\""
    ;;
  --verify|verify)
    open_app
    sleep 2
    pgrep -x "$APP_NAME" >/dev/null
    echo "Verified $APP_NAME is running."
    ;;
esac
