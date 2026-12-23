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

    @Flag(help: "Print only the clips it got wrong.")
    var quietly = false

    func run() throws {
        let engine = try VoiceEngine(modelsRoot: SkyfallCore.repoRoot().appendingPathComponent("models"))
        let files = try FileManager.default.contentsOfDirectory(atPath: directory)
            .filter { $0.hasSuffix(".wav") }.sorted()
        var heard = 0, asked = 0, falseAlarms = 0
        for file in files {
            let audio = try WavFile.readMono16k(URL(fileURLWithPath: directory).appendingPathComponent(file)).samples
            // The app gives the recognizer a little silence around the words.
            let quiet = [Float](repeating: 0, count: 4800)
            let text = try engine.recognizer.transcribe(quiet + audio + quiet)
            let isDecoy = file.hasPrefix("neg"), nameAlone = file.contains("-Skyfall-what")
            let rest = afterWakePhrase(text, nameAlone: nameAlone)
            if isDecoy {
                if rest != nil { falseAlarms += 1 }
            } else {
                asked += 1
                if rest != nil { heard += 1 }
            }
            if quietly, isDecoy == (rest == nil) { continue }
            print("\(rest == nil ? "-" : "heard")\t\(file)\t\(text)")
        }
        print("heard \(heard) of \(asked), false alarms \(falseAlarms) of \(files.count - asked)")
    }
}
