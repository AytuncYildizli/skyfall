import AppKit
import CryptoKit
import Foundation
import Network
import SkyfallCore
import SkyfallOnboarding

// ---------------------------------------------------------------------------
// OnboardingAutopilot — the scripted fresh-user run behind the debug-only
// --onboarding-autopilot launch flag.
//
// It walks Welcome → Download → Prepare → Permissions without a user: a tiny
// fake model served from a loopback test server (a fake lock via
// SKYFALL_MODELS_LOCK, never the real 3.2 GB file), the same download loop
// the step's button runs, the prepare step skipped for the fake model, and
// the live permission snapshot logged. Every step's state goes to stdout;
// the run exits at the Permissions step.
//
// The gate: a release assembly refuses the flag unless SKYFALL_DEBUG=1 is
// set (build_app.sh records the assembly mode in Info.plist).
// ---------------------------------------------------------------------------

@MainActor
enum OnboardingAutopilot {
    /// Debug-only: available in debug assemblies, and in release builds only
    /// with SKYFALL_DEBUG=1.
    static var allowed: Bool {
        if ProcessInfo.processInfo.environment["SKYFALL_DEBUG"] == "1" { return true }
        if let configuration = Bundle.main.object(forInfoDictionaryKey: "SkyfallBuildConfiguration") as? String {
            return configuration != "release"
        }
        return true // an unbundled development binary
    }

    /// Start the loopback test server, write the fake lock and point
    /// SKYFALL_MODELS_LOCK at it (the controller reads the env on init).
    /// Returns the server so the caller keeps it alive.
    static func installFakeModel() throws -> AutopilotModelServer {
        let body = Data((0..<2_000_000).map { _ in UInt8.random(in: 0...255) })
        let server = try AutopilotModelServer(body: body)
        let sha = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        let lock = """
        [model]
        id: autopilot-model
        name: Autopilot test model
        dest: autopilot-model.bin
        url: http://127.0.0.1:\(server.port)/autopilot-model.bin
        sha256: \(sha)
        bytes: \(body.count)
        license: Test only (autopilot)
        license_url: https://example.com
        gated: false
        """
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("skyfall-autopilot-\(ProcessInfo.processInfo.processIdentifier).lock")
        try lock.write(to: url, atomically: true, encoding: .utf8)
        setenv("SKYFALL_MODELS_LOCK", url.path, 1)
        log("fake lock at \(url.path); test server on 127.0.0.1:\(server.port)")
        return server
    }

    /// The scripted walk. Exits 0 at the Permissions step, 1 on failure.
    static func run(controller: OnboardingController) async {
        let state = controller.state
        func summary() -> String {
            let done = OnboardingStep.allCases
                .filter { state.completed.contains($0.rawValue) }
                .map(\.title)
            return done.isEmpty ? "completed=[none]" : "completed=[\(done.joined(separator: ", "))]"
        }
        func statusLabel(_ status: DownloadArtifactStatus) -> String {
            switch status {
            case .pending: return "pending"
            case .running: return "running"
            case .verified: return "verified"
            case .failed(let message): return "failed (\(message))"
            }
        }

        log("launch: opening at the first incomplete step; \(summary())")

        // Welcome: the Continue the footer button would run.
        state.markComplete(.welcome)
        log("step=welcome: done (\(summary()))")

        // Download: accept the terms (the record), then the same loop the
        // step's button runs — against the loopback server.
        let selected = controller.artifacts(includeVoice: false)
        state.setAcceptedTerms(true)
        log("step=download: terms accepted; downloading \(selected.count) artifact(s)")
        let result = await controller.runDownloads(artifacts: selected)
        for artifact in selected {
            let status = state.downloadStatuses[artifact.id] ?? .pending
            log("step=download: \(artifact.id) → \(statusLabel(status))")
        }
        guard result.verified else {
            log("step=download: FAILED — \(String(describing: result.error))")
            exit(1)
        }
        state.markComplete(.download)
        log("step=download: done (\(summary()))")

        // Prepare: the fake model has no Core AI compile to warm, so the
        // step is skippable; a real model would run the warm-up decide.
        if controller.lock.model.first?.dest == SkyfallCore.LITERT_MODEL_FILENAME {
            log("step=prepare: running the warm-up")
            do {
                let outcome = try await controller.prepare { message in
                    log("step=prepare: \(message)")
                }
                log(String(
                    format: "step=prepare: load %.1f s · warm-up %.0f ms",
                    outcome.loadMs / 1000, outcome.decideMs
                ))
            } catch {
                log("step=prepare: FAILED — \(error)")
                exit(1)
            }
        } else {
            log("step=prepare: skipped (fake model, no compile to warm)")
        }
        state.setPrepareDone(true)
        state.markComplete(.prepare)
        log("step=prepare: done (\(summary()))")

        // Permissions: log the live snapshot; the run ends at this step.
        let snapshot = controller.permissions.snapshot()
        log("step=permissions: accessibility=\(snapshot.accessibility) screenRecording=\(snapshot.screenRecording) microphone=\(snapshot.microphone)")
        log("done: reached the permissions step")
        exit(0)
    }

    /// stdout, unbuffered, so the log keeps its order through a pipe.
    /// Nonisolated: the prepare progress callback reports from a detached
    /// task.
    nonisolated private static func log(_ line: String) {
        FileHandle.standardOutput.write(Data("[autopilot] \(line)\n".utf8))
    }
}

// ---------------------------------------------------------------------------
// AutopilotModelServer — a tiny loopback HTTP/1.1 server: one in-memory body
// served for any GET on 127.0.0.1, `Range: bytes=<n>-` answered with 206.
// The download step then exercises the real fetch path (progress, verify,
// install) against a local test server instead of Hugging Face.
// ---------------------------------------------------------------------------

final class AutopilotModelServer: @unchecked Sendable {
    private let listener: NWListener
    private let body: Data
    private let queue = DispatchQueue(label: "io.github.pyckamil.skyfall.autopilot")

    /// The bound port, known once the listener is ready.
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    init(body: Data) throws {
        self.body = body
        listener = try NWListener(using: .tcp)
        listener.newConnectionHandler = { [weak self] connection in
            self?.serve(connection)
        }
        listener.start(queue: queue)
        let deadline = Date().addingTimeInterval(5)
        while listener.state != .ready, Date() < deadline {
            if case .failed = listener.state { break }
            Thread.sleep(forTimeInterval: 0.005)
        }
        guard listener.state == .ready else {
            throw NSError(
                domain: "SkyfallAutopilot", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "the loopback server did not bind"]
            )
        }
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        let head = HeadBuffer()
        @Sendable func pump() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, error in
                if let data, !data.isEmpty {
                    head.append(data)
                    if head.hasHeaderEnd {
                        self.respond(on: connection, head: head.snapshot)
                        return
                    }
                    pump()
                    return
                }
                if error != nil { connection.cancel() }
            }
        }
        pump()
    }

    /// Accumulates the request head bytes across receives.
    private final class HeadBuffer: @unchecked Sendable {
        private var data = Data()
        private let headerEnd = Data("\r\n\r\n".utf8)
        func append(_ chunk: Data) { data.append(chunk) }
        var hasHeaderEnd: Bool { data.range(of: headerEnd) != nil }
        var snapshot: Data { data }
    }

    private func respond(on connection: NWConnection, head: Data) {
        let text = String(data: head, encoding: .utf8) ?? ""
        var status = "200 OK"
        var slice = body[...]
        var contentRange: String?
        if let rangeLine = text.components(separatedBy: "\r\n")
            .first(where: { $0.lowercased().hasPrefix("range:") }),
           let value = rangeLine.split(separator: ":", maxSplits: 1).last
            .map(String.init)?
            .trimmingCharacters(in: .whitespaces),
           value.hasPrefix("bytes=") {
            let rest = value.dropFirst(6)
            if let dash = rest.firstIndex(of: "-"),
               let start = Int(rest[rest.startIndex..<dash]),
               start > 0, start < body.count {
                status = "206 Partial Content"
                slice = body[UInt64(start)...]
                contentRange = "bytes \(start)-\(body.count - 1)/\(body.count)"
            }
        }
        var header = "HTTP/1.1 \(status)\r\nContent-Type: application/octet-stream\r\nContent-Length: \(slice.count)\r\nConnection: close\r\n"
        if let contentRange { header += "Content-Range: \(contentRange)\r\n" }
        header += "\r\n"
        var payload = Data(header.utf8)
        payload.append(slice)
        connection.send(
            content: payload,
            contentContext: .defaultMessage,
            isComplete: true,
            completion: .contentProcessed { _ in connection.cancel() }
        )
    }
}