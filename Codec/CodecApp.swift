import SwiftUI
import Cocoa
import Combine
import AVFoundation

@main
struct CodecApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent(appDelegate: appDelegate)
        } label: {
            MenuBarLabel(appDelegate: appDelegate)
        }
    }
}

struct MenuBarContent: View {
    @ObservedObject var appDelegate: AppDelegate

    var body: some View {
        Button(action: { appDelegate.triggerDictation() }) {
            HStack {
                Text("Dictate")
                Spacer()
                Text(appDelegate.hotkeyService.currentCombo.displayName)
                    .foregroundStyle(.secondary)
            }
        }
        if let meetingService = appDelegate.meetingService {
            MeetingMenuSection(meetingService: meetingService)
        }
        Divider()
        Button("Settings") {
            appDelegate.openSettings()
        }
        Button("Quit") {
            NSApplication.shared.terminate(nil)
        }
    }
}

// MARK: - Meeting menu section

struct MeetingMenuSection: View {
    @ObservedObject var meetingService: MeetingRecordingService

    var body: some View {
        switch meetingService.state {
        case .recording(let app):
            HStack {
                Text("Recording: \(app)")
                Spacer()
                Text(AudioRecorderService.formatDuration(meetingService.recordingDuration))
                    .foregroundStyle(.secondary)
            }
            Button("Stop Recording") {
                meetingService.stopRecording()
            }
        case .transcribing(let progress):
            Text("Transcribing... \(Int(progress * 100))%")
        case .saved:
            Text("Transcription saved")
        case .idle, .prompted, .error:
            Button("Record Meeting (Beta)") {
                meetingService.startManualRecording()
            }
        }
    }
}

// MARK: - Menu bar label (needs @ObservedObject for reactivity)

struct MenuBarLabel: View {
    @ObservedObject var appDelegate: AppDelegate

    private var menuBarIcon: some View {
        let symbolName = appDelegate.menuBarFilled ? "waveform.circle.fill" : "waveform.circle"
        let colors: [NSColor] = appDelegate.menuBarFilled
            ? [.white, NSColor(appDelegate.menuBarTint)]
            : [.labelColor]
        let config = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: colors))
        let nsImage = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Codec")?
            .withSymbolConfiguration(config)
        return Image(nsImage: nsImage ?? NSImage())
    }

    var body: some View {
        HStack(spacing: 4) {
            menuBarIcon
            if !appDelegate.recordingTimerText.isEmpty {
                Text(appDelegate.recordingTimerText)
                    .font(.system(size: 11, design: .monospaced))
            }
        }
    }
}

// MARK: - App Delegate (global hotkey + dictation + overlay)

final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {

    let whisperService = WhisperService()
    let modelManager = ModelManager()
    let hotkeyService = GlobalHotkeyService()

    @Published var menuBarTint: Color = .gray
    @Published var menuBarFilled: Bool = false
    @Published var settingsOpen: Bool = false
    @Published var recordingTimerText: String = ""

    private var dictationService: DictationService?
    @Published private(set) var meetingService: MeetingRecordingService?
    private var overlayWindow: DictationOverlayWindow?
    private var settingsWindow: NSWindow?
    private var timerCancellable: AnyCancellable?
    private var meetingStateCancellable: AnyCancellable?
    private var meetingTimerCancellable: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let recorder = AudioRecorderService()
        let streamingPreview = StreamingPreviewService(
            whisperService: whisperService,
            audioRecorder: recorder
        )
        dictationService = DictationService(
            audioRecorder: recorder,
            whisperService: whisperService,
            streamingPreview: streamingPreview
        )

        // Meeting notetaker services
        let callDetection = CallDetectionService()
        let systemAudioCapture = SystemAudioCaptureService()
        let meeting = MeetingRecordingService(
            callDetection: callDetection,
            audioCapture: systemAudioCapture,
            whisperService: whisperService
        )
        meeting.setup()
        meetingService = meeting
        setupMeetingObserver()

        autoSelectModel()
        setupOverlay()
        registerHotkey()

        // Open Settings on first launch or whenever a required permission is missing
        let hasLaunched = UserDefaults.standard.bool(forKey: "hasLaunchedBefore")
        let micOK = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let axOK = AXIsProcessTrusted()
        if !hasLaunched || !micOK || !axOK {
            UserDefaults.standard.set(true, forKey: "hasLaunchedBefore")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.openSettings()
            }
        }
    }

    private func autoSelectModel() {
        guard !whisperService.modelExists else { return }
        if let first = modelManager.availableModels.first(where: { modelManager.isDownloaded($0) }) {
            whisperService.modelPath = modelManager.localURL(for: first).path
        }
    }

    // MARK: - Meeting observer

    private func setupMeetingObserver() {
        guard let meeting = meetingService else { return }
        meetingStateCancellable = meeting.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                self?.updateMenuBarForMeeting(state: state)
            }
    }

    private func updateMenuBarForMeeting(state: MeetingState) {
        switch state {
        case .recording:
            menuBarFilled = true
            menuBarTint = DS.meetingGreen
            // Show meeting duration in menu bar
            meetingTimerCancellable = meetingService?.$recordingDuration
                .receive(on: DispatchQueue.main)
                .sink { [weak self] duration in
                    self?.recordingTimerText = AudioRecorderService.formatDuration(duration)
                }
        case .transcribing:
            menuBarFilled = true
            menuBarTint = DS.accentBlue
            meetingTimerCancellable?.cancel()
            meetingTimerCancellable = nil
            recordingTimerText = ""
        default:
            meetingTimerCancellable?.cancel()
            meetingTimerCancellable = nil
            // Only reset if dictation isn't also active
            if case .idle = dictationService?.state ?? .idle {
                menuBarFilled = false
                menuBarTint = .gray
                recordingTimerText = ""
            }
        }
    }

    // MARK: - Overlay

    private func setupOverlay() {
        guard let service = dictationService else { return }
        overlayWindow = DictationOverlayWindow(service: service)
        service.onState { [weak self] state in
            guard let self = self else { return }
            let showPill = UserDefaults.standard.object(forKey: "showDictationPill") as? Bool ?? true
            if showPill {
                self.overlayWindow?.show(state: state)
            } else {
                self.overlayWindow?.show(state: .idle)
            }
            self.updateMenuBarIcon(state: state)

            // Live timer while recording
            if case .recording = state {
                self.timerCancellable = service.$recordingDuration
                    .receive(on: DispatchQueue.main)
                    .sink { duration in
                        self.recordingTimerText = AudioRecorderService.formatDuration(duration)
                    }
            } else {
                self.timerCancellable?.cancel()
                self.timerCancellable = nil
                self.recordingTimerText = ""
            }
        }
    }

    // MARK: - Hotkey

    private func registerHotkey() {
        hotkeyService.register { [weak self] in
            self?.dictationService?.toggle()
        }
    }

    // MARK: - URL Scheme

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.host == "dictate" {
                triggerDictation()
            }
        }
    }

    // MARK: - Actions

    func triggerDictation() {
        dictationService?.toggle()
    }

    func openSettings() {
        if settingsWindow == nil {
            let hosting: NSViewController
            if let meeting = meetingService {
                let view = SettingsView()
                    .environmentObject(whisperService)
                    .environmentObject(modelManager)
                    .environmentObject(hotkeyService)
                    .environmentObject(meeting)
                hosting = NSHostingController(rootView: view)
            } else {
                let view = SettingsView()
                    .environmentObject(whisperService)
                    .environmentObject(modelManager)
                    .environmentObject(hotkeyService)
                hosting = NSHostingController(rootView: view)
            }
            let window = NSWindow(contentViewController: hosting)
            window.title = "Codec Settings"
            window.setContentSize(NSSize(width: 600, height: 520))
            window.styleMask = [.titled, .closable]
            window.center()
            settingsWindow = window
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        settingsOpen = true

        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: settingsWindow,
            queue: .main
        ) { [weak self] _ in
            self?.settingsOpen = false
        }
    }

    // MARK: - Menu bar icon state

    private func updateMenuBarIcon(state: DictationService.State) {
        switch state {
        case .recording:
            menuBarFilled = true
            menuBarTint = DS.danger
        case .transcribing:
            menuBarFilled = true
            menuBarTint = DS.accentBlue
        case .done, .idle:
            // Don't reset if meeting is actively recording
            if case .recording = meetingService?.state {
                menuBarFilled = true
                menuBarTint = DS.meetingGreen
            } else {
                menuBarFilled = false
                menuBarTint = .gray
            }
        case .error:
            menuBarFilled = true
            menuBarTint = DS.danger
        }
    }
}
