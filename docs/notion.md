# Notion connector

MeetSummary has two Notion handoffs. Neither one uploads audio.

| Mode | Data path | Requirements |
|---|---|---|
| **Copy & Open in Notion** | Clipboard → Notion desktop | Notion installed |
| **Notion API export** | `api.notion.com` → a page | Integration token + parent page ID + opt-in toggle |

## Why the local Notion app is not enough

Notion desktop keeps an encrypted local cache, but it does **not** expose a local API or a writable
folder. A connector cannot insert blocks into the desktop cache directly. The supported programmatic
path is the Notion REST API, which is cloud-hosted and requires an integration token.

The clipboard handoff exists for a fully local workflow: MeetSummary copies the Markdown note, opens
Notion with `notion://`, and you paste it. No meeting text leaves the machine through MeetSummary in
that mode.

## API setup

1. Open `notion.so/my-integrations` and create an internal integration.
2. In Notion, open the parent page → **Share** → invite the integration.
3. Copy the parent page ID. It is the last 32-character component of the page URL, with or without
   dashes.
4. In MeetSummary: **Settings → Notion**:
   - paste the **Parent page ID**;
   - paste the **Integration token** and click **Save token** (stored in the macOS Keychain);
   - enable **Allow Notion cloud export**.
5. Open a processed meeting → **⋯ → Export to Notion…**. Confirm the upload alert.

`MEETSUM_NOTION_TOKEN` is also accepted as a token fallback for local development; the Keychain
value takes precedence.

## What is uploaded

The page title is the meeting title. Child blocks contain:

- summary paragraphs;
- decisions as bullets;
- action items as unchecked `to_do` blocks, with owner/due/timestamp when present;
- open questions as bullets;
- a divider and the timestamped transcript with display speaker names.

Rich text is chunked below Notion's 2,000-character limit. Up to 100 blocks are sent per request;
the page is created with the first batch, then remaining batches are appended with a small delay to
respect rate limits. No WAV files are read or uploaded.

## Privacy

- Off by default. Both the cloud-export toggle and a per-export confirmation are required.
- The token is stored in the login Keychain; it is never written to logs or project files.
- The request contains the meeting title, summary, action items, questions, and transcript text.
- Notion's own retention and access rules apply once the page is created.
- The rest of the pipeline (capture, ASR, diarization, summary, Obsidian export) remains local.

## API details

- Base URL: `https://api.notion.com/v1`
- Notion-Version: `2022-06-28`
- Create page: `POST /pages` with `parent.page_id`, `properties.title`, `children`
- Append blocks: `PATCH /blocks/{page_id}/children`
- Errors include the HTTP status and Notion's message (`401` invalid token, `404` page not shared
  with the integration, `400` invalid block payload).

## Tests

`Tests/MeetingCoreTests/NotionExportTests.swift` uses a mock transport to verify:

- Authorization and `Notion-Version` headers;
- page creation and block batching at 10 blocks per request;
- summary/action-item block construction;
- HTTP error surfacing;
- unconfigured-token rejection.

A live Notion test requires a real token and is intentionally not part of the default suite.
