# Meeting library and Obsidian export (Phase 4)

The library is a local SQLite database opened through GRDB. It indexes recording directories and
keeps the fields needed by the CLI and the future meeting browser. No content leaves the Mac.

## Location

```text
~/Library/Application Support/MeetSummary/library.sqlite
```

The database is separate from recordings. `MEETSUM_APP_SUPPORT` moves both the database and the
default recordings directory.

## Schema v1

| Table | Contents |
|---|---|
| `meetings` | title, created/updated, duration, status, processing status, directory, participants, artifact paths, ASR/diarization/LLM versions |
| `tracks` | microphone/system file, format, duration, start offset |
| `speakers` | stable speaker IDs, display names, colors, track, first appearance |
| `artifacts` | transcript/speakers/summary/notes/export path, status, model version, update time |

Indexed fields include `created_at`, `status`, `title`, `transcript_path`, `summary_path`, and
artifact lookups by meeting/kind.

`processing_status` values are `recording`, `failed`, `cancelled`, `finished`, `transcribed`,
`diarized`, `summarized`, or `exported`.

## Synchronization and migrations

On app launch and at the start of library-aware CLI commands, every `meeting.json` under
`Recordings/` is imported into the database. Import is idempotent: meetings are upserted, tracks are
replaced, speakers come from `speakers.json` (or are derived from transcript labels), and artifact
paths/statuses are refreshed. An existing export artifact is preserved.

GRDB migrations are registered in `MeetingLibrary`; schema changes must add a new migration, never
edit v1 in place.

## Export

```bash
meet list
meet show <id>
meet export <id>                        # vault/MeetSummary/<date> <title>.md
meet export <id> --output ~/Desktop/meeting.md
meet export <id> --delete-audio         # off by default
meet storage
meet delete <id> --yes
```

- The canonical copy is `notes.md` inside the recording directory.
- The Obsidian copy goes to `<vault>/MeetSummary/`.
- `--no-reveal` suppresses Finder reveal.
- `--delete-audio` is opt-in and removes only `mic.wav`/`system.wav` after a successful export.
- The app writes WAVs to disk during capture. By default, Process removes them after transcription
  and speaker labeling, before summary generation. It records `audioDeletedAt` in `meeting.json`;
  transcript, speakers, summary, and notes remain. A failed or interrupted job can retry from
  audio until cleanup, or from the saved transcript after audio deletion.
- `meet purge-audio --yes` removes expired tracks. The app sweeps on launch and hourly while
  open. Unfinished default recordings and orphaned capture tracks expire 24 hours after the
  last audio write. No background service runs when the app is closed.
- `meet purge-audio --all --yes` also removes **unprocessed, kept, and pre-upgrade audio**
  immediately. Active capture and processing jobs are skipped. Automatic sweeps leave pre-upgrade
  meetings alone. Deletion unlinks local files; it cannot erase snapshots or older backups.
- `meet storage` reports database, recording, audio, and exported Markdown sizes.
- `meet delete` requires `--yes`. It removes the recording directory and database rows by default;
  the external Obsidian file is kept unless `--delete-export` is passed.

### Frontmatter

```yaml
---
title: "Meeting title"
date: 2026-12-01T13:16:10Z
duration: "09:14"
meeting_id: "…"
source: MeetSummary
participants:
  - "Alice"
tags:
  - meeting
  - meetsummary
---
```

Section order is stable: Summary, Decisions, Action items, Open questions, Transcript. Summary
placeholders remain until Phase 5 writes `summary.json`. Transcript lines are chronological across
both tracks and use speaker display names and `HH:MM:SS` timestamps.

### Filenames and collisions

Filenames are `yyyy-MM-dd <sanitized title>.md`; characters forbidden on macOS are replaced, leading
dots are removed, and names are capped at 100 characters. Writes are atomic.

If the target exists:

- a previous MeetSummary export for the same `meeting_id` is replaced;
- any other file is preserved and the new export gets a ` (2)`, ` (3)`, … suffix.

`notes.md` is always the app-owned local note and is replaced atomically.

## Rename propagation

`meet rename-speaker <id> <speaker-id> "Name"` updates:

1. `speakers.json`;
2. the database speaker row and participants list via resync;
3. `notes.md` and the previously recorded vault export, if either exists.

Transcription and diarization commands also refresh the library and any existing notes/export.

## Backup and restore

```bash
meet backup --output ~/Desktop/MeetSummary-backup.tar.gz
meet restore ~/Desktop/MeetSummary-backup.tar.gz --yes
```

- Backup archives `Recordings/` and a consistent `library.sqlite` snapshot (SQLite `.backup`),
  excluding WAVs, models, logs, exports, and the legacy transcription cache. Use
  `meet backup --include-audio` only if you intend to archive raw recordings. A default
  backup cannot restore an unprocessed meeting's audio. Backup never deletes the originals.
- Restore replaces recordings/database when present in the archive, with rollback on failure.
  Quit MeetSummary first; the app must not hold the database open.
- Settings JSON is exported/imported separately from **Settings → Diagnostics** (Notion token
  excluded).

## Doctor

`meet doctor` checks that the app-support directory (database parent) is writable, in addition to
the existing recordings, logs, and vault checks.

## Gate result

The Phase 4 user gate passed. Formatting, frontmatter, timestamps, speaker renames, re-export,
library commands, and storage output required no changes.

## Phase 4 gate checklist

1. Export a real meeting: `meet export <id>`; confirm Finder reveals the file.
2. Open it in Obsidian; check frontmatter, section order, participants, timestamps, and transcript
   speaker names.
3. Rename a speaker; confirm `notes.md` and the vault copy update.
4. Re-export and confirm the same file is replaced, not duplicated.
5. Check `meet list`, `meet show <id>`, and `meet storage` output.
6. Report formatting issues or Obsidian rendering problems.
