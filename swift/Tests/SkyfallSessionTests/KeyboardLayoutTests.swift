import CoreGraphics
import Testing

@testable import SkyfallSession

struct KeyboardLayoutTests {
    @Test func namedKeysKeepFixedCodes() {
        #expect(KeyCodes.namedKeyCode(for: "return") == 36)
        #expect(KeyCodes.namedKeyCode(for: "escape") == 53)
        #expect(KeyCodes.namedKeyCode(for: "pageup") == 116)
        #expect(KeyCodes.namedKeyCode(for: "pagedown") == 121)
        #expect(KeyCodes.usKeyCode(for: "a") == 0)
        #expect(KeyCodes.keyCode(for: "return") == 36)
    }

    @Test func injectedLayoutOverridesUSLetters() {
        let layout = KeyboardLayout(read: { KeyboardLayout.Reading() })
        layout.replaceCache(["a": 12, "q": 0], id: "azerty")
        #expect(layout.keyCode(for: "a") == 12)
        #expect(layout.resolve("q") == 0)
        #expect(layout.currentLayoutID == "azerty")
    }
}
