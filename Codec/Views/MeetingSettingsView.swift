import SwiftUI
import AppKit
import ScreenCaptureKit

struct MeetingSettingsView: View {
    @EnvironmentObject var meetingService: MeetingRecordingService

    @AppStorage("meetingDetectionEnabled") private var meetingDetectionEnabled = false
    @AppStorage("meetingOutputFolder") private var meetingOutputFolder = "~/Documents/Codec Meetings"

    var body: some View {
        Form {
            Section("Output") {
                HStack {
                    Text("Save transcripts to")
                    Spacer()
                    Text(abbreviatedPath(meetingOutputFolder))
                        .font(.system(size: 11))
                        .foregroundStyle(DS.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Choose...") {
                        chooseOutputFolder()
                    }
                    .buttonStyle(PillButtonStyle(color: DS.accentBlue))
                }
                .padding(.vertical, 4)
            }

            Section("Auto-Detection") {
                Toggle("Auto-detect meeting calls", isOn: Binding(
                    get: { meetingDetectionEnabled },
                    set: { newValue in
                        meetingDetectionEnabled = newValue
                        meetingService.setDetectionEnabled(newValue)
                    }
                ))
                .toggleStyle(.switch)
                .padding(.vertical, 4)

                if meetingDetectionEnabled {
                    Text("Codec will monitor for active calls in the apps below and can automatically start recording.")
                        .font(.system(size: 11))
                        .foregroundStyle(DS.textTertiary)
                }
            }

            if meetingDetectionEnabled {
                Section("Monitored Apps") {
                    ForEach(meetingService.callDetection.monitoredApps) { app in
                        let binding = appBinding(for: app)

                        HStack {
                            Toggle(app.name, isOn: Binding(
                                get: { binding.wrappedValue.enabled },
                                set: { newValue in
                                    var updated = binding.wrappedValue
                                    updated.enabled = newValue
                                    binding.wrappedValue = updated
                                }
                            ))
                            .toggleStyle(.switch)

                            if binding.wrappedValue.enabled {
                                Spacer()
                                Picker("", selection: Binding(
                                    get: { binding.wrappedValue.behavior },
                                    set: { newValue in
                                        var updated = binding.wrappedValue
                                        updated.behavior = newValue
                                        binding.wrappedValue = updated
                                    }
                                )) {
                                    Text("Auto-record").tag(MeetingAppBehavior.autoRecord)
                                    Text("Ask first").tag(MeetingAppBehavior.askFirst)
                                    Text("Ignore").tag(MeetingAppBehavior.ignore)
                                }
                                .pickerStyle(.menu)
                                .frame(width: 140)
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    if meetingService.callDetection.monitoredApps.contains(where: { $0.id == "com.google.Chrome" && $0.enabled }) {
                        Text("Note: Google Meet detection triggers on any Chrome audio activity.")
                            .font(.system(size: 11))
                            .foregroundStyle(DS.textTertiary)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Bindings

    private func appBinding(for app: MonitoredApp) -> Binding<MonitoredApp> {
        Binding(
            get: {
                self.meetingService.callDetection.monitoredApps.first(where: { $0.id == app.id }) ?? app
            },
            set: { newValue in
                self.meetingService.callDetection.updateApp(newValue)
            }
        )
    }

    // MARK: - Folder Picker

    private func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"

        let expandedPath = NSString(string: meetingOutputFolder).expandingTildeInPath
        panel.directoryURL = URL(fileURLWithPath: expandedPath)

        if panel.runModal() == .OK, let url = panel.url {
            meetingOutputFolder = url.path
        }
    }

    // MARK: - Helpers

    private func abbreviatedPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        let expanded = NSString(string: path).expandingTildeInPath
        if expanded.hasPrefix(home) {
            return "~" + expanded.dropFirst(home.count)
        }
        return expanded
    }
}
