import Foundation
import Testing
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
        closed += segmenter.accept(silence(ms: 300))
        #expect(closed.isEmpty) // 300 ms < 400 ms hang
        closed += segmenter.accept(silence(ms: 200))
        #expect(closed.count == 1)
        #expect(!segmenter.isSpeaking)
        // Lead-in + speech + hang, at least the speech itself.
        #expect(closed[0].samples.count >= 800 * 16)
        #expect(closed[0].samples.count <= (300 + 800 + 500) * 16)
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
}
