import Foundation
import SkyfallCore

// ---------------------------------------------------------------------------
// TreeCache — the parsed fixture trees the voice bench matches against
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
