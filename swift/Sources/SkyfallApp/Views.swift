import AppKit
import SwiftUI
import SkyfallCore
import SkyfallSession

// ---------------------------------------------------------------------------
// The overlay views (mock: GUI.png in the repo root)
//
// Every view reads a SessionSnapshot value, so the live app (folding events
// into a snapshot) and the ImageRenderer snapshot harness (bench/gui/) drive
// the exact same views. Glass, semantic colors and styles only:
// green for completed steps, red for stop and errors, accent for the current
// step, progress and the pointer preview.
// ---------------------------------------------------------------------------

// MARK: - Yondu Icon

/// The approved Yondu icon (blue head, red arrow) on its dark rounded tile,
/// bundled as `hud_icon.png` (512 px, from assets/app_icon.png).
struct YonduHUDIcon: View {
    var side: CGFloat

    static let image: NSImage? = {
        guard let url = Bundle.module.url(forResource: "hud_icon", withExtension: "png") else { return nil }
        return NSImage(contentsOf: url)
    }()

    var body: some View {
        Group {
            if let image = Self.image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
            } else {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

// MARK: - App Icon

/// The Yondu icon on the bar, with the all-apps badge.
struct AppIconView: View {
    /// Skyfall may act in every app without asking.
    let actsEverywhere: Bool
    let muted: Bool
    /// The bar is folded: the mute state is not announced.
    var folded: Bool = false
    var side: CGFloat = BarMorph.markSide

    var body: some View {
        ZStack(alignment: .topTrailing) {
            YonduHUDIcon(side: side)

            if actsEverywhere {
                Circle()
                    .fill(Color.red)
                    .frame(width: 7, height: 7)
                    .overlay { Circle().strokeBorder(.background, lineWidth: 1) }
                    .offset(x: 2, y: -2)
                    .accessibilityLabel("Allowed in all apps")
            }
        }
        .accessibilityElement()
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        var label = "Yondu"
        if actsEverywhere { label += ", allowed in all apps" }
        if muted, !folded { label += ", microphone muted" }
        return label
    }
}

// MARK: - Bar

/// The floating bottom bar. Collapses to the orb when idle.
public struct SkyfallBarView: View {
    public var snapshot: SessionSnapshot
    /// Bring the target app/window forward (the ↗ arrow).
    public var onReveal: () -> Void = {}
    /// Resume a live plan paused by physical takeover (explicit action only).
    public var onResume: () -> Void = {}
    /// Undo the latest live action where the platform allows it.
    public var onUndo: () -> Void = {}
    /// Double-click on the wordmark or idle orb restores the default HUD spot.
    public var onResetPosition: () -> Void = {}
    /// Toggle microphone mute/unmute.
    public var onToggleMic: () -> Void = {}
    /// The model and speech engine that run now, for the tooltips.
    var engines: EngineLabels?
    /// A request is being typed: the status line makes room for the field,
    /// which RequestFieldController lays over it.
    var typing = false
    /// A click on the folded bar: type a request.
    var onType: () -> Void = {}
    /// A click on the folded orb while the microphone is on: unfold the bar
    /// and keep listening. Typing (and its mute) is for a muted microphone.
    var onUnfold: () -> Void = {}
    /// Unfolded by a click on the orb; stays open while idle.
    var pinnedOpen = false

    public init(
        snapshot: SessionSnapshot,
        onReveal: @escaping () -> Void = {}, onResume: @escaping () -> Void = {},
        onUndo: @escaping () -> Void = {}, onResetPosition: @escaping () -> Void = {},
        onToggleMic: @escaping () -> Void = {}
    ) {
        self.snapshot = snapshot
        self.onReveal = onReveal
        self.onResume = onResume
        self.onUndo = onUndo
        self.onResetPosition = onResetPosition
        self.onToggleMic = onToggleMic
    }

    /// The bar has something to show; otherwise it folds to the orb.
    var isExpanded: Bool {
        // On but not listening yet: starting. Folding for that moment would
        // only flicker.
        typing || pinnedOpen || snapshot.isActive() || snapshot.speechActive
            || snapshot.policy.actsEverywhere
    }

    public var body: some View {
        if isExpanded {
            content(mark: icon())
                .panelSurface(cornerRadius: BarMorph.cornerRadius)
        } else {
            SkyfallOrbView(state: snapshot.state)
                .onTapGesture(count: 2, perform: onResetPosition)
                .help(withEngines("Drag to move. Double-click to reset position."))
        }
    }

    private func withEngines(_ help: String) -> String {
        engines.map { "\($0.modelLine)\n\($0.voiceLine)\n\(help)" } ?? help
    }

    /// Identity: app icon orb with mic level waveform inside.
    func icon(folded: Bool = false, side: CGFloat = BarMorph.markSide) -> some View {
        AppIconView(
            actsEverywhere: snapshot.policy.actsEverywhere,
            muted: !snapshot.micEnabled,
            folded: folded,
            side: side
        )
        // The folded bar opens on the first click; waiting for a second one
        // would make it feel slow.
        .onTapGesture(count: folded ? 1 : 2, perform: folded ? foldedClick : onResetPosition)
        .help(withEngines(folded ? foldedHelp : "Drag to move. Double-click to reset position."))
        .accessibilityAddTraits(folded ? .isButton : [])
        .accessibilityAction { if folded { foldedClick() } }
    }

    /// Folded, the orb types only when the microphone is off; with it on, a
    /// click used to mute and open the field, and voice commands went unheard.
    var foldedTypesForTest: Bool { foldedTypes }
    private var foldedTypes: Bool { !snapshot.micEnabled }
    private var foldedClick: () -> Void { foldedTypes ? onType : onUnfold }
    private var foldedHelp: String {
        foldedTypes ? "Click to type a request. Drag to move." : "Click to open. Drag to move."
    }

    /// The microphone is off and no request is running.
    private var canType: Bool {
        typing || (!snapshot.micEnabled && (snapshot.response != nil || !snapshot.isActive()))
    }

    /// Everything on the bar, without its surface.
    func content(mark: some View) -> some View {
        HStack(spacing: BarMorph.spacing) {
            mark

            Divider().frame(width: 1, height: 30)

            // Status line + thin progress bar (only during an active request).
            Group {
                if typing {
                    Color.clear.frame(width: BarMorph.statusWidth)
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        statusLine
                        let isDone = snapshot.response != nil || snapshot.statusText?.hasPrefix("Done") == true
                        if !isDone, snapshot.progress != nil {
                            ProgressBarView(progress: snapshot.progress)
                                .frame(width: 240, height: 3)
                        }
                    }
                    .frame(minWidth: BarMorph.statusWidth, alignment: .leading)
                }
            }
            .frame(height: 32)
            .contentShape(Rectangle())
            // The field is only as high as its text; around it, and on what
            // is said while the microphone is off, a click means typing too.
            .onTapGesture(perform: onType)
            .allowsHitTesting(canType)

            Spacer(minLength: 4)

            TargetChipView(target: snapshot.target, onReveal: onReveal)

            HStack(spacing: 6) {
                Button(action: onToggleMic) {
                    Image(systemName: snapshot.micEnabled ? "mic.fill" : "mic.slash.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(snapshot.micEnabled ? Color.accentColor : Color.secondary)
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        )
                }
                .buttonStyle(.plain)
                .help(snapshot.micEnabled ? "Mute microphone" : "Unmute microphone")
                .accessibilityLabel(snapshot.micEnabled ? "Mute microphone" : "Unmute microphone")
            }

            if snapshot.paused {
                Button(action: onResume) {
                    Text("Resume")
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.accentColor))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .help("Resume the paused live plan")
                .accessibilityLabel("Resume live plan")
            }

            if let offer = snapshot.undoOffer {
                Button(action: onUndo) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 10, weight: .semibold))
                        Text(offer.shortcut.map { "\(offer.label) \($0)" } ?? offer.label)
                            .font(.callout)
                    }
                    .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .help(offer.label)
                .accessibilityLabel(offer.label)
            }
        }
        .padding(.horizontal, BarMorph.padding)
        .padding(.vertical, 12)
        .fixedSize()
    }

    @ViewBuilder
    private var statusLine: some View {
        HStack(spacing: 7) {
            if snapshot.state == .acting || snapshot.state == .stopping {
                SpinnerView()
            }
            Text(statusWords)
                .font(.callout)
                .foregroundStyle(snapshot.statusIsError ? Color.red : .primary)
                .lineLimit(1)
                .truncationMode(.tail)
                // An ask puts its whole question here, quoted request and all.
                .frame(maxWidth: BarMorph.statusMaxWidth, alignment: .leading)
        }
        .accessibilityElement()
        .accessibilityLabel(statusWords)
    }

    private var statusWords: String {
        if let text = snapshot.shownStatus() { return text }
        return shownState == .listening && snapshot.awaitsPhrase
            ? "Say “Hey Yondu”" : DefaultStatus.text(for: shownState)
    }

    private var shownState: SessionState {
        snapshot.state == .micMuted && snapshot.micEnabled ? .listening : snapshot.state
    }

    static func timerString(_ elapsed: TimeInterval) -> String {
        let seconds = Int(elapsed)
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

/// The live bar: folds to the orb and unfolds from it. The mark is one view
/// throughout, so it slides between its two places while the surface grows
/// out of the orb around it.
struct FoldingBarView: View {
    static func animation(expanded: Bool, reduceMotion: Bool) -> Animation? {
        // No bounce: the surface would leave the panel and be cut off.
        reduceMotion ? nil : .smooth(duration: expanded ? 0.42 : 0.34)
    }

    var bar: SkyfallBarView
    var expanded: Bool
    /// The unfolded bar's size; the view fills it until it is folded.
    var barSize: CGSize
    /// Where the orb rests, in this view.
    var orbCenter: CGPoint
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        BarMorph(progress: expanded ? 1 : 0, bar: bar, expanded: expanded, barSize: barSize, orbCenter: orbCenter)
            .animation(Self.animation(expanded: expanded, reduceMotion: reduceMotion), value: expanded)
    }
}

/// The live bar's shadow, in the panel behind it, folding along with it.
struct FoldingBarShadow: View {
    var expanded: Bool
    var barSize: CGSize
    var orbCenter: CGPoint
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Morph(progress: expanded ? 1 : 0, barSize: barSize, orbCenter: orbCenter)
            .animation(FoldingBarView.animation(expanded: expanded, reduceMotion: reduceMotion), value: expanded)
    }

    struct Morph: View, Animatable {
        nonisolated var progress: Double
        var barSize: CGSize
        var orbCenter: CGPoint

        nonisolated var animatableData: Double {
            get { progress }
            set { progress = newValue }
        }

        var body: some View {
            let amount = min(1, max(0, progress))
            // The orb is drawn a little inside its frame.
            let inset = BarMorph.orbSide * 0.05 * (1 - amount)
            let rect = BarMorph.surface(amount, barSize: barSize, orbCenter: orbCenter).insetBy(dx: inset, dy: inset)
            PanelShadow(cornerRadius: BarMorph.cornerRadius - inset)
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                .frame(width: barSize.width, height: barSize.height, alignment: .topLeading)
                .padding(PanelShadow.margin)
                .transaction { $0.animation = nil }
        }
    }
}

/// One moment between the orb (progress 0) and the bar (progress 1).
struct BarMorph: View, Animatable {
    static let orbSide: CGFloat = 44
    static let markSide: CGFloat = 30
    static let padding: CGFloat = 16
    static let spacing: CGFloat = 14
    static let statusWidth: CGFloat = 250
    /// The status line never grows past this, however long the text.
    static let statusMaxWidth: CGFloat = 320
    /// The unfolded bar never grows past this; the panel clamps to it too.
    static let maxBarWidth: CGFloat = 760
    /// Where the status line starts: after the mark and the one-point divider.
    static let statusX = padding + markSide + spacing + 1 + spacing
    /// Half the orb, so the same corners make the orb's circle.
    static let cornerRadius: CGFloat = 22

    nonisolated var progress: Double
    var bar: SkyfallBarView
    var expanded: Bool
    var barSize: CGSize
    var orbCenter: CGPoint

    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    private var amount: CGFloat { min(1, max(0, progress)) }

    private func between(_ folded: CGFloat, _ unfolded: CGFloat) -> CGFloat {
        folded + (unfolded - folded) * amount
    }

    var surface: CGRect { Self.surface(amount, barSize: barSize, orbCenter: orbCenter) }

    static func surface(_ amount: CGFloat, barSize: CGSize, orbCenter: CGPoint) -> CGRect {
        func between(_ folded: CGFloat, _ unfolded: CGFloat) -> CGFloat {
            folded + (unfolded - folded) * amount
        }
        let minX = between(orbCenter.x - orbSide / 2, 0)
        let maxX = between(orbCenter.x + orbSide / 2, barSize.width)
        let minY = between(orbCenter.y - orbSide / 2, 0)
        let maxY = between(orbCenter.y + orbSide / 2, barSize.height)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    var markCenter: CGPoint {
        CGPoint(
            x: between(orbCenter.x, Self.padding + Self.markSide / 2),
            y: between(orbCenter.y, barSize.height / 2)
        )
    }

    var body: some View {
        let surface = surface
        ZStack(alignment: .topLeading) {
            if amount > 0.001 {
                Color.clear
                    .frame(width: surface.width, height: surface.height)
                    .panelSurface(cornerRadius: Self.cornerRadius)
                    .offset(x: surface.minX, y: surface.minY)

                bar.content(mark: Color.clear.frame(width: Self.markSide, height: Self.markSide))
                    .frame(width: barSize.width, height: barSize.height)
                    // Along with the mark, which would slide over the text.
                    .offset(
                        x: markCenter.x - Self.padding - Self.markSide / 2,
                        y: markCenter.y - barSize.height / 2
                    )
                    .mask(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                            .frame(width: surface.width, height: surface.height)
                            .offset(x: surface.minX, y: surface.minY)
                    }
                    // In once there is room for it, out before the room goes.
                    .opacity(max(0, (amount - 0.35) / 0.65))
                    .allowsHitTesting(expanded)
                    .accessibilityHidden(!expanded)
            }
            bar.icon(folded: !expanded, side: between(Self.orbSide, Self.markSide))
                .position(markCenter)
        }
        .frame(width: barSize.width, height: barSize.height, alignment: .topLeading)
        // Everything here follows `progress`. A panel that changes size in the
        // same update moves the coordinates, and that must not animate.
        .transaction { $0.animation = nil }
    }
}

/// The working spinner: a blue arc with a gap (an indeterminate
/// `ProgressView` has no static frame, so the arc is drawn).
struct SpinnerView: View {
    var body: some View {
        Circle()
            .trim(from: 0.0, to: 0.72)
            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .frame(width: 14, height: 14)
            .accessibilityHidden(true)
    }
}

private enum DefaultStatus {
    static func text(for state: SessionState) -> String {
        switch state {
        case .listening: "Listening…"
        case .speaking: "Speaking…"
        case .acting: "Working…"
        case .stopping: "Stopping…"
        case .micMuted: "Microphone off"
        }
    }
}

/// The idle orb: the bar collapsed to the sparkle.
public struct SkyfallOrbView: View {
    public var state: SessionState

    public init(state: SessionState = .micMuted) {
        self.state = state
    }

    public var body: some View {
        // The Yondu icon, still: its own dark tile, so it needs
        // no panel fill behind it.
        YonduHUDIcon(side: 44)
            .contentShape(Circle())
        .accessibilityElement()
        .accessibilityLabel("Yondu")
        .accessibilityValue(state == .listening ? "Listening" : "Idle")
    }
}

private struct CloseButtonView: View {
    var help: String
    var onClose: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(hovering ? .primary : .secondary)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.primary.opacity(hovering ? 0.14 : 0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct StopButtonView: View {
    var onStop: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onStop) {
            HStack(spacing: 4) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 11, weight: .semibold))
                Text("Stop")
                    .font(.callout.weight(.medium))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.red.opacity(hovering ? 0.88 : 1.0))
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Stop the current request")
        .accessibilityLabel("Stop request")
        .accessibilityHint("Cancels the active request. Does not mute the microphone.")
    }
}

// MARK: - Progress, waveform, target chip

struct ProgressBarView: View {
    var progress: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: geo.size.width * max(0, min(1, progress ?? 0)))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: progress ?? 0)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue(progress.map { "\(Int($0 * 100)) percent" } ?? "Indeterminate")
    }
}

/// Target chip: window thumbnail (when there is one), the
/// app icon, the app name and the focused window's location, and the ↗ arrow
/// that brings that app forward (the only focus change Skyfall makes).
struct TargetChipView: View {
    /// Longest window title the chip shows before it truncates.
    static let maxTitleWidth: CGFloat = 220
    var target: TargetInfo?
    var onReveal: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            if let thumbnail = target?.windowThumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 46, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(.separator, lineWidth: Contrast.separatorLineWidth)
                    }
                    .accessibilityHidden(true)
            }
            HStack(spacing: 7) {
                if let icon = target?.icon {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 22, height: 22)
                        .accessibilityHidden(true)
                }
                Text(target?.location ?? target?.appName ?? "—")
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    // A browser window title is the tab title, which can be
                    // hundreds of characters; the bar is `.fixedSize()`, so
                    // without a cap it grew across the whole screen.
                    .frame(maxWidth: Self.maxTitleWidth, alignment: .leading)
            }
            Button(action: onReveal) {
                Image(systemName: "arrow.up.forward")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Reveal \(target?.appName ?? "target")")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Card

/// The request card: the quote, the step tracker, and the footer (undo, stop,
/// local-model badge). Anchored above the bar with an arrow pointing at it.
public struct SkyfallCardView: View {
    public var snapshot: SessionSnapshot
    public var confirm: () -> Void = {}
    public var permit: (PermissionAnswer) -> Void = { _ in }
    public var answer: (Bool) -> Void = { _ in }
    public var cancel: () -> Void = {}
    public var undo: () -> Void = {}
    public var onStop: () -> Void = {}
    public var onClose: () -> Void = {}
    /// The text field covers the bar's status line: the card says it instead.
    var typing = false

    public init(
        snapshot: SessionSnapshot, confirm: @escaping () -> Void = {},
        permit: @escaping (PermissionAnswer) -> Void = { _ in },
        answer: @escaping (Bool) -> Void = { _ in },
        cancel: @escaping () -> Void = {}, undo: @escaping () -> Void = {},
        onStop: @escaping () -> Void = {}, onClose: @escaping () -> Void = {}
    ) {
        self.snapshot = snapshot
        self.onClose = onClose
        self.confirm = confirm
        self.permit = permit
        self.answer = answer
        self.cancel = cancel
        self.undo = undo
        self.onStop = onStop
    }

    public static let width: CGFloat = 600
    private static let spacing: CGFloat = 13

    public var body: some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            main
            footer
        }
        .modifier(CardPadding())
        .panelSurface(cornerRadius: CardShape.cornerRadius)
        .overlay(alignment: .bottom) {
            // The arrow pointing down at the bar.
            CardArrow()
                .offset(y: 5.5)
        }
    }

    /// The live card at `height`, on its way to its own: the footer stays at
    /// the bottom, and what does not fit yet comes out from behind it.
    func content(height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            main
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
                .clipped()
            footer
        }
        .modifier(CardPadding())
        .frame(height: max(0, height))
    }

    private struct CardPadding: ViewModifier {
        func body(content: Content) -> some View {
            content
                .padding(.horizontal, 18)
                .padding(.top, 16)
                .padding(.bottom, 12)
                .frame(width: SkyfallCardView.width)
        }
    }

    private var closeHelp: String {
        snapshot.response == nil ? "Stop and close" : "Close"
    }

    var coveredStatus: String? {
        // The finished steps show that a request is done.
        guard typing, let status = snapshot.shownStatus(), !status.hasPrefix("Done") else { return nil }
        return status
    }

    /// Changes when a part comes or goes.
    private var parts: [String] {
        [
            snapshot.answerText == nil ? "" : "answer",
            snapshot.proposedAction.map { "\($0.kind)" } ?? "",
            snapshot.permission == nil ? "" : "permission",
            coveredStatus ?? "",
            "\(snapshot.confirming) \(snapshot.shownOnly) \(snapshot.steps.isEmpty)",
        ]
    }

    private var main: some View {
        CardMain(parts: parts, spacing: Self.spacing) {
            // The request as a quote: the mic in a tinted tile, the text in
            // quotation marks, semibold and larger than body (mock).
            HStack(alignment: .top, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    MicTileView(symbol: snapshot.requestedBy == nil ? "mic.fill" : "terminal.fill")
                    VStack(alignment: .leading, spacing: 1) {
                        if let agent = snapshot.requestedBy {
                            Text("Asked by \(agent)").font(.caption).foregroundStyle(.secondary)
                        }
                        Text("“\(snapshot.request?.text ?? "")”")
                            .font(.title3.weight(.semibold))
                            .lineLimit(3)
                            .truncationMode(.tail)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement()
                .accessibilityLabel(snapshot.requestedBy.map { "Request by \($0)" } ?? "Request")
                .accessibilityValue(snapshot.request?.text ?? "")
                Spacer(minLength: 0)
                CloseButtonView(help: closeHelp, onClose: onClose)
            }
            .cardPart(0)

            Group {
                if let status = coveredStatus {
                    ActionBodyRow(
                        icon: snapshot.statusIsError ? "exclamationmark.triangle" : "info.circle",
                        text: status, isError: snapshot.statusIsError
                    )
                }

                // The proposed action's own body: the answer reply, the decline
                // reason, the clarification question. Point-borne kinds (click,
                // press, type, scroll, open) live on the pointer overlay.
                if let text = snapshot.answerText {
                    AnswerBodyView(text: text)
                } else {
                    ActionBodyView(action: snapshot.proposedAction, answer: answer)
                }

                if let app = snapshot.permission {
                    PermissionStripView(
                        app: app, details: snapshot.confirmDetails, byAgent: snapshot.requestedBy != nil,
                        answer: permit
                    )
                } else if snapshot.confirming {
                    ConfirmStripView(
                        action: snapshot.proposedAction, details: snapshot.confirmDetails,
                        confirm: confirm, cancel: cancel
                    )
                } else if snapshot.shownOnly {
                    ActionBodyRow(
                        icon: "eye",
                        text: snapshot.policy == .showOnly
                            ? "Shown only. To let Yondu do it for you, change \u{201C}When Yondu finds an action\u{201D} in Settings."
                            : "Shown only. Yondu did not do this step."
                    )
                }
            }
            .cardPart(1)
            .transition(.opacity)

            StepTrackerView(steps: snapshot.steps)
                .cardPart(2)
                .transition(.opacity)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            Divider()

            // Footer: undo (live actions where the platform allows it) +
            // the local-model badge.
            HStack {
                Button(action: undo) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 10, weight: .semibold))
                        Text(snapshot.undoOffer.map { "\($0.label) (\($0.shortcut ?? "Undo"))" } ?? "Undo last action")
                            .font(.callout)
                    }
                    .foregroundStyle(Color.accentColor)
                }
                // A custom style draws the label as-is: `.disabled(true)`
                // still blocks clicks, keeps the help text and the AX state,
                // but the accent does not dim (mock).
                .buttonStyle(UndoLinkButtonStyle())
                .disabled(snapshot.undoOffer == nil)
                .help(snapshot.undoOffer.map { "\($0.label) in \($0.appName ?? "the app")" } ?? "Nothing to undo")
                .accessibilityLabel("Undo last action")
                .accessibilityValue(
                    snapshot.undoOffer.map { "\($0.label)" } ?? "Disabled: nothing to undo"
                )

                // Action time: the request's elapsed time in the action
                // view's footer, labeled so a finished action's frozen value
                // reads as its duration. The card only shows while the
                // request is on screen, so the timer leaves with the card.
                if let elapsed = snapshot.elapsedSeconds() {
                    HStack(spacing: 4) {
                        Text("Action time")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(SkyfallBarView.timerString(elapsed))
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.primary)
                    }
                    .accessibilityLabel("Action time \(Int(elapsed)) seconds")
                }

                Spacer()

                if snapshot.state == .acting || snapshot.state == .stopping || snapshot.paused {
                    StopButtonView(onStop: onStop)
                }

                LocalModelBadgeView()
            }
        }
        .cardPart(3)
    }
}

/// The parts of the card above its footer; one that comes or goes fades.
private struct CardMain<Content: View>: View {
    var parts: [String]
    var spacing: CGFloat
    @ViewBuilder var content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) { content }
            .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: parts)
            // The card's own movement does not count as a change in here.
            .geometryGroup()
    }
}

/// Draws a disabled button's label as-is (no dimming), for the undo link.
private struct UndoLinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

/// The mic in the card's request row: a small rounded square with a light
/// accent-tinted background (mock).
private struct MicTileView: View {
    var symbol = "mic.fill"

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.accentColor)
            .frame(width: 32, height: 32)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.accentColor.opacity(0.14))
            )
            .accessibilityHidden(true)
    }
}

private struct CardArrow: View {
    @Environment(\.skyfallSnapshotSurface) private var snapshotSurface

    var body: some View {
        // The live panel ends at the card's edge, which would leave a sliver.
        if snapshotSurface { arrow }
    }

    private var arrow: some View {
        CardArrowShape()
            .frame(width: 14, height: 7)
            .background(PanelFill().clipShape(CardArrowShape()))
            .overlay {
                Path { path in
                    path.move(to: CGPoint(x: 0, y: 0))
                    path.addLine(to: CGPoint(x: 7, y: 7))
                    path.addLine(to: CGPoint(x: 14, y: 0))
                }
                .stroke(.separator, lineWidth: 0.5)
            }
            .accessibilityHidden(true)
    }
}

/// The answer: what the person asked to read, so it stands out from the rows
/// around it. One view while the model writes it and after, so the finished
/// text does not fade in a second time.
private struct AnswerBodyView: View {
    var text: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Text(text)
            .font(.body.weight(.medium))
            .foregroundStyle(.primary)
            .lineSpacing(3)
            .lineLimit(8)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(shape.fill(Color.primary.opacity(0.08)))
            .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
    }
}

/// The proposed action's body inside the card: the decline reason, or the
/// clarification question, with Yes/No when those answer it. Point-borne kinds show
/// nothing here (the pointer overlay carries them).
struct ActionBodyView: View {
    var action: ProposedAction?
    var answer: (Bool) -> Void

    var body: some View {
        switch action?.kind {
        case .some(.decline):
            ActionBodyRow(icon: "hand.raised", text: action?.text ?? "")
        case .some(.ask) where !isYesNoQuestion(action?.question ?? ""):
            ActionBodyRow(icon: "questionmark.circle", text: action?.question ?? "")
        case .some(.ask):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(action?.question ?? "")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("No") { answer(false) }
                    .buttonStyle(.plain)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Answer no")
                Button { answer(true) } label: {
                    Text("Yes")
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.accentColor))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Answer yes")
            }
        default:
            EmptyView()
        }
    }
}

/// One icon + text row of the action body.
private struct ActionBodyRow: View {
    var icon: String
    var text: String
    var isError = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isError ? Color.red : .secondary)
                .accessibilityHidden(true)
            Text(text)
                .font(.callout)
                .foregroundStyle(isError ? Color.red : .primary)
                .lineLimit(4)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The confirmation strip: an irreversible action waits for an explicit
/// confirm, by a physical click.
struct ConfirmStripView: View {
    var action: ProposedAction?
    var details: ConfirmationDetails?
    var confirm: () -> Void
    var cancel: () -> Void

    private var confirmTitle: String {
        if let details {
            return "Confirm: \(details.summary)?"
        }
        let name = action?.label ?? action?.visionTarget ?? "the action"
        switch action?.kind {
        case .some(.key): return "Confirm press \(action?.keys ?? "")?"
        case .some(.type): return "Confirm type \(action?.text ?? "")?"
        case .some(.scroll): return "Confirm scroll \(action?.direction?.rawValue ?? "")?"
        case .some(.open): return "Confirm open \(action?.app ?? name)?"
        case .some(.openURL): return "Confirm open \(action?.label ?? name)?"
        default: return "Confirm click on \(name)?"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(confirmTitle)
                    .font(.callout)
                if let doubt = details?.doubt {
                    Text(doubt)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            Button("Cancel", action: cancel)
                .buttonStyle(.plain)
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Cancel confirmation")
            HardwareConfirmControl(title: "Confirm", label: "Confirm click", action: confirm)
                .frame(width: 78, height: 24)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }
}

/// "Let Skyfall click and type in Safari?": asked where the action is, so the
/// reason is on screen. Allowing takes a physical click, like Confirm.
struct PermissionStripView: View {
    var app: AppPermissionRequest
    var details: ConfirmationDetails?
    /// An agent asks: "always" is for the person's own requests.
    var byAgent = false
    var answer: (PermissionAnswer) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "cursorarrow.click")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.question)
                        .font(.callout.weight(.semibold))
                    if let details {
                        Text("Next: \(details.action) \(details.target)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text((byAgent ? "Holds until the agent disconnects. " : "")
                        + "It still asks before sending, deleting or buying.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 8) {
                Button("Just Show Me") { answer(.showOnly) }
                    .buttonStyle(.plain)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                if app.bundleId != nil, !byAgent {
                    HardwareConfirmControl(
                        title: "Always Allow", label: "Always allow in \(app.name)",
                        prominent: false, action: { answer(.always) }
                    )
                    .frame(width: 106, height: 24)
                }
                HardwareConfirmControl(
                    title: byAgent ? "Allow" : "Allow Once",
                    label: byAgent ? "Allow this agent in \(app.name)" : "Allow once in \(app.name)", action: { answer(.once) }
                )
                .frame(width: 94, height: 24)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
        .accessibilityElement(children: .contain)
    }
}

/// A button only a hardware mouse click activates. AXPress and AppleScript
/// return false and do nothing. (The bar panel never becomes key, so the
/// control never receives key presses.)
private struct HardwareConfirmControl: NSViewRepresentable {
    var title: String
    var label: String
    var prominent = true
    var action: () -> Void

    func makeNSView(context: Context) -> HardwareConfirmNSView {
        let view = HardwareConfirmNSView()
        update(view)
        return view
    }

    func updateNSView(_ nsView: HardwareConfirmNSView, context: Context) {
        update(nsView)
    }

    private func update(_ view: HardwareConfirmNSView) {
        view.title = title
        view.prominent = prominent
        view.setAccessibilityLabel(label)
        view.setAccessibilityHelp("Needs a real mouse or trackpad click. With VoiceOver, move the mouse here first.")
        view.onConfirm = action
        view.needsDisplay = true
    }
}

final class HardwareConfirmNSView: NSView {
    /// Every hardware click on such a button, before its action runs (wired by
    /// AppDelegate: the session takes it as the proof).
    static var clicked: ((TapEvent) -> Void)?
    /// A program's click on such a button.
    static var refused: (() -> Void)?

    var onConfirm: (() -> Void)?
    var title = "Confirm"
    var prominent = true

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }

    /// The bar panel never becomes key, so every click on it is a "first
    /// mouse": without this AppKit swallows the click and the confirmation
    /// can never be given (it timed out instead).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        // A plain view is left out unless it says so: VoiceOver could not find
        // the button.
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityEnabled(true)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        (prominent ? NSColor.controlAccentColor : NSColor.labelColor.withAlphaComponent(0.1)).setFill()
        path.fill()
        let text = title as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: prominent ? NSColor.white : NSColor.labelColor,
        ]
        let size = text.size(withAttributes: attrs)
        let origin = NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2)
        text.draw(at: origin, withAttributes: attrs)
    }

    override func mouseDown(with event: NSEvent) {
        guard let click = event.cgEvent.map({ TapEvent($0, type: $0.type) }), click.isHardware else {
            Self.refused?()
            return
        }
        Self.clicked?(click)
        onConfirm?()
    }

    override func keyDown(with event: NSEvent) {
        guard let cg = event.cgEvent, TapEvent(cg, type: cg.type).isHardware else { return }
        if event.keyCode == 36 || event.keyCode == 49 || event.keyCode == 76 {
            onConfirm?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        false
    }
}

// MARK: - Step tracker

/// Completed: green check. Current: accent ring, bold label, stage detail.
/// Upcoming: grey ring. A line connects them, filled up to the current step.
struct StepTrackerView: View {
    var steps: [Step]
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    var body: some View {
        if steps.isEmpty {
            EmptyView()
        } else {
            GeometryReader { geo in
                let count = max(steps.count, 1)
                let current = steps.firstIndex { $0.status == .current } ?? steps.count
                ZStack(alignment: .topLeading) {
                    // The connector: track + filled portion.
                    ConnectorLine(
                        width: geo.size.width,
                        count: count,
                        filledUpTo: current,
                        differentiate: differentiate
                    )
                    HStack(spacing: 0) {
                        ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                            StepColumnView(step: step, index: index, total: steps.count)
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
            .frame(height: 42)
            .accessibilityElement(children: .contain)
        }
    }
}

private struct ConnectorLine: View {
    var width: CGFloat
    var count: Int
    var filledUpTo: Int
    var differentiate: Bool

    private static let circleDiameter: CGFloat = 20
    private var y: CGFloat { Self.circleDiameter / 2 }

    var body: some View {
        // Column centres sit at (i + 0.5) * stepWidth; the track runs from
        // the first to the last centre, filled green up to the current
        // step's centre (the filled portion is min(filledUpTo, count - 1)
        // segments wide).
        let stepWidth = width / CGFloat(count)
        let track = width - stepWidth
        let filled = min(CGFloat(filledUpTo), CGFloat(count - 1)) * stepWidth
        ZStack(alignment: .leading) {
            Capsule()
                .fill(differentiate ? Color.secondary.opacity(0.6) : Color.secondary.opacity(0.3))
                .frame(width: track, height: 3)
            Capsule()
                .fill(Color.green)
                .frame(width: filled, height: 3)
        }
        // Both capsules start at x = 0; shift them onto the first column
        // centre so the track runs centre-to-centre across the steps.
        .frame(width: width, alignment: .leading)
        .offset(x: stepWidth / 2, y: y - 1.5)
        .accessibilityHidden(true)
    }
}

private struct StepColumnView: View {
    var step: Step
    var index: Int
    var total: Int
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    var body: some View {
        VStack(spacing: 5) {
            circle
                .frame(width: 20, height: 20)
            VStack(spacing: 1) {
                Text(step.title)
                    .font(.caption.weight(step.status == .current ? .semibold : .regular))
                    .foregroundStyle(labelColor)
                    .lineLimit(1)
                if let detail = step.detail {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Step \(index + 1) of \(total), \(step.title), \(statusText)")
        .accessibilityValue(step.detail ?? "")
    }

    @ViewBuilder
    private var circle: some View {
        switch step.status {
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 20))
                // Palette: white check on a green disc, so the check survives
                // antialiasing at 1x instead of washing into the green.
                .symbolRenderingMode(.palette)
                .foregroundStyle(Color.white, Color(nsColor: .systemGreen))
        case .current:
            ZStack {
                Circle().fill(.thinMaterial)
                Circle().strokeBorder(Color.accentColor, lineWidth: 3)
                if differentiate {
                    Image(systemName: "circle.fill")
                        .font(.system(size: 7))
                        .foregroundStyle(Color.accentColor)
                }
            }
        case .upcoming:
            Circle().strokeBorder(Color.secondary.opacity(0.55), lineWidth: 1.5)
        }
    }

    private var labelColor: Color {
        switch step.status {
        case .completed: Color.completedStepLabel
        case .current: .primary
        case .upcoming: .secondary
        }
    }

    private var statusText: String {
        switch step.status {
        case .completed: "completed"
        case .current: "in progress"
        case .upcoming: "upcoming"
        }
    }
}

// MARK: - Local model badge

/// "Local model" badge: a popover with only true statements - the model file,
/// the backend, and the no-network guarantee.
struct LocalModelBadgeView: View {
    @State private var showPopover = false

    var body: some View {
        Button(action: { showPopover.toggle() }) {
            HStack(spacing: 5) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9, weight: .semibold))
                Text("Local model")
                    .font(.caption)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
            .overlay {
                Capsule().strokeBorder(.separator, lineWidth: Contrast.separatorLineWidth)
            }
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showPopover, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text(SkyfallCore.LITERT_MODEL_FILENAME)
                    .font(.caption.monospaced())
                Text("NPU decode / GPU vision")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("No network requests")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
        }
        .accessibilityLabel("Local model")
        .accessibilityHint("Model file, backend, and network guarantee")
    }
}

// MARK: - Click ripples

/// The ripple feedback store: each performed click drops an expanding,
/// fading ring at its point on the click-through overlay. Points use the
/// same screen coordinate space as the pointer preview.
@MainActor
final class RippleStore: ObservableObject {
    struct Mark: Identifiable {
        let id = UUID()
        let point: CGPoint
    }

    @Published var marks: [Mark] = []
    @Published var expanded: Set<UUID> = []
    @Published var look = CursorLook()

    func addRipple(at point: CGPoint, reduceMotion: Bool = false) {
        let mark = Mark(point: point)
        marks.append(mark)
        if reduceMotion {
            // No expansion: a plain ring that fades out where it landed.
            withAnimation(.easeIn(duration: 0.4)) {
                _ = expanded.insert(mark.id)
            }
        } else {
            withAnimation(.easeOut(duration: 0.45)) {
                _ = expanded.insert(mark.id)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
            self.marks.removeAll { $0.id == mark.id }
            self.expanded.remove(mark.id)
        }
    }
}

/// The click-through ripple overlay: expanding rings where Skyfall clicked.
/// Purely visual — the panel ignores mouse events, so input passes through.
struct RippleOverlayView: View {
    @ObservedObject var store: RippleStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(store.marks) { mark in
                    let grew = store.expanded.contains(mark.id)
                    Circle()
                        .strokeBorder(store.look.tint.color, lineWidth: 2.5)
                        .frame(width: 26 * store.look.size, height: 26 * store.look.size)
                        .scaleEffect(reduceMotion ? 1 : (grew ? 2.4 : 1))
                        .opacity(grew ? 0 : 0.9)
                        .position(mark.point)
                }
            }
            .accessibilityElement(children: .ignore)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Pointer preview

/// Where the pointer is while Skyfall draws. Apart from the snapshot: it
/// changes 60 times a second and only moves the cursor.
@MainActor
final class PointerTrack: ObservableObject {
    @Published var point: CGPoint?
}

/// The cursor at the pen, not at the middle of the area.
private struct DrawingCursor: View {
    @ObservedObject var track: PointerTrack
    var look: CursorLook
    let start: CGPoint
    let canvas: CGSize
    let words: CursorWords

    var body: some View {
        AgentCursorView(look: look, point: track.point ?? start, canvas: canvas, words: words)
    }
}

/// Where an action is: only shown, being done, or done. The cursor's words
/// follow it, so "Clicking" never stands beside a click that waits for a yes.
public enum ActionPhase: Equatable {
    case proposed, performing, performed
}

/// The click-through overlay: Skyfall's cursor at the action's point, or a
/// banner for an action without one. It only draws; it never clicks.
public struct PointerPreviewView: View {
    public var action: ProposedAction
    public var phase: ActionPhase
    /// Snapshot mode: place the cursor at this canvas point instead of the
    /// action's screen point (the live panel uses the screen point).
    public var canvasPoint: CGPoint?
    var look: CursorLook
    /// The cursor glides between targets of one request, not across requests.
    var requestID: String?
    var track: PointerTrack?

    init(
        action: ProposedAction, phase: ActionPhase = .proposed, look: CursorLook = CursorLook(),
        requestID: String? = nil, canvasPoint: CGPoint? = nil, track: PointerTrack? = nil
    ) {
        self.track = track
        self.action = action
        self.phase = phase
        self.look = look
        self.requestID = requestID
        self.canvasPoint = canvasPoint
    }

    /// What the overlay shows for a snapshot; nil keeps it off the screen.
    static func content(of snapshot: SessionSnapshot, now: Date = Date()) -> (action: ProposedAction, phase: ActionPhase)? {
        guard snapshot.isActive(now: now) else { return nil }
        if let action = snapshot.performing {
            switch snapshot.response {
            case nil: return (action, .performing)
            case .completed: return (action, .performed)
            case .cancelled, .failed: return nil
            }
        }
        return snapshot.proposedAction.map { ($0, .proposed) }
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color.clear
                switch action.kind {
                case .answer, .decline, .ask:
                    // The card carries these; the overlay stays clear.
                    EmptyView()
                case .click, .type, .scroll, .drag, .point, .highlight:
                    if let target = action.point {
                        let point = canvasPoint ?? target
                        if action.kind == .highlight { highlight(at: point) }
                        let words = CursorWords(action: action, phase: phase)
                        if action.kind == .drag, phase != .proposed, let track {
                            DrawingCursor(track: track, look: stuckToPen, start: point, canvas: geo.size, words: words)
                        } else {
                            AgentCursorView(look: look, point: point, canvas: geo.size, words: words)
                                .id(requestID)
                        }
                    } else {
                        banner
                    }
                case .open, .openURL, .key:
                    banner
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Pointer preview")
            .accessibilityValue(pointerValue)
        }
    }

    /// Gliding would trail behind the line.
    private var stuckToPen: CursorLook {
        var look = look
        look.glides = false
        return look
    }

    /// No screen point: a Skyfall banner at the top of the screen instead of
    /// an ambiguous cursor in the middle.
    private var banner: some View {
        VStack {
            SkyfallNotificationBanner(action: action)
                .id(notificationIdentity)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, 28)
    }

    /// Identity for the notification banner: a new proposal re-creates the
    /// banner so its entrance animation plays once per proposal, not on
    /// every tick re-render.
    private var notificationIdentity: String {
        "\(action.kind)|\(action.label ?? "")|\(action.text ?? "")|\(action.keys ?? "")|\(action.app ?? "")"
    }

    private func highlight(at point: CGPoint) -> some View {
        let width = max(action.width ?? 80, 24)
        let height = max(action.height ?? 18, 12)
        return RoundedRectangle(cornerRadius: 3, style: .continuous)
            .strokeBorder(look.tint.color, lineWidth: 2)
            .background(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(look.tint.color.opacity(0.18))
            )
            .frame(width: width, height: height)
            .position(x: point.x + width / 2, y: point.y + height / 2)
    }

    private var pointerValue: String {
        guard phase == .proposed else { return CursorWords(action: action, phase: phase).tag }
        switch action.kind {
        case .click:
            return "Proposed click on \(action.label ?? action.visionTarget ?? "target"), nothing is clicked"
        case .key:
            return "Proposed press \(action.keys ?? ""), nothing is pressed"
        case .type:
            return "Proposed type \(action.text ?? ""), nothing is typed"
        case .scroll:
            return "Proposed scroll \(action.direction?.rawValue ?? ""), nothing scrolls"
        case .drag:
            return "Proposed drawing, nothing is drawn"
        case .open:
            return "Proposed open \(action.app ?? ""), nothing opens"
        case .openURL:
            return "Proposed open \(action.label ?? action.text ?? ""), nothing opens"
        case .point:
            return "Pointing at \(action.label ?? action.visionTarget ?? "target"), nothing is clicked"
        case .highlight:
            return "Highlighting \(action.label ?? action.text ?? "text"), nothing is clicked"
        case .answer:
            return "Answer: \(action.text ?? "")"
        case .decline:
            return "Declined: \(action.text ?? "")"
        case .ask:
            return action.question ?? ""
        }
    }
}

/// The app icon for an `open` action: the running app's icon, falling back to
/// the installed bundle's icon when the app has not launched yet (or its icon
/// is not loaded) — so the preview shows the real icon instead of a
/// placeholder.
private func appIcon(named name: String, bundleId: String? = nil) -> NSImage? {
    if let running = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name }),
       let icon = running.icon {
        return icon
    }
    if let bundleId, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
        return NSWorkspace.shared.icon(forFile: url.path)
    }
    return nil
}

/// A notification-style banner for previews that carry no screen point
/// (open, open URL, press). It is headlined from Skyfall — orb and app name —
/// so it never reads as part of the target app, and it slides in when a new
/// proposal arrives (the pointer view re-creates it per proposal via `.id`).
private struct SkyfallNotificationBanner: View {
    let action: ProposedAction
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 12) {
            // Skyfall attribution: the orb and the app name.
            YonduHUDIcon(side: 24)
            Text("Yondu")
                .font(.callout.weight(.semibold))
            Divider()
                .frame(height: 18)
            actionContent
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: 460)
        .panelSurface(cornerRadius: 16)
        .background { PanelShadow(cornerRadius: 16) }
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared ? 0 : -14)
        .onAppear {
            withAnimation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.75)) {
                appeared = true
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Yondu notification: \(summary)")
    }

    private var summary: String {
        switch action.kind {
        case .open: return "Open \(action.label ?? "")"
        case .openURL: return "Open \(action.text ?? action.label ?? "")"
        case .key: return "Press \(action.keys ?? "")"
        case .scroll: return scrollText
        case .drag: return "Draw"
        case .type: return "Type \(action.text ?? "")"
        default: return action.label ?? ""
        }
    }

    private var scrollText: String {
        let base = "Scroll \(action.direction?.rawValue ?? "")"
        return (action.amount ?? 1) > 1 ? "\(base) ×\(action.amount ?? 1)" : base
    }

    @ViewBuilder
    private var actionContent: some View {
        switch action.kind {
        case .open:
            HStack(spacing: 8) {
                if let icon = appIcon(named: action.app ?? "", bundleId: action.appBundleId) {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 26, height: 26)
                }
                Text("Open \(action.label ?? "")")
                    .font(.callout)
            }
        case .openURL:
            HStack(spacing: 8) {
                Image(systemName: "link")
                    .font(.system(size: 15, weight: .medium))
                Text("Open \(action.text ?? action.label ?? "")")
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        case .key:
            HStack(spacing: 8) {
                Text("Press")
                    .font(.callout)
                PanelFill()
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .frame(width: 44, height: 26)
                    .overlay {
                        Text(action.keys ?? "")
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(.separator, lineWidth: Contrast.separatorLineWidth)
                    }
            }
        case .scroll:
            HStack(spacing: 8) {
                Image(systemName: action.direction == .up ? "arrow.up" : "arrow.down")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text(scrollText)
                    .font(.callout)
            }
        case .type:
            HStack(spacing: 8) {
                Image(systemName: "text.bubble")
                    .font(.system(size: 15, weight: .medium))
                Text("Type \"\(action.text ?? "")\"")
                    .font(.callout)
            }
        default:
            Text(action.label ?? "")
                .font(.callout)
        }
    }
}

struct LabelChipView: View {
    var text: String

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(PanelFill().clipShape(Capsule()))
            .overlay {
                Capsule().strokeBorder(.separator, lineWidth: Contrast.separatorLineWidth)
            }
            .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
    }
}

// MARK: - Materials

/// An app/snapshot override for the system Reduce Transparency setting (the
/// system key path is read-only in the SDK, so the override rides beside it).
private struct ReduceTransparencyOverrideKey: EnvironmentKey {
    static let defaultValue = false
}

/// Snapshot mode: `ImageRenderer` has no window behind the view, so system
/// materials come out grey. The harness sets this and swaps the materials for
/// an equivalent translucent fill, over a desktop-like backdrop, so the PNGs
/// look like the running app. The live app never sets it.
private struct SnapshotSurfaceKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var skyfallReduceTransparency: Bool {
        get { self[ReduceTransparencyOverrideKey.self] }
        set { self[ReduceTransparencyOverrideKey.self] = newValue }
    }

    var skyfallSnapshotSurface: Bool {
        get { self[SnapshotSurfaceKey.self] }
        set { self[SnapshotSurfaceKey.self] = newValue }
    }
}

/// System Settings › Accessibility › Display › Increase Contrast. SwiftUI
/// has no environment key for it, so the preference domain is read once per
/// process; under Increase Contrast the separators draw one point thick
/// instead of half a point.
private enum Contrast {
    static let enabled: Bool = {
        guard let value = CFPreferencesCopyAppValue(
            "highContrastMode" as CFString,
            "com.apple.universalaccess" as CFString
        ) as? Int else { return false }
        return value != 0
    }()

    static var separatorLineWidth: CGFloat { enabled ? 1.0 : 0.5 }
}

/// The panel surface: Liquid Glass with a wash of white in Light and black in
/// Dark over it, so what is behind shows faintly and the text stays readable.
/// A solid window background under Reduce Transparency; in snapshot mode the
/// translucent fill that stands in for the glass in ImageRenderer.
private struct PanelSurface: View {
    var cornerRadius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.skyfallReduceTransparency) private var overrideReduceTransparency
    @Environment(\.skyfallSnapshotSurface) private var snapshotSurface
    @Environment(\.colorScheme) private var colorScheme

    private var reduceTransparency: Bool { systemReduceTransparency || overrideReduceTransparency }

    /// How much of the wash covers the glass.
    private static let wash = 0.4

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency {
            shape.fill(Color(nsColor: .windowBackgroundColor)).overlay { outline(shape) }
        } else if snapshotSurface {
            shape.fill(PanelSurface.snapshotFill(colorScheme: colorScheme)).overlay { outline(shape) }
        } else {
            shape.fill((colorScheme == .dark ? Color.black : .white).opacity(Self.wash))
                .background { Color.clear.glassEffect(.regular, in: shape) }
                // The glass lights its own edge.
                .overlay { if Contrast.enabled { outline(shape) } }
                // Nothing of the glass outside the shape: the panel would cut it off.
                .clipShape(shape)
        }
    }

    private func outline(_ shape: RoundedRectangle) -> some View {
        shape.strokeBorder(.separator, lineWidth: Contrast.separatorLineWidth)
    }

    /// White ~85% in Light, dark ~80% in Dark: the look without a window to blur.
    static func snapshotFill(colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? Color(white: 0.13).opacity(0.80) : Color.white.opacity(0.85)
    }
}

/// What lifts a surface off the screen. Drawn only around the shape: under the
/// glass it would show through. It reaches up to `margin` past its frame, and a
/// panel that ends sooner cuts it off into a faint rectangle.
struct PanelShadow: View {
    static let margin: CGFloat = 56

    var cornerRadius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            shape.fill(.black.opacity(0.32)).blur(radius: 16).offset(y: 8)
            shape.fill(.black.opacity(0.20)).blur(radius: 3).offset(y: 1)
        }
        .mask {
            Rectangle()
                .padding(-Self.margin)
                .overlay { shape.blendMode(.destinationOut) }
                .compositingGroup()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Glass, or a solid background under Reduce Transparency.
    func panelSurface(cornerRadius: CGFloat) -> some View {
        background { PanelSurface(cornerRadius: cornerRadius) }
    }
}

/// A material fill for small shapes (the card arrow, label chips, keys) that clip a panel-material background.
struct PanelFill: View {
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.skyfallReduceTransparency) private var overrideReduceTransparency
    @Environment(\.skyfallSnapshotSurface) private var snapshotSurface
    @Environment(\.colorScheme) private var colorScheme

    private var reduceTransparency: Bool { systemReduceTransparency || overrideReduceTransparency }

    var body: some View {
        Rectangle()
            .fill(
                reduceTransparency ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor))
                : snapshotSurface ? AnyShapeStyle(PanelSurface.snapshotFill(colorScheme: colorScheme))
                : AnyShapeStyle(.thickMaterial)
            )
    }
}

/// The card's down-pointing arrow.
struct CardArrowShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

extension Color {
    /// Green for completed-step captions with enough contrast for small text on
    /// the panel material: a darker green in Light, the system green in Dark.
    static let completedStepLabel = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
            ? .systemGreen
            : NSColor(srgbRed: 0.10, green: 0.50, blue: 0.22, alpha: 1)
    })
}
