import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox
import Combine

enum RecordingState {
    case idle
    case recording
    case paused
    case processing
}

struct AudioInputDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let name: String
}

class AudioRecorderService: NSObject, ObservableObject {
    @Published var recordingState: RecordingState = .idle
    @Published var recordingDuration: TimeInterval = 0
    @Published var audioLevel: Float = 0
    @Published var savedRecordingURL: URL? = nil
    @Published var errorMessage: String? = nil

    var audioEngine = AVAudioEngine()
    var audioFile: AVAudioFile?
    var recordingURL: URL?
    var durationTimer: Timer?
    var levelTimer: Timer?
    var startTime: Date?

    private let sampleLock = NSLock()
    private var accumulatedSamples: [Float] = []

    var isRecording: Bool { recordingState == .recording }

    override init() {
        super.init()
        setupAudioSession()
    }

    private func setupAudioSession() {
        // macOS doesn't use AVAudioSession the same way as iOS
        // Permissions are handled via Info.plist NSMicrophoneUsageDescription
    }

    func requestMicrophonePermission(completion: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            completion(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async { completion(granted) }
            }
        default:
            completion(false)
        }
    }

    func startRecording() {
        requestMicrophonePermission { [weak self] granted in
            guard let self = self, granted else {
                DispatchQueue.main.async {
                    self?.errorMessage = "Microphone access denied. Enable it in System Settings > Privacy & Security > Microphone."
                }
                return
            }
            DispatchQueue.main.async {
                self.beginRecording()
            }
        }
    }

    func beginRecording() {
        // Save to a temp location first — SessionStore moves it to recordings/ once the title is known
        let filename = "recording_\(Int(Date().timeIntervalSince1970)).wav"
        recordingURL = FileManager.default.temporaryDirectory.appendingPathComponent(filename)

        let inputNode = audioEngine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)

        // Whisper needs 16kHz mono – we'll convert when saving
        let recordingFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                            sampleRate: 16000,
                                            channels: 1,
                                            interleaved: false)!

        guard let url = recordingURL,
              let file = try? AVAudioFile(forWriting: url, settings: recordingFormat.settings) else {
            errorMessage = "Failed to create recording file."
            return
        }
        audioFile = file

        // Install tap with format conversion
        inputNode.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            guard let self = self else { return }

            // Convert to 16kHz mono
            guard let converter = AVAudioConverter(from: inputFormat, to: recordingFormat),
                  let convertedBuffer = AVAudioPCMBuffer(
                    pcmFormat: recordingFormat,
                    frameCapacity: AVAudioFrameCount(recordingFormat.sampleRate * Double(buffer.frameLength) / inputFormat.sampleRate)
                  ) else { return }

            var error: NSError?
            var inputBlock: AVAudioConverterInputBlock? = nil
            var consumed = false
            inputBlock = { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return buffer
            }
            converter.convert(to: convertedBuffer, error: &error, withInputFrom: inputBlock!)

            if error == nil {
                try? self.audioFile?.write(from: convertedBuffer)
                if let floatData = convertedBuffer.floatChannelData?[0] {
                    let count = Int(convertedBuffer.frameLength)
                    let samples = Array(UnsafeBufferPointer(start: floatData, count: count))
                    self.sampleLock.lock()
                    self.accumulatedSamples.append(contentsOf: samples)
                    self.sampleLock.unlock()
                }
                // Update audio level
                let channelData = buffer.floatChannelData?[0]
                if let data = channelData {
                    let frameLength = Int(buffer.frameLength)
                    var sum: Float = 0
                    for i in 0..<frameLength { sum += abs(data[i]) }
                    let avg = sum / Float(frameLength)
                    DispatchQueue.main.async { self.audioLevel = min(avg * 20, 1.0) }
                }
            }
        }

        do {
            applySelectedInputDevice()
            try audioEngine.start()
            recordingState = .recording
            startTime = Date()
            startTimers()
            errorMessage = nil
        } catch {
            errorMessage = "Failed to start audio engine: \(error.localizedDescription)"
        }
    }

    func pauseRecording() {
        guard recordingState == .recording else { return }
        audioEngine.pause()
        recordingState = .paused
        durationTimer?.invalidate()
    }

    func resumeRecording() {
        guard recordingState == .paused else { return }
        try? audioEngine.start()
        recordingState = .recording
        startTimers()
    }

    func stopRecording(completion: @escaping (URL?) -> Void) {
        guard recordingState == .recording || recordingState == .paused else {
            completion(nil)
            return
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.stop()
        audioFile = nil
        durationTimer?.invalidate()
        sampleLock.lock()
        accumulatedSamples.removeAll()
        sampleLock.unlock()
        recordingState = .processing

        let url = recordingURL
        savedRecordingURL = url
        completion(url)
    }

    func cancelRecording() {
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.stop()
        audioFile = nil
        durationTimer?.invalidate()
        recordingDuration = 0
        audioLevel = 0
        recordingState = .idle
        sampleLock.lock()
        accumulatedSamples.removeAll()
        sampleLock.unlock()
        if let url = recordingURL {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func startTimers() {
        durationTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self = self, let start = self.startTime else { return }
            self.recordingDuration += 0.1
        }
    }

    static func formatDuration(_ duration: TimeInterval) -> String {
        let hours = Int(duration) / 3600
        let minutes = (Int(duration) % 3600) / 60
        let seconds = Int(duration) % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    func reset() {
        recordingDuration = 0
        audioLevel = 0
        recordingState = .idle
        savedRecordingURL = nil
        errorMessage = nil
        sampleLock.lock()
        accumulatedSamples.removeAll()
        sampleLock.unlock()
    }

    /// Returns the last `maxCount` accumulated 16kHz mono samples (or all if fewer).
    func snapshotSamples(last maxCount: Int? = nil) -> [Float] {
        sampleLock.lock()
        defer { sampleLock.unlock() }
        if let maxCount, accumulatedSamples.count > maxCount {
            return Array(accumulatedSamples.suffix(maxCount))
        }
        return accumulatedSamples
    }

    // MARK: - Input device selection

    static func availableInputDevices() -> [AudioInputDevice] {
        var propSize: UInt32 = 0
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &propSize) == noErr else { return [] }

        let count = Int(propSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &propSize, &deviceIDs) == noErr else { return [] }

        var result: [AudioInputDevice] = []
        for id in deviceIDs {
            // Check if device has input channels
            var inputAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreamConfiguration,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &inputAddress, 0, nil, &streamSize) == noErr, streamSize > 0 else { continue }

            let bufferListPtr = UnsafeMutablePointer<AudioBufferList>.allocate(capacity: 1)
            defer { bufferListPtr.deallocate() }
            guard AudioObjectGetPropertyData(id, &inputAddress, 0, nil, &streamSize, bufferListPtr) == noErr else { continue }

            let bufferList = UnsafeMutableAudioBufferListPointer(bufferListPtr)
            let inputChannels = bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
            guard inputChannels > 0 else { continue }

            // Get device name
            var nameAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceNameCFString,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var nameRef: CFString = "" as CFString
            var nameSize = UInt32(MemoryLayout<CFString>.size)
            guard AudioObjectGetPropertyData(id, &nameAddress, 0, nil, &nameSize, &nameRef) == noErr else { continue }

            result.append(AudioInputDevice(id: id, name: nameRef as String))
        }
        return result
    }

    func applySelectedInputDevice() {
        let savedID = UserDefaults.standard.integer(forKey: "selectedInputDeviceID")
        guard savedID != 0 else { return } // 0 = system default

        let deviceID = AudioDeviceID(savedID)
        // Verify device still exists
        let devices = Self.availableInputDevices()
        guard devices.contains(where: { $0.id == deviceID }) else { return }

        guard let audioUnit = audioEngine.inputNode.audioUnit else { return }
        var devID = deviceID
        AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global, 0,
            &devID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
    }
}
