import Foundation
import os
import ObjectiveC

// ---------------------------------------------------------------------------
// CloudSTT — OpenAI-compatible speech-to-text over HTTPS (OpenAI, Groq, …)
//
// Apple's DictationTranscriber listens in one language at a time, so a
// Turkish command with an English app name ("WhatsApp'ı aç") came out as
// English words. Cloud models detect the language per utterance, so mixed
// Turkish and English needs no language switch.
//
// The microphone audio is cut into utterances on this Mac (UtteranceSegmenter);
// only a finished utterance is encoded as 16 kHz 16-bit mono WAV (WavIO) and
// posted as multipart/form-data. Nothing is sent while nobody speaks.
// ---------------------------------------------------------------------------

public enum CloudSTTPreset: String, CaseIterable, Sendable {
    case openai
    case groq

    public var title: String {
        switch self {
        case .openai: return "OpenAI"
        case .groq: return "Groq"
        }
    }

    public var endpoint: String {
        switch self {
        case .openai: return "https://api.openai.com/v1/audio/transcriptions"
        case .groq: return "https://api.groq.com/openai/v1/audio/transcriptions"
        }
    }

    public var model: String {
        switch self {
        case .openai: return "gpt-4o-transcribe"
        case .groq: return "whisper-large-v3-turbo"
        }
    }

    /// The preset whose endpoint and model these are, or nil for a custom one.
    public static func matching(endpoint: String, model: String) -> CloudSTTPreset? {
        allCases.first { $0.endpoint == endpoint && $0.model == model }
    }
}

/// Where and how one utterance is transcribed. `language` "auto" (the
/// default) sends no language field, so the model detects Turkish, English
/// or a mix itself.
public struct CloudSTTConfig: Equatable, Sendable {
    public var endpoint: String
    public var model: String
    public var language: String
    public var apiKey: String
    public var prompt: String?

    public init(
        endpoint: String = CloudSTTPreset.openai.endpoint,
        model: String = CloudSTTPreset.openai.model,
        language: String = "auto",
        apiKey: String,
        prompt: String? = nil
    ) {
        self.endpoint = endpoint
        self.model = model
        self.language = language
        self.apiKey = apiKey
        self.prompt = prompt
    }
}

public enum CloudSTTError: Error, Equatable, CustomStringConvertible, Sendable {
    case missingKey
    case badEndpoint(String)
    case unauthorized
    case rateLimited
    case server(Int)
    case http(Int, String)
    case timeout
    case network(String)
    case malformedResponse

    public var description: String {
        switch self {
        case .missingKey:
            return "Cloud STT: no API key. Paste it in Settings › Voice."
        case .badEndpoint(let endpoint):
            return "Cloud STT: invalid endpoint \(endpoint)."
        case .unauthorized:
            return "Cloud STT: the API key was rejected (401). Check it in Settings › Voice."
        case .rateLimited:
            return "Cloud STT: rate limited or out of credit (429)."
        case .server(let status):
            return "Cloud STT: the service failed (\(status)). Try again."
        case .http(let status, let message):
            return message.isEmpty ? "Cloud STT: request failed (\(status))." : "Cloud STT: \(message) (\(status))."
        case .timeout:
            return "Cloud STT: the request timed out."
        case .network(let message):
            return "Cloud STT: network error (\(message))."
        case .malformedResponse:
            return "Cloud STT: could not read the transcription response."
        }
    }
}

public enum CloudSTTRequest {
    public static let boundary = "yondu-cloud-stt-boundary"

    /// A short hint so app names keep their spelling in either language.
    /// True when the model repeated the prompt instead of transcribing speech.
    /// Silence and room noise come back as the prompt's opening words.
    public static func isPromptEcho(_ text: String, prompt: String?) -> Bool {
        guard let prompt, !prompt.isEmpty else { return false }
        let said = foldEcho(text)
        guard said.count >= 8 else { return false }
        let hint = foldEcho(prompt)
        if hint.contains(said) { return true }
        let opening = foldEcho("Türkçe ve İngilizce")
        return said.hasPrefix(opening)
    }

    private static func foldEcho(_ text: String) -> String {
        let folded = text.lowercased()
            .replacingOccurrences(of: "\u{0307}", with: "")
            .replacingOccurrences(of: "ı", with: "i")
        return String(folded.filter { $0.isLetter || $0.isNumber || $0 == " " })
            .split(separator: " ")
            .joined(separator: " ")
    }

    public static func prompt(appNames: [String], limit: Int = 40) -> String {
        let names = appNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(limit)
            .joined(separator: ", ")
        let base = "Türkçe ve İngilizce masaüstü komutları; uygulama adları İngilizce olabilir. Turkish and English macOS commands."
        return names.isEmpty ? base : base + " Apps: " + names + "."
    }

    public static func multipartBody(wav: Data, config: CloudSTTConfig, boundary: String = boundary) -> Data {
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(wav)
        body.append(Data("\r\n".utf8))
        field("model", config.model)
        field("response_format", "json")
        let language = config.language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !language.isEmpty, language != "auto" {
            field("language", language)
        }
        if let prompt = config.prompt?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty {
            field("prompt", prompt)
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        return body
    }

    public static func make(wav: Data, config: CloudSTTConfig, timeout: TimeInterval = 15) throws -> URLRequest {
        guard let url = URL(string: config.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", url.host != nil
        else { throw CloudSTTError.badEndpoint(config.endpoint) }
        guard !config.apiKey.isEmpty else { throw CloudSTTError.missingKey }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = multipartBody(wav: wav, config: config)
        // Stay on HTTP/2 over TCP. Over HTTP/3 (QUIC, UDP 443) Yondu's uploads
        // to OpenAI failed with "Message too long" and surfaced as -1005.
        request.assumesHTTP3Capable = false
        return request
    }

    /// The transcript in a 2xx body, or the error the status and body mean.
    public static func transcript(status: Int, body: Data) throws -> String {
        switch status {
        case 200..<300:
            guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let text = object["text"] as? String
            else { throw CloudSTTError.malformedResponse }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        case 401, 403:
            throw CloudSTTError.unauthorized
        case 429:
            throw CloudSTTError.rateLimited
        case 500...599:
            throw CloudSTTError.server(status)
        default:
            throw CloudSTTError.http(status, errorMessage(body))
        }
    }

    static func errorMessage(_ body: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return "" }
        if let error = object["error"] as? [String: Any], let message = error["message"] as? String { return message }
        if let message = object["error"] as? String { return message }
        return ""
    }

    public static func mapTransportError(_ error: Error) -> CloudSTTError {
        if let cloud = error as? CloudSTTError { return cloud }
        if let urlError = error as? URLError {
            if urlError.code == .timedOut { return .timeout }
            return .network(urlError.localizedDescription)
        }
        return .network(error.localizedDescription)
    }
}

/// Cuts 16 kHz microphone audio into utterances with an energy gate.
///
/// Speech starts once `minSpeechMs` of the audio since it rose above the gate
/// is voiced (shorter clicks are dropped) and ends after `hangMs` of quiet.
/// The background level follows the quiet parts, so the gate adapts to the room.
public struct UtteranceSegmenter: Sendable {
    public struct Utterance: Equatable, Sendable {
        public var start: Int
        public var end: Int
        public var samples: [Float]
    }

    static let slice = 320 // 20 ms at 16 kHz
    static let leadInSlices = 20 // 400 ms kept from before speech started
    static let maxUtteranceSamples = 16000 * 30
    static let floor: Float = 0.006

    public var minSpeechMs: Double
    public var hangMs: Double

    private var rest = [Float]()
    private var position = 0
    private var background: Float = .infinity
    private var preRoll = [Float]()
    private var preRollStart = 0
    private var candidate = [Float]()
    private var candidateVoiced = 0
    private var current = [Float]()
    private var currentStart = 0
    private var quietSlices = 0
    private var inSpeech = false

    public init(minSpeechMs: Double = 200, hangMs: Double = 500) {
        self.minSpeechMs = minSpeechMs
        self.hangMs = hangMs
    }

    public var isSpeaking: Bool { inSpeech }

    private var minSpeechSlices: Int { max(1, Int((minSpeechMs / 20).rounded())) }
    private var hangSlices: Int { max(1, Int((hangMs / 20).rounded())) }

    /// Feed audio of any length; returns the utterances it closed.
    public mutating func accept(_ samples: [Float]) -> [Utterance] {
        rest.append(contentsOf: samples)
        var closed = [Utterance]()
        var offset = 0
        while offset + Self.slice <= rest.count {
            let slice = Array(rest[offset..<offset + Self.slice])
            offset += Self.slice
            if let utterance = acceptSlice(slice) { closed.append(utterance) }
        }
        rest.removeFirst(offset)
        return closed
    }

    /// Close the utterance in progress, if it holds enough speech.
    public mutating func flush() -> Utterance? {
        defer { resetUtterance() }
        guard inSpeech else { return nil }
        return Utterance(start: currentStart, end: position, samples: current)
    }

    public mutating func reset() {
        rest.removeAll()
        position = 0
        preRoll.removeAll()
        preRollStart = 0
        background = .infinity
        resetUtterance()
    }

    private mutating func resetUtterance() {
        inSpeech = false
        current.removeAll()
        quietSlices = 0
        candidate.removeAll()
        candidateVoiced = 0
    }

    private mutating func acceptSlice(_ slice: [Float]) -> Utterance? {
        position += slice.count
        var sum: Float = 0
        for sample in slice { sum += sample * sample }
        let level = (sum / Float(slice.count)).squareRoot()
        if background == .infinity {
            // The mic may open while the person is already talking: a loud
            // first slice must not become the background.
            if level > 0 { background = min(level, Self.floor) }
        } else if level > 0, !inSpeech, candidate.isEmpty {
            background = level < background ? background + (level - background) * 0.3 : background * 1.003
        }
        let gate = max(Self.floor, background == .infinity ? Self.floor : background * 3)
        let voiced = level > gate

        if inSpeech {
            current.append(contentsOf: slice)
            quietSlices = voiced ? 0 : quietSlices + 1
            if quietSlices >= hangSlices || current.count >= Self.maxUtteranceSamples {
                let utterance = Utterance(start: currentStart, end: position, samples: current)
                resetUtterance()
                preRoll.removeAll()
                return utterance
            }
            return nil
        }

        if !candidate.isEmpty {
            candidate.append(contentsOf: slice)
            if voiced { candidateVoiced += 1 }
            if candidateVoiced >= minSpeechSlices {
                inSpeech = true
                currentStart = preRollStart
                current = preRoll + candidate
                quietSlices = 0
                candidate.removeAll()
                candidateVoiced = 0
                preRoll.removeAll()
            } else if candidate.count >= slice.count * (minSpeechSlices + 4) {
                // A click or a short noise: forget it.
                remember(candidate)
                candidate.removeAll()
                candidateVoiced = 0
            }
            return nil
        }

        if voiced {
            candidate = slice
            candidateVoiced = 1
            return nil
        }
        remember(slice)
        return nil
    }

    private mutating func remember(_ samples: [Float]) {
        if preRoll.isEmpty { preRollStart = position - samples.count }
        preRoll.append(contentsOf: samples)
        let keep = Self.leadInSlices * Self.slice
        if preRoll.count > keep {
            let drop = preRoll.count - keep
            preRoll.removeFirst(drop)
            preRollStart += drop
        }
    }
}

/// Sends finished utterances to the configured endpoint, one request each,
/// in order, over one keep-alive URLSession.
public final class CloudSTTEngine: @unchecked Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private let lock = NSLock()
    private var segmenter: UtteranceSegmenter
    private var config: CloudSTTConfig
    private var tail: Task<Void, Never>?
    private var generation = 0
    private let transport: Transport
    private let session: URLSession
    /// False when a test injected its own transport.
    private let usesOwnSession: Bool

    /// Called in utterance order with the transcript, or with the error to show.
    public var onTranscript: (@Sendable (String) async -> Void)?
    public var onError: (@Sendable (CloudSTTError) async -> Void)?

    public init(
        config: CloudSTTConfig,
        segmenter: UtteranceSegmenter = UtteranceSegmenter(),
        transport: Transport? = nil
    ) {
        self.config = config
        self.segmenter = segmenter
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15
        configuration.httpMaximumConnectionsPerHost = 2
        Self.disableHTTP3(configuration)
        let session = URLSession(configuration: configuration)
        self.session = session
        self.usesOwnSession = transport == nil
        self.transport = transport ?? { request in try await session.data(for: request) }
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    /// Keep this session on HTTP/2 over TCP. Setting assumesHTTP3Capable to
    /// false is not enough: once the Alt-Svc cache knows api.openai.com speaks
    /// h3, new sessions still connect over QUIC, where the upload failed with
    /// -1005. set_allowsHTTP3: is a private setter, so it is only called when
    /// the runtime still responds to it.
    static func disableHTTP3(_ configuration: URLSessionConfiguration) {
        let setter = NSSelectorFromString("set_allowsHTTP3:")
        guard configuration.responds(to: setter) else { return }
        typealias SetBool = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(configuration.method(for: setter), to: SetBool.self)(configuration, setter, false)
    }

    /// Feed 16 kHz mono audio. Closed utterances are sent for transcription.
    public func accept(_ samples: [Float]) {
        lock.lock()
        let closed = segmenter.accept(samples)
        lock.unlock()
        for utterance in closed { enqueue(utterance.samples) }
    }

    public var isSpeaking: Bool {
        lock.lock()
        defer { lock.unlock() }
        return segmenter.isSpeaking
    }

    /// Send the utterance in progress, then wait for every pending transcript.
    public func flush() async {
        let last = withLock { segmenter.flush() }
        if let last { enqueue(last.samples) }
        let pending = withLock { tail }
        await pending?.value
    }

    public func reset() {
        lock.lock()
        generation += 1
        segmenter.reset()
        tail?.cancel()
        tail = nil
        lock.unlock()
    }

    /// Transcribe one utterance now (also the test seam).
    public func transcribe(_ samples: [Float]) async throws -> String {
        let config = withLock { self.config }
        let wav = WavFile(sampleRate: 16000, samples: samples).data()
        let request = try CloudSTTRequest.make(wav: wav, config: config)
        do {
            return try await send(request, via: transport)
        } catch let error as URLError where error.code == .networkConnectionLost {
            // The connection dropped under the upload. CFNetwork does not
            // resend a POST itself, so try once more on a new connection.
            do {
                if usesOwnSession {
                    let freshConfiguration = URLSessionConfiguration.ephemeral
                    Self.disableHTTP3(freshConfiguration)
                    let fresh = URLSession(configuration: freshConfiguration)
                    defer { fresh.finishTasksAndInvalidate() }
                    return try await send(request) { try await fresh.data(for: $0) }
                }
                return try await send(request, via: transport)
            } catch {
                throw CloudSTTRequest.mapTransportError(error)
            }
        } catch {
            throw CloudSTTRequest.mapTransportError(error)
        }
    }

    private func send(_ request: URLRequest, via transport: Transport) async throws -> String {
        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse else { throw CloudSTTError.malformedResponse }
        return try CloudSTTRequest.transcript(status: http.statusCode, body: data)
    }

    private func enqueue(_ samples: [Float]) {
        lock.lock()
        let previous = tail
        let generation = self.generation
        tail = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, self.isCurrent(generation) else { return }
            do {
                let text = try await self.transcribe(samples)
                guard self.isCurrent(generation) else { return }
                let prompt = self.withLock { self.config.prompt }
                let echo = CloudSTTRequest.isPromptEcho(text, prompt: prompt)
                let peak = Self.peakRMS(samples)
                let seconds = Double(samples.count) / 16000
                CloudSTTLog.logger.info("utterance seconds=\(seconds, format: .fixed(precision: 2)) peakRMS=\(peak, format: .fixed(precision: 4)) transcript=\(text, privacy: .public) echo=\(echo)")
                if text.isEmpty {
                    CloudSTTLog.logger.info("drop reason=empty")
                } else if echo {
                    CloudSTTLog.logger.info("drop reason=prompt-echo")
                } else {
                    await self.onTranscript?(text)
                }
            } catch {
                guard self.isCurrent(generation) else { return }
                CloudSTTLog.logger.error("stt error=\(String(describing: CloudSTTRequest.mapTransportError(error)), privacy: .public)")
                await self.onError?(CloudSTTRequest.mapTransportError(error))
            }
        }
        lock.unlock()
    }

    private func isCurrent(_ generation: Int) -> Bool {
        withLock { self.generation == generation }
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}


enum CloudSTTLog {
    static let logger = Logger(subsystem: "com.aytunc.yondu", category: "voice")
}

extension CloudSTTEngine {
    static func peakRMS(_ samples: [Float]) -> Float {
        let slice = 320
        var peak: Float = 0
        var i = 0
        while i < samples.count {
            let end = min(i + slice, samples.count)
            var sum: Float = 0
            for s in samples[i..<end] { sum += s * s }
            let rms = (sum / Float(end - i)).squareRoot()
            if rms > peak { peak = rms }
            i = end
        }
        return peak
    }
}
