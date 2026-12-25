import Foundation
import SkyfallLiteRT

// ---------------------------------------------------------------------------
// Doctor / plan: the local LiteRT-LM server path
// ---------------------------------------------------------------------------

public let DEFAULT_ENDPOINT = OpenAICompatConfig.defaultAPIBase
public let DEFAULT_SERVER_MODEL = ""

/// True for loopback, RFC1918 private LAN, Tailscale CGNAT (100.64.0.0/10),
/// and `.local` / `.ts.net` hosts.
public func isPrivateOrLoopbackHost(_ rawHost: String) -> Bool {
    let host = rawHost.lowercased()
    if ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host) { return true }
    if host.hasSuffix(".local") || host.hasSuffix(".ts.net") { return true }
    let octets = host.split(separator: ".").compactMap { Int($0) }
    if octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) {
        if octets[0] == 10 { return true }
        if octets[0] == 192 && octets[1] == 168 { return true }
        if octets[0] == 172 && (16...31).contains(octets[1]) { return true }
        if octets[0] == 100 && (64...127).contains(octets[1]) { return true }
    }
    return false
}

/// Build `{endpoint}/{suffix}`. Allows loopback and private LAN/Tailscale hosts
/// by default; arbitrary remote HTTP(S) hosts require `allowRemote: true`
/// (`SKYFALL_ALLOW_REMOTE=1`). Always rejects embedded credentials, query, or fragment.
public func localURL(
    endpoint: String,
    suffix: String,
    allowRemote: Bool = OpenAICompatConfig.defaultAllowRemote
) throws -> URL {
    guard let url = URL(string: endpoint) else { throw SkyfallError("invalid endpoint URL") }
    guard let host = url.host else { throw SkyfallError("invalid endpoint URL") }
    guard allowRemote || isPrivateOrLoopbackHost(host) else {
        throw SkyfallError("endpoint host '\(host)' is not local/private; set SKYFALL_ALLOW_REMOTE=1 to allow remote APIs")
    }
    guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
        url.user == nil || (url.user?.isEmpty ?? true), url.password == nil,
        url.query == nil, url.fragment == nil
    else {
        throw SkyfallError("endpoint must be a plain HTTP(S) URL without embedded credentials or query parameters")
    }
    var basePath = url.path
    while basePath.hasSuffix("/") { basePath.removeLast() }
    let path = "\(basePath)/\(suffix)"
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
        throw SkyfallError("invalid endpoint URL")
    }
    components.path = path
    guard let result = components.url else { throw SkyfallError("invalid endpoint URL") }
    return result
}

/// A URLSession with environment proxies disabled: local/private model requests
/// must not be forwarded through a system proxy.
func localSession() -> URLSession {
    let configuration = URLSessionConfiguration.default
    configuration.connectionProxyDictionary = [:]
    return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
}

/// Only the first address was checked to be on this Mac. A redirect could
/// take the request, with the picture of the screen, anywhere.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

/// The text in one line of the streamed reply; nil when it has none. Every
/// `data:` line is an event of its own: `lines` leaves out the blank ones
/// that would end it.
func streamedText(in line: String) -> String? {
    guard line.hasPrefix("data:") else { return nil }
    return JSON.parseOptional(String(line.dropFirst(5)))?
        .get("choices")?[0]?.get("delta")?.get("content")?.stringValue
}

func sessionForEndpoint(_ url: URL) -> URLSession {
    if let host = url.host, isPrivateOrLoopbackHost(host) {
        return localSession()
    }
    return URLSession(configuration: .default)
}

/// PNG screenshot via `screencapture -x -t png` into a fresh temp directory
/// (the doctor/plan/compare capture path).
public func captureScreen(tempDir: URL? = nil) throws -> (path: URL, dir: URL) {
    let directory = try tempDir ?? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("skyfall-screen-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    let path = directory.appendingPathComponent("screen.png")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    process.arguments = ["-x", "-t", "png", path.path]
    do {
        try process.run()
    } catch {
        throw SkyfallError("could not start macOS screen capture")
    }
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw SkyfallError("macOS screen capture failed; check Screen Recording permission for this terminal")
    }
    return (path, directory)
}

func mimeGuess(_ path: URL) -> String {
    switch path.pathExtension.lowercased() {
    case "jpg", "jpeg": return "image/jpeg"
    case "png": return "image/png"
    default: return "application/octet-stream"
    }
}

// ---------------------------------------------------------------------------
// skyfall doctor
// ---------------------------------------------------------------------------

public func doctor(endpoint: String) async throws {
    let url = try localURL(endpoint: endpoint, suffix: "models")
    let (data, response) = try await localSession().data(from: url)
    guard let http = response as? HTTPURLResponse else {
        throw SkyfallError("could not reach LiteRT-LM on localhost; start it with --host 127.0.0.1")
    }
    let body = String(data: data, encoding: .utf8) ?? ""
    guard (200..<300).contains(http.statusCode) else {
        throw SkyfallError("LiteRT-LM returned \(http.statusCode): \(body)")
    }
    print("Local inference server is reachable. Models it reports:")
    let value = try JSON.parse(body)
    print(JSON.prettyString(value, sortedKeys: true))
}

// ---------------------------------------------------------------------------
// skyfall plan
// ---------------------------------------------------------------------------

public func plan(task: String, providedImage: URL?, endpoint: String, model: String) async throws {
    let planStarted = DispatchTime.now()
    if task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        throw SkyfallError("task must not be empty")
    }
    if model.lowercased().contains("cloud") {
        throw SkyfallError("cloud model names are disabled; choose a model installed in the local LiteRT-LM registry")
    }

    let imagePath: URL
    let imageDir: URL?
    if let providedImage {
        imagePath = providedImage
        imageDir = nil
    } else {
        let (path, dir) = try captureScreen()
        imagePath = path
        imageDir = dir
    }
    defer { if let imageDir { try? FileManager.default.removeItem(at: imageDir) } }
    let imageBytes = try Data(contentsOf: imagePath)
    let mime = mimeGuess(imagePath)
    let dataUrl = "data:\(mime);base64,\(imageBytes.base64EncodedString())"

    let url = try localURL(endpoint: endpoint, suffix: "chat/completions")
    // `json!` macro value: BTreeMap-sorted keys at every level.
    let request: JSONValue = .object([
        ("max_tokens", .int(120)),
        ("messages", .array([
            .object([
                ("content", .string("You are Skyfall, a local computer-use planner. Inspect the attached screenshot and plan only the next useful actions for the user's task. Reply with one action per line, using exactly this grammar: click X Y | type TEXT | press KEY | scroll up|down [COUNT] | done. Click coordinates use a 0-1000 grid over the image. Keep the plan short. Never claim an action was performed. Do not include markdown or commentary.")),
                ("role", .string("system")),
            ]),
            .object([
                ("content", .array([
                    .object([
                        ("text", .string(task)),
                        ("type", .string("text")),
                    ]),
                    .object([
                        ("image_url", .object([("url", .string(dataUrl))])),
                        ("type", .string("image_url")),
                    ]),
                ])),
                ("role", .string("user")),
            ]),
        ])),
        ("model", .string(model)),
        ("stream", .bool(true)),
        ("temperature", .int(0)),
    ])

    var bodyRequest = URLRequest(url: url)
    bodyRequest.httpMethod = "POST"
    bodyRequest.httpBody = Data(JSON.stringify(request).utf8)
    bodyRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")

    let requestStarted = DispatchTime.now()
    let (bytes, response) = try await localSession().bytes(for: bodyRequest)
    guard let http = response as? HTTPURLResponse else {
        throw SkyfallError("could not send the task to the local LiteRT-LM server")
    }
    if !(200..<300).contains(http.statusCode) {
        var body = Data()
        for try await byte in bytes { body.append(byte) }
        let text = String(data: body, encoding: .utf8) ?? ""
        throw SkyfallError("LiteRT-LM returned \(http.statusCode): \(text)")
    }

    print("Preview only — no mouse or keyboard input will be sent.\n")
    var responseText = ""
    var printedAny = false
    var firstToken: Double?

    // Minimal SSE; `[DONE]` ends.
    for try await line in bytes.lines {
        if line == "[DONE]" || line.hasPrefix("data: [DONE]") { break }
        guard let content = streamedText(in: line) else { continue }
        if firstToken == nil { firstToken = elapsedMsPublic(requestStarted) }
        if !printedAny {
            print("Proposed plan:")
            printedAny = true
        }
        print(content, terminator: "")
        fflush(__stdoutp)
        responseText += content
    }

    if !printedAny { throw SkyfallError("the local model returned no plan text") }
    if !responseText.hasSuffix("\n") { print() }
    print("\nOnly previewed. Input execution is not implemented.")
    if let firstToken {
        print(String(
            format: "Timing: first model text %.0f ms; full response %.0f ms; end-to-end %.0f ms.",
            firstToken,
            elapsedMsPublic(requestStarted),
            elapsedMsPublic(planStarted)
        ))
    }
}