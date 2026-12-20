import XCTest
import SkyfallVoice
import SkyfallCore

// Deterministic unit tests for the voice spike library: normalization, WER,
// WAV round-tripping, silence padding, and noise mixing.

final class SkyfallVoiceTests: XCTestCase {
    func testNormalizeText() {
        let normalized = normalizeText("Press 7, then open Safari!")
        XCTAssertFalse(normalized.isEmpty)
        XCTAssertFalse(normalized.contains("!"))
        XCTAssertEqual(normalized, normalized.lowercased())
    }

    func testWordErrorRate() {
        XCTAssertEqual(wordErrorRate(reference: "press seven", hypothesis: "press seven"), 0)
        // 1 substitution out of 2 words.
        XCTAssertEqual(wordErrorRate(reference: "press seven", hypothesis: "press eleven"), 0.5, accuracy: 0.001)
        // Number words map to digits on both sides before comparison.
        XCTAssertEqual(wordErrorRate(reference: "press seven", hypothesis: "press 7"), 0)
        XCTAssertGreaterThan(wordErrorRate(reference: "press seven", hypothesis: "press seventeen"), 0)
        // Empty transcript against a real command: full miss, not a trap.
        XCTAssertEqual(wordErrorRate(reference: "press seven", hypothesis: ""), 1)
        XCTAssertEqual(wordErrorRate(reference: "", hypothesis: ""), 0)
    }

    func testExactMatch() {
        XCTAssertTrue(exactMatch(reference: "Press seven", hypothesis: "press 7"))
        XCTAssertTrue(exactMatch(reference: "Press seven", hypothesis: "PRESS seven."))
        XCTAssertFalse(exactMatch(reference: "Press seven", hypothesis: "press eight"))
    }

    func testWordOverlap() {
        XCTAssertEqual(wordOverlap("click the search button", "click the search button"), 1.0, accuracy: 0.001)
        XCTAssertEqual(wordOverlap("click the search button", "open notes"), 0)
        XCTAssertGreaterThan(wordOverlap("click the search button", "the search"), 0.4)
    }

    func testWavRoundTrip() throws {
        let samples = (0..<1600).map { Float(sin(Double($0) * 0.05)) * 0.5 }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("skyfall-voice-test-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try WavFile(sampleRate: 16000, samples: samples).write(to: url)
        let read = try WavFile.read(url)
        XCTAssertEqual(read.sampleRate, 16000)
        XCTAssertEqual(read.samples.count, samples.count)
        for index in samples.indices {
            XCTAssertEqual(read.samples[index], samples[index], accuracy: 0.001)
        }
    }

    func testPadSilence() {
        let samples: [Float] = [0.5, 0.6, 0.7]
        let padded = padSilence(samples, sampleRate: 16000, before: 0.5, after: 1.5)
        XCTAssertEqual(padded.count, samples.count + 8000 + 24000)
        XCTAssertEqual(padded[0], 0)
        XCTAssertEqual(padded[8000], 0.5)
        XCTAssertEqual(padded.last!, 0)
    }

    func testMixNoiseSnr() {
        let speech = (0..<16000).map { Float(sin(Double($0) * 0.02)) * 0.8 }
        var seed: UInt64 = 0x5EED
        func nextNoise() -> Float {
            seed = seed &* 2862933555777941757 &+ 3037000493
            return Float(seed >> 11) / Float(1 << 42) - 1
        }
        let noise = (0..<16000).map { _ in nextNoise() * 0.5 }
        let mixed = mixNoise(into: speech, noise: noise, snrDb: 10, speechRange: 0..<speech.count)
        XCTAssertEqual(mixed.count, speech.count)
        let speechPower = speech.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(speech.count)
        let mixedPower = mixed.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(mixed.count)
        // Speech plus noise at 10 dB SNR: total power ≈ 1.1x the speech power.
        let ratio = mixedPower / speechPower
        XCTAssertGreaterThan(ratio, 1.0)
        XCTAssertLessThan(ratio, 1.25)
    }

    func testTreeParseAndRuleMatches() throws {
        let root = repoRootForTests()
        let tree = root.appendingPathComponent("bench/everyday/safari_tree.txt")
        guard FileManager.default.fileExists(atPath: tree.path) else {
            throw XCTSkip("safari_tree.txt fixture missing")
        }
        let elements = try parseTreeFile(tree)
        XCTAssertFalse(elements.isEmpty)
        let matches = ruleMatches(elements, phrase: "new tab")
        XCTAssertFalse(matches.isEmpty)
    }
}

// ---------------------------------------------------------------------------
// WAV I/O: the bench feeds any rate, width and channel count through
// readMono16k, so the converters get their own deterministic tests.
// ---------------------------------------------------------------------------

final class WavIOTests: XCTestCase {
    /// Write a RIFF/WAVE file by hand: any format tag, bit width, channel
    /// count and rate, so the read path meets formats `write` never emits.
    private func writeWav(
        _ url: URL, formatTag: UInt16, bits: Int, channels: Int, rate: Int, frames: [[Float]]
    ) throws {
        var data = Data()
        func u32(_ value: UInt32) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        func u16(_ value: UInt16) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        let bytesPerSample = bits / 8
        let dataSize = frames.count * channels * bytesPerSample
        data.append(contentsOf: Array("RIFF".utf8))
        u32(UInt32(36 + dataSize))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        u32(16)
        u16(formatTag)
        u16(UInt16(channels))
        u32(UInt32(rate))
        u32(UInt32(rate * channels * bytesPerSample))
        u16(UInt16(channels * bytesPerSample))
        u16(UInt16(bits))
        data.append(contentsOf: Array("data".utf8))
        u32(UInt32(dataSize))
        for frame in frames {
            for channel in 0..<channels {
                let sample = max(-1.0, min(1.0, frame[channel]))
                switch (formatTag, bits) {
                case (1, 16):
                    u16(UInt16(bitPattern: Int16((sample * 32767).rounded())))
                case (1, 24):
                    let raw = Int32((sample * 8388607).rounded())
                    data.append(contentsOf: [
                        UInt8(raw & 0xFF), UInt8((raw >> 8) & 0xFF), UInt8((raw >> 16) & 0xFF),
                    ])
                case (1, 32):
                    u32(UInt32(bitPattern: Int32((sample * 2147483647).rounded())))
                case (3, 32):
                    u32(sample.bitPattern)
                default:
                    XCTFail("test helper: unsupported format")
                }
            }
        }
        try data.write(to: url)
    }

    private func tempWav() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("skyfall-wavio-test-\(UUID().uuidString).wav")
    }

    func testReadMono16kResamples24kInt16() throws {
        let url = tempWav()
        defer { try? FileManager.default.removeItem(at: url) }
        let frames = (0..<12000).map { [Float(sin(Double($0) * 0.05)) * 0.5] }
        try writeWav(url, formatTag: 1, bits: 16, channels: 1, rate: 24000, frames: frames)
        let raw = try WavFile.read(url)
        XCTAssertEqual(raw.sampleRate, 24000)
        XCTAssertEqual(raw.samples.count, 12000)
        let converted = try WavFile.readMono16k(url)
        XCTAssertEqual(converted.sampleRate, 16000)
        XCTAssertEqual(converted.samples.count, 8000, accuracy: 2)
        // A 0.5-amplitude sine stays a 0.5-amplitude sine through the filter.
        XCTAssertLessThan(converted.samples.map { abs($0) }.max() ?? 1, 0.6)
        XCTAssertGreaterThan(converted.samples.map { abs($0) }.max() ?? 0, 0.3)
    }

    /// Round 11b: the bench converter and afconvert must render the same
    /// file the same way - the old boxcar lost the onsets of 24 kHz `say`
    /// renders, and the transcripts proved it.
    func testResamplerMatchesAfconvert() throws {
        let url = tempWav()
        defer { try? FileManager.default.removeItem(at: url) }
        // 24 kHz with a sharp onset: silence, then a ramped-in burst.
        let frames = (0..<24000).map { i -> [Float] in
            guard i >= 2400 else { return [0] }
            let envelope = min(1, Float(i - 2400) / 24)
            return [Float(sin(Double(i) * 0.09)) * 0.5 * envelope]
        }
        try writeWav(url, formatTag: 1, bits: 16, channels: 1, rate: 24000, frames: frames)

        let referenceURL = url.deletingPathExtension().appendingPathExtension("ref.wav")
        defer { try? FileManager.default.removeItem(at: referenceURL) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
        process.arguments = [
            "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", url.path, referenceURL.path,
        ]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)

        let reference = try WavFile.read(referenceURL)
        let bench = try WavFile.readMono16k(url)
        XCTAssertEqual(bench.sampleRate, 16000)
        XCTAssertEqual(bench.samples.count, reference.samples.count, accuracy: 2)

        // Pearson correlation over the overlapping samples: the two renders
        // must be the same signal, not merely the same length.
        let count = min(bench.samples.count, reference.samples.count)
        var benchMean: Double = 0
        var referenceMean: Double = 0
        for index in 0..<count {
            benchMean += Double(bench.samples[index])
            referenceMean += Double(reference.samples[index])
        }
        benchMean /= Double(count)
        referenceMean /= Double(count)
        var numerator: Double = 0
        var benchVariance: Double = 0
        var referenceVariance: Double = 0
        for index in 0..<count {
            let bench = Double(bench.samples[index]) - benchMean
            let reference = Double(reference.samples[index]) - referenceMean
            numerator += bench * reference
            benchVariance += bench * bench
            referenceVariance += reference * reference
        }
        let correlation = numerator / (benchVariance * referenceVariance).squareRoot()
        XCTAssertGreaterThan(correlation, 0.99)

        // The onset survives: the first loud sample sits at the same place
        // in both renders.
        func onset(_ samples: [Float]) -> Int {
            samples.firstIndex { abs($0) > 0.1 } ?? -1
        }
        let benchOnset = onset(bench.samples)
        let referenceOnset = onset(reference.samples)
        XCTAssertGreaterThanOrEqual(benchOnset, 0)
        XCTAssertLessThanOrEqual(abs(benchOnset - referenceOnset), 2)
    }

    func testReadMono16kDownmixesStereo44Float32() throws {
        let url = tempWav()
        defer { try? FileManager.default.removeItem(at: url) }
        let frames = (0..<22050).map { i in
            let sample = Float(sin(Double(i) * 0.03)) * 0.4
            return [sample, sample]
        }
        try writeWav(url, formatTag: 3, bits: 32, channels: 2, rate: 44100, frames: frames)
        let converted = try WavFile.readMono16k(url)
        XCTAssertEqual(converted.sampleRate, 16000)
        XCTAssertEqual(converted.samples.count, 8000, accuracy: 2)
        XCTAssertLessThan(converted.samples.map { abs($0) }.max() ?? 1, 0.5)
    }

    func testReadMono16kPassesThrough16k() throws {
        let url = tempWav()
        defer { try? FileManager.default.removeItem(at: url) }
        let frames = (0..<1600).map { [Float(sin(Double($0) * 0.05)) * 0.5] }
        try writeWav(url, formatTag: 1, bits: 16, channels: 1, rate: 16000, frames: frames)
        let converted = try WavFile.readMono16k(url)
        XCTAssertEqual(converted.sampleRate, 16000)
        XCTAssertEqual(converted.samples.count, 1600)
        for index in frames.indices {
            XCTAssertEqual(converted.samples[index], frames[index][0], accuracy: 0.001)
        }
    }

    func testRead24BitIntSamples() throws {
        let url = tempWav()
        defer { try? FileManager.default.removeItem(at: url) }
        let frames = (0..<12000).map { [Float(sin(Double($0) * 0.05)) * 0.5] }
        try writeWav(url, formatTag: 1, bits: 24, channels: 1, rate: 24000, frames: frames)
        let raw = try WavFile.read(url)
        XCTAssertEqual(raw.samples.count, 12000)
        // Sign extension and scaling: sin(0.05) * 0.5 ≈ 0.025 at sample 1.
        XCTAssertGreaterThan(raw.samples[1], 0.02)
        XCTAssertLessThan(raw.samples[1], 0.03)
        let converted = try WavFile.readMono16k(url)
        XCTAssertEqual(converted.samples.count, 8000, accuracy: 2)
    }
}

func repoRootForTests() -> URL {
    var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    for _ in 0..<8 {
        if FileManager.default.fileExists(atPath: dir.appendingPathComponent("swift/Package.swift").path) {
            return dir
        }
        dir = dir.deletingLastPathComponent()
    }
    return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
}