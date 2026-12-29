# Capture design (Phase 1)

MeetSummary records a meeting as **two independent WAV files** and never mixes them:

| Track | Source | Format | Default speaker |
|---|---|---|---|
| `mic.wav` | `AVAudioEngine` input tap | 48 kHz, mono, 16-bit PCM | Me |
| `system.wav` | Core Audio process tap | 48 kHz, stereo, 16-bit PCM | Them |

Keeping the tracks separate gives 1:1 calls speaker separation for free and avoids clock-drift
alignment between a microphone and the output device.

## Per-meeting layout

```text
~/Library/Application Support/MeetSummary/Recordings/<meeting-uuid>/
  mic.wav
  system.wav
  meeting.json
```

`meeting.json` is written atomically at start and again at stop. It stores the schema version,
meeting ID/title/timestamps, app and macOS versions, status, duration, track formats, frame-derived
durations, first host times, and start offsets. Partial failures keep the directory and mark the
meeting `failed` with an error string.

## Microphone path

1. Request microphone TCC authorization through `AVCaptureDevice.requestAccess`.
2. Install a tap on `AVAudioEngine.inputNode` with the hardware input format.
3. Convert every tap buffer to 48 kHz mono float with `AVAudioConverter`.
4. Convert float samples to 16-bit PCM and append them to `WAVFileWriter`.
5. Capture the first buffer's `AVAudioTime.hostTime` for alignment metadata.

## System-audio path

1. Create a private `CATapDescription(stereoGlobalTapButExcludeProcesses: [])` and
   `AudioHardwareCreateProcessTap`.
2. Read the tap UID and tap `AudioStreamBasicDescription`.
3. Create a private aggregate device containing the tap:
   `kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID]]`.
4. Ask the aggregate for 48 kHz input format. If the tap format is not 48 kHz, request a 48 kHz
   aggregate stream format; if the HAL refuses, fail with an actionable error instead of writing a
   mislabeled WAV.
5. Register `AudioDeviceCreateIOProcIDWithBlock`, start the device, convert the input buffer list
   (float32 or int16, interleaved or non-interleaved) to interleaved 16-bit PCM, and append to
   `WAVFileWriter`.
6. Capture the first IOProc host time from `AudioTimeStamp.mHostTime`.

There is **no ScreenCaptureKit fallback** in v1. The plan deliberately chose the Core Audio tap;
if tap creation or format negotiation fails, the app reports the OSStatus and the required
permission instead of silently switching capture paths.

## Permissions

- Microphone: `kTCCServiceMicrophone`, System Settings → Privacy & Security → Microphone.
  Checked through `AVCaptureDevice.authorizationStatus(for: .audio)`.
- System audio: `kTCCServiceAudioCapture`, shown in the same System Settings pane under
  Screen & System Audio Recording. This is **not** Screen Recording; `CGPreflightScreenCaptureAccess`
  does not reflect it. macOS has no public preflight or request API, so the app reads and requests
  `kTCCServiceAudioCapture` through the private TCC SPI; if that SPI is unavailable, recording
  proceeds and macOS prompts when the first aggregate-device IOProc is created.
- `NSMicrophoneUsageDescription` and `NSAudioCaptureUsageDescription` are in the app Info.plist.
- The app shows deep links on the recording screen, onboarding, and the Doctor screen.

### Ad-hoc signing and TCC

TCC pins a grant to the app's designated requirement. An ad-hoc signature normally embeds the
build's `cdhash`, so every rebuild invalidates Microphone and System Audio Recording grants even
though the System Settings toggle still looks enabled. TCC logs show this as
`Failed to match existing code requirement`.

`make app` therefore re-signs the finished bundle with `Scripts/MeetingApp.requirements`, which
fixes the designated requirement to `identifier "com.nefelim584.MeetSummary"` and keeps grants
across rebuilds. Build through `make app`, not a bare Xcode Run, when testing permissions. After
switching to this requirement once, reset stale grants and re-approve:

```bash
make reset-permissions
```

Then relaunch the app and grant Microphone and System Audio Recording. Do not use
`CGPreflightScreenCaptureAccess` for system audio; it checks a different service.

## Interruptions and termination

- For interruptions we stop both captures, finalize both WAV headers, write `meeting.json`, and
  show a warning instead of leaving corrupt files.
- Microphone route changes are observed through `AVAudioEngineConfigurationChange`.
- Output device changes are observed through `kAudioHardwarePropertyDefaultOutputDevice`.
- Idle system sleep is blocked with an `IOPMAssertion` while recording.
- `AppDelegate.applicationWillTerminate` calls `RecordingSession.stopForTermination()`.

## Limits and checks

- Refuse to start with less than **1 GiB** free space.
- WAV data is limited to the 4 GB RIFF size; longer sessions must be split in a later phase.
- The system track must negotiate 48 kHz; otherwise capture fails explicitly.
- Raw `mic.wav` and `system.wav` are saved untouched on disk. Reference-based acoustic echo
  cancellation (`AcousticEchoCanceller`) uses `system.wav` (and the live system stream) to cancel
  speaker bleed from the microphone track during live captions, transcription, and mic diarization.
  Headphones still give the cleanest separation during simultaneous overlapping speech.
- The microphone track is assumed to be one speaker (`me`). A shared-room microphone records every
  local voice without separating them; use headphones per participant and `--diarize-mic` for
  several people on one mic (not exposed in the app yet). See `docs/diarization.md`.
- No transcript text is written to logs.

## Manual test checklist (Phase 1 gate)

1. **1:1 call with headphones.** Start the app, record 3–5 minutes, stop. Verify both WAV files
   exist and play, both sides are present, and there is no echo/duplication.
2. **Mic only.** Play no system audio; confirm `mic.wav` has speech and `system.wav` is silent.
3. **System only.** Play a podcast without speaking; confirm `system.wav` has audio and `mic.wav`
   is silent.
4. **30-minute drift check.** Record a long call with a visible clock; compare the two tracks and
   `meeting.json` offsets. Report drift and file sizes.
5. **Termination.** Start recording, quit the app, relaunch, and confirm `meeting.json` and both
   WAV headers were finalized.
