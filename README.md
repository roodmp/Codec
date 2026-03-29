# Codec

A native macOS app for recording meetings and converting voice to text, powered by [whisper.cpp](https://github.com/ggerganov/whisper.cpp) — 100% local, no cloud, no subscriptions.

## Features

- 🎙️ **Meeting Recorder** — Record, pause/resume, then auto-transcribe with timestamps
- 💬 **Voice Message** — Tap to speak, get text instantly to copy anywhere
- 📄 **Export** — Save transcripts as Markdown files
- 🕓 **History** — All sessions saved locally in `~/Documents/Codec/`
- 🔒 **100% Local** — Audio and models never leave your machine
- 📦 **Bundled** — No external tools to install; whisper.cpp is compiled directly into the app

---

## Requirements

- macOS 13.0 (Ventura) or later
- Xcode 15 or later

---

## Setup (2 steps)

### Step 1 — Add the whisper.cpp Swift package

1. Open `Codec.xcodeproj` in Xcode
2. Go to **File → Add Package Dependencies…**
3. Enter the URL: `https://github.com/ggerganov/whisper.cpp`
4. Select the **`whisper`** library and click **Add Package**

That's all — no cloning, no `make`, no manual binary setup.

### Step 2 — Build and run

1. Select your **Mac** as the run destination
2. Press **⌘R**
3. Open **Settings** (gear icon, bottom-left) and download a model

---

## Downloading a Model

Open Settings → **Model Library** and click **Download** next to any model:

| Model | Size | Speed | Quality |
|---|---|---|---|
| Tiny | ~75 MB | Fastest | Basic |
| **Base** *(recommended)* | ~142 MB | Fast | Good |
| Small | ~466 MB | Medium | Better |
| Medium | ~1.5 GB | Slow | Great |
| Large v3 | ~3.1 GB | Slowest | Best |

Models download directly from Hugging Face into `~/Documents/Codec/models/`. You can delete and re-download them any time from Settings.

---

## Usage

### Record a Meeting
1. Click **Record Meeting** in the sidebar
2. Press the mic button to start
3. Use **pause** to pause mid-meeting
4. Press **stop** when done
5. Name your session → it transcribes automatically
6. View timestamped transcript, copy or export to Markdown

### Voice Message
1. Click **Voice Message** in the sidebar
2. Tap the mic button and speak
3. Tap again to stop — transcript appears instantly
4. Hit **Copy** and paste into Slack, email, etc.

### Export
From any transcript view, click **Export** to save a `.md` file anywhere on your Mac.

---

## Project Structure

```
Codec/
├── CodecApp.swift              # App entry point
├── Extensions.swift                 # Color hex helper
├── Info.plist                       # Permissions (NSMicrophoneUsageDescription)
├── Codec.entitlements          # Audio input entitlement
├── Models/
│   └── Session.swift                # Session data model + SessionStore
├── Services/
│   ├── AudioRecorderService.swift   # AVAudioEngine recording + level metering
│   ├── WhisperService.swift         # whisper.cpp native API wrapper
│   └── ModelManager.swift           # Model download + management
└── Views/
    ├── ContentView.swift            # Sidebar + navigation shell
    ├── RecordView.swift             # Meeting recorder UI + waveform
    ├── VoiceMessageView.swift       # Quick voice-to-text UI
    ├── TranscriptView.swift         # Transcript display + export
    └── SettingsView.swift           # Model download + path config
```

---

## Troubleshooting

**"No model selected" error**
- Open Settings and download a model from the Model Library

**Microphone not working**
- Go to System Settings → Privacy & Security → Microphone → enable Codec

**Build errors in Xcode**
- Make sure the whisper.cpp package is added (File → Add Package Dependencies)
- Make sure deployment target is macOS 13.0+
- Clean build folder: **⌘⇧K**, then rebuild

**Transcription is slow**
- Switch to a smaller model (Tiny or Base) in Settings
- On Apple Silicon, whisper.cpp uses the Neural Engine automatically

---

## Audio Format

The app records at **16kHz mono WAV** — exactly what whisper.cpp expects — using real-time format conversion via `AVAudioConverter`. No post-processing needed.

---

## Privacy

All audio and transcripts are stored in `~/Documents/Codec/`. Nothing is sent to any server. Models download from Hugging Face once and are stored locally. You can delete sessions from within the app, which also removes the audio file.
