#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/.build/ReleaseDerivedData/Build/Products/Release/MeetSummary.app"

if [[ ! -d "$APP" ]]; then
  echo "Release app not found. Run make release first." >&2
  exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
ICON="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconName' "$APP/Contents/Info.plist")"
codesign --verify --deep --strict "$APP"
[[ -n "$VERSION" && -n "$ICON" ]]

echo "Launching $APP ($VERSION, icon $ICON)"
open -n "$APP"
sleep 4

PID="$(pgrep -f "$APP/Contents/MacOS/MeetSummary" | head -1 || true)"
if [[ -z "$PID" ]]; then
  echo "Release app did not stay running." >&2
  exit 1
fi
echo "Launch OK (pid $PID)"
kill "$PID" 2>/dev/null || true
for _ in $(seq 1 50); do
  if ! kill -0 "$PID" 2>/dev/null; then
    break
  fi
  sleep 0.1
done
if kill -0 "$PID" 2>/dev/null; then
  kill -9 "$PID" 2>/dev/null || true
fi
