# MuScriptor Desktop

A small native macOS app for [MuScriptor](https://github.com/muscriptor/muscriptor), the
audio-to-MIDI transcription model by Kyutai × Mirelo. Drop in songs, tweak the settings,
let it batch-transcribe in the background and preview the finished MIDI, in a look
borrowed from the official web UI.

> **Unofficial.** This is a community front-end, not affiliated with or endorsed by Kyutai
> or Mirelo. The MuScriptor name, logo and models belong to them. The app runs their
> `muscriptor` command-line tool.

## Features

- **Sets itself up**: installs the MuScriptor runtime, walks you through the Hugging Face
  license and login, and downloads the models you pick. No Terminal needed.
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
  The view scrolls along with the playhead.

## Requirements

- macOS 14 Sonoma or newer, on Apple Silicon.
- About 1 GB of free disk space for the runtime (2 GB while installing), plus the models:
  small 0.4 GB, medium 1.2 GB, large 5.5 GB.
- A free [Hugging Face](https://huggingface.co) account (the models are gated behind a
  license click-through).

## Installation

### 1. Install the app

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

### 2. Open it and follow the setup

The first time, the app shows a setup screen with three steps:

1. **Runtime**: press **Install**. This puts [uv](https://docs.astral.sh/uv/), Python and
   MuScriptor into `~/Library/Application Support/MuScriptor`. Nothing else on your Mac
   is changed; delete that folder to remove it again.
2. **Hugging Face account**: the weights are published under CC BY-NC 4.0 (non-commercial
   use). Open the license page of each model you want and accept it, then create a token of
   type "Read" and paste it into the app. The token is kept in your macOS keychain.
3. **Models**: download one or more sizes.
   - **Small**: 103M parameters, fastest, fine on CPU
   - **Medium**: 307M parameters, **the default**, a good balance
   - **Large**: 1.4B parameters, most accurate, slowest

You can come back to it any time from Settings → Model or Settings → Advanced.

### Using your own `muscriptor`

If you already have the command-line tool, for example from `uv tool install muscriptor`,
the app finds it in `~/.local/bin`, `/opt/homebrew/bin` or `/usr/local/bin`. For any other
place (such as a virtualenv, `…/.venv/bin/muscriptor`), set the path in
**Settings → Advanced → muscriptor executable**.

An existing `hf auth login` is used too, and so are weights that are already in
`~/.cache/huggingface/hub`, which the app, the CLI and the official web UI share.

### 3. Transcribe

Drop some songs in and press **Start**. The **sliders icon** (top right) opens the settings;
under **Output** you choose a folder for the MIDI files (default `~/Music/MuScriptor`) or
write each one next to its song.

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
| "MuScriptor isn't installed" | Open the setup in Settings → Advanced, or set the path of your own install there. |
| "Your account has no access to the … model yet" | Accept the license on that model's page while logged in to the account the token belongs to. |
| "Hugging Face doesn't accept this token" | Create a new token of type "Read" and paste it into the setup. |
| macOS asks to let MuScriptor use the keychain | That's the saved Hugging Face token. The question can come back after updating the app; choose **Always Allow**. |
| Preview plays but sounds basic | Playback uses macOS's built-in General MIDI sounds. Open the `.mid` in Logic, GarageBand or another DAW for real instruments. |

## How it works

The app is plain SwiftUI with no dependencies (`Sources/`):

- `Setup.swift`: the setup screen and what it does. Runtime, downloads and error messages
  are in `Core/`.
- `Engine.swift`: settings ↔ CLI flags, the job queue (runs `muscriptor transcribe` as a
  subprocess and parses its progress output), and the Dock tile progress view.
- `Preview.swift`: MIDI loading via AudioToolbox, playback via `AVMIDIPlayer`, and the
  piano-roll renderer.
- `App.swift`: the window, queue, preview and settings UI.
- `Core/`: everything that doesn't need AppKit or SwiftUI, covered by the tests in `Tests/`.

`./build.sh` compiles it with `swiftc`, renders the app icon and assembles the `.app`
bundle. No Xcode project needed. `swift test` runs the tests, on Linux as well; with
`MUSCRIPTOR_NETWORK_TESTS=1` they also install the runtime and download a small model for real.

## License

The app's code is MIT licensed, see [LICENSE](LICENSE). MuScriptor itself is MIT licensed
code by Kyutai × Mirelo; the model weights are CC BY-NC 4.0 (non-commercial use).
