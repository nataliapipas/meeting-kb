# QuickRec

A tiny macOS menu-bar recorder for meetings. It captures your microphone **and** the system audio (everyone else on the call) into a single stereo `.m4a`:

- **left channel = mic**, **right channel = system audio**
- **⌘⇧6**: start / pause / resume
- **⌘⇧7**: stop and save to `~/Documents/QuickRec/rec-YYYYMMDD-HHMMSS.m4a` (the file is then revealed in Finder). The folder is created on first use. To save somewhere else:
  `defaults write io.github.nataliapipas.quickrec outputDir ~/path/to/folder`, then relaunch QuickRec
- **After a save of 3 min or more**, QuickRec asks whether to add the recording to the knowledge base. **Add to KB** opens a Terminal window running `claude "/add-knowledge <file>"` from the knowledge-base root. **Add, keep audio** does the same with `keep`. **Not now** just reveals the file in Finder, as before. Shorter clips and saves on quit skip the question. `build.sh` points it at this repo. To change that:
  `defaults write io.github.nataliapipas.quickrec knowledgeDir ~/path/to/kb` (the folder must contain `transcribe.sh`, otherwise the offer is off). The first time, macOS asks whether QuickRec may control Terminal. If you deny it, re-enable it under System Settings → Privacy & Security → Automation.
- Log: `~/Library/Logs/QuickRec.log`

The whole app is one Swift file with no dependencies beyond the Xcode command-line tools.

## One-time audio setup

macOS has no built-in way to record system audio, so QuickRec uses the free [BlackHole](https://github.com/ExistentialAudio/BlackHole) loopback driver:

```sh
brew install blackhole-2ch
```

Then, in **Audio MIDI Setup** (`/Applications/Utilities`), create two devices with **exactly these names**:

1. **`Aggregate Device`**: tick your microphone and **BlackHole 2ch**. QuickRec records from this. It locates the BlackHole sub-device by name, so their order doesn't matter.
2. **`Multi-Output Device`**: tick your speakers or headphones and **BlackHole 2ch**. While recording, QuickRec switches the system output here so call audio reaches both your ears and the recorder.

These names are constants at the top of `main.swift` if you want different ones.

A Multi-Output Device has **no volume control**, so the volume keys do nothing while it's selected. QuickRec therefore switches back to your previous output when you stop, when you quit, and on its next launch if it crashed. It remembers the device by UID, so a headset that drops off mid-meeting doesn't strand you either.

## Build

```sh
./build.sh                         # → ~/Applications/QuickRec.app (ad-hoc signed)
open ~/Applications/QuickRec.app   # grant microphone access on first run
```

To have it start at login, add it under System Settings → General → Login Items.

After a rebuild, **quit and relaunch** it. A running menu-bar app keeps using the old binary.

## Self-test

```sh
~/Applications/QuickRec.app/Contents/MacOS/QuickRec selftest 180          # record 3 min headless
~/Applications/QuickRec.app/Contents/MacOS/QuickRec selftest 10 output    # also verify output switch + restore
```

## Why not just `ffmpeg -f avfoundation`?

The first version did exactly that, and it silently **dropped ~10% of every recording**: about 12 ms every 2 s across the whole meeting. The container still reported the full duration, so nothing looked wrong. It wasn't a device or sample-rate problem (the bare built-in mic lost the same amount), and no ffmpeg flag fixed it. QuickRec now captures through a CoreAudio HAL IOProc on the aggregate device and encodes with `AVAudioFile`, which measured **~0.02%** loss on the same hardware.
