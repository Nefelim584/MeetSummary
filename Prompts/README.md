# Prompts

Versioned prompt templates for Phase 5 live here:

- `summary-system.txt` — shared system role;
- `summary-map.txt` — per-chunk evidence extraction;
- `summary-final.txt` — final JSON synthesis.

The executable embeds the same `phase5-v1` prompts in `SummaryPromptBuilder`; these files are the
reviewable source of truth. The default pipeline uses ~6000-token chunks, one-turn overlap,
temperature 0.15, 768 map completion tokens, 3072 final completion tokens, and a 900-second request
timeout.

Gate 1 passed without changes: chunk size ~6000 tokens, one-turn overlap, temperature 0.15,
768 map tokens, 3072 final tokens, and the phase5-v1 prompts are kept. A synthetic 45-minute
map-reduce smoke used 3 chunks and 4 requests (106 s on the M1 Pro). Gate 2 on a real 45–60 minute
meeting is still pending.
