import AppKit
import ApplicationServices
import Foundation
import SkyfallCore

// ---------------------------------------------------------------------------
// AX actions: press and insert through Accessibility before posting CGEvents
//
// A button or link that exposes AXPress can be activated without moving the
// pointer. Text fields can take AXSelectedText. CGEvents remain the fallback.
// ---------------------------------------------------------------------------

public enum AXActions {
    public static let messagingTimeout: Float = axMessagingTimeout

    /// Press the element at `point` whose label matches, when it supports AXPress.
    public static func press(at point: CGPoint, pid: pid_t, label: String?) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), messagingTimeout)
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        guard let hit = element(at: point, in: app, label: label) else { return false }
        var actions: CFArray?
        guard AXUIElementCopyActionNames(hit, &actions) == .success,
            let names = actions as? [String], names.contains(kAXPressAction as String)
        else { return false }
        return AXUIElementPerformAction(hit, kAXPressAction as CFString) == .success
    }

    /// Focus `field` and insert `text` through AXSelectedText. Password fields
    /// accept the insert and never read the value back.
    public static func insert(_ text: String, into field: Element, pid: pid_t) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), messagingTimeout)
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        let point = CGPoint(x: field.center.x, y: field.center.y)
        guard let hit = element(at: point, in: app, label: field.label) else { return false }
        let role = string(hit, kAXRoleAttribute as String) ?? ""
        let subrole = string(hit, kAXSubroleAttribute as String)
        _ = AXUIElementSetAttributeValue(hit, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        let secure = isSecureField(role: role, subrole: subrole)
        let inserted = AXUIElementSetAttributeValue(
            hit, kAXSelectedTextAttribute as CFString, text as CFTypeRef
        ) == .success
        // A web page's field (Safari) reports success for both setters and
        // keeps its old value. Trust a setter only when the field reads back
        // with the text (or cannot be read back at all, e.g. a password);
        // otherwise the caller clicks the field and types keystrokes.
        if inserted, secure || landed(text, in: hit) { return true }
        if secure { return false }
        let set = AXUIElementSetAttributeValue(hit, kAXValueAttribute as CFString, text as CFTypeRef) == .success
        return set && landed(text, in: hit)
    }

    /// True when the field's value contains `text`, or the value is not
    /// readable as a string (nothing to check against). Polls briefly: some
    /// apps apply the change on their next run-loop turn.
    private static func landed(_ text: String, in field: AXUIElement) -> Bool {
        for attempt in 0..<4 {
            if attempt > 0 { usleep(40_000) }
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(field, kAXValueAttribute as CFString, &value) == .success,
                let current = value as? String
            else { return true }
            if current.contains(text) { return true }
        }
        return false
    }

    /// Wait until `pid` has an on-screen window, or `limit` seconds pass.
    public static func waitForWindow(pid: pid_t, limit: Double = 1.0, cancelled: () -> Bool = { false }) -> Bool {
        let deadline = Date().addingTimeInterval(limit)
        while Date() < deadline {
            if cancelled() { return false }
            if SkyfallCore.frontWindowFrame(pid: pid) != nil { return true }
            unminimize(pid: pid)
            Thread.sleep(forTimeInterval: 0.05)
        }
        return SkyfallCore.frontWindowFrame(pid: pid) != nil
    }

    private static func unminimize(pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        var windows: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows) == .success,
            let array = windows as? [AXUIElement]
        else { return }
        for window in array {
            AXUIElementSetMessagingTimeout(window, messagingTimeout)
            var minimized: CFTypeRef?
            if AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized) == .success,
                let flag = minimized as? Bool, flag
            {
                AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
        }
    }

    private static func element(at point: CGPoint, in app: AXUIElement, label: String?) -> AXUIElement? {
        var best: (AXUIElement, Double)?
        walk(app, depth: 0) { node in
            guard let frame = frame(of: node) else { return }
            guard frame.insetBy(dx: -2, dy: -2).contains(point) else { return }
            if let label, !label.isEmpty {
                let nodeLabel = string(node, kAXTitleAttribute as String)
                    ?? string(node, kAXDescriptionAttribute as String)
                    ?? ""
                if !nodeLabel.isEmpty, nodeLabel.caseInsensitiveCompare(label) != .orderedSame {
                    return
                }
            }
            let area = Double(frame.width * frame.height)
            if best == nil || area < best!.1 { best = (node, area) }
        }
        return best?.0
    }

    private static func walk(_ element: AXUIElement, depth: Int, visit: (AXUIElement) -> Void) {
        if depth > 30 { return }
        visit(element)
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success,
            let array = children as? [AXUIElement]
        else { return }
        for child in array { walk(child, depth: depth + 1, visit: visit) }
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        var posValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posValue) == .success,
            AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
            let posValue, let sizeValue,
            CFGetTypeID(posValue) == AXValueGetTypeID(),
            CFGetTypeID(sizeValue) == AXValueGetTypeID()
        else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posValue as! AXValue, .cgPoint, &point),
            AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        else { return nil }
        return CGRect(origin: point, size: size)
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
            let value, CFGetTypeID(value) == CFStringGetTypeID()
        else { return nil }
        return (value as! CFString) as String
    }
}
