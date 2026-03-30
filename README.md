# Codec

A native macOS menu bar app that turns voice into text with a single hotkey and automatically transcribes your meetings — powered by [whisper.cpp](https://github.com/ggerganov/whisper.cpp), 100% local, no cloud, no subscriptions.

## Features

### Dictation
- **Global hotkey dictation** — Press a hotkey (default: Cmd+Shift+X), speak, press again — text is pasted into whatever app you were using
- **Live transcription preview** — See a streaming preview of your words in a floating overlay while you record
- **Auto-paste** — Transcribed text is automatically pasted into the active app via Accessibility, with clipboard fallback
- **Floating overlay** — A glass pill shows recording status, waveform, and live preview text

### Meeting Notetaker
- **Auto-detect calls** — Monitors for Zoom, Slack, Teams, FaceTime, and Google Meet calls via CoreAudio
- **Per-app behavior** — Configure each app to auto-record, prompt before recording, or ignore
- **Both sides captured** — Records your mic and system audio (what others say) via ScreenCaptureKit
- **Transcribe after call** — Full transcription runs after the meeting ends, saving to a markdown file
- **Manual recording** — Start a meeting recording anytime from the menu bar

### General
- **Menu bar status** — Icon changes color and shows a timer while recording (red for dictation, green for meetings)
- **Customizable** — Choose your hotkey, input device, output mode (paste, clipboard, or both), overlay position, and Whisper model
- **Multi-language** — 60+ languages supported, plus auto-detect
- **Vocabulary hints** — Provide domain-specific terms (e.g. "Kubernetes, gRPC") to improve accuracy
- **100% local** — Audio and models never leave your machine
- **Bundled** — No external tools to install; whisper.cpp is compiled via Swift Package Manager

---

## Requirements

- macOS 13.0 (Ventura) or later
- Xcode 15 or later

---

## Setup

### 1. Add the SwiftWhisper package

1. Open `Codec.xcodeproj` in Xcode
2. Go to **File > Add Package Dependencies...**
3. Enter the URL: `https://github.com/exPHAT/SwiftWhisper`
4. Add the **SwiftWhisper** library

### 2. Build and run

1. Select your **Mac** as the run destination
2. Press **Cmd+R**
3. On first launch, Settings opens automatically — download a model and grant permissions

---

## Downloading a Model

Open **Settings > Transcription** and download a model:

| Model | Size | Speed | Quality |
|---|---|---|---|
| Tiny | ~75 MB | Fastest | Basic |
| **Base** *(recommended)* | ~142 MB | Fast | Good |
| Small | ~466 MB | Medium | Better |
| Medium | ~1.5 GB | Slow | Great |
| Large v3 | ~3.1 GB | Slowest | Best |

Models download from Hugging Face into `~/Library/Application Support/Codec/models/`. The first downloaded model is auto-selected.

---

## Permissions

Codec needs up to three permissions (Settings > Permissions tab shows status):

- **Microphone** — for audio capture (dictation and meetings)
- **Accessibility** — for pasting text into apps via simulated Cmd+V
- **Screen Recording** — for capturing meeting audio from other apps (only needed for meeting notetaker)

---

## Usage

1. Press **Cmd+Shift+X** (or your custom hotkey)
2. Speak — the overlay shows a live waveform and streaming transcription preview
3. Press the hotkey again to stop
4. Text is transcribed and pasted into the app you were using

### Meeting Notetaker

**Automatic:** Enable "Auto-detect meeting calls" in Settings > Meetings. When a call starts in a monitored app, Codec prompts you (or auto-starts) to record. When the call ends, the recording is transcribed and saved as markdown.

**Manual:** Click "Record Meeting" in the menu bar dropdown to start recording anytime.

Transcripts are saved to `~/Documents/Codec Meetings/` (configurable in Settings > Meetings).

### Output modes (configurable in Settings > General)

- **Paste + clipboard** (default) — pastes into active app and copies to clipboard
- **Paste only** — pastes without touching clipboard
- **Clipboard only** — copies to clipboard without pasting

---

## Troubleshooting

**"No model selected" error**
- Open Settings > Transcription and download a model

**Microphone not working**
- System Settings > Privacy & Security > Microphone > enable Codec

**Text not pasting**
- System Settings > Privacy & Security > Accessibility > enable Codec
- If Accessibility is denied, text is still copied to clipboard

**Build errors in Xcode**
- Ensure the SwiftWhisper package is added
- Deployment target must be macOS 13.0+
- Clean build folder: **Cmd+Shift+K**, then rebuild

**Transcription is slow**
- Switch to a smaller model (Tiny or Base) in Settings

---

## Audio Format

Records at **16kHz mono WAV** — exactly what whisper.cpp expects — using real-time format conversion via `AVAudioConverter`. No post-processing needed.

---

## Privacy

Nothing is sent to any server. Models download from Hugging Face once and are stored locally. Audio is recorded to a temporary file and discarded after transcription.
