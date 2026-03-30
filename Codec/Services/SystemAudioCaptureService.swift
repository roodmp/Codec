import Foundation
import AVFoundation
import CoreAudio
import ScreenCaptureKit
import Combine

enum SystemAudioCaptureError: LocalizedError {
    case appNotFound(String)
    case noScreenRecordingPermission
    case streamConfigurationFailed
    case audioEngineStartFailed(String)

    var errorDescription: String? {
        switch self {
        case .appNotFound(let bundleID):
            return "Could not find running application with bundle ID: \(bundleID)"
        case .noScreenRecordingPermission:
            return "Screen Recording permission is required to capture system audio. Enable it in System Settings > Privacy & Security > Screen Recording."
        case .streamConfigurationFailed:
            return "Failed to configure the audio capture stream."
        case .audioEngineStartFailed(let reason):
            return "Failed to start microphone capture: \(reason)"
        }
    }
}

@available(macOS 13.0, *)
class SystemAudioCaptureService: NSObject, ObservableObject {

    @Published var isCapturing: Bool = false
    @Published var duration: TimeInterval = 0
    @Published var audioLevel: Float = 0
    @Published var errorMessage: String?

    private var scStream: SCStream?
    private var audioEngine: AVAudioEngine?
    private var audioFile: AVAudioFile?
    private var recordingURL: URL?
    private var durationTimer: Timer?
    private var startTime: Date?
    private let fileLock = NSLock()
    private var micConverter: AVAudioConverter?

    // MARK: - Core API

    /// Start capturing system audio from the specified app + mic audio
    /// - Parameters:
    ///   - bundleID: The bundle identifier of the app to capture system audio from
    ///   - inputDeviceID: Optional specific input device (0 = system default)
    func startCapture(appBundleID: String, inputDeviceID: AudioDeviceID = 0) async throws {
        guard Self.hasScreenRecordingPermission() else {
            throw SystemAudioCaptureError.noScreenRecordingPermission
        }

        // Get shareable content
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)

        guard let display = content.displays.first else {
            throw SystemAudioCaptureError.streamConfigurationFailed
        }

        // Build content filter: app-specific if bundle ID provided, display-wide for manual recording
        let contentFilter: SCContentFilter
        if !appBundleID.isEmpty,
           let targetApp = content.applications.first(where: { $0.bundleIdentifier == appBundleID }) {
            contentFilter = SCContentFilter(display: display,
                                            including: [targetApp],
                                            exceptingWindows: [])
        } else if appBundleID.isEmpty {
            // Manual recording: capture all system audio
            contentFilter = SCContentFilter(display: display,
                                            excludingApplications: [],
                                            exceptingWindows: [])
        } else {
            throw SystemAudioCaptureError.appNotFound(appBundleID)
        }

        // Prepare output file
        let filename = "system_capture_\(Int(Date().timeIntervalSince1970)).wav"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        recordingURL = url

        let recordingFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                            sampleRate: 16000,
                                            channels: 1,
                                            interleaved: false)!
        guard let file = try? AVAudioFile(forWriting: url, settings: recordingFormat.settings) else {
            throw SystemAudioCaptureError.streamConfigurationFailed
        }

        audioFile = file

        let streamConfig = SCStreamConfiguration()
        streamConfig.capturesAudio = true
        streamConfig.excludesCurrentProcessAudio = false
        streamConfig.sampleRate = 16000
        streamConfig.channelCount = 1
        // SCStream requires video config even if we only want audio — minimize overhead
        streamConfig.width = 2
        streamConfig.height = 2

        let stream = SCStream(filter: contentFilter, configuration: streamConfig, delegate: nil)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: DispatchQueue(label: "com.codec.systemAudioCapture"))
        scStream = stream

        // Start system audio capture
        try await stream.startCapture()

        // Start mic capture
        try startMicCapture(inputDeviceID: inputDeviceID, recordingFormat: recordingFormat)

        // Update state on main thread
        await MainActor.run {
            isCapturing = true
            duration = 0
            errorMessage = nil
            startTime = Date()
            startDurationTimer()
        }
    }

    /// Stop capturing and return the URL of the recorded WAV file
    func stopCapture() -> URL? {
        guard isCapturing else { return nil }

        // Stop SCStream
        if let stream = scStream {
            stream.stopCapture { error in
                if let error { print("[SystemAudioCapture] stopCapture error: \(error)") }
            }
            scStream = nil
        }

        // Stop mic engine
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            audioEngine = nil
            micConverter = nil
        }

        // Close audio file
        fileLock.lock()
        audioFile = nil
        fileLock.unlock()

        // Stop timer and update state
        durationTimer?.invalidate()
        durationTimer = nil

        isCapturing = false
        duration = 0
        audioLevel = 0

        return recordingURL
    }

    /// Check if Screen Recording permission is granted
    static func hasScreenRecordingPermission() -> Bool {
        // On macOS 13+, CGWindowListCopyWindowInfo requires screen recording permission
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
        return windows != nil
    }

    // MARK: - Mic Capture

    private func startMicCapture(inputDeviceID: AudioDeviceID, recordingFormat: AVAudioFormat) throws {
        let engine = AVAudioEngine()
        audioEngine = engine

        // Apply specific input device if requested
        if inputDeviceID != 0 {
            if let audioUnit = engine.inputNode.audioUnit {
                var devID = inputDeviceID
                AudioUnitSetProperty(
                    audioUnit,
                    kAudioOutputUnitProperty_CurrentDevice,
                    kAudioUnitScope_Global, 0,
                    &devID,
                    UInt32(MemoryLayout<AudioDeviceID>.size)
                )
            }
        }

        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)

        let converter = AVAudioConverter(from: inputFormat, to: recordingFormat)
        micConverter = converter

        inputNode.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            guard let self = self else { return }

            // Convert to 16kHz mono
            guard let converter = self.micConverter,
                  let convertedBuffer = AVAudioPCMBuffer(
                    pcmFormat: recordingFormat,
                    frameCapacity: AVAudioFrameCount(recordingFormat.sampleRate * Double(buffer.frameLength) / inputFormat.sampleRate)
                  ) else { return }

            var error: NSError?
            var consumed = false
            let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return buffer
            }
            converter.convert(to: convertedBuffer, error: &error, withInputFrom: inputBlock)

            if error == nil, convertedBuffer.frameLength > 0 {
                self.fileLock.lock()
                try? self.audioFile?.write(from: convertedBuffer)
                self.fileLock.unlock()

                // Update audio level from mic input
                if let channelData = buffer.floatChannelData?[0] {
                    let frameLength = Int(buffer.frameLength)
                    var sum: Float = 0
                    for i in 0..<frameLength { sum += abs(channelData[i]) }
                    let avg = sum / Float(frameLength)
                    DispatchQueue.main.async { self.audioLevel = min(avg * 20, 1.0) }
                }
            }
        }

        do {
            try engine.start()
        } catch {
            audioEngine = nil
            throw SystemAudioCaptureError.audioEngineStartFailed(error.localizedDescription)
        }
    }

    // MARK: - Duration Timer

    private func startDurationTimer() {
        durationTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self = self, let start = self.startTime else { return }
            self.duration = Date().timeIntervalSince(start)
        }
    }
}

// MARK: - SCStreamOutput

@available(macOS 13.0, *)
extension SystemAudioCaptureService: SCStreamOutput {

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        guard sampleBuffer.isValid else { return }

        // Extract audio samples from the CMSampleBuffer
        guard let blockBuffer = sampleBuffer.dataBuffer else { return }

        var lengthAtOffset: Int = 0
        var totalLength: Int = 0
        var dataPointer: UnsafeMutablePointer<Int8>?

        let status = CMBlockBufferGetDataPointer(blockBuffer, atOffset: 0, lengthAtOffsetOut: &lengthAtOffset, totalLengthOut: &totalLength, dataPointerOut: &dataPointer)
        guard status == kCMBlockBufferNoErr, let data = dataPointer else { return }

        // Get the format description to understand the audio layout
        guard let formatDesc = sampleBuffer.formatDescription,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else { return }

        let sampleCount = totalLength / MemoryLayout<Float>.size
        guard sampleCount > 0 else { return }

        // Create an AVAudioPCMBuffer with the system audio samples
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                   sampleRate: Double(asbd.pointee.mSampleRate),
                                   channels: AVAudioChannelCount(asbd.pointee.mChannelsPerFrame),
                                   interleaved: false)!

        let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                         sampleRate: 16000,
                                         channels: 1,
                                         interleaved: false)!

        // If format already matches our target, write directly
        if Int(asbd.pointee.mSampleRate) == 16000 && asbd.pointee.mChannelsPerFrame == 1 {
            guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat,
                                                    frameCapacity: AVAudioFrameCount(sampleCount)) else { return }
            pcmBuffer.frameLength = AVAudioFrameCount(sampleCount)
            if let dest = pcmBuffer.floatChannelData?[0] {
                data.withMemoryRebound(to: Float.self, capacity: sampleCount) { src in
                    dest.update(from: src, count: sampleCount)
                }
            }

            fileLock.lock()
            try? audioFile?.write(from: pcmBuffer)
            fileLock.unlock()
        } else {
            // Need to convert to 16kHz mono
            let frameCount = totalLength / Int(asbd.pointee.mBytesPerFrame)
            guard frameCount > 0,
                  let srcBuffer = AVAudioPCMBuffer(pcmFormat: format,
                                                    frameCapacity: AVAudioFrameCount(frameCount)) else { return }
            srcBuffer.frameLength = AVAudioFrameCount(frameCount)

            // Copy raw data into the source buffer
            if asbd.pointee.mChannelsPerFrame == 1, let dest = srcBuffer.floatChannelData?[0] {
                data.withMemoryRebound(to: Float.self, capacity: frameCount) { src in
                    dest.update(from: src, count: frameCount)
                }
            } else if let channelData = srcBuffer.floatChannelData {
                // Interleaved or multi-channel: copy per-frame
                let channels = Int(asbd.pointee.mChannelsPerFrame)
                data.withMemoryRebound(to: Float.self, capacity: frameCount * channels) { src in
                    for ch in 0..<channels {
                        for frame in 0..<frameCount {
                            channelData[ch][frame] = src[frame * channels + ch]
                        }
                    }
                }
            }

            guard let converter = AVAudioConverter(from: format, to: targetFormat),
                  let convertedBuffer = AVAudioPCMBuffer(
                    pcmFormat: targetFormat,
                    frameCapacity: AVAudioFrameCount(Double(frameCount) * 16000.0 / asbd.pointee.mSampleRate) + 1
                  ) else { return }

            var error: NSError?
            var consumed = false
            let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return srcBuffer
            }
            converter.convert(to: convertedBuffer, error: &error, withInputFrom: inputBlock)

            if error == nil, convertedBuffer.frameLength > 0 {
                fileLock.lock()
                try? audioFile?.write(from: convertedBuffer)
                fileLock.unlock()
            }
        }
    }
}
