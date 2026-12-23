import AppKit
import Foundation
import SkyfallCore

// ---------------------------------------------------------------------------
// AgentTask — a request made by a coding agent
//
// It runs like any other request, with stricter rules: every app needs a
// click on Allow, risky steps are confirmed even when the person turned
// confirmations off for themselves, a spoken yes does not count (the agent
// could make the Mac say it), and some apps are off limits.
// ---------------------------------------------------------------------------

public struct AgentSettings: Equatable, Sendable {
    public enum Access: String, CaseIterable, Sendable {
        case look, act
    }

    public var isOn = false
    public var access: Access = .act
    /// Ask for each app in every task, whatever the person allowed for their
    /// own requests.
    public var asksForEachApp = true

    private static let onKey = "skyfall.agents"
    private static let accessKey = "skyfall.agentAccess"
    private static let asksKey = "skyfall.agentsAskForEachApp"

    public init(isOn: Bool = false, access: Access = .act, asksForEachApp: Bool = true) {
        self.isOn = isOn
        self.access = access
        self.asksForEachApp = asksForEachApp
    }

    public static func load(from defaults: UserDefaults = .standard) -> AgentSettings {
        AgentSettings(
            isOn: defaults.bool(forKey: onKey),
            // Something unknown must not come out as the wider one.
            access: defaults.string(forKey: accessKey).map { Access(rawValue: $0) ?? .look } ?? .act,
            asksForEachApp: defaults.object(forKey: asksKey) as? Bool ?? true
        )
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(isOn, forKey: Self.onKey)
        defaults.set(access.rawValue, forKey: Self.accessKey)
        defaults.set(asksForEachApp, forKey: Self.asksKey)
    }
}

/// Collects what a request leads to, for the agent that waits for it.
final class AgentTask: @unchecked Sendable {
    let client: String
    let asksForEachApp: Bool
    private let lock = NSLock()
    private var said: String?
    private var refused = false
    private var status: String?
    private var shownOnly = false
    private var isStopped = false
    private var waiting: CheckedContinuation<AgentReply, Never>?
    private var early: AgentReply?

    init(client: String, asksForEachApp: Bool) {
        self.client = client
        self.asksForEachApp = asksForEachApp
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// The agent no longer waits.
    var stopped: Bool {
        get { withLock { isStopped } }
        set { withLock { isStopped = newValue } }
    }

    func note(_ event: SessionEvent) {
        withLock {
            switch event {
            case .proposedAction(let action):
                refused = action.kind == .decline
                switch action.kind {
                case .answer: said = action.text
                case .decline: said = "Not done: \(action.text ?? "")"
                case .ask: said = "Skyfall asks: \(action.question ?? "") Send the whole task again with the answer in it."
                default: said = nil
                }
            case .error(let message): status = message
            case .statusText(let text): status = text
            case .shownOnly: shownOnly = true
            default: break
            }
        }
    }

    func reply() async -> AgentReply {
        await withCheckedContinuation { continuation in
            let ready = withLock { () -> AgentReply? in
                if early == nil { waiting = continuation }
                return early
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }

    func end(_ response: ResponseStatus, performed: [String]) {
        let result = withLock { () -> AgentReply in
            var parts = performed.isEmpty ? [] : ["Done: " + performed.joined(separator: "; ") + "."]
            if let said, !said.isEmpty { parts.append(said) }
            if shownOnly { parts.append("Skyfall showed the step to the person and did not do it.") }
            if response == .failed || (response == .cancelled && said == nil) {
                parts.append("Not finished: \(status ?? "stopped").")
            }
            return AgentReply(
                parts.isEmpty ? "Nothing was done." : parts.joined(separator: "\n"), isError: response != .completed || refused
            )
        }
        end(with: result)
    }

    func end(with reply: AgentReply) {
        let continuation = withLock { () -> CheckedContinuation<AgentReply, Never>? in
            guard early == nil else { return nil }
            early = reply
            defer { waiting = nil }
            return waiting
        }
        continuation?.resume(returning: reply)
    }
}

extension RealSession {
    /// Answer one call of a coding agent.
    public func answer(_ call: AgentCall, settings: AgentSettings) async -> AgentReply {
        guard settings.isOn else { return AgentReply("Coding agents are turned off in Skyfall.", isError: true) }
        switch call.tool {
        case .stop:
            return AgentReply(stopAgentTask() ? "Stopped." : "Nothing was running for a coding agent.")
        case .look:
            return await look(at: call.app)
        case .act:
            guard settings.access == .act else {
                return AgentReply(
                    "The person lets coding agents read the screen only (Skyfall, Settings \u{203A} Agents).", isError: true
                )
            }
            let task = (call.task ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !task.isEmpty, task.count <= 2000 else {
                return AgentReply("Give one task of up to 2000 characters.", isError: true)
            }
            let agent = AgentTask(
                client: AgentCall.shownName(call.client), asksForEachApp: settings.asksForEachApp
            )
            return await withTaskCancellationHandler {
                if !submit(task, for: agent) {
                    agent.end(with: AgentReply(
                        "Skyfall is busy with another request. Try again when it has finished.", isError: true
                    ))
                }
                if agent.stopped { stopAgentTask(agent) }
                return await agent.reply()
            } onCancel: {
                agent.stopped = true
                stopAgentTask(agent)
            }
        }
    }

    private func look(at name: String?) async -> AgentReply {
        let target: TargetInfo
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let app = Self.runningApp(named: name) else {
                return AgentReply("No app called \u{201C}\(name.prefix(60))\u{201D} is running.", isError: true)
            }
            target = TargetInfo(
                appName: app.localizedName ?? name, pid: app.processIdentifier,
                location: TargetReader.windowTitle(pid: app.processIdentifier)
            )
        } else {
            target = await agentTarget()
        }
        let bundleId = NSRunningApplication(processIdentifier: target.pid)?.bundleIdentifier
        guard !keepsSecrets(name: target.appName, bundleId: bundleId) else {
            return AgentReply("\(target.appName) holds passwords. Skyfall does not read it for agents.", isError: true)
        }
        guard let screen = readScreen(target) else {
            return AgentReply("Skyfall could not read \(target.appName).", isError: true)
        }
        return AgentReply(agentListing(
            app: target.appName, window: target.location, elements: screen.elements, text: screen.text
        ))
    }

    private static func runningApp(named name: String) -> NSRunningApplication? {
        let wanted = name.trimmingCharacters(in: .whitespaces).lowercased()
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        return apps.first { $0.localizedName?.lowercased() == wanted }
            ?? apps.first { $0.localizedName?.lowercased().hasPrefix(wanted) == true }
    }
}
