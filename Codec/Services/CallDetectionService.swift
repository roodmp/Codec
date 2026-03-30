import Foundation
import CoreAudio
import Cocoa
import Combine
import os.log

private let logger = Logger(subsystem: "com.mrood.Codec", category: "CallDetection")

// MARK: - Data Models

enum MeetingAppBehavior: String, Codable, CaseIterable {
    case autoRecord = "autoRecord"
    case askFirst = "askFirst"
    case ignore = "ignore"
}

struct MonitoredApp: Identifiable, Codable, Equatable {
    let id: String  // bundle ID
    let name: String
    var behavior: MeetingAppBehavior
    var enabled: Bool
}

struct CallSession {
    let app: MonitoredApp
    let startTime: Date
}

// MARK: - CallDetectionService

class CallDetectionService: ObservableObject {

    static let defaultApps: [MonitoredApp] = [
        MonitoredApp(id: "us.zoom.xos", name: "Zoom", behavior: .askFirst, enabled: true),
        MonitoredApp(id: "com.tinyspeck.slackmacgap", name: "Slack", behavior: .askFirst, enabled: true),
        MonitoredApp(id: "com.microsoft.teams2", name: "Microsoft Teams", behavior: .askFirst, enabled: true),
        MonitoredApp(id: "com.apple.FaceTime", name: "FaceTime", behavior: .askFirst, enabled: true),
        MonitoredApp(id: "com.google.Chrome", name: "Google Meet (Chrome)", behavior: .ignore, enabled: false),
    ]

    // MARK: - Published State

    @Published var activeCall: CallSession?
    @Published var monitoredApps: [MonitoredApp]
    @Published var isMonitoring: Bool = false

    // MARK: - Callbacks

    var onCallStarted: ((MonitoredApp) -> Void)?
    var onCallEnded: ((CallSession) -> Void)?

    // MARK: - Private

    /// Stores `self` so that C-style callbacks can reach the Swift instance.
    private static weak var shared: CallDetectionService?

    private var listenedDevices: [(AudioDeviceID, AudioObjectPropertyListenerBlock)] = []
    private var graceTimer: Timer?

    private static let userDefaultsKey = "meetingMonitoredApps"

    // MARK: - Init

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.userDefaultsKey),
           let decoded = try? JSONDecoder().decode([MonitoredApp].self, from: data) {
            self.monitoredApps = decoded
        } else {
            self.monitoredApps = Self.defaultApps
        }
    }

    // MARK: - Persistence

    private func saveApps() {
        if let data = try? JSONEncoder().encode(monitoredApps) {
            UserDefaults.standard.set(data, forKey: Self.userDefaultsKey)
        }
    }

    func updateApp(_ app: MonitoredApp) {
        if let index = monitoredApps.firstIndex(where: { $0.id == app.id }) {
            monitoredApps[index] = app
        } else {
            monitoredApps.append(app)
        }
        saveApps()
    }

    /// Clears the active call so a new detection can trigger.
    func resetActiveCall() {
        activeCall = nil
        graceTimer?.invalidate()
        graceTimer = nil
    }

    // MARK: - Monitoring

    func startMonitoring() {
        guard !isMonitoring else { return }

        Self.shared = self
        let devices = Self.enumerateInputDevices()
        logger.info("Starting monitoring. Found \(devices.count) input device(s).")

        for deviceID in devices {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )

            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.handleDeviceActivityChange(deviceID: deviceID)
            }

            let status = AudioObjectAddPropertyListenerBlock(deviceID, &address, DispatchQueue.main, block)

            if status == noErr {
                listenedDevices.append((deviceID, block))
            }
        }

        isMonitoring = true

        // Check if any device is already active (catches calls in progress at launch)
        for deviceID in devices {
            if Self.isDeviceRunningSomewhere(deviceID) {
                logger.info("Device \(deviceID) already active at monitoring start")
                handleDeviceActivityChange(deviceID: deviceID)
                break
            }
        }
    }

    func stopMonitoring() {
        for (deviceID, block) in listenedDevices {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(deviceID, &address, DispatchQueue.main, block)
        }
        listenedDevices.removeAll()

        graceTimer?.invalidate()
        graceTimer = nil

        isMonitoring = false
        Self.shared = nil
    }

    // MARK: - Device Activity

    func handleDeviceActivityChange(deviceID: AudioDeviceID) {
        let isActive = Self.isDeviceRunningSomewhere(deviceID)
        logger.info("Device \(deviceID) activity changed: \(isActive ? "active" : "inactive")")

        if isActive {
            // Cancel any pending grace timer
            graceTimer?.invalidate()
            graceTimer = nil

            // Already tracking a call — nothing to do
            guard activeCall == nil else { return }

            // Check if any enabled monitored app is currently running
            if let app = findRunningMonitoredApp() {
                logger.info("Detected call from \(app.name) (bundle: \(app.id))")
                let session = CallSession(app: app, startTime: Date())
                activeCall = session
                onCallStarted?(app)
            } else {
                logger.info("Audio device active but no monitored app matched.")
            }
        } else {
            // Device went inactive — start grace period
            guard activeCall != nil else { return }

            graceTimer?.invalidate()
            graceTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: false) { [weak self] _ in
                guard let self = self else { return }

                // Re-check: if any listened device is still active, don't end the call
                let stillActive = self.listenedDevices.contains { Self.isDeviceRunningSomewhere($0.0) }
                if !stillActive, let session = self.activeCall {
                    self.activeCall = nil
                    self.onCallEnded?(session)
                }
            }
        }
    }

    // MARK: - Helpers

    private func findRunningMonitoredApp() -> MonitoredApp? {
        let enabledApps = monitoredApps.filter { $0.enabled && $0.behavior != .ignore }
        let enabledBundleIDs = Set(enabledApps.map { $0.id })
        let runningApps = NSWorkspace.shared.runningApplications

        // Prefer the frontmost app if it's a monitored one
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           let bundleID = frontmost.bundleIdentifier,
           enabledBundleIDs.contains(bundleID) {
            logger.info("Frontmost app \(bundleID) is a monitored app")
            return enabledApps.first { $0.id == bundleID }
        }

        // Otherwise check recently activated apps — filter to those that are NOT background-only
        for app in runningApps {
            guard let bundleID = app.bundleIdentifier, enabledBundleIDs.contains(bundleID) else { continue }
            // Skip apps that are hidden/inactive (likely background processes)
            if !app.isHidden && app.activationPolicy == .regular {
                logger.info("Found active monitored app: \(bundleID)")
                return enabledApps.first { $0.id == bundleID }
            }
        }

        return nil
    }

    private static func isDeviceRunningSomewhere(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var isRunning: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &isRunning)
        return status == noErr && isRunning != 0
    }

    /// Enumerates all CoreAudio input devices — same approach as AudioRecorderService.
    private static func enumerateInputDevices() -> [AudioDeviceID] {
        var propSize: UInt32 = 0
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &propSize) == noErr else {
            return []
        }

        let count = Int(propSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &propSize, &deviceIDs) == noErr else {
            return []
        }

        var inputDevices: [AudioDeviceID] = []
        for id in deviceIDs {
            var inputAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreamConfiguration,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &inputAddress, 0, nil, &streamSize) == noErr, streamSize > 0 else {
                continue
            }

            let bufferListPtr = UnsafeMutablePointer<AudioBufferList>.allocate(capacity: 1)
            defer { bufferListPtr.deallocate() }
            guard AudioObjectGetPropertyData(id, &inputAddress, 0, nil, &streamSize, bufferListPtr) == noErr else {
                continue
            }

            let bufferList = UnsafeMutableAudioBufferListPointer(bufferListPtr)
            let inputChannels = bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
            if inputChannels > 0 {
                inputDevices.append(id)
            }
        }
        return inputDevices
    }
}
