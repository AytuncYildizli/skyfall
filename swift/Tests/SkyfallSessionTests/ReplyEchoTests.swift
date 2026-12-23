import Foundation
import Testing
@testable import SkyfallSession

@Suite struct ReplyEchoTests {
    private func echo(_ reply: String, ended: Double? = nil) -> ReplyEcho {
        var echo = ReplyEcho()
        echo.started(reply, atMs: 1000)
        if let ended { echo.ended(atMs: ended) }
        return echo
    }

    @Test("Its own words are dropped, also misheard ones", arguments: [
        "Done, opened Safari.", "opened Safari", "Done.",
    ])
    func ownWords(heard: String) {
        #expect(echo("Done — opened Safari").judge(heard, speechBeganMs: 1200) == .echo)
    }

    @Test("A long reply that was partly misheard is still the reply")
    func misheard() {
        let reply = echo("The page is about the history of the Polish railway")
        #expect(reply.judge("the page is about a history of polish railway", speechBeganMs: 1200) == .echo)
    }

    @Test("The user talking over a reply counts", arguments: [
        "Stop.", "Yes.", "Open Notes", "Click the second one please",
    ])
    func user(heard: String) {
        #expect(echo("Done — opened Safari").judge(heard, speechBeganMs: 1200) == .user)
    }

    @Test("A stop at the end of the echo still stops")
    func stopOverEcho() {
        #expect(echo("The page is about trains").judge("the page is about stop", speechBeganMs: 1200) == .stopOverEcho)
    }

    @Test("The same words count when no reply was playing")
    func afterwards() {
        let reply = echo("Done — opened Safari", ended: 2000)
        #expect(reply.judge("opened Safari", speechBeganMs: 2200) == .echo)
        #expect(reply.judge("opened Safari", speechBeganMs: 2400) == .user)
        #expect(reply.judge("opened Safari", speechBeganMs: 900) == .user)
        #expect(ReplyEcho().judge("opened Safari", speechBeganMs: 900) == .user)
    }
}
