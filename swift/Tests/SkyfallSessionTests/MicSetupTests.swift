import Testing
@testable import SkyfallSession

@Suite struct MicSetupTests {
    @Test("Echo cancellation never listens to another microphone than the chosen one")
    func echoAndDevice() {
        func setup(_ wanted: UInt32?, echo: Bool) -> MicSource.Setup {
            MicSource.Setup(wanted: wanted, systemDefault: 1, cancelsEcho: echo)
        }
        // Following the system.
        #expect(setup(nil, echo: true).cancelsEcho)
        #expect(setup(nil, echo: true).device == nil)
        // The chosen one is the system's.
        #expect(setup(1, echo: true).cancelsEcho)
        #expect(setup(1, echo: true).device == nil)
        #expect(setup(1, echo: false).device == 1)
        // Another one.
        #expect(!setup(2, echo: true).cancelsEcho)
        #expect(setup(2, echo: true).device == 2)
    }
}
