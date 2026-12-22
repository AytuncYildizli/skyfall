import AppKit
import AVFoundation
import Combine
import CoreGraphics
import SwiftUI
import SkyfallCore
import SkyfallOnboarding
import SkyfallSession

// ---------------------------------------------------------------------------
// The app: panels, state, menu bar extra, settings, pointer preview, focus
// test.
//
// Windows and behaviour (SPEC-gui.md):
// - Bar and card are non-activating NSPanels (.borderless, floating,
//   canJoinAllSpaces/fullScreenAuxiliary/stationary), transparent with a
//   SwiftUI material inside, sharingType .none so Skyfall never appears in
//   its own screen captures.
// - They never take focus: showing, updating and clicking keeps the user's
//   frontmost app frontmost. Only the typed-request field may become key,
//   and only while the user is typing (Esc closes it and returns focus).
// - Bar centred above the Dock/visible frame bottom of the target screen;
//   card centred above the bar; re-layout on screen changes. Dragging either
//   panel moves the pair; the offset from that default is remembered.
// ---------------------------------------------------------------------------

// MARK: - State

/// The single @Published the views read. The delegate folds the session's
/// event stream into it; a 1 Hz tick re-renders the elapsed timer while a
/// request is on screen.
@MainActor
final class SnapshotStore: ObservableObject {
    @Published var snapshot = SessionSnapshot()
}

// MARK: - Panels

/// The overlay panel: non-activating, borderless, floating, never captured
/// (sharingType .none). Bar, card and pointer panels share this class; the
/// request-field panel subclasses it to become key.
final class OverlayPanel: NSPanel {
    init(content: NSView, frame: CGRect = .zero, allowCapture: Bool = false) {
        super.init(
            contentRect: frame,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        // .none so Skyfall never appears in its own screen captures. The
        // debug-only `--allow-capture` flag lifts that for the live-capture
        // design review; normal launches and release builds never set it.
        sharingType = allowCapture ? .readOnly : .none
        assert(sharingType == .none || allowCapture, "--allow-capture without the flag")
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false // SwiftUI draws the shadow.
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        contentView = content
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The typed-request field: the one panel allowed to become key (while the
/// user is typing).
final class RequestFieldPanel: NSPanel {
    init(content: NSView, allowCapture: Bool = false) {
        super.init(
            contentRect: .zero,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .floating + 1
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        sharingType = allowCapture ? .readOnly : .none
        assert(sharingType == .none || allowCapture, "--allow-capture without the flag")
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        contentView = content
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// An NSHostingView that accepts first mouse in non-activating panels.
/// Without this override, AppKit swallows the first click on a non-activating
/// panel and SwiftUI controls never receive it.
final class EventForwardingHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Positions the panels and keeps them positioned: the bar centred above the
/// Dock/visible frame bottom of the target screen, the card centred above the
/// bar, the pointer preview filling the target screen. A saved drag offset
/// shifts that default; both panels stay inside the visible frame.
@MainActor
final class PanelController {
    let barPanel: OverlayPanel
    let cardPanel: OverlayPanel
    let pointerPanel: OverlayPanel
    let ripplePanel: OverlayPanel
    let fieldPanel: RequestFieldPanel

    private let barHost: EventForwardingHostingView<SkyfallBarView>
    private let cardHost: EventForwardingHostingView<SkyfallCardView>
    private let pointerHost: EventForwardingHostingView<PointerPreviewView>
    private let rippleHost: EventForwardingHostingView<RippleOverlayView>
    let rippleStore = RippleStore()

    /// Target pid (for the screen choice), updated with each snapshot.
    private var targetPid: Int32 = 0
    /// Offset from the default bar position, in screen points. Nil = default.
    private var hudOffset: NSPoint?
    /// Called after the HUD is laid out or dragged, so the typed-request
    /// field can stay attached to the bar.
    var onLayout: (() -> Void)?
    /// Local mouse monitor: a drag on the bar or card moves the pair, while
    /// clicks still reach SwiftUI controls.
    private var dragMonitor: Any?
    private var dragStart: NSPoint?
    private var dragLast: NSPoint?
    private var draggingHUD = false
    private let dragThreshold: CGFloat = 4

    private static let offsetXKey = "skyfall.hudOffsetX"
    private static let offsetYKey = "skyfall.hudOffsetY"

    init(allowCapture: Bool = false) {
        let barView = SkyfallBarView(
            snapshot: SessionSnapshot(),
            onReveal: { PanelController.revealRequested?() },
            onResume: { PanelController.resumeRequested?() },
            onUndo: { PanelController.undoRequested?() },
            onResetPosition: { PanelController.resetPositionRequested?() },
            onToggleMic: { PanelController.toggleMicRequested?() }
        )
        let cardView = SkyfallCardView(
            snapshot: SessionSnapshot(),
            confirm: { PanelController.confirmRequested?() },
            permit: { PanelController.permissionAnswered?($0) },
            answer: { PanelController.answerRequested?($0) },
            cancel: { PanelController.cancelRequested?() },
            undo: { PanelController.undoRequested?() },
            onStop: { PanelController.stopRequested?() }
        )
        barHost = EventForwardingHostingView(rootView: barView)
        cardHost = EventForwardingHostingView(rootView: cardView)
        pointerHost = EventForwardingHostingView(rootView: PointerPreviewView(
            action: ProposedAction(kind: .click, label: nil, point: .zero, p: nil, needsConfirmation: false, stage: .rule)
        ))
        rippleHost = EventForwardingHostingView(rootView: RippleOverlayView(store: rippleStore))
        barPanel = OverlayPanel(content: barHost, allowCapture: allowCapture)
        cardPanel = OverlayPanel(content: cardHost, allowCapture: allowCapture)
        pointerPanel = OverlayPanel(content: pointerHost, allowCapture: allowCapture)
        pointerPanel.ignoresMouseEvents = true
        ripplePanel = OverlayPanel(content: rippleHost, allowCapture: allowCapture)
        ripplePanel.ignoresMouseEvents = true
        fieldPanel = RequestFieldPanel(content: NSView(frame: .zero), allowCapture: allowCapture)
        hudOffset = Self.loadOffset()

        dragMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            guard let self else { return event }
            return self.handleHUDDrag(event)
        }

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { self.relayout() }
        }
    }

    // The hooks the bar/card buttons and menu call into (the delegate wires
    // them to the session; static so the views' closures stay simple).
    static var stopRequested: (() -> Void)?
    static var revealRequested: (() -> Void)?
    static var confirmRequested: (() -> Void)?
    static var permissionAnswered: ((PermissionAnswer) -> Void)?
    static var answerRequested: ((Bool) -> Void)?
    static var cancelRequested: (() -> Void)?
    static var resumeRequested: (() -> Void)?
    static var undoRequested: (() -> Void)?
    static var resetPositionRequested: (() -> Void)?
    static var toggleMicRequested: (() -> Void)?

    func update(
        bar: SkyfallBarView, card: SkyfallCardView, pointer: PointerPreviewView?,
        targetPid: Int32, hasPointer: Bool
    ) {
        barHost.rootView = bar
        cardHost.rootView = card
        if let pointer { pointerHost.rootView = pointer }
        self.targetPid = targetPid
        relayout(hasPointer: hasPointer)
    }

    /// The screen the overlay belongs to: the one with the target window, or
    /// the main screen.
    var targetScreen: NSScreen {
        if targetPid != 0, let screen = screenForWindow(of: targetPid) { return screen }
        return NSScreen.main ?? NSScreen.screens[0]
    }

    func relayout(hasPointer: Bool? = nil) {
        let screen = targetScreen
        let frame = screen.frame
        let visible = screen.visibleFrame

        let barSize = barHost.fittingSize
        let cardSize = cardHost.fittingSize
        let defaultOrigin = NSPoint(
            x: frame.midX - barSize.width / 2,
            y: visible.minY + 14
        )
        var barOrigin = defaultOrigin
        if let hudOffset {
            barOrigin.x += hudOffset.x
            barOrigin.y += hudOffset.y
        }
        barOrigin = Self.clampedBarOrigin(
            barSize: barSize, cardSize: cardSize, cardVisible: cardPanel.isVisible,
            proposedBarOrigin: barOrigin, visible: visible
        )
        barPanel.setFrame(NSRect(origin: barOrigin, size: barSize), display: true)

        // Card: centred above the bar (the arrow points down at it).
        let cardX = barPanel.frame.midX - cardSize.width / 2
        let cardY = barPanel.frame.maxY + 16
        cardPanel.setFrame(NSRect(x: cardX, y: cardY, width: cardSize.width, height: cardSize.height), display: true)

        // Pointer preview: the whole target screen, click-through.
        if hasPointer ?? (pointerPanel.isVisible) {
            pointerPanel.setFrame(frame, display: true)
        }
        // Ripples share the pointer preview's screen and coordinate space.
        ripplePanel.setFrame(frame, display: true)
        onLayout?()
    }

    /// Drop a click ripple at `point` (the pointer preview's coordinate
    /// space) on the click-through overlay.
    func ripple(at point: CGPoint) {
        ripplePanel.setFrame(targetScreen.frame, display: true)
        ripplePanel.orderFrontRegardless()
        rippleStore.addRipple(at: point)
    }

    var hasCustomHUDPosition: Bool { hudOffset != nil }

    func resetHUDPosition() {
        hudOffset = nil
        UserDefaults.standard.removeObject(forKey: Self.offsetXKey)
        UserDefaults.standard.removeObject(forKey: Self.offsetYKey)
        relayout()
    }

    private func dragHUD(by delta: NSSize) {
        let visible = targetScreen.visibleFrame
        let proposed = NSPoint(
            x: barPanel.frame.origin.x + delta.width,
            y: barPanel.frame.origin.y + delta.height
        )
        let origin = Self.clampedBarOrigin(
            barSize: barPanel.frame.size, cardSize: cardPanel.frame.size,
            cardVisible: cardPanel.isVisible, proposedBarOrigin: proposed, visible: visible
        )
        barPanel.setFrameOrigin(origin)
        cardPanel.setFrameOrigin(NSPoint(
            x: barPanel.frame.midX - cardPanel.frame.width / 2,
            y: barPanel.frame.maxY + 16
        ))
        let barSize = barPanel.frame.size
        let defaultOrigin = NSPoint(
            x: targetScreen.frame.midX - barSize.width / 2,
            y: visible.minY + 14
        )
        hudOffset = NSPoint(x: origin.x - defaultOrigin.x, y: origin.y - defaultOrigin.y)
        onLayout?()
    }

    private func persistOffset() {
        guard let hudOffset else { return }
        UserDefaults.standard.set(Double(hudOffset.x), forKey: Self.offsetXKey)
        UserDefaults.standard.set(Double(hudOffset.y), forKey: Self.offsetYKey)
    }

    /// Track a drag that starts on the bar or card. Clicks stay with SwiftUI;
    /// once the pointer moves past the threshold the pair follows the cursor
    /// and the mouse-up is swallowed so a button does not also fire.
    private func handleHUDDrag(_ event: NSEvent) -> NSEvent? {
        let onHUD = event.window === barPanel || event.window === cardPanel
        switch event.type {
        case .leftMouseDown:
            if onHUD {
                dragStart = NSEvent.mouseLocation
                dragLast = dragStart
                draggingHUD = false
            } else {
                dragStart = nil
                draggingHUD = false
            }
            return event
        case .leftMouseDragged:
            guard dragStart != nil, let last = dragLast else { return event }
            let now = NSEvent.mouseLocation
            if !draggingHUD {
                let start = dragStart ?? now
                if hypot(now.x - start.x, now.y - start.y) < dragThreshold {
                    return event
                }
                draggingHUD = true
            }
            dragHUD(by: NSSize(width: now.x - last.x, height: now.y - last.y))
            dragLast = now
            return nil
        case .leftMouseUp:
            let dragged = draggingHUD
            dragStart = nil
            dragLast = nil
            draggingHUD = false
            if dragged {
                persistOffset()
                return nil
            }
            return event
        default:
            return event
        }
    }

    private static func loadOffset() -> NSPoint? {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: offsetXKey) != nil,
              defaults.object(forKey: offsetYKey) != nil else { return nil }
        return NSPoint(x: defaults.double(forKey: offsetXKey), y: defaults.double(forKey: offsetYKey))
    }

    /// Keep the bar, and the card above it, inside the visible frame.
    static func clampedBarOrigin(
        barSize: NSSize, cardSize: NSSize, cardVisible: Bool,
        proposedBarOrigin: NSPoint, visible: NSRect, margin: CGFloat = 8
    ) -> NSPoint {
        let bar = NSRect(origin: proposedBarOrigin, size: barSize)
        let card = NSRect(
            x: bar.midX - cardSize.width / 2,
            y: bar.maxY + 16,
            width: cardSize.width, height: cardSize.height
        )
        var cluster = cardVisible ? bar.union(card) : bar
        let bounds = visible.insetBy(dx: margin, dy: margin)
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        if cluster.width <= bounds.width {
            if cluster.minX < bounds.minX { dx = bounds.minX - cluster.minX }
            if cluster.maxX + dx > bounds.maxX { dx += bounds.maxX - (cluster.maxX + dx) }
        } else {
            dx = bounds.midX - cluster.midX
        }
        if cluster.height <= bounds.height {
            if cluster.minY < bounds.minY { dy = bounds.minY - cluster.minY }
            if cluster.maxY + dy > bounds.maxY { dy += bounds.maxY - (cluster.maxY + dy) }
        } else {
            dy = bounds.minY - cluster.minY
        }
        cluster.origin.x += dx
        cluster.origin.y += dy
        return NSPoint(x: proposedBarOrigin.x + dx, y: proposedBarOrigin.y + dy)
    }

    func showBar() { barPanel.orderFrontRegardless() }
    func hideBar() { barPanel.orderOut(nil) }
    func showCard() {
        cardPanel.orderFrontRegardless()
        relayout()
    }
    func hideCard() { cardPanel.orderOut(nil) }
    func showPointer() { pointerPanel.orderFrontRegardless() }
    func hidePointer() { pointerPanel.orderOut(nil) }

    /// The screen whose on-screen window belongs to `pid` (CGWindowList needs
    /// no permissions for window bounds/owner).
    private func screenForWindow(of pid: Int32) -> NSScreen? {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for window in info {
            guard let owner = window[kCGWindowOwnerPID as String] as? Int32, owner == pid else { continue }
            guard let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let x = bounds["X"] as? CGFloat, let y = bounds["Y"] as? CGFloat,
                  let w = bounds["Width"] as? CGFloat, let h = bounds["Height"] as? CGFloat else { continue }
            let windowFrame = CGRect(x: x, y: y, width: w, height: h) // top-left origin
            for screen in NSScreen.screens {
                // Convert the window's top-left rect into the screen's
                // bottom-left frame.
                let appKitY = screen.frame.maxY - windowFrame.maxY
                if screen.frame.contains(CGRect(x: windowFrame.minX, y: appKitY, width: windowFrame.width, height: windowFrame.height)) {
                    return screen
                }
            }
        }
        return nil
    }
}

// MARK: - Request field

/// The typed-request field: the one panel that may become key. Opened with
/// the menu item (or a global shortcut); Esc closes it and returns focus to
/// the app that was frontmost; Enter submits.
@MainActor
final class RequestFieldController {
    private let panel: RequestFieldPanel
    private let field: NSTextField
    private var previousFrontmost: NSRunningApplication?
    private var localMonitor: Any?

    /// Submit the typed text.
    var submit: ((String) -> Void)?

    init() {
        field = NSTextField(frame: NSRect(x: 14, y: 12, width: 372, height: 24))
        field.placeholderString = "Type a request…"
        field.font = .systemFont(ofSize: 13)
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none

        let host = NSHostingView(rootView: FieldBackdrop())
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 48)
        field.frame.origin = NSPoint(x: 14, y: 12)
        host.addSubview(field)
        panel = RequestFieldPanel(content: host)

        // Target/action last: assigning `self` as the target escapes it,
        // which needs every stored property initialized first.
        field.target = self
        field.action = #selector(submitPressed)
    }

    func open(above panelController: PanelController) {
        previousFrontmost = NSWorkspace.shared.frontmostApplication
        place(above: panelController)
        // A non-activating panel can become key without activating the app:
        // the field takes key status, Finder stays frontmost.
        panel.orderFrontRegardless()
        panel.makeKey()

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            switch event.keyCode {
            case 53: // Esc: close, return focus.
                self.close()
                return nil
            case 36, 76: // Enter: submit.
                self.submitPressed()
                return nil
            default:
                return event
            }
        }
    }

    func close() {
        panel.orderOut(nil)
        if let monitor = localMonitor {
            NSEvent.removeMonitor(monitor)
            localMonitor = nil
        }
        previousFrontmost?.activate()
        previousFrontmost = nil
    }

    /// Keep the field glued to the bar while the HUD is dragged.
    func follow(above panelController: PanelController) {
        guard panel.isVisible else { return }
        place(above: panelController)
    }

    private func place(above panelController: PanelController) {
        let size = NSSize(width: 400, height: 48)
        let barFrame = panelController.barPanel.frame
        panel.setFrame(NSRect(
            x: barFrame.midX - size.width / 2,
            y: barFrame.maxY + 10,
            width: size.width, height: size.height
        ), display: true)
    }

    @objc private func submitPressed() {
        let text = field.stringValue
        field.stringValue = ""
        close()
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            submit?(text)
        }
    }
}

private struct FieldBackdrop: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(.regularMaterial)
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.separator, lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }
}

// MARK: - Settings

/// Settings window preferences.
@MainActor
final class SettingsController {
    private var window: NSWindow?
    private var host: NSHostingView<SettingsView>?

    var threshold: Double = UserDefaults.standard.object(forKey: "skyfall.confidenceThreshold") as? Double ?? 0.5 {
        didSet { UserDefaults.standard.set(threshold, forKey: "skyfall.confidenceThreshold") }
    }
    var micEnabled: Bool = true
    var speakReplies: Bool = VoiceSettings().speakReplies {
        didSet {
            var settings = VoiceSettings()
            settings.speakReplies = speakReplies
        }
    }
    var confirmAppLaunches = UserDefaults.standard.bool(forKey: "skyfall.confirmAppLaunches") {
        didSet { UserDefaults.standard.set(confirmAppLaunches, forKey: "skyfall.confirmAppLaunches") }
    }
    var confirmRoutineActions = UserDefaults.standard.bool(forKey: "skyfall.confirmRoutineActions") {
        didSet { UserDefaults.standard.set(confirmRoutineActions, forKey: "skyfall.confirmRoutineActions") }
    }
    var policy: ActingPolicy = LiveSettings().policy
    var demoMode = false
    var holdToTalk: Bool = VoiceSettings().holdToTalk {
        didSet {
            var settings = VoiceSettings()
            settings.activation = holdToTalk ? .holdToTalk : .handsFree
        }
    }
    var voiceEngine: VoiceEngineKind = VoiceSettings().engine {
        didSet {
            var settings = VoiceSettings()
            settings.engine = voiceEngine
        }
    }
    var customWordsText: String = (try? String(contentsOf: CustomWords.fileURL(), encoding: .utf8)) ?? ""
    var lastActionMs: Double?
    var medianActionMs: Double?
    var onThresholdChange: ((Double) -> Void)?
    var onMicToggle: ((Bool) -> Void)?
    var onConfirmationPreferencesChange: ((Bool, Bool) -> Void)?
    var onPolicyChange: ((ActingPolicy) -> Void)?
    var onCheckForUpdates: (() -> Void)?
    var onHoldToTalkChange: ((Bool) -> Void)?
    var onVoiceEngineChange: ((VoiceEngineKind) -> Void)?
    var onCustomWordsChange: ((String) -> Void)?
    /// Round 9: onboarding re-run and model removal (nil when the app
    /// launched without onboarding, e.g. demo/focus-test).
    var onRerunOnboarding: (() -> Void)?
    var onRemoveModels: (() -> String)?
    var removalMessage: String?

    /// The window a one-time explanation sheet attaches to.
    var sheetWindow: NSWindow? {
        window
    }

    func refresh() {
        host?.rootView = makeView()
    }

    func show() {
        if let window {
            host?.rootView = makeView()
            WindowPresence.track(window)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let host = NSHostingView(rootView: makeView())
        self.host = host
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 740),
            styleMask: [.titled, .closable],
            backing: .buffered, defer: true
        )
        window.title = "Skyfall Settings"
        window.contentView = host
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window
        WindowPresence.track(window)
        window.makeKeyAndOrderFront(nil)
    }

    private func makeView() -> SettingsView {
        let view = SettingsView(
            threshold: Binding(get: { self.threshold }, set: {
                self.threshold = $0
                self.onThresholdChange?($0)
            }),
            micEnabled: Binding(get: { self.micEnabled }, set: {
                self.micEnabled = $0
                self.onMicToggle?($0)
                self.refresh()
            }),
            speakReplies: Binding(get: { self.speakReplies }, set: {
                self.speakReplies = $0
                // The controller is a plain class: without an explicit
                // refresh the switch would not repaint and would snap back.
                self.refresh()
            }),
            confirmAppLaunches: Binding(get: { self.confirmAppLaunches }, set: {
                self.confirmAppLaunches = $0
                self.onConfirmationPreferencesChange?($0, self.confirmRoutineActions)
                self.refresh()
            }),
            confirmRoutineActions: Binding(get: { self.confirmRoutineActions }, set: {
                self.confirmRoutineActions = $0
                self.onConfirmationPreferencesChange?(self.confirmAppLaunches, $0)
                self.refresh()
            }),
            policy: Binding(get: { self.policy }, set: { self.onPolicyChange?($0) }),
            allowedApps: LiveSettings().allowedApps,
            onRemoveAllowedApp: { [weak self] bundleId in
                LiveSettings().removeAllowedApp(bundleId: bundleId)
                self?.refresh()
            },
            checksForUpdates: Binding(get: { UpdateModel.checksAutomatically }, set: {
                UpdateModel.checksAutomatically = $0
                self.refresh()
            }),
            onCheckForUpdates: { [weak self] in self?.onCheckForUpdates?() },
            holdToTalk: Binding(get: { self.holdToTalk }, set: {
                self.holdToTalk = $0
                self.onHoldToTalkChange?($0)
                self.refresh()
            }),
            voiceEngine: Binding(get: { self.voiceEngine }, set: {
                self.voiceEngine = $0
                self.onVoiceEngineChange?($0)
                self.refresh()
            }),
            customWordsText: Binding(get: { self.customWordsText }, set: {
                self.customWordsText = $0
                self.onCustomWordsChange?($0)
            }),
            lastActionMs: lastActionMs,
            medianActionMs: medianActionMs,
            demoMode: demoMode,
            removalMessage: Binding(get: { self.removalMessage }, set: {
                self.removalMessage = $0
            }),
            onRerunOnboarding: { [weak self] in self?.onRerunOnboarding?() },
            onRemoveModels: { [weak self] in
                guard let self else { return nil }
                let message = self.onRemoveModels?()
                self.removalMessage = message
                return message
            }
        )
        return view
    }
}

private struct DemoAppEntry: Identifiable {
    let name: String
    let bundleId: String
    var id: String { bundleId }
    var icon: NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}

private struct SettingsView: View {
    @Binding var threshold: Double
    @Binding var micEnabled: Bool
    @Binding var speakReplies: Bool
    @Binding var confirmAppLaunches: Bool
    @Binding var confirmRoutineActions: Bool
    @Binding var policy: ActingPolicy
    let allowedApps: [String: String]
    let onRemoveAllowedApp: (String) -> Void
    @Binding var checksForUpdates: Bool
    let onCheckForUpdates: () -> Void
    @Binding var holdToTalk: Bool
    @Binding var voiceEngine: VoiceEngineKind
    @Binding var customWordsText: String
    let lastActionMs: Double?
    let medianActionMs: Double?
    let demoMode: Bool
    private let demoApps = [
        DemoAppEntry(name: "Finder", bundleId: "com.apple.finder"),
        DemoAppEntry(name: "Safari", bundleId: "com.apple.Safari"),
        DemoAppEntry(name: "Mail", bundleId: "com.apple.mail"),
        DemoAppEntry(name: "Calendar", bundleId: "com.apple.iCal"),
        DemoAppEntry(name: "Music", bundleId: "com.apple.Music"),
        DemoAppEntry(name: "Maps", bundleId: "com.apple.Maps"),
        DemoAppEntry(name: "Notes", bundleId: "com.apple.Notes"),
        DemoAppEntry(name: "Photos", bundleId: "com.apple.Photos"),
    ]
    @Binding var removalMessage: String?
    let onRerunOnboarding: () -> Void
    let onRemoveModels: () -> String?

    @State private var advancedThreshold = false

    private var preset: String {
        if threshold >= 0.65 { return "Cautious" }
        if threshold <= 0.35 { return "Faster" }
        return "Balanced"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if demoMode {
                    sectionTitle("Demo")
                    Text("Sample apps Skyfall can open and control while you try it out.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 4), spacing: 16) {
                        ForEach(demoApps) { app in
                            VStack(spacing: 6) {
                                if let icon = app.icon {
                                    Image(nsImage: icon)
                                        .resizable()
                                        .frame(width: 44, height: 44)
                                }
                                Text(app.name)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    Divider()
                }
                sectionTitle("Behavior")
                Text("Choose how readily Skyfall accepts a model suggestion.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    presetButton("Cautious", value: 0.7, detail: "More fallbacks")
                    presetButton("Balanced", value: 0.5, detail: "Recommended")
                    presetButton("Faster", value: 0.3, detail: "Fewer fallbacks")
                }
                DisclosureGroup("Advanced confidence setting", isExpanded: $advancedThreshold) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Slider(value: $threshold, in: 0.3...0.95, step: 0.05)
                            Text(String(format: "%.2f", threshold))
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 42, alignment: .trailing)
                        }
                        Text("Higher values make Skyfall ask or fall back more often.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 6)
                }
                .font(.callout)

                Divider()
                sectionTitle("When Skyfall finds an action")
                Picker("When Skyfall finds an action", selection: $policy) {
                    ForEach(ActingPolicy.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                if policy == .neverAsk {
                    Label(
                        "Skyfall sends, deletes and buys without asking, also when it misheard you or picked the wrong button.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(.red)
                }
                Label(
                    "Move the mouse or press a key to pause Skyfall. ⇧⌘Esc stops it.",
                    systemImage: "hand.raised"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                if policy == .ask, !allowedApps.isEmpty {
                    Text("Always allowed")
                        .font(.callout)
                    ForEach(allowedApps.sorted { $0.value < $1.value }, id: \.key) { bundleId, name in
                        HStack {
                            Text(name)
                            Spacer()
                            Button("Remove") { onRemoveAllowedApp(bundleId) }
                                .controlSize(.small)
                                .accessibilityLabel("Stop allowing \(name)")
                        }
                    }
                }

                Divider()
                sectionTitle("Confirm before")
                Group {
                    Toggle("Also ask before opening or switching apps", isOn: $confirmAppLaunches)
                    Toggle("Also ask before routine clicks, typing, and scrolling", isOn: $confirmRoutineActions)
                }
                .disabled(policy == .neverAsk)
                Label(policy == .neverAsk ? "Off, because Skyfall is set to never ask." : "Potentially irreversible actions always require confirmation, including deleting, sending, buying, or publishing. So do changing a default, giving a permission, or installing something you did not ask for.", systemImage: policy == .neverAsk ? "lock.open" : "lock.shield")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Divider()
                sectionTitle("Voice")
                Toggle("Voice input", isOn: $micEnabled)
                Toggle("Speak replies", isOn: $speakReplies)
                Text("Skyfall reads its answers out loud with the system voice.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("Speech engine", selection: $voiceEngine) {
                    ForEach(VoiceEngineKind.allCases, id: \.self) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                .pickerStyle(.menu)
                Text(voiceEngine.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Hold ⌥Space to talk", isOn: $holdToTalk)
                Text("Hands-free listening stays on unless this is enabled. Hold Option-Space while you speak.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Speech corrections")
                    .font(.callout)
                TextEditor(text: $customWordsText)
                    .font(.system(.caption, design: .monospaced))
                    .frame(minHeight: 64, maxHeight: 88)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator, lineWidth: 1))
                Text("One correction per line, as misheard = replacement. Stored on this Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Divider()
                DisclosureGroup("Performance") {
                    if let lastActionMs, let medianActionMs {
                        HStack {
                            metric("Last response", milliseconds: lastActionMs)
                            Spacer()
                            metric("Recent median", milliseconds: medianActionMs)
                        }
                        Text("Measured from request start to proposed action. Recent median uses up to 10 requests this session.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Response times will appear after Skyfall handles a request.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Divider()
                sectionTitle("Models")
                HStack(spacing: 10) {
                    Button("Manage downloads…") { onRerunOnboarding() }
                    Button("Remove downloaded models…") { _ = onRemoveModels() }
                }
                if let removalMessage {
                    Text(removalMessage).font(.caption).foregroundStyle(.secondary)
                }

                Divider()
                sectionTitle("Updates")
                Toggle("Check for updates automatically", isOn: $checksForUpdates)
                Text("When it starts and once a day, Skyfall asks GitHub for a newer version. It installs one only when you say so.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Button("Check Now") { onCheckForUpdates() }
                    if let version = UpdateModel.installedVersion {
                        Text("Version \(version)").font(.caption).foregroundStyle(.secondary)
                    }
                }

                Divider()
                sectionTitle("Shortcuts")
                shortcutRow("Type a request…", "Menu: Type a request…")
                shortcutRow("Hold to talk", "⌥Space")
                shortcutRow("Cancel request", "Esc Esc (twice within 600 ms)")
                shortcutRow("Global stop", "⇧⌘Esc · Esc while acting")
                shortcutRow("History", "Menu: History…")
            }
            .padding(20)
        }
        .frame(width: 500, height: 740)
    }

    private func presetButton(_ title: String, value: Double, detail: String) -> some View {
        Button {
            threshold = value
        } label: {
            VStack(spacing: 4) {
                Text(title).font(.callout.weight(.medium))
                Text(detail).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(preset == title ? Color.accentColor.opacity(0.14) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(preset == title ? Color.accentColor : Color.secondary.opacity(0.25)))
        }
        .buttonStyle(.plain)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.headline)
    }

    private func metric(_ title: String, milliseconds: Double) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(milliseconds >= 1_000
                 ? String(format: "%.1f s", milliseconds / 1_000)
                 : String(format: "%.0f ms", milliseconds))
                .font(.title3.monospacedDigit().weight(.medium))
        }
    }

    private func shortcutRow(_ action: String, _ keys: String) -> some View {
        HStack {
            Text(action).font(.callout)
            Spacer()
            Text(keys).font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Focus test

/// `--focus-test`: launch with --demo, make Finder frontmost, show and update
/// the bar and card, click stop through the app's test hook; assert the
/// frontmost app never became Skyfall and both panels report
/// sharingType == .none.
/// Holds the frontmost-polling task so it can be cancelled at the end.
private final class PollingObservation {
    let task: Task<Void, Never>
    init(_ task: Task<Void, Never>) { self.task = task }
}

@MainActor
final class FocusTest {
    private let delegate: AppDelegate
    private var observations: [PollingObservation] = []
    private var failures: [String] = []

    init(delegate: AppDelegate) {
        self.delegate = delegate
    }

    func run() async {
        // Frontmost must be Finder before we start.
        let finder = NSWorkspace.shared.runningApplications.first {
            $0.bundleIdentifier == "com.apple.finder"
        }
        finder?.activate()
        try? await Task.sleep(nanoseconds: 800_000_000)
        checkFrontmost(phase: "before show", expect: finder?.localizedName ?? "Finder")
        delegate.resetHUDPositionForTest()

        // Poll the frontmost app for the whole run (NSWorkspace.frontmost-
        // Application is computed, not KVO-compliant).
        let polling = Task { [weak self] in
            while !Task.isCancelled {
                self?.noteFrontmost()
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        observations.append(PollingObservation(polling))

        // Show and update the panels (the demo timeline drives updates).
        delegate.testShowPanels()
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        checkFrontmost(phase: "after show + 2.5 s", expect: finder?.localizedName ?? "Finder")

        // Click stop through the test hook.
        delegate.testClickStop()
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        checkFrontmost(phase: "after stop click", expect: finder?.localizedName ?? "Finder")
        polling.cancel()

        // sharingType assertions.
        let panels = delegate.panelSharingTypes()
        for (name, sharing) in panels {
            print("  \(name): sharingType = \(sharing)")
            if sharing != .none { failures.append("\(name) sharingType is \(sharing), not .none") }
        }

        // Positioning: the bar centred above the Dock on the target screen,
        // the card centred above the bar.
        let (screen, bar, card, barVisible, cardVisible) = delegate.panelGeometry()
        let visible = screen.visibleFrame
        print("  screen: \(screen.frame) visible: \(visible)")
        print("  bar: \(bar) visible=\(barVisible)  card: \(card) visible=\(cardVisible)")
        if !barVisible { failures.append("bar panel is not visible") }
        if !cardVisible { failures.append("card panel is not visible") }
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 1.5 }
        if !near(bar.midX, screen.frame.midX) {
            failures.append("bar midX \(bar.midX) is not the screen midX \(screen.frame.midX)")
        }
        if !near(bar.minY, visible.minY + 14) {
            failures.append("bar minY \(bar.minY) is not above the Dock (\(visible.minY + 14))")
        }
        if !near(card.midX, bar.midX) {
            failures.append("card midX \(card.midX) is not centred over the bar (\(bar.midX))")
        }
        if !near(card.minY, bar.maxY + 16) {
            failures.append("card minY \(card.minY) is not above the bar (\(bar.maxY + 16))")
        }

        report()
    }

    private var frontmostChanges: [String] = []

    private func noteFrontmost() {
        let name = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        if name == frontmostChanges.last { return }
        frontmostChanges.append(name)
        if name == "SkyfallApp" {
            failures.append("frontmost became Skyfall (\(frontmostChanges.suffix(3)))")
        }
    }

    private func checkFrontmost(phase: String, expect: String) {
        let name = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        print("  \(phase): frontmost = \(name)")
        if name != expect {
            failures.append("\(phase): frontmost is \(name), expected \(expect)")
        }
    }

    private func report() {
        print("focus test:")
        print("  frontmost observations: \(frontmostChanges)")
        if failures.isEmpty {
            print("  PASS")
            exit(0)
        } else {
            for failure in failures { print("  FAIL: \(failure)") }
            exit(1)
        }
    }
}

// MARK: - Spoken replies

/// Speaks the agent's answers out loud with the system voice. Opt-in via
/// Settings → Voice → "Speak replies"; the app speaks only when the setting
/// is on, and a new answer interrupts the previous one.
@MainActor
final class ReplySpeaker {
    private let synthesizer = AVSpeechSynthesizer()

    func speak(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.95
        synthesizer.speak(utterance)
    }
}

// MARK: - Delegate

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let demo: Bool
    private let voiceHealth = VoiceHealth()
    private let replySpeaker = ReplySpeaker()
    private let focusTest: Bool
    private let logEvents: Bool
    /// Debug-only (live capture for the design review): leaves the panels'
    /// sharingType at its default so `screencapture` sees them, and forces
    /// Dark Mode with `--dark`.
    private let allowCapture: Bool
    private let darkAppearance: Bool
    private let lightAppearance: Bool
    /// Prints the panel frames once, for the capture region.
    private var captureFrameLogged = false
    /// `--request "text"`: submit once after launch and exit on responseDone
    /// (the headless real-session run, under memguard).
    private let requestText: String?
    private var requestSent = false
    /// `--onboarding-autopilot`: the scripted fresh-user onboarding run
    /// (debug-only; the gate ran in main.swift).
    private let autopilot: Bool

    private var store = SnapshotStore()
    private var panels: PanelController
    private var field = RequestFieldController()
    private var settings = SettingsController()
    private var history = HistoryController()
    private var liveSettings = LiveSettings()
    private let updates = UpdateController(model: .gitHub())
    private var updateMenuItem: NSMenuItem?
    private var focusTestRunner: FocusTest?
    /// Round 9: first-run onboarding (live launches only).
    private var onboarding: OnboardingController?

    // Session plumbing.
    private var session: SkyfallSession?
    private var driver: (any SessionDriver)?
    private var eventTask: Task<Void, Never>?
    private var tickTimer: Timer?
    private var subscriptions: [AnyCancellable] = []

    // Global Esc-Esc-Esc... (double tap within 600 ms) cancel monitor,
    // Esc while acting, and the global stop hotkey.
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var lastEsc: Date?

    init(
        demo: Bool, focusTest: Bool, logEvents: Bool = false, requestText: String? = nil,
        allowCapture: Bool = false, darkAppearance: Bool = false, lightAppearance: Bool = false,
        autopilot: Bool = false
    ) {
        self.demo = demo
        self.focusTest = focusTest
        self.logEvents = logEvents
        self.requestText = requestText
        self.allowCapture = allowCapture
        self.darkAppearance = darkAppearance
        self.lightAppearance = lightAppearance
        self.autopilot = autopilot
        self.panels = PanelController(allowCapture: allowCapture)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        PanelController.stopRequested = { [weak self] in self?.stopRequest() }
        PanelController.revealRequested = { [weak self] in self?.revealTarget() }
        PanelController.confirmRequested = { [weak self] in self?.confirmAction() }
        HardwareConfirmNSView.clicked = { [weak self] in
            (self?.driver as? RealSession)?.reportConfirmingClick($0)
        }
        PanelController.permissionAnswered = { [weak self] in self?.answerPermission($0) }
        PanelController.answerRequested = { [weak self] in self?.answerQuestion(yes: $0) }
        PanelController.cancelRequested = { [weak self] in self?.session?.cancelCurrentRequest() }
        PanelController.resumeRequested = { [weak self] in self?.resumeAction() }
        PanelController.undoRequested = { [weak self] in self?.undoAction() }
        PanelController.resetPositionRequested = { [weak self] in self?.panels.resetHUDPosition() }
        PanelController.toggleMicRequested = { [weak self] in self?.toggleMute() }
        panels.onLayout = { [weak self] in
            guard let self else { return }
            self.field.follow(above: self.panels)
            self.updateMenuState(snapshot: self.store.snapshot)
        }

        field.submit = { [weak self] text in self?.submitRequest(text) }
        settings.onThresholdChange = { [weak self] value in
            if let real = self?.driver as? RealSession { real.threshold = value }
        }
        settings.onMicToggle = { [weak self] value in self?.setMicEnabled(value) }
        settings.onConfirmationPreferencesChange = { [weak self] confirmApps, confirmRoutine in
            guard let real = self?.driver as? RealSession else { return }
            real.confirmAppLaunches = confirmApps
            real.confirmRoutineActions = confirmRoutine
        }
        settings.policy = liveSettings.policy
        settings.onPolicyChange = { [weak self] policy in
            self?.requestPolicyChange(policy)
        }
        settings.onCheckForUpdates = { [weak self] in self?.checkForUpdates() }
        settings.onHoldToTalkChange = { [weak self] enabled in
            (self?.driver as? RealSession)?.setVoiceActivation(enabled ? .holdToTalk : .handsFree)
        }
        settings.onVoiceEngineChange = { [weak self] _ in
            guard let self, !self.demo else { return }
            self.startSession(demo: false)
        }
        settings.onCustomWordsChange = { text in
            try? CustomWords.save(CustomWords.parse(text))
        }

        installGlobalMonitor()
        // --focus-test is --demo plus assertions (the mock timeline).
        if demo && !focusTest {
            // Demo mode shows sample app icons in the settings view instead
            // of the scripted timeline.
            settings.demoMode = true
            settings.show()
        } else {
            startSession(demo: demo || focusTest)
        }
        // Onboarding first: the status menu offers "Run onboarding again…"
        // and "Manage downloads…" only when the controller exists.
        installOnboarding()
        installMenuBar()
        installUpdates()

        // --onboarding-autopilot: walk the onboarding steps without a user
        // and exit at the Permissions step.
        if autopilot {
            guard let onboarding else {
                FileHandle.standardError.write(Data("[autopilot] no onboarding controller\n".utf8))
                exit(1)
            }
            Task { @MainActor in await OnboardingAutopilot.run(controller: onboarding) }
        }

        // --request: submit the text once the session is up, then exit on
        // responseDone (a 4-minute watchdog keeps a hung model from hanging
        // the run).
        if let requestText, !demo {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard let self else { return }
                self.requestSent = true
                (self.driver as? RealSession)?.submitRequest(requestText)
            }
            Task {
                try? await Task.sleep(nanoseconds: 240_000_000_000)
                exit(1)
            }
        }

        if darkAppearance {
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        if lightAppearance {
            NSApp.appearance = NSAppearance(named: .aqua)
        }

        // startSession owns the event task (fold into the store, log, exit
        // on responseDone); the sink below re-renders the panels on change.
        store.$snapshot
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snapshot in self?.renderPanels(snapshot: snapshot) }
            .store(in: &subscriptions)

        panels.showBar()

        if focusTest {
            let runner = FocusTest(delegate: self)
            focusTestRunner = runner
            Task { await runner.run() }
        }
    }

    // MARK: Session

    private func startSession(demo: Bool) {
        eventTask?.cancel()
        let newDriver: any SessionDriver
        if demo {
            let demoSession = DemoSession()
            demoSession.looping = !focusTest // design review loops the timeline
            newDriver = demoSession
        } else {
            let real = RealSession(
                micEnabled: settings.micEnabled,
                modelsRoot: SkyfallCore.modelRoot(),
                voiceEngine: settings.voiceEngine
            )
            real.threshold = settings.threshold
            // Decide while the user is still finishing the sentence.
            real.speculativeDecide = true
            real.confirmAppLaunches = settings.confirmAppLaunches
            real.confirmRoutineActions = settings.confirmRoutineActions
            real.setVoiceActivation(settings.holdToTalk ? .holdToTalk : .handsFree)
            // Click ripples: the live loop calls this off the main actor.
            real.clickFeedback = { [weak self] point in
                Task { @MainActor in
                    self?.panels.ripple(at: point)
                }
            }
            newDriver = real
        }
        let newSession = SkyfallSession(driver: newDriver)
        session = newSession
        driver = newDriver
        var initialSnapshot = SessionSnapshot()
        // The scripted demo simulates a live microphone so the waveform moves;
        // the real session starts muted until the voice engine reports in.
        if demo { initialSnapshot.micEnabled = true }
        initialSnapshot.policy = liveSettings.policy
        store.snapshot = initialSnapshot
        voiceHealth.reset()
        let checkVoice = !demo
        eventTask = Task { [weak self] in
            for await event in newSession.events {
                self?.store.snapshot.apply(event)
                // The session may refuse "all apps" and go back to asking.
                if case .actingPolicy(let policy) = event, let self, !demo {
                    self.settings.policy = policy
                    self.settings.refresh()
                }
                if VoiceSettings().speakReplies {
                    self?.speakEvent(event)
                }
                if checkVoice, let self {
                    // Missing voice models / a silent microphone: say so on
                    // the bar, with the fix.
                    self.voiceHealth.process(
                        event, snapshot: &self.store.snapshot,
                        modelsRoot: SkyfallCore.modelRoot(),
                        engine: self.settings.voiceEngine
                    )
                }
                if self?.logEvents == true {
                    // stderr: unbuffered, so the log keeps its order even
                    // when the run exits through a pipe.
                    FileHandle.standardError.write(
                        Data("[\(Int(Date().timeIntervalSince1970))] [event] \(event)\n".utf8)
                    )
                }
                if case .responseDone(let status) = event {
                    // The onboarding Try-it step watches the first response
                    // while it is open.
                    self?.onboarding?.noteResponseDone()
                    if self?.requestSent == true {
                        print("[request] done: \(status)")
                        // A model still loaded at exit races its own teardown.
                        await (self?.driver as? RealSession)?.finishWarming()
                        exit(status == .failed ? 1 : 0)
                    }
                }
            }
        }
        Task { await newSession.start() }
    }

    /// Spoken replies: conversational proposals (answers, questions,
    /// decline reasons) are spoken as they arrive, and a completed action
    /// request gets a short spoken confirmation so enabling the setting is
    /// audible for action requests too.
    private func speakEvent(_ event: SessionEvent) {
        switch event {
        case .proposedAction(let proposed):
            switch proposed.kind {
            case .answer:
                if let text = proposed.text { replySpeaker.speak(text) }
            case .ask:
                if let question = proposed.question { replySpeaker.speak(question) }
            case .decline:
                if let reason = proposed.text { replySpeaker.speak(reason) }
            default:
                break
            }
        case .permissionRequest(let app):
            replySpeaker.speak(app.question)
        case .responseDone(let status):
            guard status == .completed, !store.snapshot.shownOnly,
                  let action = store.snapshot.proposedAction,
                  !Self.isConversational(action.kind)
            else { return }
            replySpeaker.speak("Done — \(Self.actionConfirmation(for: action))")
        default:
            break
        }
    }

    private static func isConversational(_ kind: ActionKind) -> Bool {
        kind == .answer || kind == .ask || kind == .decline
    }

    /// A short spoken summary of a performed action. Never reads typed
    /// text or URLs aloud — those can be secrets.
    private static func actionConfirmation(for action: ProposedAction) -> String {
        switch action.kind {
        case .click: return "clicked \(action.label ?? "the item")"
        case .type: return "typed into the field"
        case .scroll: return "scrolled \(action.direction?.rawValue ?? "down")"
        case .key: return "pressed \(action.keys ?? "the keys")"
        case .open: return "opened \(action.app ?? action.label ?? "the app")"
        case .openURL: return "opened the link"
        case .point: return "pointed at \(action.label ?? "it")"
        case .highlight: return "highlighted the text"
        default: return "done"
        }
    }

    private func submitRequest(_ text: String) {
        if let real = driver as? RealSession {
            real.submitRequest(text)
        }
    }

    private func stopRequest() {
        session?.globalStop()
    }

    private func confirmAction() {
        _ = session?.confirmPendingRequest()
    }

    private func answerPermission(_ answer: PermissionAnswer) {
        _ = session?.answerPermission(answer)
        settings.refresh()
    }

    private func answerQuestion(yes: Bool) {
        session?.answerQuestion(yes: yes)
    }

    private func resumeAction() {
        session?.resumeLiveRequest()
    }

    private func undoAction() {
        _ = session?.undoLastAction()
    }

    private func revealTarget() {
        guard let pid = store.snapshot.target?.pid, pid != ownPid else { return }
        guard let app = NSRunningApplication(processIdentifier: pid) else { return }
        // The one time Skyfall changes focus - on the user's click.
        app.activate()
    }

    private var ownPid: Int32 { ProcessInfo.processInfo.processIdentifier }

    // MARK: Panels

    private func renderPanels(snapshot: SessionSnapshot) {
        let bar = SkyfallBarView(
            snapshot: snapshot,
            onReveal: { [weak self] in self?.revealTarget() },
            onResume: { [weak self] in self?.resumeAction() },
            onUndo: { [weak self] in self?.undoAction() },
            onResetPosition: { [weak self] in self?.panels.resetHUDPosition() },
            onToggleMic: { [weak self] in self?.toggleMute() }
        )
        let card = SkyfallCardView(
            snapshot: snapshot,
            confirm: { [weak self] in self?.confirmAction() },
            permit: { [weak self] in self?.answerPermission($0) },
            answer: { [weak self] in self?.answerQuestion(yes: $0) },
            cancel: { [weak self] in self?.session?.cancelCurrentRequest() },
            undo: { [weak self] in self?.undoAction() },
            onStop: { [weak self] in self?.stopRequest() }
        )
        let pointer: PointerPreviewView?
        if snapshot.isActive(), let action = snapshot.proposedAction {
            pointer = PointerPreviewView(action: action)
        } else {
            pointer = nil
        }
        let hasPointer = pointer != nil
        panels.update(
            bar: bar, card: card, pointer: pointer,
            targetPid: snapshot.target?.pid ?? 0, hasPointer: hasPointer
        )
        if snapshot.isActive() || snapshot.state == .listening || snapshot.policy.actsEverywhere {
            panels.showBar()
        }
        if snapshot.isActive() {
            panels.showCard()
            if hasPointer {
                panels.showPointer()
                // The proposal is on screen: the session records the preview
                // handoff and seals the utterance timeline (round 10).
                if let real = driver as? RealSession {
                    real.notePreviewRendered()
                }
            } else {
                panels.hidePointer()
            }
            startTick()
        } else {
            panels.hideCard()
            panels.hidePointer()
            stopTick()
        }
        // Menu state follows the snapshot.
        updateMenuState(snapshot: snapshot)

        // After the update, so the frames are the laid-out ones. stderr:
        // unbuffered, so the capture script can read them live.
        if allowCapture, !captureFrameLogged, snapshot.isActive(), !snapshot.steps.isEmpty {
            captureFrameLogged = true
            FileHandle.standardError.write(
                Data("[capture] bar=\(panels.barPanel.frame) card=\(panels.cardPanel.frame)\n".utf8)
            )
        }
    }

    private func startTick() {
        guard tickTimer == nil else { return }
        tickTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                // Re-render so the elapsed timer advances.
                self?.renderPanels(snapshot: self?.store.snapshot ?? SessionSnapshot())
            }
        }
    }

    private func stopTick() {
        tickTimer?.invalidate()
        tickTimer = nil
    }

    // MARK: Focus-test hooks

    func testShowPanels() {
        panels.showBar()
        panels.showCard()
        renderPanels(snapshot: store.snapshot)
    }

    func resetHUDPositionForTest() {
        panels.resetHUDPosition()
    }

    func testClickStop() {
        stopRequest()
    }

    func panelSharingTypes() -> [(String, NSWindow.SharingType)] {
        [
            ("bar", panels.barPanel.sharingType),
            ("card", panels.cardPanel.sharingType),
            ("pointer", panels.pointerPanel.sharingType),
            ("requestField", panels.fieldPanel.sharingType),
        ]
    }

    func panelGeometry() -> (screen: NSScreen, bar: CGRect, card: CGRect, barVisible: Bool, cardVisible: Bool) {
        (
            panels.targetScreen, panels.barPanel.frame, panels.cardPanel.frame,
            panels.barPanel.isVisible, panels.cardPanel.isVisible
        )
    }

    // MARK: Global Esc double-tap

    private func installGlobalMonitor() {
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handleHoldToTalk(event)
                guard event.type == .keyDown, event.keyCode == 53 else { return } // Esc
                self?.handleEscapeKey(modifiers: event.modifierFlags)
            }
        }
        // Local monitor for when one of Skyfall's own windows is key (settings,
        // typed-request field, history).
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            let consumed = MainActor.assumeIsolated { () -> Bool in
                self?.handleHoldToTalk(event)
                guard event.type == .keyDown, event.keyCode == 53 else { return false }
                return self?.handleEscapeKey(modifiers: event.modifierFlags) ?? false
            }
            return consumed ? nil : event
        }
    }

    private func handleHoldToTalk(_ event: NSEvent) {
        guard settings.holdToTalk, let real = driver as? RealSession else { return }
        let option = event.modifierFlags.contains(.option)
        if event.type == .flagsChanged, !option {
            real.setHoldToTalkPressed(false)
            return
        }
        guard event.keyCode == 49 else { return } // Space
        if event.type == .keyDown, option {
            real.setHoldToTalkPressed(true)
        } else if event.type == .keyUp {
            real.setHoldToTalkPressed(false)
        }
    }

    /// Global stop hotkey (⇧⌘Esc), Esc during a request that may act,
    /// and double-Esc when Skyfall only shows.
    @discardableResult
    private func handleEscapeKey(modifiers: NSEvent.ModifierFlags) -> Bool {
        let hotkey = modifiers.contains(.command) && modifiers.contains(.shift)
        if hotkey {
            stopRequest()
            return true
        }
        if store.snapshot.policy != .showOnly && store.snapshot.isActive() {
            stopRequest()
            return true
        }
        let now = Date()
        if let last = lastEsc, now.timeIntervalSince(last) < 0.6 {
            lastEsc = nil
            stopRequest()
        } else {
            lastEsc = now
        }
        return false
    }

    // MARK: Menu bar extra

    private var statusItem: NSStatusItem?

    private func installMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "sparkle", accessibilityDescription: "Skyfall")
        let menu = NSMenu()
        menu.addItem(withTitle: "Show/Hide bar", action: #selector(toggleBar), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Reset HUD position", action: #selector(resetHUDPosition), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Mute microphone", action: #selector(toggleMute), keyEquivalent: "").target = self
        menu.addItem(.separator())
        let policyMenu = NSMenu()
        for policy in ActingPolicy.allCases {
            let choice = policyMenu.addItem(
                withTitle: policy.title, action: #selector(choosePolicy(_:)), keyEquivalent: ""
            )
            choice.target = self
            choice.representedObject = policy.rawValue
        }
        menu.addItem(withTitle: Self.policyMenuTitle, action: nil, keyEquivalent: "").submenu = policyMenu
        menu.addItem(withTitle: "Stop", action: #selector(menuStop), keyEquivalent: "").target = self
        menu.addItem(withTitle: "History…", action: #selector(showActionLog), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Type a request…", action: #selector(openRequestField), keyEquivalent: "").target = self
        if onboarding != nil {
            menu.addItem(withTitle: "Manage downloads…", action: #selector(manageDownloads), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Run onboarding again…", action: #selector(rerunOnboarding), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        let settingsItem = menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        let updateItem = menu.addItem(withTitle: "", action: #selector(checkForUpdates), keyEquivalent: "")
        updateItem.target = self
        updateMenuItem = updateItem
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
    }

    private func updateMenuState(snapshot: SessionSnapshot) {
        guard let menu = statusItem?.menu else { return }
        if let mute = menu.item(withTitle: "Mute microphone")
            ?? menu.items.first(where: { $0.title.hasPrefix("Mute") || $0.title.hasPrefix("Unmute") }) {
            mute.title = snapshot.micEnabled ? "Mute microphone" : "Unmute microphone"
            mute.state = snapshot.micEnabled ? .off : .on
        }
        for choice in menu.item(withTitle: Self.policyMenuTitle)?.submenu?.items ?? [] {
            choice.state = choice.representedObject as? String == snapshot.policy.rawValue ? .on : .off
        }
        if let stopItem = menu.items.first(where: { $0.title == "Stop" }) {
            stopItem.isEnabled = snapshot.request != nil || snapshot.paused
        }
        if let resetItem = menu.items.first(where: { $0.title == "Reset HUD position" }) {
            resetItem.isEnabled = panels.hasCustomHUDPosition
        }
    }

    @objc private func toggleBar() {
        if panels.barPanel.isVisible { panels.hideBar() } else { panels.showBar() }
    }

    @objc private func resetHUDPosition() {
        panels.resetHUDPosition()
        updateMenuState(snapshot: store.snapshot)
    }

    @objc func toggleMute() {
        setMicEnabled(!store.snapshot.micEnabled)
    }

    // MARK: Updates

    private func installUpdates() {
        let model = updates.model
        model.beforeInstall = { [weak self] in
            // Nothing may be clicked, typed or heard while the app is replaced.
            self?.session?.globalStop()
            self?.session?.setMicEnabled(false)
        }
        model.installFailed = { [weak self] in
            guard let self, self.settings.micEnabled else { return }
            self.session?.setMicEnabled(true)
        }
        model.$available
            .receive(on: DispatchQueue.main)
            .sink { [weak self] version in
                self?.updateMenuItem?.title = version.map { "Update to \($0)…" } ?? "Check for Updates…"
            }
            .store(in: &subscriptions)
        guard !demo, !focusTest, !autopilot, requestText == nil else { return }
        // A regular app has a window open: setup or Settings.
        updates.startAutomaticChecks { [weak self] in
            self?.store.snapshot.request == nil && NSApp.activationPolicy() != .regular
        }
    }

    @objc private func checkForUpdates() {
        updates.checkNow()
    }

    // MARK: Acting policy

    private static let policyMenuTitle = "When Skyfall finds an action"

    private func requestPolicyChange(_ policy: ActingPolicy) {
        let current = store.snapshot.policy
        // Turning every confirmation off is explained each time.
        guard policy != current,
              policy == .neverAsk || (policy == .always && !liveSettings.explanationSeen)
        else {
            applyPolicy(policy)
            return
        }
        openSettings()
        let alert = NSAlert()
        if policy == .neverAsk {
            alert.messageText = "Turn off every confirmation?"
            alert.informativeText = """
            Skyfall will send, delete, buy and close things in any app without asking first. If it mishears you or picks the wrong button, you may not be able to undo it.

            Move the mouse or press a key to pause it. ⇧⌘Esc stops it.
            """
            // Return must not agree to this: Cancel comes first.
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Never Ask").hasDestructiveAction = true
        } else {
            alert.messageText = "Let Skyfall act in all apps?"
            alert.informativeText = """
            It will click and type without asking about each app. It still asks before sending, deleting or buying.

            Move the mouse or press a key to pause it. ⇧⌘Esc stops it.
            """
            alert.addButton(withTitle: "Allow in All Apps")
            alert.addButton(withTitle: "Cancel")
        }
        let agreed: NSApplication.ModalResponse =
            policy == .neverAsk ? .alertSecondButtonReturn : .alertFirstButtonReturn
        alert.alertStyle = .warning
        let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            if response == agreed {
                self?.liveSettings.explanationSeen = true
                self?.applyPolicy(policy)
            } else {
                // The picker shows the choice that still holds.
                self?.settings.refresh()
            }
        }
        if let window = settings.sheetWindow {
            alert.beginSheetModal(for: window, completionHandler: completion)
        } else {
            completion(alert.runModal())
        }
    }

    private func applyPolicy(_ policy: ActingPolicy) {
        liveSettings.policy = policy
        settings.policy = policy
        settings.refresh()
        store.snapshot.policy = policy
        // The session has the last word: its event corrects the above.
        session?.setActingPolicy(policy)
        updateMenuState(snapshot: store.snapshot)
    }

    @objc private func choosePolicy(_ sender: NSMenuItem) {
        guard let policy = (sender.representedObject as? String).flatMap(ActingPolicy.init) else { return }
        requestPolicyChange(policy)
    }

    @objc private func menuStop() {
        stopRequest()
    }

    @objc private func showActionLog() {
        history.show()
    }

    private func setMicEnabled(_ enabled: Bool) {
        settings.micEnabled = enabled
        // Reassign the entire snapshot so @Published fires. The session's
        // setMicEnabled updates its own snapshot but events don't carry
        // micEnabled, so the store would otherwise stay stale.
        var snapshot = store.snapshot
        snapshot.micEnabled = enabled
        store.snapshot = snapshot
        updateMenuState(snapshot: snapshot)
        if let session {
            session.setMicEnabled(enabled)
        } else if let real = driver as? RealSession {
            real.setMicEnabled(enabled)
        }
    }

    @objc private func openRequestField() {
        field.open(above: panels)
    }

    @objc private func openSettings() {
        settings.policy = store.snapshot.policy
        settings.threshold = (driver as? RealSession)?.threshold ?? 0.5
        let performance = (driver as? RealSession)?.performanceSummary
        settings.lastActionMs = performance?.lastMs
        settings.medianActionMs = performance?.medianMs
        settings.show()
    }

    // MARK: Onboarding

    /// First-run onboarding: shown at launch when the record says so (live
    /// launches only; demo and focus-test skip it). SKYFALL_ONBOARDING_RESET=1
    /// wipes the record first.
    private func installOnboarding() {
        guard !demo, !focusTest else { return }
        OnboardingState.resetIfNeeded()
        let state = OnboardingState()
        guard let controller = try? OnboardingController(state: state) else { return }
        onboarding = controller
        // Preview-only: the onboarding window is frontmost, so there is no
        // real app to act in, and the Try-it step promises nothing runs.
        controller.practiceSubmit = { [weak self] text in
            (self?.driver as? RealSession)?.submitRequest(text, previewOnly: true)
        }
        controller.openSettings = { [weak self] in self?.openSettings() }
        controller.modelsInstalled = { [weak self] in self?.refreshVoice() }
        // An engine chosen in setup starts now, not at the next launch.
        state.$voiceEngine
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshVoice() }
            .store(in: &subscriptions)
        settings.onRerunOnboarding = { [weak self] in
            self?.onboarding?.show(startingAt: .download)
        }
        settings.onRemoveModels = { [weak self] in
            self?.onboarding?.removeDownloadedModels() ?? "No models directory yet."
        }
        if let step = controller.launchStep() { controller.show(startingAt: step) }
    }

    /// The session looks for its speech models once, when it starts. Setup
    /// installs them, or picks another engine, after that.
    private func refreshVoice() {
        let engine = VoiceSettings().engine
        guard VoiceHealth.missingVoiceParts(modelsRoot: SkyfallCore.modelRoot(), engine: engine).isEmpty
        else { return }
        if engine != settings.voiceEngine {
            settings.voiceEngine = engine
            settings.refresh()
            startSession(demo: false)
            return
        }
        VoiceHealth.clearMissing(&store.snapshot)
        if settings.micEnabled { session?.setMicEnabled(true) }
    }

    @objc private func rerunOnboarding() {
        onboarding?.show()
    }
    /// The onboarding window at its download step: install or repair models
    /// (the bar points here when voice models are missing).
    @objc private func manageDownloads() {
        onboarding?.show(startingAt: .download)
    }
}
