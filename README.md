<p align="center">
  <img src="assets/icon.png" width="96" height="96" alt="Press app icon" />
</p>

<h1 align="center">Press</h1>

<p align="center">
  <strong>Drop a video. Make it tiny.</strong><br />
  A fast, native macOS video compressor — no Electron, no browser chrome.
</p>

<p align="center">
  <a href="https://native-sdk.dev/"><img src="https://img.shields.io/badge/Native%20SDK-0.4-7C5CFF?style=flat-square" alt="Native SDK" /></a>
  <a href="https://ziglang.org/"><img src="https://img.shields.io/badge/Zig-0.16-F7A41D?style=flat-square" alt="Zig" /></a>
  <a href="#license"><img src="https://img.shields.io/badge/License-MIT-00B496?style=flat-square" alt="MIT" /></a>
  <img src="https://img.shields.io/badge/platform-macOS-111111?style=flat-square" alt="macOS" />
</p>

<p align="center">
  <img src="docs/screenshots/idle.png" width="320" alt="Press idle screen — drop a video" />
  &nbsp;
  <img src="docs/screenshots/done.png" width="320" alt="Press done screen — size savings" />
</p>

---

## Why Press?

Most “native” desktop tools ship a multi-hundred-megabyte browser runtime. Press is different:

- **~4 MB** release binary built with [Native SDK](https://native-sdk.dev/)
- Real macOS window chrome, drag & drop, and open panel
- Live encode progress from `ffmpeg`
- Three honest quality presets — no mystery sliders

Built for the moment you need a screen recording or phone clip small enough to send.

## Features

| | |
|---|---|
| **Drag & drop** | Drop a video on the window, or click **Choose video** |
| **Quality presets** | Lean · Balanced · Crisp (x264 CRF) |
| **Live progress** | Percent, status, and cancel mid-encode |
| **Clear results** | Original vs pressed size, % smaller (or honest “grew” if it can’t shrink) |
| **Sensible output** | Writes `name.press.mp4` next to the source |
| **CLI open** | `press ~/Movies/clip.mp4` opens that file on launch |

### Quality

| Preset | CRF | Best for |
|--------|-----|----------|
| **Lean** | 32 | Shares, previews, chat |
| **Balanced** | 28 | Everyday default |
| **Crisp** | 23 | Keep more fine detail |

Encoder: **H.264** (`libx264`) + **AAC**.

## Requirements

- **macOS 11+**
- **[ffmpeg](https://ffmpeg.org/)** and **ffprobe** on your `PATH`

```bash
brew install ffmpeg
```

- **[Native SDK CLI](https://native-sdk.dev/quick-start)** (to build from source)

```bash
npm install -g @native-sdk/cli
```

## Quick start

```bash
git clone https://github.com/Lulzx/press.git
cd press

native build
native package --target macos --signing adhoc
open zig-out/package/press.app
```

Or run the binary directly:

```bash
./zig-out/bin/press
./zig-out/bin/press ~/Desktop/recording.mov
```

### Develop

```bash
native dev      # debug build + hot-reload of src/app.native
native test     # headless model / view tests
native check    # validate markup + app.zon
```

## How it works

```
┌─────────────┐     drop / browse      ┌──────────────┐
│  Press UI   │ ─────────────────────► │   probe      │
│  Native SDK │                        │   ffprobe    │
└──────┬──────┘                        └──────┬───────┘
       │ compress                             │
       ▼                                      ▼
┌─────────────┐   -progress pipe:1     ┌──────────────┐
│  progress % │ ◄───────────────────── │   encode     │
│  cancel     │                        │   ffmpeg     │
└─────────────┘                        └──────────────┘
```

- **UI** — declarative `.native` markup + Zig `Model` / `Msg` / `update` (TEA-style loop)
- **Effects** — subprocesses for `ffprobe`, `ffmpeg`, Finder reveal (`open -R`)
- **Drops** — thin host wrapper around `UiApp` (OS file-drop events)
- **Browse** — system open panel via `osascript`

## Project layout

```
press/
├── app.zon                 # app identity, window, capabilities
├── assets/
│   ├── icon.png            # app icon
│   └── illustrations/      # hero & done art sources
├── docs/screenshots/       # README shots
├── src/
│   ├── app.native          # declarative UI
│   ├── main.zig            # model, effects, hybrid views
│   ├── tests.zig
│   ├── hero.png / done.png # embedded illustrations
│   └── icons/              # custom SVG stroke icons
└── README.md
```

## Topics

Suggested GitHub topics for this repo:

`macos` · `video` · `video-compression` · `ffmpeg` · `h264` · `zig` · `native-sdk` · `desktop-app` · `open-source` · `media`

## License

[MIT](LICENSE) © Lulzx

Press is not affiliated with Apple or the FFmpeg project. FFmpeg is a separate dependency you install yourself.
