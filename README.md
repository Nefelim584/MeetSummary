<div align="center">

<img src="docs/assets/hero.svg" alt="MeetSummary — local meeting transcription, diarization, and summaries for macOS" width="100%">

<br><br>

![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?style=for-the-badge&logo=apple&logoColor=white)
![Swift 6](https://img.shields.io/badge/Swift-6.0-F05138?style=for-the-badge&logo=swift&logoColor=white)
![Local-first](https://img.shields.io/badge/local--first-100%25-6C5CE7?style=for-the-badge)
![Swift Testing](https://img.shields.io/badge/tests-Swift%20Testing-2ED573?style=for-the-badge)
![Notion](https://img.shields.io/badge/Notion-opt--in-000000?style=for-the-badge&logo=notion&logoColor=white)
![License](https://img.shields.io/github/license/Nefelim584/MeetSummary?style=for-the-badge&logo=apache&logoColor=white)

**Record a meeting. Get a transcript, speakers, decisions, and action items — without sending audio to a cloud.**

</div>

---

## What MeetSummary is

MeetSummary is a native macOS app and CLI for local meeting intelligence. It captures the
microphone and system audio as **two independent tracks**, transcribes them on-device with
**Parakeet TDT 0.6B**, separates remote speakers with **pyannote community-1**, and writes a
structured summary with a **local Qwen 4B** model through `llama.cpp` by default.

The result is a normal Markdown note in your Obsidian vault, a browsable local meeting library,
and an optional Notion handoff. There is no account, no telemetry, and no cloud ASR.

> **Privacy model:** audio processing always runs locally. Summaries are local by default.
> A remote LLM receives meeting text only after opt-in. Notion export is a separate opt-in.
> Neither sends audio. Model downloads and provider connection checks also use the network.

## Why it feels different

| | MeetSummary | Typical meeting recorder |
|---|---|---|
| Audio path | Two tracks, never mixed | One mixed stream |
| ASR | Parakeet 0.6B on Apple silicon / ANE | Cloud API |
| Diarization | pyannote community-1, local CoreML | Cloud |
| Summary | Local Qwen 4B or your chosen API / GPU server | Cloud LLM |
| Storage | Your Mac + your Obsidian vault | Vendor account |
| Live captions | Optional sliding-window ASR | Usually cloud |
| Export | Markdown, Obsidian, Notion (opt-in) | Vendor lock-in |

## Architecture

```mermaid
flowchart LR
    subgraph Capture
        MIC["Microphone<br/>48 kHz mono"]
        SYS["System audio tap<br/>48 kHz stereo"]
    end

    subgraph Core
        REC["RecordingSession<br/>state machine + WAV"]
        ASR["Parakeet TDT 0.6B<br/>CoreML / ANE"]
        DIAR["pyannote community-1<br/>CoreML"]
        LLM["Qwen3.5 4B<br/>llama.cpp via llm"]
        LIB["Meeting library<br/>SQLite + artifacts"]
    end

    subgraph Output
        MD["Markdown / Obsidian"]
        LIVE["Live captions<br/>provisional"]
        NOTION["Notion export<br/>opt-in cloud"]
    end

    MIC --> REC
    SYS --> REC
    REC --> ASR
    ASR --> DIAR
    DIAR --> LLM
    LLM --> LIB
    LIB --> MD
    REC -. sliding windows .-> LIVE
    LLM -. explicit token .-> NOTION
```

The two tracks are deliberate. The microphone is **Me**, the system track is **Them**. For a
two-person remote call, speaker separation is free; for group calls, the diarizer labels the system
track. No clock-drift alignment between a microphone and the output device is required.

### Memory strategy

```mermaid
flowchart LR
    A["ASR loaded"] -->|unload| B["Diarization loaded"]
    B -->|unload| C["LLM loaded"]
    C -->|stop server| D["Idle"]
```

Models are loaded sequentially on a 16 GB machine. Live captions reuse the ASR model and unload it
before the offline pass starts.

## Live captions

Optional, opt-in, and explicitly provisional: the live window shows a rolling Parakeet transcript
while recording; the offline pass remains the source of truth.

```mermaid
sequenceDiagram
    participant Capture
    participant Buffer as Ring buffer
    participant ASR as Parakeet
    participant UI as Live window
    Capture->>Buffer: 48 kHz frames
    Buffer->>ASR: 3 s window / 0.5 s overlap
    ASR-->>UI: volatile + final segments
    Note over Capture,UI: On Stop, live ASR unloads and offline transcription runs again.
```

Enable it in **Settings → Live captions**. Design details and limits are in
[`docs/live-captions.md`](docs/live-captions.md).

## Privacy model

| Path | Where it goes | Default |
|---|---|---|
| Microphone / system audio | Local disk only | Always |
| ASR and diarization | Local CPU / ANE / GPU | Always |
| Summary | Local by default; optional provider receives title, speaker names, transcript text and intermediate notes | Remote off |
| Model download | Model host → `~/Library/Application Support` | First use |
| Obsidian export | Local vault folder | On demand |
| Notion export | `api.notion.com` (text: title, summary, transcript) | Off; explicit token + toggle |

There is no analytics, no crash upload, and no cloud fallback. Logs redact transcript text.

### Optional summary providers

In **Settings → LLM Provider**, select OpenAI-compatible / Self-hosted GPU, Anthropic, or Ollama.
Enter the API base URL, authentication and context window. Test the connection to list models,
or enter a model ID manually. **Save & use provider** stores credentials in the macOS Keychain.
The app confirms external text transfer before processing. Selecting Local restores managed
`llama.cpp`. CLI flags, self-hosted examples and HTTP risks: [summarization](docs/summarization.md).

## Quick start

```bash
# 1. Build and check the machine
make build
make doctor

# 2. Build, sign, install/update /Applications/MeetSummary.app
make app
open /Applications/MeetSummary.app

# 3. Optional: install the CLI as ~/bin/meet
make install-cli

# 4. Release package (DMG + zip; ad-hoc without a Developer ID identity)
make release
make verify-release
make smoke-release
```

The app asks for **Microphone** and **System Audio Recording** the first time you record. Use
headphones for the cleanest two-track capture; shared-room speakers bleed across tracks.

> Development builds are ad-hoc signed. `make app` re-signs them with a stable designated
> requirement so TCC grants survive rebuilds. If permissions were granted before that change, run
> `make reset-permissions` and re-approve once.

## Notion connector

The Notion desktop app does **not** expose a local API. MeetSummary supports two paths:

| Mode | What happens | Needs |
|---|---|---|
| **Copy & Open in Notion** | Copies the Markdown note and opens Notion; you paste | Nothing |
| **Notion API export** | Creates a page under a parent page with summary, action items, and transcript | Integration token + parent page ID |

For API export: create an integration at `notion.so/my-integrations`, share the parent page with
it, then paste the parent page ID and token in **Settings → Notion**. Enable
**Allow Notion cloud export** and use **Export to Notion…** from the meeting menu.

Setup, block mapping, rate limits, and privacy notes are in [`docs/notion.md`](docs/notion.md).

Release signing, notarization, DMG packaging, and the clean-account checklist are in
[`docs/release.md`](docs/release.md).

## Features

- Two-track WAV capture with host-time alignment and a recording state machine.
- Local Parakeet ASR with word timestamps, VAD chunking, and a transcript cache.
- pyannote diarization, stable speaker registry, inline rename, and echo detection.
- Local Qwen summary with decisions, action items, open questions, and timestamps.
- Meeting library, transcript search, timestamp click-to-play, and Markdown/Obsidian export.
- Optional live captions window with `Me`/`Them` labels and RTF/latency metrics.
- Temporary WAVs by default: deleted after transcription and speaker labeling. Unfinished
  recordings expire after 24 hours (cleanup on launch and hourly in the app). Playback retention
  and `meet backup --include-audio` are opt-in. See [retention and cleanup](docs/library.md).
- Notion cloud export plus a clipboard-first local handoff.
- A colorful native SwiftUI shell with menu-bar recording, diagnostics/log export, settings
  backup, and CLI `meet backup` / `meet restore`.

## Repository map

| Path | Purpose |
|---|---|
| `Sources/MeetingCore` | Capture, ASR, diarization, summaries, library, export, Notion |
| `Sources/meet` | `meet` CLI (`recordings`, `transcribe`, `diarize`, `summarize`, `export`) |
| `Apps/MeetingApp` | SwiftUI app, live captions, settings, onboarding, menu bar |
| `Tests/MeetingCoreTests` | Swift Testing suites, including opt-in model tests |
| `Prompts` | Versioned summary prompt templates |
| `docs` | Capture, transcription, diarization, summary, library, Notion, live captions |
| `Scripts` | Build/signing notes and the macOS designated requirement |

## Documentation

- [Capture](docs/capture.md) — two-track Core Audio / AVAudioEngine design, TCC, permissions.
- [Transcription](docs/transcription.md) — Parakeet, VAD, chunking, cache, schema.
- [Diarization](docs/diarization.md) — speaker assignment, overlap, echo, co-located limits.
- [Summarization](docs/summarization.md) — chunking, prompts, validation, LLM lifecycle.
- [Library](docs/library.md) — SQLite schema, Markdown, Obsidian export, deletion.
- [Live captions](docs/live-captions.md) — sliding-window ASR, metrics, limits, gate.
- [Notion](docs/notion.md) — integration token, parent page, block mapping, privacy.
- [App shell](docs/app.md) — onboarding, queue, transcript/summary UI, settings.
- [Performance](docs/performance.md) — 16 GB ASR/diarization measurements and memory ceiling.

## Development

```bash
make test          # swift test (Swift Testing)
make app           # XcodeGen + xcodebuild + stable re-sign + update /Applications
make doctor        # machine / permissions / LLM checks
make version       # version + paths
make clean         # remove build products
```

The real-model integration tests are opt-in:

```bash
MEETSUM_RUN_SAY_INTEGRATION=1 swift test      # offline ASR with say-generated audio
MEETSUM_RUN_LIVE_INTEGRATION=1 swift test     # live caption pipeline with Parakeet
```



## Status

| Phase | Scope | State |
|---|---|---|
| 0–5 | Bootstrap, capture, ASR, diarization, library, summaries | Complete |
| 6 | Full SwiftUI app, permissions, queue, library, transcript/summary UI | Complete |
| 7 | Optional live captions (sliding-window Parakeet) | Complete; second-call gate deferred |
| Post-7 | Notion connector, audio deletion, colorful UI refresh, README | Complete; live Notion token test pending |
| 8 | Identity, Release packaging, diagnostics, performance, backup/restore, smoke tests | Complete for local scope; signing/notarization/clean-account deferred |

Known limits: co-located speakers need headphones; live captions are provisional and pause under
Low Power Mode/thermal pressure; Notion export requires an integration token; there is no AEC or
true streaming ASR yet. Release details are in [docs/release.md](docs/release.md).

## License

Licensed under the [Apache License, Version 2.0](LICENSE). See [NOTICE](NOTICE) for attribution.
Third-party dependencies keep their own licenses.

---

<div align="center">
  <sub>Built for a 16 GB Apple silicon Mac. Audio stays home.</sub>
</div>
