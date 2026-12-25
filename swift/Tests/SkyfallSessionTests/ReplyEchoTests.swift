import Foundation
import Testing
@testable import SkyfallSession

@Suite struct ReplyEchoTests {
    private func echo(_ reply: String, ended: Double? = nil, aloud: Bool = false) -> ReplyEcho {
        var echo = ReplyEcho()
        echo.started(reply, atMs: 1000, aloud: aloud)
        if let ended { echo.ended(atMs: ended) }
        return echo
    }

    @Test("Its own words are dropped, also misheard ones", arguments: [
        "Done, opened Safari.", "opened Safari", "Done.",
    ])
    func ownWords(heard: String) {
        #expect(echo("Done — opened Safari").judge(heard, spoken: 1200...1200) == .echo)
    }

    @Test("A long reply that was partly misheard is still the reply")
    func misheard() {
        let reply = echo("The page is about the history of the Polish railway")
        #expect(reply.judge("the page is about a history of polish railway", spoken: 1200...1200) == .echo)
    }

    @Test("The user talking over a reply on headphones counts", arguments: [
        "Stop.", "Yes.", "Open Notes", "Click the second one please",
    ])
    func user(heard: String) {
        #expect(echo("Done — opened Safari").judge(heard, spoken: 1200...1200) == .user)
    }

    @Test("A stop at the end of the echo still stops")
    func stopOverEcho() {
        #expect(echo("The page is about trains").judge("the page is about stop", spoken: 1200...1200) == .stopOverEcho)
    }

    @Test("The same words count when no reply was playing")
    func afterwards() {
        let reply = echo("Done — opened Safari", ended: 2000)
        #expect(reply.judge("opened Safari", spoken: 2200...2200) == .echo)
        #expect(reply.judge("opened Safari", spoken: 2500...2500) == .user)
        #expect(reply.judge("opened Safari", spoken: 900...900) == .user)
        #expect(ReplyEcho().judge("opened Safari", spoken: 900...900) == .user)
    }

    @Test("Through speakers nothing but stop, yes and no is taken", arguments: [
        ("Open Notes", ReplyEcho.Heard.echo), ("Click the second one please", .echo), ("Notları aç", .echo),
        ("Stop.", .user), ("Dur.", .user), ("Yes.", .user), ("No", .user), ("Evet", .user), ("Hayır.", .user),
        ("the mails are stop", .stopOverEcho),
    ])
    func speakers(heard: String, verdict: ReplyEcho.Heard) {
        #expect(echo("You have three emails.", aloud: true).judge(heard, spoken: 1500...2500) == verdict)
    }

    @Test("A request after the reply, or mostly outside it, counts")
    func aroundReply() {
        let reply = echo("You have three emails.", ended: 3000, aloud: true)
        #expect(reply.judge("Open Notes", spoken: 3500...4300) == .user)
        #expect(reply.judge("Open Notes", spoken: 3300...4300) == .user)
        #expect(reply.judge("Open Notes", spoken: 2600...3600) == .echo)
        #expect(reply.judge("Open Notes", spoken: 100...1200) == .user)
    }

    @Test("A piece that is decoded after the next reply began is still known", arguments: [true, false])
    func decodedLate(aloud: Bool) {
        var echo = ReplyEcho()
        echo.started("You have three emails from GitHub.", atMs: 1000, aloud: aloud)
        echo.started("Done — opened Safari", atMs: 6000, aloud: aloud)
        #expect(echo.judge("three emails from GitHub", spoken: 2000...3500) == .echo)
        echo.ended(atMs: 8000)
        #expect(echo.judge("Done. Opened Safari.", spoken: 6500...7800) == .echo)
        #expect(echo.judge("three emails from GitHub", spoken: 9000...10000) == .user)
    }
}
