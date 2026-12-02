#!/usr/bin/env bash
set -euo pipefail

TARGET="${1:-dist/MeetSummary-1.0.0.dmg}"
MOUNT=""
APP=""

cleanup() {
  if [[ -n "$MOUNT" ]]; then
    hdiutil detach "$MOUNT" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

if [[ -d "$TARGET" && "$TARGET" == *.app ]]; then
  APP="$TARGET"
elif [[ -f "$TARGET" ]]; then
  MOUNT="$(hdiutil attach -nobrowse -readonly "$TARGET" | awk -F'\t' '/\/Volumes\//{print $NF; exit}')"
  APP="$MOUNT/MeetSummary.app"
else
  echo "Usage: Scripts/verify-release.sh <MeetSummary.dmg|MeetSummary.app>" >&2
  exit 2
fi

if [[ ! -d "$APP" ]]; then
  echo "MeetSummary.app not found in $TARGET" >&2
  exit 1
fi

echo "App:       $APP"
echo "Version:   $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
echo "Build:     $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")"
echo "Icon:      $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconName' "$APP/Contents/Info.plist")"
echo "Signature:"
codesign -dvvv "$APP" 2>&1 | grep -E 'Identifier|Signature|TeamIdentifier|Runtime Version|flags' || true

codesign --verify --deep --strict --verbose=2 "$APP"

if spctl -a -vv "$APP" >/tmp/meetsummary-spctl.txt 2>&1; then
  echo "Gatekeeper: accepted"
else
  echo "Gatekeeper: not accepted (expected for an ad-hoc build)"
  sed 's/^/  /' /tmp/meetsummary-spctl.txt
fi

echo "OK"
