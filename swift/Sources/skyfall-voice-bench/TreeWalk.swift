import AppKit
import ArgumentParser
import Foundation
import SkyfallCore
// ---------------------------------------------------------------------------
// tree-walk - the live AX walk, plain versus with the observer cache.
//
// The front app is whatever is on screen (no capture, no model, no mic):
// walk it `--runs` times plain, then `--runs` times through one
// TreeFreshness, and report the medians and p95 of the walk itself plus how
// many walks the observer served from the cache.
// ---------------------------------------------------------------------------
struct TreeWalk: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "tree-walk",
        abstract: "Measure the live AX walk plain versus with the AXObserver cache"
    )

    @Option(help: "Walks per mode.")
    var runs: Int = 30

    struct WalkError: Error, CustomStringConvertible {
        var description: String
    }

    private func uptimeMs(_ started: DispatchTime) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000
    }

    private func stats(_ values: [Double]) -> (median: Double, p95: Double) {
        let sorted = values.sorted()
        func at(_ q: Double) -> Double {
            let i = min(sorted.count - 1, max(0, Int(q * Double(sorted.count))))
            return sorted[i]
        }
        return (at(0.5), at(0.95))
    }

    func run() async throws {
        guard let front = NSWorkspace.shared.frontmostApplication else {
            throw WalkError(description: "no frontmost application")
        }
        let pid = front.processIdentifier
        print("tree-walk: \(runs) walks each, front app \(front.localizedName ?? "?") (pid \(pid))")

        var plain: [Double] = []
        for _ in 0..<runs {
            let started = DispatchTime.now()
            _ = try liveTree(excludePid: getpid())
            plain.append(uptimeMs(started))
        }

        let freshness = TreeFreshness()
        var cached: [Double] = []
        var hits = 0
        for _ in 0..<runs {
            let result = try freshness.liveTree(frontPid: pid, excludePid: getpid())
            if result.cached { hits += 1 }
            cached.append(result.walkMs)
        }

        let plainStats = stats(plain)
        let cachedStats = stats(cached)
        print(String(format: "plain    median %.2f ms  p95 %.2f ms", plainStats.median, plainStats.p95))
        print(
            String(
                format: "observer median %.2f ms  p95 %.2f ms  cache hits %d/%d",
                cachedStats.median, cachedStats.p95, hits, runs
            )
        )
    }
}