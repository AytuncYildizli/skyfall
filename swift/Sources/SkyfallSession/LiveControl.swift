import AppKit
import CoreGraphics
import Foundation
import SkyfallCore

// ---------------------------------------------------------------------------
// Round 12: live control support
//
// - The local action log: every performed action with time, request, target,
//   app and result, stored as JSONL under Application Support/Yondu.
// - Undo offers: typing (⌘Z), closing a tab (⌘⇧T), moving to Trash (Put Back).
// - The live screen seam (fresh AX tree + notification counter) and pause
//   latency metrics.
// ---------------------------------------------------------------------------

/// A local action-log row. Never leaves the Mac: written as JSONL under
/// `~/Library/Application Support/Yondu/action-log.jsonl`.
public struct ActionLogEntry: Codable, Sendable, Equatable {
    public var timestamp: Date
    public var request: String
    public var action: String
    public var target: String?
    public var app: String?
    public var result: String
    /// The input event behind a pause or stop, when one triggered it
    /// (e.g. "mouseMoved @ (812, 443) src=2"). Diagnostics only.
    public var event: String?
    /// How the person confirmed this very step; nil when it was not asked.
    public var confirmed: Confirmation?

    public enum Confirmation: String, Codable, Sendable {
        /// The Confirm button, by hand.
        case click
        /// A spoken or typed yes.
        case yes
    }

    public init(
        timestamp: Date = Date(), request: String, action: String,
        target: String? = nil, app: String? = nil, result: String,
        event: String? = nil, confirmed: Confirmation? = nil
    ) {
        self.timestamp = timestamp
        self.request = request
        self.action = action
        self.target = target
        self.app = app
        self.result = result
        self.event = event
        self.confirmed = confirmed
    }
}

/// Whether the history is kept, and for how long.
public struct HistorySettings: @unchecked Sendable {
    public static let savesKey = "skyfall.saveHistory"
    public static let daysKey = "skyfall.historyDays"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var saves: Bool {
        get { defaults.object(forKey: Self.savesKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.savesKey) }
    }

    /// Entries older than this many days are deleted; nil keeps them all.
    public var days: Int? {
        get {
            let days = defaults.integer(forKey: Self.daysKey)
            return days > 0 ? days : nil
        }
        nonmutating set { defaults.set(newValue ?? 0, forKey: Self.daysKey) }
    }
}

/// The local action log (append-only JSONL; clearable).
public final class ActionLog: @unchecked Sendable {
    public static let shared = ActionLog(settings: HistorySettings())

    /// nil keeps everything (tests and benchmarks).
    private let settings: HistorySettings?
    private var lastExpiry: Date?

    private let directory: URL
    private let fileURL: URL
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(directory: URL? = nil, settings: HistorySettings? = nil) {
        self.settings = settings
        if let directory {
            self.directory = directory
        } else {
            let base = FileManager.default.urls(
                for: .applicationSupportDirectory, in: .userDomainMask
            ).first
                ?? URL(fileURLWithPath: NSHomeDirectory())
                    .appendingPathComponent("Library/Application Support")
            self.directory = base.appendingPathComponent("Yondu")
        }
        self.fileURL = self.directory.appendingPathComponent("action-log.jsonl")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    public var logURL: URL { fileURL }

    /// Move the history from the Skyfall folder beside this one, where it was
    /// kept before. Only the app calls this, at launch: tests build a log on
    /// the default folder too.
    public func adoptOlderLog() {
        lock.lock()
        defer { lock.unlock() }
        let older = directory.deletingLastPathComponent().appendingPathComponent("Skyfall/action-log.jsonl")
        // moveItem never replaces a file, so a log that is already here stays.
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? FileManager.default.moveItem(at: older, to: fileURL)
    }

    /// Append one row to the local log.
    public func record(_ entry: ActionLogEntry) {
        lock.lock()
        defer { lock.unlock() }
        expireHourlyLocked()
        if let settings, !settings.saves { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard var data = try? encoder.encode(entry) else { return }
        data.append(0x0A)
        if let handle = try? FileHandle(forWritingTo: fileURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else if !FileManager.default.fileExists(atPath: fileURL.path) {
            // Never over a file that cannot be opened now: it is the history.
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    /// Read every row in order.
    public func entries() -> [ActionLogEntry] {
        lock.lock()
        defer { lock.unlock() }
        return entriesLocked()
    }

    private func entriesLocked() -> [ActionLogEntry] {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        var result: [ActionLogEntry] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let data = line.data(using: .utf8),
                let entry = try? decoder.decode(ActionLogEntry.self, from: data)
            else { continue }
            result.append(entry)
        }
        return result
    }

    /// How many entries keeping only `days` days would delete.
    public func countOlder(thanDays days: Int, now: Date = Date()) -> Int {
        let limit = Self.limit(days: days, now: now)
        return entries().count { $0.timestamp < limit }
    }

    /// Delete the entries past the age limit from Settings.
    public func expire(now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        expireLocked(now: now)
    }

    /// Skyfall may run for weeks: starting it is not the only occasion.
    private func expireHourlyLocked(now: Date = Date()) {
        if let lastExpiry, abs(now.timeIntervalSince(lastExpiry)) < 3_600 { return }
        expireLocked(now: now)
    }

    private func expireLocked(now: Date) {
        guard let days = settings?.days else { return }
        lastExpiry = now
        let limit = Self.limit(days: days, now: now)
        let all = entriesLocked()
        let kept = all.filter { $0.timestamp >= limit }
        guard kept.count < all.count else { return }
        guard !kept.isEmpty else {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        var data = Data()
        for entry in kept {
            // Rather keep an old entry than lose a recent one.
            guard let line = try? encoder.encode(entry) else { return }
            data.append(line)
            data.append(0x0A)
        }
        try? data.write(to: fileURL, options: .atomic)
    }

    private static func limit(days: Int, now: Date) -> Date {
        now.addingTimeInterval(-Double(days) * 86_400)
    }

    /// Remove the log file's content.
    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: fileURL)
    }
}

/// What the last live action can undo.
public enum UndoKind: String, Sendable, Codable, Equatable {
    /// Typing: ⌘Z.
    case typing
    /// A closed tab: ⌘⇧T.
    case reopenTab
    /// A move to Trash: Put Back.
    case putBack
}

/// The undo affordance offered on the bar/card after an action where the
/// platform allows undoing it. Absent where undo is impossible.
public struct UndoOffer: Sendable, Equatable {
    public var kind: UndoKind
    public var label: String
    public var shortcut: String?
    public var appName: String?

    public init(kind: UndoKind, label: String, shortcut: String? = nil, appName: String? = nil) {
        self.kind = kind
        self.label = label
        self.shortcut = shortcut
        self.appName = appName
    }
}

/// The live screen seam: a fresh AX walk and AX-notification bookkeeping.
/// Production uses `TreeFreshness` (and the fixture tree override); tests
/// inject a scripted probe.
public protocol LiveScreenProbe: AnyObject, Sendable {
    var notificationCount: Int { get }
    var lastNotificationMs: Double? { get }
    /// True while the page on screen says it is still loading.
    var isLoading: Bool { get }
    /// Before a step that may open another page; false when the app is no
    /// browser whose loading shows.
    func watchPage(pid: pid_t) -> Bool
    /// True while the browser waits for a page, even if the old one is still
    /// there and says it is complete.
    func isFetchingPage(pid: pid_t) -> Bool
    func stopWaitingForPage(pid: pid_t)
    func freshTree(frontPid: pid_t, excludePid: Int32?) throws -> [Element]
}

extension LiveScreenProbe {
    public var isLoading: Bool { false }
    public func watchPage(pid: pid_t) -> Bool { false }
    public func isFetchingPage(pid: pid_t) -> Bool { false }
    public func stopWaitingForPage(pid: pid_t) {}
}

/// What the live loop does after a step.
public enum LiveNextStep: Sendable {
    case act(Decision)
    /// The request is finished.
    case complete
    /// It is not, and there is no next step; the reason is shown.
    case blocked(String)
}

/// The production screen probe backed by `TreeFreshness`.
public final class TreeFreshnessProbe: LiveScreenProbe, @unchecked Sendable {
    private let freshness: TreeFreshness
    private let page = PageLoadWatch()

    public init(_ freshness: TreeFreshness = TreeFreshness()) {
        self.freshness = freshness
    }

    public var notificationCount: Int { freshness.notificationCount }
    public var lastNotificationMs: Double? { freshness.lastNotificationMs }
    public var isLoading: Bool { freshness.isLoading }
    public func watchPage(pid: pid_t) -> Bool { page.begin(pid: pid) }
    public func isFetchingPage(pid: pid_t) -> Bool { page.isLoading(pid: pid) }
    public func stopWaitingForPage(pid: pid_t) { page.gaveUp(pid: pid) }

    public func freshTree(frontPid: pid_t, excludePid: Int32?) throws -> [Element] {
        try freshness.freshTree(frontPid: frontPid, excludePid: excludePid).tree.elements
    }
}

/// Pause-latency samples: event timestamp to paused-and-released.
public struct LivePauseStats: Sendable, Equatable {
    public var count: Int
    public var medianMs: Double?
    public var p95Ms: Double?
    public var maxMs: Double?
    public var samples: [Double]

    public init(count: Int = 0, medianMs: Double? = nil, p95Ms: Double? = nil, maxMs: Double? = nil, samples: [Double] = []) {
        self.count = count
        self.medianMs = medianMs
        self.p95Ms = p95Ms
        self.maxMs = maxMs
        self.samples = samples
    }
}

public final class LivePauseMetrics: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Double] = []

    public init() {}

    public func record(_ ms: Double) {
        lock.lock()
        samples.append(max(0, ms))
        lock.unlock()
    }

    public func reset() {
        lock.lock()
        samples.removeAll()
        lock.unlock()
    }

    public var stats: LivePauseStats {
        lock.lock()
        let values = samples.sorted()
        lock.unlock()
        guard !values.isEmpty else { return LivePauseStats() }
        let middle = values.count / 2
        let median = values.count.isMultiple(of: 2)
            ? (values[middle - 1] + values[middle]) / 2
            : values[middle]
        let rank = Int(ceil(0.95 * Double(values.count)))
        let p95 = values[min(values.count - 1, max(0, rank - 1))]
        return LivePauseStats(
            count: values.count, medianMs: median, p95Ms: p95,
            maxMs: values.last, samples: values
        )
    }
}

/// The result of opening an app from a live plan.
public struct LiveOpenedApp: Sendable {
    public var ok: Bool
    public var pid: Int32?
    public var message: String

    public init(ok: Bool, pid: Int32? = nil, message: String = "") {
        self.ok = ok
        self.pid = pid
        self.message = message
    }
}

/// One physical confirmation proof captured from the listen-only event tap:
/// only untagged HID-system hardware events qualify.
struct HardwareProof: Sendable {
    var type: CGEventType
    var timestampMs: Double
    var location: CGPoint
}

/// Hardware-only confirmation gate. Software paths (tagged events, non-HID
/// sources, AXPress, AppleScript, CLI) never satisfy this check.
public enum LiveConfirmationGate {
    public static let escapeKeyCode: Int64 = 53

    /// True when the event is an untagged HID click: the only proof a
    /// confirmation accepts. Key presses never confirm: the tap is
    /// listen-only, so any key a person types in another app (a letter,
    /// Return) would both approve the action and reach that app.
    public static func isHardwareConfirmEvent(_ event: TapEvent) -> Bool {
        guard event.isHardware else { return false }
        return event.type == .leftMouseDown
    }
}

/// The exact action, target and app shown on a confirmation strip.
public struct ConfirmationDetails: Sendable, Equatable, Codable {
    /// What will happen (for example "Click", "Type", "Open").
    public var action: String
    /// The target element, text, or app name.
    public var target: String
    /// The app the action lands in.
    public var app: String
    /// Why this is asked, when no rule did but the second opinion.
    public var doubt: String?
    /// One-line rendering of all three, for accessibility and tests.
    public var summary: String

    public init(action: String, target: String, app: String) {
        self.action = action
        self.target = target
        self.app = app
        self.summary = "\(action) \(target) in \(app)"
    }
}

/// The pause information carried by the livePaused event.
public struct LivePauseInfo: Sendable, Equatable {
    public var reason: String
    public var releasedInputs: Int
    public var latencyMs: Double?

    public init(reason: String, releasedInputs: Int, latencyMs: Double? = nil) {
        self.reason = reason
        self.releasedInputs = releasedInputs
        self.latencyMs = latencyMs
    }
}
