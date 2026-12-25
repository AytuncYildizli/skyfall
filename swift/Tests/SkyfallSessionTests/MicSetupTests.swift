import Foundation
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

/// Turning the microphone off has to hold while it is still being started.
@Suite struct MicStartTests {
    private final class FakeMicrophone: Microphone, @unchecked Sendable {
        var onChunk: (([Float], Double) -> Void)?
        var onStart: (() -> Void)?
        var onStop: (() -> Void)?
        private(set) var starts = 0
        private(set) var isOn = false

        func start() {
            starts += 1
            isOn = true
            onStart?()
        }

        func stop() {
            onStop?()
            isOn = false
        }
    }

    private func makeSession(_ microphone: FakeMicrophone) -> RealSession {
        let session = RealSession(micEnabled: true)
        session.microphoneProvider = { microphone }
        session.voiceLoadProvider = { true }
        return session
    }

    @Test("The microphone listens until it is turned off")
    func onAndOff() async {
        let microphone = FakeMicrophone()
        let session = makeSession(microphone)
        await session.beginListening()
        #expect(microphone.isOn)
        session.setMicEnabled(false)
        #expect(!microphone.isOn)
    }

    @Test("Turned off while the voice model loads, the microphone never starts")
    func offWhileLoading() async {
        let microphone = FakeMicrophone()
        let session = makeSession(microphone)
        session.voiceLoadProvider = { [unowned session] in
            session.setMicEnabled(false)
            return true
        }
        await session.beginListening()
        #expect(microphone.starts == 0)
    }

    @Test("Turned off while it starts, the microphone does not stay on")
    func offWhileStarting() async {
        let microphone = FakeMicrophone()
        let session = makeSession(microphone)
        microphone.onStart = { [unowned session] in session.setMicEnabled(false) }
        await session.beginListening()
        #expect(microphone.starts == 1)
        #expect(!microphone.isOn)
    }

    @Test("Turned on again while that start is undone, the microphone listens")
    func onAgainWhileStopping() async throws {
        let microphone = FakeMicrophone()
        let session = makeSession(microphone)
        microphone.onStart = { [unowned session] in
            if microphone.starts == 1 { session.setMicEnabled(false) }
        }
        microphone.onStop = { [unowned session] in
            guard microphone.starts == 1 else { return }
            session.setMicEnabled(true)
            // Until that start has found this one still going on.
            usleep(100_000)
        }
        session.setMicEnabled(true)
        for _ in 0..<200 where microphone.starts < 2 { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(microphone.starts == 2)
        #expect(microphone.isOn)
        microphone.onStop = nil
        session.setMicEnabled(false)
    }
}
