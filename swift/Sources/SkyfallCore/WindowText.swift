import AppKit
import ApplicationServices

// ---------------------------------------------------------------------------
// WindowText: what an app's window says, for a coding agent that asked
//
// The walk of the screen lists controls. This reads the words between them,
// and what is in the fields. Passwords are never read.
// ---------------------------------------------------------------------------

/// The text in the front window of `pid`, top to bottom, up to `limit`
/// characters. Stops after `budgetMs` in a slow app.
public func windowText(pid: pid_t, limit: Int = 8000, budgetMs: Double = 700) -> String {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, axMessagingTimeout)
    guard let window = axCopyAttribute(app, "AXFocusedWindow").0.flatMap(axElement(of:))
        ?? axCopyAttribute(app, "AXMainWindow").0.flatMap(axElement(of:))
    else { return "" }
    let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(budgetMs * 1_000_000)
    var lines: [String] = []
    var length = 0
    var pending = [window]
    while let element = pending.popLast(), length < limit, DispatchTime.now().uptimeNanoseconds < deadline {
        let attrs = axCopyAttributes(element, ["AXRole", "AXSubrole", "AXValue", "AXVisibleRows", "AXChildren"])
        let role = cfToString(attrs["AXRole"]) ?? ""
        if isSecureField(role: role, subrole: cfToString(attrs["AXSubrole"])) { continue }
        if ["AXStaticText", "AXTextArea", "AXTextField", "AXComboBox"].contains(role) {
            let text = (cfToString(attrs["AXValue"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            // A label is often there twice, as the text and as its parent.
            if !text.isEmpty, lines.last != text {
                lines.append(String(text.prefix(limit - length)))
                length += text.count + 1
            }
            continue
        }
        // Of a long list only what shows.
        let children = attrs["AXVisibleRows"].map(cfArrayElements).flatMap { $0.isEmpty ? nil : $0 }
            ?? attrs["AXChildren"].map(cfArrayElements) ?? []
        pending += children.compactMap(axElement(of:)).reversed()
    }
    return lines.joined(separator: "\n")
}

/// Apps a coding agent must not work through Skyfall: a terminal or a script
/// editor would let it run what its own sandbox forbids, and System Settings
/// could give it permissions.
public func isOffLimitsForAgents(name: String?, bundleId: String?) -> Bool {
    if isTerminalApp(name) || keepsSecrets(name: name, bundleId: bundleId) { return true }
    let id = bundleId?.lowercased() ?? "", name = name?.lowercased() ?? ""
    return ["com.apple.systempreferences", "com.apple.scripteditor2", "com.apple.automator", "com.apple.shortcuts",
        "com.mitchellh.ghostty", "com.github.wez.wezterm", "co.zeit.hyper", "org.tabby"].contains(id)
        || ["ghostty", "wezterm", "hyper", "tabby", "script editor", "automator", "shortcuts", "system settings"]
            .contains(name)
}

/// Password managers: nothing in them is read for an agent.
public func keepsSecrets(name: String?, bundleId: String?) -> Bool {
    let id = bundleId?.lowercased() ?? "", name = name?.lowercased() ?? ""
    return ["com.apple.passwords", "com.apple.keychainaccess"].contains(id)
        || ["1password", "bitwarden", "keychain", "passwords", "lastpass", "dashlane", "keepass", "enpass"]
            .contains { name.contains($0) }
}

/// The controls of a screen as an agent reads them.
public func agentListing(app: String, window: String?, elements: [Element], text: String) -> String {
    var out = ["App: \(app)"]
    if let window { out.append("Window: \(window)") }
    let menus = elements.filter { $0.role == "AXMenuBarItem" }.map(\.label)
    if !menus.isEmpty { out.append("Menus: " + menus.joined(separator: ", ")) }
    let controls = elements.filter { !["AXMenuBarItem", "AXMenuBar", "AXWindow"].contains($0.role) }
    let shown = 200
    out.append("Controls:")
    for element in controls.prefix(shown) {
        var line = "- \(roleWords(element.role)) \u{201C}\(element.label)\u{201D}"
        if let on = element.on { line += on ? " (on)" : " (off)" }
        if !element.enabled { line += " (unavailable)" }
        out.append(line)
    }
    if controls.isEmpty { out.append("- none") }
    if controls.count > shown { out.append("- and \(controls.count - shown) more") }
    if !text.isEmpty { out.append("Text:\n" + text) }
    return out.joined(separator: "\n")
}

/// "AXPopUpButton" as "pop up button".
func roleWords(_ role: String) -> String {
    var words = ""
    for character in role.hasPrefix("AX") ? role.dropFirst(2) : role[...] {
        if character.isUppercase, !words.isEmpty { words.append(" ") }
        words.append(character.lowercased())
    }
    return words
}
