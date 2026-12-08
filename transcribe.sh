#!/usr/bin/env bash
# Transcribe a video/audio file into transcripts/<slug>.{txt,srt}
# Usage: ./transcribe.sh <slug> <input-file>
#   ./transcribe.sh 2026-01-15-hiring-sync ~/Documents/QuickRec/rec-20260115-100000.m4a
set -euo pipefail

SLUG="${1:?usage: transcribe.sh <slug> <input-file>}"
INPUT="${2:?usage: transcribe.sh <slug> <input-file>}"
MODEL="${WHISPER_MODEL:-$HOME/.cache/whisper/ggml-large-v3-turbo-q5_0.bin}"
# Spoken language: an ISO code (en, es, pt, ...) or "auto" to detect it per recording.
# Defaults to English; detection is slightly slower and can misfire on short or noisy
# openings, so pin the language if all your meetings share one.
LANG_CODE="${WHISPER_LANG:-en}"

cd "$(dirname "$0")"
mkdir -p audio transcripts recordings

# Symlink the original so the recordings/ index stays complete
ln -sf "$INPUT" "recordings/${SLUG}$(echo "$INPUT" | sed -E 's/.*(\.[^.]+)$/\1/')"

# Extract 16kHz mono WAV (whisper.cpp's required format)
# aresample=async=1:first_pts=0 fills timestamp gaps with silence instead of
# concatenating frames. Audio-only .m4a captures often claim a wall-clock
# duration longer than the samples they actually contain (dropped capture
# frames padded out as inflated packet durations); without this the WAV comes
# out short and every transcript timestamp drifts progressively early.
# No-op (byte-identical output) on well-formed input like the .mov recordings.
ffmpeg -hide_banner -loglevel error -y \
  -i "$INPUT" -af "aresample=async=1:first_pts=0" \
  -ar 16000 -ac 1 -c:a pcm_s16le -vn \
  "audio/${SLUG}.wav"

# Report dropped capture audio by comparing the SOURCE's real sample count against
# the timeline it claims. Do NOT compare the extracted WAV against the source
# duration: aresample pads the WAV out to the container timeline, so those two always
# agree and the check can never fire (learned the hard way on a recording
# that lost 10% and passed silently).
# Parse BY KEY, never by position. ffprobe emits stream fields in its own internal
# order (sample_rate, duration_ts, nb_read_frames) regardless of the order asked for
# in -show_entries, so the old `-of ...:nk=1` + positional `read` assigned the sample
# rate to src_frames and warned on essentially every file. Caught on a healthy
# recording that was reported as "missing 86.5%".
probe="$(ffprobe -v error -select_streams a:0 -count_frames \
    -show_entries stream=nb_read_frames,duration_ts,sample_rate \
    -of default=nw=1 "$INPUT" 2>/dev/null)"
src_frames="$(printf '%s\n' "$probe" | sed -n 's/^nb_read_frames=//p')"
src_ts="$(printf '%s\n' "$probe" | sed -n 's/^duration_ts=//p')"
src_rate="$(printf '%s\n' "$probe" | sed -n 's/^sample_rate=//p')"
# ffprobe writes N/A when a field is unavailable; treat that as "cannot check".
case "$src_frames$src_ts$src_rate" in *N/A*) src_frames=0; src_ts=0; src_rate=0 ;; esac
awk -v f="${src_frames:-0}" -v d="${src_ts:-0}" -v r="${src_rate:-0}" 'BEGIN{
  if (d>0 && r>0 && f>0) {
    lost = (d - f*1024) / d
    if (lost > 0.01)
      printf "WARNING: source recording is missing %.1f%% of its audio (%.1f min of %.1f min).\n  The capture dropped it — unrecoverable. Timestamps are corrected, but words are missing.\n  Note the loss in the meeting note.\n", lost*100, (d-f*1024)/r/60, d/r/60
  }
}' >&2

# Domain vocabulary + punctuation priming. whisper-cli caps the initial prompt at
# n_text_ctx/2 (~224 tokens), so keep whisper-prompt.txt short — excess is
# silently truncated. The prompt keeps working past the first 30s window because
# whisper.cpp carries preceding text forward as context.
# Deliberately NOT using --carry-initial-prompt: measured on a 4-min slice it
# dropped 7% of words (709 -> 661) by aggressively stripping disfluencies, while
# plain --prompt stayed faithful (703) and fixed the same terms.
#
# Keep the prompt as ONE flat comma-separated vocabulary list. Do NOT introduce
# labelled sections like "People: Alice, Bob, ..." — measured: that
# framing made Whisper read the audio as a labelled dialogue and invent a speaker
# name ("<Name>:") on 100 of 251 lines, self-reinforcing via context
# carry-over. Removing the label alone dropped it to zero with no vocabulary loss.
PROMPT_FILE="${WHISPER_PROMPT_FILE:-whisper-prompt.txt}"
prompt_args=()
if [ -s "$PROMPT_FILE" ]; then
  prompt_args=(--prompt "$(tr -d '\n' < "$PROMPT_FILE")")
fi

whisper-cli -m "$MODEL" -f "audio/${SLUG}.wav" \
  -otxt -osrt -of "transcripts/${SLUG}" -l "$LANG_CODE" --print-progress \
  ${prompt_args[@]+"${prompt_args[@]}"}

echo "done -> transcripts/${SLUG}.{txt,srt}"
