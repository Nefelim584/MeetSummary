# Prompts

Versioned prompt templates for Phase 5 live here:

- `summary-system.txt` — shared system role;
- `summary-map.txt` — per-chunk evidence extraction;
- `summary-final.txt` — final JSON synthesis.

The executable embeds the same `phase5-v1` prompts in `SummaryPromptBuilder`; these files are the
reviewable source of truth. The default pipeline uses ~6000-token chunks, one-turn overlap,
temperature 0.15, 768 map completion tokens, 3072 final completion tokens, and a 900-second request
timeout. Chosen settings will be recorded here after both Phase 5 quality gates.
