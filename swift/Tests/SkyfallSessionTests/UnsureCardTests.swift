import Foundation
import Testing
@testable import SkyfallSession

@Suite struct UnsureCardTests {
    private func finished(question: String) -> SessionSnapshot {
        var snapshot = SessionSnapshot()
        snapshot.apply(.requestStarted(id: "1", text: "huzurlu aile ortamındaki profesyonel bağı bozmamak için"))
        snapshot.apply(.proposedAction(ProposedAction(action: .ask(question: question), p: nil, stage: .model, needsConfirmation: false)))
        snapshot.apply(.responseDone(.completed))
        return snapshot
    }

    @Test func anUnsureCardFoldsAwayAfterFiveSeconds() {
        let snapshot = finished(question: "I'm not sure what to do about “huzurlu aile ortamındaki profesyonel bağı bozmamak için”. Can you say it another way?")
        let done = snapshot.responseDoneAt!
        #expect(snapshot.isActive(now: done.addingTimeInterval(3)))
        #expect(!snapshot.isActive(now: done.addingTimeInterval(5.5)))
        #expect(!snapshot.isActive(now: done.addingTimeInterval(20)))
    }

    @Test func aRealQuestionStillWaitsForItsAnswer() {
        let snapshot = finished(question: "Did you mean Pay now?")
        #expect(snapshot.isActive(now: snapshot.responseDoneAt!.addingTimeInterval(20)))
    }
}
