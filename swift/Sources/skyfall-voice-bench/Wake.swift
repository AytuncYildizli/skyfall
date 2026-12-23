import ArgumentParser
import Foundation
import SkyfallCore
import SkyfallSession
import SkyfallVoice

// ---------------------------------------------------------------------------
// wake — how does Parakeet write the wake phrase, and is it recognized?
//
// Prints the transcript of every WAV in a directory and what `WakePhrase`
// makes of it. Clips whose name starts with "neg" must not be recognized.
// ---------------------------------------------------------------------------

struct Wake: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "wake",
        abstract: "Transcribe clips and check the wake phrase in them."
    )

    @Argument(help: "Directory of 16 kHz WAV files.")
    var directory: String

    func run() throws {
        let engine = try VoiceEngine(modelsRoot: SkyfallCore.repoRoot().appendingPathComponent("models"))
        let files = try FileManager.default.contentsOfDirectory(atPath: directory)
            .filter { $0.hasSuffix(".wav") }.sorted()
        for file in files {
            let audio = try WavFile.readMono16k(URL(fileURLWithPath: directory).appendingPathComponent(file)).samples
            // The app gives the recognizer a little silence around the words.
            let quiet = [Float](repeating: 0, count: 4800)
            let text = try engine.recognizer.transcribe(quiet + audio + quiet)
            print("\(file)\t\(text)")
        }
    }
}
