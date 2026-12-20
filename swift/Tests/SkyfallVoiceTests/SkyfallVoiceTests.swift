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