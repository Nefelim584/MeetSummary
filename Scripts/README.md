# Scripts and developer commands

All commands are run from the repository root.

## Prerequisites

- Xcode 26 or newer, installed, selected, and its license accepted:

  ```bash
  sudo xcode-select -s /Applications/Xcode.app
  sudo xcodebuild -license accept
  ```

- XcodeGen:

  ```bash
  brew install xcodegen
  ```

- `llm` wrapper at `~/bin/llm` (override with `MEETSUM_LLM_BIN`) and the Qwen3.5-4B Q6_K GGUF at
  `~/models/Qwen3.5-4B-Uncensored-HauhauCS-Aggressive-Q6_K.gguf` (override with
  `MEETSUM_LLM_MODEL`).

## Make targets

| Target | Action |
|---|---|
| `make build` | `swift build` |
| `make test` | `swift test` |
| `make app` | `xcodegen generate` + `xcodebuild` Debug build, re-sign, install/update `$(APP_INSTALL_DIR)/MeetSummary.app` (default `/Applications`) |
| `make install-app` | Copy the existing Debug build to `$(APP_INSTALL_DIR)` without rebuilding |
| `make doctor` | `swift run meet doctor` |
| `make version` | `swift run meet version` |
| `make install-cli` | Build release CLI and install as `~/bin/meet` |
| `make release` | Build a Release DMG/zip; signs/notarizes when credentials exist |
| `make verify-release` | Mount a DMG or app, check version/icon/signature/Gatekeeper |
| `make smoke-release` | Launch the Release app briefly and verify it stays running |
| `make reset-permissions` | Reset TCC grants for MeetSummary after a signing-identity change |
| `make clean` | Remove SwiftPM and Xcode build products |

## CLI

```bash
swift run meet version [--json]
swift run meet doctor [--json] [--start-llm]
swift run meet llm check [--json] [--start] [--prompt "..."]

# Start the local server manually:
llm -s -Q4u -p 8090 -c 16384 -g 32 -t 8

# One-shot health check plus a prompt against an already running server:
swift run meet llm check --prompt "Reply with one word: ok"

# Let the CLI start a temporary server, check it, send a prompt, and stop it:
swift run meet llm check --start --prompt "Reply with one word: ok"

# Inspect local recordings:
swift run meet recordings list [--json]
swift run meet recordings show <meeting-id-or-prefix> [--json]

# Meeting library and Obsidian export:
swift run meet list [--json] [--limit N]
swift run meet show <meeting-id-or-prefix> [--json]
swift run meet export <meeting-id-or-prefix> [--output PATH] [--delete-audio] [--no-reveal] [--json]
swift run meet delete <meeting-id-or-prefix> --yes [--keep-files] [--delete-export]
swift run meet storage [--json]

# Backup and restore meeting data (quit the app before restoring):
swift run meet backup --output ~/Desktop/MeetSummary-backup.tar.gz
swift run meet restore ~/Desktop/MeetSummary-backup.tar.gz --yes

# Local summary:
swift run meet summarize <meeting-id-or-prefix> [--force] [--dry-run]
swift run meet summarize <meeting-id-or-prefix> --start-llm
swift run meet summarize <meeting-id-or-prefix> --llm-url http://127.0.0.1:8090

# Transcribe with the local Parakeet v3 model:
swift run meet transcribe <meeting-id-or-prefix> [--track mic|system|all] [--force] [--json]
swift run meet transcribe <meeting-id-or-prefix> --diarize
swift run meet transcribe <meeting-id-or-prefix> --one-to-one
swift run meet transcript <meeting-id-or-prefix> [--format txt|json]

# Diarize an existing transcript:
swift run meet diarize <meeting-id-or-prefix> [--diarize-mic] [--one-to-one] [--json]
swift run meet rename-speaker <meeting-id-or-prefix> spk_0 "Alice"
```

Diarization modes, speaker IDs, overlap handling, and the Phase 3 gate checklist are in
[`docs/diarization.md`](../docs/diarization.md). Library schema, Markdown format, collision
handling, and the Phase 4 gate checklist are in [`docs/library.md`](../docs/library.md).
Summary schema, chunking, validation, and the Phase 5 gates are in
[`docs/summarization.md`](../docs/summarization.md). The app shell, onboarding, processing queue,
transcript/summary UI, and Phase 6 gate are in [`docs/app.md`](../docs/app.md).

Transcription models live under `~/Library/Application Support/MeetSummary/Models`; track caches
live under `~/Library/Application Support/MeetSummary/TranscriptionCache`. Parse/word/cache details
are in [`docs/transcription.md`](../docs/transcription.md).
After changing the CLI, run `make install-cli` to refresh `~/bin/meet`.

The real-model `say` integration test is opt-in:

```bash
MEETSUM_RUN_SAY_INTEGRATION=1 swift test
```

`doctor` exits non-zero only when a check fails; warnings (for example an LLM server that is not
running yet) do not fail the command.

## App signing and permissions

The app is ad-hoc signed for local development, but `make app` re-signs the finished bundle with
`Scripts/MeetingApp.requirements` so the designated requirement is the bundle ID instead of a
per-build `cdhash`. It then installs the bundle to `/Applications/MeetSummary.app` (override with
`APP_INSTALL_DIR=...`) and re-registers it with LaunchServices. If the previous copy is still
running, quit and reopen it to pick up the update. This keeps TCC grants across rebuilds. Build
through `make app` rather than a bare Xcode Run when testing permissions. If permissions were
granted before this requirement was introduced, reset them once:

```bash
make reset-permissions
```

Relaunch the app, then approve Microphone and System Audio Recording. If a grant still looks enabled
in System Settings but the app reports denied, reset that service and re-approve; TCC keeps the old
code requirement until it is reset.

## Environment overrides

| Variable | Default | Meaning |
|---|---|---|
| `MEETSUM_APP_SUPPORT` | `~/Library/Application Support/MeetSummary` | Base app-support directory |
| `MEETSUM_RECORDINGS_DIR` | `<app-support>/Recordings` | Recording output |
| `MEETSUM_MODELS_DIR` | `<app-support>/Models` | ASR/diarization model cache |
| `MEETSUM_LOGS_DIR` | `~/Library/Logs/MeetSummary` | Rotating log files |
| `MEETSUM_VAULT_DIR` | `~/Documents/Obsidian Vault` | Obsidian export target |
| `MEETSUM_LLM_BIN` | `~/bin/llm`, then `PATH` | `llm` launcher |
| `MEETSUM_LLM_HOST` | `127.0.0.1` | Server host |
| `MEETSUM_LLM_PORT` | `8090` | Server port |
| `MEETSUM_LLM_CONTEXT` | `16384` | Context size (`-c`) |
| `MEETSUM_LLM_GPU_LAYERS` | `32` | Offloaded layers (`-g`) |
| `MEETSUM_LLM_THREADS` | `8` | Threads (`-t`) |
| `MEETSUM_LLM_MODEL` | Qwen3.5-4B Q6_K path | GGUF file |
| `MEETSUM_LLM_PRESET` | `-Q4u` | `llm` model preset |

## Phase 0 user test gate

1. `make doctor` — report failed checks and warnings.
2. In a second terminal, start the server:

   ```bash
   llm -s -Q4u -p 8090 -c 16384 -g 32 -t 8
   ```

3. In the first terminal:

   ```bash
   swift run meet llm check --prompt "Reply with one word: ok"
   ```

Report which checks fail, whether the server answers, and the observed tokens/second.
