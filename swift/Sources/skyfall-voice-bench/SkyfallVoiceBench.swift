import ArgumentParser
import Foundation

@main
struct SkyfallVoiceBench: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "skyfall-voice-bench",
        abstract: "Voice input spike for Skyfall: fixtures, streamed bench, echo/barge-in.",
        version: "0.1.0",
        subcommands: [
            VoiceGenerate.self,
            Run.self,
            Echo.self,
            BargeIn.self,
            Record.self,
            Decide.self,
            E2E.self,
            Filler.self,
            TreeWalk.self,
            Pause.self, Wake.self,
        ]
    )
}