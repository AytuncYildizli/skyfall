import Foundation

// ---------------------------------------------------------------------------
// ActingPolicy — may Skyfall click and type, and who said so
//
// The default is to ask, once per app, at the moment there is something to
// do. The answer covers routine steps only: a risky action (sending,
// deleting, buying…) keeps its own confirmation, unless the person turned
// every confirmation off (`neverAsk`).
// ---------------------------------------------------------------------------

/// What Skyfall does with an action it found.
public enum ActingPolicy: String, CaseIterable, Sendable {
    /// Ask before acting in an app that is not allowed yet.
    case ask
    /// Point at it, never act.
    case showOnly
    /// Act in every app; risky actions still ask.
    case always
    /// Act in every app and confirm nothing, risky actions included.
    case neverAsk

    /// No app needs a yes first.
    public var actsEverywhere: Bool { self == .always || self == .neverAsk }

    public var title: String {
        switch self {
        case .ask: return "Ask for each app"
        case .showOnly: return "Only show me"
        case .always: return "Allow in all apps"
        case .neverAsk: return "Never ask, not even before sending or deleting"
        }
    }
}

/// The app a permission question is about.
public struct AppPermissionRequest: Equatable, Sendable {
    /// The bundle identifier; nil when the app has none. Such an app can be
    /// allowed for one request only: a name alone is no identity.
    public var bundleId: String?
    public var name: String
    /// The step opens the app rather than acting in the one in front.
    public var opens: Bool

    public init(bundleId: String?, name: String, opens: Bool = false) {
        self.bundleId = bundleId
        self.name = name
        self.opens = opens
    }

    public var question: String {
        opens ? "Let Skyfall open and use \(name)?" : "Let Skyfall click and type in \(name)?"
    }

    /// Identity within one request.
    var key: String { bundleId ?? "name:\(name)" }
}

public enum PermissionAnswer: Sendable {
    /// Act in this app until the request ends.
    case once
    /// Act in this app from now on.
    case always
    /// Leave the action on screen and do nothing.
    case showOnly
}
