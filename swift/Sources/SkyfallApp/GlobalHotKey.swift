import AppKit
import Carbon.HIToolbox

/// The shortcut that opens the text field from any app. While it is set, no
/// other app gets that key, so it can be changed or turned off.
enum TypeShortcut: String, CaseIterable {
    case controlSpace, controlShiftSpace, commandShiftSpace, off

    static let defaultsKey = "skyfall.typeShortcut"

    static func saved(in defaults: UserDefaults = .standard) -> TypeShortcut {
        defaults.string(forKey: defaultsKey).flatMap(Self.init) ?? .controlSpace
    }

    func save(in defaults: UserDefaults = .standard) { defaults.set(rawValue, forKey: Self.defaultsKey) }

    var title: String {
        switch self {
        case .controlSpace: "⌃Space"
        case .controlShiftSpace: "⌃⇧Space"
        case .commandShiftSpace: "⇧⌘Space"
        case .off: "Off"
        }
    }

    var menuModifiers: NSEvent.ModifierFlags {
        switch self {
        case .controlSpace: .control
        case .controlShiftSpace: [.control, .shift]
        case .commandShiftSpace: [.command, .shift]
        case .off: []
        }
    }

    @MainActor func hotKey(_ pressed: @escaping () -> Void) -> GlobalHotKey? {
        let modifiers: Int
        switch self {
        case .controlSpace: modifiers = controlKey
        case .controlShiftSpace: modifiers = controlKey | shiftKey
        case .commandShiftSpace: modifiers = cmdKey | shiftKey
        case .off: return nil
        }
        return GlobalHotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(modifiers), pressed: pressed)
    }
}

/// A shortcut that works in every app. The system hands it over as a hot key:
/// it needs no permission, and the app in front does not get the keystroke.
@MainActor
final class GlobalHotKey {
    private static let signature: OSType = 0x534B_5946 // 'SKYF'
    private static var lastId: UInt32 = 0

    let id: EventHotKeyID
    private let pressed: () -> Void
    // Written once in init and read in deinit.
    nonisolated(unsafe) private var hotKey: EventHotKeyRef?
    nonisolated(unsafe) private var handler: EventHandlerRef?

    /// nil when the system refuses the shortcut.
    init?(keyCode: UInt32, modifiers: UInt32, pressed: @escaping () -> Void) {
        Self.lastId += 1
        id = EventHotKeyID(signature: Self.signature, id: Self.lastId)
        self.pressed = pressed
        var type = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)
        )
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &id
            )
            guard status == noErr else { return status }
            let (signature, number) = (id.signature, id.id)
            let owner = Unmanaged<GlobalHotKey>.fromOpaque(context).takeUnretainedValue()
            // The application's events arrive on the main thread.
            return MainActor.assumeIsolated {
                guard signature == owner.id.signature, number == owner.id.id else {
                    return OSStatus(eventNotHandledErr)
                }
                owner.pressed()
                return noErr
            }
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard installed == noErr,
            RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &hotKey) == noErr
        else {
            NSLog("Skyfall: the shortcut for typing a request is not available")
            return nil
        }
    }

    deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }
}
