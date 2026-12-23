import Foundation

// ---------------------------------------------------------------------------
// AgentLimits — what one coding agent may do, below what all agents may do
//
// Kept under the name the agent gives itself, so that they hold when it
// connects again. That name proves nothing: the limits hold back an agent that
// makes mistakes, not a program that lies about its name. So they only ever
// take away, and nothing here allows a step or answers a question.
// ---------------------------------------------------------------------------

public struct AgentLimits: Codable, Equatable, Sendable {
    /// Reads, but does nothing.
    public var readsOnly: Bool
    /// The only apps it may read or work in, names by bundle id; nil for all.
    public var apps: [String: String]?
    /// From then on it may do nothing, until the person changes this.
    public var until: Date?

    public init(readsOnly: Bool = false, apps: [String: String]? = nil, until: Date? = nil) {
        self.readsOnly = readsOnly
        self.apps = apps
        self.until = until
    }

    public var isEmpty: Bool { self == AgentLimits() }

    public func hasEnded(at now: Date = Date()) -> Bool { until.map { $0 <= now } ?? false }

    /// An app that cannot be told apart is not on the list.
    public func permits(bundleId: String?) -> Bool {
        guard let apps else { return true }
        return bundleId.map { apps[$0] != nil } ?? false
    }

    public var appNames: [String] {
        (apps ?? [:]).values.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static let endedMessage =
        "The time the person gave this agent has ended. They can change that in Skyfall, Settings \u{203A} Agents."

    /// Does not say which app it was: the agent may not know what is in front.
    var appRefusal: String {
        "The person has not given this agent that app (Skyfall, Settings \u{203A} Agents). It may use "
            + (appNames.isEmpty ? "no apps." : "only: \(appNames.joined(separator: ", ")).")
    }
}
