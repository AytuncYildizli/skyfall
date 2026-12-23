import Foundation
import Testing
@testable import SkyfallCore

private final class MinimalMockModel: Model {
    var name: String { "minimal-mock" }
    var loadMs: Double { 0 }
    var lastDecideTask: String?
    var lastDecideShortlist: Int?
    var lastDecideCount: Int = 0
    var decideResult = ModelDecision(index: 0, p: 0.9)

    func ensureReady() throws -> Double { 0 }
    func prepare(_ elements: [ModelElement]) throws -> Double { 0 }

    func decide(_ elements: [ModelElement], task: String, shortlist: Int?) throws -> ModelDecision {
        lastDecideTask = task
        lastDecideShortlist = shortlist
        lastDecideCount = elements.count
        return decideResult
    }

    func ground(image: URL, target: String) throws -> GroundPoint {
        GroundPoint(y: 0, x: 0)
    }
}

@Suite struct EngineOptimizationTests {
    @Test func packCStringsNullTerminatesContiguously() {
        let targets = ["A", "none", "café", "", "🚀"]
        let (buffer, offsets) = packCStringsForEngine(targets)
        #expect(offsets.count == targets.count)

        let expectedBytes = targets.reduce(0) { $0 + $1.utf8.count + 1 }
        #expect(buffer.count == expectedBytes)

        buffer.withUnsafeBufferPointer { raw in
            let base = raw.baseAddress!
            for (index, target) in targets.enumerated() {
                let offset = offsets[index]
                let decoded = String(cString: base.advanced(by: offset))
                #expect(decoded == target)
                #expect(buffer[offset + target.utf8.count] == 0)
            }
        }
    }

    @Test func packCStringsHandlesEmptyInput() {
        let (buffer, offsets) = packCStringsForEngine([])
        #expect(buffer.isEmpty)
        #expect(offsets.isEmpty)
    }

    @Test func streamingTrimBufferMatchesFoundationTrim() {
        let sequences: [[String]] = [
            ["", "   ", "\n\t"],
            ["  ", "\n", "Hello", ", ", "world", "!", "  ", "\r\n"],
            ["\u{00A0}First", "   ", "\n\n", "Second", " line  ", "\t", "end\n"],
            ["a", " ", "b", " ", "c", " "],
            ["  trimmed  "],
            ["single", "\r\n", "\r\n", "next"],
        ]

        for chunks in sequences {
            var buffer = StreamingTrimBuffer()
            var raw = ""
            var previousTrimmed = ""
            var emissions: [String] = []
            var expectedEmissions: [String] = []

            for chunk in chunks {
                raw += chunk
                let expected = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if expected != previousTrimmed {
                    expectedEmissions.append(expected)
                    previousTrimmed = expected
                }
                if let emitted = buffer.append(chunk) {
                    emissions.append(emitted)
                    #expect(emitted == expected)
                }
                #expect(buffer.text == expected)
            }

            #expect(emissions == expectedEmissions)
            #expect(buffer.text == raw.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    @Test func streamingTrimBufferSplitsLeadingCombiningSequenceLikeFoundation() {
        let chunks = [" \u{0301}", "abc", " \n"]
        var buffer = StreamingTrimBuffer()
        var raw = ""
        for chunk in chunks {
            raw += chunk
            _ = buffer.append(chunk)
            #expect(buffer.text == raw.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    @Test func modelProtocolDefaultExtensionsWorkForMinimalMocks() throws {
        let mock = MinimalMockModel()
        let elements = [
            ModelElement(role: "Shortcut", label: "Reload"),
            ModelElement(role: "Shortcut", label: "Close Tab"),
        ]

        #expect(mock.recordedCallCount == 0)
        mock.resetRecordedCallCount()
        #expect(mock.recordedCallCount == 0)

        let decision = try mock.decideShortcuts(elements, task: "Reload page", shortlist: 2)
        #expect(decision.index == 0)
        #expect(decision.p == 0.9)
        #expect(mock.lastDecideTask == "Reload page")
        #expect(mock.lastDecideShortlist == 2)
        #expect(mock.lastDecideCount == 2)
    }

    @Test func preparedSelectionKeepsShortlistPrefixAndKeyConsistent() {
        let elements = [
            ModelElement(role: "AXButton", label: "Back"),
            ModelElement(role: "AXButton", label: "Forward"),
            ModelElement(role: "AXButton", label: "Reload Page"),
            ModelElement(role: "AXButton", label: "Bookmarks"),
        ]

        let fullA = preparedSelection(elements, task: "Go back", shortlist: nil)
        let fullB = preparedSelection(elements, task: "Reload page", shortlist: nil)
        #expect(fullA.key == fullB.key)
        #expect(fullA.lines == fullB.lines)
        #expect(fullA.indices == [0, 1, 2, 3])

        let shortReload = preparedSelection(elements, task: "Reload Page", shortlist: 2)
        let shortReloadAgain = preparedSelection(elements, task: "Click Reload Page", shortlist: 2)
        let shortBack = preparedSelection(elements, task: "Click Back", shortlist: 2)

        #expect(shortReload.key != fullA.key)
        #expect(shortReload.key == shortReloadAgain.key)
        #expect(shortReload.key != shortBack.key)
        #expect(shortReload.indices.count == 2)
        #expect(shortReload.candidates.count == 2)
        #expect(shortReload.indices[0] == 2)
        #expect(shortReload.candidates[0].label == "Reload Page")
        #expect(shortReload.candidates[0].id == "A")
        #expect(shortReload.lines == prefixLines(shortReload.candidates))
        #expect(shortReload.key == cacheKey(shortReload.lines))
    }
}
