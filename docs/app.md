# SwiftUI app (Phase 6)

The app is a normal macOS window plus a menu-bar extra. It records, processes, reviews, and exports
meetings without sending data off the machine.

## Window shell

- Sidebar: local meeting library, search, recording entry point, queue status.
- Detail: Overview, Transcript, Summary tabs.
- Toolbar: Process, Export, Copy Markdown, Settings, Open vault/logs.
- Menu bar: Start/Stop Recording, recent meetings, Open MeetSummary, Settings.
- Selection is persisted in `UserDefaults`; the last selected meeting is restored on launch.

## Onboarding

Shown on first launch and available from Settings → Diagnostics → Show Onboarding. Checks:

- microphone and system-audio permissions with deep links to System Settings;
- Parakeet ASR + pyannote diarization models, with an explicit download/verify action and progress;
- local LLM health;
- Obsidian vault writability;
- free disk space (minimum 1 GiB).

Doctor remains available for detailed diagnostics.

## Processing queue

The queue is serial: transcribe → diarize → summarize. Only one heavy job runs at a time; additional
meetings are queued. The stage, progress, elapsed time, cancel button, error, and retry are shown in
the sidebar and detail toolbar. Processing holds an idle-sleep assertion for its lifetime.

ASR and diarization engines unload when their stage ends, before the LLM request. If automatic LLM
start is enabled, the app starts `llm -s`, waits for health, and stops it after the job. A server that
was already running is attached to and not stopped.

## Transcript

- Chronological mic + system transcript with speaker colors and display names.
- Search by text or speaker.
- Click a timestamp to play the first available audio track near that time.
- Low-confidence and overlap indicators.
- Inline speaker rename; propagates to `speakers.json`, the library, `notes.md`, and an existing
  vault export.

## Summary and export

- Summary sections: summary, decisions, action-item checkboxes, open questions, warnings.
- Copy Markdown, regenerate, and export to the configured vault.
- Export reveals the file in Finder and honors the `delete audio after export` setting.

## Settings

- Vault path, recordings path display, open vault/logs.
- LLM port, context, automatic start, health check.
- ASR engine and language hint (Parakeet currently auto-detects; the hint is stored for a future
  engine).
- Delete-audio-after-export privacy option (off by default).
- Diagnostics: Doctor, onboarding, logs.

## Error handling

Inline recording errors, queue failure with retry, LLM-unavailable guidance, vault/disk errors,
permission deep links, and a general alert. Corrupt/missing meeting files are reported in the detail
pane instead of crashing.

## Accessibility and localization

Keyboard shortcuts: Record (⌘R), Process (⌘P), Export (⌘E). Buttons and transcript rows have
accessibility labels; SwiftUI dynamic type applies. English and Russian localization scaffolds are
in `Apps/MeetingApp/en.lproj` and `ru.lproj`.

## Known limitations

- Click-to-play uses one available track at the requested meeting timestamp; it does not mix mic and
  system tracks.
- Language hint is not yet consumed by Parakeet.
- Model downloads are explicit in onboarding or automatic on first ASR/diarization use; there is no
  resumable download UI beyond the underlying FluidAudio downloader.
- App-level automated tests and XCUITest are Phase 6 final-step work after the user gate.

## Phase 6 gate

Use 2–3 real meetings end to end:

1. onboarding/recording;
2. process to transcript + diarization + summary;
3. review/rename/search/play;
4. export to Obsidian and reveal;
5. check queue cancel/retry, settings, menu bar, and memory pressure.

Report crashes, confusing states, missing features, timing, and memory use.
