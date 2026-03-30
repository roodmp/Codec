import Cocoa
import AVFoundation
import Combine

/// Orchestrates the global dictation flow:
///   hotkey → start recording → hotkey again → stop → transcribe → paste into active app
final class DictationService: ObservableObject {

    enum State: Equatable {
        case idle
        case recording
        case transcribing
        case done(pasted: Bool)
        case error(String)
    }

    @Published var state: State = .idle
    /// Live microphone level (0–1) forwarded from the internal recorder while recording
    @Published var audioLevel: Float = 0
    /// Recording duration in seconds, forwarded from the recorder
    @Published var recordingDuration: TimeInterval = 0
    /// Live transcription preview text, updated every ~2s while recording
    @Published var streamingPreviewText: String = ""

    private let audioRecorder: AudioRecorderService
    private let whisperService: WhisperService
    private let streamingPreview: StreamingPreviewService
    private var levelCancellable: AnyCancellable?
    private var durationCancellable: AnyCancellable?
    private var previewCancellable: AnyCancellable?
    private var onStateChange: ((State) -> Void)?
    /// The app that was frontmost when dictation started — paste goes back here
    private var targetApp: NSRunningApplication?

    init(audioRecorder: AudioRecorderService, whisperService: WhisperService, streamingPreview: StreamingPreviewService) {
        self.audioRecorder = audioRecorder
        self.whisperService = whisperService
        self.streamingPreview = streamingPreview

        levelCancellable = audioRecorder.$audioLevel
            .receive(on: DispatchQueue.main)
            .assign(to: \.audioLevel, on: self)

        durationCancellable = audioRecorder.$recordingDuration
            .receive(on: DispatchQueue.main)
            .assign(to: \.recordingDuration, on: self)

        previewCancellable = streamingPreview.$previewText
            .receive(on: DispatchQueue.main)
            .sink { [weak self] text in
                self?.streamingPreviewText = text
            }
    }

    /// Called by the global hotkey — toggles recording on/off
    func toggle() {
        switch state {
        case .idle, .error, .done:
            startDictation()
        case .recording:
            stopAndTranscribe()
        case .transcribing:
            break
        }
    }

    /// External listener for overlay/menu-bar updates
    func onState(_ handler: @escaping (State) -> Void) {
        onStateChange = handler
    }

    // MARK: - Flow

    private func startDictation() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            break
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                if granted { DispatchQueue.main.async { self.startDictation() } }
            }
            return
        default:
            updateState(.error("Microphone access denied"))
            return
        }

        guard whisperService.modelExists else {
            updateState(.error("No model loaded"))
            return
        }

        targetApp = NSWorkspace.shared.frontmostApplication

        audioRecorder.reset()
        audioRecorder.startRecording()
        updateState(.recording)
        playStartSound()

        if UserDefaults.standard.object(forKey: "liveTranscriptionPreview") as? Bool ?? true {
            streamingPreview.startPreviewing()
        }
    }

    private func stopAndTranscribe() {
        streamingPreview.stopPreviewing()
        updateState(.transcribing)
        playStopSound()

        audioRecorder.stopRecording { [weak self] url in
            guard let self = self, let url = url else {
                self?.updateState(.error("Recording failed"))
                return
            }

            self.whisperService.transcribe(audioURL: url) { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success(let text):
                    let trimmed = Self.cleanForDictation(text)
                    guard !trimmed.isEmpty else {
                        self.updateState(.error("No speech detected"))
                        self.autoResetAfterDelay()
                        return
                    }
                    let pasted = self.pasteText(trimmed)
                    self.updateState(.done(pasted: pasted))
                    self.autoResetFromDone()
                case .failure(let error):
                    self.updateState(.error(error.localizedDescription))
                    self.autoResetAfterDelay()
                }
            }
        }
    }

    // MARK: - Text cleaning

    private static func cleanForDictation(_ text: String) -> String {
        let bulletPrefixes = ["- ", "• ", "* ", "· "]

        // Strip whisper noise annotations like [wind blowing], [BLANK_AUDIO], (music), etc.
        let noisePattern = try! NSRegularExpression(pattern: "\\[.*?\\]|\\(.*?\\)")
        var cleaned = noisePattern.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: ""
        )

        // Strip filler words (word-boundary match to avoid mangling "hum", "umbrella", etc.)
        cleaned = Self.stripFillers(cleaned)

        // Collapse repeated phrases (Whisper hallucination: "Thank you. Thank you. Thank you." → "Thank you.")
        cleaned = Self.collapseRepetitions(cleaned)

        // Collapse multiple spaces left by removals
        while cleaned.contains("  ") { cleaned = cleaned.replacingOccurrences(of: "  ", with: " ") }

        return cleaned
            .components(separatedBy: .newlines)
            .map { line -> String in
                var l = line.trimmingCharacters(in: .whitespaces)
                for prefix in bulletPrefixes {
                    if l.hasPrefix(prefix) { l = String(l.dropFirst(prefix.count)); break }
                }
                return l
            }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Remove filler words that appear as standalone words.
    static func stripFillers(_ text: String) -> String {
        let pattern = try! NSRegularExpression(
            pattern: "\\b(um|uh|er|ah|hmm|mm|mhm|erm|uhh|umm)\\b,?",
            options: .caseInsensitive
        )
        return pattern.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: ""
        )
    }

    /// Collapse 3+ consecutive repetitions of short phrases (1-4 words) into one instance.
    private static func collapseRepetitions(_ text: String) -> String {
        let pattern = try! NSRegularExpression(
            pattern: "\\b(\\w+(?:\\s+\\w+){0,3})[.!?,;]*(?:\\s+\\1[.!?,;]*){2,}",
            options: .caseInsensitive
        )
        return pattern.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1"
        )
    }

    // MARK: - Paste into active app

    @discardableResult
    private func pasteText(_ text: String) -> Bool {
        let mode = UserDefaults.standard.string(forKey: "outputMode") ?? "pasteAndClipboard"

        let shouldCopy = (mode != "pasteOnly")
        let shouldPaste = (mode != "clipboardOnly")

        if shouldCopy {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }

        if shouldPaste {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
            let canPaste = AXIsProcessTrustedWithOptions(options)
            if canPaste {
                if let app = targetApp {
                    app.activate()
                }
                // For paste-only mode, temporarily use clipboard then restore
                if !shouldCopy {
                    let previous = NSPasteboard.general.string(forType: .string)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        self.simulatePaste()
                        // Restore previous clipboard after paste completes
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            NSPasteboard.general.clearContents()
                            if let previous = previous {
                                NSPasteboard.general.setString(previous, forType: .string)
                            }
                        }
                    }
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        self.simulatePaste()
                    }
                }
                return true
            }
            return false
        }

        return shouldCopy
    }

    private func simulatePaste() {
        let source = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true)
        down?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        let up = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false)
        up?.flags = .maskCommand
        up?.post(tap: .cghidEventTap)
    }

    // MARK: - Feedback sounds

    private func playStartSound() { NSSound(named: "Tink")?.play() }
    private func playStopSound()  { NSSound(named: "Pop")?.play()  }

    // MARK: - State management

    private func updateState(_ newState: State) {
        DispatchQueue.main.async {
            self.state = newState
            if newState != .recording { self.audioLevel = 0 }
            if newState == .idle { self.targetApp = nil }
            self.onStateChange?(newState)
        }
    }

    private func autoResetAfterDelay() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if case .error = self?.state { self?.updateState(.idle) }
        }
    }

    private func autoResetFromDone() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            if case .done = self?.state { self?.updateState(.idle) }
        }
    }
}
