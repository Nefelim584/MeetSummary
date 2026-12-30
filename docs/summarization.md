# Summarization

The default is the installed `llm` wrapper and its local OpenAI-compatible llama-server.
An external provider receives text (including titles, names, transcript excerpts and map notes),
never WAVs. The provider may retain it. There is no automatic cloud fallback.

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

## External and self-hosted endpoints

The CLI does not read app credentials. Set a key in your shell's environment, then pass the
**variable name**, not its value. Discovery does not require a model ID. Use `--force` to
replace an existing summary. Examples assume `MEETING_ID` and `MODEL_ID` are set.

```bash
meet llm check --provider openai --api-key-env OPENAI_API_KEY --allow-remote-llm
meet summarize "$MEETING_ID" --provider anthropic --model "$MODEL_ID" \
  --api-key-env ANTHROPIC_API_KEY --allow-remote-llm
meet llm check --provider ollama --llm-url http://127.0.0.1:11434
meet summarize "$MEETING_ID" --provider openai-compatible --model "$MODEL_ID" \
  --llm-url https://gpu.example.org/v1 --allow-remote-llm --context 32768
```

- OpenAI-compatible: supply a base ending in `/v1` or a server root. For OpenRouter use
  `https://openrouter.ai/api/v1`; for Groq use `https://api.groq.com/openai/v1`.
  Omit `--api-key-env` for unauthenticated servers. `--auth-header X-API-Key` sends the
  raw key instead of a Bearer token. Optional extra headers in Settings take JSON such as
  `{"HTTP-Referer":"https://example.org","X-Title":"MeetSummary"}`.
- Anthropic uses native `/v1/messages`. Ollama discovers via `/api/tags` and generates via
  `/v1/chat/completions`. A server can support completion even if listing models is forbidden.
- Managed `MEETSUM_LLM_HOST` is loopback-only. The legacy `MEETSUM_LLM_ALLOW_REMOTE` variable
  no longer grants remote access. Use `--allow-remote-llm` explicitly on each remote command.
  Non-loopback HTTP also requires `--allow-insecure-http`; this exposes the key and text in
  plaintext. Prefer HTTPS. macOS transport security may block HTTP to public hostnames.
- Settings profiles and Keychain secrets are not in portable settings or diagnostic reports.
  Connection checks send credentials to the chosen host. Redirects are refused. A loopback
  proxy can itself forward text; only connect to endpoints you trust.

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
