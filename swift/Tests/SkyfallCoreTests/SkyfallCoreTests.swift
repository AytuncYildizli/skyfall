import Foundation
import Testing

@testable import SkyfallCore

// ---------------------------------------------------------------------------
// Unit tests mirroring the Rust ones (ax.rs, model.rs, screen.rs, cascade.rs).
// Real-model tests run only with SKYFALL_REAL_MODEL=1.
// ---------------------------------------------------------------------------

private let realModelEnabled = ProcessInfo.processInfo.environment["SKYFALL_REAL_MODEL"] == "1"

/// The repository root, derived from this file's location (Tests/SkyfallCoreTests).
private let repoRoot: URL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // SkyfallCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // swift
    .deletingLastPathComponent()  // repo root

private func writeFixture(_ content: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("skyfall-tree-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let path = directory.appendingPathComponent("tree.txt")
    try content.write(to: path, atomically: true, encoding: .utf8)
    return path
}

private func element(_ id: String, _ role: String, _ label: String, _ enabled: Bool = true) -> Element {
    Element(id: id, role: role, label: label, x: 10, y: 10, width: 40, height: 20, enabled: enabled)
}

// ---------------------------------------------------------------------------
// ax.rs: tree-file parsing, prompt lines, element center
// ---------------------------------------------------------------------------

@Suite
struct ElementTests {
    @Test
    func parsesTreeFileAssigningIdsInOrder() throws {
        let path = try writeFixture(
            "# comment\n\nAXButton|Search|680|286|141|65\nAXLink|Weather|228|468|44|16\n")
        let elements = try parseTreeFile(path)
        #expect(elements.count == 2)
        #expect(elements[0].id == "A")
        #expect(elements[0].role == "AXButton")
        #expect(elements[0].label == "Search")
        #expect(elements[0].x == 680)
        #expect(elements[0].y == 286)
        #expect(elements[0].width == 141)
        #expect(elements[0].height == 65)
        #expect(elements[1].id == "B")
        #expect(elements[1].enabled)
    }

    @Test
    func treeFileRejectsMalformedLines() throws {
        let path = try writeFixture("AXButton|Search|680|286|141\n")
        let error = try #require(throws: SkyfallError.self) {
            _ = try parseTreeFile(path)
        }
        #expect(error.description.contains("role|label|x|y|w|h"))
    }

    @Test
    func promptLinesUseIdRoleLabelFormat() throws {
        let path = try writeFixture("AXButton|Search|680|286|141|65\n")
        let elements = try parseTreeFile(path)
        #expect(toPromptLines(elements) == "A AXButton \"Search\"")
    }

    @Test
    func elementCenterIsFrameCenter() {
        let element = Element(id: "e0", role: "AXButton", label: "Search", x: 680, y: 286, width: 141, height: 65, enabled: true)
        #expect(element.center.x == 750.5)
        #expect(element.center.y == 318.5)
    }
}

// ---------------------------------------------------------------------------
// model.rs: ids, selection, prompts, cache key, softmax, ground message
// ---------------------------------------------------------------------------

@Suite
struct ModelPromptTests {
    @Test
    func idsSkipNAndSpan51() {
        let ids = modelIds()
        #expect(ids.count == 51)
        #expect(ids[0] == "A")
        #expect(ids[25] == "Z")
        #expect(ids[26] == "a")
        #expect(ids[38] == "m")
        #expect(ids[39] == "o")
        #expect(ids[50] == "z")
        #expect(!ids.contains("n"))
        #expect(Set(ids).count == 51)
    }

    @Test
    func selectionOrdersBySharedWordsThenTreeOrder() {
        let elements = [
            ModelElement(role: "AXButton", label: "Weather"),
            ModelElement(role: "AXLink", label: "News"),
            ModelElement(role: "AXTextField", label: "Weather forecast search"),
            ModelElement(role: "AXButton", label: "Downloads"),
        ]
        // "Weather" and "Weather forecast search" each share one word; the
        // Weather-tied pair keeps tree order, then the rest by score.
        let (indices, candidates) = selection(elements, task: "Open the weather", shortlist: 2)
        #expect(indices == [0, 2])
        #expect(candidates[0].id == "A")
        #expect(candidates[0].role == "AXButton")
        #expect(candidates[0].label == "Weather")
        #expect(candidates[1].id == "B")
        #expect(candidates[1].label == "Weather forecast search")

        // No shortlist: everything, in tree order.
        let (allIndices, allCandidates) = selection(elements, task: "Open the weather", shortlist: nil)
        #expect(allIndices == [0, 1, 2, 3])
        #expect(allCandidates[3].id == "D")
    }

    @Test
    func selectionShortlistIsCappedByTheIdAlphabet() {
        let elements = (0..<60).map { index in ModelElement(role: "AXButton", label: "Item \(index)") }
        let (indices, candidates) = selection(elements, task: "anything", shortlist: 500)
        #expect(indices.count == 51)
        #expect(candidates.count == 51)
        #expect(candidates[50].id == "z")
    }

    @Test
    func prefixAndSuffixMatchTheReferenceTemplates() {
        let candidates = [
            (id: "A", role: "AXButton", label: "Search"),
            (id: "B", role: "AXLink", label: "Weather"),
        ]
        let lines = prefixLines(candidates)
        #expect(lines == "A AXButton \"Search\"\nB AXLink \"Weather\"")
        #expect(
            prefixText(lines)
                == "<|turn>system\nYou pick the UI element for the next step of a task. Elements of the frontmost screen, one per line as id role \"label\":\nA AXButton \"Search\"\nB AXLink \"Weather\"\nIf no listed element fits the task, answer none.\nReply with only the element id (a single letter), or none.<turn|>\n<|turn>user\n"
        )
        #expect(suffixText("Reload this page") == "Reload this page<turn|>\n<|turn>model\n")
    }

    @Test
    func cacheKeyIsSixteenHexDigits() {
        let key = cacheKey("A AXButton \"Search\"")
        #expect(key.count == 16)
        #expect(key.allSatisfy { $0.isHexDigit })
        #expect(key == cacheKey("A AXButton \"Search\""))
        #expect(key != cacheKey("A AXButton \"Search2\""))
    }

    @Test
    func softmaxPicksTheMaximumAndNormalizes() {
        let (best, p) = softmaxBest([1.0, 0.0])
        #expect(best == 0)
        #expect(abs(p - M_E / (1.0 + M_E)) < 1e-6)

        let (best2, p2) = softmaxBest([0.0, 3.0, 0.0])
        #expect(best2 == 1)
        #expect(p2 > 0.9)

        // Ties keep the first maximum.
        let (best3, p3) = softmaxBest([1.0, 1.0, 1.0])
        #expect(best3 == 0)
        #expect(abs(p3 - 1.0 / 3.0) < 1e-9)
    }

    @Test
    func groundMessageHasImageFirstThenText() {
        let message = groundMessage(image: URL(fileURLWithPath: "/abs/screen.png"), target: "blue Search button")
        #expect(
            message == #"{"content":[{"path":"/abs/screen.png","type":"image"},{"text":"Point to the blue Search button.","type":"text"}],"role":"user"}"#
        )
    }

    @Test
    func groundPointParsesTheFirstBracketedPair() throws {
        #expect(try #require(groundPoint(#"{"point": [347, 513]}"#)) == (y: 347, x: 513))
        #expect(try #require(groundPoint("answer: [ 42 , 100 ] then [9, 9]")) == (y: 42, x: 100))
        #expect(groundPoint("no digits here [9") == nil)
        #expect(groundPoint("trailing [12, ]") == nil)
        #expect(groundPoint("") == nil)
    }

    @Test
    func textFromMessageHandlesBothContentShapes() throws {
        #expect(
            try textFromMessage(#"{"role": "model", "content": "hello"}"#) == "hello")
        #expect(
            try textFromMessage(
                #"{"role": "model", "content": [{"type": "text", "text": "ab"}, {"type": "image"}, {"type": "text", "text": "cd"}]}"#
            ) == "abcd")
        #expect(try textFromMessage(#"{"role": "model"}"#) == "")
    }

    @Test(
        "Any text comes back from JSON as it went in",
        arguments: ["\u{FE0F}x", "\u{301}", "e\u{301}", "👩‍👩‍👧 \"a\\b\"", "a\r\nb\t\u{1}", ""]
    )
    func jsonKeepsText(_ text: String) throws {
        let value = JSONValue.object([(text, .array([.string(text), .int(-7), .number(0.5), .bool(true), .null]))])
        #expect(try JSON.parse(JSON.stringify(value)) == value)
        #expect(try JSON.parse(JSON.prettyString(value)) == value)
    }

    @Test
    func jsonWholeNumbers() throws {
        #expect(try JSON.parse("[2.0]")[0]?.intValue == 2)
        #expect(try JSON.parse("[2.5]")[0]?.intValue == nil)
        #expect(try JSON.parse("[1e300]")[0]?.intValue == nil)
        #expect(try JSON.parse(#""\ud83d\ude00""#).stringValue == "😀")
        #expect(throws: SkyfallError.self) { try JSON.parse("[½]") }
    }
}

// ---------------------------------------------------------------------------
// The local server: it stays on this Mac, and its streamed reply is read
// ---------------------------------------------------------------------------

@Suite
struct LocalServerTests {
    @Test("Only an address on this Mac is accepted")
    func localAddresses() throws {
        #expect(try localURL(endpoint: "http://127.0.0.1:9379/v1/", suffix: "models").absoluteString
            == "http://127.0.0.1:9379/v1/models")
        for endpoint in [
            "http://example.com/v1", "http://127.0.0.1.example.com/v1", "http://127.0.0.1:you@example.com/v1",
            "http://user@localhost/v1", "http://localhost/v1?x=1", "ftp://localhost/v1",
        ] {
            #expect(throws: SkyfallError.self) { try localURL(endpoint: endpoint, suffix: "models") }
        }
    }

    @Test("A redirect is not followed")
    func noRedirect() async throws {
        let session = localSession()
        defer { session.invalidateAndCancel() }
        let delegate = try #require(session.delegate as? NoRedirects)
        let here = try localURL(endpoint: DEFAULT_ENDPOINT, suffix: "chat/completions")
        let elsewhere = try #require(URL(string: "https://example.com/"))
        let response = try #require(HTTPURLResponse(url: here, statusCode: 307, httpVersion: nil, headerFields: nil))
        let next = await delegate.urlSession(
            session, task: session.dataTask(with: here), willPerformHTTPRedirection: response,
            newRequest: URLRequest(url: elsewhere)
        )
        #expect(next == nil)
    }

    @Test("Each line of the reply gives its text")
    func streamedReply() {
        #expect(streamedText(in: #"data: {"choices":[{"delta":{"content":"click 5 7"}}]}"#) == "click 5 7")
        #expect(streamedText(in: #"data:{"choices":[{"delta":{"content":"\n"}}]}"#) == "\n")
        for line in [#"data: {"choices":[{"delta":{"role":"assistant"}}]}"#, "data: [DONE]", ": ping", "event: x"] {
            #expect(streamedText(in: line) == nil)
        }
    }
}

// ---------------------------------------------------------------------------
// screen.rs: grid -> points, pixel size
// ---------------------------------------------------------------------------

@Suite
struct ScreenTests {
    @Test
    func gridToPointsScalesBothAxes() {
        // y first, on a 1440x900 point screen.
        let (x, y) = gridToPoints(y: 347, x: 500, width: 1440, height: 900)
        #expect(abs(x - 720.0) < 1e-9)
        #expect(abs(y - 312.3) < 1e-9)
    }

    @Test
    func gridToPointsCorners() {
        #expect(gridToPoints(y: 0, x: 0, width: 1440, height: 900) == (x: 0, y: 0))
        let (x, y) = gridToPoints(y: 1000, x: 1000, width: 1440, height: 900)
        #expect(abs(x - 1440.0) < 1e-9)
        #expect(abs(y - 900.0) < 1e-9)
    }

    @Test
    func imagePixelSizeReadsJpeg() throws {
        let path = repoRoot.appendingPathComponent("tests/fixtures/bench-ui.png")
        guard FileManager.default.fileExists(atPath: path.path) else {
            return  // optional fixture on other machines
        }
        let (width, height) = try imagePixelSize(path)
        #expect(width > 0 && height > 0)
    }
}

// ---------------------------------------------------------------------------
// cascade.rs: shortlist, rule match, normalisation, confirmation
// ---------------------------------------------------------------------------

@Suite
struct CascadeTests {
    @Test
    func shortlistKeepsTaskRelevantElementsAndReassignsIds() {
        var elements = (0..<60).map { index in element("e\(index)", "AXButton", "Item \(index)") }
        elements.append(element("eX", "AXLink", "Weather"))
        let kept = shortlist(elements, task: "Open the weather")
        #expect(kept.count == maxModelIds)
        #expect(kept[0].label == "Weather")
        #expect(kept[0].id == "A")
        #expect(kept[1].id == "B")
    }

    @Test
    func ruleMatchUniqueHit() {
        let elements = [
            element("e0", "AXMenuBarItem", "Safari"),
            element("e29", "AXButton", "Search"),
        ]
        #expect(ruleMatches(elements, phrase: normalizePhrase("Click the Search button")) == [1])
    }

    @Test
    func ruleMatchNoHitFallsThrough() {
        let elements = [element("e0", "AXButton", "Search")]
        #expect(ruleMatches(elements, phrase: normalizePhrase("Play the video")).isEmpty)
    }

    @Test
    func ruleMatchAmbiguousDuplicateLabels() {
        let elements = [
            element("e0", "AXButton", "Search"),
            element("e1", "AXLink", "Search"),
        ]
        #expect(ruleMatches(elements, phrase: "search").count == 2)
    }

    @Test
    func ruleMatchQuotedStringWins() {
        let elements = [
            element("e0", "AXLink", "Weather"),
            element("e1", "AXLink", "Maps"),
        ]
        #expect(ruleMatches(elements, phrase: normalizePhrase("Open \"Weather\"")) == [0])
        #expect(ruleMatches(elements, phrase: normalizePhrase("click 'Maps' now")) == [1])
    }

    @Test
    func ruleMatchIgnoresDisabledElements() {
        let elements = [
            element("e0", "AXButton", "Search", false),
            element("e1", "AXButton", "Search", true),
        ]
        #expect(ruleMatches(elements, phrase: "search") == [1])
    }

    @Test
    func normalizePhraseStripsVerbsAndStopWords() {
        #expect(normalizePhrase("Click the Search button") == "search")
        #expect(normalizePhrase("Open the weather") == "weather")
        #expect(normalizePhrase("Open a new tab") == "new")
        #expect(normalizePhrase("Press Enter") == "enter")
        #expect(normalizePhrase("Go to Settings") == "settings")
        #expect(normalizePhrase("Search the web for pizza") == "search web for pizza")
    }

    @Test
    func needsConfirmationDetectsIrreversibleWords() {
        #expect(needsConfirmation(task: "Delete this page", label: ""))
        #expect(!needsConfirmation(task: "Open the weather", label: "Weather"))
        #expect(needsConfirmation(task: "Do it", label: "Submit order"))
        #expect(needsConfirmation(task: "Empty trash", label: ""))
        #expect(needsConfirmation(task: "Sign out of Safari", label: ""))
        #expect(needsConfirmation(task: "Reset the form", label: ""))
        #expect(needsConfirmation(task: "Click the green Submit button", label: ""))
    }

    @Test
    func needsConfirmationRespectsWordBoundaries() {
        #expect(!needsConfirmation(task: "Postpone the meeting", label: ""))
        #expect(!needsConfirmation(task: "Ordering takes time", label: ""))
        #expect(!needsConfirmation(task: "Sending feedback", label: ""))
        #expect(!needsConfirmation(task: "Postage due", label: ""))
        #expect(needsConfirmation(task: "Post this reply", label: ""))
    }

    @Test
    func containsPhraseIsWordBoundary() {
        #expect(containsPhrase(haystack: "please submit now", needle: "submit"))
        #expect(!containsPhrase(haystack: "submits and submitted", needle: "submit"))
        #expect(containsPhrase(haystack: "empty trash it", needle: "empty trash"))
        #expect(!containsPhrase(haystack: "postage", needle: "post"))
    }
}

// ---------------------------------------------------------------------------
// model.rs ffi_tests: real model (SKYFALL_REAL_MODEL=1)
// ---------------------------------------------------------------------------

private func safariElements() throws -> [ModelElement] {
    let path = repoRoot.appendingPathComponent("tests/fixtures/safari_tree.txt")
    let elements = try parseTreeFile(path)
    return elements.map { ModelElement(role: $0.role, label: $0.label) }
}

private func ffiModel() throws -> FfiModel {
    try FfiModel(
        model: repoRoot.appendingPathComponent(DEFAULT_LITERT_MODEL),
        libOverride: nil,
        dispatchOverride: nil
    )
}

// Serialized: each test owns one engine, and three concurrent 3 GB loads
// would only thrash the ANE and the disk cache.
@Suite(.serialized)
struct RealModelTests {
    @Test(.enabled(if: realModelEnabled))
    func ffiReplyArrivesInPieces() throws {
        final class Pieces: @unchecked Sendable {
            let lock = NSLock()
            var all: [(text: String, at: DispatchTime)] = []
        }
        let model = try ffiModel()
        let pieces = Pieces()
        let reply = try model.generate("Count from one to twenty in words.", maxTokens: 64) { text in
            pieces.lock.withLock { pieces.all.append((text, .now())) }
        }
        let ended = DispatchTime.now()
        let all = pieces.lock.withLock { pieces.all }
        #expect(all.count > 5)
        #expect(all.last?.text == reply)
        #expect(zip(all, all.dropFirst()).allSatisfy { $1.text.hasPrefix($0.text) })
        // While it is written, not all at the end.
        let first = try #require(all.first)
        #expect(ended.uptimeNanoseconds - first.at.uptimeNanoseconds > 200_000_000)
    }

    @Test(.enabled(if: realModelEnabled))
    func ffiDecidePicksReload() throws {
        let elements = try safariElements()
        let expected = try #require(elements.firstIndex { $0.label == "Reload this page" })

        let model = try ffiModel()
        let loadMs = try model.ensureReady()
        #expect(loadMs > 0.0)

        _ = try model.prepare(elements)
        let cold = try model.decide(elements, task: "Reload this page", shortlist: nil)
        #expect(cold.index == expected, "pick: \(cold.index)")
        #expect(cold.p > 0.9, "p = \(cold.p)")

        // Second decide reuses the prepared prefix (0 ms prefill).
        let warm = try model.decide(elements, task: "Reload this page", shortlist: nil)
        #expect(warm.index == expected)
        #expect(warm.prefillMs == 0.0)
    }

    @Test(.enabled(if: realModelEnabled))
    func ffiGroundFindsTheSearchButton() throws {
        let image = repoRoot.appendingPathComponent("tests/fixtures/bench-ui.png")
        #expect(FileManager.default.fileExists(atPath: image.path))
        let model = try ffiModel()
        _ = try model.ensureReady()
        let point = try model.ground(image: image, target: "blue Search button")
        #expect((460...585).contains(point.x), "x \(point.x) outside the button column")
        #expect((305...405).contains(point.y), "y \(point.y) outside the button row")
    }

}