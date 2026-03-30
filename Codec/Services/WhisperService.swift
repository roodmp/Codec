import Foundation
import AVFoundation
import Combine
import SwiftWhisper // via SPM: https://github.com/exPHAT/SwiftWhisper

enum TranscriptionError: LocalizedError {
    case modelNotFound
    case modelLoadFailed
    case transcriptionFailed(String)
    case noAudioFile
    case audioReadFailed

    var errorDescription: String? {
        switch self {
        case .modelNotFound:
            return "No model selected. Download one in Settings."
        case .modelLoadFailed:
            return "Failed to load model — the file may be corrupted. Try re-downloading."
        case .transcriptionFailed(let msg):
            return "Transcription failed: \(msg)"
        case .noAudioFile:
            return "No audio file to transcribe."
        case .audioReadFailed:
            return "Failed to read audio file."
        }
    }
}

struct TranscriptionSegment: Identifiable {
    let id = UUID()
    let startTime: TimeInterval  // milliseconds
    let endTime: TimeInterval    // milliseconds
    let text: String

    var formattedTimestamp: String {
        "[\(formatTime(startTime)) → \(formatTime(endTime))]"
    }

    private func formatTime(_ ms: TimeInterval) -> String {
        let s = Int(ms) / 1000
        let m = s / 60
        let sec = s % 60
        return String(format: "%02d:%02d", m, sec)
    }
}

class WhisperService: ObservableObject {
    @Published var isTranscribing = false
    @Published var progress: Double = 0
    @Published var segments: [TranscriptionSegment] = []
    @Published var fullTranscript: String = ""
    @Published var errorMessage: String? = nil

    @Published var modelPath: String {
        didSet { UserDefaults.standard.set(modelPath, forKey: "modelPath") }
    }

    @Published var selectedLanguage: String {
        didSet { UserDefaults.standard.set(selectedLanguage, forKey: "selectedLanguage") }
    }

    @Published var vocabularyHints: String {
        didSet { UserDefaults.standard.set(vocabularyHints, forKey: "vocabularyHints") }
    }

    @Published var transcriptionPrompt: String {
        didSet { UserDefaults.standard.set(transcriptionPrompt, forKey: "transcriptionPrompt") }
    }

    private var transcriptionTask: Task<Void, Never>?

    init() {
        self.modelPath = UserDefaults.standard.string(forKey: "modelPath") ?? ""
        self.selectedLanguage = UserDefaults.standard.string(forKey: "selectedLanguage") ?? "auto"
        self.vocabularyHints = UserDefaults.standard.string(forKey: "vocabularyHints") ?? ""
        self.transcriptionPrompt = UserDefaults.standard.string(forKey: "transcriptionPrompt") ?? ""
    }

    var modelExists: Bool {
        !modelPath.isEmpty && FileManager.default.fileExists(atPath: modelPath)
    }

    var isReady: Bool { modelExists }

    // MARK: - Public API

    func transcribe(audioURL: URL, completion: @escaping (Result<String, TranscriptionError>) -> Void) {
        guard modelExists else {
            completion(.failure(.modelNotFound))
            return
        }

        DispatchQueue.main.async {
            self.isTranscribing = true
            self.progress = 0
            self.segments = []
            self.fullTranscript = ""
            self.errorMessage = nil
        }

        transcriptionTask = Task {
            do {
                let samples = try loadAudioSamples(from: audioURL)
                let modelURL = URL(fileURLWithPath: modelPath)

                let params = WhisperParams(strategy: .greedy)
                if let lang = WhisperLanguage(rawValue: self.selectedLanguage) {
                    params.language = lang
                }
                var promptPointer: UnsafeMutablePointer<CChar>?
                let combinedPrompt = [self.vocabularyHints, self.transcriptionPrompt]
                    .filter { !$0.isEmpty }
                    .joined(separator: ". ")
                if !combinedPrompt.isEmpty {
                    promptPointer = strdup(combinedPrompt)
                    params.initial_prompt = UnsafePointer(promptPointer)
                }
                defer { promptPointer.flatMap { free($0) } }

                let whisper = Whisper(fromFileURL: modelURL, withParams: params)

                let rawSegments = try await whisper.transcribe(audioFrames: samples)

                guard !Task.isCancelled else { return }

                let parsed = rawSegments.compactMap { seg -> TranscriptionSegment? in
                    let text = seg.text.trimmingCharacters(in: .whitespaces)
                    guard !text.isEmpty, text != "[BLANK_AUDIO]" else { return nil }
                    return TranscriptionSegment(
                        startTime: TimeInterval(seg.startTime),
                        endTime: TimeInterval(seg.endTime),
                        text: text
                    )
                }

                let fullText = parsed.map(\.text).joined(separator: "\n")

                await MainActor.run {
                    self.segments = parsed
                    self.fullTranscript = fullText
                    self.isTranscribing = false
                    self.progress = 1.0
                    completion(.success(fullText))
                }
            } catch is CancellationError {
                await MainActor.run {
                    self.isTranscribing = false
                    self.progress = 0
                }
            } catch {
                await MainActor.run {
                    self.isTranscribing = false
                    self.errorMessage = error.localizedDescription
                    completion(.failure(.transcriptionFailed(error.localizedDescription)))
                }
            }
        }
    }

    /// Transcribe a long audio file by splitting into chunks.
    /// Used for meeting recordings that may be 30+ minutes.
    /// - Parameters:
    ///   - audioURL: URL to the WAV file
    ///   - chunkDuration: Duration of each chunk in seconds (default 1500 = 25 min)
    ///   - overlap: Overlap between chunks in seconds (default 30)
    ///   - progressCallback: Called with overall progress 0-1
    func transcribeChunked(
        audioURL: URL,
        chunkDuration: TimeInterval = 1500,
        overlap: TimeInterval = 30,
        progressCallback: ((Double) -> Void)? = nil
    ) async -> Result<(String, [TranscriptionSegment]), TranscriptionError> {
        guard modelExists else {
            return .failure(.modelNotFound)
        }

        let samples: [Float]
        do {
            samples = try loadAudioSamples(from: audioURL)
        } catch {
            return .failure(.audioReadFailed)
        }

        let sampleRate: Double = 16000
        let samplesPerChunk = Int(chunkDuration * sampleRate)
        let overlapSamples = Int(overlap * sampleRate)

        // If the audio fits in a single chunk, transcribe directly
        if samples.count <= samplesPerChunk {
            do {
                let modelURL = URL(fileURLWithPath: modelPath)
                let params = WhisperParams(strategy: .greedy)
                if let lang = WhisperLanguage(rawValue: self.selectedLanguage) {
                    params.language = lang
                }
                var promptPointer: UnsafeMutablePointer<CChar>?
                let combinedPrompt = [self.vocabularyHints, self.transcriptionPrompt]
                    .filter { !$0.isEmpty }
                    .joined(separator: ". ")
                if !combinedPrompt.isEmpty {
                    promptPointer = strdup(combinedPrompt)
                    params.initial_prompt = UnsafePointer(promptPointer)
                }
                defer { promptPointer.flatMap { free($0) } }

                let whisper = Whisper(fromFileURL: modelURL, withParams: params)
                let rawSegments = try await whisper.transcribe(audioFrames: samples)

                let parsed = rawSegments.compactMap { seg -> TranscriptionSegment? in
                    let text = seg.text.trimmingCharacters(in: .whitespaces)
                    guard !text.isEmpty, text != "[BLANK_AUDIO]" else { return nil }
                    return TranscriptionSegment(
                        startTime: TimeInterval(seg.startTime),
                        endTime: TimeInterval(seg.endTime),
                        text: text
                    )
                }
                let fullText = parsed.map(\.text).joined(separator: "\n")
                progressCallback?(1.0)
                return .success((fullText, parsed))
            } catch {
                return .failure(.transcriptionFailed(error.localizedDescription))
            }
        }

        // Build chunk ranges
        var chunkRanges: [(start: Int, end: Int)] = []
        var start = 0
        while start < samples.count {
            let end = min(start + samplesPerChunk, samples.count)
            chunkRanges.append((start: start, end: end))
            let nextStart = start + samplesPerChunk - overlapSamples
            if nextStart <= start { break } // safety check
            start = nextStart
            if end == samples.count { break }
        }

        let totalChunks = chunkRanges.count
        var allSegments: [TranscriptionSegment] = []
        var tempFiles: [URL] = []

        for (index, range) in chunkRanges.enumerated() {
            // Check for cancellation between chunks
            if Task.isCancelled { break }

            let chunkSamples = Array(samples[range.start..<range.end])
            let chunkOffsetMs = Double(range.start) / sampleRate * 1000.0

            let tempURL: URL
            do {
                tempURL = try writeSamplesToTempWAV(chunkSamples)
                tempFiles.append(tempURL)
            } catch {
                // If we can't write the chunk, skip it but continue
                continue
            }

            do {
                let modelURL = URL(fileURLWithPath: modelPath)
                let params = WhisperParams(strategy: .greedy)
                if let lang = WhisperLanguage(rawValue: self.selectedLanguage) {
                    params.language = lang
                }
                var promptPointer: UnsafeMutablePointer<CChar>?
                let combinedPrompt = [self.vocabularyHints, self.transcriptionPrompt]
                    .filter { !$0.isEmpty }
                    .joined(separator: ". ")
                if !combinedPrompt.isEmpty {
                    promptPointer = strdup(combinedPrompt)
                    params.initial_prompt = UnsafePointer(promptPointer)
                }
                defer { promptPointer.flatMap { free($0) } }

                let whisper = Whisper(fromFileURL: modelURL, withParams: params)
                let chunkAudioSamples = try loadAudioSamples(from: tempURL)
                let rawSegments = try await whisper.transcribe(audioFrames: chunkAudioSamples)

                let parsed = rawSegments.compactMap { seg -> TranscriptionSegment? in
                    let text = seg.text.trimmingCharacters(in: .whitespaces)
                    guard !text.isEmpty, text != "[BLANK_AUDIO]" else { return nil }
                    return TranscriptionSegment(
                        startTime: TimeInterval(seg.startTime) + chunkOffsetMs,
                        endTime: TimeInterval(seg.endTime) + chunkOffsetMs,
                        text: text
                    )
                }

                // Deduplicate overlap: skip segments whose startTime falls before
                // the previous chunk's last segment endTime
                if let lastExisting = allSegments.last {
                    let filtered = parsed.filter { $0.startTime >= lastExisting.endTime }
                    allSegments.append(contentsOf: filtered)
                } else {
                    allSegments.append(contentsOf: parsed)
                }
            } catch {
                // If one chunk fails, continue with what we have
            }

            progressCallback?(Double(index + 1) / Double(totalChunks))
        }

        // Clean up temp chunk files
        for tempURL in tempFiles {
            try? FileManager.default.removeItem(at: tempURL)
        }

        let fullText = allSegments.map(\.text).joined(separator: "\n")
        return .success((fullText, allSegments))
    }

    private func writeSamplesToTempWAV(_ samples: [Float]) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("chunk_\(UUID().uuidString).wav")
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        memcpy(buffer.floatChannelData![0], samples, samples.count * MemoryLayout<Float>.size)
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        return url
    }

    func cancelTranscription() {
        transcriptionTask?.cancel()
        transcriptionTask = nil
        DispatchQueue.main.async {
            self.isTranscribing = false
            self.progress = 0
        }
    }

    // MARK: - Audio loading

    func loadAudioSamples(from url: URL) throws -> [Float] {
        guard let audioFile = try? AVAudioFile(forReading: url) else {
            throw TranscriptionError.audioReadFailed
        }

        let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16000,
            channels: 1,
            interleaved: false
        )!

        let frameCount = AVAudioFrameCount(audioFile.length)
        guard frameCount > 0 else { throw TranscriptionError.audioReadFailed }

        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: frameCount) else {
            throw TranscriptionError.audioReadFailed
        }

        let fileFormat = audioFile.processingFormat
        if fileFormat.sampleRate == 16000 && fileFormat.channelCount == 1 {
            try audioFile.read(into: outBuffer)
        } else {
            guard let converter = AVAudioConverter(from: fileFormat, to: targetFormat),
                  let srcBuffer = AVAudioPCMBuffer(pcmFormat: fileFormat, frameCapacity: frameCount) else {
                throw TranscriptionError.audioReadFailed
            }
            try audioFile.read(into: srcBuffer)
            var convertError: NSError?
            var didConsume = false
            converter.convert(to: outBuffer, error: &convertError) { _, outStatus in
                if didConsume { outStatus.pointee = .noDataNow; return nil }
                didConsume = true
                outStatus.pointee = .haveData
                return srcBuffer
            }
            if convertError != nil { throw TranscriptionError.audioReadFailed }
        }

        guard let channelData = outBuffer.floatChannelData?[0] else {
            throw TranscriptionError.audioReadFailed
        }
        return Array(UnsafeBufferPointer(start: channelData, count: Int(outBuffer.frameLength)))
    }

    // MARK: - Export

    func exportTranscript(segments: [TranscriptionSegment], title: String) -> String {
        var output = "# Transcript: \(title)\n"
        output += "Generated: \(DateFormatter.localizedString(from: Date(), dateStyle: .long, timeStyle: .medium))\n\n"
        output += "---\n\n"
        if segments.count == 1 && segments[0].startTime == 0 {
            output += segments[0].text
        } else {
            for seg in segments {
                if seg.startTime > 0 || seg.endTime > 0 {
                    output += "\(seg.formattedTimestamp)\n\(seg.text)\n\n"
                } else {
                    output += "\(seg.text)\n\n"
                }
            }
        }
        return output
    }
}
