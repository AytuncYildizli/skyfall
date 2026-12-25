import AppKit
import ApplicationServices
import CoreImage
import Foundation
import ScreenCaptureKit

// ---------------------------------------------------------------------------
// TargetReader — the target chip's content: frontmost app, focused window
// title, and a small window thumbnail via ScreenCaptureKit.
//
// The read is the cheap half only — the app, its pid, icon and window title —
// so the chip goes out with the request and the decision never waits for a
// capture. The thumbnail is a separate call (`thumbnail(pid:)`), started
// alongside the decision and sent as an updated `.target` when it lands.
//
// The thumbnail is skipped (chip kept) when Screen Recording permission is
// missing: `SCShareableContent.current` then reports no windows for the app,
// and the capture never produces a frame.
// ---------------------------------------------------------------------------

public enum TargetReader {
    /// Read the frontmost application's icon, name and focused window title.
    /// No thumbnail: the decision path sends the chip immediately and the
    /// thumbnail arrives later as an updated `.target` (or never).
    /// `excludePid` skips Skyfall's own panels when they somehow end up
    /// frontmost.
    public static func read(excludePid: Int32? = nil) async -> TargetInfo {
        var app: NSRunningApplication? = NSWorkspace.shared.frontmostApplication
        if let excludePid, app?.processIdentifier == excludePid {
            // Skyfall can be frontmost only transiently: the request field's
            // focus hand-off re-activates the previous app asynchronously
            // after the field closes. Wait for the frontmost app to settle
            // before falling back — pinning the request to an arbitrary
            // running app would fail live verification with "the front app
            // changed" as soon as the real app is frontmost again.
            app = await settledFrontmost(excluding: excludePid)
            if app?.processIdentifier == excludePid {
                app = fallbackApp(excluding: excludePid)
            }
        }
        guard let app else {
            return TargetInfo(appName: "unknown", pid: 0)
        }
        let pid = Int32(app.processIdentifier)
        return TargetInfo(
            appName: app.localizedName ?? "unknown",
            pid: pid,
            icon: app.icon,
            // Raced against a short deadline: an unresponsive app's AX server
            // must not stall the request pipeline — the chip simply loses the
            // optional title.
            location: await race(seconds: 0.5) { windowTitle(pid: pid) }
        )
    }

    /// `work` against a deadline; whichever finishes first wins, the other is
    /// left to finish on its own.
    private static func race<T: Sendable>(
        seconds: Double, _ work: @escaping @Sendable () async -> T?
    ) async -> T? {
        await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            let once = ResumeOnce<T>()
            Task.detached { once.resume(continuation, await work()) }
            Task.detached {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                once.resume(continuation, nil)
            }
        }
    }

    /// Poll the frontmost application briefly while Skyfall's own pid is
    /// frontmost, returning as soon as another app takes over (the request
    /// field's focus hand-off) or the wait elapses.
    private static func settledFrontmost(excluding pid: Int32) async -> NSRunningApplication? {
        for _ in 0..<10 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            let current = NSWorkspace.shared.frontmostApplication
            if current?.processIdentifier != pid { return current }
        }
        return NSWorkspace.shared.frontmostApplication
    }

    /// A regular, non-terminal app other than the excluded one, for when the
    /// frontmost application turns out to be Skyfall itself.
    static func fallbackApp(excluding pid: Int32) -> NSRunningApplication? {
        for app in NSWorkspace.shared.runningApplications {
            guard app.processIdentifier != pid, app.activationPolicy == .regular else { continue }
            guard app.localizedName != nil else { continue }
            return app
        }
        return nil
    }

    // MARK: Window title

    /// The focused (or first) window's title, e.g. "Desktop".
    static func windowTitle(pid: Int32) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let appRef = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appRef, AXActions.messagingTimeout)
        func title(of window: AXUIElement) -> String? {
            AXUIElementSetMessagingTimeout(window, AXActions.messagingTimeout)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, "AXTitle" as CFString, &value) == .success,
                CFGetTypeID(value as CFTypeRef?) == CFStringGetTypeID()
            else { return nil }
            let title = (value as! CFString) as String
            return title.trimmingCharacters(in: .whitespaces).isEmpty ? nil : title
        }
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(appRef, "AXFocusedWindow" as CFString, &value) == .success,
            CFGetTypeID(value as CFTypeRef?) == AXUIElementGetTypeID()
        {
            let window = value as! AXUIElement
            if let title = title(of: window) { return title }
        }
        if AXUIElementCopyAttributeValue(appRef, "AXWindows" as CFString, &value) == .success,
            let windows = value as? [AXUIElement]
        {
            for window in windows where title(of: window) != nil {
                return title(of: window)
            }
        }
        return nil
    }

    /// The web page the app's focused window shows.
    static func pageAddress(pid: Int32) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, AXActions.messagingTimeout)
        var window: CFTypeRef?
        var document: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success,
            let window, CFGetTypeID(window) == AXUIElementGetTypeID(),
            AXUIElementCopyAttributeValue(window as! AXUIElement, kAXDocumentAttribute as CFString, &document) == .success,
            let address = document as? String, address.hasPrefix("http")
        else { return nil }
        return address
    }

    // MARK: Thumbnail

    static func thumbnail(pid: Int32, maxWidth: CGFloat = 320) async -> NSImage? {
        guard let content = try? await SCShareableContent.current else { return nil }
        let candidates = content.windows.filter { window in
            window.owningApplication?.processID == pid
        }
        guard let window = candidates.max(by: {
            $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height
        }) else {
            return nil
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let frame = window.frame
        let ratio = min(1, maxWidth / CGFloat(frame.width))
        config.width = max(1, Int(CGFloat(frame.width) * ratio))
        config.height = max(1, Int(CGFloat(frame.height) * ratio))
        config.showsCursor = false
        return await withCheckedContinuation { continuation in
            let once = ResumeOnce<NSImage>()
            let delegate = ThumbnailStreamDelegate { image in
                once.resume(continuation, image)
            }
            do {
                let stream = SCStream(filter: filter, configuration: config, delegate: delegate)
                delegate.stream = stream
                try stream.addStreamOutput(delegate, type: .screen, sampleHandlerQueue: .global())
                // SCStream is not Sendable; the box carries it across the
                // detached-task boundary (capture-by-value of the local would
                // not type-check under region isolation).
                let box = StreamBox(stream)
                Task.detached(priority: .userInitiated) {
                    do {
                        try await box.stream.startCapture()
                        // If no frame arrives (permission granted but the
                        // window is off-screen, for example), give up after
                        // two seconds.
                        Task.detached {
                            try? await Task.sleep(nanoseconds: 2_000_000_000)
                            once.resume(continuation, nil)
                            try? await box.stream.stopCapture()
                        }
                    } catch {
                        once.resume(continuation, nil)
                    }
                }
            } catch {
                once.resume(continuation, nil)
            }
        }
    }
}

/// Carries an SCStream across the detached-task boundary.
private final class StreamBox: @unchecked Sendable {
    let stream: SCStream

    init(_ stream: SCStream) {
        self.stream = stream
    }
}

/// Resumes a checked continuation at most once (frame vs timeout race).
private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false

    func resume(_ continuation: CheckedContinuation<T?, Never>, _ value: T?) {
        lock.lock()
        let first = !taken
        taken = true
        lock.unlock()
        if first { continuation.resume(returning: value) }
    }
}

/// Collects the first frame of an SCStream and stops.
private final class ThumbnailStreamDelegate: NSObject, SCStreamDelegate, SCStreamOutput {
    weak var stream: SCStream?
    private let onFrame: (NSImage) -> Void
    private let done = NSLock()
    private var finished = false

    init(onFrame: @escaping (NSImage) -> Void) {
        self.onFrame = onFrame
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        done.lock()
        if finished {
            done.unlock()
            return
        }
        finished = true
        done.unlock()
        defer { stream.stopCapture() }
        guard let pixelBuffer = sampleBuffer.imageBuffer else { return }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cgImage = CIContext().createCGImage(ciImage, from: ciImage.extent) else { return }
        onFrame(NSImage(cgImage: cgImage, size: .zero))
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {}
}