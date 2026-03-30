# Codec

macOS menu bar dictation app — global hotkey triggers record → transcribe → paste into active app.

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
