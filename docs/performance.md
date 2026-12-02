# Performance notes (16 GB Apple silicon)

Measured 2026-12-02 on:

| | |
|---|---|
| Mac | Apple M1 Pro, 8 cores, 16 GB unified memory |
| OS | macOS 26.7.3 (25G342) |
| Build | Release `meet` CLI + Release app, Xcode 27.2 |
| Meeting | 35.5 min, two 48 kHz tracks, 591 MB audio |
| Method | `/usr/bin/time -l`, `transcript.json` metrics, one model stage at a time |

This is a 35-minute proxy for the Phase 8 one-hour check. Audio stayed local; models were already
downloaded (483 MB total).

## ASR (Parakeet TDT 0.6B v3)

| Metric | Value |
|---|---|
| Audio | 4,270.8 s (71.2 min combined mic + system) |
| Model load | 29.7 s |
| Processing | 45.8 s |
| Wall time | 86.3 s |
| Real-time factor | **0.0107** |
| Peak memory footprint | **1.90 GB** |
| Peak RSS (`time -l`) | 1.37 GB |
| Cache | 0 hits, 2 misses (forced rerun) |

ASR is effectively memory-bound at under 2 GB and over 90× faster than real time on the combined
tracks.

## Diarization (pyannote community-1 CoreML)

| Metric | Value |
|---|---|
| Model load | 1.3 s |
| Reported diarization stage | 35.3 s |
| Overall `/usr/bin/time` wall | 194.3 s (background test job; 182.5 s user CPU) |
| Peak RSS | 1.30 GB |
| Speakers | 4 clusters; 190-word and 2-word clusters were noise from the co-located room |

The stage-reported time excludes some library/notes refresh and process teardown; the conservative
number for planning is the ~3.2 min overall wall.

## Summary (earlier gate run)

The 35.5-minute meeting was summarized in 193.3 s with 4 requests and 3,058 completion tokens using
Qwen3.5-4B Q6_K through `llama-server`. Memory for the LLM stage was not measured separately.

## Memory ceiling

- ASR peak: ~1.9 GB.
- Diarization peak: ~1.3 GB.
- Models unload between stages, so ASR + diarization are not resident together.
- Live captions reuse ASR while recording and unload before the offline ASR starts.
- The 4B LLM runs in a separate `llama-server` process.

On a 16 GB machine the measured local stages leave ample headroom. The one-hour extrapolation is
roughly 2.5–3 minutes of ASR and 5–6 minutes of diarization including setup; the LLM stage depends on
the summary chunk count.

## Live captions

Live captions use the same Parakeet model on 3-second windows. They add ASR/ANE load during
recording, not after it, and pause under Low Power Mode or serious/critical thermal pressure. A
dedicated live-caption performance pass is still part of the real-call gate.

## Caveats

- The ASR and diarization runs used the user's existing 35.5-minute meeting; transcript text hashes
  matched before and after, and the summary was not regenerated.
- The diarization process ran as a background job, so its wall time is pessimistic.
- No Instruments trace was captured; `/usr/bin/time -l` and the app's transcript metrics are the
  evidence.
