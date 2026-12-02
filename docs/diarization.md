# Diarization and speaker merge (Phase 3)

Phase 3 assigns speaker labels to the existing Parakeet transcript. It does not re-transcribe.

## Modes

| Mode | CLI | Mic labels | System labels | Diarizer |
|---|---|---|---|---|
| Remote meeting (default) | `meet diarize <id>` / `meet transcribe <id> --diarize` | `me` | `spk_0`, `spk_1`, … | pyannote community-1 on system track |
| 1:1 fast path | `--one-to-one` | `me` | `them` | skipped |
| In-person | `--diarize-mic` | `mic_spk_0`, … | `spk_0`, … | both tracks |

The 1:1 fast path downloads no diarization model and completes in milliseconds. It is the intended
path for a two-person remote call. Use the default diarizer for group calls and `--diarize-mic` when
several people share one microphone.

## Pipeline

```text
transcript.json
  -> load system/mic track audio (16 kHz mono)
  -> pyannote community-1 offline diarization
     segmentation (powerset) + WeSpeaker embeddings + PLDA + VBx
  -> raw speaker turns
  -> clamp/filter turns to [0, track duration]; drop invalid/NaN turns
  -> canonical IDs ordered by first appearance: spk_0, spk_1, ...
  -> word-level max-overlap assignment
  -> split ASR segments at speaker changes
  -> speaker stats + speakers.json
  -> transcript.json (schema 2)
```

- Every word gets a label. If a word has no temporal overlap, the nearest diarization turn is used
  with a low-confidence marker.
- `overlapRatio` records how much of a word overlaps a different speaker.
- Segments with speaker overlap get an `[overlap]` marker in text output; uncertain assignments get
  `[low confidence]`.
- Segment IDs are rebuilt per track after splitting; IDs are stable for the resulting transcript.
- Multichannel system audio is downmixed by `AudioConverter` to 16 kHz mono before diarization.

## Speaker registry

`speakers.json` next to `transcript.json`:

- `id`: `me`, `them`, `spk_N`, `mic_spk_N`;
- `displayName`;
- `color` from a fixed palette;
- `track`;
- `firstSeen` in meeting time.

Canonical system/mic speaker IDs are ordered by first appearance in the diarization output. Renames
are preserved across re-runs by matching the stable ID:

```bash
meet rename-speaker <meeting-id> spk_0 "Alice"
```

`speakerStats` in `transcript.json` records talk time, turns, and word count per speaker for the UI
and summary prompts.

## Echo warning

If a significant fraction of microphone words also appears in the system transcript at nearly the
same time, the transcript gets an `echoSuspected` warning. Headphones remain required; the warning
is a safety net, not echo cancellation.

### Co-located participants (Phase 6 gate observation)

A 4-person hybrid meeting with two participants in the same room exposed a capture limitation, not
a diarization regression:

- the room microphone records every local voice, but the mic track is labelled `me`; v1 does not
  diarize local speakers;
- the second local participant's microphone and speakers put the same speech into `system.wav`, so
  the voice appears in both tracks;
- the system track cannot tell the local participant's speaker playback from the remote voices;
- the echo detector still fired: `transcript.json` contains `echoSuspected` with
  `microphone track appears to contain duplicated system audio`.

v1 rules: every participant in a shared room must use headphones, and one room microphone cannot
separate local speakers. For in-person recordings with several people on one microphone, rerun
diarization with `--diarize-mic`; the app does not expose that option yet. Do not treat the mic
track as a single person when recording a room.

## Models

`pyannote community-1` offline models are downloaded under
`~/Library/Application Support/MeetSummary/Models/speaker-diarization-coreml`. The first run compiles
the CoreML bundles; later runs reuse the cache. Model loading is sequential: ASR is unloaded before
diarization starts.

## Limitations

- Similar voices and heavy overlap can still be confused.
- Very short turns may inherit the nearest speaker.
- Mic and system speaker registries are separate; the same person on both tracks is not
  automatically unified.
- Diarization quality depends on clean, headphone-recorded tracks.
- No live diarization labels; that remains UI-only in Phase 7.

## Gate result

The Phase 3 user gate passed for the three scenarios; no threshold changes were required. Defaults
are kept: overlap marker above 0.2, low-confidence speaker below 0.5, echo warning from 5 matching
words. The first Phase 6 real meeting (4 participants, 2 co-located) confirmed the co-located
limitation above; it was a capture-setup issue, not a threshold regression.

## Phase 3 gate checklist

1. **3-person remote call** with headphones: run `meet transcribe <id> --diarize`, inspect
   `meet transcript <id> --format txt`; report label accuracy on non-overlapping speech, confused
   pairs, missed speakers, and overlap markers.
2. **1:1 call**: `meet diarize <id> --one-to-one`; verify `me`/`them`, no diarizer download, and
   correct `speakers.json`.
3. **2-person in-person** recording: `meet diarize <id> --diarize-mic`; verify `mic_spk_*` labels.
4. Rename a speaker and confirm the name survives a re-run and appears in text output.
5. Report wall time, diarization model load time, memory pressure, and any echo warning.
