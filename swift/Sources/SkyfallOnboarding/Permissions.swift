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
            accessibility: AXIsProcessTrusted(),
            screenRecording: CGPreflightScreenCaptureAccess(),
            microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        )
    }

    // MARK: Requests

    /// Ask for Accessibility: the system dialog first, and the Settings pane
    /// when that dialog does not come up (reported on macOS 27.3.1, not
    /// reproduced on 27.2.1). macOS does not say whether it showed one, so
    /// look for its window. Asking again goes straight to the pane: every further
    /// prompt would only queue one more copy of the dialog.
    @MainActor
    public func requestAccessibility() async {
        if !accessibilityRequested {
            accessibilityRequested = true
            promptForAccessibility()
            for _ in 0..<10 {
                try? await Task.sleep(for: dialogPollInterval)
                if isAccessibilityDialogVisible() || isAccessibilityTrusted() { return }
            }
        }
        openAccessibilitySettings()
    }

    @MainActor private var accessibilityRequested = false

    // The system's side of the request, replaced in tests.
    var dialogPollInterval: Duration = .milliseconds(200)
    var isAccessibilityTrusted: () -> Bool = { AXIsProcessTrusted() }
    var promptForAccessibility: () -> Void = {
        // The literal is the C constant kAXTrustedCheckOptionPrompt; importing
        // it as a var would trip Swift 6's shared-mutable-state check.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }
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
