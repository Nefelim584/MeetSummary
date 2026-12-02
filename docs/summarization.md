# Local summarization (Phase 5)

Summary generation uses the installed `llm` wrapper and its OpenAI-compatible llama-server. Audio
and text stay on the Mac.

## Command

```bash
meet summarize <id>                 # fail if no server is reachable
meet summarize <id> --start-llm     # start a temporary server and stop it afterwards
meet summarize <id> --llm-url http://127.0.0.1:8090
meet summarize <id> --dry-run       # chunk count and token estimate only
meet summarize <id> --force         # replace summary.json
```

The default config is `llm -s -Q4u -p 8090 -c 16384 -g 32 -t 8`, overridable with the
`MEETSUM_LLM_*` environment variables and `--llm-url`.

## Pipeline

```text
transcript.json + speakers.json
  -> chronological speaker turns, word data dropped
  -> per-turn cap 1800 chars; token estimate = chars / 4
  -> chunks ~6000 tokens with one-turn overlap
  -> one map request per chunk (plain evidence notes)
  -> one final request: JSON summary/decisions/action_items/open_questions
  -> parse, validate, one repair retry
  -> summary.json + notes.md
```

A single-chunk meeting skips map requests. A 45–60 minute meeting exercises map-reduce.

## summary.json

```json
{
  "schema_version": 1,
  "meeting_id": "…",
  "meeting_title": "…",
  "generated_at": "2026-12-01T20:29:44Z",
  "model": "Qwen3.5-4B-…gguf",
  "prompt_version": "phase5-v1",
  "summary": "…",
  "decisions": ["…"],
  "action_items": [
    {"text": "…", "owner": null, "due": null, "timestamp": "00:12:34"}
  ],
  "open_questions": ["…"],
  "warnings": [],
  "usage": {"requests": 1, "completionTokens": 72, "totalElapsedSeconds": 5.8},
  "wall_time_seconds": 5.8,
  "chunk_count": 1,
  "fallback": false
}
```

`notes.md` is regenerated from `summary.json` and the transcript. The existing vault export is
updated when present.

## Validation and quality guards

- JSON is extracted from code fences/prose; required keys are checked.
- Every action item must have a non-empty text and an `HH:MM:SS` timestamp.
- A timestamp is flagged when it is not within 2 seconds of a transcript segment start.
- Owners not present in participants are flagged; due dates are flagged as unverified.
- One repair retry is made with validation errors appended to the prompt.
- If JSON still fails, the raw model text is stored with `fallback: true` and a warning; decisions
  and action items remain empty rather than being invented.

## Structured output

The local llama-server is used through prompt-only JSON mode. No `response_format` flag is assumed:
the wrapper/server version is not guaranteed to support it. Fenced or prose-wrapped JSON is
extracted, and any unsupported structured-output behavior degrades to the same JSON parser and
fallback path.

## Process lifecycle

`--start-llm` starts `llm -s` with an argument array (no shell), appends stdout/stderr to
`llm-server.log`, polls `/v1/models`, and stops the child in a `defer`. If the child exits early, the
health wait reports the log path. A server that was already running is attached to and never stopped
by the command.

## Limitations

- A 4B local model can omit details or produce weak action items; the user gates decide whether
  prompt/chunk/temperature changes are needed.
- Map notes are capped (~7000 tokens) before the final request.
- Long individual turns are truncated at 1800 characters with an ellipsis.
- The summary is not a substitute for the timestamped transcript; always review action items.

## Phase 5 gates

1. **Passed:** a real meeting summary/decisions/action items compared with memory; no tuning changes
   were required.
2. **Passed:** a real 45–60 minute meeting exercised map-reduce. No further prompt changes were
   required. A synthetic 45-minute transcript also produced 3 chunks, 4 LLM requests, 1044
   completion tokens, and 106 s wall time on the M1 Pro; the server was stopped afterward.
