---
name: add-knowledge
description: Ingest a meeting recording into the knowledge base — transcribe it, write a meeting note, and update topic files. Use when the user says "add this to the knowledge base", "process this recording", or runs `/add-knowledge <path>`. By default the audio + recording are deleted after transcription; pass `keep` to retain them. Examples — "/add-knowledge ~/Documents/QuickRec/rec-20260115-100000.m4a", "/add-knowledge <path> keep", "add this meeting to kb: <path>".
user_invocable: true
---

# add-knowledge — Ingest a meeting recording into the knowledge base

This skill is the one path for adding a meeting recording to the knowledge base. It transcribes the file, writes a meeting note, and updates topic files with append-with-citation. **Read this whole file before starting** — the steps and conventions matter.

## Input

A path to a video or audio file. Accept absolute paths, paths with spaces (always quote), and `~`-prefixed paths.

If the user gives a URL (http/https), tell them: "this skill only handles local files — download it first, then re-run." Do not try to fetch URLs.

**Optional `keep` flag.** The args may include the bare token `keep` (anywhere — before or after the path), or the user may phrase it as "keep the recording".

- **`keep` present** → retain everything: the transcript, `audio/<slug>.wav`, the `recordings/<slug>` symlink, and the original source file.
- **`keep` absent (default)** → after the note and topics are written, delete the heavy media: `audio/<slug>.wav`, the `recordings/<slug>` symlink, **and the original source file the symlink points to**. Only `transcripts/`, `notes/`, and `topics/` survive. See step 10.

The transcript is the source of truth, so the default reclaims disk by discarding the media once it has been transcribed and summarized.

## Working directory

Always operate from the knowledge-base root — the directory containing `transcribe.sh`. If `pwd` is somewhere else, prefix paths or `cd` for the duration of this skill.

## Local notes (`LOCAL.md`)

If `LOCAL.md` exists at the root, **read it before step 5**. It is private to this knowledge base (gitignored) and holds the term-corrections table plus any corpus-specific history (known-bad recordings, date ranges where a check was broken, etc.). Its rules override the generic guidance here. If it doesn't exist, copy `LOCAL.example.md` to create it the first time you learn a confirmed correction.

## Flow

### 1. Validate input

```bash
ls -lh "<input-path>"
ffprobe -v error -show_entries format=duration -show_entries stream=codec_type -of default=nw=1 "<input-path>"
```

If the file doesn't exist or isn't a media file (`.mov`, `.mp4`, `.m4a`, `.wav`, `.mp3`, `.webm`), stop and tell the user.

**Audio-only sources are first-class.** `.m4a`/`.wav`/`.mp3` files have no video stream — that is expected, not an error. `transcribe.sh` is format-agnostic (ffmpeg handles the decode; `-vn` is harmless on audio-only input). The only thing that must be present is one audio stream.

**Sub-3-minute files are not meetings.** Screen-grabs and recorder start/stop tests tend to land in the same folder as real recordings. Skip anything under ~3 min and say so rather than ingesting it.

**Then check integrity — audio-only captures can lose samples silently.** See "Audio-only capture integrity" below. `transcribe.sh` prints a WARNING to stderr when the **source** is missing >1% of its audio; do not ignore it, and carry the number into the note. If a warning ever looks implausible, verify by hand with the `nb_read_frames * 1024` vs `duration_ts` command below before writing a loss caveat into a note.

### 2. Transcribe with a temporary slug

Use a temp slug like `pending-<unix-timestamp>`:

```bash
./transcribe.sh "pending-$(date +%s)" "<input-path>"
```

The script handles ffmpeg → wav → whisper-cli. Output lands in `transcripts/pending-<ts>.{txt,srt}` and `recordings/pending-<ts>.<ext>`. Wait for it to finish — on Apple Silicon it's ~5x faster than realtime, so a 30min recording takes ~6min.

### 3. Read the transcript and propose a slug

Read `transcripts/pending-<ts>.txt` (use Read tool, full file if under 2000 lines).

From the transcript, propose:

- **slug**: kebab-case, format `YYYY-MM-DD-<short-topic>`. Topic should be 2–4 words capturing the main subject. Examples: `2026-05-25-data-platform-ownership`, `2026-05-25-hiring-sync`. For the date, use the **first** of these that applies:
  1. **A `rec-YYYYMMDD-HHMMSS` filename** (QuickRec's convention) — parse the date straight out of it. This is the recording's *start* time and is the most reliable source available. Note that mtime is the *end* time, so a long recording can straddle a day boundary or an hour that misleads; prefer the filename. Example: `rec-20260115-140235.m4a` → `2026-01-15`, started 14:02.
  2. **The file's mtime**, for backlog ingests of older files (see "Backlog ingests").
  3. **Today's date**, for a fresh recording with no date in the name.
- **title**: a one-line human title, e.g. "Data platform ownership and streaming pipelines".
- **attendees**: leave blank — Whisper output isn't speaker-diarized so you'd be guessing. The user can fill it in.

Show the proposed slug and title to the user in **one line** and proceed without waiting for confirmation. They can rename afterward if they don't like it. Don't ask a question — just announce and continue.

### 4. Rename the files

```bash
mv "transcripts/pending-<ts>.txt"  "transcripts/<slug>.txt"
mv "transcripts/pending-<ts>.srt"  "transcripts/<slug>.srt"
mv "audio/pending-<ts>.wav"        "audio/<slug>.wav"
# recordings/ holds a symlink; rename it too (preserve extension)
mv "recordings/pending-<ts>.<ext>" "recordings/<slug>.<ext>"
```

### 5. Draft the meeting note

Read `notes/_template.md`. Create `notes/<slug>.md` with:

- **Date**: the meeting date from step 3 (YYYY-MM-DD)
- **Attendees**: leave blank
- **Recording / Transcript**: link to the renamed files
- **Summary**: one paragraph (~3–5 sentences) drawn from the transcript
- **Decisions**: bullet list of explicit decisions ("we decided to…", "let's go with…"). Skip if none.
- **Action items**: explicit todos / next steps. Skip if none.
- **Open questions**: questions raised but not resolved.
- **Topics**: one `### <topic>` subsection per major topic, with timestamp references like `[hh:mm:ss]` pulled from the SRT.

**Be conservative.** Only write things actually in the transcript. If you're unsure whether something is a decision or just discussion, put it under Open questions instead. The transcripts/ files are the source of truth — the note is a derived summary and must not invent.

**Silent term corrections.** Whisper mis-transcribes names, products and jargon. Apply the substitutions in `LOCAL.md`'s corrections table when writing the note (and topic files), but leave `transcripts/` raw.

- **`transcribe.sh` primes Whisper with `whisper-prompt.txt`** (domain vocabulary via `--prompt`), which fixes many terms at the source and yields punctuated, capitalised output. Match the corrections table case-insensitively regardless. If a term keeps coming out wrong, add it to `whisper-prompt.txt` as well as the table — but mind the ~224-token cap (excess is silently truncated), and prefer terms that actually recur.
- Priming cuts both ways: a prompted model can *insert* a listed term where it wasn't said. If a term from `whisper-prompt.txt` shows up somewhere that makes no sense in context, treat it as suspect rather than as evidence.
- **Keep `whisper-prompt.txt` as one flat comma-separated list. Never add labelled sections.** A `People: Alice, Bob, …` section makes Whisper read the audio as a *labelled dialogue*: it invents a speaker name and stamps it on a large fraction of lines, self-reinforcing through context carry-over. Measured on the same audio: with a `People:` label, 100 of 251 lines got a fabricated speaker; with the identical names inline, 0. Removing the label cost no vocabulary accuracy.
- **Sanity-check every new transcript for fabricated speaker labels** before writing the note — Whisper output is never diarized, so *any* `Name:` prefix is a hallucination:

```bash
grep -cE '^ ?[A-Za-z]+ ?[A-Za-z]*:' "transcripts/<slug>.txt"   # expect 0
```

  If it's non-zero, fix the prompt and **re-transcribe** rather than hand-editing (`transcripts/` must stay machine-generated), then re-check.

- **Unknown names: flag, don't guess.** If a name or term isn't in the table and you can't resolve it from context, write it as `_(transcribed as "X")_` in the note. After the user confirms a mapping, add it to `LOCAL.md` — confirmed mappings only.
- **Whisper repetition loops** (a long run of two alternating short phrases, often during silence or screen-sharing) are not speech. Flag the time range in the note and don't cite it.

### 6. Read existing topics

```bash
ls topics/ 2>/dev/null
```

For each `.md` file (except `_index.md`), the filename is the topic slug. Read each topic file's first ~20 lines to understand its scope (the header + recent entries).

### 7. Classify the meeting into topics

From the meeting note's content, identify 1–5 topics it touches.

**Rules:**
- **Prefer existing topics over new ones.** If "trino" exists and the meeting discusses Trino, use that file — don't create "trino-setup" or "data-warehouse-trino".
- Only create a new topic file if the meeting genuinely covers something with no existing home, AND that subject seems likely to recur. One-off mentions don't justify a new topic.
- Topic slugs are kebab-case nouns: `hiring`, `data-platform-ownership`, `trino`, `medallion-architecture`. Not verbs, not dated.
- A meeting can touch multiple topics. That's the point — the topic layer is the cross-cut.

### 8. Append-with-citation to each topic file

For each topic the meeting touches:

**If the topic file doesn't exist**, create it with this skeleton:

```markdown
# <Topic — human title>

<One-paragraph living summary. Initially can be empty or "TBD — see entries below for raw evidence."
The user (or you, on later runs) updates this as the topic accumulates evidence.>

---

## Entries

```

**Then append a new dated block** to the bottom (after `## Entries`):

```markdown
### YYYY-MM-DD — [<meeting title>](../notes/<slug>.md)

- <Fact or claim from the meeting> `[hh:mm:ss]`
- <Another fact> `[hh:mm:ss–hh:mm:ss]` if a range matters

```

Use timestamps from the SRT (look up the line where the claim was made). Keep each bullet short — one sentence. The full context lives in the meeting note + transcript; the topic file is the evidence index.

**Do not** rewrite or edit existing entries in the topic file. Append only. The living summary at the top is the only part that gets edited — and only the user touches it (or you, if they explicitly ask "regenerate the summary for topic X").

**Exception for backlog ingests** (see below): when the note's date is older than entries already in the file, **insert** the new block in date order rather than appending at the bottom. Inserting between existing entries is fine — it doesn't rewrite them — and keeps the topic readable as a timeline.

### 9. Update `topics/_index.md`

This file is a flat index of all topics. Maintain it as:

```markdown
# Topics

- [data-platform-ownership](data-platform-ownership.md) — who owns which pipelines, escalation paths
- [hiring](hiring.md) — open roles, candidate pipeline, interview cadence
- [trino](trino.md) — Trino setup, usage patterns, connections
```

Each line is one topic with a one-line hook. When adding a new topic, write a hook line. When the user later renames or merges topics, update this file.

### 10. Clean up the media (unless `keep`)

**Skip this entire step if the user passed `keep`.**

Otherwise — now that the note and topic files are written — discard the media, since the transcript is the source of truth:

```bash
# Resolve the original source via the symlink before removing anything
orig="$(readlink "recordings/<slug>.<ext>")"
rm -f "audio/<slug>.wav" "recordings/<slug>.<ext>" "$orig"
```

This removes the extracted WAV, the `recordings/` symlink, and the original source file you passed in. `transcripts/`, `notes/`, and `topics/` are never touched.

If `readlink` returns empty or fails (symlink already gone), just remove the WAV and symlink, note it in the summary, and don't error out.

### 11. Print a summary

End with a single message like:

```
Added: notes/2026-05-25-data-platform-ownership.md
Updated topics: data-platform-ownership, streaming-pipelines
Created topics: (none) | or: medallion-architecture
Transcript: transcripts/2026-05-25-data-platform-ownership.{txt,srt} (41min)
Media: deleted (audio + recording + source) | or, with keep: retained
```

Nothing else. The user can review and edit.

## Over-long recordings (the recorder was left running)

It's easy to forget to stop QuickRec — phrased as "I forgot to stop the recording", or "/add-knowledge for the relevant part". A `rec-*.m4a` can then run many hours past the meeting (easily 10+ hours after a 1–2 h meeting). **Never transcribe the whole thing** — at ~5x realtime that is hours of compute, and the tail is unrelated to the meeting and may be private.

**Find the meeting by channel level first.** QuickRec recordings are stereo, **left = mic, right = system audio**, so the right channel is the tell: while a call is live it sits around -18 to -25 dB, and it drops to about -100 dB the moment the call ends. Profile per minute:

```bash
cd "$SCRATCH" && ffmpeg -v error -i "$f" -af \
  "aresample=8000,asetnsamples=480000,astats=metadata=1:reset=1,\
ametadata=print:key=lavfi.astats.1.RMS_level:file=l.txt,\
ametadata=print:key=lavfi.astats.2.RMS_level:file=r.txt" -f null -
```

Each entry is one minute. Print both channels and look for the cliff — one contiguous block of strong R-channel audio is the meeting; everything after is room tone (-50 to -60 dB) with occasional blips.

Then cut that span and transcribe **the trimmed file**:

```bash
ffmpeg -v error -y -i "$f" -t <seconds> -c copy "$SCRATCH/meeting.m4a"
./transcribe.sh "pending-$(date +%s)" "$SCRATCH/meeting.m4a"
```

`-c copy` is instant and lossless, and because the cut starts at 0 the SRT timestamps still line up with the original recording's start time.

**Check the tail before deleting anything.** Concatenate just the active minutes after the meeting into one WAV and transcribe that separately — it is cheap and it tells you whether you are discarding work content. If the tail is personal conversation (or a Whisper repetition loop), discard it: do not put that material in `transcripts/` or a note.

Two things to handle in the note and cleanup:

- **`transcribe.sh` symlinks whatever you pass it**, so `recordings/<slug>` will point at the scratchpad trim, not the real recording. Re-point it at the original before step 10, or step 10's `readlink` will delete the temp file and leave the real (possibly 700 MB) source on disk.
- **Say in the note's caveat block that only part of the file was ingested**, with the span and what the rest contained. Also check whether the recording *starts* mid-meeting — a capture that began late opens mid-sentence, and the note should say so.

## Audio-only capture integrity

Audio-only `.m4a` captures can lose audio **silently**, in a way that is invisible unless you check for it. The failure mode, observed with ffmpeg's `avfoundation` capture:

- The container claimed **61:00**, but held only **54:41** of actual samples.
- Tens of thousands of packets carried an inflated duration (1536 samples instead of 1024): the recorder dropped ~12 ms every ~2 s — **~10%, spread evenly across the whole hour** — and the muxer padded the timestamps to keep wall-clock alignment instead of recording the loss.
- `ffprobe` shows no timestamp *gaps*, because the loss is absorbed into the duration field. Gap-detection scripts will report zero. Compare **frame count × 1024 against `duration_ts`** instead.
- **The lost audio is unrecoverable** — only a capture-side fix prevents it. Users perceive the thousands of sub-15 ms gaps as the audio sounding "grainy". **Grainy audio is the audible signature of this bug.**

QuickRec avoids this by capturing through a CoreAudio HAL IOProc instead of ffmpeg (measured ~0.02% loss vs ~10%). If a QuickRec recording is lossy anyway, check that the running process postdates the binary — rebuilding does not restart a running menu-bar app:

```bash
ps -o lstart -p "$(pgrep -f 'QuickRec.app/Contents/MacOS/QuickRec' | head -1)"
stat -f '%Sm' -t '%Y-%m-%d %H:%M:%S' ~/Applications/QuickRec.app/Contents/MacOS/QuickRec
```

If the binary is newer than the process start, relaunch: `osascript -e 'quit app "QuickRec"' && open -a ~/Applications/QuickRec.app`. QuickRec logs each session's sample rate and buffer layout to `~/Library/Logs/QuickRec.log`.

Consequences of a lossy source for ingest:

1. **Timestamps drift early, progressively.** With ~10% loss, the end of a 61-min meeting gets cited at `00:54:31` instead of `01:00:48`. **Timestamps from an uncorrected extraction are worthless for citation** — which matters directly for the `[hh:mm:ss]` refs in steps 5 and 8. `transcribe.sh` handles this: `-af aresample=async=1:first_pts=0` fills the gaps with silence so the WAV matches the container's timeline (and is a byte-identical no-op on well-formed input).
2. **Transcribed content holds up well.** The 12 ms dropouts are shorter than a phoneme, so speech survives; word counts change by well under 1%. The damage is to the *timeline*, not the words.

To check any file by hand:

```bash
f="<input>"
ffprobe -v error -select_streams a:0 -count_frames \
  -show_entries stream=nb_read_frames,duration_ts -of default=nw=1 "$f"
# nb_read_frames * 1024  ≈  duration_ts   → healthy
# nb_read_frames * 1024  <  duration_ts   → dropped audio; the gap is the loss
```

If a file lost audio, **say so in the note** — add a caveat line noting the percentage lost, so a future reader knows the recording was lossy. Don't silently present it as complete.

## Guardrails

- **Never delete `transcripts/`, `notes/`, or `topics/` files.** Those are the durable knowledge base. The only deletions this skill performs are the step-10 cleanup of `audio/` + `recordings/` + the original source when `keep` is absent. On slug collision (two recordings same day), append `-2` to the slug rather than overwriting.
- **Never modify `transcripts/*.txt|srt`.** Those are the source of truth.
- **Never rewrite existing topic entries.** Append only.
- **Don't ask for confirmation mid-flow.** This is an end-to-end skill. The user reviews the output afterward.
- **If a step fails** (e.g., transcribe.sh errors), stop and report the error verbatim. Don't try to fake the rest.

## Slug collision handling

If `notes/<slug>.md` already exists for today (you did two recordings on the same topic), use `<slug>-2`, then `-3`, etc. Same for transcripts and audio.

## Backlog ingests (old recordings, or "process everything in that folder")

When the user points at a folder rather than a specific fresh recording:

- **Pick candidates by duration, not file size.** Bitrate varies wildly — a 115 MB `.mov` was 1.4 min while a 55 MB `.mp4` was 30 min. Use `ffprobe -v error -show_entries format=duration -of csv=p=0 "$f"`. Meetings are the long ones; sub-3-minute clips are usually bug/UI screen recordings, not meetings — leave those alone and say so.
- **Check for an audio stream first.** Some screen recordings are video-only (`ffprobe -show_entries stream=codec_type`); `transcribe.sh` fails with "Output file does not contain any stream". Don't delete a file you couldn't ingest — report it instead. The converse is fine: `.m4a`/`.wav`/`.mp3` have no *video* stream by design, and that is not a problem.
- **Check capture integrity on every `.m4a`.** See "Audio-only capture integrity" — dropped audio is invisible without the frame-count check, and it silently corrupts timestamps.
- **Detect already-ingested files** by looking for a live symlink in `recordings/` pointing at the path. A file still on disk with **no** symlink was never ingested (default cleanup deletes the source), so absence of a symlink is a reliable "not yet done". Watch for reused names like macOS's `screenshot N.mov`: compare mtime against the existing symlink's creation time. The `rec-<timestamp>.m4a` names are unique per recording, so they don't have the reuse problem.
- **Date the note from the filename when it has one, else mtime — not today.** A `rec-YYYYMMDD-HHMMSS.m4a` name carries the recording's start time and is the best source (see step 3). Otherwise use mtime: for backlog files it's the actual meeting date, and using today's date would misorder the topic timelines. Note that mtime is the recording's *end*, so on a long recording it can fall in a later hour — or a later day — than the meeting actually started. Say which source you used in the note's transcript-caveat line.
- **Two recordings can be one meeting.** QuickRec is start/stop, so a single meeting may land as consecutive `rec-*.m4a` files minutes apart. Check whether the transcripts continue each other before writing two separate notes.
- Then insert topic entries in date order — see the exception in step 8.
- Clean up per step 10 for each file you actually ingested.

## Periodic maintenance the user runs manually

Not part of this skill, but worth knowing the user may ask for separately:

- "Regenerate the summary for topic X" → read all entries in `topics/X.md`, rewrite the top-of-file living summary, leave entries untouched.
- "Merge topics X and Y" → cat entries from both into the target topic, delete the other file, update `topics/_index.md`.
- "What do we know about X?" → read `topics/<X>.md` and the linked meeting notes; answer from those.
