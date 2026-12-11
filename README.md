# MuScriptor Desktop

A small native macOS app for [MuScriptor](https://github.com/muscriptor/muscriptor), the
audio-to-MIDI transcription model by Kyutai × Mirelo. Drop in songs, tweak the settings,
let it batch-transcribe in the background and preview the finished MIDI, in a look
borrowed from the official web UI.

> **Unofficial.** This is a community front-end, not affiliated with or endorsed by Kyutai
> or Mirelo. The MuScriptor name, logo and models belong to them. The app runs the
> `muscriptor` command-line tool you install yourself.

## Features

- **Drag and drop** audio files or whole folders onto the window or the Dock icon
  (mp3, wav, flac, m4a, aac, ogg, aiff, …). Drop a `.mid` file to just preview it.
- **Batch queue** that transcribes one song after another, with live per-song progress
  (chunks done, time left), cancel / retry / remove, and an overall time estimate.
- **Progress in the Dock**: a Chrome-style progress bar on the app icon plus a badge with
  the number of songs left. The icon bounces when the batch finishes.
- **Skip songs that already have a MIDI**, so you can re-run a folder safely.
- **Every MuScriptor option in a settings panel**: model size, device, allowed
  instruments, tempo detection, BPM override, beat scale, quantize grid and strength,
  fill gaps, trimming leading bars, sampling and temperature, beam size and guidance (CFG).
  Settings are remembered between launches.
- **MIDI preview**: a colored piano roll (same instrument colors as the web UI), playback
  through macOS's built-in General MIDI instruments, click to seek, drag to pan, zoom.

## Requirements

- macOS 14 Sonoma or newer, on Apple Silicon (Intel Macs work too, see the note in step 2).
- About 1–6 GB of free disk space for the model weights, depending on the size you use.
- A free [Hugging Face](https://huggingface.co) account (the models are gated behind a
  license click-through).

## Installation

The app is a front-end. It needs the `muscriptor` command-line tool and the model weights,
which you install once in steps 1–4. *(The next version of the app will do steps 1–4 for
you, see [the roadmap](#roadmap).)*

### 1. Install uv

[uv](https://docs.astral.sh/uv/) installs and runs MuScriptor and its Python dependencies.
Open **Terminal** and run one of these:

```bash
brew install uv
```

or, without Homebrew:

```bash
curl -LsSf https://astral.sh/uv/install.sh | sh
```

### 2. Install the MuScriptor command-line tool

```bash
uv tool install muscriptor
```

This puts the `muscriptor` command in `~/.local/bin/muscriptor`, which is where the app
looks for it by default. Check it works with:

```bash
~/.local/bin/muscriptor --help
```

On an **Intel Mac**, PyTorch needs Python 3.12 or older, so install with
`uv tool install --python 3.12 muscriptor` instead.

### 3. Accept the model license and log in to Hugging Face

The weights are published under CC BY-NC 4.0 and you have to accept that license once:

1. Sign in on [huggingface.co](https://huggingface.co) and open the model page for the
   size(s) you want to use, then accept the license (access is granted immediately):
   - [muscriptor-small](https://huggingface.co/MuScriptor/muscriptor-small): 103M
     parameters, fastest, fine on CPU
   - [muscriptor-medium](https://huggingface.co/MuScriptor/muscriptor-medium): 307M
     parameters, **the default**, a good balance
   - [muscriptor-large](https://huggingface.co/MuScriptor/muscriptor-large): 1.4B
     parameters, most accurate, slowest
2. Log in on your Mac so the download is authorized:

   ```bash
   uvx hf auth login
   ```

   Paste a token from [huggingface.co/settings/tokens](https://huggingface.co/settings/tokens)
   when asked (a "Read" token is enough).

### 4. Download the model

The weights download automatically the first time a model is used, so this step is
optional. Doing it up front means your first song in the app doesn't sit at
"Loading model…" for minutes. Transcribe any short audio file once from Terminal:

```bash
~/.local/bin/muscriptor transcribe ~/Music/some-song.mp3 -o /tmp/test.mid
```

Add `--model small` or `--model large` to fetch those sizes as well. Weights are cached in
`~/.cache/huggingface/hub` and shared by the app, the CLI and the official web UI.

### 5. Install the app

**Option A: download (easiest)**

1. Download `MuScriptor.zip` from the
   [latest release](https://github.com/WalterGropius/muscriptor-desktop/releases/latest)
   and unzip it.
2. Drag **MuScriptor.app** into your **Applications** folder.
3. The app isn't notarized by Apple, so the first time, **right-click it → Open → Open**.
   If macOS says the app "is damaged" or still won't open, run this once:

   ```bash
   xattr -dr com.apple.quarantine /Applications/MuScriptor.app
   ```

**Option B: build from source**

You need Xcode or the Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/WalterGropius/muscriptor-desktop.git
cd muscriptor-desktop
./build.sh
cp -R MuScriptor.app /Applications/
```

### 6. First launch

Open MuScriptor, then click the **sliders icon** (top right) to open the settings:

- **Output**: choose a folder for the MIDI files (default `~/Music/MuScriptor`) or
  write each one next to its song.
- **Advanced → muscriptor executable**: only needs changing if you installed
  `muscriptor` somewhere other than `~/.local/bin` (for example in a project's virtualenv,
  `…/.venv/bin/muscriptor`). Run `which muscriptor` in Terminal to find it.

Drop some songs in and press **Start**.

## Usage tips

- Transcription speed on an M-series Mac with the medium model is roughly 2× real time:
  a 4-minute song takes about 2 minutes.
- "Pause after this song" lets the current song finish, then stops the queue.
- Right-click a finished song for **Transcribe again** (for example after changing
  settings) or **Show in Finder**.
- In the preview, press **Space** to play or pause, click the roll to jump, drag it to
  scroll, and use the zoom slider to see more or less of the song.

## Troubleshooting

| Problem | Fix |
|---|---|
| "muscriptor not found at …" | Install it (step 2) or set its path in Settings → Advanced. |
| A song fails with a 401 / gated repo / access error | Accept the license on the model page and run `uvx hf auth login` (step 3). |
| Stuck on "Loading model…" for a long time | The first run downloads the weights (≈1.1 GB for medium). Do step 4 in Terminal to watch the progress. |
| Preview plays but sounds basic | Playback uses macOS's built-in General MIDI sounds. Open the `.mid` in Logic, GarageBand or another DAW for real instruments. |

## Roadmap

- **Built-in model installer (next version).** The app will install the MuScriptor runtime,
  walk you through the Hugging Face license and login, and download the model sizes you
  pick, with progress in the app, so steps 1–4 above go away.
  ([#1](https://github.com/WalterGropius/muscriptor-desktop/issues/1))
- **Smoother playhead in the preview.** The playhead can stutter or jump slightly while
  playing (the audio itself is fine).
  ([#2](https://github.com/WalterGropius/muscriptor-desktop/issues/2))

## How it works

The app is plain SwiftUI with no dependencies (`Sources/`):

- `Engine.swift`: settings ↔ CLI flags, the job queue (runs `muscriptor transcribe` as a
  subprocess and parses its progress output), and the Dock tile progress view.
- `Preview.swift`: MIDI loading via AudioToolbox, playback via `AVMIDIPlayer`, and the
  piano-roll renderer.
- `App.swift`: the window, queue, preview and settings UI.

`./build.sh` compiles it with `swiftc`, renders the app icon and assembles the `.app`
bundle. No Xcode project needed.

## License

The app's code is MIT licensed, see [LICENSE](LICENSE). MuScriptor itself is MIT licensed
code by Kyutai × Mirelo; the model weights are CC BY-NC 4.0 (non-commercial use).
