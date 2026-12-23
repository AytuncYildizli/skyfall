import Carbon.HIToolbox
import Foundation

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

    static func controlSpace(_ pressed: @escaping () -> Void) -> GlobalHotKey? {
        GlobalHotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey), pressed: pressed)
    }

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
