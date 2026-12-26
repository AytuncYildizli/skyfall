import CoreGraphics
import Foundation
import Testing
import SkyfallCore
import SkyfallSession

// ---------------------------------------------------------------------------
// SessionSnapshot — the event fold, and the mock's exact snapshot.
// ---------------------------------------------------------------------------

@Suite struct SessionSnapshotTests {
    @Test("An answer stays up for as long as it takes to read")
    func answerDwell() {
        #expect(SessionSnapshot.answerDwell(for: nil) == 8)
        #expect(SessionSnapshot.answerDwell(for: "Evet.") == 8)
        #expect(SessionSnapshot.answerDwell(for: String(repeating: "a", count: 220)) == 14)
        #expect(SessionSnapshot.answerDwell(for: String(repeating: "a", count: 2000)) == 18)

        var snapshot = SessionSnapshot()
        snapshot.apply(.requestStarted(id: "1", text: "Bu sayfa ne hakkında?"))
        snapshot.apply(.proposedAction(ProposedAction(
            action: .answer(text: String(repeating: "a", count: 220)), p: nil, stage: .model, needsConfirmation: false
        )))
        snapshot.apply(.responseDone(.completed))
        let done = snapshot.responseDoneAt!
        #expect(snapshot.isActive(now: done.addingTimeInterval(13)))
        #expect(!snapshot.isActive(now: done.addingTimeInterval(15)))
        snapshot.dismissed = true
        #expect(!snapshot.isActive(now: done.addingTimeInterval(1)))
    }

    @Test("Events fold into the snapshot")
    func fold() {
        var snapshot = SessionSnapshot()
        #expect(snapshot.state == .micMuted)
        #expect(snapshot.request == nil)
        #expect(!snapshot.isActive())

        snapshot.apply(.state(.listening))
        snapshot.apply(.inputLevel(0.5))
        snapshot.apply(.transcriptPartial("open the"))
        snapshot.apply(.transcriptPartial("open the weather"))
        #expect(snapshot.transcript == "open the weather")
        snapshot.apply(.transcriptFinal("open the weather"))
        #expect(snapshot.transcript == "")

        snapshot.apply(.requestStarted(id: "r1", text: "Open the weather forecast"))
        #expect(snapshot.request?.text == "Open the weather forecast")
        #expect(snapshot.isActive())

        snapshot.apply(.stepsUpdated(DemoSession.mockSteps))
        snapshot.apply(.progress(0.4))
        snapshot.apply(.statusText("Organizing files"))
        snapshot.apply(.target(TargetInfo(appName: "Finder", pid: 1, location: "Desktop")))
        snapshot.apply(.proposedAction(
            ProposedAction(
                kind: .click, label: "Weather", point: CGPoint(x: 10, y: 20),
                p: 0.9, needsConfirmation: false, stage: .model
            )
        ))
        #expect(snapshot.steps == DemoSession.mockSteps)
        #expect(snapshot.progress == 0.4)
        #expect(snapshot.target?.appName == "Finder")
        #expect(snapshot.proposedAction?.stage == .model)

        snapshot.apply(.confirmRequest)
        #expect(snapshot.confirming)
        #expect(snapshot.isActive())

        snapshot.apply(.responseDone(.completed))
        #expect(snapshot.response == .completed)
        #expect(!snapshot.confirming)
        // Linger: still active right after, gone after the linger window.
        #expect(snapshot.isActive())
        #expect(!snapshot.isActive(
            now: Date().addingTimeInterval(5), linger: 4
        ))

        snapshot.apply(.error("screen walk failed"))
        #expect(snapshot.statusIsError)
        #expect(snapshot.statusText == "screen walk failed")
    }

    @Test("What came of a request stays on the status line as long as its card")
    func resultStays() {
        var snapshot = SessionSnapshot()
        snapshot.apply(.requestStarted(id: "r1", text: "open Safari"))
        snapshot.apply(.statusText("Done — opened Safari"))
        snapshot.apply(.responseDone(.completed))
        snapshot.apply(.state(.listening))
        #expect(snapshot.shownStatus() == "Done — opened Safari")
        #expect(snapshot.shownStatus(now: Date().addingTimeInterval(5)) == nil)

        snapshot.apply(.statusText("Whistle → listening"))
        #expect(snapshot.shownStatus(now: Date().addingTimeInterval(5)) == "Whistle → listening")
        snapshot.apply(.state(.micMuted))
        #expect(snapshot.shownStatus() == nil)
    }

    @Test("A new request resets the previous request's state")
    func newRequestResets() {
        var snapshot = SessionSnapshot()
        snapshot.apply(.requestStarted(id: "r1", text: "first"))
        snapshot.apply(.stepsUpdated([Step(title: "Understand", status: .completed)]))
        snapshot.apply(.progress(0.5))
        snapshot.apply(.statusText("old"))
        snapshot.apply(.error("old error"))
        snapshot.apply(.responseDone(.failed))

        snapshot.apply(.requestStarted(id: "r2", text: "second"))
        #expect(snapshot.request?.id == "r2")
        #expect(snapshot.steps.isEmpty)
        #expect(snapshot.progress == nil)
        #expect(snapshot.statusText == nil)
        #expect(snapshot.statusIsError == false)
        #expect(snapshot.response == nil)
        #expect(snapshot.responseDoneAt == nil)
    }

    @Test("Elapsed time stops when the response arrives")
    func elapsed() {
        var snapshot = SessionSnapshot()
        let started = Date().addingTimeInterval(-30)
        snapshot.apply(.requestStarted(id: "r1", text: "x"))
        snapshot.request?.startedAt = started
        #expect(abs((snapshot.elapsedSeconds(now: started.addingTimeInterval(10)) ?? 0) - 10) < 0.001)
        snapshot.apply(.responseDone(.completed))
        #expect(abs((snapshot.elapsedSeconds() ?? 0) - (Date().timeIntervalSince(started))) < 1)
    }

    @Test("mockSnapshot reproduces the mock's moment")
    func mockSnapshot() {
        let snapshot = DemoSession.mockSnapshot(elapsed: 28)
        #expect(snapshot.state == .acting)
        #expect(snapshot.micEnabled)
        #expect(snapshot.inputLevel == 0.42)
        #expect(snapshot.request?.text == DemoSession.requestText)
        #expect(snapshot.steps == [
            Step(title: "Understand", status: .completed),
            Step(title: "Find files", status: .current),
            Step(title: "Create folder", status: .upcoming),
        ])
        #expect(snapshot.progress == 0.75)
        #expect(snapshot.statusText == DemoSession.statusText)
        #expect(snapshot.target?.appName == "Finder")
        #expect(snapshot.target?.location == "Desktop")
        #expect(snapshot.proposedAction?.label == "Q3_receipts.pdf")
        #expect(snapshot.proposedAction?.stage == .rule)
        #expect(snapshot.isActive())
        #expect(abs((snapshot.elapsedSeconds() ?? 0) - 28) < 1)
    }
}