# Transcription (Phase 2)

Each meeting's two WAV tracks are transcribed independently with FluidAudio's Parakeet TDT
0.6B v3 CoreML model on the Apple Neural Engine. No audio or text leaves the machine.

## Pipeline

```text
meeting.json
  -> mic.wav / system.wav
  -> FluidAudio AudioConverter (16 kHz, mono, Float32)
  -> Silero VAD speech segmentation (max 18 s chunks, 0.15 s padding)
  -> Parakeet TDT 0.6B v3 (CoreML / ANE)
  -> token timings
  -> words -> segments
  -> track start offset applied -> meeting timeline
  -> transcript.json
```

Chunks shorter than the model's 1-second minimum are zero-padded. Adjacent VAD chunks can overlap
because of speech padding; duplicated boundary words with the same text and overlapping time are
removed and recorded as a `duplicateBoundary` warning.

## Models

| Model | Version | Location |
|---|---|---|
| Parakeet TDT 0.6B v3 | pinned `v3` (multilingual, 25 European languages) | `~/Library/Application Support/MeetSummary/Models/parakeet-tdt-0.6b-v3-coreml` |
| Silero VAD | `silero-vad-unified-256ms-v6.0.0` | `~/Library/Application Support/MeetSummary/Models/silero-vad-coreml` |

The first transcription downloads the models (Parakeet is roughly 470 MB) and compiles the
CoreML bundles for this machine. Later runs reuse them. Model files and caches live outside the
repository.

## Cache

Ephemeral recordings skip the audio hash and cache. For retained audio, an unannotated
`transcript.json` can be reused for 24 hours, without a separate copy of the text.
Deleting the meeting removes that cache. Old shared `TranscriptionCache` copies are
discarded on app startup, purge or meeting deletion. The key includes:

- SHA-256 of the WAV file content;
- ASR engine and pinned model version;
- model directory;
- VAD configuration/version;
- track kind and start offset.

Use `--force` to ignore the cache. A cache hit sets `cached: true` on that track and avoids loading
the ASR model entirely.

## Schema

`transcript.json` is written atomically next to `meeting.json` and re-read/validated after writing.
It contains:

- `schemaVersion`, `meetingID`, `meetingTitle`, `generatedAt`;
- `tracks`: `kind`, `startOffsetSeconds`, `durationSeconds`, `language`, `cached`, ASR metadata;
- `segments`: stable IDs, meeting-relative start/end, text, confidence, warnings;
- `words`: stable IDs, text, start/end, confidence;
- `metrics`: model load, audio duration, processing, wall time, RTF, peak footprint, cache hits;
- warnings: `noSpeech`, `lowConfidence`, `clippedAudio`, `emptyTranscript`, `missingTimestamps`,
  `chunkFailed`, `duplicateBoundary`, `suspectedHallucination`, `languageUnknown`.

Language metadata comes from Apple's local `NLLanguageRecognizer` (`ru`, `en`, `uk`, …), not from
the ASR model. Short utterances may have no reliable language.

## CLI

```bash
swift run meet transcribe <meeting-id-or-prefix>
swift run meet transcribe <id> --track mic            # one track, preserve the other
swift run meet transcribe <id> --track all --force    # ignore cache
swift run meet transcribe <id> --json                 # transcript JSON on stdout
swift run meet transcript <id> --format txt
swift run meet transcript <id> --format json
```

A full run deletes ephemeral audio after all requested stages. Use `--diarize` in that run
or pass `--keep-audio` for playback or separate diarization. `--audio-ttl-hours 24` keeps
the files until the first cleanup after expiry. Single-track runs leave the other track
available under the recording's retention policy. Progress goes to stderr, so `--json`
keeps stdout machine-readable.

## Metrics

`transcript.json` records model load time, audio duration, processing time, wall time, real-time
factor (`processing / audio`), peak physical footprint when available, and cache hit/miss counts.
On the 9-second Phase 1 test recording, the first run spent ~208 s downloading/compiling models,
then transcribed in ~0.1 s (RTF ~0.01). Cached reruns took under a second.

## Current limits

- No diarization yet: microphone is `mic`, system audio is `system`; speaker labels arrive in Phase 3.
- A silent system track yields zero segments and a `noSpeech` warning, not an error.
- Parakeet v3 does not expose a language code; language is detected locally from the text.
- If the ASR model is insufficient, evaluate the Nemotron 3.5 0.6B fallback behind `ASREngine`
  before changing the transcript schema.

## Phase 2 gate checklist

1. Run `meet transcribe <meeting-id> --keep-audio` on a test recording with both sides present.
2. Read `meet transcript <id> --format txt`; check missing words, proper names, punctuation, and
   timestamp accuracy.
3. Test Russian and English if available.
4. Report wall time, RTF, peak memory pressure, and any warnings.
5. Repeat with `--force` and without it to confirm cache behavior.
