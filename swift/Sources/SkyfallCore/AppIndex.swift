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
        // Turkish spoken app names
        "slaki": "slack",
        "sleki": "slack",
        "slek": "slack",
        "smaki": "slack",
        "smacke": "slack",
        "smacky": "slack",
        "vatsabı": "whatsapp",
        "vatsabi": "whatsapp",
        "krom": "google chrome",
        "kromu": "google chrome",
        "körsır": "cursor",
        "korsir": "cursor",
        "kursor": "cursor",
        "fayndır": "finder",
        "fayndir": "finder",
        "spotifay": "spotify",
        "diskord": "discord",
        "noşın": "notion",
        "nosin": "notion",
        "klod": "claude",
        "klodu": "claude",
        "çetgipiti": "chatgpt",
        "cetgipiti": "chatgpt",
        "zumu": "zoom",
        "zum": "zoom",
        "önizleme": "preview",
        "onizleme": "preview",
        "ekran görüntüsü": "screenshot",
        "ekran goruntusu": "screenshot",
        "etkinlik monitörü": "activity monitor",
        "etkinlik monitoru": "activity monitor",
        "ayarlar": "system settings",
        "sistem ayarları": "system settings",
        "sistem ayarlari": "system settings",
        "notlar": "notes",
        "mesajlar": "messages",
        "hesap makinesi": "calculator",
        "takvim": "calendar",
        "posta": "mail",
        "müzik": "music",
        "muzik": "music",
        "harita": "maps",
        "haritalar": "maps",
        "fotoğraflar": "photos",
        "fotograflar": "photos",
        "anımsatıcılar": "reminders",
        "animsatıcılar": "reminders",
        "animsaticilar": "reminders",
        "dosyalar": "finder",
        "tarayıcı": "safari",
        "tarayici": "safari",
        "vatsap": "whatsapp",
        "vatsapı": "whatsapp",
        "vatsapi": "whatsapp",
        "whatsap": "whatsapp",
        "what's up": "whatsapp",
        "whats up": "whatsapp",
    ]

    /// High-frequency apps prioritized in speech recognition prompts when installed.
    private static let priorityPromptNames: [String] = [
        "WhatsApp", "Safari", "Google Chrome", "Slack", "Telegram", "Discord",
        "Spotify", "Cursor", "Visual Studio Code", "Terminal", "iTerm", "Ghostty",
        "Notes", "Mail", "Messages", "Calendar", "System Settings", "Calculator",
        "Finder", "Notion", "Linear", "Figma", "Arc", "Claude", "ChatGPT",
    ]

    /// Raised when a scan finds other apps than before: 3 finds hidden ones.
    private static let cacheVersion = 3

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
                // Not `.skipsHiddenFiles`: macOS 27 marks /Applications/Safari.app,
                // a link into the system, as hidden.
                guard let entries = try? FileManager.default.contentsOfDirectory(
                    at: dir, includingPropertiesForKeys: [.isDirectoryKey]
                ) else {
                    continue
                }
                for entry in entries where !entry.lastPathComponent.hasPrefix(".") {
                    if entry.pathExtension == "app" {
                        guard let app = AppIndex.readAppBundle(entry) else { continue }
                        if byBundle[app.bundleId] == nil { byBundle[app.bundleId] = app }
                    } else if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                        // Scan 1 level deep for .localized wrappers (e.g. /Applications/WhatsApp.localized/WhatsApp.app)
                        // and vendor subfolders (e.g. /Applications/Adobe Photoshop 2027/Adobe Photoshop 2027.app).
                        guard let nested = try? FileManager.default.contentsOfDirectory(
                            at: entry, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
                        ) else { continue }
                        for child in nested where child.pathExtension == "app" {
                            guard let app = AppIndex.readAppBundle(child) else { continue }
                            if byBundle[app.bundleId] == nil { byBundle[app.bundleId] = app }
                        }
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

    /// Strip invisible Unicode format/control scalars (such as LRM U+200E in WhatsApp's
    /// CFBundleDisplayName) and surrounding whitespace.
    public static func cleanDisplayName(_ raw: String) -> String {
        let scalars = raw.unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .format, .control: return false
            default: return true
            }
        }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func readAppBundle(_ url: URL) -> AppRef? {
        let plistURL = url.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        guard let bundleId = plist["CFBundleIdentifier"] as? String, !bundleId.isEmpty else { return nil }
        let candidates = [
            plist["CFBundleDisplayName"] as? String,
            plist["CFBundleName"] as? String,
            url.deletingPathExtension().lastPathComponent,
        ]
        let name = candidates.compactMap { $0.map(cleanDisplayName) }.first { !$0.isEmpty }
            ?? url.deletingPathExtension().lastPathComponent
        return AppRef(bundleId: bundleId, name: name, url: url.path)
    }

    /// The disk cache: a scan that survives the restart, so the first
    /// request after launch doesn't pay for a full directory walk.
    private static var cacheURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/Yondu/apps.json")
    }

    /// Load the cache when every scan directory's modification date still
    /// matches the one recorded at scan time; `nil` when stale or missing.
    private static func loadCached(dirs: [URL]) -> [AppRef]? {
        guard let text = try? String(contentsOf: cacheURL, encoding: .utf8),
              let json = JSON.parseOptional(text),
              json.get("version")?.intValue == Self.cacheVersion,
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
                  let rawName = entry.get("name")?.stringValue
            else { continue }
            let name = cleanDisplayName(rawName)
            guard !name.isEmpty else { continue }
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
        let text = JSON.stringify(.object([("version", .int(Self.cacheVersion)), ("dirs", .array(dirEntries)), ("apps", .array(appEntries))]))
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
        if ["appex", "xpc"].contains(bundleURL?.pathExtension ?? "") { return true }
        // Nested apps such as Slack Helper live inside another app bundle.
        let path = bundleURL?.path ?? ""
        return path.contains(".app/Contents/")
    }

    private static func runningApplications() -> [AppRef] {
        var result: [AppRef] = []
        var seen: Set<String> = []
        for application in NSWorkspace.shared.runningApplications {
            guard let bundleId = application.bundleIdentifier, !seen.contains(bundleId) else { continue }
            seen.insert(bundleId)
            if isHelper(application.bundleURL) { continue }
            let fallback = URL(fileURLWithPath: application.bundleURL?.path ?? "")
                .deletingPathExtension().lastPathComponent
            let rawName = application.localizedName ?? fallback
            let cleaned = cleanDisplayName(rawName)
            let name = cleaned.isEmpty ? cleanDisplayName(fallback) : cleaned
            guard !name.isEmpty else { continue }
            result.append(AppRef(bundleId: bundleId, name: name, url: application.bundleURL?.path))
        }
        return result
    }

    /// Resolve a spoken app name or bundle id: exact match on name or bundle
    /// id, then word-prefix match ("settings" -> System Settings, "map" ->
    /// Maps), then aliases.
    /// Turkish case suffixes commonly attached to app names in spoken/written Turkish:
    /// "WhatsApp'ı", "whatsappı", "Safari'yi", "safariyi", "Slack'i", "Chrome'u", "Ayarları".
    static func turkishStemCandidates(_ raw: String) -> [String] {
        let trimmed = raw
            .replacingOccurrences(of: "\u{0307}", with: "")
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var candidates = [trimmed]
        let lower = trimmed.lowercased()
        let apostropheSuffixes = [
            "'yı", "'yi", "'yu", "'yü", "'ya", "'ye",
            "'nı", "'ni", "'nu", "'nü", "'nın", "'nin", "'nun", "'nün",
            "'dan", "'den", "'tan", "'ten", "'da", "'de", "'ta", "'te",
            "'ın", "'in", "'un", "'ün",
            "'ı", "'i", "'u", "'ü", "'a", "'e",
        ]
        for suffix in apostropheSuffixes where lower.hasSuffix(suffix) {
            let stem = String(trimmed.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            if !stem.isEmpty, !candidates.contains(stem) { candidates.append(stem) }
        }
        // Non-apostrophe spoken forms ("whatsappı", "safariyi", "slacki", "ayarları", "notları", "hesap makinesini").
        let attachedSuffixes = [
            "yı", "yi", "yu", "yü", "nı", "ni", "nu", "nü",
            "ya", "ye", "ı", "i", "u", "ü", "a", "e",
        ]
        for suffix in attachedSuffixes where lower.hasSuffix(suffix) {
            let stem = String(trimmed.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            if stem.count >= 2, !candidates.contains(stem) { candidates.append(stem) }
        }
        return candidates
    }

    public func resolve(_ raw: String) -> AppResolution {
        let direct = resolveExactOrPartial(raw)
        if case .found = direct { return direct }
        // "slacki" is a prefix-extension of both Slack and Slack Helper.
        // The Turkish stem "slack" is the exact app name, so prefer that.
        for stem in AppIndex.turkishStemCandidates(raw).dropFirst() {
            let hit = resolveExactOrPartial(stem)
            if case .found = hit { return hit }
        }
        if direct != .none { return direct }
        return .none
    }

    private func resolveExactOrPartial(_ raw: String) -> AppResolution {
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
        default:
            // Two installed apps can share a display name, such as ChatGPT
            // and ChatGPT Classic. Prefer the bundle whose file name is the query.
            let named = best.filter { app in
                guard let url = app.url else { return false }
                let file = URL(fileURLWithPath: url).deletingPathExtension().lastPathComponent.lowercased()
                return file == query || file == joinedQuery
            }
            if named.count == 1 { return .found(named[0]) }
            return .ambiguous(best)
        }
    }

    private static func withoutArticle(_ raw: String) -> String {
        var name = raw
            .replacingOccurrences(of: "\u{0307}", with: "")
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .trimmingCharacters(in: .whitespaces)
            .lowercased()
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
        let own = words(app.name).flatMap { [$0, $0.trimmingCharacters(in: .decimalDigits)] }
        for candidate in AppIndex.turkishStemCandidates(raw) {
            let said = AppIndex.withoutArticle(candidate)
            if named(said) == app { return app }
            if !words(said).isEmpty, Set(words(said)).isSubset(of: own) { return app }
        }
        return nil
    }

    /// `resolve` for a name that was said: when nothing has the name, the one
    /// app that sounds closest ("calculater"). Only for opening, which does
    /// no harm when it is wrong.
    func resolveHeard(_ raw: String) -> AppResolution {
        let name = withoutPoliteEnding(raw)
        var resolution = resolve(name)
        for suffix in [" app", " application", " uygulaması", " uygulamasi", " uygulamasını", " uygulamasini"]
        where resolution == .none && name.lowercased().hasSuffix(suffix) {
            resolution = resolve(String(name.dropLast(suffix.count)))
        }
        guard resolution == .none else { return resolution }
        for candidate in AppIndex.turkishStemCandidates(name) {
            let key = AppIndex.joined(candidate)
            guard key.count >= 5 else { continue }
            let allowed = key.count >= 8 ? 2 : 1
            let near = apps.compactMap { app -> (app: AppRef, distance: Int)? in
                let other = AppIndex.joined(app.name)
                guard other.count >= 5 else { return nil }
                let distance = editDistance(key, other)
                return distance <= allowed ? (app, distance) : nil
            }
            guard let best = near.map(\.distance).min() else { continue }
            let closest = near.filter { $0.distance == best }
            if closest.count == 1 { return .found(closest[0].app) }
        }
        return .none
    }

    /// Names to expect in speech, the most likely first: high-frequency apps
    /// installed on this Mac, then user-installed apps, then macOS apps.
    public func spokenNames(limit: Int) -> [String] {
        let prioritySet = Set(AppIndex.priorityPromptNames.map { AppIndex.joined($0) })
        let prioritized = AppIndex.priorityPromptNames.compactMap { target -> AppRef? in
            let key = AppIndex.joined(target)
            return apps.first { AppIndex.joined($0.name) == key }
        }
        let system = apps.filter { $0.url?.hasPrefix("/System/Applications/") == true }
        let own = apps.filter { app in
            guard !prioritySet.contains(AppIndex.joined(app.name)),
                  let url = app.url
            else { return false }
            return !url.hasPrefix("/System/") && AppIndex.defaultScanDirs.contains {
                url.hasPrefix($0.path + "/")
            }
        }
        // Utilities people rarely open must not push out Notes and Mail.
        let common = system.filter { !$0.url!.contains("/Utilities/") }
        let rest = system.filter { $0.url!.contains("/Utilities/") }
        let reserved = min(common.count, max(0, (limit - prioritized.count) / 2))
        let ownBudget = max(0, limit - prioritized.count - reserved)
        var seen = Set<String>()
        return (prioritized + Array(own.prefix(ownBudget)) + common + Array(own.dropFirst(ownBudget)) + rest)
            .map { AppIndex.cleanDisplayName($0.name) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .prefix(limit)
            .map { $0 }
    }

    /// Resolve by bundle id (frontmost-app keymap lookup).
    public func app(bundleId: String) -> AppRef? {
        apps.first { $0.bundleId == bundleId }
    }
}