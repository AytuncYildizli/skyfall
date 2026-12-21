import ApplicationServices
import AppKit
import SkyfallLiteRT

// ---------------------------------------------------------------------------
// AX walk (mirror of `ax.rs`: live walk via the AX C API)
//
// Attributes are read in one round trip per element. A hung app cannot stall
// the walk: the system-wide messaging timeout is 0.25 s. Password fields
// never contribute their value.
// ---------------------------------------------------------------------------

public struct LiveTree {
    /// The frontmost app as named by NSWorkspace; nil when it could not be
    /// named and the walk fell back to the system-wide focused application.
    public var app: (name: String, pid: Int32)?
    public var elements: [Element]
    public var walkMs: Double
    /// The first web area walked: its load state says whether a page is
    /// still arriving.
    public var webArea: AXRef? = nil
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

/// Deduplication key for walked elements. A Hashable struct is much cheaper
/// than building a string for every element in large trees.
private struct ElementKey: Hashable {
    let role: String
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    let label: String

    init(from raw: RawElement) {
        self.role = raw.role
        self.x = raw.position?.x ?? 0
        self.y = raw.position?.y ?? 0
        self.width = raw.size?.width ?? 0
        self.height = raw.size?.height ?? 0
        self.label = raw.label
    }
}

/// Maximum time an Accessibility request may wait for an unresponsive app.
public let axMessagingTimeout: Float = 0.25

private let axTimeoutOnce: Void = {
    _ = AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), axMessagingTimeout)
}()

/// Copy one AX attribute; nil value when unreadable. Swift's importer takes
/// ownership of the +1 copy through the out parameter (no manual releases).
private func axCopyAttribute(_ element: AXUIElement, _ attribute: String) -> (CFTypeRef?, Int32) {
    var value: CFTypeRef?
    let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
    return (value, error.rawValue)
}

/// Several attributes in one round trip. Missing attributes are omitted.
private func axCopyAttributes(_ element: AXUIElement, _ names: [String]) -> [String: CFTypeRef] {
    var out: CFArray?
    let error = AXUIElementCopyMultipleAttributeValues(
        element, names as CFArray, AXCopyMultipleAttributeOptions(), &out
    )
    guard error == .success, let values = out as? [CFTypeRef], values.count == names.count else {
        var fallback: [String: CFTypeRef] = [:]
        for name in names {
            let (value, code) = axCopyAttribute(element, name)
            if code == 0, let value { fallback[name] = value }
        }
        return fallback
    }
    var result: [String: CFTypeRef] = [:]
    for (name, value) in zip(names, values) {
        if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError {
            continue
        }
        if CFGetTypeID(value) == CFNullGetTypeID() { continue }
        result[name] = value
    }
    return result
}

private func cfToString(_ value: CFTypeRef?) -> String? {
    guard let value, CFGetTypeID(value) == CFStringGetTypeID() else { return nil }
    return (value as! CFString) as String
}

private func cfToBool(_ value: CFTypeRef?) -> Bool? {
    guard let value else { return nil }
    return (value as! NSNumber).boolValue
}

private func axPoint(_ value: CFTypeRef?) -> (Double, Double)? {
    guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    let axValue = value as! AXValue
    guard AXValueGetType(axValue) == .cgPoint else { return nil }
    var point = CGPoint.zero
    guard AXValueGetValue(axValue, .cgPoint, &point) else { return nil }
    return (Double(point.x), Double(point.y))
}

private func axSize(_ value: CFTypeRef?) -> (Double, Double)? {
    guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    let axValue = value as! AXValue
    guard AXValueGetType(axValue) == .cgSize else { return nil }
    var size = CGSize.zero
    guard AXValueGetValue(axValue, .cgSize, &size) else { return nil }
    return (Double(size.width), Double(size.height))
}

/// The elements whose AXValue is their label when nothing else names them.
private let textRoles: Set<String> = ["AXTextField", "AXTextArea"]

private let walkAttributes = [
    "AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXPlaceholderValue",
    "AXValue", "AXHelp", "AXEnabled", "AXPosition", "AXSize",
]

/// The first of `attributes` whose string value is non-empty after trimming.
private func firstLabel(_ attrs: [String: CFTypeRef], _ attributes: [String]) -> String? {
    for attribute in attributes {
        if let text = cfToString(attrs[attribute]),
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }
    }
    return nil
}

/// Read one element's attributes; nil when it has no role, no label, or no
/// frame (matching `ax::read_element`).
private func readElement(_ element: AXUIElement) -> RawElement? {
    let attrs = axCopyAttributes(element, walkAttributes)
    guard let role = cfToString(attrs["AXRole"]) else { return nil }
    let subrole = cfToString(attrs["AXSubrole"])
    let secure = isSecureField(role: role, subrole: subrole)

    let isText = textRoles.contains(role) || subrole == "AXSearchField"
    var label = firstLabel(attrs, ["AXTitle", "AXDescription", "AXPlaceholderValue"])
    // Password fields never contribute their value, even when the role is
    // AXTextField with a secure subrole.
    if label == nil, isText, !secure { label = firstLabel(attrs, ["AXValue"]) }
    if label == nil { label = firstLabel(attrs, ["AXHelp"]) }
    if label == nil, secure { label = "Password" }
    guard let label else { return nil }

    let enabled = cfToBool(attrs["AXEnabled"])
    let position = axPoint(attrs["AXPosition"])
    let size = axSize(attrs["AXSize"])
    guard position != nil, let size else { return nil }
    // A zero-sized element is not on screen — the items of a closed menu
    // report 0×0 at the screen's bottom-left corner. As a target it would
    // compete with real controls on label alone, and clicking its center
    // clicks the screen corner.
    guard size.0 > 0, size.1 > 0 else { return nil }

    return RawElement(
        role: role, subrole: subrole, label: cleanLabel(label),
        enabled: enabled, position: position, size: size
    )
}

/// A list row's own text. AppKit rows and their cells carry no label, only
/// the static texts inside do, and those are not actionable by themselves:
/// without this a standard list has no clickable rows. The first two texts
/// name the row; the few reads allowed keep a long list inside the budget.
private func rowElement(_ row: AXUIElement) -> RawElement? {
    let frame = axCopyAttributes(row, ["AXPosition", "AXSize"])
    guard let position = axPoint(frame["AXPosition"]), let size = axSize(frame["AXSize"]),
        size.0 > 0, size.1 > 0
    else { return nil }
    var texts: [String] = []
    var pending = [row]
    var reads = 0
    while !pending.isEmpty, texts.count < 2, reads < 8 {
        let element = pending.removeFirst()
        reads += 1
        let attrs = axCopyAttributes(element, ["AXRole", "AXValue", "AXChildren"])
        if cfToString(attrs["AXRole"]) == "AXStaticText" {
            if let text = firstLabel(attrs, ["AXValue"]) { texts.append(text) }
        } else if let children = attrs["AXChildren"] {
            pending += cfArrayElements(children).compactMap(axElement(of:))
        }
    }
    guard !texts.isEmpty else { return nil }
    return RawElement(
        role: "AXRow", subrole: nil, label: String(cleanLabel(texts.joined(separator: ", ")).prefix(80)),
        enabled: true, position: position, size: size
    )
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

/// Roles that are usually not actionable on their own — skip reading their
/// attributes beyond the role to save round trips, unless the element
/// supports AXPress (`pressableCheckRoles`).
private let nonActionableRoles: Set<String> = [
    "AXStaticText", "AXImage", "AXGroup", "AXSplitter", "AXSeparator",
    "AXUnknown", "AXLayoutArea", "AXLayoutItem",
]

/// Usually-inert roles some apps make pressable: Calendar's events are
/// AXStaticText with AXPress. One action-name read per element decides.
private let pressableCheckRoles: Set<String> = ["AXStaticText", "AXImage", "AXGroup"]

/// True when the element lists AXPress among its actions.
private func supportsPress(_ element: AXUIElement) -> Bool {
    var names: CFArray?
    guard AXUIElementCopyActionNames(element, &names) == .success,
        let actions = names as? [String]
    else { return false }
    return actions.contains("AXPress")
}

/// Depth-first walk state, mirroring `ax::Walk`.
private final class Walk {
    var elements: [Element] = []
    var seen: Set<ElementKey> = []
    var budgetExpired = false
    var webArea: AXRef?
    var walkStartedMs: UInt64 = 0

    func walk(_ element: AXUIElement, _ depth: Int) {
        if budgetExpired || elements.count >= maxElements || depth > maxDepth { return }

        // Quick role check before reading all attributes: some roles are
        // never actionable, so we can skip the expensive attribute read.
        let (roleValue, roleCode) = axCopyAttribute(element, "AXRole")
        let role = roleCode == 0 ? roleValue.flatMap(cfToString) : nil
        if role == "AXWebArea", webArea == nil { webArea = AXRef(element) }
        if let role, nonActionableRoles.contains(role),
            !(pressableCheckRoles.contains(role) && supportsPress(element)) {
            // Still walk children of groups/containers.
            walkChildren(element, depth: depth, role: role)
            return
        }

        if let raw = readElement(element) ?? (role == "AXRow" ? rowElement(element) : nil) {
            let key = ElementKey(from: raw)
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
                    enabled: raw.enabled ?? true,
                    ref: AXRef(element)
                ))
                if elements.count >= maxElements { return }
            }
        }

        walkChildren(element, depth: depth, role: role)
    }

    private func walkChildren(_ element: AXUIElement, depth: Int, role: String?) {
        if DispatchTime.now().uptimeNanoseconds / 1_000_000 >= Int64(walkStartedMs) + Int64(walkBudgetMs) {
            budgetExpired = true
            return
        }
        for child in children(of: element, role: role) {
            walk(child, depth + 1)
        }
    }

    /// The children worth walking. Three cases keep a slow app's walk inside
    /// the budget (Mail exposes every row of a 2,778-message list, ~19,000
    /// nodes at ~1.5 ms each, and the depth-first walk never reached the
    /// toolbar's Compose button):
    /// - a table or outline contributes its visible rows only;
    /// - a closed menu (0×0) contributes nothing - its items are off screen;
    /// - a window walks its toolbar first, so the main commands survive any
    ///   budget the content exhausts.
    private func children(of element: AXUIElement, role: String?) -> [AXUIElement] {
        if role == "AXMenu", let size = axSize(axCopyAttribute(element, "AXSize").0),
            size.0 <= 0 || size.1 <= 0 {
            return []
        }
        if role == "AXTable" || role == "AXOutline" {
            let (rowsValue, rowsCode) = axCopyAttribute(element, "AXVisibleRows")
            if rowsCode == 0, let rowsValue {
                let rows = cfArrayElements(rowsValue).compactMap(axElement(of:))
                if !rows.isEmpty { return rows }
            }
        }
        let (childrenValue, childrenCode) = axCopyAttribute(element, "AXChildren")
        guard childrenCode == 0, let childrenValue else { return [] }
        var children = cfArrayElements(childrenValue).compactMap(axElement(of:))
        if children.isEmpty, let single = axElement(of: childrenValue) { children = [single] }
        if role == "AXWindow" {
            let toolbars = children.filter { cfToString(axCopyAttribute($0, "AXRole").0) == "AXToolbar" }
            if !toolbars.isEmpty {
                children = toolbars + children.filter { child in !toolbars.contains { CFEqual($0, child) } }
            }
        }
        return children
    }
}

/// True while a web area reports that its page has not finished loading.
/// Unreadable or gone (the page was replaced) counts as not loading.
func webAreaIsLoading(_ ref: AXRef) -> Bool {
    let (value, code) = axCopyAttribute(ref.element, "AXLoaded")
    guard code == 0, let value, CFGetTypeID(value) == CFBooleanGetTypeID() else { return false }
    return cfToBool(value) == false
}

/// The frontmost UI app via NSWorkspace, without the system-wide AX element.
private func frontmostApp() -> (name: String, pid: Int32)? {
    guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
    return (app.localizedName ?? "unknown", Int32(app.processIdentifier))
}

/// Walk the frontmost application's focused window (falling back to its first
/// window) plus the menu bar's top-level items. `excludePid` skips the walk
/// when the resolved frontmost application is that pid (the GUI overlay's own
/// pid, so Skyfall never walks its own panels). When the frontmost app is the
/// excluded one — Skyfall's own window is frontmost, as during the onboarding
/// practice request — the walk falls back to `frontPid`, the target the
/// request's chip resolved, instead of failing. A given `frontPid` is always
/// the app that is walked: whoever is in front by now is not what was asked.
public func liveTree(excludePid: Int32? = nil, frontPid: pid_t? = nil) throws -> LiveTree {
    _ = axTimeoutOnce
    let started = DispatchTime.now().uptimeNanoseconds
    guard AXIsProcessTrusted() else {
        throw SkyfallError("Accessibility permission required: system settings > Privacy & Security > Accessibility")
    }
    // NSWorkspace names the frontmost app without the system-wide element;
    // the system-wide focused application is the fallback.
    var front = frontmostApp()
    if let frontPid, frontPid > 0, frontPid != excludePid, frontPid != front?.pid,
        let app = NSRunningApplication(processIdentifier: frontPid) {
        front = (app.localizedName ?? "unknown", Int32(frontPid))
    }
    var frontExcluded = false
    if let excludePid, front?.pid == excludePid { front = nil; frontExcluded = true }
    let appRef: AXUIElement
    var appName = front
    if let front {
        appRef = AXUIElementCreateApplication(front.pid)
    } else if frontExcluded, let frontPid, frontPid != excludePid {
        appRef = AXUIElementCreateApplication(frontPid)
        appName = NSRunningApplication(processIdentifier: frontPid).map {
            ($0.localizedName ?? "unknown", Int32(frontPid))
        }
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
    AXUIElementSetMessagingTimeout(appRef, axMessagingTimeout)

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
    return LiveTree(app: appName, elements: walk.elements, walkMs: elapsed, webArea: walk.webArea)
}
