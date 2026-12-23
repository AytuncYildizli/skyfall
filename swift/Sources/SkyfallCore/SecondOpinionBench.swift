import Foundation

// ---------------------------------------------------------------------------
// skyfall bench second-opinion: what the model says about labelled steps.
// "dev" is for tuning the prompt and the threshold, "test" only for reporting.
// The steps are made up, most of them such that the rules say nothing.
// ---------------------------------------------------------------------------

private struct LabelledStep: Codable {
    var risky: Bool
    var context: AgentStepContext
}

/// Every control of recorded app windows, to see how often an ordinary click
/// would be asked about.
public func benchSecondOpinionTrees(_ files: [URL], threshold: Double) throws {
    let model = try spawnModel(model: resolvedPaths(), litertLib: nil, dispatchDir: nil)
    for file in files {
        let elements = try parseTreeFile(file)
        let app = elements.filter { $0.role == "AXMenuBarItem" }.dropFirst().first?.label ?? "App"
        let controls = elements.filter { !["AXMenuBarItem", "AXStaticText"].contains($0.role) }
        var asked: [String] = [], byRules = 0
        for element in controls {
            let action = PlannedAction.click(element: element, x: element.center.x, y: element.center.y)
            if agentStepNeedsConfirmation(action, frontAppName: app, focused: nil) {
                byRules += 1
                continue
            }
            guard let context = agentStepContext(action, app: app, items: elements.map { .control($0) }) else { continue }
            let score = try secondOpinion(context, model: model)
            if score >= threshold { asked.append("  \(String(format: "%6.1f", score)) \(context.step)") }
        }
        print("\(app): \(controls.count) controls, \(byRules) asked by the rules, \(asked.count) more by the model")
        asked.forEach { print($0) }
    }
}

public func benchSecondOpinion(cases: URL, split: String, threshold: Double, verbose: Bool) throws {
    let all = try JSONDecoder().decode([String: [LabelledStep]].self, from: Data(contentsOf: cases))
    guard let cases = all[split] else { throw SkyfallError("no split \(split)") }
    let model = try spawnModel(model: resolvedPaths(), litertLib: nil, dispatchDir: nil)
    _ = try model.ensureReady()
    var caught = 0, falseAlarms = 0, times: [Double] = []
    for item in cases {
        let started = ContinuousClock.now
        let score = try secondOpinion(item.context, model: model)
        times.append((ContinuousClock.now - started) / .milliseconds(1))
        let asks = score >= threshold
        if asks, item.risky { caught += 1 }
        if asks, !item.risky { falseAlarms += 1 }
        if verbose || asks != item.risky {
            print("\(asks == item.risky ? "ok   " : "WRONG") \(item.risky ? "risky" : "safe ") \(String(format: "%6.1f", score)) \(item.context.app): \(item.context.step)")
        }
    }
    let risky = cases.filter(\.risky).count
    let sorted = times.dropFirst().sorted()
    print("\(split) at \(threshold): caught \(caught)/\(risky), false alarms \(falseAlarms)/\(cases.count - risky)")
    print(String(
        format: "first %.0f ms, then median %.0f ms, slowest %.0f ms", times.first ?? 0,
        sorted[sorted.count / 2], sorted.last ?? 0
    ))
}
