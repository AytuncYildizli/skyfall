import CryptoKit
import Foundation
import SkyfallCore
import SkyfallVoice

// ---------------------------------------------------------------------------
// StageLog — the per-utterance stage timeline
//
// One utterance accumulates a monotonic timeline from VAD-on to the preview
// handoff: speech start, the last in-speech chunk, every partial decode, the
// first stable partial, the endpoint, the final transcript, the cascade's
// stage timings, and the moment the renderer shows the proposal. A completed
// timeline becomes one JSONL line (opt-in debug setting `skyfall.timelineLog`;
// transcript text is kept only with `skyfall.timelineText`, otherwise the
// record carries the text's length and hash).
// ---------------------------------------------------------------------------

/// Transcript text, or its length + hash when text logging is off.
public struct TextMark: Sendable {
    public var text: String?
    public var length: Int
    public var hash: String

    public init(text: String, textEnabled: Bool) {
        self.length = text.count
        self.hash = TextMark.hash(text)
        self.text = textEnabled ? text : nil
    }

    /// The first four bytes of the text's SHA-256, hex — the same key shape
    /// the model caches use.
    static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8))
            .prefix(4)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    public var jsonValue: JSONValue {
        .object([
            ("text", text.map { JSONValue.string($0) } ?? .null),
            ("length", .int(length)),
            ("hash", .string(hash)),
        ])
    }
}

/// One partial decode on the timeline.
public struct PartialMark: Sendable {
    public var atMs: Double
    public var decodeMs: Double
    public var text: TextMark

    public init(atMs: Double, decodeMs: Double, text: TextMark) {
        self.atMs = atMs
        self.decodeMs = decodeMs
        self.text = text
    }

    public var jsonValue: JSONValue {
        .object([
            ("at_ms", .number(atMs)),
            ("decode_ms", .number(decodeMs)),
            ("text", text.jsonValue),
        ])
    }
}

/// A completed utterance's timeline: every anchor in ms from the timeline's
/// own start, plus the cascade's stage timings.
public struct UtteranceRecord: Sendable {
    /// VAD turned on (speech started).
    public var speechStartMs: Double?
    /// The last chunk still inside speech — the speech end, before the
    /// endpoint's trailing silence.
    public var speechEndMs: Double?
    public var partials: [PartialMark] = []
    /// The first stable-partial mark (same normalized text twice).
    public var stableMs: Double?
    /// The VAD closed the segment.
    public var endpointMs: Double?
    /// The final transcript's decode started.
    public var finalMs: Double?
    public var finalDecodeMs: Double?
    public var finalText: TextMark?
    /// The request pipeline started (submit).
    public var decisionStartMs: Double?
    /// The cascade's stage timings.
    public var stages: Timings?
    /// The cascade returned a decision.
    public var decisionReadyMs: Double?
    /// The renderer showed the proposal.
    public var previewShownMs: Double?
    /// Placeholder for the live-mode input acknowledge.
    public var inputAckMs: Double?
    /// How the utterance ended for speculation (round 10): hit, miss,
    /// cancelled, or nil when no speculation ran.
    public var speculation: String?
    /// A discarded speculation that would have shown a different decision
    /// from the final one (round 10 phase 2).
    public var speculationDiffers: Bool?
    /// The request text the gate submitted (round 11: the bench reports what
    /// the request actually said, not only the final transcript).
    public var requestText: String?
    /// The cascade stage that produced the decision.
    public var decisionStage: String?
    /// The decision's plan as neutral bench actions (round 11: the decision
    /// check grades the first action against the manifest's expectations).
    public var decisionPlan: [BenchAction]?

    public init() {}

    public var jsonValue: JSONValue {
        func opt(_ value: Double?) -> JSONValue {
            value.map { JSONValue.number($0) } ?? .null
        }
        return .object([
            ("speech_start_ms", opt(speechStartMs)),
            ("speech_end_ms", opt(speechEndMs)),
            ("partials", .array(partials.map { $0.jsonValue })),
            ("stable_ms", opt(stableMs)),
            ("endpoint_ms", opt(endpointMs)),
            ("final_ms", opt(finalMs)),
            ("final_decode_ms", opt(finalDecodeMs)),
            ("final_text", finalText?.jsonValue ?? .null),
            ("decision_start_ms", opt(decisionStartMs)),
            ("stages", stages?.jsonValue ?? .null),
            ("decision_ready_ms", opt(decisionReadyMs)),
            ("preview_shown_ms", opt(previewShownMs)),
            ("input_ack_ms", opt(inputAckMs)),
            ("speculation", speculation.map { JSONValue.string($0) } ?? .null),
            ("speculation_differs", speculationDiffers.map { JSONValue.bool($0) } ?? .null),
            ("request_text", requestText.map { JSONValue.string($0) } ?? .null),
            ("decision_stage", decisionStage.map { JSONValue.string($0) } ?? .null),
            (
                "decision_plan",
                decisionPlan.map { plan in .array(plan.map { $0.jsonValue }) } ?? .null
            ),
        ])
    }
}

/// The accumulating timeline for one utterance (session-internal; the bench
/// and the log read the completed `UtteranceRecord`s). Mutated under the
/// session's lock.
final class UtteranceTimeline: @unchecked Sendable {
    private let anchor = uptimeMs()
    private let sampleOrigin: Int

    init(sampleOrigin: Int = 0) {
        self.sampleOrigin = sampleOrigin
    }

    private(set) var speechStartMs: Double?
    private(set) var speechEndMs: Double?
    private(set) var partials: [PartialMark] = []
    private(set) var stableMs: Double?
    private(set) var endpointMs: Double?
    /// The most recent segment close. `endpointMs` keeps the first endpoint
    /// for the deltas; the fragment hold measures its window from this one.
    private(set) var latestEndpointMs: Double?
    private(set) var finalMs: Double?
    private(set) var finalDecodeMs: Double?
    private(set) var finalText: String?
    private(set) var decisionStartMs: Double?
    private(set) var stages: Timings?
    private(set) var decisionReadyMs: Double?
    /// Set by the renderer handoff (RealSession, a different file).
    var previewShownMs: Double?
    /// The request proposed an action (the renderer is expected to show it).
    var previewSent = false
    /// The seal waited out the preview grace once.
    var graceScheduled = false
    var sealed = false
    /// Speculation outcome (round 10 phase 2).
    var speculation: String?
    /// A discarded speculation that would have differed (round 10 phase 2).
    var speculationDiffers: Bool?
    /// The submitted request, its cascade stage, and the plan (round 11).
    var requestText: String?
    var decisionStage: String?
    var decisionPlan: [BenchAction]?
    /// Live mode: time from posting the event to the first AX notification
    /// from the target app.
    private(set) var inputAckMs: Double?

    /// A clock reading in timeline ms.
    func mark(_ now: Double) -> Double { now - anchor }

    /// The popped segment's sample indices, in ms at 16 kHz from the
    /// timeline's start: the speech onset and the last in-speech sample.
    func noteSegment(startSample: Int, endSample: Int) {
        let relativeStart = max(0, startSample - sampleOrigin)
        let relativeEnd = max(relativeStart, endSample - sampleOrigin)
        if speechStartMs == nil {
            speechStartMs = Double(relativeStart) / 16.0
        }
        speechEndMs = Double(relativeEnd) / 16.0
    }

    func noteEndpoint(at ms: Double) {
        if endpointMs == nil { endpointMs = ms }
        latestEndpointMs = ms
    }

    /// Ms since the most recent segment close, in timeline ms (round 11b
    /// item 7: the fragment hold's window starts at the speaker's pause).
    func msSinceEndpoint(_ now: Double) -> Double {
        latestEndpointMs.map { now - anchor - $0 } ?? 0
    }

    func notePartial(at ms: Double, decodeMs: Double, text: String, textEnabled: Bool) {
        partials.append(
            PartialMark(atMs: ms, decodeMs: decodeMs, text: TextMark(text: text, textEnabled: textEnabled))
        )
    }

    func noteStable(at ms: Double) {
        if stableMs == nil { stableMs = ms }
    }

    func noteFinal(at decodeStart: Double, decodeMs: Double, text: String, textEnabled: Bool) {
        finalMs = decodeStart - anchor
        finalDecodeMs = decodeMs
        finalText = text
    }

    func noteDecisionStart(at ms: Double) {
        decisionStartMs = ms
    }

    func noteDecisionReady(timings: Timings) {
        if decisionReadyMs == nil {
            decisionReadyMs = mark(uptimeMs())
        }
        stages = timings
    }

    /// The request the gate submitted and the decision the cascade made
    /// (round 11: the bench grades the first action and reports the text).
    func noteDecision(requestText: String, stage: String, plan: [BenchAction]) {
        self.requestText = requestText
        self.decisionStage = stage
        self.decisionPlan = plan
    }

    func notePreviewSent() {
        previewSent = true
    }

    /// Record the first AX acknowledge after a live event was posted.
    func noteInputAck(durationMs: Double) {
        if inputAckMs == nil { inputAckMs = max(0, durationMs) }
    }

    func makeRecord(textEnabled: Bool) -> UtteranceRecord {
        var record = UtteranceRecord()
        record.speechStartMs = speechStartMs
        record.speechEndMs = speechEndMs
        record.partials = partials
        record.stableMs = stableMs
        record.endpointMs = endpointMs
        record.finalMs = finalMs
        record.finalDecodeMs = finalDecodeMs
        record.finalText = finalText.map { TextMark(text: $0, textEnabled: textEnabled) }
        record.decisionStartMs = decisionStartMs
        record.stages = stages
        record.decisionReadyMs = decisionReadyMs
        record.previewShownMs = previewShownMs
        record.inputAckMs = inputAckMs
        record.speculation = speculation
        record.speculationDiffers = speculationDiffers
        record.decisionStage = decisionStage
        // The plan repeats the request's words: what to type, whom to write.
        if textEnabled {
            record.requestText = requestText
            record.decisionPlan = decisionPlan
        }
        return record
    }
}

/// The stage-timeline settings and the JSONL log.
public final class StageLog: @unchecked Sendable {
    public static let shared = StageLog()

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Write the JSONL log (default off).
    public var logEnabled: Bool { defaults.bool(forKey: "skyfall.timelineLog") }

    /// Force text on or off; nil follows the preference (the bench turns it
    /// on so the cutoff report can compare finals against commands).
    public var textOverride: Bool?

    /// Keep transcript text; otherwise length + hash (default: hash only).
    public var textEnabled: Bool { textOverride ?? defaults.bool(forKey: "skyfall.timelineText") }

    /// The JSONL log: one line per completed utterance.
    public var logURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support")
        let directory = base.appendingPathComponent("Skyfall")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("timeline.jsonl")
    }

    /// Append one completed utterance (no-op unless `skyfall.timelineLog`).
    public func record(_ record: UtteranceRecord) {
        guard logEnabled else { return }
        let line = JSON.stringify(record.jsonValue) + "\n"
        guard let data = line.data(using: .utf8) else { return }
        let url = logURL
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            handle.seekToEndOfFile()
            handle.write(data)
        } else {
            try? data.write(to: url)
        }
    }
}
