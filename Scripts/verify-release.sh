#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEFAULT_VERSION="$(awk -F'"' '/CFBundleShortVersionString:/{print $2; exit}' "$ROOT/project.yml")"
TARGET="${1:-$ROOT/dist/MeetSummary-${DEFAULT_VERSION:-1.0.0}.dmg}"
MOUNT=""
APP=""
SPCTL_LOG="$(mktemp "${TMPDIR:-/tmp}/meetsummary-spctl.XXXXXX")"

cleanup() {
  if [[ -n "$MOUNT" ]]; then
    hdiutil detach "$MOUNT" >/dev/null 2>&1 || true
  fi
  rm -f "$SPCTL_LOG"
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

ENTITLEMENTS="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null || true)"
AUDIO_INPUT="$(printf '%s' "$ENTITLEMENTS" | plutil -extract 'com\.apple\.security\.device\.audio-input' raw - 2>/dev/null || true)"
if [[ "$AUDIO_INPUT" != "true" ]]; then
  echo "ERROR: com.apple.security.device.audio-input entitlement is missing or not true." >&2
  exit 1
fi
echo "Entitlements: com.apple.security.device.audio-input=true"

if spctl -a -vv "$APP" >"$SPCTL_LOG" 2>&1; then
  echo "Gatekeeper: accepted"
else
  echo "Gatekeeper: not accepted (expected for an ad-hoc build)"
  sed 's/^/  /' "$SPCTL_LOG"
fi

echo "OK"
