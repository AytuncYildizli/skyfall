import ArgumentParser
import Dispatch
import Foundation
import SkyfallCore
import SkyfallVoice

// ---------------------------------------------------------------------------
// decide — rule-stage decide latency on the fixture trees
//
// The cascade's rule stage is normalizePhrase -> ruleMatches -> (unique hit)
// label + needsConfirmation. This measures that slice per command on the real
// fixture trees: the latency budget input for the spike's recommendation.
// ---------------------------------------------------------------------------

struct Decide: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "decide",
        abstract: "Measure the Swift rule stage's decide latency on the fixture trees."
    )

    @Option(help: "Iterations per command.")
    var iterations: Int = 200

    @Option(help: "Report JSON path (default bench/voice/decide-result.json).")
    var out: String?

    func run() throws {
        let paths = BenchPaths()
        let specs = commandSpecs()
        let trees = TreeCache(repoRoot: paths.repoRoot)

        var commandReports = [JSONValue]()
        var treeParses = [JSONValue]()
        var allLatencies = [Double]()
        var parsedTrees = Set<String>()

        for spec in specs {
            guard let treePath = spec.tree else { continue }

            // First encounter of a tree pays the parse; TreeCache memoises it.
            var parseMs: Double?
            if !parsedTrees.contains(treePath) {
                parsedTrees.insert(treePath)
                let parseStart = DispatchTime.now().uptimeNanoseconds
                _ = try trees.elements(treePath: treePath)
                parseMs = Double(DispatchTime.now().uptimeNanoseconds - parseStart) / 1_000_000
                treeParses.append(.object([
                    ("tree", .string(treePath)),
                    ("parse_ms", .number(parseMs ?? 0)),
                ]))
            }
            let elements = try trees.elements(treePath: treePath)

            let normalized = normalizePhrase(spec.text)
            let subject = normalized.isEmpty ? spec.text : normalized

            var latencies = [Double]()
            latencies.reserveCapacity(iterations)
            for _ in 0..<iterations {
                let started = DispatchTime.now().uptimeNanoseconds
                let matches = ruleMatches(elements, phrase: subject)
                let label = matches.count == 1 ? elements[matches[0]].label : nil
                let confirm = label.map { needsConfirmation(task: spec.text, label: $0) } ?? false
                _ = (label, confirm)
                latencies.append(Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
            }
            allLatencies.append(contentsOf: latencies)

            commandReports.append(.object([
                ("id", .string(spec.id)),
                ("text", .string(spec.text)),
                ("tree", .string(treePath)),
                ("elements", .int(elements.count)),
                ("median_ms", .number(median(latencies))),
                ("p90_ms", .number(percentile(latencies, 0.9))),
                ("n", .int(iterations)),
            ]))
            print(String(
                format: "%-28.28@ %5d elements  median %.4f ms  p90 %.4f ms",
                spec.id, elements.count, median(latencies), percentile(latencies, 0.9)
            ))
        }

        let report: JSONValue = .object([
            ("kind", .string("decide")),
            ("iterations", .int(iterations)),
            ("tree_parses", .array(treeParses)),
            ("commands", .array(commandReports)),
            ("aggregate", .object([
                ("median_ms", .number(median(allLatencies))),
                ("p90_ms", .number(percentile(allLatencies, 0.9))),
                ("n", .int(allLatencies.count)),
            ])),
        ])

        let outURL = out.map { paths.root.appendingPathComponent($0) }
            ?? paths.repoRoot.appendingPathComponent("bench/voice/decide-result.json")
        try JSON.prettyString(report).write(to: outURL, atomically: true, encoding: .utf8)
        print(String(
            format: "aggregate: median %.4f ms, p90 %.4f ms over %d decides -> %@",
            median(allLatencies), percentile(allLatencies, 0.9), allLatencies.count, outURL.path
        ))
    }
}