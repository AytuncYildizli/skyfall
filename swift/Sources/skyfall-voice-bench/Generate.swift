import ArgumentParser
import AVFoundation
import Foundation
import SkyfallCore
import SkyfallVoice
import Speech

// ---------------------------------------------------------------------------
// skyfall-voice-bench — voice input spike for Skyfall
//
//   generate  say-generated WAV fixtures (3 voices x 2 rates, silence-padded)
//   run       streamed bench: VAD endpointing, partials, finals, RSS, CPU
//   echo      play a spoken reply while capturing the mic, measure leakage
//   bargein   live barge-in session
//   record    record 30 commands from a real mic into a fixture directory
// ---------------------------------------------------------------------------

func findRepoRoot() -> URL {
    var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    for _ in 0..<8 {
        if FileManager.default.fileExists(atPath: dir.appendingPathComponent("swift/Package.swift").path) {
            return dir
        }
        dir = dir.deletingLastPathComponent()
    }
    return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
}

struct BenchPaths {
    let root: URL
    init() { root = findRepoRoot() }
    var commandsFile: URL { root.appendingPathComponent("bench/voice/commands.txt") }
    var wavDir: URL { root.appendingPathComponent("bench/voice/wavs") }
    var manifestFile: URL { root.appendingPathComponent("bench/voice/manifest.json") }
    var resultsFile: URL { root.appendingPathComponent("bench/voice/results.json") }
    var voiceDir: URL { root.appendingPathComponent("models/voice") }
    var sherpaDir: URL { root.appendingPathComponent("models/voice/sherpa-onnx") }
    var sileroModel: URL { voiceDir.appendingPathComponent("silero_vad_v5.onnx") }
    var repoRoot: URL { root }

    func sherpaModelDirectory(_ model: SherpaModel) -> URL {
        switch model {
        case .moonshine:
            voiceDir.appendingPathComponent("sherpa-onnx-moonshine-tiny-en-int8")
        case .parakeet:
            voiceDir.appendingPathComponent("sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8")
        case .whisper:
            voiceDir.appendingPathComponent("sherpa-onnx-whisper-base")
        }
    }
}

// ---------------------------------------------------------------------------
// Text utilities
// ---------------------------------------------------------------------------

let NUMBER_WORDS: [String: String] = [
    "zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5",
    "six": "6", "seven": "7", "eight": "8", "nine": "9", "ten": "10",
    "eleven": "11", "twelve": "12", "thirteen": "13", "fourteen": "14",
    "fifteen": "15", "sixteen": "16", "seventeen": "17", "eighteen": "18",
    "nineteen": "19", "twenty": "20", "thirty": "30", "forty": "40",
    "fifty": "50", "sixty": "60", "seventy": "70", "eighty": "80", "ninety": "90",
]

/// Lowercase, strip punctuation, map number words to digits, split.
func wordsForComparison(_ text: String) -> [String] {
    var out = [String]()
    for raw in text.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }) {
        let word = String(raw)
        if let digit = NUMBER_WORDS[word] {
            out.append(digit)
        } else {
            out.append(word)
        }
    }
    return out
}

func comparisonWER(_ reference: String, _ hypothesis: String) -> Double {
    wordErrorRate(reference: reference, hypothesis: hypothesis)
}

func comparisonExact(_ reference: String, _ hypothesis: String) -> Bool {
    wordsForComparison(reference) == wordsForComparison(hypothesis)
}

// ---------------------------------------------------------------------------
// Noise synthesis (pink noise + low fan hum)
// ---------------------------------------------------------------------------

func pinkNoise(count: Int, seed: UInt64 = 0x5EED) -> [Float] {
    var rng = SplitMix64(seed: seed)
    var out = [Float](repeating: 0, count: count)
    // Paul Kellet's pink noise filter.
    var b = [Double](repeating: 0, count: 7)
    for i in 0..<count {
        let white = Double(rng.nextUnit()) * 2 - 1
        b[0] = 0.99886 * b[0] + white * 0.0555179
        b[1] = 0.99332 * b[1] + white * 0.0750759
        b[2] = 0.96900 * b[2] + white * 0.1538520
        b[3] = 0.86650 * b[3] + white * 0.3104856
        b[4] = 0.55000 * b[4] + white * 0.5329522
        b[5] = -0.7616 * b[5] - white * 0.0168980
        let pink = (b[0] + b[1] + b[2] + b[3] + b[4] + b[5] + b[6] + white * 0.5362) * 0.11
        b[6] = white * 0.115926
        out[i] = Float(pink)
    }
    return out
}

struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }
    mutating func next() -> UInt64 {
        state = state &+ 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func nextUnit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

func fanHum(count: Int, sampleRate: Double) -> [Float] {
    // Steady low fan hum: 120 Hz fundamental with two harmonics.
    var out = [Float](repeating: 0, count: count)
    for i in 0..<count {
        let t = Double(i) / sampleRate
        let v = 0.6 * sin(2 * .pi * 120 * t) + 0.3 * sin(2 * .pi * 240 * t) + 0.1 * sin(2 * .pi * 360 * t)
        out[i] = Float(v)
    }
    return out
}

/// Mix noise into speech at `snrDb`, writing `out`.
func mixNoise(into speech: [Float], noise: [Float], snrDb: Double, out: inout [Float]) {
    let signalPower = speech.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(1, speech.count))
    let noisePower = noise.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(1, noise.count))
    guard signalPower > 0, noisePower > 0 else { return }
    let targetNoisePower = signalPower / pow(10.0, snrDb / 10.0)
    let gain = sqrt(targetNoisePower / noisePower)
    out = [Float](repeating: 0, count: speech.count)
    for i in 0..<speech.count {
        let n = noise[i % noise.count]
        out[i] = max(-1, min(1, speech[i] + Float(gain) * n))
    }
}

// ---------------------------------------------------------------------------
// say → WAV
// ---------------------------------------------------------------------------

struct SayRenderer {
    /// Render one command to 16 kHz mono float samples.
    static func render(text: String, voice: String, ratePercent: Int) throws -> [Float] {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("skyfall-say-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString).wav")
        var arguments = ["-o", tmp.path, "--file-format", "WAVE", "--data-format=LEI16@16000"]
        if ratePercent > 0 { arguments += ["-r", String(ratePercent)] }
        arguments += ["-v", voice, text]
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let message = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "?"
            throw SkyfallVoiceError("say failed for '\(text)': \(message)")
        }
        defer { try? FileManager.default.removeItem(at: tmp) }
        let wav = try WavFile.read(tmp)
        return wav.samples
    }
}

/// Speech boundaries: first/last sample above `threshold`.
func speechBounds(_ samples: [Float], threshold: Float = 0.01) -> (start: Int, end: Int) {
    var start = -1
    var end = -1
    for (index, sample) in samples.enumerated() {
        if abs(sample) >= threshold {
            if start < 0 { start = index }
            end = index
        }
    }
    return (max(0, start), max(0, end))
}

// ---------------------------------------------------------------------------
// generate
// ---------------------------------------------------------------------------

struct VoiceGenerate: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "generate", abstract: "Render bench/voice/commands.txt to WAV fixtures."
    )

    @Option(help: "Voices to render, comma separated.")
    var voices: String = "Samantha,Daniel,Sandy"

    @Option(help: "Rate offsets in percent; 0 = the voice's measured default rate.")
    var rates: String = "0,35"

    @Option(help: "Output directory for WAVs.")
    var out: String?

    @Option(help: "Manifest path.")
    var manifest: String?

    @Flag(help: "Also render noisy copies (pink noise + fan hum, 10 dB SNR).")
    var noisy: Bool = true

    @Flag(help: "Skip say; only rebuild the manifest from existing WAVs.")
    var manifestOnly: Bool = false

    func run() throws {
        let paths = BenchPaths()
        let outDir = out.map { paths.root.appendingPathComponent($0) } ?? paths.wavDir
        let manifestURL = manifest.map { paths.root.appendingPathComponent($0) } ?? paths.manifestFile
        let voiceList = voices.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
        let rateList = rates.split(separator: ",").map { Int($0.trimmingCharacters(in: .whitespaces)) ?? 0 }

        var last = ""
        let generator = FixtureGenerator(
            repoRoot: paths.root, outDir: outDir, voices: voiceList, rates: rateList,
            noisy: noisy, manifestOnly: manifestOnly,
            progress: { last = $0 }
        )
        let written = try generator.run()

        let target = manifestURL.standardizedFileURL
        let writtenURL = outDir.appendingPathComponent("manifest.json").standardizedFileURL
        if target != writtenURL {
            try JSON.prettyString(written.jsonValue).write(to: target, atomically: true, encoding: .utf8)
        }
        print("\(written.entries.count) WAVs (last: \(last)), manifest at \(manifestURL.path)")
    }
}

struct CommandFile {
    static func parse(_ text: String) -> [CommandSpec] {
        var out = [CommandSpec]()
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            let parts = trimmed.split(separator: "\t", maxSplits: 3).map(String.init)
            guard parts.count >= 2 else { continue }
            let group = parts.count > 2 && !parts[2].isEmpty ? parts[2] : "everyday"
            var tree: String? = parts.count > 3 && !parts[3].isEmpty ? parts[3] : nil
            if tree == nil, group == "safari" { tree = "tests/fixtures/safari_tree.txt" }
            out.append(CommandSpec(id: parts[0], text: parts[1], group: group, tree: tree))
        }
        return out
    }
}

func commandsFromFile(_ url: URL) throws -> [CommandSpec] {
    CommandFile.parse(try String(contentsOf: url, encoding: .utf8))
}