import ApplicationServices
import AppKit
import Foundation

// ---------------------------------------------------------------------------
// Privacy: password fields and spoken secrets
//
// Secure fields never contribute their value to the tree, the model prompt,
// or the action log. Speech aimed at a password field is replaced with a
// fixed redaction before anything is stored or shown.
// ---------------------------------------------------------------------------

public let SECURE_TEXT_ROLE = "AXSecureTextField"
public let PASSWORD_REDACTION = "(said into a password field, not logged)"

/// True when the role or subrole names a password field.
public func isSecureField(role: String, subrole: String?) -> Bool {
    if role == SECURE_TEXT_ROLE { return true }
    if subrole == SECURE_TEXT_ROLE { return true }
    return false
}

/// The focused control of the frontmost app, when Accessibility can read it.
public struct FocusedField: Sendable, Equatable {
    public var role: String
    public var subrole: String?
    public var label: String
    public var secure: Bool

    public init(role: String, subrole: String? = nil, label: String = "", secure: Bool = false) {
        self.role = role
        self.subrole = subrole
        self.label = label
        self.secure = secure
    }

    public var isTextInput: Bool {
        role == "AXTextField" || role == "AXTextArea" || role == "AXComboBox"
            || subrole == "AXSearchField" || secure
    }

    public var isSearchOrAddress: Bool {
        if subrole == "AXSearchField" { return true }
        let lowered = label.lowercased()
        return lowered.contains("search") || lowered.contains("address")
            || lowered.contains("url") || lowered.contains("location")
    }
}

private let focusedFieldLock = NSLock()

/// Read the focused UI element of `pid`, or of the frontmost app.
public func focusedField(pid: pid_t? = nil) -> FocusedField? {
    focusedFieldLock.lock()
    defer { focusedFieldLock.unlock() }
    guard AXIsProcessTrusted() else { return nil }
    let app: AXUIElement
    if let pid {
        app = AXUIElementCreateApplication(pid)
    } else if let front = NSWorkspace.shared.frontmostApplication {
        app = AXUIElementCreateApplication(front.processIdentifier)
    } else {
        return nil
    }
    var focused: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
        let focused, CFGetTypeID(focused) == AXUIElementGetTypeID()
    else { return nil }
    let element = unsafeDowncast(focused, to: AXUIElement.self)
    let role = axString(element, kAXRoleAttribute as String) ?? ""
    let subrole = axString(element, kAXSubroleAttribute as String)
    let label = axString(element, kAXTitleAttribute as String)
        ?? axString(element, kAXDescriptionAttribute as String)
        ?? axString(element, kAXPlaceholderValueAttribute as String)
        ?? ""
    return FocusedField(
        role: role, subrole: subrole, label: label,
        secure: isSecureField(role: role, subrole: subrole)
    )
}

/// True when the current focus is a password field.
public func focusedFieldIsSecure(pid: pid_t? = nil) -> Bool {
    focusedField(pid: pid)?.secure == true
}

/// Replace a transcript with the redaction when it was spoken into a password
/// field. Typed requests are left alone: the user chose to type them.
public func redactIfSecureSpeech(_ text: String, spoken: Bool, pid: pid_t? = nil) -> String {
    guard spoken, focusedFieldIsSecure(pid: pid) else { return text }
    return PASSWORD_REDACTION
}

private func axString(_ element: AXUIElement, _ attribute: String) -> String? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
        let value, CFGetTypeID(value) == CFStringGetTypeID()
    else { return nil }
    return (value as! CFString) as String
}
