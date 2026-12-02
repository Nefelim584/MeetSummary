# MeetSummary

Local meeting transcription and summary for macOS. Microphone and system audio are captured as two
independent tracks, transcribed on-device, diarized, and summarized by a local LLM. No audio,
transcript, or summary leaves the machine.

Status: Phase 6 implemented (end-to-end SwiftUI app; app gate pending). The full phased plan lives
in [`todo.md`](todo.md).

## Quick start

```bash
make build          # swift build
make doctor         # run prerequisite checks
make app            # generate and build the SwiftUI app
make install-cli    # optional: build release CLI and install as ~/bin/meet
```

Xcode must be installed and selected:

```bash
sudo xcode-select -s /Applications/Xcode.app
sudo xcodebuild -license accept
```

See [`Scripts/README.md`](Scripts/README.md) for targets, environment overrides, and the Phase 0
test gate.

## Layout

| Path | Purpose |
|---|---|
| `Sources/MeetingCore` | Config, library, Markdown export, ASR/diarization, summaries, doctor, local LLM client |
| `Sources/meet` | `meet` CLI (`list`, `show`, `export`, `delete`, `storage`, recording/transcription) |
| `Apps/MeetingApp` | SwiftUI meeting browser, recording, processing queue, transcript/summary, settings |
| `Tests/MeetingCoreTests` | Swift Testing unit tests |
| `Scripts` | Developer documentation |
| `Prompts` | Versioned LLM prompt templates |
| `Eval` | Python evaluation scaffold (kept separate from the app) |

## Privacy

Logs never contain transcript text by default. Recordings and models live outside the repository
under `~/Library/Application Support/MeetSummary/` and `~/models/`.
