import AppKit
import Testing
import SkyfallCore
import SkyfallSession
@testable import SkyfallApp

@MainActor @Suite struct CursorTests {
    private func action(_ kind: ActionKind, label: String? = nil, text: String? = nil) -> ProposedAction {
        ProposedAction(
            kind: kind, label: label, point: CGPoint(x: 10, y: 10), p: nil,
            needsConfirmation: false, stage: .rule, text: text, direction: kind == .scroll ? .down : nil
        )
    }

    private func started() -> SessionSnapshot {
        var snapshot = SessionSnapshot()
        snapshot.apply(.requestStarted(id: "1", text: "Click New Folder"))
        snapshot.apply(.proposedAction(action(.click, label: "New Folder")))
        return snapshot
    }

    @Test("Tag is the default, and an unknown or out of range value is not kept")
    func stored() throws {
        let suite = NSTemporaryDirectory() + "skyfall.cursor.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(CursorLook.load(from: defaults) == CursorLook())
        #expect(CursorLook().style == .tag)

        let look = CursorLook(style: .glow, tint: .pink, size: 1.5, glides: false)
        look.save(to: defaults)
        #expect(CursorLook.load(from: defaults) == look)

        defaults.set("sparkle", forKey: "skyfall.cursorStyle")
        defaults.set(40.0, forKey: "skyfall.cursorSize")
        #expect(CursorLook.load(from: defaults).style == .tag)
        #expect(CursorLook.load(from: defaults).size == CursorLook.sizes.upperBound)
    }

    @Test("The tag says Clicking only while the click is being done")
    func phases() {
        var snapshot = started()
        func tag() -> String? {
            PointerPreviewView.content(of: snapshot).map { CursorWords(action: $0.action, phase: $0.phase).tag }
        }
        #expect(tag() == "Click New Folder")
        snapshot.apply(.performing(action(.click, label: "New Folder")))
        #expect(tag() == "Clicking")
        // The next step waits for a yes.
        snapshot.apply(.confirmRequest)
        #expect(tag() == "Click New Folder")
        snapshot.apply(.confirmResolved)
        snapshot.apply(.performing(action(.type, text: "Finance")))
        #expect(tag() == "Typing")
        snapshot.apply(.responseDone(.completed))
        #expect(tag() == "Typed")
    }

    @Test("A stopped request takes the cursor away; an action only shown keeps it")
    func endings() {
        var stopped = started()
        stopped.apply(.performing(action(.click, label: "New Folder")))
        stopped.apply(.responseDone(.cancelled))
        #expect(PointerPreviewView.content(of: stopped) == nil)

        var shown = started()
        shown.apply(.shownOnly)
        shown.apply(.responseDone(.completed))
        #expect(PointerPreviewView.content(of: shown)?.phase == .proposed)
    }

    @Test("Ring and Glow name the target before the action, not during it")
    func chips() {
        let click = action(.click, label: "New Folder")
        #expect(CursorWords(action: click, phase: .proposed).chip == "New Folder")
        #expect(CursorWords(action: click, phase: .performing).chip == nil)
        #expect(CursorWords(action: action(.point), phase: .proposed).tag == "Look here")
        #expect(CursorWords(action: action(.scroll), phase: .performing).tag == "Scrolling down")
    }

    @Test("The words stay on the screen at its right and bottom edges")
    func edges() {
        let canvas = CGSize(width: 1440, height: 900)
        let middle = AgentCursorView.flips(point: CGPoint(x: 700, y: 400), canvas: canvas, size: 1)
        let corner = AgentCursorView.flips(point: CGPoint(x: 1430, y: 890), canvas: canvas, size: 1)
        #expect(middle == (false, false))
        #expect(corner == (true, true))
    }

    @Test("The tag's words are dark on yellow and white on blue")
    func ink() {
        #expect(CursorTint.prefersBlackInk(on: .systemYellow))
        #expect(!CursorTint.prefersBlackInk(on: .systemBlue))
    }
}
