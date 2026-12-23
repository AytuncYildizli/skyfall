import Testing
@testable import SkyfallCore

@Suite struct WakePhraseTests {
    @Test("The request follows the phrase, however it was written", arguments: [
        ("Hey Skyfall, open Safari.", "open Safari."), ("hey skyfall click the share button", "click the share button"),
        ("Okay, Skyfall. Scroll down.", "Scroll down."), ("Um, hey Skyfall, type Dear John,", "type Dear John,"),
        ("Hey Sky Fall, what time is it?", "what time is it?"), ("Hey Skifal, open Notes", "open Notes"),
        ("Okay spy fall, scroll down.", "scroll down."), ("Hey Sky Paul open Mail", "open Mail"),
        ("They Skyfall, open Mail", "open Mail"), ("A Skyfall, 7 plus 2", "7 plus 2"),
        ("Hey Skyfall.", ""), ("Hey Skyfall!", ""),
    ])
    func heard(text: String, rest: String) {
        #expect(afterWakePhrase(text) == rest)
    }

    @Test("Talk is not a call", arguments: [
        "Open Safari.", "I watched Skyfall last night.", "Hey, stay calm, open the window.", "Hey Siri, call mom.",
        "The sky falls dark in winter.", "Hey, Scott, falling again?", "Hey Sky, call Mom.", "Hey guys, call me later.",
        "They say the sky is falling.", "Okay so I will open the door.", "Hey", "", "Okay.", "Hey small talk",
        "Skyfall, open Safari.",
    ])
    func talk(text: String) {
        #expect(afterWakePhrase(text) == nil)
    }

    @Test("The name alone counts only when that is on, and only at the start")
    func nameAlone() {
        #expect(afterWakePhrase("Skyfall, open Safari.", nameAlone: true) == "open Safari.")
        #expect(afterWakePhrase("Skifal, what time is it?", nameAlone: true) == "what time is it?")
        #expect(afterWakePhrase("I like Skyfall.", nameAlone: true) == nil)
        #expect(afterWakePhrase("Sky falls early", nameAlone: true) == nil)
    }
}
