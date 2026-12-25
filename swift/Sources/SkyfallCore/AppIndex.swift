import AppKit
import Foundation

// ---------------------------------------------------------------------------
// AppIndex: name -> installed/running app
//
// Scans the standard application directories for Info.plist identifiers and
// display names, merges running applications, and resolves the app names in
// "open ..." requests. Built-in aliases cover the common spoken forms
// ("email" -> Mail) that no installed app carries.
// ---------------------------------------------------------------------------

public enum AppResolution: Equatable {
    case found(AppRef)
    /// Several apps match; the cascade asks instead of guessing.
    case ambiguous([AppRef])
    case none
}

public struct AppIndex: Sendable {
    /// The process-wide index, built once on first use.
    public static let shared = AppIndex()

    public private(set) var apps: [AppRef]

    /// Default scan directories.
    public static let defaultScanDirs: [URL] = [
        URL(fileURLWithPath: "/Applications"),
        URL(fileURLWithPath: "/System/Applications"),
        URL(fileURLWithPath: "/System/Applications/Utilities"),
        URL(fileURLWithPath: "/Applications/Utilities"),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
    ]

    /// Built-in spoken-name aliases: query -> app name to resolve.
    public static let aliases: [String: String] = [
        "email": "mail",
        "e-mail": "mail",
        "email app": "mail",
        "mail app": "mail",
        "chrome": "google chrome",
        "google chrome": "google chrome",
        "vscode": "visual studio code",
        "vs code": "visual studio code",
        "imessage": "messages",
        "i message": "messages",
        "imessages": "messages",
        "messages": "messages",
        "my texts": "messages",
        "my text": "messages",
        "browser": "safari",
    ]

    /// Build the index. `scanDirs`/`running` exist for tests; `nil` uses the
    /// defaults (scan directories + NSWorkspace running applications).
    public init(scanDirs: [URL]? = nil, running: [AppRef]? = nil) {
        var byBundle: [String: AppRef] = [:]
        let dirs = scanDirs ?? AppIndex.defaultScanDirs
        if let cached = AppIndex.loadCached(dirs: dirs) {
            for app in cached where byBundle[app.bundleId] == nil {
                byBundle[app.bundleId] = app
            }
        } else {
            for dir in dirs {
                guard let entries = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
                    continue
                }
                for entry in entries where entry.pathExtension == "app" {
                    guard let app = AppIndex.readAppBundle(entry) else { continue }
                    if byBundle[app.bundleId] == nil {
                        byBundle[app.bundleId] = app
                    }
                }
            }
            AppIndex.saveCached(apps: Array(byBundle.values), dirs: dirs)
        }
        let runningApps = running ?? AppIndex.runningApplications()
        for app in runningApps where byBundle[app.bundleId] == nil {
            byBundle[app.bundleId] = app
        }
        apps = byBundle.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func readAppBundle(_ url: URL) -> AppRef? {
        let plistURL = url.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        guard let bundleId = plist["CFBundleIdentifier"] as? String, !bundleId.isEmpty else { return nil }
        let name = (plist["CFBundleDisplayName"] as? String)
            ?? (plist["CFBundleName"] as? String)
            ?? url.deletingPathExtension().lastPathComponent
        return AppRef(bundleId: bundleId, name: name, url: url.path)
    }

    /// The disk cache: a scan that survives the restart, so the first
    /// request after launch doesn't pay for a full directory walk.
    private static var cacheURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/Skyfall/apps.json")
    }

    /// Load the cache when every scan directory's modification date still
    /// matches the one recorded at scan time; `nil` when stale or missing.
    private static func loadCached(dirs: [URL]) -> [AppRef]? {
        guard let text = try? String(contentsOf: cacheURL, encoding: .utf8),
              let json = JSON.parseOptional(text),
              let recorded = json.get("dirs")?.arrayValue,
              let appsValue = json.get("apps")?.arrayValue
        else { return nil }
        var mtimes: [String: Double] = [:]
        for entry in recorded {
            guard let path = entry.get("path")?.stringValue else { continue }
            mtimes[path] = entry.get("mtime")?.doubleValue
        }
        guard mtimes.count == dirs.count else { return nil }
        for dir in dirs {
            let values = try? dir.resourceValues(forKeys: [.contentModificationDateKey])
            guard let saved = mtimes[dir.path],
                  let modified = values?.contentModificationDate,
                  saved == modified.timeIntervalSince1970
            else { return nil }
        }
        var result: [AppRef] = []
        for entry in appsValue {
            guard let bundleId = entry.get("bundle_id")?.stringValue,
                  let name = entry.get("name")?.stringValue
            else { continue }
            result.append(AppRef(bundleId: bundleId, name: name, url: entry.get("url")?.stringValue))
        }
        return result
    }

    /// Write the scan to the disk cache for the next launch.
    private static func saveCached(apps: [AppRef], dirs: [URL]) {
        var dirEntries: [JSONValue] = []
        for dir in dirs {
            let values = try? dir.resourceValues(forKeys: [.contentModificationDateKey])
            let mtime = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
            dirEntries.append(.object([("path", .string(dir.path)), ("mtime", .number(mtime))]))
        }
        let appEntries: [JSONValue] = apps.map { app in
            .object([
                ("bundle_id", .string(app.bundleId)),
                ("name", .string(app.name)),
                ("url", app.url.map { JSONValue.string($0) } ?? .null),
            ])
        }
        let text = JSON.stringify(.object([("dirs", .array(dirEntries)), ("apps", .array(appEntries))]))
        let directory = cacheURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? text.write(to: cacheURL, atomically: true, encoding: .utf8)
    }

    /// Warm the index on a background thread before the first request pays
    /// for it (`act`, the benches).
    public static func prewarm() {
        DispatchQueue.global(qos: .utility).async { _ = AppIndex.shared }
    }

    /// Extensions and XPC services run as processes of their own, but have no
    /// window to open: "Trackpad (System Settings)", or the
    /// "ThemeWidgetControlViewService" of an app that is open.
    static func isHelper(_ bundleURL: URL?) -> Bool {
        ["appex", "xpc"].contains(bundleURL?.pathExtension ?? "")
    }

    private static func runningApplications() -> [AppRef] {
        var result: [AppRef] = []
        var seen: Set<String> = []
        for application in NSWorkspace.shared.runningApplications {
            guard let bundleId = application.bundleIdentifier, !seen.contains(bundleId) else { continue }
            seen.insert(bundleId)
            if isHelper(application.bundleURL) { continue }
            let name = application.localizedName ?? URL(fileURLWithPath: application.bundleURL?.path ?? "")
                .deletingPathExtension().lastPathComponent
            result.append(AppRef(bundleId: bundleId, name: name, url: application.bundleURL?.path))
        }
        return result
    }

    /// Resolve a spoken app name or bundle id: exact match on name or bundle
    /// id, then word-prefix match ("settings" -> System Settings, "map" ->
    /// Maps), then aliases.
    public func resolve(_ raw: String) -> AppResolution {
        let query = AppIndex.withoutArticle(raw)
        // "the" alone is no name, though it starts "The Unarchiver".
        guard !query.isEmpty, !["my", "the", "an", "a"].contains(query) else { return .none }
        let queryWords = query.split(separator: " ").map(String.init)
        if let alias = AppIndex.aliases[query], !alias.isEmpty, alias != query {
            // Aliases resolve through the normal exact-match path.
            return resolve(alias)
        }
        // A bundle id names the app exactly ("--front com.apple.Safari").
        for app in apps where app.bundleId.lowercased() == query {
            return .found(app)
        }
        var exact: [AppRef] = []
        // "text edit" is TextEdit and "dark line" is Darkline: speech puts
        // the spaces where it likes.
        let joinedQuery = AppIndex.joined(query)
        var joined: [AppRef] = []
        var partial: [AppRef] = []
        for app in apps {
            let nameWords = app.name.lowercased().split(separator: " ").map(String.init)
            if nameWords == queryWords {
                exact.append(app)
            } else if !joinedQuery.isEmpty, AppIndex.joined(app.name) == joinedQuery {
                joined.append(app)
            } else if queryWords.count == 1, let queryWord = queryWords.first, queryWord.count >= 3 {
                for nameWord in nameWords where nameWord.count >= 3 {
                    // "maps" finds Map, but "appearance" is not the App Store.
                    if nameWord.hasPrefix(queryWord)
                        || (queryWord.hasPrefix(nameWord) && queryWord.count - nameWord.count <= 2) {
                        partial.append(app)
                        break
                    }
                }
            } else if queryWords.count > 1, nameWords.count >= queryWords.count {
                // Every query word must be a prefix of some name word.
                var matched = true
                for queryWord in queryWords {
                    var any = false
                    for nameWord in nameWords where nameWord.count >= 3 && nameWord.hasPrefix(queryWord) {
                        any = true
                        break
                    }
                    if !any { matched = false; break }
                }
                if matched { partial.append(app) }
            }
        }
        let best = [exact, joined, partial].first { !$0.isEmpty } ?? []
        switch best.count {
        case 0: return .none
        case 1: return .found(best[0])
        default: return .ambiguous(best)
        }
    }

    private static func withoutArticle(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespaces).lowercased()
        for prefix in ["my ", "the ", "an ", "a "] where name.hasPrefix(prefix) {
            name = String(name.dropFirst(prefix.count))
        }
        return name.trimmingCharacters(in: .whitespaces)
    }

    /// Letters and digits only: "What's App" and "WhatsApp" are one name.
    static func joined(_ name: String) -> String {
        String(name.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// The app with exactly this name or alias, give or take the spaces.
    /// Unlike `resolve`, the start of a name is not enough.
    func named(_ raw: String) -> AppRef? {
        let query = raw.trimmingCharacters(in: .whitespaces).lowercased()
        let key = AppIndex.joined(AppIndex.aliases[query] ?? query)
        guard key.count >= 3 else { return nil }
        let hits = apps.filter { AppIndex.joined($0.name) == key }
        return hits.count == 1 ? hits[0] : nil
    }

    /// `resolve` for an app that is to be quit. Every word has to be one of its
    /// name: "close Outlook" is about Microsoft Outlook and "quit iTerm" about
    /// iTerm2, but "close the message" is not about Messages.
    func resolveToQuit(_ raw: String) -> AppRef? {
        guard let app = resolve(raw).singleApp else { return nil }
        let said = AppIndex.withoutArticle(raw)
        if named(said) == app { return app }
        let own = words(app.name).flatMap { [$0, $0.trimmingCharacters(in: .decimalDigits)] }
        return Set(words(said)).isSubset(of: own) ? app : nil
    }

    /// `resolve` for a name that was said: when nothing has the name, the one
    /// app that sounds closest ("calculater"). Only for opening, which does
    /// no harm when it is wrong.
    func resolveHeard(_ raw: String) -> AppResolution {
        let name = withoutPoliteEnding(raw)
        var resolution = resolve(name)
        for suffix in [" app", " application"] where resolution == .none && name.lowercased().hasSuffix(suffix) {
            resolution = resolve(String(name.dropLast(suffix.count)))
        }
        guard resolution == .none else { return resolution }
        let key = AppIndex.joined(name)
        guard key.count >= 5 else { return .none }
        let allowed = key.count >= 8 ? 2 : 1
        let near = apps.compactMap { app -> (app: AppRef, distance: Int)? in
            let other = AppIndex.joined(app.name)
            guard other.count >= 5 else { return nil }
            let distance = editDistance(key, other)
            return distance <= allowed ? (app, distance) : nil
        }
        guard let best = near.map(\.distance).min() else { return .none }
        let closest = near.filter { $0.distance == best }
        return closest.count == 1 ? .found(closest[0].app) : .none
    }

    /// Names to expect in speech, the most likely first: installed by the
    /// user, then the ones that come with macOS.
    public func spokenNames(limit: Int) -> [String] {
        let system = apps.filter { $0.url?.hasPrefix("/System/Applications/") == true }
        let own = apps.filter { app in
            guard let url = app.url else { return false }
            return !url.hasPrefix("/System/") && AppIndex.defaultScanDirs.contains {
                url.hasPrefix($0.path + "/")
            }
        }
        // Utilities people rarely open must not push out Notes and Mail.
        let common = system.filter { !$0.url!.contains("/Utilities/") }
        let rest = system.filter { $0.url!.contains("/Utilities/") }
        let reserved = min(common.count, limit / 2)
        var seen = Set<String>()
        return (Array(own.prefix(limit - reserved)) + common + rest).map(\.name)
            .filter { seen.insert($0).inserted }.prefix(limit).map { $0 }
    }

    /// Resolve by bundle id (frontmost-app keymap lookup).
    public func app(bundleId: String) -> AppRef? {
        apps.first { $0.bundleId == bundleId }
    }
}