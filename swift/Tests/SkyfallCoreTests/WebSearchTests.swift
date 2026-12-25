import Testing
@testable import SkyfallCore

@Suite struct WebSearchTests {
    private func url(_ text: String) -> String? {
        guard case .single(.openURL(let url, _))? = parseRequest(text) else { return nil }
        return url
    }
    private func browser(_ text: String) -> String? {
        guard case .single(.openURL(_, let browser))? = parseRequest(text) else { return nil }
        return browser
    }

    @Test func turkishSearchesOpenGoogle() {
        #expect(url("çok iyi bir sıcak şarap tarifi ara") == "https://www.google.com/search?q=%C3%A7ok%20iyi%20bir%20s%C4%B1cak%20%C5%9Farap%20tarifi")
        #expect(url("sıcak şarap tarifi ara")?.hasPrefix("https://www.google.com/search?q=") == true)
        #expect(url("sıcak şarap tarifi arar mısın") == url("sıcak şarap tarifi ara"))
        #expect(url("Sıcak şarap tarifi ara.") == url("sıcak şarap tarifi ara"))
    }

    @Test func turkishSearchesNameTheBrowserOrSite() {
        #expect(url("Safari'de sıcak şarap tarifi ara") == url("sıcak şarap tarifi ara"))
        #expect(browser("Safari'de sıcak şarap tarifi ara") == "safari")
        #expect(browser("Safari’de sıcak şarap tarifi ara") == "safari")
        #expect(browser("Chrome'da hava durumu ara") == "chrome")
        #expect(browser("Google'da hava durumu ara") == nil)
        #expect(url("YouTube'da kedi videoları ara") == "https://www.youtube.com/results?search_query=kedi%20videolar%C4%B1")
    }

    @Test func englishSearchesOpenResults() {
        #expect(url("google mulled wine recipe") == "https://www.google.com/search?q=mulled%20wine%20recipe")
        #expect(url("search mulled wine in Safari") == "https://www.google.com/search?q=mulled%20wine")
        #expect(browser("search mulled wine in Safari") == "safari")
        #expect(browser("search for mulled wine in Chrome") == "chrome")
        #expect(url("search youtube for cats")?.contains("youtube.com/results") == true)
    }

    @Test func otherRequestsAreNotSearches() {
        #expect(parseWebSearch("search for pizza") == nil)
        #expect(parseWebSearch("open google chrome") == nil)
        #expect(parseWebSearch("google chrome") == nil)
        #expect(parseWebSearch("ara") == nil)
        #expect(parseWebSearch("Slack'i aç") == nil)
        #expect(parseRequest("scroll down") == .single(.scroll(.down, amount: 1)))
    }
}
