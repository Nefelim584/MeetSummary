# Release packaging and signing (Phase 8)

The release build is a normal hardened-runtime macOS app in a DMG and a zip. Notarization requires
an Apple Developer Program account and a **Developer ID Application** certificate.

## Version and identity

| Field | Value |
|---|---|
| Product | `MeetSummary.app` |
| Bundle ID | `com.nefelim584.MeetSummary` |
| Version | `1.0.0` (`MARKETING_VERSION`) |
| Build | `1` (`CURRENT_PROJECT_VERSION`) |
| Minimum macOS | 15.0 |
| Sandbox | Off (Core Audio taps + arbitrary vault paths) |
| Hardened runtime | On for Release |
| Icon | `Apps/MeetingApp/Assets.xcassets/AppIcon.appiconset` |
| Entitlements | `Apps/MeetingApp/MeetSummary.entitlements` (empty) |

`AppInfo.version` is the CLI/library version string. Keep it aligned with `project.yml` when
bumping a release.

## Build a package

```bash
make release
```

The script (`Scripts/package.sh`):

1. generates the Xcode project;
2. discovers a `Developer ID Application` identity with `security find-identity`;
3. builds Release with hardened runtime and the entitlements file;
4. verifies the code signature;
5. stages `MeetSummary.app` + an `Applications` symlink;
6. writes `dist/MeetSummary-<version>.dmg` and `dist/MeetSummary-<version>.zip`;
7. if `MEETSUM_NOTARY_PROFILE` is set, submits the DMG to `notarytool`, staples it, and validates.

Without a Developer ID identity the script builds an **ad-hoc** hardened-runtime app and prints a
warning. That DMG is useful for local smoke tests but will not pass Gatekeeper on another Mac.

## Notarization

```bash
# one-time: store an app-specific password / API key in the keychain
xcrun notarytool store-credentials "meetsummary-notary" \
  --apple-id "you@example.com" \
  --team-id "TEAMID" \
  --password "app-specific-password"

MEETSUM_NOTARY_PROFILE=meetsummary-notary make release
```

Verify:

```bash
xcrun stapler validate dist/MeetSummary-1.0.0.dmg
spctl -a -vv --type open dist/MeetSummary-1.0.0.dmg
```

## Clean-account install gate

1. Copy the DMG to a clean macOS 15+ account/Mac.
2. Open the DMG, drag MeetSummary to Applications, launch.
3. Approve Microphone and System Audio Recording; confirm the app queries
   `kTCCServiceAudioCapture`, not Screen Recording.
4. Download the Parakeet + diarization models from onboarding.
5. Record a short meeting, process it, export Markdown, and (optionally) test Notion.
6. Quit, relaunch, and verify the meeting library and settings survive.
7. Update to a new build and confirm meeting data is preserved.
8. Report install friction, permission prompts, crashes, timing, and memory.

## Verification scripts

```bash
make verify-release   # mount/verify the DMG, version, icon, signature, Gatekeeper
make smoke-release    # verify the Release app and launch it for a few seconds
```

`verify-release` accepts a DMG or an `.app` path. `smoke-release` uses the Release app under
`.build/ReleaseDerivedData`.

## Data locations

| Data | Location |
|---|---|
| Recordings + artifacts | `~/Library/Application Support/MeetSummary/Recordings` |
| Library DB | `~/Library/Application Support/MeetSummary/library.sqlite` |
| Models | `~/Library/Application Support/MeetSummary/Models` |
| Logs | `~/Library/Logs/MeetSummary` |
| Obsidian exports | configured vault/`MeetSummary` |

Updating the app does not move these directories. “Delete all meeting data” removes recordings,
transcripts, summaries, the library, and local notes; models and Obsidian exports remain.

## Scope for this run

Developer ID signing, notarization, and the clean-account install gate were explicitly deferred by
the user. `make release` therefore produces an ad-hoc, hardened-runtime package for local testing.
Everything up to the DMG/zip, signature verification, launch smoke test, diagnostics, performance,
and backup/restore is covered locally. Notarization remains available through the same script when
a Developer ID identity and `MEETSUM_NOTARY_PROFILE` are supplied later.
