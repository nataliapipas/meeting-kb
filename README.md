<p align="center">
  <img src="assets/banner.svg" alt="meeting-kb: record meetings, transcribe locally, build a cited knowledge base" width="100%">
</p>

<p align="center">
  <img alt="macOS" src="https://img.shields.io/badge/macOS-Apple%20Silicon-111827?logo=apple&logoColor=white">
  <img alt="whisper.cpp" src="https://img.shields.io/badge/transcription-whisper.cpp%20(local)-ec4899">
  <img alt="Claude Code" src="https://img.shields.io/badge/Claude%20Code-skill-d97757">
  <img alt="Markdown" src="https://img.shields.io/badge/output-plain%20markdown-334155?logo=markdown&logoColor=white">
  <img alt="MIT license" src="https://img.shields.io/badge/license-MIT-22c55e">
</p>

<p align="center">
  <b>Press ⌘⇧6 when the meeting starts and ⌘⇧7 when it ends.</b><br>
  You get a meeting note with decisions, action items and timestamped citations,<br>
  and a set of topic files that grow into a sourced timeline of everything discussed.
</p>

---

## How it works

```mermaid
flowchart LR
    A["🎙️ <b>QuickRec</b><br/>menu-bar recorder<br/><i>mic + call audio</i>"] -->|rec-…m4a| B["🔊 <b>transcribe.sh</b><br/>whisper.cpp<br/><i>runs locally</i>"]
    B -->|transcript + timestamps| C["🧠 <b>/add-knowledge</b><br/>Claude Code skill"]
    C --> D["📝 <b>notes/</b><br/>one note per meeting"]
    C --> E["🗂️ <b>topics/</b><br/>cited timeline per subject"]
    A -.->|"“Add to KB?” on stop"| C
```

1. **Record.** QuickRec captures your mic and everyone else on the call into one stereo file. When you stop, it offers to send the recording straight to the knowledge base.
2. **Transcribe.** whisper.cpp runs on your Mac at about 5x realtime. Audio never leaves your machine at this stage.
3. **Distil.** The `/add-knowledge` skill writes the meeting note and appends cited entries to topic files. Each topic becomes a dated, sourced timeline you can ask Claude about later.

## What you get

<table>
<tr>
<td width="50%" valign="top">

**`notes/2026-01-15-checkout-migration.md`**

```markdown
# Checkout service migration plan

- **Date:** 2026-01-15
- **Transcript:** transcripts/2026-01-15-…

## Summary
The team agreed to move checkout to the new
payments API behind a feature flag, starting
with 5% of traffic…

## Decisions
- Ship behind a flag; ramp 5% → 50% → 100%
  `[00:12:40]`

## Action items
- [ ] Alice: draft the rollback runbook
  `[00:21:05]`
- [ ] Bob: add latency alerts before the
  first ramp `[00:24:30]`

## Open questions
- Do refunds need dual-writing during the
  ramp? `[00:31:12]`
```

</td>
<td width="50%" valign="top">

**`topics/payments-api.md`**

```markdown
# Payments API

Living summary you (or Claude) keep current.

---

## Entries

### 2026-01-08 — Payments API kickoff
- New API chosen over extending the old
  gateway `[00:05:10]`
- Target: all traffic migrated by Q2
  `[00:18:44]`

### 2026-01-15 — Checkout service migration
- Rollout behind a flag, 5% first
  `[00:12:40]`
- Refund dual-write still undecided
  `[00:31:12]`
```

Every claim links back to the meeting and the second it was said, so you can check the transcript.

</td>
</tr>
</table>

## Quick start

> **You need:** a Mac (Apple Silicon recommended; Intel works but transcribes several times slower), [Homebrew](https://brew.sh), the Xcode command-line tools (`xcode-select --install`) and [Claude Code](https://claude.com/claude-code).

**1. Install the transcription tools and model** (~550 MB, multilingual):

```sh
brew install ffmpeg whisper-cpp
mkdir -p ~/.cache/whisper
curl -L -o ~/.cache/whisper/ggml-large-v3-turbo-q5_0.bin \
  https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin
```

**2. Clone and create your private config:**

```sh
git clone https://github.com/nataliapipas/meeting-kb.git && cd meeting-kb
cp whisper-prompt.example.txt whisper-prompt.txt   # then put your own vocabulary in it
cp LOCAL.example.md LOCAL.md
```

**3. Set up and build QuickRec.** It needs a one-time audio setup (BlackHole plus two devices in Audio MIDI Setup) described in [`quickrec/README.md`](quickrec/README.md). Then:

```sh
./quickrec/build.sh                # → ~/Applications/QuickRec.app
open ~/Applications/QuickRec.app   # grant microphone access on first run
```

**4. Record a meeting.** Press **⌘⇧6** to start, pause and resume, and **⌘⇧7** to stop. Say yes to **Add to KB**, or run it yourself from Claude Code in this folder:

```
/add-knowledge ~/Documents/QuickRec/rec-20260115-140235.m4a
```

> [!IMPORTANT]
> **Ask for consent before you record.** Depending on where you and the other participants are, recording a conversation can legally require everyone's agreement.

## Your data stays yours

The folder you work in **is** the repo. The `.gitignore` is **deny-by-default**: only the tooling is tracked, so your recordings, transcripts, notes, topics, `LOCAL.md` and `whisper-prompt.txt` are never committed unless you deliberately un-ignore them. By default, `/add-knowledge` also deletes the audio once it has been transcribed. The transcript is the source of truth. Pass `keep` to retain the audio.

<details>
<summary><b>📁 Repository layout</b></summary>

| Path | What | Committed? |
| --- | --- | --- |
| `quickrec/` | the recorder app (Swift, single file) | ✅ |
| `transcribe.sh` | ffmpeg → 16 kHz WAV → whisper-cli, with a capture-integrity check | ✅ |
| `.claude/skills/add-knowledge/` | the ingestion skill | ✅ |
| `notes/_template.md` | meeting-note template | ✅ |
| `whisper-prompt.example.txt` → `whisper-prompt.txt` | vocabulary primer for Whisper | example only |
| `LOCAL.example.md` → `LOCAL.md` | your term-corrections table and corpus notes | example only |
| `transcripts/` | raw Whisper output, `.txt` + `.srt`: the source of truth, never edited | ❌ |
| `notes/` | one note per meeting | ❌ |
| `topics/` | living summary and an append-only, cited log per subject; `_index.md` lists them | ❌ |
| `recordings/`, `audio/` | symlink to the original and the extracted WAV, deleted after ingest unless you pass `keep` | ❌ |

</details>

<details>
<summary><b>🗣️ Languages and vocabulary</b></summary>

**Language.** Transcription assumes **English**. For other languages set `WHISPER_LANG` to a language code (`es`, `pt`, …), or to `auto` to detect it per recording. Put it in your shell profile (e.g. `export WHISPER_LANG=auto` in `~/.zshrc`) so `/add-knowledge` picks it up too.

**Model.** The default is `large-v3-turbo`, quantised. To use a different one, set `WHISPER_MODEL=/path/to/model.bin`.

**`whisper-prompt.txt`** primes Whisper with names and jargon. Keep it as **one flat, comma-separated list** under ~224 tokens; anything beyond that is silently dropped. Don't add labelled sections like `People: …`. Whisper then treats the audio as a scripted dialogue and invents speaker labels.

**`LOCAL.md`** holds corrections for whatever Whisper still gets wrong. The skill applies them when it writes notes, and transcripts stay raw.

</details>

<details>
<summary><b>🎙️ About QuickRec</b></summary>

A tiny menu-bar recorder. The output is stereo: **left = your mic**, **right = system audio** (the other people on the call). It saves to `~/Documents/QuickRec/rec-YYYYMMDD-HHMMSS.m4a`. After a save of 3 minutes or more, it asks whether to run `/add-knowledge` on it in a new Terminal window.

See [`quickrec/README.md`](quickrec/README.md) for the audio setup, configuration, and why it captures through CoreAudio instead of shelling out to ffmpeg.

</details>

<details>
<summary><b>⌨️ Transcription only</b></summary>

```sh
./transcribe.sh <slug> <path-to-video-or-audio>
```

This writes `transcripts/<slug>.{txt,srt}`. It warns if the source recording silently dropped audio, which is a real failure mode of some capture paths; see the skill for details.

</details>

## License

[MIT](LICENSE)
