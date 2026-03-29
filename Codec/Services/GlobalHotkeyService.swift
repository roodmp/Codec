import Cocoa
import Carbon

/// Registers a system-wide hotkey (default: ⌘⇧X) that works even when the app is not focused.
/// Uses Carbon's RegisterEventHotKey for reliable global interception.
final class GlobalHotkeyService: ObservableObject {

    @Published var currentCombo: HotkeyCombo

    struct HotkeyCombo: Equatable {
        let keyCode: UInt32
        let modifiers: UInt32  // Carbon modifier flags
        let displayName: String

        static let `default` = HotkeyCombo(
            keyCode: UInt32(kVK_ANSI_X),
            modifiers: UInt32(cmdKey | shiftKey),
            displayName: "⌘⇧X"
        )
    }

    private var hotkeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var onTrigger: (() -> Void)?

    init() {
        currentCombo = Self.loadFromUserDefaults() ?? .default
    }

    /// Registers the global hotkey and calls `handler` on each press.
    func register(handler: @escaping () -> Void) {
        onTrigger = handler
        unregister()

        // Store self in a global so the C callback can reach it
        GlobalHotkeyService.shared = self

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))

        // Install handler on the application event target
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            globalHotkeyCallback,
            1,
            &eventType,
            nil,
            &eventHandlerRef
        )

        guard status == noErr else {
            print("[Hotkey] Failed to install event handler: \(status)")
            return
        }

        // Register the actual hotkey
        let hotkeyID = EventHotKeyID(signature: FourCharCode(0x574D4143), // "WMAC"
                                      id: 1)
        var ref: EventHotKeyRef?
        let regStatus = RegisterEventHotKey(
            currentCombo.keyCode,
            currentCombo.modifiers,
            hotkeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )

        guard regStatus == noErr else {
            print("[Hotkey] Failed to register hotkey: \(regStatus)")
            return
        }

        hotkeyRef = ref
        print("[Hotkey] Registered global hotkey: \(currentCombo.displayName)")
    }

    func unregister() {
        if let ref = hotkeyRef {
            UnregisterEventHotKey(ref)
            hotkeyRef = nil
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    func fire() {
        onTrigger?()
    }

    func updateCombo(_ combo: HotkeyCombo) {
        currentCombo = combo
        saveToUserDefaults()
        if let handler = onTrigger {
            register(handler: handler)  // register() calls unregister() first
        }
    }

    // MARK: - UserDefaults persistence

    private static func loadFromUserDefaults() -> HotkeyCombo? {
        guard UserDefaults.standard.object(forKey: "dictationHotkeyCode") != nil,
              let display = UserDefaults.standard.string(forKey: "dictationHotkeyDisplay") else { return nil }
        let keyCode  = UInt32(UserDefaults.standard.integer(forKey: "dictationHotkeyCode"))
        let modifiers = UInt32(UserDefaults.standard.integer(forKey: "dictationHotkeyMods"))
        return HotkeyCombo(keyCode: keyCode, modifiers: modifiers, displayName: display)
    }

    private func saveToUserDefaults() {
        UserDefaults.standard.set(Int(currentCombo.keyCode),   forKey: "dictationHotkeyCode")
        UserDefaults.standard.set(Int(currentCombo.modifiers), forKey: "dictationHotkeyMods")
        UserDefaults.standard.set(currentCombo.displayName,    forKey: "dictationHotkeyDisplay")
    }

    deinit {
        unregister()
    }

    // MARK: - Shared instance for C callback

    static weak var shared: GlobalHotkeyService?
}

/// C-compatible callback for Carbon event handler
private func globalHotkeyCallback(
    nextHandler: EventHandlerCallRef?,
    event: EventRef?,
    userData: UnsafeMutableRawPointer?
) -> OSStatus {
    GlobalHotkeyService.shared?.fire()
    return noErr
}
