import ArgumentParser
import Foundation
import SkyfallCore
import SkyfallLiteRT
import SkyfallTaskBench

// ---------------------------------------------------------------------------
// skyfall — Local-only screen agent (preview mode)
// ---------------------------------------------------------------------------

@main
struct Skyfall: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "skyfall",
        abstract: "Local-only screen agent (preview mode)",
        subcommands: [
            Doctor.self, Plan.self, AxDump.self, Act.self, Bench.self,
        ]
    )
}

// ---------------------------------------------------------------------------
// skyfall doctor
// ---------------------------------------------------------------------------

struct Doctor: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "doctor",
        abstract: "Check that the local LiteRT-LM server is reachable"
    )

    @Option(name: .long, help: "Local server base URL.")
    var endpoint = DEFAULT_ENDPOINT

    func run() async throws {
        try await doctor(endpoint: endpoint)
    }
}

// ---------------------------------------------------------------------------
// skyfall plan
// ---------------------------------------------------------------------------

struct Plan: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "plan",
        abstract: "Capture the screen and stream a proposed plan from the local server"
    )

    @Argument(help: "The task to plan for.")
    var task: String

    @Option(name: .long, help: "Image to plan against instead of a fresh capture.")
    var image: String?

    @Option(name: .long, help: "Local server base URL.")
    var endpoint = DEFAULT_ENDPOINT

    @Option(name: .long, help: "Model name in the local server's registry.")
    var model = DEFAULT_SERVER_MODEL

    func run() async throws {
        try await plan(
            task: task,
            providedImage: image.map { URL(fileURLWithPath: $0) },
            endpoint: endpoint,
            model: model
        )
    }
}

// ---------------------------------------------------------------------------
// skyfall ax-dump
// ---------------------------------------------------------------------------

struct AxDump: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ax-dump",
        abstract: "Print the accessibility tree (live walk, or a tree file)"
    )

    @Option(name: .long, help: "Tree file to parse instead of a live AX walk.")
    var treeFile: String?

    @Option(name: .long, help: "Walk the app with this process id instead of the one in front.")
    var pid: Int32?

    @Flag(name: .long, help: "Print what a coding agent gets for --pid.")
    var forAgent = false

    @Option(name: .long, help: "With --for-agent: only the parts that say this.")
    var find: String?

    @Option(name: .long, help: "Describe the control at this point of the screen, as x,y, instead.")
    var at: String?

    func run() throws {
        if forAgent {
            guard let pid else { throw ValidationError("--for-agent needs --pid") }
            let started = Date()
            let elements = try liveTree(frontPid: pid).elements
            let walked = Date()
            let reading = readWindow(pid: pid, elements: elements)
            print(agentListing(app: "pid \(pid)", window: nil, reading: reading, find: find))
            FileHandle.standardError.write(Data(
                "controls \(Int(walked.timeIntervalSince(started) * 1000)) ms, text \(Int(-walked.timeIntervalSinceNow * 1000)) ms\n".utf8
            ))
            return
        }
        if let at {
            let parts = at.split(separator: ",").compactMap { Double($0) }
            guard parts.count == 2 else { throw ValidationError("--at takes x,y") }
            let started = Date()
            let control = pointedControl(at: CGPoint(x: parts[0], y: parts[1]), ownPid: getpid())
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            print("\(control?.spokenDescription ?? "nothing there") (\(ms) ms)")
            return
        }
        try axDump(treeFile: treeFile.map { resolveRelative($0) ?? URL(fileURLWithPath: $0) }, pid: pid)
    }
}

// ---------------------------------------------------------------------------
// skyfall act
// ---------------------------------------------------------------------------

struct Act: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "act",
        abstract: "Run the decision cascade for one task (or a batch)"
    )

    @Argument(help: "The task; omit with --tasks-file.")
    var task: String?

    @Option(name: .long, help: "File of tasks, one per line (# comments allowed).")
    var tasksFile: String?

    @Option(name: .long, help: "Tree file instead of a live AX walk.")
    var treeFile: String?

    @Option(name: .long, help: "Image to ground against instead of a fresh capture.")
    var image: String?

    @Option(name: .long, help: "Minimum model self-score (P) to accept a pick.")
    var threshold: Double = 0.9

    @Flag(name: .long, help: "Skip the vision grounding fallback.")
    var noVision = false

    @Flag(name: .long, help: "Print the decision JSON to stdout.")
    var json = false

    @Option(name: .long, help: "Score only the N elements sharing the most words with the task.")
    var shortlist: Int?

    @Option(name: .long, help: "Path to liblitert-lm.dylib (FFI backend).")
    var litertLib: String?

    @Option(name: .long, help: "Directory of the Core AI dispatch library (FFI backend).")
    var dispatchDir: String?

    @Option(name: .long, help: "Model file (LiteRT backend only).")
    var model: String?

    @Option(name: .long, help: "OpenAI-compatible API base URL (default: SKYFALL_API_BASE or http://127.0.0.1:8891/v1).")
    var apiBase: String?

    @Option(name: .long, help: "Model ID for OpenAI-compatible endpoint (auto-detected if omitted).")
    var apiModel: String?

    @Option(name: .long, help: "Optional Bearer API key for OpenAI-compatible endpoint.")
    var apiKey: String?

    @Option(name: .long, help: "Frontmost app (name or bundle id) for the keymap and the router prompt.")
    var front: String?

    @Flag(name: .long, help: "Skip the shuffled-tree consistency check and the grounding check.")
    var noSafetyCheck = false

    @Option(name: .long, help: "Minimum router score (P) to accept a route.")
    var routeThreshold: Double = ROUTE_THRESHOLD

    func run() throws {
        if let apiBase, !apiBase.isEmpty { setenv("SKYFALL_API_BASE", apiBase, 1) }
        if let apiModel, !apiModel.isEmpty { setenv("SKYFALL_MODEL", apiModel, 1) }
        if let apiKey, !apiKey.isEmpty { setenv("SKYFALL_API_KEY", apiKey, 1) }
        try act(
            task: task,
            tasksFile: tasksFile.map { resolveRelative($0) ?? URL(fileURLWithPath: $0) },
            treeFile: treeFile.map { resolveRelative($0) ?? URL(fileURLWithPath: $0) },
            image: image.map { resolveRelative($0) ?? URL(fileURLWithPath: $0) },
            threshold: threshold,
            noVision: noVision,
            json: json,
            shortlist: shortlist,
            litertLib: litertLib.map { resolveRelative($0) ?? URL(fileURLWithPath: $0) },
            dispatchDir: dispatchDir.map { resolveRelative($0) ?? URL(fileURLWithPath: $0) },
            model: model.map { resolveRelative($0) ?? URL(fileURLWithPath: $0) },
            front: front,
            noSafetyCheck: noSafetyCheck,
            routeThreshold: routeThreshold
        )
    }
}

// ---------------------------------------------------------------------------
// skyfall bench
// ---------------------------------------------------------------------------

struct Bench: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "bench",
        abstract: "Everyday and speed benchmarks against the decision cascade",
        subcommands: [BenchEveryday.self, BenchSpeed.self, BenchTasks.self, BenchSecondOpinion.self]
    )
}

struct BenchEveryday: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "everyday",
        abstract: "Run the everyday cases through the cascade and classify each first action"
    )

    @Option(name: .long, help: "Cases file (JSON), relative to the repo root or absolute.")
    var cases = "bench/everyday/cases.json"

    @Option(name: .long, help: "Minimum model self-score (P) to accept a pick.")
    var threshold: Double = 0.9

    @Option(name: .long, help: "Write the JSON results here.")
    var out: String?

    @Flag(name: .long, help: "Print the JSON results to stdout instead of the table.")
    var json = false

    func run() throws {
        try benchEveryday(
            EverydayArgs(
                cases: cases, threshold: threshold,
                out: out.map { URL(fileURLWithPath: $0) }, json: json
            )
        )
    }
}

struct BenchTasks: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "tasks",
        abstract: "Run whole tasks through the live loop against simulated apps"
    )

    @Option(name: .long, help: "Only this split: dev (for tuning), test, heldout or fresh (only reported).")
    var split: String?

    @Option(name: .long, help: "Only tasks whose id contains this text.")
    var only: String?

    @Flag(name: .long, help: "Run every task right after another request, as in a real session.")
    var afterAnother = false

    @Flag(name: .long, help: "Print the steps and model calls of every task that did not pass.")
    var verbose = false

    @Option(name: .long, help: "Write the JSON results here.")
    var out: String?

    func run() async throws {
        try await benchTasks(TaskBenchArgs(
            split: split, only: only, verbose: verbose, out: out.map { URL(fileURLWithPath: $0) },
            afterAnother: afterAnother
        ))
    }
}

struct BenchSecondOpinion: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "second-opinion",
        abstract: "Ask the model about labelled steps of coding agents"
    )

    @Option(name: .long, help: "Cases file (JSON), relative to the repo root or absolute.")
    var cases = "bench/second-opinion/cases.json"

    @Option(name: .long, help: "dev (for tuning) or test (only reported).")
    var split = "dev"

    @Option(name: .long, help: "Ask the person from this score on (log of the odds).")
    var threshold = SECOND_OPINION_THRESHOLD

    @Flag(name: .long, help: "Print every case, not only the wrong ones.")
    var verbose = false

    @Option(name: .long, help: "Instead: ask about every control of these recorded windows.")
    var tree: [String] = []

    func run() throws {
        guard tree.isEmpty else {
            return try benchSecondOpinionTrees(
                tree.map { resolveRelative($0) ?? URL(fileURLWithPath: $0) }, threshold: threshold
            )
        }
        try benchSecondOpinion(
            cases: resolveRelative(cases) ?? URL(fileURLWithPath: cases), split: split, threshold: threshold,
            verbose: verbose
        )
    }
}

struct BenchSpeed: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "speed",
        abstract: "Measure the cascade the way the baseline harness measures it"
    )

    @Option(name: .long, help: "Runs per scenario.")
    var runs: Int = 30

    @Option(name: .long, help: "Seed, recorded with the results (timings are real, not simulated).")
    var seed: UInt64 = 1

    @Option(name: .long, help: "Label for the default output path.")
    var label = "speed"

    @Option(name: .long, help: "Output path (default: bench/results/speed-<label>.json).")
    var out: String?

    @Option(name: .long, help: "Tree file for the search scenario.")
    var tree: String?

    @Option(name: .long, help: "Tree file for the click scenario.")
    var treeNoSearch: String?

    @Option(name: .long, help: "Screenshot the click scenario grounds against.")
    var image = "tests/fixtures/bench-ui.png"

    @Option(name: .long, help: "Minimum model self-score (P) to accept a pick.")
    var threshold: Double = 0.9

    @Flag(name: .long, help: "Reuse the grounding of an unchanged screenshot (round 10).")
    var visionCache = false

    func run() throws {
        try benchSpeed(
            SpeedArgs(
                runs: runs, seed: seed, label: label,
                out: out.map { URL(fileURLWithPath: $0) },
                tree: tree.map { resolveRelative($0) ?? URL(fileURLWithPath: $0) },
                treeNoSearch: treeNoSearch.map { resolveRelative($0) ?? URL(fileURLWithPath: $0) },
                image: resolveRelative(image) ?? URL(fileURLWithPath: image),
                threshold: threshold, visionCache: visionCache
            )
        )
    }
}

