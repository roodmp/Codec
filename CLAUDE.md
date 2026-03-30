# Codec

macOS menu bar app — voice-to-text dictation + automatic meeting transcription, powered by whisper.cpp.

## Build

- Open `Codec.xcodeproj` in Xcode, build with Cmd+R
- Swift package dependency: [SwiftWhisper](https://github.com/exPHAT/SwiftWhisper) (whisper.cpp Swift binding)
- Minimum deployment target: macOS 13.0

## Key decisions

- **Menu bar only** — no main window. Settings opens as a standalone NSWindow.
- **Carbon hotkey API** — only way to register truly global hotkeys on macOS.
- **Streaming preview** uses a separate Whisper instance on a 2-second timer, transcribing the last ~30s of audio.
- **Auto-paste** uses CGEvent to simulate Cmd+V into the previously-active app. Requires Accessibility permission.
- Models stored in `~/Library/Application Support/Codec/models/`, downloaded from Hugging Face.
- Audio recorded to temp directory, discarded after transcription.
- **Meeting detection** uses CoreAudio `kAudioDevicePropertyDeviceIsRunningSomewhere` listeners on input devices, cross-referenced with running app bundle IDs.
- **System audio capture** via ScreenCaptureKit (requires Screen Recording permission). Mic + system audio mixed to single 16kHz mono WAV.
- **Chunked transcription** for long recordings — 25-minute chunks with 30-second overlap, deduplicated at segment boundaries.
- **Meeting prompt** is a floating glass panel (NSPanel, non-activating) — doesn't steal focus from the call app.
- Meeting transcripts saved as markdown with YAML frontmatter to `~/Documents/Codec Meetings/`.
