import AppKit
import SkyfallCore
import SkyfallSession
import SwiftUI
import Testing
@testable import SkyfallApp

/// The card coming out of the bar and going back.
@MainActor @Suite struct CardMorphTests {
    private let size = CGSize(width: 600, height: 180)

    private func snapshot(_ events: [SessionEvent] = []) -> SessionSnapshot {
        var snapshot = SessionSnapshot()
        snapshot.apply(.requestStarted(id: "1", text: "Open the weather forecast"))
        snapshot.apply(.state(.acting))
        snapshot.apply(.stepsUpdated([
            Step(title: "Understand", status: .completed), Step(title: "Decide", status: .current),
            Step(title: "Act", status: .upcoming),
        ]))
        events.forEach { snapshot.apply($0) }
        return snapshot
    }

    private func update(_ panels: PanelController, _ snapshot: SessionSnapshot) {
        panels.update(
            bar: SkyfallBarView(snapshot: snapshot), card: SkyfallCardView(snapshot: snapshot),
            pointer: nil, targetPid: 0, hasPointer: false
        )
    }

    private func wait(_ done: () -> Bool) async throws {
        // Other tests can hold the main thread, so wait for it, not for a time.
        let deadline = ContinuousClock.now + .seconds(10)
        while !done(), .now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        #expect(done())
    }

    @Test func aCircleBehindTheBarBecomesTheCard() {
        func surface(_ progress: Double) -> CGRect {
            CardShape.surface(progress, card: size, barHeight: 56)
        }
        let start = surface(0)
        #expect(start.width == start.height)
        #expect(start.midX == 0 && start.midY == CardShape.gap + 28)
        // Out of sight behind the bar.
        #expect(start.minY >= CardShape.gap && start.maxY <= CardShape.gap + 56)
        // Still a circle as it leaves the bar.
        let leaving = surface(0.2)
        #expect(leaving.width == leaving.height && leaving.minY < 0)
        #expect(CardShape.cornerRadius(leaving, 0.2) == leaving.width / 2)
        #expect(surface(1) == CGRect(x: -300, y: -180, width: 600, height: 180))
        #expect(CardShape.cornerRadius(surface(1), 1) == CardShape.cornerRadius)
    }

    @Test func theSpringStaysInsideThePanelAndDoesNotJump() {
        let tall = CGSize(width: 600, height: 700)
        var last = CardShape.surface(0, card: tall, barHeight: 56)
        for step in 1...300 {
            let next = CardShape.surface(Double(step) / 300, card: tall, barHeight: 56)
            #expect(next.maxX <= 300 + CardShape.slack && next.minY >= -700 - CardShape.slack)
            #expect(abs(next.width - last.width) < 15 && abs(next.height - last.height) < 15)
            last = next
        }
    }

    @Test func thePartsComeInFromTheTopDown() {
        #expect(CardShape.reveal(0.4, part: 0) == 0)
        for progress in [0.5, 0.6, 0.7] {
            let parts = (0..<4).map { CardShape.reveal(progress, part: $0) }
            #expect(parts == parts.sorted(by: >))
        }
        #expect((0..<4).allSatisfy { CardShape.reveal(1, part: $0) == 1 })
    }

    @Test func theLiveCardIsLaidOutLikeTheOneThatIsMeasured() {
        let card = SkyfallCardView(snapshot: snapshot())
        let height = NSHostingView(rootView: card).fittingSize.height
        #expect(NSHostingView(rootView: card.content(height: height)).fittingSize == CGSize(width: 600, height: height))
    }

    @Test func thePanelGoesOnlyAfterTheCardHasClosed() async throws {
        _ = NSApplication.shared
        let panels = PanelController()
        update(panels, snapshot())
        panels.showBar()
        panels.showCard()
        defer { panels.hideBar() }
        #expect(panels.cardPanel.isVisible && panels.cardShown)
        #expect(panels.cardFrame.minY == panels.barPanel.frame.maxY + CardShape.gap)
        #expect(panels.cardPanel.frame.contains(panels.cardFrame))
        panels.hideCard()
        #expect(panels.cardPanel.isVisible)
        try await wait { !panels.cardPanel.isVisible }
    }

    @Test func openingAgainWhileClosingKeepsThePanel() async throws {
        _ = NSApplication.shared
        let panels = PanelController()
        update(panels, snapshot())
        panels.showBar()
        panels.showCard()
        defer { panels.hideBar(); panels.hideCard() }
        panels.hideCard()
        panels.showCard()
        try await Task.sleep(for: .seconds(CardShape.closeTime + 0.4))
        #expect(panels.cardPanel.isVisible)
    }

    @Test func aShorterCardKeepsItsRoomUntilItHasShrunk() async throws {
        _ = NSApplication.shared
        let panels = PanelController()
        update(panels, snapshot([.answerProgress(requestId: "1", text: String(repeating: "Long answer. ", count: 60))]))
        panels.showBar()
        panels.showCard()
        defer { panels.hideCard(); panels.hideBar() }
        let tall = panels.cardPanel.frame.height
        update(panels, snapshot())
        #expect(panels.cardPanel.frame.height == tall)
        try await wait { panels.cardPanel.frame.height < tall }
        #expect(panels.cardPanel.frame.maxY == panels.cardFrame.maxY + CardShape.slack)
    }

    /// The panel is larger than the card: beside it clicks belong to the app.
    @Test func onlyTheCardTakesClicks() async throws {
        _ = NSApplication.shared
        let panels = PanelController()
        update(panels, snapshot())
        panels.showBar()
        panels.showCard()
        defer { panels.hideCard(); panels.hideBar() }
        try await Task.sleep(for: .milliseconds(1_300))
        let card = panels.cardFrame
        let own = panels.cardPanel.windowNumber
        let bar = panels.barPanel.windowNumber
        /// Which of the two gets a click; windows of other apps do not count.
        func hit(_ x: CGFloat, _ y: CGFloat) -> Int {
            var window = 0
            repeat {
                window = NSWindow.windowNumber(at: NSPoint(x: x, y: y), belowWindowWithWindowNumber: window)
            } while window != 0 && window != own && window != bar
            return window
        }
        #expect(hit(card.midX, card.midY) == own)
        #expect(hit(card.midX, card.minY - CardShape.gap / 2) != own)
        #expect(hit(card.minX - CardShape.slack / 2, card.midY) != own)
        #expect(hit(card.midX, card.maxY + CardShape.slack / 2) != own)
        #expect(hit(card.midX, panels.barPanel.frame.midY) == bar)
    }

    @Test func theButtonsWorkInTheLiveCard() {
        _ = NSApplication.shared
        var given: Set<Bool> = []
        let asked = snapshot([
            .proposedAction(ProposedAction(
                action: .ask(question: "Did you mean Pay now? Reply yes or no."), p: nil,
                stage: .model, needsConfirmation: false
            )),
            .responseDone(.completed),
        ])
        var closed = 0
        let card = SkyfallCardView(snapshot: asked, answer: { given.insert($0) }, onClose: { closed += 1 })
        let size = NSHostingView(rootView: card).fittingSize
        let stage = CardStage(open: true, cardSize: size, barHeight: 56)
        let view = EventForwardingHostingView(rootView: LiveCardView(card: card, stage: stage))
        view.sizingOptions = []
        let window = OverlayPanel(content: view)
        window.setFrame(NSRect(
            x: -20_000, y: -20_000, width: size.width + 48, height: size.height + 72 + CardShape.slack
        ), display: true)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        for y in stride(from: 76, to: view.frame.height, by: 8) {
            for x in stride(from: 28, to: view.frame.width, by: 8) {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    window.sendEvent(NSEvent.mouseEvent(
                        with: type, location: NSPoint(x: x, y: y), modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                    )!)
                }
            }
        }
        #expect(given == [true, false])
        #expect(closed > 0)
    }

    // MARK: Closing

    @Test func aClosedResultDoesNotLinger() {
        var done = snapshot([.responseDone(.completed)])
        #expect(done.isActive())
        done.dismissed = true
        #expect(!done.isActive())
        done.apply(.requestStarted(id: "2", text: "Next"))
        #expect(done.isActive())
    }

    @Test func aCardClosedWhileRunningStaysClosedUntilTheNextRequest() {
        let running = snapshot()
        var closed = ClosedCard()
        #expect(!closed.hides(running))
        #expect(!closed.hides(SessionSnapshot()))
        closed.close(running)
        #expect(closed.hides(running))
        #expect(closed.hides(snapshot([.state(.stopping)])))
        #expect(closed.hides(snapshot([.responseDone(.cancelled)])))
        #expect(!closed.hides(snapshot([.requestStarted(id: "2", text: "Next")])))
    }

    /// It is an AppKit view inside the card, and only a real click on it counts.
    @Test func theConfirmButtonIsReachableInTheLiveCard() throws {
        _ = NSApplication.shared
        let card = SkyfallCardView(snapshot: snapshot([.confirmRequest]))
        let size = NSHostingView(rootView: card).fittingSize
        let stage = CardStage(open: true, cardSize: size, barHeight: 56)
        let view = EventForwardingHostingView(rootView: LiveCardView(card: card, stage: stage))
        view.sizingOptions = []
        let window = OverlayPanel(content: view)
        window.setFrame(NSRect(
            x: -20_000, y: -20_000, width: size.width + 48, height: size.height + 72 + CardShape.slack
        ), display: true)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        func find(_ view: NSView) -> HardwareConfirmNSView? {
            view as? HardwareConfirmNSView ?? view.subviews.lazy.compactMap(find).first
        }
        let button = try #require(find(view))
        let middle = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        #expect(view.hitTest(middle) === button)
    }

    /// Set SKYFALL_FOLD_FRAMES to a folder to look at the steps in between.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SKYFALL_FOLD_FRAMES"] != nil))
    func renderFrames() throws {
        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SKYFALL_FOLD_FRAMES"]!)
        let card = SkyfallCardView(snapshot: snapshot())
        let bar = SkyfallBarView(snapshot: snapshot())
        let cardSize = NSHostingView(rootView: card).fittingSize
        let barSize = NSHostingView(rootView: bar).fittingSize
        func frame(_ progress: Double, _ height: CGFloat) -> some View {
            let size = CGSize(width: cardSize.width, height: height)
            return ZStack(alignment: .bottom) {
                LiveCardShadow.Morph(progress: progress, cardSize: size, barHeight: barSize.height)
                    .padding(-PanelShadow.margin)
                CardMorph(progress: progress, card: card, open: true, cardSize: size, barHeight: barSize.height)
                bar
            }
            .frame(width: 660, height: cardSize.height + 100)
        }
        let steps = [0, 0.1, 0.2, 0.3, 0.36, 0.42, 0.5, 0.6, 0.7, 0.8, 1]
        let frames = LazyVGrid(columns: [GridItem(.fixed(680)), GridItem(.fixed(680))], spacing: 20) {
            ForEach(steps, id: \.self) { frame($0, cardSize.height) }
            // Growing by a row.
            frame(1, cardSize.height - 30)
        }
        .padding(30).frame(width: 1440).background(Color(white: 0.92)).environment(\.skyfallSnapshotSurface, true)
        let renderer = ImageRenderer(content: frames)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
            .write(to: folder.appendingPathComponent("card.png"))
    }
}
