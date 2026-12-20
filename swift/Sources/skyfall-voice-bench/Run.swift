import ArgumentParser
import AVFoundation
import Foundation
import SkyfallCore
import SkyfallVoice
import Speech

// ---------------------------------------------------------------------------
// run — streamed bench pass over the fixtures
// ---------------------------------------------------------------------------

struct FileReport {
    var file: CandidateFileResult
    var wer: Double
    var exact: Bool
    var intentLabel: String?
    var transcriptLabel: String?
    var intentAgrees: Bool?
    var speculativeLeadMs: Double?
    var stopDetected: Bool?

    var jsonValue: JSONValue {
        var metrics: [(String, JSONValue)] = [
            ("wer", .number(wer)),
            ("exact", .bool(exact)),
        ]
        if let intentLabel { metrics.append(("intent_label", .string(intentLabel))) }
        if let transcriptLabel { metrics.append(("transcript_label", .string(transcriptLabel))) }
        if let intentAgrees { metrics.append(("intent_agrees", .bool(intentAgrees))) }
        if let speculativeLeadMs { metrics.append(("speculative_lead_ms", .number(speculativeLeadMs))) }
        if let stopDetected { metrics.append(("stop_detected", .bool(stopDetected))) }
        var object: [(String, JSONValue)] = []
        if case let .object(base) = file.jsonValue { object = base }
        object += metrics
        return .object(object)
    }
}

struct Run: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "run", abstract: "Streamed bench pass.")

    @Option(help: "Comma separated: all, sherpa-moonshine, sherpa-parakeet, sherpa-whisper, apple, apple-vad.")
    var candidates: String = "all"

    @Option(help: "Measurement set: latency (paced, first voice at default rate, clean+pink), accuracy (unpaced, every fixture), or both.")
    var set: String = "both"

    @Option(help: "Combined results JSON path (absolute, or relative to the repo root).")
    var out: String?

    @Option(help: "Directory for per-file JSONL and per-candidate JSON (absolute, or relative to the repo root). A rerun skips files already in its JSONL; point it at an empty directory to measure again without touching bench/voice.")
    var resultsDir: String = "bench/voice"

    /// Absolute paths are used as given; relative ones resolve against the repo root.
    func resolve(_ path: String, root: URL) -> URL {
        path.hasPrefix("/") ? URL(fileURLWithPath: path) : root.appendingPathComponent(path)
    }

    @Option(help: "Manifest path.")
    var manifest: String?

    @Flag(help: "Disable the speculative-partial analysis (SpeechAnalyzer candidates).")
    var noSpeculative: Bool = false

    @Option(help: "Silence seconds used for the idle-CPU probe.")
    var idleSeconds: Double = 10

    func selectedCandidates() -> [String] {
        if candidates == "all" {
            return ["sherpa-moonshine", "sherpa-parakeet", "sherpa-whisper", "apple", "apple-vad"]
        }
        return candidates.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
    }

    func selectedSets() -> [String] {
        set == "both" ? ["latency", "accuracy"] : [set]
    }

    func run() async throws {
        let paths = BenchPaths()
        let resultsURL = resolve(resultsDir, root: paths.root)
        try FileManager.default.createDirectory(at: resultsURL, withIntermediateDirectories: true)
        let manifest = try VoiceManifest.load(manifest.map { paths.root.appendingPathComponent($0) } ?? paths.manifestFile)
        let trees = TreeCache(repoRoot: paths.repoRoot)
        let specsById = try specsByCommandId()
        // Manifest ids are "<group>-<n>" while commands.txt ids are slugs
        // ("press-7"); the command text is the common key.
        var specsByText = [String: CommandSpec]()
        for spec in specsById.values { specsByText[spec.text] = spec }

        // Latency set: one voice at the default rate, clean plus pink noise,
        // fed at real time. Accuracy set: every fixture, fed unpaced.
        let latencyFiles: [ManifestEntry] = {
            guard let first = manifest.entries.first else { return [] }
            return manifest.entries.filter {
                $0.voice == first.voice && $0.ratePercent == first.ratePercent
                    && ($0.noise == "clean" || $0.noise == "pink")
            }
        }()
        let sets = selectedSets()
        let setsLabel = sets.joined(separator: ", ")
        print("bench files: latency \(latencyFiles.count), accuracy \(manifest.entries.count), sets \(setsLabel)")

        // dlopen once; sherpa candidates and the VAD gate share it.
        let libraryPath = sherpaLibraryPath(modelsRoot: paths.repoRoot.appendingPathComponent("models"))
        var library: SherpaLibrary?
        if let libraryPath {
            library = try SherpaLibrary(path: libraryPath.path)
            setenv("DYLD_LIBRARY_PATH", sherpaLibraryDirectory(libraryPath).path, 1)
        }

        let machineInfo: JSONValue = .object([
            ("machine", .string(cpuBrand())),
            ("os", .string(ProcessInfo.processInfo.operatingSystemVersionString)),
            ("cores", .int(ProcessInfo.processInfo.activeProcessorCount)),
            ("date", .string(isoDate())),
        ])

        var candidateDocuments = [(String, JSONValue)]()
        for name in selectedCandidates() {
            var loadMs = 0.0
            var setDocuments = [(String, JSONValue)]()
            switch name {
            case "sherpa-moonshine", "sherpa-parakeet", "sherpa-whisper":
                guard let library else {
                    throw SkyfallVoiceError("\(name): sherpa dylib not found (models/voice/sherpa-onnx)")
                }
                let model = SherpaModel(rawValue: String(name.dropFirst("sherpa-".count)))!
                let loadStart = uptimeMs()
                let candidate = try buildSherpa(library: library, paths: paths, model: model)
                loadMs = uptimeMs() - loadStart
                for setName in sets {
                    let jsonl = try JSONLStore(
                        url: resultsURL.appendingPathComponent("results-\(name).\(setName).jsonl")
                    )
                    setDocuments.append((
                        setName,
                        try runSherpaPass(
                            candidate, files: setName == "latency" ? latencyFiles : manifest.entries,
                            paced: setName == "latency", jsonl: jsonl, trees: trees, paths: paths,
                            specsById: specsById, specsByText: specsByText,
                            idleSeconds: setName == "latency" ? idleSeconds : 0,
                            speculative: !noSpeculative
                        )
                    ))
                }
            case "apple", "apple-vad":
                let gated = name == "apple-vad"
                let candidate = try AppleCandidate(
                    name: name, options: AppleRunOptions(vadGated: gated),
                    library: gated ? library : nil, vadModel: gated ? paths.sileroModel : nil
                )
                loadMs = try await candidate.prepareAssets()
                print("== \(name): asset prepare \(Int(loadMs)) ms ==")
                for setName in sets {
                    let jsonl = try JSONLStore(
                        url: resultsURL.appendingPathComponent("results-\(name).\(setName).jsonl")
                    )
                    setDocuments.append((
                        setName,
                        try await runApplePass(
                            candidate, files: setName == "latency" ? latencyFiles : manifest.entries,
                            paced: setName == "latency", jsonl: jsonl, trees: trees, paths: paths,
                            specsById: specsById, specsByText: specsByText,
                            idleSeconds: setName == "latency" ? idleSeconds : 0,
                            speculative: !noSpeculative
                        )
                    ))
                }
            default:
                print("unknown candidate \(name), skipping")
                continue
            }
            candidateDocuments.append((
                name,
                .object([
                    ("candidate", .string(name)),
                    ("load_ms", .number(loadMs)),
                    ("sets", .object(setDocuments)),
                ])
            ))
        }

        if let out {
            let document: JSONValue = .object([
                ("machine", machineInfo),
                ("candidates", .array(candidateDocuments.map { $0.1 })),
            ])
            let outURL = resolve(out, root: paths.root)
            try JSON.prettyString(document).write(to: outURL, atomically: true, encoding: .utf8)
            print("wrote \(outURL.path)")
        }
        for (name, document) in candidateDocuments {
            let url = resultsURL.appendingPathComponent("results-\(name).json")
            try JSON.prettyString(document).write(to: url, atomically: true, encoding: .utf8)
            print("wrote \(url.path)")
        }
    }

    func specsByCommandId() throws -> [String: CommandSpec] {
        let paths = BenchPaths()
        var out = [String: CommandSpec]()
        for spec in CommandFile.parse(try String(contentsOf: paths.commandsFile, encoding: .utf8)) {
            out[spec.id] = spec
        }
        return out
    }

    func buildSherpa(library: SherpaLibrary, paths: BenchPaths, model: SherpaModel) throws -> SherpaCandidate {
        let directory = paths.sherpaModelDirectory(model)
        guard FileManager.default.fileExists(atPath: directory.path) else {
            throw SkyfallVoiceError("model directory missing: \(directory.path)")
        }
        var tokens: URL?
        for name in ["tokens.txt", "vocab.json"] {
            let candidate = directory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: candidate.path) { tokens = candidate; break }
        }
        return try SherpaCandidate(
            library: library, model: model, paths: SherpaModelPaths(directory: directory, tokens: tokens),
            vadModel: paths.sileroModel
        )
    }
}

// ---------------------------------------------------------------------------
// Shared helpers
// ---------------------------------------------------------------------------

func cpuBrand() -> String {
    var size: UInt = 0
    sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
    var buffer = [CChar](repeating: 0, count: Int(size))
    sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0)
    let end = buffer.firstIndex(of: 0) ?? buffer.endIndex
    let bytes: [UInt8] = buffer[buffer.startIndex..<end].map { UInt8(bitPattern: $0) }
    return String(decoding: bytes, as: UTF8.self)
}

func isoDate() -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd"
    formatter.timeZone = TimeZone(identifier: "UTC")
    return formatter.string(from: Date())
}

/// Feed silence through the VADs at real time; returns CPU percent and wall.
func idleProbeSherpa(vads: [String: SherpaVad], seconds: Double) -> (cpuPct: Double, wallSeconds: Double) {
    let silence = [Float](repeating: 0, count: 320)
    let cpuBefore = ProcessMetrics.cpuSeconds()
    let wallBefore = uptimeMs()
    let deadline = wallBefore + seconds * 1000
    var chunk = 0
    while true {
        for vad in vads.values { vad.accept(silence) }
        chunk += 1
        let deadlineChunk = wallBefore + Double(chunk) * 20.0
        let sleepMs = deadlineChunk - uptimeMs()
        if sleepMs > 0.5 { usleep(useconds_t((sleepMs - 0.3) * 1000)) }
        if uptimeMs() >= deadline { break }
    }
    let wall = (uptimeMs() - wallBefore) / 1000
    let cpu = ProcessMetrics.cpuSeconds() - cpuBefore
    return (cpu / max(0.001, wall) * 100, wall)
}

func postProcess(
    _ file: CandidateFileResult, elements: [Element]?, speculative: Bool
) -> FileReport {
    var report = FileReport(
        file: file,
        wer: comparisonWER(file.spec.text, file.finalText),
        exact: comparisonExact(file.spec.text, file.finalText),
        intentLabel: nil, transcriptLabel: nil, intentAgrees: nil,
        speculativeLeadMs: nil, stopDetected: nil
    )
    if let elements {
        let truePhrase = normalizePhrase(file.spec.text)
        let trueMatches = ruleMatches(elements, phrase: truePhrase.isEmpty ? file.spec.text : truePhrase)
        let trueLabel = trueMatches.count == 1 ? elements[trueMatches[0]].label : nil
        let transcriptPhrase = normalizePhrase(file.finalText)
        let transcriptMatches = ruleMatches(elements, phrase: transcriptPhrase.isEmpty ? file.finalText : transcriptPhrase)
        let transcriptLabel = transcriptMatches.count == 1 ? elements[transcriptMatches[0]].label : nil
        report.intentLabel = trueLabel
        report.transcriptLabel = transcriptLabel
        report.intentAgrees = trueLabel == nil ? transcriptLabel == nil : transcriptLabel == trueLabel
        if speculative, let finalLabel = trueLabel {
            for partial in file.partials {
                let phrase = normalizePhrase(partial.text)
                let matches = ruleMatches(elements, phrase: phrase.isEmpty ? partial.text : phrase)
                if matches.count == 1, elements[matches[0]].label == finalLabel,
                   let speechEndFeedMs = file.speechEndFeedMs {
                    report.speculativeLeadMs = speechEndFeedMs - partial.timeMs
                    break
                }
            }
        }
    }
    if file.spec.group == "stop" {
        let spoken = wordsForComparison(file.finalText)
        report.stopDetected = spoken.contains(where: { ["stop", "cancel", "wait"].contains($0) })
    }
    return report
}

func loadElements(_ spec: CommandSpec, trees: TreeCache, cache: inout [String: [Element]]) throws -> [Element]? {
    guard let tree = spec.tree else { return nil }
    if let cached = cache[tree] { return cached }
    let elements = try trees.elements(treePath: tree)
    cache[tree] = elements
    return elements
}

/// Incremental per-file results: one JSON line per file, appended as each
/// file finishes so a timeout never loses finished work. A rerun skips the
/// ids already present.
final class JSONLStore {
    let url: URL
    private let handle: FileHandle
    private var doneIDs = Set<String>()

    init(url: URL) throws {
        self.url = url
        if FileManager.default.fileExists(atPath: url.path) {
            let text = try String(contentsOf: url, encoding: .utf8)
            for line in text.split(separator: "\n") where !line.isEmpty {
                if let id = try JSON.parse(String(line)).get("id")?.stringValue { doneIDs.insert(id) }
            }
            handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
        } else {
            FileManager.default.createFile(atPath: url.path, contents: nil)
            handle = try FileHandle(forWritingTo: url)
        }
    }

    func contains(_ id: String) -> Bool { doneIDs.contains(id) }

    func append(_ value: JSONValue) throws {
        try handle.write(contentsOf: Data((JSON.stringify(value) + "\n").utf8))
        try handle.synchronize()
        if let id = value.get("id")?.stringValue { doneIDs.insert(id) }
    }

    func allLines() throws -> [JSONValue] {
        let text = try String(contentsOf: url, encoding: .utf8)
        return try text.split(separator: "\n").filter { !$0.isEmpty }.map { try JSON.parse(String($0)) }
    }

    deinit { try? handle.close() }
}

/// Metric summary over the JSON lines of one set, same shape as the round-5
/// candidate summaries.
func summarizeSet(_ lines: [JSONValue]) -> JSONValue {
    var firstPartialValues = [Double]()
    var finalValues = [Double]()
    var endpointValues = [String: [Double]]()
    var werValues = [Double]()
    var exactCount = 0
    var intentCount = 0
    var intentAgreements = 0
    var stopTotal = 0
    var stopDetected = 0
    var speculativeValues = [Double]()
    for line in lines {
        if let value = line.get("first_partial_ms")?.doubleValue { firstPartialValues.append(value) }
        if let value = line.get("final_ms")?.doubleValue { finalValues.append(value) }
        if let endpoints = line.get("endpoint_ms")?.objectValue {
            for (key, value) in endpoints {
                if let value = value.doubleValue { endpointValues[key, default: []].append(value) }
            }
        }
        if let value = line.get("wer")?.doubleValue { werValues.append(value) }
        if line.get("exact")?.boolValue == true { exactCount += 1 }
        if let agrees = line.get("intent_agrees")?.boolValue {
            intentCount += 1
            if agrees { intentAgreements += 1 }
        }
        if let detected = line.get("stop_detected")?.boolValue {
            stopTotal += 1
            if detected { stopDetected += 1 }
        }
        if let value = line.get("speculative_lead_ms")?.doubleValue { speculativeValues.append(value) }
    }
    var endpointSummary = [JSONValue]()
    for key in endpointValues.keys.sorted() {
        let values = endpointValues[key]!
        endpointSummary.append(.object([
            ("threshold", .string(key)),
            ("median_ms", .number(median(values))),
            ("p90_ms", .number(percentile(values, 0.9))),
            ("n", .int(values.count)),
        ]))
    }
    let meanWer = werValues.isEmpty ? 0 : werValues.reduce(0, +) / Double(werValues.count)
    let exactRate = lines.isEmpty ? 0 : Double(exactCount) / Double(lines.count)
    let intentRate = intentCount == 0 ? 0 : Double(intentAgreements) / Double(intentCount)
    return .object([
        ("first_partial_ms", .object([
            ("median", .number(median(firstPartialValues))),
            ("p90", .number(percentile(firstPartialValues, 0.9))),
            ("n", .int(firstPartialValues.count)),
        ])),
        ("endpoints", .array(endpointSummary)),
        ("final_ms", .object([
            ("median", .number(median(finalValues))),
            ("p90", .number(percentile(finalValues, 0.9))),
            ("n", .int(finalValues.count)),
        ])),
        ("wer_mean", .number(meanWer)),
        ("exact_rate", .number(exactRate)),
        ("intent_rate", .number(intentRate)),
        ("intent_n", .int(intentCount)),
        ("speculative_lead_ms", .object([
            ("median", .number(median(speculativeValues))),
            ("p90", .number(percentile(speculativeValues, 0.9))),
            ("n", .int(speculativeValues.count)),
        ])),
        ("stop_detected", .int(stopDetected)),
        ("stop_total", .int(stopTotal)),
    ])
}

func passJSON(
    set: String, idleCpu: Double?, busyCpu: Double, peakRss: Double, peakFootprint: Double,
    lines: [JSONValue]
) -> JSONValue {
    var members: [(String, JSONValue)] = [
        ("set", .string(set)),
        ("n", .int(lines.count)),
    ]
    if let idleCpu { members.append(("idle_cpu_pct", .number(idleCpu))) }
    members.append(contentsOf: [
        ("busy_cpu_pct", .number(busyCpu)),
        ("peak_rss_mib", .number(peakRss)),
        ("peak_footprint_mib", .number(peakFootprint)),
        ("summary", summarizeSet(lines)),
        ("files", .array(lines)),
    ])
    return .object(members)
}

// ---------------------------------------------------------------------------
// Candidate passes
// ---------------------------------------------------------------------------

func runSherpaPass(
    _ candidate: SherpaCandidate, files: [ManifestEntry], paced: Bool, jsonl: JSONLStore,
    trees: TreeCache, paths: BenchPaths, specsById: [String: CommandSpec],
    specsByText: [String: CommandSpec], idleSeconds: Double, speculative: Bool
) throws -> JSONValue {
    let setName = paced ? "latency" : "accuracy"
    let todo = files.filter { !jsonl.contains($0.id) }
    print("== \(candidate.name) [\(setName)]: \(files.count) files, \(todo.count) to run ==")
    var idleCpu: Double?
    if paced {
        let idle = idleProbeSherpa(vads: candidate.vads, seconds: idleSeconds)
        print(String(format: "   idle cpu %.1f%% (%.1fs)", idle.cpuPct, idle.wallSeconds))
        idleCpu = idle.cpuPct
    }

    let cpuBefore = ProcessMetrics.cpuSeconds()
    let filesWallStart = uptimeMs()
    var peakRss = ProcessMetrics.residentMiB()
    var peakFootprint = ProcessMetrics.footprintMiB()
    var elementCache = [String: [Element]]()

    for entry in todo {
        let wav = try WavFile.read(paths.wavDir.appendingPathComponent(entry.file))
        let commandId = entry.id.split(separator: "--").first.map(String.init) ?? entry.id
        let spec = specsById[commandId] ?? specsByText[entry.command]
            ?? CommandSpec(id: commandId, text: entry.command, group: entry.group, tree: nil)
        let elements = try loadElements(spec, trees: trees, cache: &elementCache)
        let feedStarted = uptimeMs()
        let file = try candidate.run(wav, entry: entry, spec: spec, paced: paced)
        let feedMs = uptimeMs() - feedStarted
        let report = postProcess(file, elements: elements, speculative: speculative)
        let postMs = uptimeMs() - feedStarted - feedMs
        peakRss = max(peakRss, ProcessMetrics.residentMiB())
        peakFootprint = max(peakFootprint, ProcessMetrics.footprintMiB())
        try jsonl.append(report.jsonValue)
        let final = file.finalMs.map { String(format: "%.0f", $0) } ?? "—"
        print(String(format: "   %-36.36@ feed %6.0f ms post %6.0f ms  final %@ ms  wer %.2f  %@",
                     entry.id, feedMs, postMs, final, report.wer, file.finalText))
    }
    let busyCpu = (ProcessMetrics.cpuSeconds() - cpuBefore) / max(0.001, (uptimeMs() - filesWallStart) / 1000) * 100

    return passJSON(
        set: setName, idleCpu: idleCpu, busyCpu: busyCpu, peakRss: peakRss,
        peakFootprint: peakFootprint, lines: try jsonl.allLines()
    )
}

func runApplePass(
    _ candidate: AppleCandidate, files: [ManifestEntry], paced: Bool, jsonl: JSONLStore,
    trees: TreeCache, paths: BenchPaths, specsById: [String: CommandSpec],
    specsByText: [String: CommandSpec], idleSeconds: Double, speculative: Bool
) async throws -> JSONValue {
    let setName = paced ? "latency" : "accuracy"
    let todo = files.filter { !jsonl.contains($0.id) }
    print("== \(candidate.name) [\(setName)]: \(files.count) files, \(todo.count) to run ==")
    var idleCpu: Double?
    if paced {
        // Idle probe: silence through the analyzer.
        let silenceEntry = ManifestEntry(
            id: "idle", command: "", group: "idle", file: "-", voice: "-", ratePercent: 0, noise: "clean",
            sampleRate: 16000, speechStartSample: 0, speechEndSample: 16000,
            totalSamples: Int(idleSeconds * 16000)
        )
        let silenceWav = WavFile(sampleRate: 16000, samples: [Float](repeating: 0, count: Int(idleSeconds * 16000)))
        let idleSpec = CommandSpec(id: "idle", text: "", group: "idle", tree: nil)
        let cpuBeforeIdle = ProcessMetrics.cpuSeconds()
        _ = try await candidate.run(silenceWav, entry: silenceEntry, spec: idleSpec, paced: true)
        idleCpu = (ProcessMetrics.cpuSeconds() - cpuBeforeIdle) / idleSeconds * 100
        print(String(format: "   idle cpu %.1f%%", idleCpu ?? 0))
    }

    let cpuBefore = ProcessMetrics.cpuSeconds()
    let filesWallStart = uptimeMs()
    var peakRss = ProcessMetrics.residentMiB()
    var peakFootprint = ProcessMetrics.footprintMiB()
    var elementCache = [String: [Element]]()

    for entry in todo {
        let wav = try WavFile.read(paths.wavDir.appendingPathComponent(entry.file))
        let commandId = entry.id.split(separator: "--").first.map(String.init) ?? entry.id
        let spec = specsById[commandId] ?? specsByText[entry.command]
            ?? CommandSpec(id: commandId, text: entry.command, group: entry.group, tree: nil)
        let elements = try loadElements(spec, trees: trees, cache: &elementCache)
        let file = try await candidate.run(wav, entry: entry, spec: spec, paced: paced)
        let report = postProcess(file, elements: elements, speculative: speculative)
        peakRss = max(peakRss, ProcessMetrics.residentMiB())
        peakFootprint = max(peakFootprint, ProcessMetrics.footprintMiB())
        try jsonl.append(report.jsonValue)
        let final = file.finalMs.map { String(format: "%.0f", $0) } ?? "—"
        print(String(format: "   %-36.36@ final %@ ms  wer %.2f  %@", entry.id, final, report.wer, file.finalText))
    }
    let busyCpu = (ProcessMetrics.cpuSeconds() - cpuBefore) / max(0.001, (uptimeMs() - filesWallStart) / 1000) * 100

    return passJSON(
        set: setName, idleCpu: idleCpu, busyCpu: busyCpu, peakRss: peakRss,
        peakFootprint: peakFootprint, lines: try jsonl.allLines()
    )
}