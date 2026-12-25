import AppKit
import SwiftUI
import Testing
import SkyfallSession
@testable import SkyfallApp

/// Long window titles and long utterances never stretch the HUD across the screen.
@MainActor @Suite struct HUDWidthTests {
    private func snapshot(titleChars: Int, requestChars: Int) -> SessionSnapshot {
        var s = SessionSnapshot()
        s.state = .listening
        s.apply(.requestStarted(id: "1", text: String(repeating: "huzurlu aile ortamı ", count: requestChars / 20 + 1)))
        s.apply(.target(TargetInfo(
            appName: "Google Chrome", pid: 1,
            location: "frenkipinponismo on X: \"" + String(repeating: "Un coño recién duchado ", count: titleChars / 20 + 1) + "\" / X"
        )))
        return s
    }

    @Test func longWindowTitlesKeepTheBarCompact() {
        _ = NSApplication.shared
        let short = NSHostingView(rootView: SkyfallBarView(snapshot: snapshot(titleChars: 10, requestChars: 10))).fittingSize
        for n in [200, 400, 1000] {
            let long = NSHostingView(rootView: SkyfallBarView(snapshot: snapshot(titleChars: n, requestChars: 10))).fittingSize
            #expect(long.width <= BarMorph.maxBarWidth)
            #expect(long.width <= short.width + 1)
        }
    }

    @Test func longTitlesAndUtterancesKeepTheBarPanelCompact() {
        _ = NSApplication.shared
        let panels = PanelController()
        for n in [10, 200, 600] {
            let s = snapshot(titleChars: n, requestChars: n)
            panels.update(
                bar: SkyfallBarView(snapshot: s), card: SkyfallCardView(snapshot: s),
                pointer: nil, targetPid: 0, hasPointer: false
            )
            let screen = panels.targetScreen.visibleFrame
            #expect(panels.barPanel.frame.width <= BarMorph.maxBarWidth)
            #expect(panels.barPanel.frame.width < screen.width)
            #expect(panels.cardFrame.width <= SkyfallCardView.width)
        }
    }

    @Test func longUtterancesKeepTheCardShort() {
        _ = NSApplication.shared
        var s = snapshot(titleChars: 10, requestChars: 2000)
        s.apply(.proposedAction(ProposedAction(
            action: .ask(question: "I'm not sure what to do about “" + String(repeating: "uzun konuşma ", count: 150) + "”. Can you say it another way?"),
            p: nil, stage: .model, needsConfirmation: false
        )))
        let size = NSHostingView(rootView: SkyfallCardView(snapshot: s)).fittingSize
        #expect(size.width == SkyfallCardView.width)
        #expect(size.height < 260)
    }
}
