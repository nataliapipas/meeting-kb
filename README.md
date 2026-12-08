# meeting-kb

A local, plain-markdown knowledge base built from your meeting recordings, for use with macOS and [Claude Code](https://claude.com/claude-code).

1. **Record** with QuickRec, a small menu-bar app that captures your mic and the call's audio into one stereo file.
2. **Transcribe** locally with [whisper.cpp](https://github.com/ggerganov/whisper.cpp). Nothing leaves your machine at this stage.
3. **Distil**: the `/add-knowledge` Claude Code skill writes a meeting note (summary, decisions, action items, open questions with `[hh:mm:ss]` citations) and appends cited entries to cross-cutting **topic** files. Over time each topic becomes a dated, sourced timeline you can ask questions of.

```
/add-knowledge ~/Documents/QuickRec/rec-20260115-140235.m4a
```

## Layout

| Path | What | Committed? |
| --- | --- | --- |
| `quickrec/` | the recorder app (Swift, single file) | yes |
| `transcribe.sh` | ffmpeg → 16 kHz WAV → whisper-cli, with a capture-integrity check | yes |
| `.claude/skills/add-knowledge/` | the ingestion skill | yes |
| `notes/_template.md` | meeting-note template | yes |
| `whisper-prompt.example.txt` → `whisper-prompt.txt` | vocabulary primer for Whisper | example only |
| `LOCAL.example.md` → `LOCAL.md` | your term-corrections table and corpus notes | example only |
| `transcripts/` | raw Whisper output, `.txt` + `.srt` — the source of truth, never edited | no |
| `notes/` | one note per meeting | no |
| `topics/` | living summary and an append-only, cited log per subject; `_index.md` lists them | no |
| `recordings/`, `audio/` | symlink to the original and the extracted WAV, deleted after ingest unless you pass `keep` | no |

The `.gitignore` is **deny-by-default**: the folder you work in *is* the repo, and only the tooling above is published. Your meetings, `LOCAL.md` and `whisper-prompt.txt` never get committed unless you deliberately un-ignore them.

## Setup

Requires macOS on Apple Silicon (Intel works, but transcription is several times slower), the Xcode command-line tools (`xcode-select --install`, for building QuickRec) and [Claude Code](https://claude.com/claude-code).

```sh
brew install ffmpeg whisper-cpp
mkdir -p ~/.cache/whisper
curl -L -o ~/.cache/whisper/ggml-large-v3-turbo-q5_0.bin \
  https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin

git clone https://github.com/nataliapipas/meeting-kb.git && cd meeting-kb
cp whisper-prompt.example.txt whisper-prompt.txt   # then put your own vocabulary in it
cp LOCAL.example.md LOCAL.md
```

Then open Claude Code in this folder. `/add-knowledge` is available as a project skill.

The default model (`large-v3-turbo`, quantised, ~550 MB) is multilingual and transcribes at about 5x realtime on Apple Silicon. To use a different one, set `WHISPER_MODEL=/path/to/model.bin`.

Transcription assumes **English**. For other languages set `WHISPER_LANG` to a language code (`es`, `pt`, …), or to `auto` to detect it per recording. Put it in your shell profile (e.g. `export WHISPER_LANG=auto` in `~/.zshrc`) so `/add-knowledge` picks it up too.

### Tuning transcription for your vocabulary

- **`whisper-prompt.txt`** primes Whisper with names and jargon. Keep it as **one flat, comma-separated list**, under ~224 tokens (anything beyond that is silently dropped). Don't add labelled sections like `People: …`: Whisper then treats the audio as a scripted dialogue and invents speaker labels.
- **`LOCAL.md`** holds corrections for whatever Whisper still gets wrong. The skill applies them when it writes notes. Transcripts stay raw.

## QuickRec

A menu-bar recorder. **⌘⇧6** starts, pauses and resumes; **⌘⇧7** stops and saves to `~/Documents/QuickRec/rec-YYYYMMDD-HHMMSS.m4a`. The output is stereo: **left = your mic, right = system audio** (the other people on the call). See [`quickrec/README.md`](quickrec/README.md) for the one-time audio setup and why it doesn't just shell out to ffmpeg.

```sh
./quickrec/build.sh            # builds ~/Applications/QuickRec.app
open ~/Applications/QuickRec.app
```

## Transcription only

```sh
./transcribe.sh <slug> <path-to-video-or-audio>
```

This writes `transcripts/<slug>.{txt,srt}`. It warns if the source recording silently dropped audio, which is a real failure mode of some capture paths; see the skill for details.

## A note on consent

Recording a conversation can require everyone's consent, depending on where you and the other participants are. Tell people before you record.

## License

MIT
