import Foundation
import Testing
@testable import SkyfallCore

@Suite struct WholeWordCorrectionTests {
    @Test("A correction changes whole words only", arguments: [
        ("Say no now, no.", ["no": "Notes"], "Say Notes now, Notes."),
        ("open Get Hub's page", ["get hub": "GitHub"], "open GitHub's page"),
        ("open get hubs", ["get hub": "GitHub"], "open get hubs"),
        ("forget hub", ["get hub": "GitHub"], "forget hub"),
        ("nono no", ["no": "no no"], "nono no no"),
        ("play café", ["caf": "x"], "play café"),
        ("open c++ docs", ["c++": "Swift"], "open Swift docs"),
        ("깃헙을 열어", ["깃헙": "GitHub"], "GitHub을 열어"),
        ("type no", ["no": "Notes"], "type no"),
    ])
    func wholeWords(text: String, words: [String: String], expected: String) {
        #expect(CustomWords.apply(text, user: words) == expected)
    }

    @Test("Correcting a request twice is the same as once")
    func twice() {
        let words = ["code": "Visual Studio Code", "github": "GitHub"]
        let once = CustomWords.apply("open code and github", user: words)
        #expect(once == "open Visual Studio Code and GitHub")
        #expect(CustomWords.apply(once, user: words) == once)
        #expect(CustomWords.apply("visual studio code or code", user: words) == "visual studio code or Visual Studio Code")
    }

    @Test("A correction may contain the signs that separate it")
    func separators() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("skyfall-words-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let words = ["arrow": "->", "same": "a = b", "get hub": "GitHub"]
        try CustomWords.save(words, directory: dir)
        #expect(CustomWords.load(directory: dir) == words)
        #expect(CustomWords.parse("get hub -> GitHub") == ["get hub": "GitHub"])
        #expect(CustomWords.parse("e=mc2 -> E=mc²") == ["e=mc2": "E=mc²"])
        #expect(CustomWords.parse("get hub=GitHub") == ["get hub": "GitHub"])
    }

    @Test("The built-in corrections still work")
    func builtIn() {
        #expect(CustomWords.apply("go to archive.org", user: [:]) == "go to arxiv.org")
        #expect(CustomWords.apply("open the internet archive at archive.org", user: [:])
            == "open the internet archive at archive.org")
    }
}
