import Foundation

// ---------------------------------------------------------------------------
// OpenAICompatConfig — endpoint, model, key and backend selection
// ---------------------------------------------------------------------------

public struct OpenAICompatConfig: Sendable, Equatable {
    public static let defaultAPIBase = "http://127.0.0.1:8891/v1"

    public static let apiBaseKey = "skyfall.apiBase"
    public static let apiModelKey = "skyfall.apiModel"
    public static let allowRemoteKey = "skyfall.allowRemote"
    public static let disableThinkingKey = "skyfall.disableThinking"

    public var apiBase: String
    public var model: String
    public var apiKey: String
    public var allowRemote: Bool
    /// Ask the server not to spend tokens on reasoning (`chat_template_kwargs.enable_thinking = false`).
    public var disableThinking: Bool

    public init(
        apiBase: String = OpenAICompatConfig.defaultAPIBase,
        model: String = "",
        apiKey: String = "",
        allowRemote: Bool = false,
        disableThinking: Bool = true
    ) {
        self.apiBase = apiBase
        self.model = model
        self.apiKey = apiKey
        self.allowRemote = allowRemote
        self.disableThinking = disableThinking
    }

    /// `SKYFALL_DISABLE_THINKING` (default on). `0`, `false`, `no` or `off` lets the model think.
    public static var defaultDisableThinking: Bool {
        if let env = ProcessInfo.processInfo.environment["SKYFALL_DISABLE_THINKING"]?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !env.isEmpty
        {
            return !["0", "false", "no", "off"].contains(env)
        }
        if let stored = UserDefaults.standard.object(forKey: disableThinkingKey) as? Bool { return stored }
        return true
    }

    /// True only when the user explicitly opts back into the legacy LiteRT-LM FFI backend.
    public static var usesLiteRT: Bool {
        let raw = ProcessInfo.processInfo.environment["SKYFALL_BACKEND"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return raw == "litert" || raw == "ffi"
    }

    /// True when `spawnModel` should load `liblitert-lm.dylib` instead of OpenAI-compatible HTTP.
    public static func shouldUseLiteRT(litertLib: URL?, dispatchDir: URL?) -> Bool {
        usesLiteRT || litertLib != nil || dispatchDir != nil
    }

    /// Default remote-endpoint permission from environment or UserDefaults.
    public static var defaultAllowRemote: Bool {
        if let env = ProcessInfo.processInfo.environment["SKYFALL_ALLOW_REMOTE"]?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !env.isEmpty
        {
            return env == "1" || env == "true" || env == "yes"
        }
        return UserDefaults.standard.bool(forKey: allowRemoteKey)
    }

    /// Resolve configuration from explicit arguments > environment > UserDefaults / Keychain > defaults.
    /// API keys are never read from plain-text UserDefaults; they come from explicit > SKYFALL_API_KEY > Keychain.
    public static func resolved(
        apiBase: String? = nil,
        model: String? = nil,
        apiKey: String? = nil,
        allowRemote: Bool? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        keychainReader: () -> String? = { APIKeyStore.read() }
    ) -> OpenAICompatConfig {
        let defaults = UserDefaults.standard

        func pick(_ explicit: String?, _ envKey: String, _ defaultsKey: String, fallback: String) -> String {
            if let explicit {
                let trimmed = explicit.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
            if let fromEnv = environment[envKey]?.trimmingCharacters(in: .whitespacesAndNewlines), !fromEnv.isEmpty {
                return fromEnv
            }
            if let fromDefaults = defaults.string(forKey: defaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !fromDefaults.isEmpty
            {
                return fromDefaults
            }
            return fallback
        }

        let resolvedKey: String = {
            if let explicit = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
                return explicit
            }
            if let fromEnv = environment["SKYFALL_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !fromEnv.isEmpty
            {
                return fromEnv
            }
            if let fromKeychain = keychainReader()?.trimmingCharacters(in: .whitespacesAndNewlines),
               !fromKeychain.isEmpty
            {
                return fromKeychain
            }
            return ""
        }()

        return OpenAICompatConfig(
            apiBase: pick(apiBase, "SKYFALL_API_BASE", apiBaseKey, fallback: defaultAPIBase),
            model: pick(model, "SKYFALL_MODEL", apiModelKey, fallback: ""),
            apiKey: resolvedKey,
            allowRemote: allowRemote ?? defaultAllowRemote,
            disableThinking: defaultDisableThinking
        )
    }
}

// ---------------------------------------------------------------------------
// OpenAICompatPreset — 1-click endpoint presets for Settings -> Models
// ---------------------------------------------------------------------------

public enum OpenAICompatPreset: String, CaseIterable, Identifiable, Sendable {
    case sparkDeepSeek
    case openAINano
    case xAIGrokFast
    case custom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .sparkDeepSeek: return "Spark DeepSeek (Lokal)"
        case .openAINano: return "OpenAI (gpt-4.1-nano)"
        case .xAIGrokFast: return "xAI (grok-4-fast)"
        case .custom: return "Custom OpenAI-compatible"
        }
    }

    public var apiBase: String {
        switch self {
        case .sparkDeepSeek: return OpenAICompatConfig.defaultAPIBase
        case .openAINano: return "https://api.openai.com/v1"
        case .xAIGrokFast: return "https://api.x.ai/v1"
        case .custom: return ""
        }
    }

    public var model: String {
        switch self {
        case .sparkDeepSeek: return ""
        case .openAINano: return "gpt-4.1-nano"
        case .xAIGrokFast: return "grok-4-fast"
        case .custom: return ""
        }
    }

    public var allowRemote: Bool {
        switch self {
        case .sparkDeepSeek: return false
        case .openAINano, .xAIGrokFast, .custom: return true
        }
    }

    public static func matching(apiBase: String, model: String) -> OpenAICompatPreset {
        let base = apiBase.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let mod = model.trimmingCharacters(in: .whitespacesAndNewlines)
        for preset in [OpenAICompatPreset.sparkDeepSeek, .openAINano, .xAIGrokFast] {
            let pBase = preset.apiBase.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if base == pBase && (preset.model.isEmpty ? mod.isEmpty : mod == preset.model) {
                return preset
            }
        }
        return .custom
    }
}

// ---------------------------------------------------------------------------
// APIKeyStore — macOS Keychain storage for OpenAI-compatible API keys
// Uses /usr/bin/security so the app needs no keychain entitlement.
// ---------------------------------------------------------------------------

public enum APIKeyStore {
    public static let service = "com.aytunc.yondu.api-key"
    private static let account = "skyfall"

    /// Keychain service of the Cloud STT key, kept apart from the model key.
    public static let sttService = "com.aytunc.yondu.stt-api-key"

    public static func save(_ key: String, service: String = APIKeyStore.service) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            delete(service: service)
            return
        }
        try run(["add-generic-password", "-a", account, "-s", service, "-w", trimmed, "-U"])
    }

    public static func read(service: String = APIKeyStore.service) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-a", account, "-s", service, "-w"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return nil }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let key = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (key?.isEmpty == false) ? key : nil
    }

    public static func delete(service: String = APIKeyStore.service) {
        _ = try? run(["delete-generic-password", "-a", account, "-s", service])
    }

    private static func run(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(
                domain: "APIKeyStore", code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "security exited \(process.terminationStatus)"]
            )
        }
    }
}

/// Combined output of a single-call route + click decision.
public struct RouteAndDecideResult {
    public var route: RouteDecision
    /// Populated when `route.route == .click` so `routeTurn` can skip a second model call.
    public var decision: ModelDecision?

    public init(route: RouteDecision, decision: ModelDecision? = nil) {
        self.route = route
        self.decision = decision
    }
}

// ---------------------------------------------------------------------------
// OpenAICompatModel — pure-Swift Model backend over OpenAI-compatible HTTP
// ---------------------------------------------------------------------------

public final class OpenAICompatModel: Model, @unchecked Sendable {
    private let config: OpenAICompatConfig
    private let lock = NSLock()
    private var resolvedModel: String
    private var _loadMs: Double = 0
    private var _recordedCallCount: Int = 0
    private var routerAppName: String?
    private var routerSummary: String = ""

    public var name: String {
        lock.lock()
        let m = resolvedModel.isEmpty ? "auto" : resolvedModel
        lock.unlock()
        return "openai-compat(\(m))"
    }

    public var loadMs: Double {
        lock.lock()
        defer { lock.unlock() }
        return _loadMs
    }

    public var recordedCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _recordedCallCount
    }

    public func resetRecordedCallCount() {
        lock.lock()
        _recordedCallCount = 0
        lock.unlock()
    }

    public init(config: OpenAICompatConfig = .resolved()) {
        self.config = config
        self.resolvedModel = config.model
    }

    // MARK: Ready / Model Auto-Detection

    public func ensureReady() throws -> Double {
        let started = DispatchTime.now()
        let url = try localURL(endpoint: config.apiBase, suffix: "models", allowRemote: config.allowRemote)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        applyAuth(&request)

        let data = try sendSync(request, url: url)
        let parsed = try JSON.parse(String(data: data, encoding: .utf8) ?? "{}")
        var chosen = config.model
        if chosen.isEmpty, let list = parsed.get("data")?.arrayValue {
            for item in list {
                if let id = item.get("id")?.stringValue, !id.isEmpty {
                    chosen = id
                    break
                }
            }
        }
        guard !chosen.isEmpty else {
            throw SkyfallError("no model id reported by \(config.apiBase)/models; set SKYFALL_MODEL")
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000
        lock.lock()
        resolvedModel = chosen
        _loadMs = elapsed
        lock.unlock()
        return elapsed
    }

    // MARK: Prepare (prefix caching lives on the inference server)

    public func prepare(_ elements: [ModelElement]) throws -> Double { 0.0 }
    public func prepareShuffled(_ elements: [ModelElement]) throws -> Double { 0.0 }

    public func prepareRouter(appName: String?, summary: String) throws -> Double {
        lock.lock()
        routerAppName = appName
        routerSummary = summary
        lock.unlock()
        return 0.0
    }

    // MARK: Element Decision

    public func decide(_ elements: [ModelElement], task: String, shortlist: Int?) throws -> ModelDecision {
        let prepared = preparedSelection(elements, task: task, shortlist: shortlist)
        return try runDecide(prepared: prepared, task: task, indexMap: { prepared.indices[$0] })
    }

    public func decideShuffled(_ elements: [ModelElement], task: String, shortlist: Int?) throws -> ModelDecision {
        let permutation = shufflePermutation(elements)
        let shuffled = permutation.map { elements[$0] }
        let prepared = preparedSelection(shuffled, task: task, shortlist: shortlist)
        return try runDecide(prepared: prepared, task: task, indexMap: { permutation[prepared.indices[$0]] })
    }

    public func decideShortcuts(_ elements: [ModelElement], task: String, shortlist: Int?) throws -> ModelDecision {
        try decide(elements, task: task, shortlist: shortlist)
    }

    /// Without it a text model presses ⌘F for "how many links are there".
    private static let questionGuidance = """
        A request that wants to know something is always answer, never press, click or type, even when it names a link, a search or a key: \
        "nedir", "ne yazıyor", "kim", "kaç tane", "say" (Turkish: count), "başlığı ne", "özetle", "what is", "who", "how many", "count", "title", "summarize". \
        A request to do something, such as "ilk bağlantıya tıkla" or "aşağı kaydır", is not.
        """
    private static let firstResultGuidance = """
        "First link" or "first result" ("ilk bağlantı", "ilk sonuç") means the first link to content, never a tab, a tool, a page number or voice search.
        """

    private func runDecide(
        prepared: (key: String, lines: String, indices: [Int], candidates: [(id: String, role: String, label: String)]),
        task: String,
        indexMap: (Int) -> Int
    ) throws -> ModelDecision {
        let validIDs = prepared.candidates.map { $0.id }
        let system = """
            You are Yondu, a macOS accessibility UI selector.
            The user request may be in Turkish or English; UI labels may be in English or Turkish.
            Given a list of UI elements formatted as "<id> <role> \"<label>\"" and a user request, pick the single element ID that directly performs the request, or "none" if no element matches.
            \(Self.firstResultGuidance)
            Reply ONLY with compact JSON: {"id":"<id or none>","confidence":0.95}
            No markdown, no explanation.
            """
        let user = """
            Elements:
            \(prepared.lines)

            Request: \(task)
            """
        let (raw, ms) = try chat(system: system, user: user, maxTokens: 64)
        let parsed = OpenAICompatParser.parseDecision(raw: raw, validIDs: validIDs)
        let mappedIndex = parsed.candidatePosition.map(indexMap)
        return ModelDecision(index: mappedIndex, p: parsed.confidence, prefillMs: 0.0, decideMs: ms)
    }

    // MARK: Router

    public func route(_ task: String) throws -> RouteDecision {
        lock.lock()
        let appName = routerAppName
        let summary = routerSummary
        lock.unlock()

        let system = """
            You are Yondu's action router for macOS. The user request may be in Turkish or English. Classify the user request into exactly one route:
            - click: click a visible UI element on screen
            - press: press a keyboard shortcut or key
            - type: type text into a field
            - scroll: scroll up or down
            - open: open or switch to an application
            - answer: say something about the screen: what it is or says, who, how many, its title, a summary
            - decline: nothing on screen can fulfil the request or it is impossible
            - ask: ambiguous request, need clarification from user
            \(Self.questionGuidance)
            Reply ONLY with compact JSON: {"route":"<one of click|press|type|scroll|open|answer|decline|ask>","confidence":0.95}
            No markdown, no explanation.
            """
        var user = ""
        if let appName, !appName.isEmpty { user += "Frontmost app: \(appName)\n" }
        if !summary.isEmpty { user += "Screen: \(summary)\n" }
        user += "Request: \(task)"

        let (raw, ms) = try chat(system: system, user: user, maxTokens: 64)
        let parsed = OpenAICompatParser.parseRoute(raw: raw)
        return RouteDecision(route: parsed.route, p: parsed.confidence, prefillMs: 0.0, routeMs: ms)
    }

    /// Single-call fast path: classify the route and, when the route is `click`,
    /// pick the target element ID in the same HTTP completion.
    public func routeAndDecide(
        _ elements: [ModelElement],
        task: String,
        shortlist: Int?,
        appName: String?,
        summary: String
    ) throws -> RouteAndDecideResult {
        lock.lock()
        routerAppName = appName
        routerSummary = summary
        lock.unlock()

        let prepared = preparedSelection(elements, task: task, shortlist: shortlist)
        let validIDs = prepared.candidates.map { $0.id }

        let system = """
            You are Yondu, a macOS action router and accessibility UI selector.
            The user request may be in Turkish or English; UI labels may be in English or Turkish.
            Classify the user request into one route: click, press, type, scroll, open, answer, decline, or ask.
            - click: click a visible UI element on screen (also pick its single element ID from Elements, or "none" if no element matches)
            - press: press a keyboard shortcut or key
            - type: type text into a field
            - scroll: scroll up or down
            - open: open or switch to an application
            - answer: say something about the screen: what it is or says, who, how many, its title, a summary
            - decline: nothing on screen can fulfil the request or it is impossible
            - ask: ambiguous request, need clarification from user
            \(Self.questionGuidance)
            Reply ONLY with compact JSON: {"route":"click","confidence":0.95,"id":"<id or none>","element_confidence":0.95}
            \(Self.firstResultGuidance)
            For non-click routes omit "id". No markdown, no explanation.
            """
        var user = ""
        if let appName, !appName.isEmpty { user += "Frontmost app: \(appName)\n" }
        if !prepared.lines.isEmpty {
            user += "Elements:\n\(prepared.lines)\n\n"
        } else if !summary.isEmpty {
            user += "Screen: \(summary)\n\n"
        }
        user += "Request: \(task)"

        let (raw, ms) = try chat(system: system, user: user, maxTokens: 72)
        let parsed = OpenAICompatParser.parseRouteAndDecide(raw: raw, validIDs: validIDs)
        let routeDecision = RouteDecision(route: parsed.route, p: parsed.routeConfidence, prefillMs: 0.0, routeMs: ms)

        var clickDecision: ModelDecision? = nil
        if parsed.route == .click {
            let mappedIndex = parsed.candidatePosition.map { prepared.indices[$0] }
            clickDecision = ModelDecision(
                index: mappedIndex,
                p: parsed.elementConfidence,
                prefillMs: 0.0,
                decideMs: 0.0
            )
        }
        return RouteAndDecideResult(route: routeDecision, decision: clickDecision)
    }

    // MARK: Verify & Judge

    public func verify(label: String, role: String, task: String) throws -> VerifyResult {
        let system = """
            You verify whether clicking a macOS UI element directly performs the user's request.
            Reply ONLY with compact JSON: {"answer":"yes","confidence":0.95} or {"answer":"no","confidence":0.95}.
            No markdown, no explanation.
            """
        let user = "Request: \(task)\nProposed click: \(role) \"\(label)\""
        let (raw, ms) = try chat(system: system, user: user, maxTokens: 48)
        let parsed = OpenAICompatParser.parseVerify(raw: raw)
        return VerifyResult(
            text: parsed.isYes ? "yes" : "no",
            pYes: parsed.pYes,
            firstTokenMs: ms,
            totalMs: ms
        )
    }

    public func judge(instructions: String, question: String, answers: [String]) throws -> [Double] {
        guard !answers.isEmpty else { return [] }
        let choices = answers.joined(separator: ", ")
        let system = """
            \(instructions)
            Choose exactly one answer from [\(choices)].
            Reply ONLY with compact JSON: {"answer":"<choice>","confidence":0.95}
            """
        let (raw, _) = try chat(system: system, user: question, maxTokens: 48)
        return OpenAICompatParser.parseJudge(raw: raw, answers: answers)
    }

    // MARK: Free-form Generation

    public func generate(_ prompt: String, maxTokens: Int) throws -> String {
        try generate(prompt, maxTokens: maxTokens, progress: nil)
    }

    public func generate(_ prompt: String, maxTokens: Int, progress: ReplyProgress?) throws -> String {
        let (system, user) = OpenAICompatParser.splitGemmaTurns(prompt)
        let (text, _) = try chat(
            system: (system ?? "You are Yondu, a concise macOS assistant. Follow the instructions exactly and reply with no extra commentary.")
                + " Always reply in the same language the user used (Turkish if Turkish, English if English).",
            user: user,
            maxTokens: max(16, maxTokens),
            progress: progress
        )
        return text
    }

    // MARK: Vision (Answer & Ground)

    public func answer(image: URL, question: String) throws -> AnswerResult {
        try answer(image: image, question: question, progress: nil)
    }

    public func answer(image: URL, question: String, progress: ReplyProgress?) throws -> AnswerResult {
        let (text, ms) = try chat(
            system: "You are Yondu, a concise macOS screen assistant. Answer the user's question directly based on the screenshot. Always reply in the same language the user used (Turkish if Turkish, English if English).",
            user: question,
            maxTokens: Int(ANSWER_MAX_OUTPUT_TOKENS),
            image: image.resolvingSymlinksInPath(),
            progress: progress
        )
        return AnswerResult(text: text, firstTokenMs: ms, totalMs: ms)
    }

    public func ground(image: URL, target: String) throws -> GroundPoint {
        let (raw, _) = try chat(
            system: "Locate the requested UI element in the screenshot. Reply ONLY with normalized coordinates [y, x] where both y and x are integers from 0 to 1000.",
            user: "Point to the \(target).",
            maxTokens: Int(GROUND_MAX_OUTPUT_TOKENS),
            image: image.resolvingSymlinksInPath()
        )
        guard let (y, x) = groundPoint(raw) else {
            throw SkyfallError("unparseable ground output: \(raw.prefix(200))")
        }
        return GroundPoint(y: y, x: x, raw: raw)
    }

    // MARK: HTTP Transport

    private func chat(
        system: String,
        user: String,
        maxTokens: Int,
        image: URL? = nil,
        progress: ReplyProgress? = nil
    ) throws -> (text: String, totalMs: Double) {
        let modelID = try currentModelID()
        let url = try localURL(endpoint: config.apiBase, suffix: "chat/completions", allowRemote: config.allowRemote)

        let userContent: JSONValue
        if let image {
            let bytes = try Data(contentsOf: image)
            let mime = mimeGuess(image)
            let dataURL = "data:\(mime);base64,\(bytes.base64EncodedString())"
            userContent = .array([
                .object([("type", .string("text")), ("text", .string(user))]),
                .object([("type", .string("image_url")), ("image_url", .object([("url", .string(dataURL))]))]),
            ])
        } else {
            userContent = .string(user)
        }

        var fields: [(String, JSONValue)] = [
            ("model", .string(modelID)),
            ("messages", .array([
                .object([("role", .string("system")), ("content", .string(system))]),
                .object([("role", .string("user")), ("content", userContent)]),
            ])),
            ("temperature", .int(0)),
            ("max_tokens", .int(maxTokens)),
            ("stream", .bool(false)),
        ]
        let noThinking = config.disableThinking && !thinkingRejected
        if noThinking { fields += Self.thinkingOff }
        let payload: JSONValue = .object(fields)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data(JSON.stringify(payload).utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 60
        applyAuth(&request)

        let started = DispatchTime.now()
        var data: Data
        do {
            data = try sendSync(request, url: url)
        } catch let error as HTTPStatusError where noThinking && error.status == 400 {
            // A server that rejects the unknown keys: retry once without them and stop sending them.
            lock.lock()
            _thinkingRejected = true
            lock.unlock()
            fields.removeLast(Self.thinkingOff.count)
            request.httpBody = Data(JSON.stringify(.object(fields)).utf8)
            data = try sendSync(request, url: url)
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000

        lock.lock()
        _recordedCallCount += 1
        lock.unlock()

        let text = try OpenAICompatParser.extractAssistantText(from: data)
        if !text.isEmpty { progress?(text) }
        return (text, elapsed)
    }

    /// Servers know one of the two: the chat template's switch, or DeepSeek's.
    private static var thinkingOff: [(String, JSONValue)] {
        [
            ("chat_template_kwargs", .object([("enable_thinking", .bool(false))])),
            ("thinking", .object([("type", .string("disabled"))])),
        ]
    }

    private func currentModelID() throws -> String {
        lock.lock()
        let existing = resolvedModel
        lock.unlock()
        if !existing.isEmpty { return existing }
        _ = try ensureReady()
        lock.lock()
        defer { lock.unlock() }
        return resolvedModel
    }

    private var _thinkingRejected = false
    private var thinkingRejected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _thinkingRejected
    }

    private func applyAuth(_ request: inout URLRequest) {
        if !config.apiKey.isEmpty {
            request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        }
    }

    private func sendSync(_ request: URLRequest, url: URL) throws -> Data {
        let session = sessionForEndpoint(url)
        defer { session.finishTasksAndInvalidate() }

        final class Box: @unchecked Sendable {
            var data: Data?
            var response: URLResponse?
            var error: Error?
        }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        session.dataTask(with: request) { data, response, error in
            box.data = data
            box.response = response
            box.error = error
            sem.signal()
        }.resume()
        sem.wait()

        if let error = box.error {
            throw SkyfallError("OpenAI-compatible endpoint \(config.apiBase) failed: \(error.localizedDescription)")
        }
        guard let http = box.response as? HTTPURLResponse else {
            throw SkyfallError("no HTTP response from \(config.apiBase)")
        }
        let data = box.data ?? Data()
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            if http.statusCode == 400 {
                throw HTTPStatusError(status: 400, message: "endpoint \(url.absoluteString) returned 400: \(body.prefix(300))")
            }
            throw SkyfallError("endpoint \(url.absoluteString) returned \(http.statusCode): \(body.prefix(300))")
        }
        return data
    }
}

// ---------------------------------------------------------------------------
// Response parsers (pure functions, unit-tested)
// ---------------------------------------------------------------------------

public enum OpenAICompatParser {
    /// Strip `<think>...</think>` reasoning blocks and markdown code fences.
    public static func stripThinking(_ raw: String) -> String {
        var text = raw
        while let start = text.range(of: "<think>") {
            if let end = text.range(of: "</think>", range: start.upperBound..<text.endIndex) {
                text.removeSubrange(start.lowerBound..<end.upperBound)
            } else {
                text.removeSubrange(start.lowerBound..<text.endIndex)
                break
            }
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            if let nl = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: nl)...])
            }
            if text.hasSuffix("```") {
                text = String(text.dropLast(3))
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    public static func extractAssistantText(from data: Data) throws -> String {
        let body = String(data: data, encoding: .utf8) ?? ""
        let json = try JSON.parse(body)
        guard let choice = json.get("choices")?.arrayValue?.first,
              let message = choice.get("message")
        else {
            throw SkyfallError("unexpected chat/completions response: \(body.prefix(200))")
        }
        let content = message.get("content")?.stringValue ?? ""
        let cleaned = stripThinking(content)
        if !cleaned.isEmpty { return cleaned }
        if let reasoning = message.get("reasoning_content")?.stringValue {
            return stripThinking(reasoning)
        }
        return ""
    }

    /// Split legacy Gemma `<|turn>system ... <turn|>` prompts into clean OpenAI messages.
    public static func splitGemmaTurns(_ prompt: String) -> (system: String?, user: String) {
        guard prompt.contains("<|turn>") else {
            return (nil, prompt.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let parts = prompt.components(separatedBy: "<|turn>")
        var systemParts: [String] = []
        var userParts: [String] = []
        for rawPart in parts where !rawPart.isEmpty {
            let body = rawPart.replacingOccurrences(of: "<turn|>", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if body.hasPrefix("system") {
                let content = body.dropFirst("system".count).trimmingCharacters(in: .whitespacesAndNewlines)
                if !content.isEmpty { systemParts.append(content) }
            } else if body.hasPrefix("user") {
                let content = body.dropFirst("user".count).trimmingCharacters(in: .whitespacesAndNewlines)
                if !content.isEmpty { userParts.append(content) }
            } else if body.hasPrefix("model") || body.hasPrefix("assistant") {
                continue
            } else if !body.isEmpty {
                userParts.append(body)
            }
        }
        let sys = systemParts.isEmpty ? nil : systemParts.joined(separator: "\n")
        let usr = userParts.isEmpty ? (sys ?? prompt) : userParts.joined(separator: "\n")
        return (userParts.isEmpty ? nil : sys, usr)
    }

    private static func parseJSONObject(_ raw: String) -> JSONValue? {
        let cleaned = stripThinking(raw)
        if let parsed = try? JSON.parse(cleaned), case .object = parsed {
            return parsed
        }
        guard let first = cleaned.firstIndex(of: "{"),
              let last = cleaned.lastIndex(of: "}"),
              first < last
        else { return nil }
        let slice = String(cleaned[first...last])
        if let parsed = try? JSON.parse(slice), case .object = parsed {
            return parsed
        }
        return nil
    }

    private static func clampConfidence(_ value: Double?, default defaultVal: Double) -> Double {
        guard let value, value.isFinite else { return defaultVal }
        return min(1.0, max(0.0, value))
    }

    public static func parseDecision(raw: String, validIDs: [String]) -> (candidatePosition: Int?, confidence: Double) {
        let cleaned = stripThinking(raw)
        var pickedToken: String?
        var confidence: Double?

        if let obj = parseJSONObject(cleaned) {
            pickedToken = obj.get("id")?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            confidence = obj.get("confidence")?.doubleValue
        }

        if let token = pickedToken {
            if token.lowercased() == "none" {
                return (nil, clampConfidence(confidence, default: 0.95))
            }
            if let pos = validIDs.firstIndex(of: token) {
                return (pos, clampConfidence(confidence, default: 0.95))
            }
        }

        // Plain-text fallback: first token matching a candidate id or "none"
        let tokens = cleaned
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        for tok in tokens {
            if tok.lowercased() == "none" {
                return (nil, clampConfidence(confidence, default: 0.90))
            }
            if let pos = validIDs.firstIndex(of: tok) {
                return (pos, clampConfidence(confidence, default: 0.90))
            }
        }
        return (nil, 0.0)
    }

    public static func parseRoute(raw: String) -> (route: Route?, confidence: Double) {
        let cleaned = stripThinking(raw)
        var token: String?
        var confidence: Double?

        if let obj = parseJSONObject(cleaned) {
            token = obj.get("route")?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            confidence = obj.get("confidence")?.doubleValue
        }
        if let token, let route = Route(rawValue: token) {
            return (route, clampConfidence(confidence, default: 0.95))
        }
        let words = cleaned.lowercased()
            .components(separatedBy: CharacterSet.letters.inverted)
            .filter { !$0.isEmpty }
        for word in words {
            if let route = Route(rawValue: word) {
                return (route, clampConfidence(confidence, default: 0.90))
            }
        }
        return (nil, 0.0)
    }

    public static func parseRouteAndDecide(
        raw: String,
        validIDs: [String]
    ) -> (route: Route?, routeConfidence: Double, candidatePosition: Int?, elementConfidence: Double) {
        let cleaned = stripThinking(raw)
        if let obj = parseJSONObject(cleaned) {
            let routeToken = obj.get("route")?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let route = routeToken.flatMap(Route.init(rawValue:))
            let routeConf = route != nil ? clampConfidence(obj.get("confidence")?.doubleValue, default: 0.95) : 0.0
            let elemConfRaw = obj.get("element_confidence")?.doubleValue ?? obj.get("confidence")?.doubleValue
            if route == .click {
                if let idToken = obj.get("id")?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !idToken.isEmpty
                {
                    if idToken.lowercased() == "none" {
                        return (route, routeConf, nil, clampConfidence(elemConfRaw, default: 0.95))
                    }
                    if let pos = validIDs.firstIndex(of: idToken) {
                        return (route, routeConf, pos, clampConfidence(elemConfRaw, default: 0.95))
                    }
                }
                return (route, routeConf, nil, 0.0)
            }
            return (route, routeConf, nil, 0.0)
        }
        let fallbackRoute = parseRoute(raw: cleaned)
        return (fallbackRoute.route, fallbackRoute.confidence, nil, 0.0)
    }

    public static func parseVerify(raw: String) -> (isYes: Bool, pYes: Double) {
        let cleaned = stripThinking(raw)
        var answer: String?
        var confidence: Double?
        if let obj = parseJSONObject(cleaned) {
            answer = obj.get("answer")?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            confidence = obj.get("confidence")?.doubleValue
        }
        let lower = answer ?? cleaned.lowercased()
        let conf = clampConfidence(confidence, default: 0.95)
        if lower.hasPrefix("yes") || lower == "true" {
            return (true, conf)
        }
        if lower.hasPrefix("no") || lower == "false" {
            return (false, 1.0 - conf)
        }
        return (false, 0.5)
    }

    public static func parseJudge(raw: String, answers: [String]) -> [Double] {
        guard !answers.isEmpty else { return [] }
        let cleaned = stripThinking(raw)
        var picked: String?
        var confidence: Double?
        if let obj = parseJSONObject(cleaned) {
            picked = obj.get("answer")?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            confidence = obj.get("confidence")?.doubleValue
        }
        let candidate = (picked ?? cleaned).lowercased()
        let matchIndex = answers.firstIndex { $0.lowercased() == candidate }
            ?? answers.firstIndex { candidate.contains($0.lowercased()) }
        guard let idx = matchIndex else {
            return Array(repeating: 1.0 / Double(answers.count), count: answers.count)
        }
        if answers.count == 1 { return [1.0] }
        let p = clampConfidence(confidence, default: 0.94)
        let rest = (1.0 - p) / Double(answers.count - 1)
        return answers.indices.map { $0 == idx ? p : rest }
    }
}

/// A non-2xx HTTP answer, so the caller can react to a specific status.
struct HTTPStatusError: Error, CustomStringConvertible {
    var status: Int
    var message: String
    var description: String { message }
}
