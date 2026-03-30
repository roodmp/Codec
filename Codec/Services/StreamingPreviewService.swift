import Foundation
import SwiftWhisper

/// Periodically transcribes accumulated audio samples during recording
/// to provide a live text preview in the overlay pill.
/// Uses a separate Whisper instance to avoid conflicting with the final transcription.
final class StreamingPreviewService: ObservableObject {
    @Published var previewText: String = ""

    private let whisperService: WhisperService
    private let audioRecorder: AudioRecorderService
    private var previewWhisper: Whisper?
    private var timer: Timer?
    private var previewTask: Task<Void, Never>?
    private var isRunningPreview = false

    /// Maximum samples to send for preview inference (~30s at 16kHz).
    /// Keeps latency bounded for long recordings.
    private let maxPreviewSamples = 480_000

    init(whisperService: WhisperService, audioRecorder: AudioRecorderService) {
        self.whisperService = whisperService
        self.audioRecorder = audioRecorder
    }

    func startPreviewing() {
        guard whisperService.modelExists else { return }

        let modelURL = URL(fileURLWithPath: whisperService.modelPath)
        let params = WhisperParams(strategy: .greedy)
        if let lang = WhisperLanguage(rawValue: whisperService.selectedLanguage) {
            params.language = lang
        }
        let combinedPrompt = [whisperService.vocabularyHints, whisperService.transcriptionPrompt]
            .filter { !$0.isEmpty }
            .joined(separator: ". ")
        var promptPointer: UnsafeMutablePointer<CChar>?
        if !combinedPrompt.isEmpty {
            promptPointer = strdup(combinedPrompt)
            params.initial_prompt = UnsafePointer(promptPointer)
        }

        previewWhisper = Whisper(fromFileURL: modelURL, withParams: params)
        if let p = promptPointer { free(p) }

        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    func stopPreviewing() {
        timer?.invalidate()
        timer = nil
        previewTask?.cancel()
        previewTask = nil
        previewWhisper = nil
        isRunningPreview = false
        DispatchQueue.main.async { [weak self] in
            self?.previewText = ""
        }
    }

    private func tick() {
        guard !isRunningPreview else { return }
        guard let whisper = previewWhisper else { return }

        let samples = audioRecorder.snapshotSamples(last: maxPreviewSamples)
        guard samples.count >= 16_000 else { return }

        isRunningPreview = true
        previewTask = Task { [weak self] in
            do {
                let segments = try await whisper.transcribe(audioFrames: samples)
                let rawText = segments
                    .map { $0.text.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty && $0 != "[BLANK_AUDIO]" }
                    .joined(separator: " ")
                let text = DictationService.stripFillers(rawText)
                await MainActor.run {
                    if !text.isEmpty {
                        self?.previewText = text
                    }
                    self?.isRunningPreview = false
                }
            } catch {
                await MainActor.run {
                    self?.isRunningPreview = false
                }
            }
        }
    }
}
