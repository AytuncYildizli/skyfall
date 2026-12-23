import ArgumentParser
import Foundation
import SkyfallCore
import SkyfallSession
import SkyfallVoice

// ---------------------------------------------------------------------------
// pause — how often is a transcript made at the pause already the final one?
//
// Planning ahead only pays when the early text equals the final transcript.
// For each clip this compares one decode shortly after the speech ends with
// the decode at the endpoint, and counts how often `PauseDetector` hears that
// pause at all: background noise can hide it.
// ---------------------------------------------------------------------------

struct Pause: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "pause",
        abstract: "Compare a decode at the pause with the transcript at the endpoint."
    )

    @Option(help: "Comma-separated noise variants.")
    var noises: String = "clean,pink,hum"

    @Option(help: "Use only every Nth clip, for a quick look.")
    var every: Int = 1

    @Flag(help: "Print every clip whose text differs.")
    var verbose = false

    func run() throws {
        let paths = BenchPaths()
        let engine = try VoiceEngine(modelsRoot: paths.repoRoot.appendingPathComponent("models"))
        let wanted = Set(noises.split(separator: ",").map(String.init))
        let entries = try VoiceManifest.load(paths.manifestFile).entries.filter { wanted.contains($0.noise) }
            .enumerated().filter { $0.offset % max(1, every) == 0 }.map(\.element)
        var tally = [String: (clips: Int, heard: Int, agreed: Int)]()
        var delays = [Double]()
        var decodes = [Double]()
        for entry in entries {
            let audio = try WavFile.readMono16k(paths.wavDir.appendingPathComponent(entry.file)).samples
            let speechEnd = entry.speechEndSample * 16000 / entry.sampleRate
            let end = min(audio.count, speechEnd + 4800)
            var detector = PauseDetector()
            var paused: Int?
            var offset = 0
            // 100 ms at a time, as the microphone delivers it.
            while offset < end {
                let next = min(offset + 1600, end)
                if detector.accept(audio[offset..<next]) { paused = next }
                offset = next
            }
            var counts = tally[entry.noise] ?? (0, 0, 0)
            counts.clips += 1
            // An earlier pause is one inside the sentence.
            if let paused, paused > speechEnd - 1600 {
                counts.heard += 1
                delays.append(Double(paused - speechEnd) / 16)
                let started = DispatchTime.now()
                let early = normalizeText(try engine.recognizer.transcribe(Array(audio[..<paused])))
                decodes.append(elapsedMsPublic(started))
                let final = normalizeText(try engine.recognizer.transcribe(Array(audio[..<end])))
                if early == final {
                    counts.agreed += 1
                } else if verbose {
                    print("  \(entry.file): \u{201C}\(early)\u{201D}, at the endpoint \u{201C}\(final)\u{201D}")
                }
            }
            tally[entry.noise] = counts
        }
        for (noise, counts) in tally.sorted(by: { $0.key < $1.key }) {
            print("\(noise): \(counts.clips) clips, pause heard \(counts.heard), same text \(counts.agreed)")
        }
        guard !delays.isEmpty else { return }
        delays.sort()
        decodes.sort()
        print("pause heard \(Int(delays[delays.count / 2])) ms after the speech (median), decode \(Int(decodes[decodes.count / 2])) ms")
    }
}
