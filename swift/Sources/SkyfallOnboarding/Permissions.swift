import AVFoundation
import ApplicationServices
import AppKit
import ScreenCaptureKit
import Foundation
import SkyfallCore

// ---------------------------------------------------------------------------
// Permissions — the three grants Skyfall needs, checked live so the step's
// checkmarks update as the user flips them in System Settings.
//
//   Accessibility    required (control the machine)
//   Screen Recording required (see the screen)
//   Microphone       optional (voice requests)
//
// Screen Recording needs a relaunch to take effect; the step offers one.
// ---------------------------------------------------------------------------

public struct PermissionSnapshot: Sendable {
    public var accessibility: Bool
    public var screenRecording: Bool
    public var microphone: Bool

    /// The grants that block finishing: accessibility and screen recording.
    public var isSatisfied: Bool { accessibility && screenRecording }

    public init(accessibility: Bool, screenRecording: Bool, microphone: Bool) {
        self.accessibility = accessibility
        self.screenRecording = screenRecording
        self.microphone = microphone
    }
}

public final class Permissions: @unchecked Sendable {
    // MARK: Checks

    public func snapshot() -> PermissionSnapshot {
        PermissionSnapshot(
            accessibility: AccessibilityAccess.isGrantedForAllApps(),
            screenRecording: CGPreflightScreenCaptureAccess(),
            microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        )
    }

    // MARK: Requests

    /// Ask for Accessibility: the system dialog first, and the Settings pane
    /// when that dialog does not come up (macOS 27.3 shows none to apps
    /// without Apple's assistive entitlement). macOS does not say whether it
    /// showed one, so look for its window. Asking again goes straight to the pane: every further
    /// prompt would only queue one more copy of the dialog.
    @MainActor
    public func requestAccessibility() async {
        if !accessibilityRequested {
            accessibilityRequested = true
            promptForAccessibility()
            for _ in 0..<dialogPolls {
                try? await Task.sleep(for: dialogPollInterval)
                if isAccessibilityDialogVisible() || isAccessibilityTrusted() { return }
            }
        }
        openAccessibilitySettings()
    }

    @MainActor private var accessibilityRequested = false

    // The system's side of the request, replaced in tests.
    var dialogPollInterval: Duration = .milliseconds(200)
    /// Short on 27.3, where no dialog is expected and the click should answer.
    var dialogPolls = AccessibilityAccess.isSplit ? 2 : 10
    var isAccessibilityTrusted: () -> Bool = { AccessibilityAccess.isGrantedForAllApps() }
    var promptForAccessibility: () -> Void = { AccessibilityAccess.requestForAllApps() }
    /// The dialog belongs to a system helper; window owner names are readable
    /// without any permission.
    var isAccessibilityDialogVisible: () -> Bool = {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return windows.contains { $0[kCGWindowOwnerName as String] as? String == "universalAccessAuthWarn" }
    }
    var openPane: (String) -> Void = { NSWorkspace.shared.open(URL(string: $0)!) }

    /// Ask macOS to register Skyfall for screen capture.
    ///
    /// `CGRequestScreenCaptureAccess()` alone no longer registers an app on
    /// recent macOS (observed: no prompt and no entry in "Screen & System
    /// Audio Recording" for this menu-bar app). Asking ScreenCaptureKit for
    /// shareable content is what makes TCC show its prompt and add Skyfall
    /// to the list, so do both. The system prompt carries its own "Open
    /// System Settings" button; opening the pane ourselves would cover it.
    /// The grant only applies after a relaunch (`CGPreflightScreenCaptureAccess`
    /// is cached per process).
    public func requestScreenRecording() {
        _ = CGRequestScreenCaptureAccess()
        Task.detached(priority: .userInitiated) {
            _ = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        }
    }

    /// Prompt for the microphone (AVCaptureDevice's own dialog).
    public func requestMicrophone() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    // MARK: Panes

    /// What to do in the Accessibility pane. The one in 27.3 has no switches
    /// and does not list an app before it is added.
    static func accessibilitySteps(isSplit: Bool = AccessibilityAccess.isSplit) -> String {
        isSplit
            ? "In System & App Protection Override, click + and choose Skyfall. If macOS asks how much access to give, choose Override System Protections. Then click OK next to every item and Allow. Access to only some apps is not enough."
            : "macOS lists this as Device Control and Data Access. Turn on Skyfall there. If it is missing, click + and add Skyfall.app; if it is on but not detected, remove it with − and add it again."
    }

    public func openAccessibilitySettings() {
        openPane("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    public func openScreenRecordingSettings() {
        openPane("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    public func openMicrophoneSettings() {
        openPane("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    }

    // MARK: Relaunch

    /// Relaunch Skyfall (screen recording grants apply on the next launch).
    /// Without a new instance macOS only activates this one, which then
    /// quits and never comes back; quit once the new one has started.
    @MainActor
    public func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(
            at: Bundle.main.bundleURL, configuration: configuration
        ) { _, error in
            guard error == nil else { return }
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }
}
