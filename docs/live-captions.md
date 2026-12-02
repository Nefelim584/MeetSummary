# Live captions (Phase 7)

Live captions are an optional, provisional view of speech during a recording. They never replace the
offline transcript: on Stop, the live ASR engine is unloaded and the normal offline pass produces
`transcript.json`, diarization, and the summary.

## Engine decision

The live path uses the same **Parakeet TDT 0.6B v3** CoreML model as the offline pass, in sliding
windows:

- 3.0 s window, 0.5 s overlap (`LiveCaptionConfig`);
- 48 kHz capture samples, resampled to 16 kHz mono with FluidAudio's `AudioConverter`;
- one ASR request at a time, across both tracks.

A true streaming engine (Nemotron 0.6B sidecar) is deferred. It would need a separate process and
model lifecycle, while the sliding-window Parakeet path reuses the installed model and keeps the
offline and live text consistent enough for a provisional view.

## Pipeline

```text
MicrophoneCapture / SystemAudioCapture
  -> RecordingSession live callback (48 kHz mono Float)
  -> bounded LiveAudioBuffer per track (max 10 s)
  -> 3 s window / 0.5 s advance
  -> 48 -> 16 kHz mono
  -> RMS speech gate
  -> Parakeet ASR
  -> LiveTextMerger (overlap dedup)
  -> LiveCaptionEvent: volatile/final segment + metrics
```

- **Backpressure:** the per-track buffer is bounded. If ASR falls behind, the oldest samples are
  dropped and counted in `LiveCaptionMetrics.droppedSamples`.
- **Thermal/low-power:** the run loop emits `paused` and stops issuing ASR requests while Low Power
  Mode or serious/critical thermal pressure is active.
- **Silence:** windows below `minSpeechRMS` are skipped without an ASR request; a pending caption
  is finalized at the silence boundary.
- **Lifecycle:** the engine loads when a recording starts and unloads in `stop()`; the processing
  queue calls `stopLiveCaptions()` before starting the offline ASR so both models are not resident
  together.
- **Text ordering:** the newest chunk is emitted as `isFinal: false` (provisional); the previous
  chunk is finalized when the next arrives, and the last provisional chunk is finalized on Stop.
- **Dedup:** only the longest suffix/prefix word overlap (up to 12 words) is removed between
  adjacent chunks; punctuation/case are ignored for matching.

## UI

- **Live Captions** window (`Window` scene id `live-captions`), openable from the menu bar and the
  recording screen.
- Labels are `Me` / `Them` from the track, not diarization labels. No unstable speaker labels are
  presented as final.
- Provisional text is secondary/italic; finalized chunks are primary.
- Metrics line: real-time factor, last chunk latency, dropped samples.
- Settings → **Live captions** toggles the feature; default is off. The Parakeet model must already
  be downloaded (onboarding).

## Metrics

| Field | Meaning |
|---|---|
| `chunksProcessed` | successful ASR windows |
| `chunksFailed` | ASR windows that threw |
| `chunksDropped` | buffer-overflow events |
| `audioSeconds` | audio time advanced through the live pipeline |
| `processingSeconds` | ASR wall time |
| `lastChunkLatency` | wall time of the last ASR request |
| `endToEndLag` | `lastChunkLatency + windowSeconds` (caption delay estimate) |
| `realTimeFactor` | `processingSeconds / audioSeconds` |
| `droppedSamples` | 48 kHz samples dropped by the bounded buffer |
| `bufferedSeconds` | largest pending per-track buffer at the last update |

## Limitations

- No live diarization; **Me/Them** only.
- The energy gate is not Silero VAD; it trades accuracy for latency.
- Co-located participants and open speakers still bleed between tracks; use headphones and see
  `docs/diarization.md`.
- Live text is not written to disk. It is a UI artifact and is discarded when the app quits.
- The offline pass remains the source of truth; compare the live window with `transcript.json` at the
  Phase 7 gate.
- Live ASR adds CPU/ANE and memory pressure during recording. The model is loaded only while
  recording and unloaded before offline processing.

## Phase 7 gate

1. Enable Settings → Live captions and open the Live Captions window.
2. Record a real 5–10 minute call with headphones and at least one remote participant.
3. Report: end-to-end delay, readability, duplicated/missing words, dropped samples/RTF, CPU and
   memory pressure, and whether the offline transcript matches what the live window showed.
4. Stop; confirm the live engine unloads and the offline transcript/summary still pass.
5. Repeat with a different participant/language if available.
