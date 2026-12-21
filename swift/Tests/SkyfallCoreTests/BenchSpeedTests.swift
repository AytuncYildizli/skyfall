import Foundation
import Testing
@testable import SkyfallCore

@Suite struct BenchSpeedTests {
    @Test func searchHitNeedsTheResultsPageForTheQuery() {
        #expect(searchResultsURLHit("https://www.google.com/search?q=pizza"))
        #expect(!searchResultsURLHit("https://www.google.com/search?q=pasta"))
        #expect(!searchResultsURLHit("https://www.google.com/"))
        #expect(!searchResultsURLHit("https://example.com/search?q=pizza"))
    }

    @Test func resultPathsNeverContainTheLocalPrefix() {
        let root = URL(fileURLWithPath: "/work/repo")
        #expect(repoRelative(URL(fileURLWithPath: "/work/repo/bench/a.txt"), root: root) == "bench/a.txt")
        #expect(repoRelative(URL(fileURLWithPath: "/elsewhere/b.png"), root: root) == "b.png")
    }
}
