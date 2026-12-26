import Foundation

// ---------------------------------------------------------------------------
// WebSearch: spoken web searches become a Google or YouTube results URL.
//
// Turkish puts the verb last ("Safari'de sıcak şarap tarifi ara"), so the
// site-search grammar in URLs.swift, which expects "search … on youtube",
// never saw it and the request fell to the planner, which clicked Safari's
// search field and gave up. These phrases open the results page directly.
// ---------------------------------------------------------------------------

private let googleSearch = "https://www.google.com/search?q=%@"
private let youtubeSearch = "https://www.youtube.com/results?search_query=%@"

/// Browsers a search can name; the value is the name the app index resolves.
private let searchBrowsers: [String: String] = [
    "safari": "safari", "chrome": "chrome", "google chrome": "chrome", "arc": "arc",
    "firefox": "firefox", "brave": "brave", "edge": "edge",
]

/// What a request opens before it searches, in folded text: "safari ac ve …",
/// "chrome'u acip …", "open safari and …". It may be words of the query.
private func appOpenedFirst(_ folded: String) -> (app: String, length: Int)? {
    if let match = folded.prefixMatch(of: #/(.+?) (?:acip|ac(?=,| ve | sonra ))(?:,| ve)?(?: sonra)? /#) {
        return (String(match.1), match.0.count)
    }
    return folded.prefixMatch(of: #/(?:open|launch|start) (.+?)(?:,? and(?: then)?|,? then|,) /#)
        .map { (String($0.1), $0.0.count) }
}

/// Where the web is searched: "safari", "safari'yi" and "chrome'u" are browsers,
/// YouTube has its own search.
private func searchPlace(_ app: String) -> (browser: String?, youtube: Bool)? {
    for name in AppIndex.turkishStemCandidates(app) {
        if let browser = searchBrowsers[name] { return (browser, false) }
        if name == "google" || name == "youtube" { return (nil, name == "youtube") }
    }
    return nil
}

/// "Notlar'ı aç ve … ara" searches in Notes, not on the web.
private func isOtherApp(_ name: String) -> Bool {
    AppIndex.turkishStemCandidates(name).contains { AppIndex.shared.named($0) != nil }
}

/// Turkish locative phrases (folded) that open a search, and where.
private let turkishSearchPlaces: [(phrase: String, browser: String?, youtube: Bool)] = [
    ("safari'de", "safari", false), ("safaride", "safari", false), ("safari de", "safari", false),
    ("chrome'da", "chrome", false), ("chromeda", "chrome", false), ("chrome da", "chrome", false),
    ("google chrome'da", "chrome", false),
    ("google'da", nil, false), ("googleda", nil, false), ("google da", nil, false),
    ("internette", nil, false), ("webde", nil, false), ("web'de", nil, false),
    ("youtube'da", nil, true), ("youtubeda", nil, true), ("youtube da", nil, true),
]

/// Turkish search verbs at the end, longest first.
private let turkishSearchEndings = [
    " arar misin", " arar mısın", " arayabilir misin", " arasana", " ara lutfen", " ara lütfen", " ara",
    " bulur musun", " bul",
]

private func foldSearch(_ text: String) -> String {
    lowercase(text)
        .replacingOccurrences(of: "\u{2019}", with: "'")
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .trimmingCharacters(in: CharacterSet(charactersIn: ".?!,"))
}

private func searchQueryValue(_ words: String) -> String {
    let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+="))
    return words.addingPercentEncoding(withAllowedCharacters: allowed) ?? words
}

/// "google'da" folded loses nothing, but "ş" stays; compare on folded text.
private func foldAscii(_ text: String) -> String {
    text.replacingOccurrences(of: "ı", with: "i").replacingOccurrences(of: "ş", with: "s")
        .replacingOccurrences(of: "ğ", with: "g").replacingOccurrences(of: "ç", with: "c")
        .replacingOccurrences(of: "ö", with: "o").replacingOccurrences(of: "ü", with: "u")
}

/// A spoken web search as the results URL to open, or nil.
public func parseWebSearch(_ text: String) -> OpenURLRequest? {
    let lowered = foldSearch(text)
    guard !lowered.isEmpty else { return nil }
    if let turkish = parseTurkishSearch(lowered) { return turkish }
    return parseEnglishSearch(lowered)
}

private func parseTurkishSearch(_ lowered: String) -> OpenURLRequest? {
    let folded = foldAscii(lowered)
    var body: String? = nil
    for ending in turkishSearchEndings.map(foldAscii) where folded.hasSuffix(ending) {
        body = String(lowered.dropLast(ending.count)).trimmingCharacters(in: .whitespaces)
        break
    }
    guard var query = body, !query.isEmpty else { return nil }
    var browser: String?
    var youtube = false
    if let opened = appOpenedFirst(foldAscii(query)) {
        if let place = searchPlace(opened.app) {
            (browser, youtube) = place
            query = String(query.dropFirst(opened.length))
        } else if isOtherApp(opened.app) {
            return nil
        }
    }
    let foldedQuery = foldAscii(query)
    for place in turkishSearchPlaces {
        let phrase = foldAscii(place.phrase)
        if foldedQuery.hasPrefix(phrase + " ") {
            browser = place.browser ?? browser
            youtube = place.youtube
            query = String(query.dropFirst(phrase.count)).trimmingCharacters(in: .whitespaces)
            break
        }
    }
    // "internette … ara" can also trail: "… internette ara".
    for prefix in ["bana ", "lutfen "] where foldAscii(query).hasPrefix(prefix) {
        query = String(query.dropFirst(prefix.count))
    }
    guard !query.isEmpty, query.split(separator: " ").count <= 14 else { return nil }
    let template = youtube ? youtubeSearch : googleSearch
    return OpenURLRequest(url: String(format: template, searchQueryValue(query)), browser: browser)
}

private func parseEnglishSearch(_ lowered: String) -> OpenURLRequest? {
    var rest = lowered
    var browser: String?
    var youtube = false
    let opened = appOpenedFirst(lowered)
    if let opened {
        guard let place = searchPlace(opened.app) else { return nil }
        (browser, youtube) = place
        rest = String(rest.dropFirst(opened.length))
    }
    // "search for cats in safari", "google cats in chrome"
    for marker in [" in ", " on ", " using "] {
        if let range = rest.range(of: marker, options: .backwards) {
            let tail = String(rest[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if let name = searchBrowsers[tail] {
                browser = name
                rest = String(rest[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                break
            }
        }
    }
    var query: String?
    if rest.hasPrefix("google ") {
        query = String(rest.dropFirst(7))
    } else if browser != nil || opened != nil {
        for prefix in ["search for ", "search ", "look up "] where rest.hasPrefix(prefix) {
            query = String(rest.dropFirst(prefix.count))
            break
        }
    } else {
        // "search youtube for cats", "search for cats on youtube"
        for prefix in ["search youtube for ", "search on youtube for "] where rest.hasPrefix(prefix) {
            query = String(rest.dropFirst(prefix.count))
            youtube = true
        }
        if query == nil, rest.hasPrefix("search ") || rest.hasPrefix("look up ") {
            for suffix in [" on youtube", " in youtube"] where rest.hasSuffix(suffix) {
                let start = rest.hasPrefix("search for ") ? 11 : (rest.hasPrefix("search ") ? 7 : 8)
                query = String(rest.dropFirst(start).dropLast(suffix.count))
                youtube = true
            }
        }
    }
    guard var q = query?.trimmingCharacters(in: .whitespaces), !q.isEmpty else { return nil }
    if q.hasPrefix("for ") { q = String(q.dropFirst(4)) }
    // "google chrome" / "google docs" name apps or sites, not searches.
    if rest.hasPrefix("google "), ["chrome", "docs", "drive", "maps", "mail", "translate", "calendar", "meet", "photos"].contains(q) {
        return nil
    }
    guard !q.isEmpty else { return nil }
    // "... and click the first result" is a step of its own, not a query.
    if opened != nil, goalParts(q, payload: nil).dropFirst().contains(where: { SELECTION_VERBS.contains(words($0).first ?? "") }) {
        return nil
    }
    let template = youtube ? youtubeSearch : googleSearch
    return OpenURLRequest(url: String(format: template, searchQueryValue(q)), browser: browser)
}
