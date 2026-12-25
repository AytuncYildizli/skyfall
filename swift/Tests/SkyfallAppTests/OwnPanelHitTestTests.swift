import AppKit
import ApplicationServices
import SwiftUI
import Testing
@testable import SkyfallSession
@testable import SkyfallApp

/// Crash 25 Dec 2026 17:29: a physical click made the takeover queue look up
/// the control under the pointer (RealSession.noteUserClick). The point was
/// over one of Yondu's own panels, and SwiftUI trapped
/// (dispatch_assert_queue, main thread) while laying out BarMorph for
/// accessibility. The lookup must run on the main thread.
@MainActor @Suite struct OwnPanelHitTestTests {
    @Test func lookingUpAClickOnYondusOwnPanelsOffMainDoesNotCrash() async {
        _ = NSApplication.shared
        // Without this the test helper's windows are invisible to Accessibility.
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.finishLaunching()
        var s = SessionSnapshot()
        s.state = .listening
        s.speechActive = true
        let bar = SkyfallBarView(snapshot: s)
        let panels = PanelController()
        panels.update(bar: bar, card: SkyfallCardView(snapshot: s), pointer: nil, targetPid: 0, hasPointer: false)
        panels.showBar()
        panels.showCard()
        try? await Task.sleep(for: .milliseconds(300))
        let primaryHeight = NSScreen.screens[0].frame.height
        let pid = ProcessInfo.processInfo.processIdentifier
        for frame in [panels.barPanel.frame, panels.cardPanel.frame] {
            // AX coordinates: top-left origin of the primary screen.
            let point = CGPoint(x: frame.midX, y: primaryHeight - frame.midY)
            let hitPid: pid_t = await withCheckedContinuation { continuation in
                DispatchQueue(label: "skyfall.takeover.test").async {
                    var hit: AXUIElement?
                    _ = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
                    var hitPid: pid_t = 0
                    if let hit { AXUIElementGetPid(hit, &hitPid) }
                    // The crashing call, from the takeover queue's kind of thread.
                    #expect(AXActions.clickedControl(at: point, ownPid: pid) == nil)
                    continuation.resume(returning: hitPid)
                }
            }
            // The point really is over one of this process's own panels.
            #expect(hitPid == pid)
        }
    }
}
