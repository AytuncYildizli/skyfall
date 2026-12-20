import AVFoundation
import Foundation
import SkyfallCore

// ---------------------------------------------------------------------------
// Generator — synthetic fixture audio via macOS `say`
// ---------------------------------------------------------------------------

/// Deterministic seeded RNG (splitmix64) so noise fixtures are reproducible.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state = state &+ 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

/// Paul Kellet's pink-noise filter; `rand` supplies uniform noise in [-1, 1].
func pinkNoise(count: Int, rand: inout SplitMix64) -> [Float] {
    var b0: Float = 0, b1: Float = 0, b2: Float = 0, b3: Float = 0, b4: Float = 0, b5: Float = 0, b6: Float = 0
    var out = [Float](repeating: 0, count: count)
    for index in 0..<count {
        let white = Float(Double(rand.next() % 10000) / 5000.0 - 1.0)
        b0 = 0.99886 * b0 + white * 0.0555179
        b1 = 0.99332 * b1 + white * 0.0750759
        b2 = 0.96900 * b2 + white * 0.1538520
        b3 = 0.86650 * b3 + white * 0.3104856
        b4 = 0.55000 * b4 + white * 0.5329522
        b5 = -0.7616 * b5 - white * 0.0168980
        out[index] = (b0 + b1 + b2 + b3 + b4 + b5 + b6 + white * 0.5362) * 0.11
        b6 = white * 0.115926
    }
    return out
}

/// Steady low fan hum: 60 Hz fundamental with falling harmonics, normalised
/// to peak 1.
func fanHum(count: Int, sampleRate: Double) -> [Float] {
    var out = [Float](repeating: 0, count: count)
    let harmonics: [(Double, Float)] = [(60, 1.0), (120, 0.5), (180, 0.25), (240, 0.12)]
    for index in 0..<count {
        let t = Double(index) / sampleRate
        var value: Float = 0
        for (frequency, amplitude) in harmonics {
            value += amplitude * Float(sin(2 * .pi * frequency * t))
        }
        out[index] = value
    }
    let peak = out.map(abs).max() ?? 1
    if peak > 0 {
        for index in out.indices { out[index] /= peak }
    }
    return out
}

/// Mean square power over `range`.
func meanPower(_ samples: [Float], _ range: Range<Int>) -> Float {
    guard !range.isEmpty else { return 0 }
    var sum: Float = 0
    for index in range { sum += samples[index] * samples[index] }
    return sum / Float(range.count)
}

/// Mix `noise` into `speech` at `snrDb` signal-to-noise ratio, measured over
/// the speech region. Output is clipped to [-1, 1] and scaled to avoid
/// clipping when the speech is loud.
public func mixNoise(into speech: [Float], noise: [Float], snrDb: Float = 10, speechRange: Range<Int>) -> [Float] {
    let signalPower = meanPower(speech, speechRange)
    let noisePower = meanPower(noise, 0..<noise.count)
    guard signalPower > 0, noisePower > 0 else { return speech }
    let target = signalPower / pow(10, snrDb / 10)
    var scale = sqrt(target / noisePower)
    // Keep the mix inside [-1, 1]: bound by the loudest combined sample.
    let speechPeak = speech.map(abs).max() ?? 1
    let noisePeak = (0..<min(speech.count, noise.count)).map { abs(noise[$0]) }.max() ?? 1
    let mixPeak = speechPeak + scale * noisePeak
    if mixPeak > 0.98 { scale *= 0.98 / mixPeak }
    var out = [Float](repeating: 0, count: min(speech.count, noise.count))
    for index in out.indices {
        out[index] = max(-1, min(1, speech[index] + scale * noise[index]))
    }
    return out
}

/// Read a `say` WAVE (16 kHz mono LEI16) into float samples. AVAudioFile's
/// processing format already decodes Int16 to Float32, so no converter is
/// needed as long as the rate and channel count match.
func readSayAudio(_ url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    guard file.fileFormat.sampleRate == 16000, file.fileFormat.channelCount == 1 else {
        throw SkyfallVoiceError("say audio is \(file.fileFormat), expected 16 kHz mono")
    }
    guard let buffer = AVAudioPCMBuffer(
        pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)
    ) else {
        throw SkyfallVoiceError("buffer allocation failed")
    }
    try file.read(into: buffer)
    guard let channel = buffer.floatChannelData?[0] else { return [] }
    return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
}

public struct FixtureGenerator {
    public var repoRoot: URL
    /// Directory the WAVs and manifest.json land in.
    public var outDir: URL
    /// `say` voice names, in order.
    public var voices: [String]
    /// Rate offsets in percent (0 = voice default).
    public var rates: [Int]
    /// Generate noisy copies of every clean file.
    public var noisy: Bool
    /// Skip `say`; rebuild manifest.json from the WAVs already on disk.
    public var manifestOnly: Bool = false
    public var progress: (String) -> Void

    public init(
        repoRoot: URL, outDir: URL, voices: [String], rates: [Int], noisy: Bool,
        manifestOnly: Bool = false,
        progress: @escaping (String) -> Void = { _ in }
    ) {
        self.repoRoot = repoRoot
        self.outDir = outDir
        self.voices = voices
        self.rates = rates
        self.noisy = noisy
        self.manifestOnly = manifestOnly
        self.progress = progress
    }

    /// Words-per-minute `say` uses at the default rate for one voice, measured
    /// with a calibration phrase so "+20%" is exact per voice.
    func defaultRate(voice: String) throws -> Double {
        let phrase = "press seven scroll down open calculator and add two and two"
        let words = phrase.split(separator: " ").count
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("skyfall-say-cal-\(abs(voice.hashValue)).wav")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try runSay(voice: voice, rate: nil, text: phrase, out: tmp)
        let samples = try readSayAudio(tmp)
        let seconds = Double(samples.count) / 16000
        guard seconds > 0.2 else {
            throw SkyfallVoiceError("calibration for voice \(voice) produced \(seconds) s")
        }
        return Double(words) / seconds * 60
    }

    func runSay(voice: String, rate: Double?, text: String, out: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        var arguments = ["-v", voice, "-o", out.path, "--file-format", "WAVE", "--data-format=LEI16@16000"]
        if let rate { arguments += ["-r", String(rate)] }
        arguments.append(text)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let message = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw SkyfallVoiceError("say failed for \(voice): \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    /// Generate every fixture and write manifest.json. Returns the entries.
    public func run() throws -> VoiceManifest {
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let specs = commandSpecs()
        var entries = [ManifestEntry]()
        var rateCache = [String: Double]()
        var noiseCachePink = [Float]()
        var noiseCacheHum = [Float]()

        for spec in specs {
            for voice in voices {
                let baseRate = try rateCache.getOrInsert(voice) { try self.defaultRate(voice: voice) }
                for rate in rates {
                    if manifestOnly {
                        for variant in ["clean", "pink", "hum"] {
                            let name = "\(spec.id)--\(slug(voice))--r\(rate)\(variant == "clean" ? "" : "-\(variant)").wav"
                            let url = outDir.appendingPathComponent(name)
                            guard FileManager.default.fileExists(atPath: url.path) else { continue }
                            let samples = try WavFile.read(url).samples
                            guard let bounds = speechBounds(samples, threshold: 0.01, window: 16) else {
                                throw SkyfallVoiceError("no speech detected in \(name)")
                            }
                            entries.append(ManifestEntry(
                                id: spec.id, command: spec.text, group: spec.group, file: name,
                                voice: voice, ratePercent: rate, noise: variant, sampleRate: 16000,
                                speechStartSample: bounds.start, speechEndSample: bounds.end,
                                totalSamples: samples.count
                            ))
                            progress(name)
                        }
                        continue
                    }
                    let rateWpm = rate == 0 ? baseRate : baseRate * (1 + Double(rate) / 100)
                    let aiff = FileManager.default.temporaryDirectory
                        .appendingPathComponent("skyfall-say-\(spec.id)-\(slug(voice))-r\(rate).wav")
                    defer { try? FileManager.default.removeItem(at: aiff) }
                    try runSay(voice: voice, rate: rateWpm, text: spec.text, out: aiff)
                    var samples = try readSayAudio(aiff)
                    samples = padSilence(samples, sampleRate: 16000, before: 0.5, after: 1.5)
                    guard let bounds = speechBounds(samples, threshold: 0.01, window: 16) else {
                        throw SkyfallVoiceError("no speech detected in \(spec.id)/\(voice)/r\(rate)")
                    }
                    var variants: [(String, [Float])] = [("clean", samples)]
                    if noisy {
                        var pinkRng = SplitMix64(seed: 0x5EED)
                        if noiseCachePink.isEmpty { noiseCachePink = pinkNoise(count: samples.count, rand: &pinkRng) }
                        if noiseCacheHum.isEmpty { noiseCacheHum = fanHum(count: samples.count, sampleRate: 16000) }
                        let speechRange = bounds.start..<bounds.end
                        let pink = mixNoise(into: samples, noise: noiseCachePink, speechRange: speechRange)
                        let hum = mixNoise(into: samples, noise: noiseCacheHum, speechRange: speechRange)
                        variants.append(("pink", pink))
                        variants.append(("hum", hum))
                    }
                    for (variant, voiceSamples) in variants {
                        let name = "\(spec.id)--\(slug(voice))--r\(rate)\(variant == "clean" ? "" : "-\(variant)").wav"
                        let url = outDir.appendingPathComponent(name)
                        try WavFile(sampleRate: 16000, samples: voiceSamples).write(to: url)
                        entries.append(ManifestEntry(
                            id: spec.id, command: spec.text, group: spec.group, file: name,
                            voice: voice, ratePercent: rate, noise: variant, sampleRate: 16000,
                            speechStartSample: bounds.start, speechEndSample: bounds.end,
                            totalSamples: voiceSamples.count
                        ))
                        progress(name)
                    }
                }
            }
        }
        let manifest = VoiceManifest(entries: entries)
        try JSON.prettyString(manifest.jsonValue).write(
            to: outDir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8
        )
        return manifest
    }
}

func slug(_ voice: String) -> String {
    voice.lowercased()
        .replacingOccurrences(of: "(", with: "")
        .replacingOccurrences(of: ")", with: "")
        .split(separator: " ")
        .map(String.init)
        .joined(separator: "-")
}

extension Dictionary {
    /// Get-or-compute for a value cache.
    mutating func getOrInsert(_ key: Key, _ compute: () throws -> Value) rethrows -> Value {
        if let existing = self[key] { return existing }
        let value = try compute()
        self[key] = value
        return value
    }
}