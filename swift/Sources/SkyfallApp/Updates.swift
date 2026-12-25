import AppKit
import AppUpdater
import Combine
import SwiftUI

// ---------------------------------------------------------------------------
// Updates — a newer version on GitHub, offered in a small window
//
// Checking is automatic (Settings turns it off); installing takes a click.
// AppUpdater downloads the DMG, accepts only the same Developer ID and bundle
// id as the running app, tries the new version and puts the old one back when
// it does not start.
// ---------------------------------------------------------------------------

/// A newer version. `prepare` downloads and verifies it, and returns the step
/// that replaces the app and relaunches.
struct FoundUpdate {
    var version: String
    var prepare: @MainActor () async throws -> (@MainActor () async throws -> Void)
}

@MainActor
final class UpdateModel: ObservableObject {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(String)
        case installing(String)
        case failed(String)
    }

    nonisolated static let repository = (owner: "PycKamil", name: "skyfall")
    static let checksKey = "skyfall.checksForUpdates"

    @Published private(set) var state: State = .idle
    /// The version on offer, also after "Later".
    @Published private(set) var available: String?

    /// Stop everything the app is doing; the old copy is about to go.
    var beforeInstall: (() -> Void)?
    /// The old version stays: pick up where `beforeInstall` stopped.
    var installFailed: (() -> Void)?

    private let find: @MainActor () async throws -> FoundUpdate?
    private var found: FoundUpdate?

    init(find: @escaping @MainActor () async throws -> FoundUpdate?) {
        self.find = find
    }

    static func gitHub() -> UpdateModel {
        let updater = AppUpdater(owner: repository.owner, repo: repository.name)
        return UpdateModel {
            guard let update = try await updater.check() else { return nil }
            return FoundUpdate(version: update.version) {
                let prepared = try await update.prepareInstallation()
                return { try await prepared.installAndRelaunch() }
            }
        }
    }

    static var checksAutomatically: Bool {
        get { UserDefaults.standard.object(forKey: checksKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: checksKey) }
    }

    static var installedVersion: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    private var isBusy: Bool {
        switch state {
        case .checking, .installing: return true
        default: return false
        }
    }

    /// Look for a newer version. A quiet check reports only a version it
    /// found: being offline is nothing to tell anybody.
    func check(quietly: Bool = false) async {
        guard !isBusy else { return }
        if !quietly { state = .checking }
        do {
            let update = try await find()
            // An installation or a check asked for meanwhile goes first.
            if quietly, isBusy { return }
            found = update
            available = update?.version
            if let update {
                state = .available(update.version)
            } else if !quietly {
                state = .upToDate
            } else if case .available = state {
                // Withdrawn. Any other state may be on screen as an answer.
                state = .upToDate
            }
        } catch {
            if !quietly { state = .failed(error.localizedDescription) }
        }
    }

    func install() async {
        guard !isBusy, let update = found else { return }
        // One use only: a second try starts with a new check.
        found = nil
        state = .installing(update.version)
        var stopped = false
        do {
            let replace = try await update.prepare()
            beforeInstall?()
            stopped = true
            try await replace()
        } catch {
            if stopped { installFailed?() }
            state = .failed(error.localizedDescription)
        }
    }
}

struct UpdateView: View {
    @ObservedObject var model: UpdateModel
    let close: () -> Void

    static let releases = URL(
        string: "https://github.com/\(UpdateModel.repository.owner)/\(UpdateModel.repository.name)/releases/latest"
    )!

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 10)
                HStack(spacing: 8) { buttons }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(18)
        .frame(width: 400)
    }

    private var title: String {
        switch model.state {
        case .idle, .checking: return "Checking for updates…"
        case .upToDate: return "Skyfall is up to date"
        case .available(let version): return "Skyfall \(version) is available"
        case .installing(let version): return "Updating to Skyfall \(version)…"
        case .failed: return "The update didn't work"
        }
    }

    private var detail: String {
        let installed = UpdateModel.installedVersion.map { "You have \($0)." } ?? ""
        switch model.state {
        case .idle, .checking: return "Asking GitHub for the latest version."
        case .upToDate: return installed
        case .available: return "\(installed) Your settings and models stay as they are."
        case .installing: return "Skyfall restarts by itself when it is done."
        case .failed(let reason): return "\(reason) You can also download the new version yourself."
        }
    }

    @ViewBuilder private var buttons: some View {
        switch model.state {
        case .idle, .checking, .installing:
            ProgressView().controlSize(.small)
        case .upToDate:
            Spacer()
            Button("OK", action: close).keyboardShortcut(.defaultAction)
        case .available:
            Link("What's New", destination: Self.releases)
            Spacer()
            Button("Later", action: close)
            Button("Update and Relaunch") { Task { await model.install() } }
                .buttonStyle(.borderedProminent)
        case .failed:
            Link("Open Download Page", destination: Self.releases)
            Spacer()
            Button("Close", action: close)
            Button("Try Again") { Task { await model.check() } }
        }
    }
}

/// The update window and the daily check. The window never takes the focus by
/// itself: whoever is typing keeps typing.
@MainActor
final class UpdateController {
    let model: UpdateModel
    private var panel: NSPanel?
    private var checks: Task<Void, Never>?
    /// The version the window already came up for since launch.
    private var offered: String?

    init(model: UpdateModel) {
        self.model = model
    }

    /// Soon after launch, then once a day.
    func startAutomaticChecks(isIdle: @escaping @MainActor () -> Bool) {
        checks = Task { [weak self] in
            var last: Date?
            try? await Task.sleep(for: .seconds(10))
            while !Task.isCancelled {
                if UpdateModel.checksAutomatically,
                   last.map({ Date().timeIntervalSince($0) >= 24 * 3600 }) ?? true {
                    last = Date()
                    await self?.model.check(quietly: true)
                    await self?.offer(when: isIdle)
                }
                try? await Task.sleep(for: .seconds(900))
            }
        }
    }

    private func offer(when isIdle: @MainActor () -> Bool) async {
        guard let version = model.available, version != offered else { return }
        while !isIdle() {
            try? await Task.sleep(for: .seconds(5))
            if Task.isCancelled { return }
        }
        // It may have been answered from the menu meanwhile.
        guard case .available = model.state, panel?.isVisible != true else { return }
        offered = version
        show()
    }

    /// From the menu or Settings.
    func checkNow() {
        switch model.state {
        case .available, .installing, .checking: break
        case .idle, .upToDate, .failed: Task { await model.check() }
        }
        offered = model.available
        show()
        panel?.makeKey()
    }

    private func show() {
        let panel = panel ?? makePanel()
        self.panel = panel
        if !panel.isVisible, let screen = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(
                x: screen.maxX - panel.frame.width - 16, y: screen.maxY - 16
            ))
        }
        panel.orderFrontRegardless()
    }

    private func makePanel() -> NSPanel {
        let host = NSHostingController(
            rootView: UpdateView(model: model, close: { [weak self] in self?.panel?.close() })
        )
        host.sizingOptions = .preferredContentSize
        let panel = NSPanel(contentViewController: host)
        panel.styleMask = [.titled, .closable, .nonactivatingPanel, .fullSizeContentView]
        panel.title = "Skyfall Update"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        host.view.layoutSubtreeIfNeeded()
        panel.setContentSize(host.view.fittingSize)
        return panel
    }
}
