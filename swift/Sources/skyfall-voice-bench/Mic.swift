import AVFoundation
import ArgumentParser
import Darwin
import Foundation
import SkyfallCore
import SkyfallVoice
import Speech

// ---------------------------------------------------------------------------
// MicCapture — AVAudioEngine tap on the input node, with optional voice
// processing (echo cancellation).
// ---------------------------------------------------------------------------

final class MicCapture {
    let engine = AVAudioEngine()
    private let lock = NSLock()
    private var chunks = [(time: Double, samples: [Float])]()
    private var _startedAt: Double?
    var micFormat: AVAudioFormat!

    func start(voiceProcessing: Bool) throws {
        if voiceProcessing {
            try engine.inputNode.setVoiceProcessingEnabled(true)
        }
        micFormat = engine.inputNode.outputFormat(forBus: 0)
        engine.inputNode.installTap(onBus: 0, bufferSize: 2400, format: nil) { buffer, _ in
            guard let channel = buffer.floatChannelData else { return }
            let count = Int(buffer.frameLength)
            var samples = [Float](repeating: 0, count: count)
            for index in 0..<count { samples[index] = channel[0][index] }
            self.lock.lock()
            if self._startedAt == nil { self._startedAt = uptimeMs() }
            self.chunks.append((uptimeMs(), samples))
            self.lock.unlock()
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    func capturedChunks() -> [(time: Double, samples: [Float])] {
        lock.lock(); defer { lock.unlock() }
        return chunks
    }

    var startedAt: Double? { lock.lock(); defer { lock.unlock() }; return _startedAt }

    /// Concatenated capture, resampled to 16 kHz mono, plus the wall time of
    /// its first sample.
    func samples16k() throws -> (samples: [Float], firstMs: Double, micSampleRate: Double) {
        let chunks = capturedChunks()
        guard let first = chunks.first, let format = micFormat else {
            return ([], uptimeMs(), 16000)
        }
        var joined = [Float]()
        for chunk in chunks { joined.append(contentsOf: chunk.samples) }
        let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        if abs(format.sampleRate - 16000) < 1 {
            return (joined, first.time, format.sampleRate)
        }
        guard let converter = AVAudioConverter(from: format, to: targetFormat) else {
            return (joined, first.time, format.sampleRate)
        }
        let ratio = 16000 / format.sampleRate
        var outSamples = [Float]()
        var inputOffset = 0
        let inputChunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
        while inputOffset < joined.count {
            let frameCount = min(4096, joined.count - inputOffset)
            inputChunk.frameLength = AVAudioFrameCount(frameCount)
            if let channel = inputChunk.floatChannelData {
                for index in 0..<frameCount { channel[0][index] = joined[inputOffset + index] }
            }
            let outputCapacity = AVAudioFrameCount(Double(frameCount) * ratio) + 16
            guard let outputChunk = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outputCapacity) else { break }
            var consumed = false
            var error: NSError?
            converter.convert(to: outputChunk, error: &error) { _, status in
                if consumed { status.pointee = .haveData; return inputChunk }
                consumed = true
                status.pointee = .endOfStream
                return nil
            }
            if let channel = outputChunk.floatChannelData {
                for index in 0..<Int(outputChunk.frameLength) { outSamples.append(channel[0][index]) }
            }
            inputOffset += frameCount
            if error != nil { break }
        }
        return (outSamples, first.time, format.sampleRate)
    }
}

/// Play a 16 kHz mono WAV through the engine's output node.
final class SpeakerPlayer {
    let engine: AVAudioEngine
    let player = AVAudioPlayerNode()
    var file: AVAudioFile?

    init(engine: AVAudioEngine) {
        self.engine = engine
        engine.attach(player)
    }

    /// Load and schedule; returns the scheduled duration in seconds.
    @discardableResult
    func schedule(wav: URL) throws -> Double {
        let file = try AVAudioFile(forReading: wav)
        self.file = file
        let format = file.processingFormat
        // echo runs schedule twice (plain + voice-processing modes) and the
        // engine stops between them, which drops the connection.
        engine.disconnectNodeInput(player)
        engine.connect(player, to: engine.outputNode, format: format)
        engine.prepare()
        let frames = AVAudioFrameCount(file.length)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        try file.read(into: buffer)
        player.scheduleBuffer(buffer, at: nil)
        player.play()
        return Double(frames) / format.sampleRate
    }
}

// ---------------------------------------------------------------------------
// Capture analysis: VAD segments, transcripts, leakage metrics
// ---------------------------------------------------------------------------

struct CapturedSegment {
    var startSec: Double   // relative to capture start
    var endSec: Double
    var samples: [Float]   // 16 kHz
    var transcript: String
}

struct CaptureAnalysis {
    var segments: [CapturedSegment]
    var segmentsHighGate: [CapturedSegment]
    var captureRms: Double
    var signalRms: Double
    var falseBargeIns: Int
    var droppedByOverlap: Int

    var jsonValue: JSONValue {
        .object([
            ("segments", .array(segments.map { segment in
                .object([
                    ("start_sec", .number(segment.startSec)),
                    ("end_sec", .number(segment.endSec)),
                    ("transcript", .string(segment.transcript)),
                ])
            })),
            ("segments_high_gate", .array(segmentsHighGate.map { segment in
                .object([
                    ("start_sec", .number(segment.startSec)),
                    ("end_sec", .number(segment.endSec)),
                    ("transcript", .string(segment.transcript)),
                ])
            })),
            ("capture_rms", .number(captureRms)),
            ("signal_rms", .number(signalRms)),
            ("false_barge_ins", .int(falseBargeIns)),
            ("dropped_by_overlap", .int(droppedByOverlap)),
        ])
    }
}

func rms(_ samples: [Float]) -> Double {
    guard !samples.isEmpty else { return 0 }
    return sqrt(samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(samples.count))
}

/// VAD the capture (two gates), transcribe segments, classify leakage.
func analyzeCapture(
    capture: (samples: [Float], firstMs: Double, micSampleRate: Double),
    playbackWindow: (startSec: Double, endSec: Double)?,
    recognizer: SherpaRecognizer,
    library: SherpaLibrary,
    vadModel: URL,
    spokenText: String,
    liveEvents: [(timeSec: Double, samples: Int)] = []
) throws -> CaptureAnalysis {
    let samples16k = capture.samples
    let micRate = capture.micSampleRate
    // Map 16 kHz sample index → seconds relative to capture start.
    func seconds(ofSample sample: Int) -> Double { Double(sample) / 16000 * (micRate / 16000) }

    func runVad(gate: Float) throws -> [CapturedSegment] {
        let vad = try SherpaVad(library: library, vadModel: vadModel, settings: VadSettings(threshold: gate, minSilenceDuration: 0.3))
        var segments = [CapturedSegment]()
        var offset = 0
        while offset < samples16k.count {
            let end = min(offset + 320, samples16k.count)
            vad.accept(Array(samples16k[offset..<end]))
            if vad.hasSegment, let segment = vad.popSegment() {
                let text = (try? recognizer.transcribe(segment.samples)) ?? ""
                segments.append(CapturedSegment(
                    startSec: seconds(ofSample: segment.start),
                    endSec: seconds(ofSample: segment.start + segment.samples.count),
                    samples: segment.samples,
                    transcript: text
                ))
            }
            offset = end
        }
        if let tail = vad.flush() {
            let text = (try? recognizer.transcribe(tail.samples)) ?? ""
            segments.append(CapturedSegment(
                startSec: seconds(ofSample: tail.start),
                endSec: seconds(ofSample: tail.start + tail.samples.count),
                samples: tail.samples,
                transcript: text
            ))
        }
        return segments
    }

    let segments = try runVad(gate: 0.5)
    let highGate = try runVad(gate: 0.85)

    // Leakage: segments inside the playback window.
    var falseBargeIns = 0
    if let window = playbackWindow {
        for segment in segments {
            if segment.startSec >= window.startSec - 0.2 && segment.startSec <= window.endSec + 0.2 {
                falseBargeIns += 1
            }
        }
    }
    // Overlap mitigation: drop transcripts that echo the spoken reply.
    var dropped = 0
    for segment in segments {
        if wordOverlap(spokenText, segment.transcript) >= 0.6 { dropped += 1 }
    }

    let captureRms = rms(samples16k)
    var signalSamples = [Float]()
    if let replyURL = try? replyWavURL() {
        signalSamples = (try? WavFile.read(replyURL))?.samples ?? []
    }
    return CaptureAnalysis(
        segments: segments, segmentsHighGate: highGate,
        captureRms: captureRms, signalRms: rms(signalSamples),
        falseBargeIns: falseBargeIns, droppedByOverlap: dropped
    )
}

func replyWavURL() throws -> URL {
    BenchPaths().root.appendingPathComponent("bench/voice/echo-reply.wav")
}

/// Ctrl-C flag shared by the interactive commands.
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    func set() { lock.lock(); stopped = true; lock.unlock() }
}

let stopFlag = StopFlag()

func installSigintHandler() {
    signal(SIGINT) { _ in stopFlag.set() }
}

/// Build the STT recognizer used for capture analysis.
func makeAnalyzerRecognizer(
    library: SherpaLibrary, paths: BenchPaths, stt: String
) throws -> (recognizer: SherpaRecognizer, model: SherpaModel) {
    let model = SherpaModel(rawValue: stt) ?? .parakeet
    let directory = paths.sherpaModelDirectory(model)
    var tokens: URL?
    for name in ["tokens.txt", "vocab.json"] {
        let candidate = directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: candidate.path) { tokens = candidate; break }
    }
    let recognizer = try SherpaRecognizer(library: library, model: model, paths: SherpaModelPaths(directory: directory, tokens: tokens))
    return (recognizer, model)
}

func openSherpaLibrary(_ paths: BenchPaths) throws -> SherpaLibrary {
    guard let libraryPath = sherpaLibraryPath(modelsRoot: paths.repoRoot.appendingPathComponent("models")) else {
        throw SkyfallVoiceError("sherpa dylib not found under models/voice/sherpa-onnx")
    }
    setenv("DYLD_LIBRARY_PATH", sherpaLibraryDirectory(libraryPath).path, 1)
    return try SherpaLibrary(path: libraryPath.path)
}

/// Render (or reuse) the spoken reply and return its WAV URL + duration.
func renderReply(text: String, voice: String) throws -> (url: URL, duration: Double, samples: [Float]) {
    let paths = BenchPaths()
    let url = paths.root.appendingPathComponent("bench/voice/echo-reply.wav")
    let samples = try SayRenderer.render(text: text, voice: voice, ratePercent: 0)
    let duration = Double(samples.count) / 16000
    try WavFile(sampleRate: 16000, samples: samples).write(to: url)
    return (url, duration, samples)
}

// ---------------------------------------------------------------------------
// echo
// ---------------------------------------------------------------------------

struct Echo: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "echo", abstract: "Play a spoken reply while capturing the mic; measure leakage and false barge-ins.")

    @Option(help: "Spoken reply text.")
    var text: String = "Here is the plan. First, we capture a screenshot and build an accessibility tree from the frontmost application. Next, the decision cascade looks for a rule match, and if nothing matches we fall through to the vision model. The proposed action is shown in preview mode, so you can confirm it before anything is injected."

    @Option(help: "say voice for the reply.")
    var voice: String = "Samantha"

    @Option(help: "Modes: plain, voice (voice processing), both.")
    var modes: String = "both"

    @Option(help: "STT model for transcript analysis.")
    var stt: String = "parakeet"

    @Flag(help: "Skip voice processing even in 'both' mode (no mic permission).")
    var skipVoiceProcessing: Bool = false

    @Option(help: "Report JSON path.")
    var out: String?

    func run() async throws {
        installSigintHandler()
        let paths = BenchPaths()
        // Not-determined counts as unavailable here: requestAccess needs a
        // human to answer the TCC prompt, and this run is unattended.
        let authorization = AVCaptureDevice.authorizationStatus(for: .audio)
        print("mic authorization: \(authorizationName(authorization))")
        let outURL = out.map { paths.root.appendingPathComponent($0) }
            ?? paths.root.appendingPathComponent("bench/voice/echo-result.json")
        if authorization != .authorized {
            print("skipped: no microphone permission")
            let document: JSONValue = .object([
                ("machine", machineJSON()),
                ("kind", .string("echo")),
                ("skipped", .string("no microphone permission (\(authorizationName(authorization)))")),
            ])
            try JSON.prettyString(document).write(to: outURL, atomically: true, encoding: .utf8)
            print("wrote \(outURL.path)")
            return
        }

        let reply = try renderReply(text: text, voice: voice)
        print(String(format: "reply: %.1f s, %d samples", reply.duration, reply.samples.count))
        if reply.duration < 15 { print("   (warning: reply is under 15 s)") }

        let library = try openSherpaLibrary(paths)
        let analyzer = try makeAnalyzerRecognizer(library: library, paths: paths, stt: stt)

        let modeList: [String]
        switch modes {
        case "plain": modeList = ["plain"]
        case "voice": modeList = ["voice"]
        default:
            modeList = skipVoiceProcessing ? ["plain"] : ["plain", "voice"]
        }

        var reports = [JSONValue]()
        for mode in modeList {
            print("== echo mode: \(mode) ==")
            let capture = MicCapture()
            let player = SpeakerPlayer(engine: capture.engine)
            try capture.start(voiceProcessing: mode == "voice")
            let playbackStart = capture.startedAt ?? uptimeMs()
            let playbackSeconds = try player.schedule(wav: reply.url)
            let playbackEnd = playbackStart + playbackSeconds * 1000
            // Capture until the playback plus 0.5 s of tail.
            while uptimeMs() < playbackEnd + 500 {
                if stopFlag.isSet { break }
                usleep(50_000)
            }
            capture.stop()
            let captureData = try capture.samples16k()
            let analysis = try analyzeCapture(
                capture: captureData,
                playbackWindow: (
                    startSec: (playbackStart - (capture.startedAt ?? playbackStart)) / 1000,
                    endSec: (playbackEnd - (capture.startedAt ?? playbackStart)) / 1000
                ),
                recognizer: analyzer.recognizer, library: library, vadModel: paths.sileroModel,
                spokenText: text
            )
            print(String(format: "   capture rms %.4f, signal rms %.4f", analysis.captureRms, analysis.signalRms))
            print("   segments (gate 0.5): \(analysis.segments.count), high gate: \(analysis.segmentsHighGate.count)")
            for segment in analysis.segments {
                print(String(format: "   [%5.2f–%5.2f s] %@", segment.startSec, segment.endSec, segment.transcript))
            }
            print("   false barge-ins: \(analysis.falseBargeIns), overlap-dropped: \(analysis.droppedByOverlap)")
            reports.append(.object([
                ("mode", .string(mode)),
                ("playback_seconds", .number(playbackSeconds)),
                ("analysis", analysis.jsonValue),
            ]))
        }

        let document: JSONValue = .object([
            ("machine", machineJSON()),
            ("kind", .string("echo")),
            ("stt", .string(stt)),
            ("reply", .object([
                ("text", .string(text)),
                ("voice", .string(voice)),
                ("duration_sec", .number(reply.duration)),
            ])),
            ("reports", .array(reports)),
        ])
        try JSON.prettyString(document).write(to: outURL, atomically: true, encoding: .utf8)
        print("wrote \(outURL.path)")
    }
}

func machineJSON() -> JSONValue {
    .object([
        ("machine", .string(cpuBrand())),
        ("os", .string(ProcessInfo.processInfo.operatingSystemVersionString)),
        ("cores", .int(ProcessInfo.processInfo.activeProcessorCount)),
        ("date", .string(isoDate())),
    ])
}

func authorizationName(_ status: AVAuthorizationStatus) -> String {
    switch status {
    case .authorized: "authorized"
    case .denied: "denied"
    case .restricted: "restricted"
    default: "notDetermined"
    }
}

// ---------------------------------------------------------------------------
// bargein — interactive
// ---------------------------------------------------------------------------

struct BargeIn: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "bargein", abstract: "Live barge-in session: play replies, capture the mic, Ctrl-C to finish.")

    @Option(help: "Spoken reply text.")
    var text: String = "Here is the plan. First, we capture a screenshot and build an accessibility tree from the frontmost application. Next, the decision cascade looks for a rule match, and if nothing matches we fall through to the vision model. The proposed action is shown in preview mode, so you can confirm it before anything is injected."

    @Option(help: "say voice for the reply.")
    var voice: String = "Samantha"

    @Option(help: "Reply rounds before the session ends on its own.")
    var rounds: Int = 3

    @Flag(help: "Voice processing (echo cancellation) on the input node.")
    var voiceProcessing: Bool = false

    @Option(help: "STT model for transcript analysis.")
    var stt: String = "parakeet"

    @Option(help: "Report JSON path.")
    var out: String?

    func run() async throws {
        installSigintHandler()
        let paths = BenchPaths()
        let reply = try renderReply(text: text, voice: voice)
        let library = try openSherpaLibrary(paths)
        let analyzer = try makeAnalyzerRecognizer(library: library, paths: paths, stt: stt)

        let authorization = AVCaptureDevice.authorizationStatus(for: .audio)
        print("mic authorization: \(authorizationName(authorization))")

        print("barge-in session: \(reply.duration)s replies x \(rounds), Ctrl-C to stop")
        let capture = MicCapture()
        let player = SpeakerPlayer(engine: capture.engine)
        try capture.start(voiceProcessing: voiceProcessing)
        let sessionStart = capture.startedAt ?? uptimeMs()
        var windows = [(startSec: Double, endSec: Double)]()

        // Live VAD so events print as they happen.
        let feeder = LiveVadFeeder(vad: try SherpaVad(library: library, vadModel: paths.sileroModel, settings: VadSettings()))

        for round in 0..<rounds {
            if stopFlag.isSet { break }
            print("round \(round + 1)/\(rounds): playing reply...")
            let playbackStart = capture.startedAt ?? uptimeMs()
            let playbackSeconds = try player.schedule(wav: reply.url)
            windows.append((
                startSec: (playbackStart - sessionStart) / 1000,
                endSec: (playbackStart - sessionStart) / 1000 + playbackSeconds
            ))
            let playbackEnd = playbackStart + playbackSeconds * 1000
            while uptimeMs() < playbackEnd {
                if stopFlag.isSet { break }
                feeder.drain(capture, sessionStart: sessionStart) { timeSec, count in
                    print(String(format: "   vad [%5.2f s] %d samples", timeSec, count))
                }
                usleep(50_000)
            }
            if stopFlag.isSet { break }
            // 2 s gap for the user to barge in.
            let gapEnd = uptimeMs() + 2000
            while uptimeMs() < gapEnd {
                if stopFlag.isSet { break }
                feeder.drain(capture, sessionStart: sessionStart) { timeSec, count in
                    print(String(format: "   vad [%5.2f s] %d samples", timeSec, count))
                }
                usleep(50_000)
            }
        }
        feeder.drain(capture, sessionStart: sessionStart) { timeSec, count in
            print(String(format: "   vad [%5.2f s] %d samples", timeSec, count))
        }
        capture.stop()

        let captureData = try capture.samples16k()
        let analysis = try analyzeCapture(
            capture: captureData, playbackWindow: nil,
            recognizer: analyzer.recognizer, library: library, vadModel: paths.sileroModel,
            spokenText: text
        )
        print(String(format: "capture rms %.4f, signal rms %.4f", analysis.captureRms, analysis.signalRms))
        for segment in analysis.segments {
            let kind = windows.contains { window in
                segment.startSec >= window.startSec - 0.2 && segment.startSec <= window.endSec + 0.2
            } ? "leak" : "barge"
            print(String(format: "   [%5.2f–%5.2f s] (%@) %@", segment.startSec, segment.endSec, kind, segment.transcript))
        }

        let document: JSONValue = .object([
            ("machine", machineJSON()),
            ("kind", .string("bargein")),
            ("stt", .string(stt)),
            ("voice_processing", .bool(voiceProcessing)),
            ("playback_windows", .array(windows.map {
                .object([("start_sec", .number($0.startSec)), ("end_sec", .number($0.endSec))])
            })),
            ("analysis", analysis.jsonValue),
        ])
        let outURL = out.map { paths.root.appendingPathComponent($0) }
            ?? paths.root.appendingPathComponent("bench/voice/bargein-result.json")
        try JSON.prettyString(document).write(to: outURL, atomically: true, encoding: .utf8)
        print("wrote \(outURL.path)")
    }
}

/// Feeds every not-yet-fed capture chunk into a live VAD.
final class LiveVadFeeder {
    let vad: SherpaVad
    var fedCount = 0

    init(vad: SherpaVad) { self.vad = vad }

    func drain(_ capture: MicCapture, sessionStart: Double, onEvent: (Double, Int) -> Void) {
        let chunks = capture.capturedChunks()
        while fedCount < chunks.count {
            let chunk = chunks[fedCount]
            vad.accept(chunk.samples)
            fedCount += 1
            while vad.hasSegment, let segment = vad.popSegment() {
                onEvent((chunk.time - sessionStart) / 1000, segment.samples.count)
            }
        }
    }
}

// ---------------------------------------------------------------------------
// record — real-mic fixtures
// ---------------------------------------------------------------------------

struct Record: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "record", abstract: "Record the 30 commands from a real microphone into a fixture directory.")

    @Option(help: "Output directory.")
    var dir: String = "bench/voice/recordings"

    @Option(help: "Voice used to print prompts (informational).")
    var voice: String = "Samantha"

    @Flag(help: "Record all 30 commands (default: stop-group only, the fast probe).")
    var all: Bool = false

    func run() async throws {
        installSigintHandler()
        let paths = BenchPaths()
        let library = try openSherpaLibrary(paths)
        let feeder = LiveVadFeeder(vad: try SherpaVad(library: library, vadModel: paths.sileroModel, settings: VadSettings(threshold: 0.5, minSilenceDuration: 1.0)))

        let specs = try commandsFromFile(paths.commandsFile)
        let selected = all ? specs : specs.filter { $0.group == "stop" }
        let outDir = paths.root.appendingPathComponent(dir)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        var entries = [ManifestEntry]()
        for spec in selected {
            print("\n🎤 [\(spec.id)] speak: \"\(spec.text)\"  (enter when ready, Ctrl-C to abort)")
            _ = readLine()
            let capture = MicCapture()
            try capture.start(voiceProcessing: false)
            let sessionStart = capture.startedAt ?? uptimeMs()
            let maxSeconds = 8.0
            while uptimeMs() - sessionStart < maxSeconds * 1000 {
                if stopFlag.isSet { break }
                var closed = false
                feeder.drain(capture, sessionStart: sessionStart) { _, _ in closed = true }
                if closed { break }
                usleep(50_000)
            }
            capture.stop()
            let (samples, firstMs, micRate) = try capture.samples16k()
            let bounds = speechBounds(samples, threshold: 0.01)
            let fileURL = outDir.appendingPathComponent("\(spec.id).wav")
            try WavFile(sampleRate: 16000, samples: samples).write(to: fileURL)
            entries.append(ManifestEntry(
                id: spec.id, command: spec.text, group: spec.group,
                file: fileURL.lastPathComponent, voice: "mic",
                ratePercent: 0, noise: "clean",
                sampleRate: 16000, speechStartSample: bounds.start, speechEndSample: bounds.end,
                totalSamples: samples.count
            ))
            print(String(format: "   recorded %.1f s (%.0f-%.0f samples of %d @ %.0f Hz)",
                          Double(samples.count) / 16000, Double(bounds.start), Double(bounds.end),
                          samples.count, micRate))
            _ = firstMs
        }

        let manifest = VoiceManifest(entries: entries)
        try JSON.prettyString(manifest.jsonValue).write(
            to: outDir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8
        )
        print("\nwrote \(entries.count) recordings + manifest to \(outDir.path)")
    }
}