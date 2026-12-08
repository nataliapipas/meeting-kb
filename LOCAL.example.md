# Local knowledge-base notes (private — gitignored)

Copy this file to `LOCAL.md`. The add-knowledge skill reads it before writing each meeting note. It is the place for everything specific to *your* knowledge base: the names, products and jargon Whisper gets wrong, and any history about your own recordings.

## Term corrections

Whisper output → correct term. Applied when writing notes and topics; `transcripts/` stays raw. Matched case-insensitively. Add confirmed mappings only — when unsure, the skill flags the term in the note as `_(transcribed as "X")_` instead of guessing.

| Whisper output | Correct term | Notes |
| --- | --- | --- |
| post gress / post green | Postgres | |
| click house | ClickHouse | |
| air flow / air handler | Airflow | the orchestrator |
| Shawn / Shaun _(as a person)_ | Seán | example name; Whisper anglicises the spelling |

## Corpus history

Notes about your own recordings the skill should know, e.g. "recordings before YYYY-MM-DD were made with a lossy recorder — run the integrity check on them".
