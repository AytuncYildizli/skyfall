import AppKit
import SkyfallSession
import SwiftUI

// ---------------------------------------------------------------------------
// ReadmeDemo — the README's animation, drawn from the app's own views: the orb
// unfolds into the bar, a request is typed, the card grows out of the bar, asks,
// and folds away again. scripts/make_ui_demo.sh turns the frames into the GIF.
//
// SkyfallApp --readme-frames [dir]   writes demo-NNN.png and demo.ffconcat
// ---------------------------------------------------------------------------

/// One frame of the animation.
private struct DemoFrame {
    var snapshot: SessionSnapshot
    /// 0 the orb, 1 the bar.
    var bar: Double = 1
    /// 0 behind the bar, 1 the card.
    var card: Double = 0
    var cardHeight: CGFloat = 0
    /// What the text field holds; nil when the bar shows its status.
    var typed: String?
    var seconds: Double
}

@MainActor
enum ReadmeDemo {
    static let size = NSSize(width: 860, height: 360)
    private static let step = 0.05
    private static let bottom: CGFloat = 34

    static func render(to dir: URL) throws {
        let frames = timeline()
        var list = "ffconcat version 1.0\n"
        for (index, frame) in frames.enumerated() {
            let name = String(format: "demo-%03d", index)
            try Snapshots.renderInWindow(stage(frame), size: size, dark: false, to: dir, name: name)
            list += "file '\(name).png'\nduration \(String(format: "%.2f", frame.seconds))\n"
        }
        // The concat demuxer only keeps the last duration when a file follows.
        list += String(format: "file 'demo-%03d.png'\n", frames.count - 1)
        try list.write(to: dir.appendingPathComponent("demo.ffconcat"), atomically: true, encoding: .utf8)
    }

    // MARK: Timeline

    private static func snapshot(
        _ elapsed: TimeInterval, _ status: String, progress: Double, done: Int
    ) -> SessionSnapshot {
        var snapshot = DemoSession.mockSnapshot(elapsed: elapsed)
        // Typed, so the microphone is off.
        snapshot.micEnabled = false
        snapshot.inputLevel = 0
        snapshot.statusText = status
        snapshot.progress = progress
        snapshot.proposedAction = nil
        snapshot.steps = ["Understand", "Find files", "Create folder"].enumerated().map { index, title in
            Step(title: title, status: index < done ? .completed : (index == done ? .current : .upcoming))
        }
        return snapshot
    }

    private static func timeline() -> [DemoFrame] {
        var idle = SessionSnapshot()
        idle.target = DemoSession.demoTarget()
        let understanding = snapshot(1, "Understanding the request", progress: 0.18, done: 0)
        let finding = snapshot(2, "Organizing 4 files in Finder", progress: 0.6, done: 1)
        var confirm = snapshot(3, "Ready for your review", progress: 0.9, done: 2)
        confirm.proposedAction = ProposedAction(
            kind: .click, label: "New Folder", point: CGPoint(x: 960, y: 540), p: 0.98,
            needsConfirmation: true, stage: .model
        )
        confirm.confirming = true
        let creating = snapshot(5, "Creating the folder", progress: 0.95, done: 2)
        var done = snapshot(6, "Done", progress: 1, done: 3)
        done.state = .micMuted
        done.response = .completed
        done.responseDoneAt = Date()

        var frames = [DemoFrame(snapshot: idle, bar: 0, typed: "", seconds: 0.7)]
        func add(_ frame: DemoFrame) { frames.append(frame) }
        /// Values from 0 to 1 over `seconds`, without the ends that hold anyway.
        func moments(_ seconds: Double) -> [Double] {
            let count = Int((seconds / step).rounded())
            return (1...count).map { Double($0) / Double(count) }
        }
        func smooth(_ time: Double) -> Double { time * time * (3 - 2 * time) }

        for time in moments(0.42) { add(DemoFrame(snapshot: idle, bar: smooth(time), typed: "", seconds: step)) }
        frames[frames.count - 1].seconds = 0.4

        // Two letters at a time.
        let request = understanding.request?.text ?? ""
        for count in stride(from: 2, to: request.count + 2, by: 2) {
            add(DemoFrame(snapshot: idle, typed: String(request.prefix(count)), seconds: step))
        }
        frames[frames.count - 1].seconds = 0.5

        let height = cardHeight(understanding)
        for time in moments(CardShape.openTime) {
            add(DemoFrame(snapshot: understanding, card: time, cardHeight: height, seconds: step))
        }
        frames[frames.count - 1].seconds = 0.8
        add(DemoFrame(snapshot: finding, card: 1, cardHeight: height, seconds: 1.3))

        let tall = cardHeight(confirm)
        for time in moments(0.35) {
            add(DemoFrame(snapshot: confirm, card: 1, cardHeight: height + (tall - height) * smooth(time), seconds: step))
        }
        frames[frames.count - 1].seconds = 2
        for time in moments(0.35) {
            add(DemoFrame(snapshot: creating, card: 1, cardHeight: tall + (height - tall) * smooth(time), seconds: step))
        }
        frames[frames.count - 1].seconds = 0.6
        add(DemoFrame(snapshot: done, card: 1, cardHeight: height, seconds: 1.4))

        for time in moments(CardShape.closeTime) {
            add(DemoFrame(snapshot: done, card: 1 - time, cardHeight: height, seconds: step))
        }
        for time in moments(0.34) { add(DemoFrame(snapshot: idle, bar: 1 - smooth(time), typed: "", seconds: step)) }
        return frames
    }

    // MARK: Drawing

    private static func cardHeight(_ snapshot: SessionSnapshot) -> CGFloat {
        NSHostingView(rootView: SkyfallCardView(snapshot: snapshot)).fittingSize.height
    }

    /// The panels are drawn in a window, which gets every color right but leaves
    /// blur out; the shadows are a picture from ImageRenderer, which draws blur.
    private static func stage(_ frame: DemoFrame) -> some View {
        var bar = SkyfallBarView(snapshot: frame.snapshot)
        bar.typing = frame.typed != nil
        // Always the unfolded bar's: a finished request would fold it while
        // the frames are still being drawn.
        var unfolded = bar
        unfolded.typing = true
        let barSize = NSHostingView(rootView: unfolded).fittingSize
        let orb = CGPoint(x: barSize.width / 2, y: barSize.height / 2)
        let cardSize = CGSize(width: SkyfallCardView.width, height: frame.cardHeight)

        let shadows = ImageRenderer(content: onStage {
            if frame.card > 0 {
                LiveCardShadow.Morph(progress: frame.card, cardSize: cardSize, barHeight: barSize.height)
                    .padding(-PanelShadow.margin)
            }
            FoldingBarShadow.Morph(progress: frame.bar, barSize: barSize, orbCenter: orb)
                .padding(-PanelShadow.margin)
        })
        shadows.scale = 2
        return onStage {
            if frame.card > 0 {
                CardMorph(
                    progress: frame.card, card: SkyfallCardView(snapshot: frame.snapshot),
                    open: true, cardSize: cardSize, barHeight: barSize.height
                )
            }
            BarMorph(progress: frame.bar, bar: bar, expanded: frame.bar > 0, barSize: barSize, orbCenter: orb)
                .overlay(alignment: .leading) {
                    if let typed = frame.typed, frame.bar == 1 { field(typed) }
                }
        }
        .background {
            if let image = shadows.cgImage { Image(decorative: image, scale: 2) }
        }
    }

    private static func onStage(@ViewBuilder _ panels: () -> some View) -> some View {
        ZStack(alignment: .bottom, content: panels)
            .padding(.bottom, bottom)
            .frame(width: size.width, height: size.height, alignment: .bottom)
    }

    /// The text field over the status line. In the app that is an AppKit panel
    /// of its own; like it, this one scrolls to the caret.
    private static func field(_ text: String) -> some View {
        let width = (text as NSString).size(withAttributes: [.font: NSFont.preferredFont(forTextStyle: .callout)]).width
        return HStack(spacing: 1) {
            if !text.isEmpty { Text(text).font(.callout).fixedSize() }
            Rectangle().fill(Color.accentColor).frame(width: 2, height: 16)
            if text.isEmpty { Text("Type a request…").font(.callout).foregroundStyle(.tertiary).fixedSize() }
        }
        .fixedSize()
        .frame(width: BarMorph.statusWidth, alignment: width + 3 > BarMorph.statusWidth ? .trailing : .leading)
        .clipped()
        .offset(x: BarMorph.statusX)
    }
}
