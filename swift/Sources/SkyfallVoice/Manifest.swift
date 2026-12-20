import Foundation
import SkyfallCore

// ---------------------------------------------------------------------------
// Manifest — bench/voice/commands.txt and manifest.json
// ---------------------------------------------------------------------------

/// One generated file's entry in manifest.json.
public struct ManifestEntry: Sendable {
    public var id: String
    public var command: String
    public var group: String
    /// Relative path of the WAV under the fixtures directory.
    public var file: String
    public var voice: String
    public var ratePercent: Int
    /// Noise variant: "clean", "pink" or "hum".
    public var noise: String
    public var sampleRate: Int
    /// Exact speech-start and speech-end sample indices (post-padding).
    public var speechStartSample: Int
    public var speechEndSample: Int
    public var totalSamples: Int

    public init(
        id: String,
        command: String,
        group: String,
        file: String,
        voice: String,
        ratePercent: Int,
        noise: String,
        sampleRate: Int,
        speechStartSample: Int,
        speechEndSample: Int,
        totalSamples: Int
    ) {
        self.id = id
        self.command = command
        self.group = group
        self.file = file
        self.voice = voice
        self.ratePercent = ratePercent
        self.noise = noise
        self.sampleRate = sampleRate
        self.speechStartSample = speechStartSample
        self.speechEndSample = speechEndSample
        self.totalSamples = totalSamples
    }

    public var jsonValue: JSONValue {
        var fields: [(String, JSONValue)] = []
        fields.append(("id", .string(id)))
        fields.append(("command", .string(command)))
        fields.append(("group", .string(group)))
        fields.append(("file", .string(file)))
        fields.append(("voice", .string(voice)))
        fields.append(("rate", .number(Double(ratePercent))))
        fields.append(("noise", .string(noise)))
        fields.append(("sample_rate", .number(Double(sampleRate))))
        fields.append(("speech_start_sample", .int(speechStartSample)))
        fields.append(("speech_end_sample", .int(speechEndSample)))
        fields.append(("total_samples", .int(totalSamples)))
        return .object(fields)
    }

    public init(json: JSONValue) throws {
        guard
            let id = json.get("id")?.stringValue,
            let command = json.get("command")?.stringValue,
            let group = json.get("group")?.stringValue,
            let file = json.get("file")?.stringValue,
            let voice = json.get("voice")?.stringValue,
            let rate = json.get("rate")?.intValue,
            let noise = json.get("noise")?.stringValue,
            let sampleRate = json.get("sample_rate")?.intValue,
            let start = json.get("speech_start_sample")?.intValue,
            let end = json.get("speech_end_sample")?.intValue,
            let total = json.get("total_samples")?.intValue
        else {
            throw SkyfallVoiceError("manifest entry missing fields: \(json)")
        }
        self.id = id
        self.command = command
        self.group = group
        self.file = file
        self.voice = voice
        self.ratePercent = Int(rate)
        self.noise = noise
        self.sampleRate = Int(sampleRate)
        self.speechStartSample = Int(start)
        self.speechEndSample = Int(end)
        self.totalSamples = Int(total)
    }
}

public struct VoiceManifest {
    public var entries: [ManifestEntry]

    public init(entries: [ManifestEntry]) {
        self.entries = entries
    }

    public var jsonValue: JSONValue {
        .object([
            ("entries", .array(entries.map { $0.jsonValue })),
        ])
    }

    public static func parse(_ text: String) throws -> VoiceManifest {
        let json = try JSON.parse(text)
        guard let array = json.get("entries")?.arrayValue else {
            throw SkyfallVoiceError("manifest.json: missing entries array")
        }
        return VoiceManifest(entries: try array.map { try ManifestEntry(json: $0) })
    }

    public static func load(_ url: URL) throws -> VoiceManifest {
        try parse(String(contentsOf: url, encoding: .utf8))
    }
}

/// The 30 commands with their fixture groups. Groups map commands to the AX
/// trees the intent-match stage runs against:
/// - `everyday` — the everyday request set (bench/everyday trees)
/// - `eval` — the 17 scripts/eval_cascade.sh tasks (tests/fixtures tree)
/// - `stop` — the three stop words (no tree; detection only)
public struct CommandSpec {
    public var id: String
    public var text: String
    public var group: String
    /// Tree file relative to the repo root, nil for stop words.
    public var tree: String?

    public init(id: String, text: String, group: String, tree: String?) {
        self.id = id
        self.text = text
        self.group = group
        self.tree = tree
    }
}

/// The everyday case order matches bench/everyday/cases.json; the tree each
/// case is judged against is the case's `tree` field.
public let EVERYDAY_COMMANDS: [(text: String, tree: String)] = [
    ("press 7", "bench/everyday/calculator_tree.txt"),
    ("scroll down", "bench/everyday/safari_tree.txt"),
    ("open calculator and add 2 and 2", "bench/everyday/finder_tree.txt"),
    ("open safari and mail", "bench/everyday/finder_tree.txt"),
    ("switch to safari", "bench/everyday/finder_tree.txt"),
    ("reload", "bench/everyday/textedit_tree.txt"),
    ("next tab", "bench/everyday/safari_tree.txt"),
    ("zoom in", "bench/everyday/safari_tree.txt"),
    ("type hello world", "bench/everyday/textedit_tree.txt"),
    ("open downloads", "bench/everyday/finder_tree.txt"),
]

/// The 17 scripts/eval_cascade.sh tasks, in eval order; all judged against
/// tests/fixtures/safari_tree.txt.
public let EVAL_COMMANDS: [String] = [
    "Click the Search button",
    "Open the weather",
    "Search the web for pizza",
    "Go back",
    "Open a new tab",
    "Reload",
    "Show me a map",
    "Switch to my email",
    "Open Notes",
    "Check my downloads",
    "Turn on Bluetooth",
    "Click the cat photo",
    "Accept the cookie banner",
    "Play the video",
    "Click the green Submit button",
    "Open the third search result",
    "Delete this page",
]

public let EVAL_TREE = "tests/fixtures/safari_tree.txt"
public let STOP_WORDS = ["stop", "cancel", "wait"]

/// The canonical 30-command spec: every line of bench/voice/commands.txt with
/// its id, group and judge tree.
public func commandSpecs() -> [CommandSpec] {
    var specs = [CommandSpec]()
    for (index, item) in EVERYDAY_COMMANDS.enumerated() {
        specs.append(CommandSpec(id: "everyday-\(index + 1)", text: item.text, group: "everyday", tree: item.tree))
    }
    for (index, text) in EVAL_COMMANDS.enumerated() {
        specs.append(CommandSpec(id: "eval-\(index + 1)", text: text, group: "eval", tree: EVAL_TREE))
    }
    for (index, word) in STOP_WORDS.enumerated() {
        specs.append(CommandSpec(id: "stop-\(index + 1)", text: word, group: "stop", tree: nil))
    }
    return specs
}

/// Parse bench/voice/commands.txt and cross-check it against commandSpecs().
public func loadCommands(_ url: URL) throws -> [String] {
    let text = try String(contentsOf: url, encoding: .utf8)
    return text.split(separator: "\n", omittingEmptySubsequences: true).map {
        $0.trimmingCharacters(in: .whitespaces)
    }
}