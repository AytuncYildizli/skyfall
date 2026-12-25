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
    text.replacingOccurrences(of: "\u{0307}", with: "")
        .replacingOccurrences(of: "\u{2019}", with: "'")
        .lowercased()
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
    let foldedQuery = foldAscii(query)
    for place in turkishSearchPlaces {
        let phrase = foldAscii(place.phrase)
        if foldedQuery.hasPrefix(phrase + " ") {
            browser = place.browser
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
    var youtube = false
    var query: String?
    if rest.hasPrefix("google ") {
        query = String(rest.dropFirst(7))
    } else if browser != nil {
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
    let template = youtube ? youtubeSearch : googleSearch
    return OpenURLRequest(url: String(format: template, searchQueryValue(q)), browser: browser)
}
