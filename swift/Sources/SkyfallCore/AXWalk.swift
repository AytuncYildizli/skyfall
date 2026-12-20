import ApplicationServices
import AppKit
import SkyfallLiteRT

// ---------------------------------------------------------------------------
// AX walk (mirror of `ax.rs`: live walk via the AX C API)
// ---------------------------------------------------------------------------

public struct LiveTree {
    /// The frontmost app as named by NSWorkspace; nil when it could not be
    /// named and the walk fell back to the system-wide focused application.
    public var app: (name: String, pid: Int32)?
    public var elements: [Element]
    public var walkMs: Double
}

/// One raw element as read from the AX API, before filtering.
private struct RawElement {
    var role: String
    var subrole: String?
    var label: String
    var enabled: Bool?
    var position: (x: Double, y: Double)?
    var size: (width: Double, height: Double)?
}

/// Copy one AX attribute; nil value when unreadable. Swift's importer takes
/// ownership of the +1 copy through the out parameter (no manual releases).
private func axCopyAttribute(_ element: AXUIElement, _ attribute: String) -> (CFTypeRef?, Int32) {
    var value: CFTypeRef?
    let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
    return (value, error.rawValue)
}

private func cfToString(_ value: CFTypeRef?) -> String? {
    guard let value, CFGetTypeID(value) == CFStringGetTypeID() else { return nil }
    return (value as! CFString) as String
}

private func cfToBool(_ value: CFTypeRef?) -> Bool? {
    guard let value else { return nil }
    return (value as! NSNumber).boolValue
}

private func axValuePoint(_ element: AXUIElement, _ attribute: String) -> (Double, Double)? {
    let (value, code) = axCopyAttribute(element, attribute)
    guard code == 0, let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    let axValue = value as! AXValue
    guard AXValueGetType(axValue) == .cgPoint else { return nil }
    var point = CGPoint.zero
    guard AXValueGetValue(axValue, .cgPoint, &point) else { return nil }
    return (Double(point.x), Double(point.y))
}

private func axValueSize(_ element: AXUIElement, _ attribute: String) -> (Double, Double)? {
    let (value, code) = axCopyAttribute(element, attribute)
    guard code == 0, let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    let axValue = value as! AXValue
    guard AXValueGetType(axValue) == .cgSize else { return nil }
    var size = CGSize.zero
    guard AXValueGetValue(axValue, .cgSize, &size) else { return nil }
    return (Double(size.width), Double(size.height))
}

/// The elements whose AXValue is their label when nothing else names them.
private let textRoles: Set<String> = ["AXTextField", "AXTextArea"]

/// The first of `attributes` whose string value is non-empty after trimming.
private func firstLabel(_ element: AXUIElement, _ attributes: [String]) -> String? {
    for attribute in attributes {
        let (value, code) = axCopyAttribute(element, attribute)
        if code == 0, let text = cfToString(value),
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }
    }
    return nil
}

/// Read one element's attributes; nil when it has no role, no label, or no
/// frame (matching `ax::read_element`).
private func readElement(_ element: AXUIElement) -> RawElement? {
    let (roleValue, roleCode) = axCopyAttribute(element, "AXRole")
    guard roleCode == 0, let role = cfToString(roleValue) else { return nil }

    var subrole: String?
    let (subroleValue, subroleCode) = axCopyAttribute(element, "AXSubrole")
    if subroleCode == 0 { subrole = cfToString(subroleValue) }

    let isText = textRoles.contains(role) || subrole == "AXSearchField"
    var label = firstLabel(element, ["AXTitle", "AXDescription", "AXPlaceholderValue"])
    if label == nil, isText { label = firstLabel(element, ["AXValue"]) }
    if label == nil { label = firstLabel(element, ["AXHelp"]) }
    guard let label else { return nil }

    var enabled: Bool?
    let (enabledValue, enabledCode) = axCopyAttribute(element, "AXEnabled")
    if enabledCode == 0 { enabled = cfToBool(enabledValue) }

    let position = axValuePoint(element, "AXPosition")
    let size = axValueSize(element, "AXSize")
    guard position != nil, size != nil else { return nil }

    return RawElement(role: role, subrole: subrole, label: cleanLabel(label), enabled: enabled, position: position, size: size)
}

/// The elements of a CFArray as CFTypeRefs (empty when not an array).
private func cfArrayElements(_ value: CFTypeRef) -> [CFTypeRef] {
    guard CFGetTypeID(value) == CFArrayGetTypeID() else { return [] }
    let array = value as! CFArray
    var out: [CFTypeRef] = []
    for index in 0..<CFArrayGetCount(array) {
        out.append(unsafeBitCast(CFArrayGetValueAtIndex(array, index), to: CFTypeRef.self))
    }
    return out
}

/// Cast a CF value to an AXUIElement when it really is one.
private func axElement(of value: CFTypeRef) -> AXUIElement? {
    guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return unsafeDowncast(value, to: AXUIElement.self)
}

/// Depth-first walk state, mirroring `ax::Walk`.
private final class Walk {
    var elements: [Element] = []
    var seen: Set<String> = []
    var budgetExpired = false
    var walkStartedMs: UInt64 = 0

    func walk(_ element: AXUIElement, _ depth: Int) {
        if budgetExpired || elements.count >= maxElements || depth > maxDepth { return }

        if let raw = readElement(element) {
            let key = "\(raw.role)|\(raw.position?.x ?? 0)|\(raw.position?.y ?? 0)|\(raw.size?.width ?? 0)|\(raw.size?.height ?? 0)|\(raw.label)"
            if !seen.contains(key) {
                seen.insert(key)
                let id = elements.count < maxModelIds
                    ? elementIds()[elements.count]
                    : String(elements.count)
                elements.append(Element(
                    id: id,
                    role: raw.role,
                    label: raw.label,
                    x: raw.position?.x ?? 0,
                    y: raw.position?.y ?? 0,
                    width: raw.size?.width ?? 0,
                    height: raw.size?.height ?? 0,
                    enabled: raw.enabled ?? true
                ))
                if elements.count >= maxElements { return }
            }
        }

        if DispatchTime.now().uptimeNanoseconds / 1_000_000 >= Int64(walkStartedMs) + Int64(walkBudgetMs) {
            budgetExpired = true
            return
        }

        let (childrenValue, childrenCode) = axCopyAttribute(element, "AXChildren")
        if childrenCode == 0, let childrenValue {
            let children = cfArrayElements(childrenValue)
            if !children.isEmpty {
                for child in children {
                    if let child = axElement(of: child) {
                        walk(child, depth + 1)
                    }
                }
            } else if let single = axElement(of: childrenValue) {
                walk(single, depth + 1)
            }
        }
    }
}

/// The frontmost UI app via NSWorkspace, without the system-wide AX element.
private func frontmostApp() -> (name: String, pid: Int32)? {
    guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
    return (app.localizedName ?? "unknown", Int32(app.processIdentifier))
}

/// Walk the frontmost application's focused window (falling back to its first
/// window) plus the menu bar's top-level items. `excludePid` skips the walk
/// when the resolved frontmost application is that pid (the GUI overlay's own
/// pid, so Skyfall never walks its own panels).
public func liveTree(excludePid: Int32? = nil) throws -> LiveTree {
    let started = DispatchTime.now().uptimeNanoseconds
    guard AXIsProcessTrusted() else {
        throw SkyfallError("Accessibility permission required: system settings > Privacy & Security > Accessibility")
    }
    // NSWorkspace names the frontmost app without the system-wide element;
    // the system-wide focused application is the fallback.
    var front = frontmostApp()
    if let excludePid, front?.pid == excludePid { front = nil }
    let appRef: AXUIElement
    if let front {
        appRef = AXUIElementCreateApplication(front.pid)
    } else {
        let systemWide = AXUIElementCreateSystemWide()
        let (focusedValue, focusedCode) = axCopyAttribute(systemWide, "AXFocusedApplication")
        guard focusedCode == 0 else {
            throw SkyfallError(
                "could not read AXFocusedApplication (AXError \(focusedCode)); is a UI app frontmost?"
            )
        }
        guard let focusedValue, let focusedApp = axElement(of: focusedValue) else {
            throw SkyfallError("could not read AXFocusedApplication; the frontmost app has none")
        }
        if let excludePid {
            var focusedPid: pid_t = 0
            if AXUIElementGetPid(focusedApp, &focusedPid) == .success, focusedPid == excludePid {
                throw SkyfallError("the frontmost application is excluded (pid \(excludePid))")
            }
        }
        appRef = focusedApp
    }

    var window: AXUIElement?
    let (windowValue, windowCode) = axCopyAttribute(appRef, "AXFocusedWindow")
    if windowCode == 0, let windowValue, let windowElement = axElement(of: windowValue) {
        window = windowElement
    }
    if window == nil {
        let (windowsValue, windowsCode) = axCopyAttribute(appRef, "AXWindows")
        if windowsCode == 0, let windowsValue {
            for child in cfArrayElements(windowsValue) {
                if let el = axElement(of: child) { window = el; break }
            }
        }
    }

    // A frontmost app without a window still contributes its menu bar.
    let walk = Walk()
    walk.walkStartedMs = started / 1_000_000
    if let window {
        walk.walk(window, 0)
    }

    let (menuValue, menuCode) = axCopyAttribute(appRef, "AXMenuBar")
    if menuCode == 0, let menuValue, let menuBar = axElement(of: menuValue) {
        let (itemsValue, itemsCode) = axCopyAttribute(menuBar, "AXChildren")
        if itemsCode == 0, let itemsValue {
            for item in cfArrayElements(itemsValue) {
                if let item = axElement(of: item) { walk.walk(item, 0) }
            }
        }
    }

    let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
    return LiveTree(app: front, elements: walk.elements, walkMs: elapsed)
}