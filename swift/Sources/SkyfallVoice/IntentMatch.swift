import Foundation
import SkyfallCore

// ---------------------------------------------------------------------------
// IntentMatch — run SkyfallCore's rule stage on the fixture trees
// ---------------------------------------------------------------------------

/// Cache of parsed fixture trees, keyed by path.
public final class TreeCache {
    var cache = [String: [Element]]()
    let repoRoot: URL

    public init(repoRoot: URL) { self.repoRoot = repoRoot }

    public func elements(treePath: String) throws -> [Element] {
        if let cached = cache[treePath] { return cached }
        let elements = try parseTreeFile(repoRoot.appendingPathComponent(treePath))
        cache[treePath] = elements
        return elements
    }
}

/// The rule stage's answer for one text against one tree: the uniquely
/// matched element's label, or nil when nothing (or several things) match.
public func ruleResolve(text: String, elements: [Element]) -> String? {
    let phrase = normalizePhrase(text)
    let matches = ruleMatches(elements, phrase: phrase.isEmpty ? text : phrase)
    guard matches.count == 1 else { return nil }
    return elements[matches[0]].label
}

/// Intent match for one command: the rule stage on the true text vs the rule
/// stage on the transcript. Returns the true label, the transcript's resolved
/// label (nil when it does not resolve uniquely), and whether they agree.
public struct IntentResult {
    public var trueLabel: String?
    public var transcriptLabel: String?
    public var agrees: Bool
    /// Element indices matched, for the "count element differences" report.
    public var trueMatches: [Int]
    public var transcriptMatches: [Int]
}

public func intentMatch(
    command: String, transcript: String, spec: CommandSpec, trees: TreeCache
) throws -> IntentResult {
    guard let treePath = spec.tree else {
        return IntentResult(trueLabel: nil, transcriptLabel: nil, agrees: true, trueMatches: [], transcriptMatches: [])
    }
    let elements = try trees.elements(treePath: treePath)
    let truePhrase = normalizePhrase(command)
    let trueMatches = ruleMatches(elements, phrase: truePhrase.isEmpty ? command : truePhrase)
    let transcriptPhrase = normalizePhrase(transcript)
    let transcriptMatches = ruleMatches(elements, phrase: transcriptPhrase.isEmpty ? transcript : transcriptPhrase)
    let trueLabel = trueMatches.count == 1 ? elements[trueMatches[0]].label : nil
    let transcriptLabel = transcriptMatches.count == 1 ? elements[transcriptMatches[0]].label : nil
    return IntentResult(
        trueLabel: trueLabel,
        transcriptLabel: transcriptLabel,
        agrees: trueLabel == nil ? transcriptMatches.isEmpty || transcriptLabel == nil
            : transcriptLabel == trueLabel,
        trueMatches: trueMatches,
        transcriptMatches: transcriptMatches
    )
}