# Meeting Notetaker — Design Spec

## Context

Codec is a macOS menu bar dictation app. The core loop is: hotkey → record → transcribe → paste. This works well for quick dictation, but for meetings the manual trigger doesn't work — you forget to start recording. This feature adds **automatic call detection** so Codec can prompt or auto-start recording when a Zoom, Slack huddle, or Teams call begins, then transcribe and save notes when it ends.

## Requirements

1. **Auto-detect calls**: Monitor for Zoom, Slack, Teams, FaceTime, Google Meet starting a call
2. **Per-app behavior**: Configurable — auto-record, prompt first, or ignore
3. **Capture both sides**: Record mic audio (you) + system audio (others) via ScreenCaptureKit
4. **Transcribe after call ends**: Batch transcription, not streaming — lower CPU during the meeting
5. **Save to file**: Structured markdown with YAML frontmatter, saved to configurable folder
6. **Coexist with dictation**: Meeting recording runs independently — dictation hotkey still works

## Architecture

### Detection: CoreAudio Device Monitoring

`CallDetectionService` registers `AudioObjectAddPropertyListener` on all input audio devices for `kAudioDevicePropertyDeviceIsRunningSomewhere`.

**Call start detection:**
1. Property listener fires when an input device goes active
2. Cross-reference `NSWorkspace.shared.runningApplications` against the user's monitored app list (matched by bundle ID)
3. If a monitored app is running → trigger call detection
4. Check per-app config: auto-record → start immediately, ask first → send notification, ignore → do nothing

**Call end detection:**
1. Property listener fires when the input device goes inactive
2. Start a 5-second grace period timer (handles mute/unmute, brief network drops)
3. If the device stays inactive after the grace period AND the monitored app is no longer using audio → declare call ended
4. Trigger recording stop + transcription

**Why CoreAudio:**
- Event-driven, zero CPU when idle
- Fires precisely when apps claim/release audio devices — strongest "in a call" signal on macOS
- Requires no permissions for detection alone (Screen Recording only needed for recording)
- Works for any app that uses the microphone, not just apps with known process structures

**Pre-populated bundle IDs:**
| App | Bundle ID |
|-----|-----------|
| Zoom | `us.zoom.xos` |
| Slack | `com.tinyspeck.slackmacgap` |
| Microsoft Teams | `com.microsoft.teams2` |
| FaceTime | `com.apple.FaceTime` |
| Google Meet (Chrome) | `com.google.Chrome` |

**Note on Google Meet**: Chrome's bundle ID is generic — any Chrome tab using the mic would trigger detection. This is an acceptable trade-off for v1; a future enhancement could inspect the active tab URL via accessibility APIs.

Users can add custom apps by bundle ID.

### Recording: Dual Audio Capture

`SystemAudioCaptureService` captures both audio streams and mixes them to a single file.

**System audio (what others say):**
- `SCShareableContent.current` to enumerate running apps
- Create `SCContentFilter` targeting the conferencing app by bundle ID
- Create `SCStream` with audio-only configuration (no video capture)
- Receive `CMSampleBuffer` audio frames via `SCStreamOutput` delegate

**Mic audio (what you say):**
- Separate `AVAudioEngine` instance (independent from `AudioRecorderService` used by dictation)
- Install tap on input node, convert to 16kHz mono float32

**Mixing:**
- Both streams converted to 16kHz mono float32
- Interleave/sum samples into a single buffer
- Write continuously to a WAV file in the temp directory
- File-based writing (not memory accumulation) to handle long meetings

**Why a separate recorder:**
`AudioRecorderService` is coupled to the dictation workflow — single recording, samples accumulated in memory. Meeting recording must run independently so dictation continues to work during meetings.

### Transcription: Chunked Batch Processing

When the call ends, `MeetingRecordingService` triggers transcription.

**Chunking strategy:**
- Split the WAV file into ~25-minute segments with 30-second overlap
- Transcribe each chunk via `WhisperService.transcribe(audioURL:)`
- Concatenate results, deduplicating overlap regions
- This bounds Whisper's memory usage and maintains accuracy on long recordings

**New method on WhisperService:**
```swift
func transcribeChunked(audioURL: URL, chunkDuration: TimeInterval = 1500, overlap: TimeInterval = 30) async -> Result<String, TranscriptionError>
```

### Output Format

Transcripts saved as markdown with YAML frontmatter:

```markdown
---
title: Zoom Meeting
date: 2026-03-29 14:30
duration: 45m 12s
app: Zoom
model: ggml-base.en
---

# Meeting Transcript

[00:00:00] Hello everyone, let's get started...
[00:00:15] Thanks for joining. First topic is...
```

- Default save location: `~/Documents/Codec Meetings/`
- Filename format: `YYYY-MM-DD HHmm - App Name.md`
- macOS notification on completion with clickable link to file

### Orchestration: MeetingRecordingService

Central coordinator with a state machine:

```
States: .idle → .prompted → .recording(duration) → .transcribing(progress) → .saved(url)
                                                                            → .error(message)
```

**Responsibilities:**
- Receives call detection events from `CallDetectionService`
- Checks per-app config and either auto-starts or shows notification prompt
- Manages `SystemAudioCaptureService` lifecycle
- Triggers chunked transcription on call end
- Saves output file and posts notification
- Publishes state for menu bar UI

**Notification prompt (for "Ask first" apps):**
- Uses `UNUserNotificationCenter` with actions: "Start Recording" / "Skip"
- If no response within 15 seconds, don't record
- Notification includes app name: "Zoom call detected — start recording?"

## UI Changes

### Menu Bar

- **During meeting recording**: Icon tints green (using new `DS.meetingGreen` color), distinct from dictation's red
- **Menu dropdown additions**:
  - "Recording: Zoom (12:34)" status line (when recording)
  - "Stop Recording" action (when recording)
  - "Transcribing... 45%" progress (when processing)
- Meeting recording and dictation indicators can coexist

### Settings: New "Meetings" Tab (5th tab)

**Layout:**
- **Master toggle**: "Auto-detect meeting calls" (on/off)
- **Monitored Apps section**:
  - List of apps with toggles and per-app dropdown (Auto-record / Ask first / Ignore)
  - Pre-populated: Zoom, Slack, Teams, FaceTime, Google Meet
  - "Add Custom App..." button (enter bundle ID)
- **Output section**:
  - Folder picker: "Save transcripts to" (default: `~/Documents/Codec Meetings/`)
- **Permissions section**:
  - Screen Recording permission status + "Grant Access" button
  - Notification permission status (needed for "Ask first" prompts)

### Permissions

- **Screen Recording**: Required for system audio capture via ScreenCaptureKit. Requested when user first enables meeting recording or when a recording is about to start.
- **Notifications**: Required for "Ask first" prompts. Requested when user configures any app as "Ask first".
- Both shown in the Meetings settings tab with real-time status.

## New Files

| File | ~Lines | Purpose |
|------|--------|---------|
| `Codec/Services/CallDetectionService.swift` | ~200 | CoreAudio device monitoring, app matching, call start/end events |
| `Codec/Services/SystemAudioCaptureService.swift` | ~250 | ScreenCaptureKit system audio + mic capture, mixing to WAV |
| `Codec/Services/MeetingRecordingService.swift` | ~300 | Orchestration: detect → prompt → record → transcribe → save |
| `Codec/Views/MeetingSettingsView.swift` | ~200 | Meetings tab UI |

## Modified Files

| File | Changes |
|------|---------|
| `Codec/CodecApp.swift` | Create meeting services in AppDelegate; add meeting menu items; add green icon state for meeting recording |
| `Codec/Views/SettingsView.swift` | Add `.meetings` tab case and `MeetingSettingsView` to tab switcher |
| `Codec/Services/WhisperService.swift` | Add `transcribeChunked()` method for long audio files |
| `Codec/Info.plist` | Add `NSScreenCaptureUsageDescription` for Screen Recording permission prompt |
| `Codec/Extensions.swift` | Add `DS.meetingGreen` color token |

## Verification Plan

1. **Detection**: Enable meeting detection in settings, start a Zoom test call → verify `CallDetectionService` fires call-started event
2. **Prompt**: Set Zoom to "Ask first" → verify macOS notification appears with correct actions
3. **Recording**: Start a meeting recording → verify both mic and system audio are captured in the output WAV
4. **Transcription**: End a recording of ~5 minutes → verify chunked transcription produces a valid markdown file
5. **Long recording**: Test with a 30+ minute recording → verify chunking splits correctly and output is coherent
6. **Coexistence**: During a meeting recording, use the dictation hotkey → verify both work independently
7. **Settings UI**: Toggle apps, change folder, check permission states → verify all persist and reflect correctly
8. **Edge cases**: Mute/unmute during call (grace period), app crash during call (cleanup), back-to-back calls

## Future Enhancements (Out of Scope)

- Speaker diarization (who said what) — inspired by Minutes project's pyannote integration
- AI summarization pass (action items, key decisions) — could use Claude API
- Searchable meeting history / index
- Phone voice memo import via watched folder
