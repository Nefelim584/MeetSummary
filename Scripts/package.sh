#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

PROJECT="MeetingApp.xcodeproj"
SCHEME="MeetingApp"
CONFIG="Release"
DERIVED="$ROOT/.build/ReleaseDerivedData"
DIST="$ROOT/dist"
VERSION="$(awk -F'"' '/CFBundleShortVersionString:/{print $2; exit}' project.yml)"
BUILD="$(awk -F'"' '/CFBundleVersion:/{print $2; exit}' project.yml)"
APP="$DERIVED/Build/Products/$CONFIG/MeetSummary.app"
DMG="$DIST/MeetSummary-$VERSION.dmg"
ZIP="$DIST/MeetSummary-$VERSION.zip"

if [[ -z "${VERSION:-}" || -z "${BUILD:-}" ]]; then
  echo "Could not read version/build from project.yml" >&2
  exit 1
fi

echo "== MeetSummary $VERSION ($BUILD) =="
xcodegen generate --spec project.yml

IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
  | sed -n 's/.*"\(Developer ID Application:.*\)"/\1/p' | head -1 || true)"
SIGN_ARGS=()
NOTARIZE=0

if [[ -n "$IDENTITY" ]]; then
  TEAM="$(printf '%s' "$IDENTITY" | sed -n 's/.*(\([A-Z0-9]*\))$/\1/p')"
  echo "Signing identity: $IDENTITY"
  SIGN_ARGS=(CODE_SIGN_IDENTITY="$IDENTITY" CODE_SIGN_STYLE=Manual ENABLE_HARDENED_RUNTIME=YES)
  if [[ -n "$TEAM" ]]; then
    SIGN_ARGS+=(DEVELOPMENT_TEAM="$TEAM")
  fi
  if [[ -n "${MEETSUM_NOTARY_PROFILE:-}" ]]; then
    NOTARIZE=1
  else
    echo "MEETSUM_NOTARY_PROFILE is not set; DMG will not be notarized."
  fi
else
  echo "WARNING: no 'Developer ID Application' identity found."
  echo "         Building an ad-hoc, hardened-runtime app for local testing only."
  echo "         It will not pass Gatekeeper on another Mac."
  SIGN_ARGS=(CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual ENABLE_HARDENED_RUNTIME=YES)
fi

rm -rf "$DIST"
mkdir -p "$DIST/dmg"

xcodebuild \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration "$CONFIG" \
  -derivedDataPath "$DERIVED" \
  "${SIGN_ARGS[@]}" \
  build

codesign --verify --deep --strict --verbose=2 "$APP"

if [[ "$NOTARIZE" == "1" ]]; then
  echo "Submitting app archive to notarytool..."
  ditto -c -k --keepParent "$APP" "$ZIP"
  xcrun notarytool submit "$ZIP" \
    --keychain-profile "$MEETSUM_NOTARY_PROFILE" \
    --wait
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"

  rm -f "$ZIP"
  ditto -c -k --keepParent "$APP" "$ZIP"
else
  ditto -c -k --keepParent "$APP" "$ZIP"
fi

ditto "$APP" "$DIST/dmg/MeetSummary.app"
ln -s /Applications "$DIST/dmg/Applications"
hdiutil create -volname "MeetSummary" -srcfolder "$DIST/dmg" -ov -format UDZO "$DMG" >/dev/null

if [[ "$NOTARIZE" == "1" ]]; then
  echo "Submitting $DMG to notarytool..."
  xcrun notarytool submit "$DMG" \
    --keychain-profile "$MEETSUM_NOTARY_PROFILE" \
    --wait
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
  spctl -a -vv --type open "$DMG" || true
else
  echo "Skipping notarization."
fi

echo
echo "Artifacts:"
echo "  $DMG"
echo "  $ZIP"
echo
echo "Install test: open the DMG, drag MeetSummary to Applications, launch,"
echo "approve Microphone and System Audio Recording, record a short meeting."
