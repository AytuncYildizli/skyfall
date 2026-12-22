import AppKit
import ArgumentParser
import Foundation
import SkyfallCore
import SkyfallSession
import SkyfallVoice

// ---------------------------------------------------------------------------
// latency-e2e — the paced WAV set through the real session pipeline
// ---------------------------------------------------------------------------
//
// Each fixture WAV is fed through RealSession's mic path (injectAudio) at
// real time by the ChunkPacer; VAD, the recognizer, the stop words, the
// request pipeline and the cascade all run as they do live. The session's
// utterance timeline records every anchor; the bench consumes the events and
// reports the handoff (proposedAction -> notePreviewRendered).
//
// Round 11: `--manifest` points the bench at the natural-command set
// (bench/natural/manifest.json) with `--wav-dir`, `--noises` and `--split`;
// the default manifest is the voice accuracy set. Per clip the results JSON
// now carries the request text the gate submitted, the cascade's stage and
// plan (on the record), the first action, and - when the manifest lists
// `acceptable_first_actions` - whether the first action is correct.
// ---------------------------------------------------------------------------

/// One clip to feed: a manifest entry expanded with its noise variant, the
/// tree and front app it assumes, and the first actions that would count.
struct E2EClip {
    var id: String
    var command: String
    var group: String
    var voice: String
    var noise: String
    var tree: String?
    var front: String?
    var fileURL: URL
    var acceptable: [BenchAction]?
    /// The parent clip id when this is a follow-up; the bench skips the
    /// reset between the pair so the context carries over.
    var followUpOf: String? = nil
}

/// One file's measured timeline: anchors, deltas and stage timings.
struct E2EFileResult: Sendable {
    var id: String
    var command: String
    var group: String
    var voice: String
    var noise: String
    var tree: String?
    var front: String?
    /// The manifest's acceptable first actions (nil when it lists none).
    var acceptable: [BenchAction]?
    var finalText: TextMark?
    var record: UtteranceRecord?
    var timedOut: Bool

    /// The first action the cascade proposed, in the neutral bench schema.
    var firstAction: BenchAction? { record?.decisionPlan?.first }

    /// The first action's correctness: nil when the manifest lists no
    /// acceptable actions, otherwise whether the proposal fulfils one.
    var decisionCorrect: Bool? {
        guard let acceptable, !acceptable.isEmpty else { return nil }
        guard let firstAction else { return false }
        return SkyfallCore.benchFirstActionCorrect(acceptable, firstAction)
    }

    private func delta(_ end: Double?, _ start: Double?) -> Double? {
        guard let end, let start else { return nil }
        return end - start
    }

    /// The measured deltas in ms (nil when an anchor is missing).
    var deltas: [(String, Double?)] {
        guard let record else { return [] }
        return [
            ("endpoint", delta(record.endpointMs, record.speechEndMs)),
            ("final", delta(record.finalMs, record.endpointMs)),
            ("decision_start", delta(record.decisionStartMs, record.finalMs)),
            ("decision", delta(record.decisionReadyMs, record.decisionStartMs)),
            ("preview", delta(record.previewShownMs, record.decisionReadyMs)),
            ("speech_end_to_preview", delta(record.previewShownMs, record.speechEndMs)),
            ("total", delta(record.previewShownMs, record.speechStartMs)),
        ]
    }

    var jsonValue: JSONValue {
        var fields: [(String, JSONValue)] = [
            ("id", .string(id)),
            ("command", .string(command)),
            ("group", .string(group)),
            ("voice", .string(voice)),
            ("noise", .string(noise)),
            ("tree", tree.map { JSONValue.string($0) } ?? .null),
            ("front", front.map { JSONValue.string($0) } ?? .null),
            ("timed_out", .bool(timedOut)),
            ("final_text", finalText?.jsonValue ?? .null),
            ("first_action", firstAction.map { $0.jsonValue } ?? .null),
            (
                "acceptable_first_actions",
                acceptable.map { actions in .array(actions.map { $0.jsonValue }) } ?? .null
            ),
            ("decision_correct", decisionCorrect.map { JSONValue.bool($0) } ?? .null),
        ]
        let anchors: [(String, Double?)]
        if let record {
            anchors = [
                ("speech_start_ms", record.speechStartMs),
                ("speech_end_ms", record.speechEndMs),
                ("stable_ms", record.stableMs),
                ("endpoint_ms", record.endpointMs),
                ("final_ms", record.finalMs),
                ("final_decode_ms", record.finalDecodeMs),
                ("decision_start_ms", record.decisionStartMs),
                ("decision_ready_ms", record.decisionReadyMs),
                ("preview_shown_ms", record.previewShownMs),
            ]
        } else {
            anchors = [
                ("speech_start_ms", nil), ("speech_end_ms", nil), ("stable_ms", nil),
                ("endpoint_ms", nil), ("final_ms", nil), ("final_decode_ms", nil),
                ("decision_start_ms", nil), ("decision_ready_ms", nil),
                ("preview_shown_ms", nil),
            ]
        }
        fields.append((
            "anchors_ms",
            .object(anchors.map { ($0.0, $0.1.map { JSONValue.number($0) } ?? .null) })
        ))
        fields.append((
            "deltas_ms",
            .object(deltas.map { ($0.0, $0.1.map { JSONValue.number($0) } ?? .null) })
        ))
        fields.append((
            "partials",
            .array((record?.partials ?? []).map { $0.jsonValue })
        ))
        fields.append(("stages", record?.stages?.jsonValue ?? .null))
        fields.append((
            "speculation",
            record?.speculation.map { JSONValue.string($0) } ?? .null
        ))
        fields.append((
            "speculation_differs",
            record?.speculationDiffers.map { JSONValue.bool($0) } ?? .null
        ))
        return .object(fields)
    }
}

/// The idle probe's readings: they cross the detached sampler's boundary.
final class IdleReadings: @unchecked Sendable {
    let lock = NSLock()
    var values: [(cpuMs: Double, wallMs: Double, rss: Double, footprint: Double)] = []
}

struct E2E: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "latency-e2e",
        abstract: "Feed the paced WAV set through the real session pipeline and record the stage timeline."
    )

    @Option(help: "Results JSON path (absolute, or relative to the repo root).")
    var out: String?

    @Option(help: "Seconds of silence for the continuous-listening CPU/RSS probe.")
    var idleSeconds: Double = 10

    @Option(help: "Seconds of speech for the speaking CPU/RSS probe (0 to skip).")
    var speakingSeconds: Double = 5

    @Option(help: "VAD silence threshold in ms (200 with the early endpoint).")
    var vadSilenceMs: Double = 300

    @Option(help: "Speculative partial cadence in ms.")
    var partialIntervalMs: Double = 250

    @Flag(help: "Early endpoint: close the segment on a stable complete partial (round 10 phase 2).")
    var earlyEndpoint: Bool = false

    @Flag(help: "Speculative decide from the stable partial (round 10 phase 2).")
    var speculation: Bool = false

    @Flag(help: "Round 11, section D: the session warms the model itself (as the app does when listening starts) and the bench hands it none, so the first request measures the warm path.")
    var warmModel: Bool = false

    @Option(help: "Measurement set: the paced latency set, or the manifest's accuracy set (every fixture).")
    var set: String = "latency"

    @Option(help: "Only the first N files (quick runs).")
    var limit: Int = 0

    @Option(help: "Manifest: absolute, repo-relative, or cwd-relative. Default bench/voice/manifest.json (the voice set); pass bench/natural/manifest.json for the natural command set.")
    var manifest: String?

    @Option(help: "Directory the clip WAVs live in. Default: bench/voice/wavs for the voice manifest, the manifest's sibling wavs/ otherwise.")
    var wavDir: String?

    @Option(help: "Comma-separated noise variants to run, for the natural manifest (clean,pink).")
    var noises: String = "clean,pink"

    @Option(help: "Only entries of this split (dev/test) when the manifest carries splits.")
    var split: String?

    func resolve(_ path: String, root: URL) -> URL {
        path.hasPrefix("/") ? URL(fileURLWithPath: path) : root.appendingPathComponent(path)
    }

    /// Expand the manifest into the clips to feed, one per (entry, noise),
    /// noise on the outside: every noise variant replays a follow-up pair as
    /// its own conversation, so the second noise never inherits the first
    /// noise's follow-up record.
    func buildClips(paths: BenchPaths) throws -> [E2EClip] {
        let noiseList = noises.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
        }.filter { !$0.isEmpty }
        if let manifest, !manifest.isEmpty {
            let manifestURL = resolveBenchPath(manifest, root: paths.root)
            let natural = try NaturalManifest.load(manifestURL)
            let entries = natural.filtered(split: split)
            let dir: URL
            if let wavDir {
                dir = resolveBenchPath(wavDir, root: paths.root)
            } else {
                // A manifest outside the repo: its sibling wavs/ directory.
                dir = manifestURL.deletingLastPathComponent().appendingPathComponent("wavs")
            }
            let noiseSet = noiseList.isEmpty ? ["clean"] : noiseList
            return noiseSet.flatMap { noise in
                entries.map { entry in
                    E2EClip(
                        id: entry.id, command: entry.command, group: entry.group,
                        voice: entry.voice, noise: noise,
                        tree: entry.tree ?? "bench/everyday/finder_tree.txt",
                        front: entry.front,
                        fileURL: dir.appendingPathComponent(entry.wavFileName(noise: noise)),
                        acceptable: entry.acceptableFirstActions.isEmpty
                            ? nil : entry.acceptableFirstActions,
                        followUpOf: entry.followUpOf
                    )
                }
            }
        }
        // The voice set: every entry already names its file and noise variant.
        let voiceManifest = try VoiceManifest.load(paths.manifestFile)
        var specsByText = [String: CommandSpec]()
        for spec in commandSpecs() { specsByText[spec.text] = spec }
        let all: [ManifestEntry]
        if set == "accuracy" {
            // The round 6 accuracy set: every fixture, every voice.
            all = voiceManifest.entries
        } else {
            guard let first = voiceManifest.entries.first else { return [] }
            all = voiceManifest.entries.filter {
                $0.voice == first.voice && $0.ratePercent == first.ratePercent
                    && ($0.noise == "clean" || $0.noise == "pink")
            }
        }
        let picked: [ManifestEntry]
        if noiseList.isEmpty {
            picked = all
        } else {
            let noiseSet = Set(noiseList)
            picked = all.filter { noiseSet.contains($0.noise) }
        }
        let limited = limit > 0 ? Array(picked.prefix(limit)) : picked
        let dir = wavDir.map { resolve($0, root: paths.root) } ?? paths.wavDir
        return limited.map { entry in
            let spec = specsByText[entry.command]
            return E2EClip(
                id: entry.id, command: entry.command, group: entry.group,
                voice: entry.voice, noise: entry.noise, tree: spec?.tree, front: nil,
                fileURL: dir.appendingPathComponent(entry.file), acceptable: nil
            )
        }
    }

    func run() async throws {
        // The session walks the live AX tree and captures; CoreGraphics needs
        // the app first (CGS_REQUIRE_INIT), like the test suites do.
        _ = await MainActor.run { NSApplication.shared }
        let paths = BenchPaths()
        let resultsURL = resolve(out ?? "bench/voice/results-latency-e2e.json", root: paths.root)
        let clips = try buildClips(paths: paths)
        guard !clips.isEmpty else { throw SkyfallError("no clips to feed") }

        let modelsRoot = paths.repoRoot.appendingPathComponent("models")
        print("latency-e2e: \(clips.count) files, vad \(Int(vadSilenceMs)) ms, partials every \(Int(partialIntervalMs)) ms")

        // The real session: mic off (WAV replay feeds it), the fixture trees,
        // one model spawn reused across every file.
        let driver = RealSession(
            micEnabled: false, modelsRoot: modelsRoot, liveSettings: .showOnly(), voiceEngine: .parakeet
        )
        // The cutoff report compares finals against commands: keep the text.
        StageLog.shared.textOverride = true
        driver.vadSilenceMs = vadSilenceMs
        driver.partialIntervalMs = partialIntervalMs
        driver.earlyEndpoint = earlyEndpoint
        driver.speculativeDecide = speculation
        let session = SkyfallSession(driver: driver)
        _ = try await driver.prepareVoice()
        if warmModel {
            driver.warmModel()
        } else {
            let model = try spawnModel(
                model: modelsRoot.appendingPathComponent(SkyfallCore.LITERT_MODEL_FILENAME),
                litertLib: nil, dispatchDir: nil
            )
            driver.modelOverride = model
        }

        // The event consumer: the finals the pipeline saw, and the preview
        // handoff (the renderer's notePreviewRendered).
        final class EventTap: @unchecked Sendable {
            let lock = NSLock()
            var finals: [String] = []
            var finalCount = 0
            func noteFinal(_ text: String) {
                lock.lock()
                finals.append(text)
                finalCount += 1
                lock.unlock()
            }
            func count() -> Int {
                lock.lock()
                defer { lock.unlock() }
                return finalCount
            }
            func since(_ count: Int) -> [String] {
                lock.lock()
                defer { lock.unlock() }
                return Array(finals.suffix(from: min(count, finals.count)))
            }
        }
        let tap = EventTap()
        let consumer = Task.detached {
            for await event in session.events {
                if case .transcriptFinal(let text) = event {
                    tap.noteFinal(text)
                } else if case .proposedAction = event {
                    driver.notePreviewRendered()
                    // Preview-only bench: nobody presses confirm, and a
                    // request waiting on confirmation would otherwise stay
                    // active and eat the next file's final transcript.
                    driver.confirmPendingRequest()
                }
            }
        }

        // Idle probe: continuous listening over silence, sampled every 250 ms.
        var idle: JSONValue?
        if idleSeconds > 0 {
            idle = try await idleProbe(driver: driver, seconds: idleSeconds)
        }

        // Speaking probe: one utterance's samples at real time, sampled every
        // 250 ms - the listening cost while speech runs (round 10b item 2).
        var speaking: JSONValue?
        if speakingSeconds > 0, let first = clips.first {
            let requestsBefore = tap.count()
            let sealsBefore = driver.completedTimelineRecords.count
            let wav = try WavFile.readMono16k(first.fileURL)
            speaking = try await speakingProbe(
                driver: driver, seconds: speakingSeconds, samples: wav.samples
            )
            // The probe's audio goes through the pipeline like a mic: let any
            // request it started finish and seal, so the file loop starts from
            // a quiet session.
            await driver.endOfAudio()
            let started = tap.count() - requestsBefore
            let deadline = uptimeMs() + 20_000
            while driver.completedTimelineRecords.count < sealsBefore + started,
                uptimeMs() < deadline
            {
                try await Task.sleep(nanoseconds: 25_000_000)
            }
        }

        var results = [E2EFileResult]()
        // Sidecar: one JSON line per finished file, appended as each completes,
        // so a run killed before the final write still leaves its work on disk.
        let sidecarURL = URL(fileURLWithPath: resultsURL.path + ".jsonl")
        FileManager.default.createFile(atPath: sidecarURL.path, contents: nil)
        let sidecar = try FileHandle(forWritingTo: sidecarURL)
        for clip in clips {
            driver.treeFileOverride = clip.tree.map { resolveBenchPath($0, root: paths.root) }
            driver.frontAppOverride = clip.front.map { FrontAppInfo(name: $0, bundleId: nil) }
            // A follow-up clip continues its parent's request: the reset is
            // skipped so the front app and the recent decision carry over.
            if clip.followUpOf == nil {
                await driver.resetVoiceState()
            }
            let expectedRecords = driver.completedTimelineRecords.count + 1

            let wav = try WavFile.readMono16k(clip.fileURL)
            let pacer = ChunkPacer(onChunk: { chunk, _ in driver.injectAudio(samples: Array(chunk)) })
            _ = pacer.run(wav.samples)
            // The feed ends like a mic turning off: flush the VAD tail so a
            // fixture that ends before the silence threshold still closes.
            await driver.endOfAudio()

            // The request runs after the feed ends; wait for the timeline to
            // seal (the preview grace adds up to a second).
            let deadline = uptimeMs() + 60_000
            while driver.completedTimelineRecords.count < expectedRecords, uptimeMs() < deadline {
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            let sealed = driver.completedTimelineRecords.count >= expectedRecords
            let record = sealed ? driver.completedTimelineRecords.last : nil
            let result = E2EFileResult(
                id: clip.id, command: clip.command, group: clip.group,
                voice: clip.voice, noise: clip.noise, tree: clip.tree, front: clip.front,
                acceptable: clip.acceptable,
                finalText: record?.finalText, record: record, timedOut: !sealed
            )
            results.append(result)
            let line = JSON.stringify(.array([result.jsonValue]), sortedKeys: true)
            try sidecar.write(contentsOf: Data(line.utf8) + Data([0x0A]))

            let total = result.deltas.first { $0.0 == "total" }?.1
            print(String(
                format: "%@/%d  %@  %@  total %@  decision %@  preview %@  %@",
                clip.id, clips.count, String(clip.command.prefix(24)), clip.noise,
                total.map { String(format: "%.0f ms", $0) } ?? "—",
                result.deltas.first { $0.0 == "decision" }?.1.map { String(format: "%.0f ms", $0) } ?? "—",
                result.deltas.first { $0.0 == "preview" }?.1.map { String(format: "%.0f ms", $0) } ?? "—",
                result.decisionCorrect.map { $0 ? "ok" : "wrong" } ?? "—"
            ))
        }
        consumer.cancel()

        // Round 11b item 6: settle the warm model before the process exits -
        // a warm load tearing down inside exit raced it (Abort trap: 6).
        await driver.finishWarming()

        // The summary: median and p95 across files, per delta and per stage.
        func summarize(_ key: String, _ values: [Double?]) -> JSONValue {
            let present = values.compactMap { $0 }
            guard !present.isEmpty else { return .null }
            return .object([
                ("median_ms", .number(median(present))),
                ("p95_ms", .number(percentile(present, 0.95))),
                ("n", .int(present.count)),
            ])
        }
        let deltaKeys = ["endpoint", "final", "decision_start", "decision", "preview",
            "speech_end_to_preview", "total"]
        var medianDeltas = [(String, JSONValue)]()
        var p95Deltas = [(String, JSONValue)]()
        for key in deltaKeys {
            let values = results.map { result in result.deltas.first { $0.0 == key }?.1 }
            medianDeltas.append((key, summarize(key, values)))
            p95Deltas.append((key, summarize(key, values)))
        }
        // The speculation outcomes: how many stable partials speculated, and
        // how the finals resolved them.
        var speculationCounts = results.reduce(into: [String: Int]()) { counts, result in
            guard let outcome = result.record?.speculation else { return }
            counts[outcome, default: 0] += 1
        }
        // Discarded speculations that would have shown a different decision:
        // the count the overlay must never display.
        let differsAfterMiss = results.filter {
            $0.record?.speculation == "miss" && $0.record?.speculationDiffers == true
        }.count
        speculationCounts["differs_after_miss"] = differsAfterMiss
        let stageKeys = ["loadMs", "axWalkMs", "ruleMs", "prepareMs", "decideMs", "routeMs",
            "safetyMs", "verifyMs", "captureMs", "groundMs", "answerMs", "totalMs"]
        var stageMedians = [(String, JSONValue)]()
        for key in stageKeys {
            let values = results.compactMap { result -> Double? in
                guard let stages = result.record?.stages else { return nil }
                switch key {
                case "loadMs": return stages.loadMs
                case "axWalkMs": return stages.axWalkMs
                case "ruleMs": return stages.ruleMs
                case "prepareMs": return stages.prepareMs
                case "decideMs": return stages.decideMs
                case "routeMs": return stages.routeMs
                case "safetyMs": return stages.safetyMs
                case "verifyMs": return stages.verifyMs
                case "captureMs": return stages.captureMs
                case "groundMs": return stages.groundMs
                case "answerMs": return stages.answerMs
                default: return stages.totalMs
                }
            }
            stageMedians.append((key, summarize(key, values)))
        }

        // The decision check: how many clips the manifest graded, and how
        // many of those the first action fulfilled.
        let graded = results.filter { $0.decisionCorrect != nil }
        let decisionCorrectCount = graded.filter { $0.decisionCorrect == true }.count

        let document: JSONValue = .object([
            ("args", .object([
                ("manifest", .string(manifest ?? "bench/voice/manifest.json")),
                ("wav_dir", .string(wavDir ?? "bench/voice/wavs")),
                ("noises", .string(noises)),
                ("split", split.map { JSONValue.string($0) } ?? .null),
                ("vad_silence_ms", .number(vadSilenceMs)),
                ("partial_interval_ms", .number(partialIntervalMs)),
                ("early_endpoint", .bool(earlyEndpoint)),
                ("speculation", .bool(speculation)),
                ("idle_seconds", .number(idleSeconds)),
                ("speaking_seconds", .number(speakingSeconds)),
                ("limit", .int(limit)),
            ])),
            ("machine", .object([
                ("machine", .string(cpuBrand())),
                ("os", .string(ProcessInfo.processInfo.operatingSystemVersionString)),
                ("cores", .int(ProcessInfo.processInfo.activeProcessorCount)),
                ("date", .string(isoDate())),
            ])),
            ("idle", idle ?? .null),
            ("speaking", speaking ?? .null),
            ("summary", .object([
                ("files", .int(results.count)),
                ("timed_out", .int(results.filter { $0.timedOut }.count)),
                ("median_ms", .object(medianDeltas)),
                ("p95_ms", .object(p95Deltas)),
                ("stages_median_ms", .object(stageMedians)),
                ("speculation", .object(
                    speculationCounts.keys.sorted().map { ($0, .int(speculationCounts[$0] ?? 0)) }
                )),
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
        if !graded.isEmpty {
            print(String(format: "first action: %d/%d correct", decisionCorrectCount, graded.count))
        }

        // The table.
        print("")
        print(String(
            format: "%-26@ %8@ %8@ %8@ %8@ %8@",
            "file", "endpoint", "final", "decision", "preview", "total"
        ))
        for result in results {
            func cell(_ key: String) -> String {
                result.deltas.first { $0.0 == key }?.1.map { String(format: "%.0f", $0) } ?? "—"
            }
            print(String(
                format: "%-26@ %8@ %8@ %8@ %8@ %8@",
                result.id, cell("endpoint"), cell("final"), cell("decision"), cell("preview"), cell("total")
            ))
        }

        // The speculation outcomes, printed from the same count the JSON's
        // summary carries: one dictionary, one source (round 10b item 3 -
        // the round 10 summary and E2E.md disagreed, 22/38 against 45/14,
        // because nothing printed the counts the run actually recorded).
        if !speculationCounts.isEmpty {
            print("")
            print(
                "speculation: "
                    + speculationCounts.keys.sorted()
                        .map { "\($0) \(speculationCounts[$0] ?? 0)" }
                        .joined(separator: ", ")
            )
        }
    }

    /// Feed silence for `seconds` at real time while sampling CPU/RSS every
    /// 250 ms — the continuous-listening cost of the pipeline.
    func idleProbe(driver: RealSession, seconds: Double) async throws -> JSONValue {
        try await listeningProbe(
            driver: driver, seconds: seconds,
            feed: [Float](repeating: 0, count: Int(seconds * 16000))
        )
    }

    /// Feed one utterance's samples at real time (padded with silence to
    /// `seconds`, truncated if longer) while sampling CPU/RSS every 250 ms —
    /// the listening cost while speech runs (round 10b item 2).
    func speakingProbe(driver: RealSession, seconds: Double, samples: [Float]) async throws -> JSONValue {
        let target = Int(seconds * 16000)
        var feed = samples
        if feed.count < target {
            feed += [Float](repeating: 0, count: target - feed.count)
        } else if feed.count > target {
            feed = Array(feed.prefix(target))
        }
        return try await listeningProbe(driver: driver, seconds: seconds, feed: feed)
    }

    /// The shared probe: feed `feed` at real time, sample every 250 ms.
    private func listeningProbe(
        driver: RealSession, seconds: Double, feed: [Float]
    ) async throws -> JSONValue {
        let readings = IdleReadings()
        let sampler = Task.detached {
            var lastCpu = ProcessMetrics.cpuSeconds()
            var lastWall = uptimeMs()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                let cpu = ProcessMetrics.cpuSeconds()
                let wall = uptimeMs()
                readings.lock.withLock {
                    readings.values.append((
                        cpuMs: (cpu - lastCpu) * 1000, wallMs: wall - lastWall,
                        rss: ProcessMetrics.residentMiB(), footprint: ProcessMetrics.footprintMiB()
                    ))
                }
                lastCpu = cpu
                lastWall = wall
            }
        }
        let probePacer = ChunkPacer(onChunk: { chunk, _ in driver.injectAudio(samples: Array(chunk)) })
        _ = probePacer.run(feed)
        sampler.cancel()
        await sampler.value

        let samples = readings.lock.withLock { readings.values }
        func stats(_ values: [Double]) -> JSONValue {
            guard !values.isEmpty else {
                return .object([("avg", .null), ("min", .null), ("max", .null)])
            }
            return .object([
                ("avg", .number(values.reduce(0, +) / Double(values.count))),
                ("min", .number(values.min()!)),
                ("max", .number(values.max()!)),
            ])
        }
        let cpuPct = samples.map { $0.wallMs > 0 ? $0.cpuMs / $0.wallMs * 100 : 0 }
        return .object([
            ("seconds", .number(seconds)),
            ("samples", .int(samples.count)),
            ("cpu_pct", stats(cpuPct)),
            ("rss_mib", stats(samples.map { $0.rss })),
            ("footprint_mib", stats(samples.map { $0.footprint })),
        ])
    }
}