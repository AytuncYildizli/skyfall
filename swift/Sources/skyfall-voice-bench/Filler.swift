import AppKit
import ArgumentParser
import Foundation
import SkyfallCore
import SkyfallSession
import SkyfallVoice

// ---------------------------------------------------------------------------
// filler - the round 10b filler gate's fixtures through the real session
// ---------------------------------------------------------------------------
//
// Every filler WAV (scripts/make_filler_wavs.sh from
// bench/voice/filler-manifest.json) is fed through RealSession's mic path at
// real time, like latency-e2e does: VAD closes a segment at every pause, the
// recognizer decodes each segment, and the request gate decides what becomes
// a request. The bench counts the requestStarted events each clip produced,
// compares the request texts (normalised) with the manifest's expectations,
// and measures the last request's speech end -> preview - the latency the
// join window adds on top of the plain pipeline.
//
// Round 11: `--manifest` points the bench at any WAV set with the natural
// manifest's schema (bench/natural/manifest.json) via `--wav-dir`,
// `--noises` and `--split`; the default is the filler manifest. Per file the
// results JSON now carries the final transcript, the request text the gate
// submitted, the cascade's stage and first action, and - when the manifest
// lists `acceptable_first_actions` - whether the first action is correct.
// ---------------------------------------------------------------------------

/// One file to feed: a manifest entry expanded with its noise variant.
struct FillerClip {
    var id: String
    var command: String
    var voice: String
    var noise: String
    var tree: String?
    var front: String?
    var fileURL: URL
    var expected: [String]
    var acceptable: [BenchAction]?
    /// The parent clip id when this is a follow-up; the bench skips the
    /// reset between the pair so the context carries over.
    var followUpOf: String? = nil
}

struct FillerPart: Decodable {
    let text: String
    let pauseAfterMs: Double
    enum CodingKeys: String, CodingKey {
        case text
        case pauseAfterMs = "pause_after_ms"
    }
}

struct FillerEntry: Decodable {
    let id: String
    let command: String
    let group: String
    let voice: String
    let rate: Double
    let parts: [FillerPart]
    let expectedRequests: [String]
    let tree: String?
    enum CodingKeys: String, CodingKey {
        case id, command, group, voice, rate, parts, tree
        case expectedRequests = "expected_requests"
    }
}

struct FillerManifest: Decodable {
    let entries: [FillerEntry]
}

/// One file's measured outcome: the requests the gate produced, the expected
/// texts, and the last request's speech end -> preview latency.
struct FillerFileResult: Sendable {
    var id: String
    var command: String
    var noise: String
    var expected: [String]
    var actual: [String]
    var speechEndToPreviewMs: Double?
    var timedOut: Bool
    /// The manifest's acceptable first actions (nil when it lists none).
    var acceptable: [BenchAction]?
    var record: UtteranceRecord?

    /// The first action the cascade proposed, in the neutral bench schema.
    var firstAction: BenchAction? { record?.decisionPlan?.first }

    /// The first action's correctness: nil when the manifest lists no
    /// acceptable actions, otherwise whether the proposal fulfils one.
    var decisionCorrect: Bool? {
        guard let acceptable, !acceptable.isEmpty else { return nil }
        guard let firstAction else { return false }
        return SkyfallCore.benchFirstActionCorrect(acceptable, firstAction)
    }

    /// The gate's output matches: same count, every text equal normalised
    /// (the recognizer's punctuation is not the assertion).
    var matches: Bool {
        guard expected.count == actual.count else { return false }
        return zip(expected, actual).allSatisfy {
            SkyfallVoice.normalizeText($0) == SkyfallVoice.normalizeText($1)
        }
    }

    var jsonValue: JSONValue {
        .object([
            ("id", .string(id)),
            ("command", .string(command)),
            ("noise", .string(noise)),
            ("expected_requests", .array(expected.map { .string($0) })),
            ("actual_requests", .array(actual.map { .string($0) })),
            ("match", .bool(matches)),
            ("final_text", record?.finalText?.jsonValue ?? .null),
            ("request_text", record?.requestText.map { JSONValue.string($0) } ?? .null),
            ("decision_stage", record?.decisionStage.map { JSONValue.string($0) } ?? .null),
            ("first_action", firstAction.map { $0.jsonValue } ?? .null),
            (
                "acceptable_first_actions",
                acceptable.map { actions in .array(actions.map { $0.jsonValue }) } ?? .null
            ),
            ("decision_correct", decisionCorrect.map { JSONValue.bool($0) } ?? .null),
            ("speech_end_to_preview_ms", speechEndToPreviewMs.map { .number($0) } ?? .null),
            ("timed_out", .bool(timedOut)),
        ])
    }
}

struct Filler: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "filler",
        abstract: "Feed the filler gate's WAV set through the real session and check what becomes a request."
    )

    @Option(help: "Results JSON path (absolute, or relative to the repo root).")
    var out: String?

    @Option(help: "VAD silence threshold in ms.")
    var vadSilenceMs: Double = 300

    @Option(help: "Speculative partial cadence in ms.")
    var partialIntervalMs: Double = 250

    @Option(help: "Seconds to wait after a filler-only clip for a leaked request.")
    var settleSeconds: Double = 6

    @Option(help: "Only the first N entries (both noises each).")
    var limit: Int = 0

    @Option(help: "Comma-separated entry ids to run (for re-runs).")
    var only: String = ""

    @Option(help: "Manifest: absolute, repo-relative, or cwd-relative. Default bench/voice/filler-manifest.json; pass bench/natural/manifest.json for the natural command set.")
    var manifest: String?

    @Option(help: "Directory the clip WAVs live in. Default: bench/voice/wavs for the filler manifest, the manifest's sibling wavs/ otherwise.")
    var wavDir: String?

    @Option(help: "Comma-separated noise variants to run, for the natural manifest (clean,pink).")
    var noises: String = "clean,pink"

    @Option(help: "Only entries of this split (dev/test) when the manifest carries splits.")
    var split: String?

    func resolve(_ path: String, root: URL) -> URL {
        path.hasPrefix("/") ? URL(fileURLWithPath: path) : root.appendingPathComponent(path)
    }

    /// The noise variants to run for the natural manifest.
    var noiseList: [String] {
        let parsed = noises.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
        }.filter { !$0.isEmpty }
        return parsed.isEmpty ? ["clean"] : parsed
    }

    func run() async throws {
        // The session walks the live AX tree and captures; CoreGraphics needs
        // the app first (CGS_REQUIRE_INIT), like the test suites do.
        _ = await MainActor.run { NSApplication.shared }
        let paths = BenchPaths()
        let resultsURL = resolve(out ?? "bench/voice/results-filler.json", root: paths.root)

        // The clips to feed: the filler manifest (round 10b item 1) or any
        // WAV set with the natural manifest's schema via --manifest.
        let clips: [FillerClip]
        if let manifest, !manifest.isEmpty {
            let manifestURL = resolveBenchPath(manifest, root: paths.root)
            let natural = try NaturalManifest.load(manifestURL)
            var entries = natural.filtered(split: split)
            if !only.isEmpty {
                let wanted = Set(only.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
                entries = entries.filter { wanted.contains($0.id) }
            }
            if limit > 0 { entries = Array(entries.prefix(limit)) }
            let dir: URL
            if let wavDir {
                dir = resolve(wavDir, root: paths.root)
            } else {
                // A manifest outside the repo: its sibling wavs/ directory.
                dir = manifestURL.deletingLastPathComponent().appendingPathComponent("wavs")
            }
            let noiseSet = noiseList
            clips = entries.flatMap { entry in
                noiseSet.map { noise in
                    FillerClip(
                        id: entry.id, command: entry.command, voice: entry.voice,
                        noise: noise, tree: entry.tree, front: entry.front,
                        fileURL: dir.appendingPathComponent(entry.wavFileName(noise: noise)),
                        expected: entry.expectedRequests,
                        acceptable: entry.acceptableFirstActions.isEmpty
                            ? nil : entry.acceptableFirstActions,
                        followUpOf: entry.followUpOf
                    )
                }
            }
        } else {
            let manifestURL = paths.root.appendingPathComponent("bench/voice/filler-manifest.json")
            let fillerManifest = try JSONDecoder().decode(
                FillerManifest.self, from: Data(contentsOf: manifestURL)
            )
            var entries = limit > 0 ? Array(fillerManifest.entries.prefix(limit)) : fillerManifest.entries
            if !only.isEmpty {
                let wanted = Set(only.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
                entries = entries.filter { wanted.contains($0.id) }
            }
            // Every entry, clean and pink noise - the script renders both.
            let dir = wavDir.map { resolve($0, root: paths.root) } ?? paths.wavDir
            clips = entries.flatMap { entry in
                ["clean", "pink"].map { noise in
                    FillerClip(
                        id: entry.id, command: entry.command, voice: entry.voice,
                        noise: noise, tree: entry.tree, front: nil,
                        fileURL: dir.appendingPathComponent(
                            "\(entry.id)-\(entry.voice.lowercased())-r0-\(noise).wav"
                        ),
                        expected: entry.expectedRequests, acceptable: nil
                    )
                }
            }
        }
        guard !clips.isEmpty else { throw SkyfallError("no clips to feed") }
        print("filler: \(clips.count) files, vad \(Int(vadSilenceMs)) ms, partials every \(Int(partialIntervalMs)) ms")

        // The real session: mic off (WAV replay feeds it), the fixture trees,
        // one model spawn reused across every file.
        let modelsRoot = paths.repoRoot.appendingPathComponent("models")
        let driver = RealSession(
            micEnabled: false, modelsRoot: modelsRoot, liveSettings: .showOnly(), voiceEngine: .parakeet
        )
        // The report compares request texts: keep the text.
        StageLog.shared.textOverride = true
        driver.vadSilenceMs = vadSilenceMs
        driver.partialIntervalMs = partialIntervalMs
        let session = SkyfallSession(driver: driver)
        _ = try await driver.prepareVoice()
        let model = try spawnModel(
            model: modelsRoot.appendingPathComponent(SkyfallCore.LITERT_MODEL_FILENAME),
            litertLib: nil, dispatchDir: nil
        )
        driver.modelOverride = model

        // The event consumer: every request the gate produced, and the
        // preview handoff (the renderer's notePreviewRendered). A request
        // waiting on confirmation is confirmed, as in latency-e2e, so it
        // does not stay active and eat the next clip's final.
        final class RequestTap: @unchecked Sendable {
            let lock = NSLock()
            var texts: [String] = []
            func note(_ text: String) {
                lock.lock()
                texts.append(text)
                lock.unlock()
            }
            func count() -> Int {
                lock.lock()
                defer { lock.unlock() }
                return texts.count
            }
            func since(_ count: Int) -> [String] {
                lock.lock()
                defer { lock.unlock() }
                return Array(texts.suffix(from: min(count, texts.count)))
            }
        }
        let tap = RequestTap()
        let consumer = Task.detached {
            for await event in session.events {
                if case .requestStarted(_, let text) = event {
                    tap.note(text)
                } else if case .proposedAction = event {
                    driver.notePreviewRendered()
                    driver.confirmPendingRequest()
                }
            }
        }

        var results = [FillerFileResult]()
        for clip in clips {
            driver.treeFileOverride = clip.tree.map { resolveBenchPath($0, root: paths.root) }
            driver.frontAppOverride = clip.front.map { FrontAppInfo(name: $0, bundleId: nil) }
            // A follow-up clip continues its parent's request: the reset is
            // skipped so the front app and the recent decision carry over.
            if clip.followUpOf == nil {
                await driver.resetVoiceState()
            }
            let requestsBefore = tap.count()
            let recordsBefore = driver.completedTimelineRecords.count

            let wav = try WavFile.readMono16k(clip.fileURL)
            let pacer = ChunkPacer(onChunk: { chunk, _ in driver.injectAudio(samples: Array(chunk)) })
            _ = pacer.run(wav.samples)
            // The feed ends like a mic turning off: flush the VAD tail.
            await driver.endOfAudio()

            // The requests run after the feed ends. A clip with expected
            // requests waits for each requestStarted, then for the timeline
            // to seal; a filler-only clip waits out the settle window, so a
            // leaked request has time to surface.
            var timedOut = false
            let deadline = uptimeMs() + 30_000
            while tap.count() - requestsBefore < clip.expected.count, uptimeMs() < deadline {
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            if tap.count() - requestsBefore < clip.expected.count { timedOut = true }
            if clip.expected.isEmpty {
                try await Task.sleep(nanoseconds: UInt64(settleSeconds * 1_000_000_000))
            } else {
                // Every request seals exactly one timeline when it exits, so
                // the clip is sealed when all its requests have.
                let sealDeadline = uptimeMs() + 15_000
                let wanted = recordsBefore + clip.expected.count
                while driver.completedTimelineRecords.count < wanted, uptimeMs() < sealDeadline {
                    try await Task.sleep(nanoseconds: 25_000_000)
                }
            }
            let actual = tap.since(requestsBefore)
            // The last seal of the clip: a two-request clip seals two
            // timelines, and the measured one is the last request's.
            let record = driver.completedTimelineRecords.dropFirst(recordsBefore).last
            let latency: Double?
            if let record, let end = record.speechEndMs, let preview = record.previewShownMs {
                latency = preview - end
            } else {
                latency = nil
            }
            let result = FillerFileResult(
                id: clip.id, command: clip.command, noise: clip.noise,
                expected: clip.expected, actual: actual,
                speechEndToPreviewMs: latency, timedOut: timedOut,
                acceptable: clip.acceptable, record: record
            )
            results.append(result)
            print(String(
                format: "%@/%d  %@  %@  expected %d  got %d  %@  preview %@  %@",
                clip.id, clips.count, clip.noise,
                String(clip.command.prefix(30)),
                result.expected.count, result.actual.count,
                result.matches ? "match" : "DIFF",
                latency.map { String(format: "%.0f ms", $0) } ?? "—",
                result.decisionCorrect.map { $0 ? "ok" : "wrong" } ?? "—"
            ))
        }
        consumer.cancel()

        // Round 11b item 6: settle the warm model before the process exits -
        // a warm load tearing down inside exit raced it (Abort trap: 6).
        await driver.finishWarming()

        // The summary: the gate's pass rate and the latency the join window
        // adds over the single-request clips.
        let passed = results.filter { $0.matches }.count
        let latencies = results.filter { $0.expected.count == 1 }.compactMap { $0.speechEndToPreviewMs }
        // The decision check: how many files the manifest graded, and how
        // many of those the first action fulfilled.
        let graded = results.filter { $0.decisionCorrect != nil }
        let decisionCorrectCount = graded.filter { $0.decisionCorrect == true }.count
        func summarize(_ values: [Double]) -> JSONValue {
            guard !values.isEmpty else { return .null }
            return .object([
                ("median_ms", .number(median(values))),
                ("p95_ms", .number(percentile(values, 0.95))),
                ("n", .int(values.count)),
            ])
        }

        let document: JSONValue = .object([
            ("args", .object([
                ("manifest", .string(manifest ?? "bench/voice/filler-manifest.json")),
                ("wav_dir", .string(wavDir ?? "bench/voice/wavs")),
                ("noises", .string(noises)),
                ("split", split.map { JSONValue.string($0) } ?? .null),
                ("vad_silence_ms", .number(vadSilenceMs)),
                ("partial_interval_ms", .number(partialIntervalMs)),
                ("settle_seconds", .number(settleSeconds)),
                ("limit", .int(limit)),
            ])),
            ("machine", .object([
                ("machine", .string(cpuBrand())),
                ("os", .string(ProcessInfo.processInfo.operatingSystemVersionString)),
                ("cores", .int(ProcessInfo.processInfo.activeProcessorCount)),
                ("date", .string(isoDate())),
            ])),
            ("summary", .object([
                ("files", .int(results.count)),
                ("passed", .int(passed)),
                ("failed", .int(results.count - passed)),
                ("timed_out", .int(results.filter { $0.timedOut }.count)),
                ("speech_end_to_preview_ms", summarize(latencies)),
                ("graded", .int(graded.count)),
                ("decision_correct", .int(decisionCorrectCount)),
                ("decision_wrong", .int(graded.count - decisionCorrectCount)),
            ])),
            ("files", .array(results.map { $0.jsonValue })),
        ])
        try JSON.stringify(document, sortedKeys: true).write(
            to: resultsURL, atomically: true, encoding: .utf8
        )
        print("wrote \(resultsURL.path)")
        print(String(format: "%d/%d clips match the expected requests", passed, results.count))
        if !graded.isEmpty {
            print(String(format: "first action: %d/%d correct", decisionCorrectCount, graded.count))
        }

        // The table.
        print("")
        print(String(format: "%-12@ %-6@ %8@ %8@ %6@ %10@", "file", "noise", "expected", "got", "match", "preview"))
        for result in results {
            print(String(
                format: "%-12@ %-6@ %8d %8d %6@ %10@",
                result.id, result.noise, result.expected.count, result.actual.count,
                result.matches ? "yes" : "no",
                result.speechEndToPreviewMs.map { String(format: "%.0f", $0) } ?? "—"
            ))
        }
    }
}