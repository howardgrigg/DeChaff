# DeChaff

<img src="DeChaff-iOS-Default-1024x1024@1x.png" alt="DeChaff icon" width="96" align="right" />

A macOS app that prepares sermon recordings for podcast distribution. Work through a simple five-step wizard — load, trim, tag, chapter, configure — then hit Process. DeChaff cleans the audio, normalises loudness, encodes to MP3, and embeds ID3 tags with chapter markers automatically.

Built for the AV team at [City On a Hill](https://www.cityonahill.co.nz).

![macOS 26+](https://img.shields.io/badge/macOS-26%2B-blue) ![Swift](https://img.shields.io/badge/Swift-5-orange)

![DeChaff input tab](InputTab.png)

![DeChaff chapter tab](ChapterTab.png)

![DeChaff export tab](ExportTab.png)

---

## Features

- **YouTube browser** — browse and download audio from a YouTube channel directly inside the app; yt-dlp is bundled and kept up to date automatically
- **AI metadata extraction** — automatically parses YouTube video titles into sermon title, Bible reading, preacher, and series fields using on-device Apple Intelligence (FoundationModels); falls back to Claude API or regex parsing if unavailable; runs concurrently with audio download so fields are pre-filled by the time you reach the Info step
- **AI Assistant** — optionally sends the transcript to the Claude API after processing to generate a podcast episode title, description, and key themes; response appears on the done screen with Retry and Copy buttons
- **Social Clips** — optional extra step on the done screen: Claude picks short moments from the sermon, you review them (theme, colours, listen), and DeChaff renders each as a 1080×1920 portrait video with subtitles in your church's template (frame overlay, outro, font). The service video is downloaded from YouTube automatically; each clip's audio gets the same cleanup as the episode
- **Publish to Lampstand** — on the done screen, send the episode to the church's Lampstand for the website and podcast: the MP3 with its date, title, passage, series, preacher, YouTube link and summary (from the AI Assistant's website copy), its chapters, and the transcript (one segment a sentence, on the episode's timeline). DeChaff checks its details against Lampstand's plan for that Sunday first. Connect once in Settings → Lampstand (browser sign-in, PKCE, answered on a one-off 127.0.0.1 port so it reaches the copy of DeChaff that asked); the key is kept in the Keychain
- **Customisable templates** — configure the YouTube title format your church uses so AI extraction works correctly; customise the output filename format with your own field order and separators
- **Voice isolation** — Apple's built-in `AUSoundIsolation` engine removes background noise, room reverb, and crowd sounds
- **Dynamic compression** — evens out volume differences between quiet and loud passages
- **Long-term levelling** — slow AGC that smooths volume differences across the recording with a ~3-second time constant, applied between voice isolation and loudness normalisation
- **Loudness normalisation** — targets a configurable LUFS level (default −16 LUFS, EBU R128) with a fast-attack/slow-release soft limiter to prevent clipping
- **Silence shortening** — trims long pauses to a configurable maximum duration
- **Mono mixdown** — reduces file size without quality loss for speech
- **MP3 encoding** — via bundled LAME, configurable bitrate (64–256 kbps)
- **ID3 tagging** — embeds title, artist, album, year, and cover artwork
- **Chapter markers** — CTOC/CHAP ID3 frames, compatible with podcast apps
- **On-device transcription** — generates a text transcript using macOS speech recognition
- **Waveform editor** — multi-resolution tiled rendering; scroll-to-zoom anchored on cursor; horizontal scroll or drag to pan; double-tap to reset; draggable trim handles and chapter markers
- **Safari Share Extension** — share any YouTube (or yt-dlp-supported) page directly to DeChaff from Safari's share menu; the app opens, downloads the audio, and shows download progress automatically
- **Apple Shortcuts action** — a built-in *Download & Open in DeChaff* action for Shortcuts workflows and Siri voice commands
- **Keyboard shortcuts** — JKL shuttle control, I/O trim markers, M for chapter, ⌘1–5 to navigate steps, Space or K to play/pause
- **Undo/redo** — full undo history for trim handle moves, chapter add/remove/drag, and artwork changes
- **Dock progress** — live progress bar on the Dock icon during processing, with a notification when done
- **Open Recent & drag-to-dock** — audio files register in File > Open Recent and can be dragged directly onto the Dock icon

## Quick start

1. **Load** — drop an audio file onto the drop zone, or pick a recent video from the YouTube browser (metadata fields are filled automatically via AI)
2. **Trim** — drag the orange handles or use **I** / **O** to set start and end points; zoom in by scrolling and pan by dragging or scrolling horizontally
3. **Info** — fill in sermon title, preacher, bible reading, series, date, and artwork
4. **Chapters** — add chapter markers at key moments; first chapter defaults to the start, second to 2 minutes
5. **Output** — review processing options, then click **Process** (or press **⌘↩**)

## Output filename

Named automatically from the tag fields using a customisable template (Settings → Templates). The default is:

```
YYYY-MM-DD Sermon Title, Bible Reading | Preacher | Series.mp3
```

Saved to the same folder as the original file, or to `~/Downloads` when the source was downloaded from YouTube.

## Settings

| Tab | What you can configure |
|-----|----------------------|
| **General** | YouTube channel URL/handle, number of videos to show, yt-dlp status and updates, Apple Intelligence availability |
| **AI Assistant** | Enable/disable Claude API assistant, API key, Claude model selection, customisable prompt template |
| **Social Clips** | Offer social clips after processing, how many to suggest, the template's frame overlay, outro animation and caption font, and the 35 mood colour pairings |
| **Lampstand** | Lampstand's address, and connecting this Mac (sign in in the browser; Disconnect to stop) |
| **Templates** | YouTube title format (teach DeChaff your church's naming convention), output filename format |
| **MCP** | Connect the built-in MCP server to Claude Desktop in one click, or copy the Claude Code command; optionally use a server built from source |

## Requirements

- macOS 26 or later
- Xcode 26+ to build

## Building

Clone the repo and open `DeChaff.xcodeproj` in Xcode. No external dependencies — LAME is bundled and re-signed at build time.

```bash
git clone git@github.com:howardgrigg/DeChaff.git
cd DeChaff
open DeChaff.xcodeproj
```

## Use it from an AI assistant (MCP)

DeChaff includes an MCP server, `dechaff-mcp`, that lets Claude Desktop, Claude Code and other MCP clients run the whole workflow. The assistant can find this week's video and transcribe it. It reads the transcript to decide where the sermon starts and ends and where the chapters go, then produces the tagged MP3 once you confirm. Cut points are moved into the silence around words, so no word is clipped. The server is built into the app. Connect it from **Settings → MCP** in one click, or see [DeChaffKit/README.md](DeChaffKit/README.md).

## Project layout

| Path | Contents |
|------|----------|
| `DeChaff/` | The SwiftUI app: wizard steps, waveform, settings, YouTube browser |
| `DeChaffKit/` | Swift package: `DeChaffCore` (all audio processing, transcription, tagging; no UI) and `dechaff-mcp` |
| `DeChaffShareExtension/` | Safari share extension |

## How it works

Processing runs through up to seven passes:

1. **Voice isolation** — renders audio through `AUSoundIsolation` (Apple Audio Unit, subtype `'vois'`)
2. **Dynamic compression** — Apple `kAudioUnitSubType_DynamicsProcessor`, threshold −28 dB, 6 dB headroom (~4.7:1 ratio), +8 dB makeup gain, 3 ms attack / 150 ms release
3. **Long-term levelling** — 1-second windowed RMS gain envelope with Gaussian-like forward/backward EMA smoothing (±6 dB, ~3-second time constant)
4. **Loudness measurement** — integrated loudness via K-weighted biquad filter cascade (ITU-R BS.1770 / EBU R128)
5. **Gain normalisation** — single gain stage to hit target LUFS; fast-attack (1 ms) / slow-release (150 ms) soft limiter caps output at −1 dBFS to prevent clipping
6. **Silence shortening** — detects runs below −40 dBFS and rewrites audio trimming them to the configured maximum
7. **MP3 encoding** — LAME CBR at the selected bitrate

ID3 tags (including CTOC/CHAP chapter frames) are written directly as binary after encoding.

## License

MIT
