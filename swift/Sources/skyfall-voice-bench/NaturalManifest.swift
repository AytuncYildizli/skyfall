import Foundation
import SkyfallCore

// ---------------------------------------------------------------------------
// The natural-command manifest (round 11)
//
// bench/natural/manifest.json: the natural command set the generator script
// renders (scripts/make_natural_wavs.sh). Both WAV benches accept it through
// `--manifest`: every entry is one utterance, its `file` (or the derived
// "<id>--<voice>--r<rate>--<noise>.wav" name) lives under `--wav-dir`, and
// the optional fields drive grading:
//
//   expected_requests        - the request texts the gate must produce
//                              (the filler bench's assertion).
//   acceptable_first_actions - the neutral bench-action schema shared with
//                              bench/everyday/cases.json: the first action
//                              the cascade proposes must fulfil one of them.
//   front                    - the frontmost app the entry assumes, so the
//                              keymap and the app-implication rules see it.
//   split                    - "dev" or "test": the set is split so tuning
//                              and reporting happen on dev, the headline
//                              numbers on test.
//   follow_up_of             - the entry id this clip answers (a pair).
//
// The legacy voice manifest (bench/voice/manifest.json) keeps its own
// Decodable shape in Run.swift; this loader is for the natural set only.
// ---------------------------------------------------------------------------

struct NaturalEntry {
    var id: String
    var command: String
    var group: String
    var voice: String
    var rate: Double
    /// Explicit file name under the wav dir; nil derives the conventional
    /// "<id>--<voice>--r<rate>--<noise>.wav" name.
    var file: String?
    /// Fixture tree, repo-relative; nil falls back to the everyday tree.
    var tree: String?
    /// Frontmost app name the entry assumes.
    var front: String?
    /// "dev" or "test".
    var split: String?
    /// The entry id of the clip this one answers.
    var followUpOf: String?
    var expectedRequests: [String]
    var acceptableFirstActions: [BenchAction]

    init(json: JSONValue) throws {
        guard let id = json.get("id")?.stringValue, let command = json.get("command")?.stringValue
        else {
            throw SkyfallError("natural manifest entry without id or command")
        }
        self.id = id
        self.command = command
        self.group = json.get("group")?.stringValue ?? "natural"
        self.voice = json.get("voice")?.stringValue ?? "Samantha"
        self.rate = json.get("rate")?.doubleValue ?? 0
        self.file = json.get("file")?.stringValue
        self.tree = json.get("tree")?.stringValue
        self.front = json.get("front")?.stringValue
        self.split = json.get("split")?.stringValue
        self.followUpOf = json.get("follow_up_of")?.stringValue
        self.expectedRequests = (json.get("expected_requests")?.arrayValue ?? []).compactMap {
            $0.stringValue
        }
        self.acceptableFirstActions = (json.get("acceptable_first_actions")?.arrayValue ?? []).map {
            BenchAction(json: $0)
        }
    }

    /// The wav file name for one noise variant.
    func wavFileName(noise: String) -> String {
        if let file, !file.isEmpty { return file }
        let rateText = rate == rate.rounded() ? String(Int(rate)) : String(rate)
        return "\(id)--\(voice.lowercased())--r\(rateText)--\(noise).wav"
    }
}

struct NaturalManifest {
    var note: String?
    var entries: [NaturalEntry]

    static func load(_ url: URL) throws -> NaturalManifest {
        let text = try String(contentsOf: url, encoding: .utf8)
        guard let value = JSON.parseOptional(text) else {
            throw SkyfallError("\(url.path) is not valid JSON")
        }
        guard let array = value.get("entries")?.arrayValue else {
            throw SkyfallError("\(url.path) has no entries")
        }
        return NaturalManifest(
            note: value.get("note")?.stringValue,
            entries: try array.map(NaturalEntry.init(json:))
        )
    }

    /// The split filter: nil or empty runs every entry; otherwise only the
    /// named split ("dev"/"test") runs, and entries without a split stay in.
    func filtered(split: String?) -> [NaturalEntry] {
        guard let split, !split.isEmpty else { return entries }
        return entries.filter { $0.split == nil || $0.split == split }
    }
}

/// Resolve a bench path: absolute as-is, otherwise relative to the repo root
/// (the manifest's own directory wins when the path is manifest-relative and
/// exists there first).
func resolveBenchPath(_ path: String, root: URL, base: URL? = nil) -> URL {
    if path.hasPrefix("/") { return URL(fileURLWithPath: path) }
    if let base {
        let candidate = base.appendingPathComponent(path)
        if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
    }
    return root.appendingPathComponent(path)
}