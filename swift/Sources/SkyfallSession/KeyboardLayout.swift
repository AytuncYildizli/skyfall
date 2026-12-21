import Carbon
import CoreGraphics
import Foundation

// ---------------------------------------------------------------------------
// Keyboard layout: character keys follow the current input source
//
// Virtual key codes are positions, not letters. On AZERTY, code 0 is "q", so
// cmd+a must not send the US code blindly. Carbon's TIS calls run on the
// main thread; lookups from other threads read the cached table.
// ---------------------------------------------------------------------------

public final class KeyboardLayout: NSObject, @unchecked Sendable {
    struct Reading {
        var id = ""
        var keys: [String: UInt16] = [:]
        var asciiKeys: [String: UInt16] = [:]
    }

    public static let shared = KeyboardLayout(read: KeyboardLayout.readCurrent)

    private let read: () -> Reading
    private let lock = NSLock()
    private var cache: [String: UInt16] = [:]
    private var layoutID = ""
    private var refreshRequested = false
    private var observing = false

    init(read: @escaping () -> Reading) {
        self.read = read
        super.init()
    }

    /// Key code that types `char` on the current layout, or nil.
    public func keyCode(for char: String) -> UInt16? {
        let c = char.lowercased()
        let table = current().keys
        if table.isEmpty { return KeyCodes.usKeyCode(for: c) }
        return table[c]
    }

    /// Named keys keep their fixed codes; character keys go through the layout.
    public func resolve(_ key: String) -> CGKeyCode? {
        if key.count == 1 {
            return keyCode(for: key).map { CGKeyCode($0) }
        }
        return KeyCodes.namedKeyCode(for: key)
    }

    public var currentLayoutID: String {
        lock.lock()
        defer { lock.unlock() }
        return layoutID
    }

    public func startObserving() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.startObserving() }
            return
        }
        if !observing {
            observing = true
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(layoutChanged),
                name: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
                object: nil, suspensionBehavior: .deliverImmediately
            )
        }
        refresh()
    }

    @objc private func layoutChanged() { refresh() }

    public func refresh() {
        guard Thread.isMainThread else {
            lock.lock()
            let already = refreshRequested
            refreshRequested = true
            lock.unlock()
            if !already { DispatchQueue.main.async { self.refresh() } }
            return
        }
        lock.lock()
        refreshRequested = false
        lock.unlock()
        let now = read()
        let table = now.keys.merging(now.asciiKeys) { own, _ in own }
        lock.lock()
        cache = table
        layoutID = now.id
        lock.unlock()
    }

    /// Inject a table for tests.
    public func replaceCache(_ keys: [String: UInt16], id: String = "test") {
        lock.lock()
        cache = keys
        layoutID = id
        lock.unlock()
    }

    private func current() -> (keys: [String: UInt16], id: String) {
        lock.lock()
        let known = (keys: cache, id: layoutID)
        lock.unlock()
        guard known.keys.isEmpty else { return known }
        refresh()
        lock.lock()
        defer { lock.unlock() }
        return (cache, layoutID)
    }

    private static func readCurrent() -> Reading {
        reading(
            of: TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
            ascii: TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue()
        )
    }

    static func reading(of source: TISInputSource?, ascii: TISInputSource?) -> Reading {
        var out = Reading(id: source.map(id(of:)) ?? "", keys: source.map { table(for: $0) } ?? [:])
        guard let ascii, id(of: ascii) != out.id else { return out }
        let own = source.map { table(for: $0, modifiers: UInt32(cmdKey >> 8)) } ?? [:]
        out.asciiKeys = own.merging(table(for: ascii)) { own, _ in own }
        return out
    }

    private static func id(of source: TISInputSource) -> String {
        TISGetInputSourceProperty(source, kTISPropertyInputSourceID).map {
            Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String
        } ?? ""
    }

    private static func table(for source: TISInputSource, modifiers: UInt32 = 0) -> [String: UInt16] {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return [:] }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var out: [String: UInt16] = [:]
        data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            guard let layout = buf.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
            for code in UInt16(0)..<UInt16(128) {
                var dead: UInt32 = 0
                var chars = [UniChar](repeating: 0, count: 4)
                var len = 0
                let err = UCKeyTranslate(
                    layout, code, UInt16(kUCKeyActionDown), modifiers, UInt32(LMGetKbdType()),
                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, chars.count, &len, &chars
                )
                guard err == noErr, len == 1 else { continue }
                let s = String(utf16CodeUnits: chars, count: len).lowercased()
                if out[s] == nil, let u = s.unicodeScalars.first, u.value >= 0x20 { out[s] = code }
            }
        }
        return out
    }
}
