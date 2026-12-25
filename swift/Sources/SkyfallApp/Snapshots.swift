import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import SkyfallCore
import SkyfallOnboarding
import SkyfallSession

// ---------------------------------------------------------------------------
// Snapshot harness — ImageRenderer renders the views (no screen recording
// needed) into bench/gui/. One PNG per state, named by state.
//
// SkyfallApp --snapshots [dir]   (default: <repo>/bench/gui)
// SkyfallApp --onboarding-snapshots [dir]
//                                 (default: <repo>/bench/gui; writes
//                                 onboarding/<step>-<appearance>.png)
// ---------------------------------------------------------------------------

@MainActor
enum Snapshots {
    @MainActor
    static func renderAll(to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let demo = DemoSession.mockSnapshot(elapsed: 28)

        try render(barAndCard(demo), to: dir, name: "demo-light")
        try render(barAndCard(demo), to: dir, name: "demo-dark", dark: true)

        // Idle: the collapsed orb.
        try render(SkyfallOrbView(state: .micMuted).frame(width: 80, height: 80), to: dir, name: "idle-orb")

        // The live mark: the voice meter at rising levels (large and at the
        // bar's size), then the muted and idle states.
        try render(markSheet(), to: dir, name: "mark-levels")

        // Listening: the mic is live, the bar is expanded, no request yet.
        var listening = SessionSnapshot()
        listening.state = .listening
        listening.micEnabled = true
        listening.inputLevel = 0.42
        listening.target = DemoSession.demoTarget()
        try render(SkyfallBarView(snapshot: listening), to: dir, name: "listening")

        // Model decision: the local model picked an element.
        let modelAction = ProposedAction(
            kind: .click, label: "Weather forecast",
            point: CGPoint(x: 960, y: 540), p: 0.97,
            needsConfirmation: false, stage: .model
        )
        var modelSnapshot = DemoSession.mockSnapshot(elapsed: 12)
        modelSnapshot.progress = 0.6
        modelSnapshot.steps = [
            Step(title: "Understand", status: .completed),
            Step(title: "Find target", status: .current, detail: "model"),
        ]
        modelSnapshot.proposedAction = modelAction
        try render(barAndCard(modelSnapshot), to: dir, name: "model-decision")

        // The pointer preview for that decision: ring + label, on the
        // click-through panel's canvas.
        try render(
            PointerPreviewView(action: modelAction, canvasPoint: CGPoint(x: 320, y: 120))
                .frame(width: 760, height: 240),
            to: dir, name: "model-decision-pointer"
        )

        // The cursor: every style over the phases of an action and at the
        // corner of the screen, then its Settings tab.
        try render(cursorSheet(), to: dir, name: "cursor-styles")
        for dark in [false, true] {
            for style in CursorStyle.allCases {
                var look = CursorLook()
                look.style = style
                try renderInWindow(
                    Form { CursorSections(look: .constant(look)) }.formStyle(.grouped),
                    size: NSSize(width: SettingsTab.width, height: SettingsTab.cursor.height), dark: dark,
                    to: dir, name: "settings-cursor-\(style.rawValue)-\(dark ? "dark" : "light")"
                )
            }
        }

        for dark in [false, true] {
            try renderInWindow(
                Form { PointingSections(pointing: .constant(PointingSettings(answers: dark))) }.formStyle(.grouped),
                size: NSSize(width: SettingsTab.width, height: SettingsTab.pointing.height), dark: dark,
                to: dir, name: "settings-pointing-\(dark ? "dark" : "light")"
            )
        }

        for dark in [false, true] {
            for mode in ListeningSections.modes {
                try renderInWindow(
                    Form {
                        Section { Toggle("Voice input", isOn: .constant(true)) }
                        ListeningSections(
                            activation: .constant(mode), nameAlone: .constant(dark), staysAwakeSeconds: .constant(0)
                        )
                    }.formStyle(.grouped),
                    size: NSSize(width: SettingsTab.width, height: 520), dark: dark,
                    to: dir, name: "settings-listening-\(mode.rawValue)-\(dark ? "dark" : "light")"
                )
            }
        }

        let agentsModel = AgentsModel()
        for dark in [false, true] {
            if dark {
                agentsModel.connected = [
                    ConnectedAgent(client: "Claude Code", folder: "skyfall", requests: 9, lastRequest: Date()),
                    ConnectedAgent(client: "Claude Code", folder: "website"),
                ]
                agentsModel.activity = [
                    AgentActivity(client: "Claude Code", what: "Click \u{201C}New Folder\u{201D}", state: .running),
                    AgentActivity(client: "Claude Code", what: "Read Finder", state: .done),
                ]
            }
            let limits = AgentLimits(
                readsOnly: true, apps: ["com.apple.Notes": "Notes", "com.apple.Safari": "Safari"],
                until: Date().addingTimeInterval(8 * 3600)
            )
            var agents = AgentSettings(isOn: dark)
            if dark { agents.setLimits(limits, for: "Claude Code") }
            try renderInWindow(
                AgentLimitsSheet(name: "Claude Code", limits: .constant(limits)),
                size: NSSize(width: 440, height: 440), dark: dark,
                to: dir, name: "agent-limits-\(dark ? "dark" : "light")"
            )
            try renderInWindow(
                Form {
                    AgentsSections(
                        agents: .constant(agents), model: agentsModel,
                        executable: "/Applications/Skyfall.app/Contents/MacOS/Skyfall"
                    )
                }.formStyle(.grouped),
                size: NSSize(width: SettingsTab.width, height: dark ? 1080 : SettingsTab.agents.height), dark: dark,
                to: dir, name: "settings-agents-\(dark ? "dark" : "light")"
            )
        }

        try renderInWindow(
            Form { CursorSections(look: .constant(CursorLook(tint: .orange, size: CursorLook.sizes.upperBound))) }
                .formStyle(.grouped),
            size: NSSize(width: SettingsTab.width, height: SettingsTab.cursor.height), dark: true,
            to: dir, name: "settings-cursor-large"
        )

        // The tabs with this Mac's own apps, voices and permissions.
        let settings = SettingsController()
        settings.models = try? OnboardingController(state: OnboardingState())
        for tab in [SettingsTab.general, .actions, .voice, .privacy] {
            for dark in [false, true] {
                try renderInWindow(
                    settings.snapshotView(tab), size: NSSize(width: SettingsTab.width, height: tab.height),
                    dark: dark, to: dir, name: "settings-\(tab.title.lowercased())-\(dark ? "dark" : "light")"
                )
            }
        }

        try renderInWindow(
            Form {
                EnginesSection(engines: EngineLabels(
                    loadedModel: "openai-compat(DeepSeek-V4.1-Flash-1214)", engine: .cloudSTT
                ))
            }
            .formStyle(.grouped),
            size: NSSize(width: SettingsTab.width, height: 140), dark: false, to: dir, name: "settings-engines"
        )

        for (name, words) in [("empty", [:]), ("filled", ["get hub": "GitHub", "duck line": "Dockline"])] {
            try renderInWindow(
                Form { SpeechCorrectionsSection(words: words) }.formStyle(.grouped),
                size: NSSize(width: SettingsTab.width, height: 260), dark: false,
                to: dir, name: "settings-corrections-\(name)"
            )
        }

        // The question about a new app, and the same action only shown.
        var permissionSnapshot = modelSnapshot
        permissionSnapshot.apply(.confirmDetails(ConfirmationDetails(
            action: "Click", target: "\"Weather forecast\"", app: "Safari")))
        permissionSnapshot.apply(.permissionRequest(
            AppPermissionRequest(bundleId: "com.apple.Safari", name: "Safari")))
        var agentSnapshot = permissionSnapshot
        agentSnapshot.apply(.requestedBy("Claude Code"))
        try renderInWindow(
            barAndCard(agentSnapshot), size: NSSize(width: 860, height: 400), dark: true, to: dir,
            name: "permission-agent"
        )
        var doubtSnapshot = modelSnapshot
        doubtSnapshot.apply(.requestedBy("Claude Code"))
        var doubtful = ConfirmationDetails(action: "Click", target: "\u{201C}Proceed\u{201D}", app: "Safari")
        doubtful.doubt = "Yondu is not sure this step is harmless. It may spend, send, delete or change something."
        doubtSnapshot.apply(.confirmDetails(doubtful))
        doubtSnapshot.apply(.confirmRequest)
        try renderInWindow(
            barAndCard(doubtSnapshot), size: NSSize(width: 860, height: 400), dark: true, to: dir,
            name: "confirm-doubt"
        )
        var shownSnapshot = modelSnapshot
        shownSnapshot.apply(.shownOnly)
        shownSnapshot.apply(.responseDone(.completed))
        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            try renderInWindow(barAndCard(permissionSnapshot), size: NSSize(width: 860, height: 380), dark: dark, to: dir, name: "permission-\(suffix)")
            try renderInWindow(barAndCard(shownSnapshot), size: NSSize(width: 860, height: 340), dark: dark, to: dir, name: "shown-only-\(suffix)")
        }

        // Vision fallback: the model missed, grounding proposed the point.
        let visionAction = ProposedAction(
            kind: .click, label: "weather forecast",
            point: CGPoint(x: 960, y: 540), p: nil,
            needsConfirmation: false, stage: .vision, visionTarget: "weather forecast"
        )
        var visionSnapshot = DemoSession.mockSnapshot(elapsed: 9)
        visionSnapshot.progress = 0.8
        visionSnapshot.steps = [
            Step(title: "Understand", status: .completed),
            Step(title: "Find target", status: .current, detail: "vision"),
        ]
        visionSnapshot.proposedAction = visionAction
        try render(barAndCard(visionSnapshot), to: dir, name: "vision-fallback")

        // The new action vocabulary: the pointer-borne kinds (keycap, type
        // bubble, scroll arrow, open icon) and the card-borne bodies (answer,
        // decline, ask).
        func pointerSnapshot(
            _ action: ProposedAction, steps: [Step], name: String
        ) throws {
            try render(
                PointerPreviewView(action: action, canvasPoint: CGPoint(x: 320, y: 120))
                    .frame(width: 760, height: 240),
                to: dir, name: name
            )
        }
        func cardSnapshot(
            _ action: ProposedAction, steps: [Step], name: String
        ) throws {
            var snapshot = DemoSession.mockSnapshot(elapsed: 10)
            snapshot.progress = 0.75
            snapshot.steps = steps
            snapshot.proposedAction = action
            try render(barAndCard(snapshot), to: dir, name: name)
        }

        let pressAction = ProposedAction(
            kind: .key, label: "⌘R", p: nil, needsConfirmation: false,
            stage: .rule, keys: "⌘R"
        )
        try pointerSnapshot(
            pressAction,
            steps: [
                Step(title: "Understand", status: .completed),
                Step(title: "Find target", status: .completed, detail: "rule"),
                Step(title: "⌘R", status: .current),
            ],
            name: "press-pointer"
        )

        let typeAction = ProposedAction(
            kind: .type, label: "Address", point: CGPoint(x: 320, y: 120), p: nil,
            needsConfirmation: false, stage: .rule, text: "pizza"
        )
        try pointerSnapshot(
            typeAction,
            steps: [
                Step(title: "Understand", status: .completed),
                Step(title: "Find target", status: .completed, detail: "rule"),
                Step(title: "Type \"pizza\"", status: .current),
            ],
            name: "type-pointer"
        )

        let scrollAction = ProposedAction(
            kind: .scroll, point: CGPoint(x: 320, y: 120), p: nil,
            needsConfirmation: false, stage: .rule,
            direction: .down, amount: 3
        )
        try pointerSnapshot(
            scrollAction,
            steps: [
                Step(title: "Understand", status: .completed),
                Step(title: "Find target", status: .completed, detail: "rule"),
                Step(title: "Scroll down", status: .current),
            ],
            name: "scroll-pointer"
        )

        // A plain "scroll down" carries no target element, so it has no
        // screen point and renders as the Skyfall notification banner.
        let scrollNoTargetAction = ProposedAction(
            kind: .scroll, p: nil, needsConfirmation: false, stage: .rule,
            direction: .down, amount: 1
        )
        try pointerSnapshot(
            scrollNoTargetAction,
            steps: [
                Step(title: "Understand", status: .completed),
                Step(title: "Find target", status: .completed, detail: "rule"),
                Step(title: "Scroll down", status: .current),
            ],
            name: "scroll-banner"
        )

        let openAction = ProposedAction(
            kind: .open, label: "Calculator", p: nil,
            needsConfirmation: false, stage: .rule, app: "Calculator",
            appBundleId: "com.apple.calculator"
        )
        try pointerSnapshot(
            openAction,
            steps: [
                Step(title: "Understand", status: .completed),
                Step(title: "Find target", status: .completed, detail: "rule"),
                Step(title: "Open Calculator", status: .current),
            ],
            name: "open-pointer"
        )

        try cardSnapshot(
            ProposedAction(
                kind: .answer, p: nil, needsConfirmation: false, stage: .model,
                text: "The page shows a search for pizza."
            ),
            steps: [
                Step(title: "Understand", status: .completed),
                Step(title: "Find target", status: .completed, detail: "model"),
                Step(title: "Answer", status: .current),
            ],
            name: "answer-card"
        )

        try cardSnapshot(
            ProposedAction(
                kind: .decline, p: nil, needsConfirmation: false, stage: .rule,
                text: "TextEdit has nothing to reload."
            ),
            steps: [
                Step(title: "Understand", status: .completed),
                Step(title: "Find target", status: .completed, detail: "rule"),
                Step(title: "Decline", status: .current),
            ],
            name: "decline-card"
        )

        try cardSnapshot(
            ProposedAction(
                kind: .ask, p: nil, needsConfirmation: false, stage: .model,
                question: "Did you mean Search the web? Reply yes or no."
            ),
            steps: [
                Step(title: "Understand", status: .completed),
                Step(title: "Find target", status: .completed, detail: "model"),
                Step(title: "Ask", status: .current),
            ],
            name: "ask-card"
        )

        // Needs confirmation: the proposed action waits for an explicit yes.
        var confirmSnapshot = demo
        var confirmAction = demo.proposedAction!
        confirmAction.needsConfirmation = true
        confirmSnapshot.proposedAction = confirmAction
        confirmSnapshot.confirming = true
        try render(barAndCard(confirmSnapshot), to: dir, name: "needs-confirmation")

        // Error: inline in the status line, red, never a modal alert.
        var errorSnapshot = DemoSession.mockSnapshot(elapsed: 6)
        errorSnapshot.steps = [
            Step(title: "Understand", status: .completed),
            Step(title: "Find target", status: .current, detail: "vision"),
        ]
        errorSnapshot.proposedAction = nil
        errorSnapshot.statusText = "Screen capture failed"
        errorSnapshot.statusIsError = true
        try render(barAndCard(errorSnapshot), to: dir, name: "error")

        // Reduce Transparency: solid window background instead of material.
        try render(
            barAndCard(demo).environment(\.skyfallReduceTransparency, true),
            to: dir, name: "reduce-transparency"
        )

        // The 1440-wide composite: card above bar.
        try render(
            barAndCard(demo).frame(width: 1440, alignment: .center),
            to: dir, name: "composite-1440"
        )
    }

    @MainActor
    private static func cursorSheet() -> some View {
        let click = ProposedAction(
            kind: .click, label: "New Folder", point: .zero, p: nil, needsConfirmation: false, stage: .rule)
        let scroll = ProposedAction(
            kind: .scroll, point: .zero, p: nil, needsConfirmation: false, stage: .rule, direction: .down)
        let point = ProposedAction(
            kind: .point, label: "Share", point: .zero, p: nil, needsConfirmation: false, stage: .rule)
        let cells: [(ProposedAction, ActionPhase, CGPoint)] = [
            (click, .proposed, CGPoint(x: 60, y: 50)), (click, .performing, CGPoint(x: 60, y: 50)),
            (scroll, .performing, CGPoint(x: 60, y: 50)), (point, .proposed, CGPoint(x: 60, y: 50)),
            (click, .proposed, CGPoint(x: 290, y: 125)),
        ]
        return VStack(spacing: 8) {
            ForEach(CursorStyle.allCases, id: \.self) { style in
                HStack(spacing: 8) {
                    ForEach(cells.indices, id: \.self) { index in
                        PointerPreviewView(
                            action: cells[index].0, phase: cells[index].1, look: CursorLook(style: style),
                            canvasPoint: cells[index].2
                        )
                        .frame(width: 300, height: 140)
                        .border(.separator)
                    }
                }
            }
        }
        .padding(16)
    }

    /// Three deterministic beats from one request, rendered from the live
    /// SwiftUI panels with mock session data for the README animation.
    @MainActor
    private static func markSheet() -> some View {
        let levels = [0.0, 0.35, 0.65, 1.0]
        func frame(_ level: Double) -> MarkFrame {
            MarkFrame(level: level, phase: 0.9 + level * 1.3, amplitude: 0.11 + 0.36 * level)
        }
        return VStack(spacing: 16) {
            HStack(spacing: 16) {
                ForEach(levels, id: \.self) { level in
                    Canvas { context, size in MarkRenderer.draw(frame(level), in: &context, size: size) }
                        .frame(width: 120, height: 120)
                }
            }
            HStack(spacing: 16) {
                ForEach(levels, id: \.self) { level in
                    Canvas { context, size in MarkRenderer.draw(frame(level), in: &context, size: size) }
                        .frame(width: 30, height: 30)
                }
                SkyfallMarkView(activity: .muted).frame(width: 30, height: 30)
                SkyfallMarkView(activity: .idle).frame(width: 30, height: 30)
                SkyfallMarkView(activity: .idle).frame(width: 44, height: 44)
            }
        }
        .padding(24)
    }

    static func renderReadmeFrames(to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var understanding = DemoSession.mockSnapshot(elapsed: 2)
        understanding.steps = [
            Step(title: "Understand", status: .current),
            Step(title: "Find files", status: .upcoming),
            Step(title: "Create folder", status: .upcoming),
        ]
        understanding.progress = 0.18
        understanding.statusText = "Understanding the request"
        understanding.proposedAction = nil

        let finding = DemoSession.mockSnapshot(elapsed: 8)

        var confirm = DemoSession.mockSnapshot(elapsed: 12)
        confirm.steps = [
            Step(title: "Understand", status: .completed),
            Step(title: "Find files", status: .completed),
            Step(title: "Create folder", status: .current),
        ]
        confirm.progress = 1
        confirm.statusText = "Ready for your review"
        confirm.proposedAction = ProposedAction(
            kind: .click,
            label: "New Folder",
            point: CGPoint(x: 960, y: 540),
            p: 0.98,
            needsConfirmation: true,
            stage: .model
        )
        confirm.confirming = true

        let beats = [understanding, finding, confirm]
        for (index, snapshot) in beats.enumerated() {
            // In a window: ImageRenderer cannot draw the Confirm button.
            try renderInWindow(
                barAndCard(snapshot)
                    .frame(width: 860, height: 360, alignment: .bottom)
                    .padding(.bottom, 28),
                size: NSSize(width: 860, height: 388), dark: false, to: dir,
                name: String(format: "frame-%02d", index + 1)
            )
        }
        try ReadmeDemo.render(to: dir)
    }

    /// Onboarding: every step in Light and Dark, each on its own scratch
    /// defaults suite so the record never touches the real one. The steps
    /// before the rendered one are marked complete (the rail shows them
    /// done). The download step also renders mid-download and at the
    /// window's minimum size, where its button must still be visible.
    @MainActor
    static func renderOnboarding(to dir: URL) async throws {
        let onboarding = dir.appendingPathComponent("onboarding")
        try FileManager.default.createDirectory(at: onboarding, withIntermediateDirectories: true)
        // The download step's scan hashes whatever the model root holds;
        // point it at an empty scratch root so the snapshots show the
        // fresh-user state without hashing the real multi-GB model.
        let scratchModels = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("skyfall.snapshot-models")
        try FileManager.default.createDirectory(
            at: scratchModels, withIntermediateDirectories: true)
        setenv("SKYFALL_MODEL_PATH", scratchModels.path, 1)
        let regular = NSSize(width: 720, height: 600)
        let minimum = NSSize(width: 640, height: 500)
        for dark in [false, true] {
            for step in OnboardingStep.allCases {
                let stepName: String
                switch step {
                case .welcome: stepName = "welcome"
                case .download: stepName = "download"
                case .prepare: stepName = "prepare"
                case .permissions: stepName = "permissions"
                case .tryIt: stepName = "try-it"
                case .done: stepName = "done"
                }
                try await renderOnboardingStep(step, name: stepName, size: regular, dark: dark, to: onboarding)
            }
            try await renderOnboardingStep(
                .download, name: "download-minimum", size: minimum, dark: dark, parakeet: true, to: onboarding)
            try await renderOnboardingStep(
                .permissions, name: "permissions-needed", size: minimum, dark: dark, granted: false, to: onboarding)
            try await renderOnboardingStep(
                .download, name: "download-running", size: regular, dark: dark, downloading: true, to: onboarding)
        }
    }

    @MainActor
    private static func renderOnboardingStep(
        _ step: OnboardingStep, name: String, size: NSSize, dark: Bool,
        downloading: Bool = false, parakeet: Bool = false, granted: Bool = true, to dir: URL
    ) async throws {
        // A path, not a name: a named suite leaves a file in ~/Library/Preferences
        // even after its domain is removed.
        let suite = NSTemporaryDirectory() + "skyfall.onboarding.snapshot.\(name)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let state = OnboardingState(defaults: defaults)
        for prior in OnboardingStep.allCases where prior.rawValue < step.rawValue {
            state.markComplete(prior)
        }
        let controller = try OnboardingController(state: state)
        if parakeet {
            state.setAcceptedTerms(true)
            // Not setVoiceEngine: that also writes the app's real setting.
            state.includeVoice = true
            state.voiceEngine = .parakeet
        }
        var seed: [String: DownloadProgress] = [:]
        if downloading, let model = controller.lock.model.first {
            state.setAcceptedTerms(true)
            state.setDownloadStatus(.running(progress: nil), for: model.id)
            seed[model.id] = DownloadProgress(
                artifactID: model.id, received: model.bytes * 43 / 100, total: model.bytes,
                bytesPerSecond: 24_000_000, timeRemaining: nil
            )
        }
        let view = OnboardingRootView(
            state: state, controller: controller, startingStep: step,
            initialPermissions: PermissionSnapshot(
                accessibility: granted, screenRecording: granted, microphone: false),
            seedProgress: seed
        )
        // An offscreen window, not ImageRenderer: that one leaves scroll
        // views blank, which hid the download step from these snapshots.
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        let host = NSHostingView(rootView: view.environment(\.controlActiveState, .key))
        window.contentView = host
        window.setContentSize(size)
        host.layoutSubtreeIfNeeded()
        // Let onAppear's installed-model scan settle.
        try await Task.sleep(nanoseconds: 300_000_000)
        host.layoutSubtreeIfNeeded()
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { throw SnapshotsError.renderFailed(name) }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        window.close()
        let file = "\(name)-\(dark ? "dark" : "light")"
        guard let image = rep.cgImage,
              let composited = windowBackgroundComposited(under: image, dark: dark),
              let data = NSBitmapImageRep(cgImage: composited).representation(using: .png, properties: [:])
        else { throw SnapshotsError.renderFailed(file) }
        let url = dir.appendingPathComponent("\(file).png")
        try data.write(to: url)
        print("wrote \(url.path) (\(composited.width)×\(composited.height))")
    }

    /// For views holding AppKit controls, which ImageRenderer leaves blank.
    @MainActor
    static func renderInWindow(
        _ view: some View, size: NSSize, dark: Bool, to dir: URL, name: String
    ) throws {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: snapshotContent(
            view.frame(width: size.width, height: size.height), dark: dark))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // Two pixels a point, also when the main display has fewer.
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { throw SnapshotsError.renderFailed(name) }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        window.close()
        guard let image = rep.cgImage, let composited = backdropComposited(under: image),
              let data = NSBitmapImageRep(cgImage: composited).representation(using: .png, properties: [:])
        else { throw SnapshotsError.renderFailed(name) }
        try data.write(to: dir.appendingPathComponent("\(name).png"))
        print("wrote \(name).png")
    }

    /// Visual proof for the HUD and the Yaka arrow, which live panels hide
    /// from screen capture (`sharingType = .none`).
    @MainActor
    static func renderVisualProof(to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try render(
            SkyfallOrbView(state: .listening).frame(width: BarMorph.orbSide, height: BarMorph.orbSide).padding(12),
            to: dir, name: "folded-orb"
        )
        var bar = SessionSnapshot()
        bar.state = .listening
        bar.micEnabled = true
        bar.speechActive = true
        bar.inputLevel = 0.3
        let title = "(350) Can the NEW Porsche Cayenne HUMILIATE a 911 Turbo S? DRAG RACE - YouTube"
        bar.target = TargetInfo(
            appName: "Google Chrome", pid: 1,
            location: title + String(repeating: " · very long tab title", count: 30)
        )
        try render(SkyfallBarView(snapshot: bar).padding(16), to: dir, name: "bar-long-title")

        let flight = YakaFlight(start: CGPoint(x: 80, y: 300), end: CGPoint(x: 560, y: 90))
        let started = Date()
        for (name, elapsed, launchOnly) in [
            ("yaka-midflight", 0.5 * YakaFlight.flightSeconds, false),
            ("yaka-arrival", YakaFlight.flightSeconds + 0.08, false),
        ] {
            let shot = YakaShot(flight: flight, started: started, launchOnly: launchOnly)
            let view = Canvas { context, _ in
                YakaDrawing.draw(shot, at: started.addingTimeInterval(elapsed), in: &context)
            }
            .frame(width: 640, height: 380)
            try render(view, to: dir, name: name)
        }
    }

    /// Card above bar, the live stacking (the card anchors above the bar).
    private static func barAndCard(_ snapshot: SessionSnapshot) -> some View {
        VStack(spacing: 18) {
            SkyfallCardView(snapshot: snapshot)
            SkyfallBarView(snapshot: snapshot)
        }
    }

    /// What the rendered view composites over: ImageRenderer has no window
    /// and no desktop, so the snapshot would otherwise float on transparency.
    private enum SnapshotBackdrop {
        /// The desktop-like gradient the overlay panels float over.
        case desktop
        /// The standard window background the onboarding window's content
        /// sits on — the real onboarding window is a standard titled window,
        /// not a panel over the desktop.
        case window
    }

    /// The content the renderer sees: the snapshot-surface flag plus the
    /// appearance the Light/Dark snapshots render in.
    @MainActor
    private static func snapshotContent(
        _ view: some View, dark: Bool
    ) -> AnyView {
        AnyView(
            view
                .environment(\.skyfallSnapshotSurface, true)
                .environment(\.colorScheme, dark ? .dark : .light)
        )
    }

    @MainActor
    private static func render(
        _ view: some View, to dir: URL, name: String,
        dark: Bool = false, scale: CGFloat = 2,
        backdrop: SnapshotBackdrop = .desktop
    ) throws {
        // Semantic colors resolve against the process appearance and
        // ImageRenderer has no window, so pin the appearance around the
        // render (the environment alone does not reach NSColor bridging).
        let previousAppearance = NSApplication.shared.appearance
        NSApplication.shared.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        defer { NSApplication.shared.appearance = previousAppearance }
        let renderer = ImageRenderer(content: snapshotContent(view, dark: dark))
        renderer.scale = scale
        renderer.isOpaque = false
        guard let cgImage = renderer.cgImage else {
            throw SnapshotsError.renderFailed(name)
        }
        let composited: CGImage
        switch backdrop {
        case .desktop: composited = backdropComposited(under: cgImage) ?? cgImage
        case .window: composited = windowBackgroundComposited(under: cgImage, dark: dark) ?? cgImage
        }
        let rep = NSBitmapImageRep(cgImage: composited)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw SnapshotsError.renderFailed(name)
        }
        let url = dir.appendingPathComponent("\(name).png")
        try data.write(to: url)
        print("wrote \(url.path) (\(composited.width)×\(composited.height))")
    }

    /// A soft desktop-like gradient (grey-blue sky above, hill green below)
    /// composited under the rendered view, so the translucent snapshot fills
    /// read as frosted glass over a desktop, like the running app.
    private static func backdropComposited(under image: CGImage) -> CGImage? {
        let width = image.width, height = image.height
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let colors = [
            CGColor(colorSpace: space, components: [0.66, 0.70, 0.77, 1])!,
            CGColor(colorSpace: space, components: [0.81, 0.83, 0.86, 1])!,
            CGColor(colorSpace: space, components: [0.47, 0.56, 0.40, 1])!,
        ] as CFArray
        guard let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 0.55, 1]) else { return nil }
        // CG origin is bottom-left.
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: 0, y: CGFloat(height)), end: CGPoint(x: 0, y: 0),
            options: []
        )
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// The standard window background, resolved per appearance: the
    /// onboarding window's content view is transparent, so its content reads
    /// over `NSColor.windowBackgroundColor` — the snapshot fills the same
    /// color first and looks like the real standard window.
    private static func windowBackgroundComposited(under image: CGImage, dark: Bool) -> CGImage? {
        let width = image.width, height = image.height
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        // Resolve inside the drawing appearance: .cgColor outside it drops
        // back to the catalog default (white) in every appearance.
        var cgColor: CGColor = NSColor.windowBackgroundColor.cgColor
        appearance.performAsCurrentDrawingAppearance {
            cgColor = NSColor.windowBackgroundColor.cgColor
        }
        context.setFillColor(cgColor)
        context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        return context.makeImage()
    }
}

enum SnapshotsError: Error {
    case renderFailed(String)
}
