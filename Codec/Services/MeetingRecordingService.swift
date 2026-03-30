import Foundation
import AVFoundation
import Cocoa
import Combine
import UserNotifications
import os.log

private let logger = Logger(subsystem: "com.mrood.Codec", category: "MeetingRecording")

enum MeetingState: Equatable {
    case idle
    case prompted(app: String)
    case recording(app: String)
    case transcribing(progress: Double)
    case saved(url: URL)
    case error(String)
}

@available(macOS 13.0, *)
class MeetingRecordingService: NSObject, ObservableObject, UNUserNotificationCenterDelegate {

    // MARK: - Published State

    @Published var state: MeetingState = .idle
    @Published var recordingDuration: TimeInterval = 0
    @Published var audioLevel: Float = 0

    // MARK: - Dependencies

    let callDetection: CallDetectionService
    let audioCapture: SystemAudioCaptureService
    let whisperService: WhisperService

    // MARK: - Persisted Settings

    var meetingOutputFolder: String {
        get { UserDefaults.standard.string(forKey: "meetingOutputFolder") ?? "~/Documents/Codec Meetings" }
        set { UserDefaults.standard.set(newValue, forKey: "meetingOutputFolder") }
    }

    var meetingDetectionEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: "meetingDetectionEnabled") }
        set { UserDefaults.standard.set(newValue, forKey: "meetingDetectionEnabled") }
    }

    // MARK: - Private

    private var cancellables = Set<AnyCancellable>()
    private var promptTimer: Timer?
    private var recordingStartTime: Date?
    private var recordingApp: MonitoredApp?

    // MARK: - Init

    init(callDetection: CallDetectionService, audioCapture: SystemAudioCaptureService, whisperService: WhisperService) {
        self.callDetection = callDetection
        self.audioCapture = audioCapture
        self.whisperService = whisperService
        super.init()
    }

    // MARK: - Setup

    func setup() {
        UNUserNotificationCenter.current().delegate = self

        callDetection.onCallStarted = { [weak self] app in
            self?.handleCallStarted(app)
        }

        callDetection.onCallEnded = { [weak self] session in
            self?.handleCallEnded(session)
        }

        // Register notification category once
        let startAction = UNNotificationAction(identifier: "START_RECORDING", title: "Start Recording", options: [.foreground])
        let skipAction = UNNotificationAction(identifier: "SKIP_RECORDING", title: "Skip", options: [])
        let category = UNNotificationCategory(identifier: "MEETING_PROMPT", actions: [startAction, skipAction], intentIdentifiers: [])
        UNUserNotificationCenter.current().setNotificationCategories([category])

        if meetingDetectionEnabled {
            callDetection.startMonitoring()
        }

        audioCapture.$duration
            .receive(on: DispatchQueue.main)
            .assign(to: \.recordingDuration, on: self)
            .store(in: &cancellables)

        audioCapture.$audioLevel
            .receive(on: DispatchQueue.main)
            .assign(to: \.audioLevel, on: self)
            .store(in: &cancellables)
    }

    // MARK: - Call Detection Handlers

    private func handleCallStarted(_ app: MonitoredApp) {
        logger.info("handleCallStarted: \(app.name), behavior: \(app.behavior.rawValue), current state: \(String(describing: self.state))")
        guard state == .idle else {
            logger.info("Ignoring call start — not idle")
            return
        }

        switch app.behavior {
        case .autoRecord:
            logger.info("Auto-recording for \(app.name)")
            startRecording(for: app)
        case .askFirst:
            logger.info("Prompting for \(app.name)")
            state = .prompted(app: app.name)
            sendRecordingPrompt(for: app)
        case .ignore:
            break
        }
    }

    private func handleCallEnded(_ session: CallSession) {
        guard case .recording = state else { return }

        let capturedDuration = recordingDuration
        let url = audioCapture.stopCapture()
        NSSound(named: "Pop")?.play()
        self.recordingDuration = capturedDuration  // Preserve after capture resets

        guard let url = url else {
            state = .error("No audio recorded")
            autoResetAfterDelay()
            return
        }

        state = .transcribing(progress: 0)
        transcribeAndSave(audioURL: url, appName: session.app.name, startTime: session.startTime)
    }

    // MARK: - Recording

    func startRecording(for app: MonitoredApp) {
        state = .recording(app: app.name)
        recordingApp = app
        recordingStartTime = Date()

        let deviceID = UserDefaults.standard.integer(forKey: "selectedInputDeviceID")

        Task {
            do {
                try await audioCapture.startCapture(appBundleID: app.id, inputDeviceID: AudioDeviceID(deviceID))
            } catch {
                await MainActor.run {
                    self.state = .error(error.localizedDescription)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                        self?.state = .idle
                    }
                }
            }
        }

        NSSound(named: "Tink")?.play()
    }

    /// Manual recording start from menu bar — captures system-wide audio without a specific app target.
    func startManualRecording() {
        let manualApp = MonitoredApp(id: "", name: "Meeting", behavior: .autoRecord, enabled: true)
        startRecording(for: manualApp)
    }

    func stopRecording() {
        guard case .recording(let appName) = state else { return }

        let app = recordingApp ?? MonitoredApp(id: "", name: appName, behavior: .autoRecord, enabled: true)
        let startTime = recordingStartTime ?? Date()
        let session = CallSession(app: app, startTime: startTime)

        handleCallEnded(session)
    }

    // MARK: - Notification Prompt

    private func sendRecordingPrompt(for app: MonitoredApp) {
        showPromptPanel(for: app)

        // Auto-dismiss after 15 seconds
        promptTimer?.invalidate()
        promptTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            if case .prompted = self.state {
                logger.info("Prompt timed out for \(app.name)")
                self.state = .idle
                self.dismissPromptPanel()
                self.callDetection.resetActiveCall()
            }
        }
    }

    private var promptPanel: MeetingPromptPanel?

    private func showPromptPanel(for app: MonitoredApp) {
        dismissPromptPanel()

        let panel = MeetingPromptPanel(appName: app.name)

        panel.onRecord = { [weak self] in
            self?.dismissPromptPanel()
            self?.promptTimer?.invalidate()
            if case .prompted(let appName) = self?.state {
                if let app = self?.callDetection.monitoredApps.first(where: { $0.name == appName }) {
                    self?.startRecording(for: app)
                }
            }
        }

        panel.onSkip = { [weak self] in
            self?.dismissPromptPanel()
            self?.promptTimer?.invalidate()
            self?.state = .idle
            self?.callDetection.resetActiveCall()
        }

        promptPanel = panel
        panel.show()
        NSSound(named: "Tink")?.play()
        logger.info("Prompt panel shown for \(app.name)")
    }

    private func dismissPromptPanel() {
        promptPanel?.dismiss()
        promptPanel = nil
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // Show notification as banner even when the app is active / LSUIElement
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        switch response.actionIdentifier {
        case "START_RECORDING":
            if case .prompted(let appName) = state {
                if let app = callDetection.monitoredApps.first(where: { $0.name == appName }) {
                    startRecording(for: app)
                }
            }
        case "SKIP_RECORDING":
            state = .idle
        default:
            break
        }

        completionHandler()
    }

    // MARK: - Transcription

    private func transcribeAndSave(audioURL: URL, appName: String, startTime: Date) {
        Task { [weak self] in
            guard let self else { return }
            let result = await self.whisperService.transcribeChunked(
                audioURL: audioURL,
                progressCallback: { progress in
                    DispatchQueue.main.async { [weak self] in
                        self?.state = .transcribing(progress: progress)
                    }
                }
            )

            await MainActor.run {
                switch result {
                case .success(let (_, segments)):
                    do {
                        let savedURL = try self.saveTranscript(
                            segments: segments,
                            appName: appName,
                            startTime: startTime
                        )

                        // Clean up temp audio file
                        try? FileManager.default.removeItem(at: audioURL)

                        self.state = .saved(url: savedURL)
                        self.sendCompletionNotification(fileURL: savedURL)

                        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                            if case .saved = self?.state {
                                self?.state = .idle
                                self?.callDetection.resetActiveCall()
                            }
                        }
                    } catch {
                        self.state = .error(error.localizedDescription)
                        self.autoResetAfterDelay()
                    }

                case .failure(let error):
                    self.state = .error(error.localizedDescription)
                    self.autoResetAfterDelay()
                }
            }
        }
    }

    private func saveTranscript(segments: [TranscriptionSegment], appName: String, startTime: Date) throws -> URL {
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd HH:mm"
        let formattedDate = dateFormatter.string(from: startTime)

        let duration = recordingDuration
        let durationString = AudioRecorderService.formatDuration(duration)

        let modelFilename = (whisperService.modelPath as NSString).lastPathComponent

        var markdown = "---\n"
        markdown += "title: \(appName) Meeting\n"
        markdown += "date: \(formattedDate)\n"
        markdown += "duration: \(durationString)\n"
        markdown += "app: \(appName)\n"
        markdown += "model: \(modelFilename)\n"
        markdown += "---\n\n"
        markdown += "# Meeting Transcript\n\n"

        for segment in segments {
            let timestamp = formatSegmentTimestamp(segment.startTime)
            markdown += "\(timestamp) \(segment.text)\n\n"
        }

        // Ensure output folder exists
        let folderPath = (meetingOutputFolder as NSString).expandingTildeInPath
        let folderURL = URL(fileURLWithPath: folderPath)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

        // Build filename
        let fileDateFormatter = DateFormatter()
        fileDateFormatter.dateFormat = "yyyy-MM-dd HHmm"
        let fileDate = fileDateFormatter.string(from: startTime)
        let filename = "\(fileDate) - \(appName).md"
        let fileURL = folderURL.appendingPathComponent(filename)

        try markdown.write(to: fileURL, atomically: true, encoding: .utf8)

        return fileURL
    }

    private func formatSegmentTimestamp(_ ms: TimeInterval) -> String {
        let totalSeconds = Int(ms) / 1000
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        return String(format: "[%02d:%02d:%02d]", hours, minutes, seconds)
    }

    // MARK: - Completion Notification

    private func sendCompletionNotification(fileURL: URL) {
        let content = UNMutableNotificationContent()
        content.title = "Meeting transcription complete"
        content.body = fileURL.path

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 0.1, repeats: false)
        let request = UNNotificationRequest(identifier: "meeting-complete-\(UUID().uuidString)", content: content, trigger: trigger)

        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - Detection Toggle

    func setDetectionEnabled(_ enabled: Bool) {
        meetingDetectionEnabled = enabled

        if enabled {
            callDetection.startMonitoring()
        } else {
            callDetection.stopMonitoring()
        }
    }

    // MARK: - Helpers

    private func autoResetAfterDelay() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if case .error = self?.state {
                self?.state = .idle
                self?.callDetection.resetActiveCall()
            }
        }
    }
}
