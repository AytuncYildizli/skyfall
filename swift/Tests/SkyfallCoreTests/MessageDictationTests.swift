import Testing
@testable import SkyfallCore

@Suite struct MessageDictationTests {
    @Test("A request that opens a chat to send a message waits for the message")
    func opensChat() {
        // 26 Dec 2026 19:40: "Send message to Alp." clicked Alp IŞIK, then
        // the spoken message was never typed.
        for request in ["Send message to Alp.", "Send a message to Gizem", "Alp'e mesaj gönder", "Send message to Ayşe"] {
            #expect(opensChatForMessage(request), "\(request)")
        }
        for request in [
            "Send a message say where are you", "Send a message to Alp saying hello",
            "Alp'e merhaba diye mesaj at", "Open WhatsApp.", "press send",
        ] {
            #expect(!opensChatForMessage(request), "\(request)")
        }
    }

    @Test("The next plain utterance is the message; a command is not")
    func dictation() {
        #expect(messageDictation("inanıyorum 500e taşıyacağıma") == .type("inanıyorum 500e taşıyacağıma"))
        #expect(messageDictation("where are you") == .type("where are you"))
        #expect(messageDictation("yaz merhaba") == .type("merhaba"))
        #expect(messageDictation("write hello.") == .type("hello."))
        for command in ["press send", "gönder", "send it", "stop", "open Safari", "Send message to Ayşe."] {
            #expect(messageDictation(command) == .command, "\(command)")
        }
    }

    @Test("Turkish 'yaz' names the text to type")
    func turkishYaz() {
        #expect(typingPayload("yaz inanıyorum 500e taşıyacağıma") == "inanıyorum 500e taşıyacağıma")
        #expect(typingPayload("write hello") == "hello")
    }
}
