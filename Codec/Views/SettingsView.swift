import SwiftUI
import AppKit
import AVFoundation
import Carbon
import SwiftWhisper

enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General"
    case transcription = "Transcription"
    case meetings = "Meetings (Beta)"
    case permissions = "Permissions"
    case about = "About"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .general: "gearshape"
        case .transcription: "waveform"
        case .meetings: "video.badge.waveform"
        case .permissions: "lock.shield"
        case .about: "info.circle"
        }
    }
}

struct SettingsView: View {
    @State private var selectedTab: SettingsTab = .general

    var body: some View {
        VStack(spacing: 0) {
            // Tab bar
            HStack(spacing: 6) {
                ForEach(SettingsTab.allCases) { tab in
                    SettingsTabButton(tab: tab, isSelected: selectedTab == tab) {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            selectedTab = tab
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 8)

            // Content
            Group {
                switch selectedTab {
                case .general:
                    GeneralSettingsView()
                case .transcription:
                    TranscriptionSettingsView()
                case .meetings:
                    MeetingSettingsView()
                case .permissions:
                    PermissionsSettingsView()
                case .about:
                    AboutSettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}

// MARK: - Tab button

private struct SettingsTabButton: View {
    let tab: SettingsTab
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Label(tab.rawValue, systemImage: tab.icon)
                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? DS.textPrimary : DS.textSecondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: DS.radiusSm, style: .continuous)
                        .fill(isSelected ? DS.textPrimary.opacity(0.12) : (isHovered ? DS.textPrimary.opacity(0.06) : Color.clear))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DS.radiusSm, style: .continuous)
                        .strokeBorder(isSelected ? DS.textPrimary.opacity(0.2) : Color.clear, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.1)) { isHovered = hovering }
            if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
    }
}

// MARK: - General

private struct GeneralSettingsView: View {
    @EnvironmentObject var hotkeyService: GlobalHotkeyService
    @AppStorage("showDictationPill") var showOverlayPill = true

    @AppStorage("overlayPosition") var overlayPosition = "topCenter"
    @AppStorage("liveTranscriptionPreview") var livePreview = true
    @AppStorage("selectedInputDeviceID") var selectedDeviceID: Int = 0
    @AppStorage("outputMode") var outputMode = "pasteAndClipboard"
    @State private var inputDevices: [AudioInputDevice] = []

    var body: some View {
        Form {
            Section("Input") {
                HStack {
                    Text("Start/Stop recording")
                    Spacer()
                    HotkeyRecorderButton()
                    if hotkeyService.currentCombo != .default {
                        Button("Reset") { hotkeyService.updateCombo(.default) }
                            .buttonStyle(PillButtonStyle(color: DS.textTertiary))
                    }
                }
                .padding(.vertical, 4)

                Picker("Microphone", selection: $selectedDeviceID) {
                    Text("System Default").tag(0)
                    ForEach(inputDevices) { device in
                        Text(device.name).tag(Int(device.id))
                    }
                }
                .padding(.vertical, 4)
                .onAppear { inputDevices = AudioRecorderService.availableInputDevices() }
            }

            Section("Output") {
                Picker("After transcription", selection: $outputMode) {
                    Text("Paste & copy to clipboard").tag("pasteAndClipboard")
                    Text("Paste only").tag("pasteOnly")
                    Text("Copy to clipboard only").tag("clipboardOnly")
                }
                .padding(.vertical, 4)
            }

            Section("Overlay") {
                Toggle("Show overlay while recording", isOn: $showOverlayPill)
                    .toggleStyle(.switch)
                    .padding(.vertical, 4)

                if showOverlayPill {
                    Picker("Overlay position", selection: $overlayPosition) {
                        Text("Top").tag("topCenter")
                        Text("Bottom").tag("bottomCenter")
                    }
                    .padding(.vertical, 4)

                    Toggle("Live transcription preview", isOn: $livePreview)
                        .toggleStyle(.switch)
                        .padding(.vertical, 4)

                    if livePreview {
                        Text("Shows a live text preview while recording. Uses additional memory with larger models.")
                            .font(.system(size: 11))
                            .foregroundStyle(DS.textTertiary)
                    }
                }
            }

        }
        .formStyle(.grouped)
    }
}

// MARK: - Transcription

private struct TranscriptionSettingsView: View {
    @EnvironmentObject var whisperService: WhisperService
    @EnvironmentObject var modelManager: ModelManager

    var body: some View {
        Form {
            Section("Model") {
                Picker("Model", selection: Binding(
                    get: {
                        modelManager.availableModels.first {
                            modelManager.isDownloaded($0) && modelManager.localURL(for: $0).path == whisperService.modelPath
                        }?.id ?? ""
                    },
                    set: { id in
                        if let model = modelManager.availableModels.first(where: { $0.id == id }) {
                            if modelManager.isDownloaded(model) {
                                whisperService.modelPath = modelManager.localURL(for: model).path
                            } else {
                                modelManager.downloadModel(model, whisperService: whisperService)
                            }
                        }
                    }
                )) {
                    Text("None").tag("")
                    ForEach(modelManager.availableModels) { model in
                        HStack {
                            Text(model.displayName)
                            if !modelManager.isDownloaded(model) {
                                Text("↓")
                            }
                        }
                        .tag(model.id)
                    }
                }
                .padding(.vertical, 4)

                if !whisperService.isReady {
                    Label("No model loaded", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(DS.warning)
                        .font(.system(size: 12))
                }

                ForEach(modelManager.availableModels.filter { modelManager.isDownloading[$0.id] == true }) { model in
                    HStack {
                        Text("Downloading \(model.displayName)…")
                            .font(.system(size: 12))
                            .foregroundStyle(DS.textTertiary)
                        Spacer()
                        ProgressView(value: modelManager.downloadProgress[model.id] ?? 0)
                            .frame(width: 80)
                        Button("Cancel") { modelManager.cancelDownload(model) }
                            .buttonStyle(PillButtonStyle(color: DS.textTertiary))
                    }
                }
            }

            Section("Language & Accuracy") {
                Picker("Language", selection: $whisperService.selectedLanguage) {
                    Text("Auto-detect").tag("auto")
                    Divider()
                    Text("English").tag("en")
                    Text("Romanian").tag("ro")
                    Text("Slovenian").tag("sl")
                    Divider()
                    ForEach(WhisperLanguage.allCases.filter {
                        ![.auto, .english, .romanian, .slovenian].contains($0)
                    }.sorted(by: { $0.displayName < $1.displayName })) { lang in
                        Text(lang.displayName.capitalized).tag(lang.rawValue)
                    }
                }
                .padding(.vertical, 4)

                TextField("Vocabulary hints", text: $whisperService.vocabularyHints, prompt: Text("e.g. Kubernetes, gRPC, Harse"))
                    .textFieldStyle(.roundedBorder)
                    .padding(.vertical, 4)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Instructions")
                        .foregroundStyle(DS.textPrimary)
                    TextEditor(text: $whisperService.transcriptionPrompt)
                        .font(.system(size: 12))
                        .frame(height: 60)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(DS.textTertiary.opacity(0.4), lineWidth: 1)
                        )
                    Text("e.g. I work in product at PDQ, an endpoint management company")
                        .font(.system(size: 11))
                        .foregroundStyle(DS.textTertiary)
                }
                .padding(.vertical, 4)
            }

        }
        .formStyle(.grouped)
    }
}

// MARK: - Permissions

private struct PermissionsSettingsView: View {
    @State private var micGranted = false
    @State private var screenRecordingGranted = false

    var body: some View {
        Form {
            Section("Dictation") {
                HStack {
                    Text("Microphone")
                    Spacer()
                    if micGranted {
                        Text("Granted")
                            .font(.system(size: 11))
                            .foregroundStyle(DS.textTertiary)
                    } else {
                        Button("Grant Access") {
                            let status = AVCaptureDevice.authorizationStatus(for: .audio)
                            if status == .notDetermined {
                                AVCaptureDevice.requestAccess(for: .audio) { granted in
                                    DispatchQueue.main.async { micGranted = granted }
                                }
                            } else {
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                            }
                        }
                        .buttonStyle(PillButtonStyle(color: DS.accentBlue))
                    }
                }
                .padding(.vertical, 4)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Accessibility")
                        Text("Required to paste text into other apps")
                            .font(.system(size: 11))
                            .foregroundStyle(DS.textTertiary)
                    }
                    Spacer()
                    Button("Open System Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    }
                    .buttonStyle(PillButtonStyle(color: DS.accentBlue))
                }
                .padding(.vertical, 4)
            }

            Section("Meetings") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Screen Recording")
                        Text("Required to capture meeting audio from other apps")
                            .font(.system(size: 11))
                            .foregroundStyle(DS.textTertiary)
                    }
                    Spacer()
                    if screenRecordingGranted {
                        Text("Granted")
                            .font(.system(size: 11))
                            .foregroundStyle(DS.textTertiary)
                    } else {
                        Button("Open System Settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                        }
                        .buttonStyle(PillButtonStyle(color: DS.accentBlue))
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .formStyle(.grouped)
        .task {
            refreshPermissions()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                refreshPermissions()
            }
        }
    }

    private func refreshPermissions() {
        micGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        screenRecordingGranted = SystemAudioCaptureService.hasScreenRecordingPermission()
    }
}

// MARK: - About

private struct AboutSettingsView: View {
    var body: some View {
        VStack(spacing: 20) {
            Spacer()

            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)

            VStack(spacing: 6) {
                Text("Codec")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(DS.textPrimary)
                Text("Version 1.0")
                    .font(.system(size: 12))
                    .foregroundStyle(DS.textTertiary)
            }

            VStack(spacing: 4) {
                Text("Made by Mark Rood")
                    .font(.system(size: 12))
                    .foregroundStyle(DS.textSecondary)
                Text("Powered by [whisper.cpp](https://github.com/ggerganov/whisper.cpp)")
                    .font(.system(size: 12))
                    .foregroundStyle(DS.textSecondary)
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Pill button style

struct PillButtonStyle: ButtonStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        PillButtonBody(configuration: configuration, color: color)
    }
}

private struct PillButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let color: Color
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(configuration.isPressed ? color.opacity(0.5) : color)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(color.opacity(isHovered ? 0.18 : 0.1))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .onHover { hovering in
                withAnimation(.easeInOut(duration: 0.1)) { isHovered = hovering }
                if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
    }
}

// MARK: - Hotkey recorder

private struct HotkeyRecorderButton: View {
    @EnvironmentObject var hotkeyService: GlobalHotkeyService
    @State private var isRecording = false
    @State private var eventMonitor: Any?

    var body: some View {
        Button(action: { isRecording ? stopRecording() : startRecording() }) {
            if isRecording {
                Text("Press shortcut…")
            } else {
                HStack(spacing: 6) {
                    ForEach(Array(hotkeyService.currentCombo.displayName), id: \.self) { char in
                        Text(String(char))
                            .font(.system(size: 13, weight: .medium, design: .rounded))
                    }
                }
            }
        }
        .buttonStyle(PillButtonStyle(color: isRecording ? DS.warning : DS.accentBlue))
        .animation(.easeInOut(duration: 0.12), value: isRecording)
    }

    private func startRecording() {
        isRecording = true
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stopRecording(); return nil }

            let carbonMods = Self.carbonModifiers(from: event.modifierFlags)
            guard carbonMods != 0 else { return nil }

            let char = (event.charactersIgnoringModifiers ?? "?").uppercased()
            let display = Self.modifierSymbols(from: event.modifierFlags) + char
            let combo = GlobalHotkeyService.HotkeyCombo(
                keyCode: UInt32(event.keyCode),
                modifiers: carbonMods,
                displayName: display
            )
            hotkeyService.updateCombo(combo)
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        isRecording = false
        if let monitor = eventMonitor { NSEvent.removeMonitor(monitor); eventMonitor = nil }
    }

    private static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var carbon: UInt32 = 0
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        if flags.contains(.shift)   { carbon |= UInt32(shiftKey) }
        if flags.contains(.option)  { carbon |= UInt32(optionKey) }
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        return carbon
    }

    private static func modifierSymbols(from flags: NSEvent.ModifierFlags) -> String {
        var s = ""
        if flags.contains(.control) { s += "⌃" }
        if flags.contains(.option)  { s += "⌥" }
        if flags.contains(.shift)   { s += "⇧" }
        if flags.contains(.command) { s += "⌘" }
        return s
    }
}
