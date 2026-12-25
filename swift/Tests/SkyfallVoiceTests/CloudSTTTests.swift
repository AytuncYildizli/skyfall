import Foundation
import Testing
@testable import SkyfallCore
@testable import SkyfallVoice

@Suite struct CloudSTTTests {
    private func body(_ config: CloudSTTConfig) -> String {
        String(decoding: CloudSTTRequest.multipartBody(wav: Data("RIFFfake".utf8), config: config), as: UTF8.self)
    }

    @Test func openAIPresetBody() {
        let config = CloudSTTConfig(apiKey: "k", prompt: CloudSTTRequest.prompt(appNames: ["WhatsApp", "Chrome"]))
        let text = body(config)
        #expect(text.contains("name=\"file\"; filename=\"audio.wav\""))
        #expect(text.contains("Content-Type: audio/wav"))
        #expect(text.contains("RIFFfake"))
        #expect(text.contains("name=\"model\"\r\n\r\ngpt-4o-transcribe\r\n"))
        #expect(text.contains("name=\"response_format\"\r\n\r\njson\r\n"))
        #expect(!text.contains("name=\"language\""))
        #expect(text.contains("name=\"prompt\""))
        #expect(text.contains("WhatsApp, Chrome"))
        #expect(text.hasSuffix("--\(CloudSTTRequest.boundary)--\r\n"))
        #expect(CloudSTTPreset.openai.endpoint == "https://api.openai.com/v1/audio/transcriptions")
    }

    @Test func groqPresetAndExplicitLanguage() throws {
        let config = CloudSTTConfig(
            endpoint: CloudSTTPreset.groq.endpoint, model: CloudSTTPreset.groq.model, language: "tr", apiKey: "k"
        )
        let text = body(config)
        #expect(text.contains("name=\"model\"\r\n\r\nwhisper-large-v3-turbo\r\n"))
        #expect(text.contains("name=\"language\"\r\n\r\ntr\r\n"))
        #expect(!text.contains("name=\"prompt\""))
        let request = try CloudSTTRequest.make(wav: Data(), config: config)
        #expect(request.url?.absoluteString == "https://api.groq.com/openai/v1/audio/transcriptions")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "multipart/form-data; boundary=\(CloudSTTRequest.boundary)")
        #expect(CloudSTTPreset.matching(endpoint: CloudSTTPreset.groq.endpoint, model: CloudSTTPreset.groq.model) == .groq)
        #expect(CloudSTTPreset.matching(endpoint: "https://example.com/v1", model: "x") == nil)
    }

    @Test func missingKeyAndBadEndpoint() {
        #expect(throws: CloudSTTError.missingKey) {
            try CloudSTTRequest.make(wav: Data(), config: CloudSTTConfig(apiKey: ""))
        }
        #expect(throws: CloudSTTError.badEndpoint("not a url")) {
            try CloudSTTRequest.make(wav: Data(), config: CloudSTTConfig(endpoint: "not a url", apiKey: "k"))
        }
    }

    @Test func wavEncodingIs16kMonoPCM16() throws {
        let samples = [Float](repeating: 0.5, count: 1600)
        let data = WavFile(sampleRate: 16000, samples: samples).data()
        #expect(data.count == 44 + 3200)
        #expect(String(decoding: data[0..<4], as: UTF8.self) == "RIFF")
        #expect(String(decoding: data[8..<12], as: UTF8.self) == "WAVE")
        #expect(Array(data[22..<24]) == [1, 0]) // mono
        #expect(Array(data[24..<28]) == [0x80, 0x3E, 0, 0]) // 16000 Hz
        #expect(Array(data[34..<36]) == [16, 0]) // 16-bit
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cloudstt-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try WavFile(sampleRate: 16000, samples: samples).write(to: url)
        #expect(try Data(contentsOf: url) == data)
    }

    private func tone(ms: Int, amplitude: Float = 0.2) -> [Float] {
        (0..<(ms * 16)).map { amplitude * sin(Float($0) * 0.3) }
    }

    private func silence(ms: Int) -> [Float] {
        (0..<(ms * 16)).map { _ in Float.random(in: -0.001...0.001) }
    }

    @Test func silenceProducesNoUtterance() {
        var segmenter = UtteranceSegmenter()
        #expect(segmenter.accept(silence(ms: 3000)).isEmpty)
        #expect(segmenter.flush() == nil)
    }

    @Test func shortClickIsIgnored() {
        var segmenter = UtteranceSegmenter()
        var closed = segmenter.accept(silence(ms: 1000))
        closed += segmenter.accept(tone(ms: 60, amplitude: 0.6))
        closed += segmenter.accept(silence(ms: 1500))
        #expect(closed.isEmpty)
        #expect(segmenter.flush() == nil)
    }

    @Test func speechClosesAfterHangTime() {
        var segmenter = UtteranceSegmenter()
        var closed = segmenter.accept(silence(ms: 1000))
        closed += segmenter.accept(tone(ms: 800))
        #expect(segmenter.isSpeaking)
        closed += segmenter.accept(silence(ms: 400))
        #expect(closed.isEmpty) // 400 ms < 500 ms hang
        closed += segmenter.accept(silence(ms: 200))
        #expect(closed.count == 1)
        #expect(!segmenter.isSpeaking)
        // Lead-in (400 ms) + speech (800 ms) + hang (500 ms), at least the speech itself.
        #expect(closed[0].samples.count >= 800 * 16)
        #expect(closed[0].samples.count <= (400 + 800 + 600) * 16)
    }

    @Test func speechFromTheFirstSampleIsHeard() {
        var segmenter = UtteranceSegmenter()
        var closed = segmenter.accept(tone(ms: 800))
        closed += segmenter.accept(silence(ms: 600))
        #expect(closed.count == 1)
    }

    @Test func flushClosesSpeechInProgress() {
        var segmenter = UtteranceSegmenter()
        _ = segmenter.accept(silence(ms: 500))
        _ = segmenter.accept(tone(ms: 600))
        let last = segmenter.flush()
        #expect(last != nil)
        #expect(segmenter.flush() == nil)
    }

    @Test func parsesTranscriptAndMapsErrors() throws {
        #expect(try CloudSTTRequest.transcript(status: 200, body: Data(#"{"text":" WhatsApp'ı aç "}"#.utf8)) == "WhatsApp'ı aç")
        #expect(throws: CloudSTTError.unauthorized) {
            try CloudSTTRequest.transcript(status: 401, body: Data(#"{"error":{"message":"bad key"}}"#.utf8))
        }
        #expect(throws: CloudSTTError.rateLimited) {
            try CloudSTTRequest.transcript(status: 429, body: Data())
        }
        #expect(throws: CloudSTTError.server(503)) {
            try CloudSTTRequest.transcript(status: 503, body: Data())
        }
        #expect(throws: CloudSTTError.http(400, "bad model")) {
            try CloudSTTRequest.transcript(status: 400, body: Data(#"{"error":{"message":"bad model"}}"#.utf8))
        }
        #expect(throws: CloudSTTError.malformedResponse) {
            try CloudSTTRequest.transcript(status: 200, body: Data("not json".utf8))
        }
        #expect(CloudSTTRequest.mapTransportError(URLError(.timedOut)) == .timeout)
    }

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        var requests: [URLRequest] = []
        func add(_ request: URLRequest) { lock.lock(); requests.append(request); lock.unlock() }
    }

    @Test func engineSendsClosedUtteranceAndReportsTranscript() async throws {
        let recorder = Recorder()
        let engine = CloudSTTEngine(config: CloudSTTConfig(apiKey: "k")) { request in
            recorder.add(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/2", headerFields: nil)!
            return (Data(#"{"text":"Chrome'u aç"}"#.utf8), response)
        }
        let received = Recorder()
        engine.onTranscript = { text in received.add(URLRequest(url: URL(string: "https://x/\(text.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)")!)) }
        engine.accept(silence(ms: 800))
        engine.accept(tone(ms: 700))
        engine.accept(silence(ms: 600))
        await engine.flush()
        #expect(recorder.requests.count == 1)
        let sent = recorder.requests.first?.httpBody ?? Data()
        #expect(sent.range(of: Data("RIFF".utf8)) != nil)
        #expect(received.requests.count == 1)
    }

    @Test func engineReportsHTTPError() async throws {
        let engine = CloudSTTEngine(config: CloudSTTConfig(apiKey: "k")) { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (Data(), response)
        }
        do {
            _ = try await engine.transcribe(tone(ms: 500))
            Issue.record("expected 401")
        } catch let error as CloudSTTError {
            #expect(error == .unauthorized)
            #expect(error.description.contains("401"))
        }
    }

    private final class Attempts: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var count = 0
        let failures: Int
        let status: Int
        init(failures: Int, status: Int = 200) {
            self.failures = failures
            self.status = status
        }
        func next(_ request: URLRequest) throws -> (Data, URLResponse) {
            lock.lock()
            count += 1
            let n = count
            lock.unlock()
            if n <= failures { throw URLError(.networkConnectionLost) }
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/2", headerFields: nil)!
            return (Data(#"{"text":"merhaba"}"#.utf8), response)
        }
    }

    @Test func requestDoesNotAssumeHTTP3() throws {
        let request = try CloudSTTRequest.make(wav: Data("RIFF".utf8), config: CloudSTTConfig(apiKey: "k"))
        #expect(request.assumesHTTP3Capable == false)
    }

    @Test func connectionLostIsRetriedOnceAndSucceeds() async throws {
        let attempts = Attempts(failures: 1)
        let engine = CloudSTTEngine(config: CloudSTTConfig(apiKey: "k")) { try attempts.next($0) }
        let text = try await engine.transcribe(tone(ms: 500))
        #expect(text == "merhaba")
        #expect(attempts.count == 2)
    }

    @Test func connectionLostTwiceSurfacesNetworkError() async throws {
        let attempts = Attempts(failures: 5)
        let engine = CloudSTTEngine(config: CloudSTTConfig(apiKey: "k")) { try attempts.next($0) }
        do {
            _ = try await engine.transcribe(tone(ms: 500))
            Issue.record("expected network error")
        } catch let error as CloudSTTError {
            guard case .network = error else {
                Issue.record("expected .network, got \(error)")
                return
            }
        }
        #expect(attempts.count == 2)
    }

    @Test func httpErrorsAreNotRetried() async throws {
        for status in [401, 429, 400] {
            let attempts = Attempts(failures: 0, status: status)
            let engine = CloudSTTEngine(config: CloudSTTConfig(apiKey: "k")) { try attempts.next($0) }
            do {
                _ = try await engine.transcribe(tone(ms: 500))
                Issue.record("expected HTTP \(status) to fail")
            } catch is CloudSTTError {}
            #expect(attempts.count == 1)
        }
    }

    @Test func otherTransportErrorsAreNotRetried() async throws {
        let counter = Attempts(failures: 0)
        let engine = CloudSTTEngine(config: CloudSTTConfig(apiKey: "k")) { request in
            _ = try counter.next(request)
            throw URLError(.timedOut)
        }
        do {
            _ = try await engine.transcribe(tone(ms: 500))
            Issue.record("expected timeout")
        } catch let error as CloudSTTError {
            #expect(error == .timeout)
        }
        #expect(counter.count == 1)
    }

    @Test func liveTurkishEndToEnd() async throws {
        guard ProcessInfo.processInfo.environment["YONDU_LIVE_E2E"] == "1",
              let key = ProcessInfo.processInfo.environment["YONDU_LIVE_STT_KEY"], !key.isEmpty
        else { return }
        let index = AppIndex()
        let spoken = index.spokenNames(limit: 40)
        #expect(index.apps.contains { $0.bundleId == "net.whatsapp.WhatsApp" && $0.name == "WhatsApp" })
        #expect(spoken.contains("WhatsApp"))

        let config = CloudSTTConfig(
            language: "auto",
            apiKey: key,
            prompt: CloudSTTRequest.prompt(appNames: spoken)
        )
        let cases: [(String, String, String)] = [
            ("whatsapp", "/tmp/cod78-tts/whatsapp.wav", "net.whatsapp.WhatsApp"),
            ("safari", "/tmp/cod78-tts/safari.wav", "com.apple.Safari"),
            ("ayarlar", "/tmp/cod78-tts/ayarlar.wav", "com.apple.systempreferences"),
            ("en_wa", "/tmp/cod78-tts/en_wa.wav", "net.whatsapp.WhatsApp"),
        ]
        for (slug, path, expectedBundle) in cases {
            let wav = try WavFile.readMono16k(URL(fileURLWithPath: path))
            let padded = [Float](repeating: 0, count: 8000) + wav.samples + [Float](repeating: 0, count: 11200)
            let engine = CloudSTTEngine(config: config)
            let box = TranscriptBox()
            engine.onTranscript = { text in box.set(text) }
            engine.accept(padded)
            await engine.flush()
            let transcript = box.value
            let parsed = parseRequest(transcript)
            var resolvedBundle: String?
            if case .openList(let names) = parsed, let first = names.first,
               case .found(let app) = index.resolveHeard(first) {
                resolvedBundle = app.bundleId
            }
            print("LIVE_E2E [\(slug)] transcript=\"\(transcript)\" parsed=\(String(describing: parsed)) resolved=\(resolvedBundle ?? "NONE")")
            #expect(resolvedBundle == expectedBundle, "Failed E2E for \(slug): transcript=\(transcript)")
        }
    }
    @Test func promptEchoFromSilenceIsRecognized() {
        let prompt = CloudSTTRequest.prompt(appNames: ["WhatsApp", "Safari"])
        #expect(CloudSTTRequest.isPromptEcho("Türkçe ve İngilizce masaüstü komutları", prompt: prompt))
        #expect(CloudSTTRequest.isPromptEcho("Türkçe ve İngilizce", prompt: prompt))
        #expect(!CloudSTTRequest.isPromptEcho("WhatsApp açar mısın?", prompt: prompt))
        #expect(!CloudSTTRequest.isPromptEcho("WhatsApp'ı aç.", prompt: prompt))
        #expect(!CloudSTTRequest.isPromptEcho("yonda", prompt: prompt))
    }

}

private final class TranscriptBox: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""
    func set(_ value: String) { lock.lock(); text = value; lock.unlock() }
    var value: String { lock.lock(); defer { lock.unlock() }; return text }
}
