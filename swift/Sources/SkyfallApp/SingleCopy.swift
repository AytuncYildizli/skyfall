import AppKit
import Foundation

// ---------------------------------------------------------------------------
// SingleCopy — one Skyfall at a time
//
// Two copies would both listen and click, and the second would take the
// agents' socket from the first. The first copy holds a file lock, which the
// system lets go when it quits or crashes. A later copy starts nothing, waits a
// moment and quits. The wait is for a relaunch and for an update: there the new
// copy starts while the old one is still running.
// ---------------------------------------------------------------------------

@MainActor
final class SingleCopy {
    static let shared = SingleCopy()

    private let url: URL
    private let olderCopy: () -> pid_t?
    private var fd: Int32?

    init(url: URL = SingleCopy.defaultURL, olderCopy: @escaping () -> pid_t? = SingleCopy.runningOlderCopy) {
        self.url = url
        self.olderCopy = olderCopy
    }

    deinit {
        if let fd { close(fd) }
    }

    nonisolated static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Skyfall/running.lock")
    }

    /// True when this is the only copy, from now until it quits.
    func claim() -> Bool {
        takeLock() && olderCopy() == nil
    }

    /// `claim`, tried again for a while.
    func claim(within limit: Duration) async -> Bool {
        let end = ContinuousClock.now + limit
        while !claim() {
            if ContinuousClock.now >= end { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }

    /// The copy that is in the way.
    var other: pid_t? {
        if let older = olderCopy() { return older }
        guard fd == nil, let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func takeLock() -> Bool {
        if fd != nil { return true }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        // Not passed on to child processes: they would keep the lock.
        let file = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        // No file, no lock: better two copies than none.
        guard file >= 0 else { return true }
        guard flock(file, LOCK_EX | LOCK_NB) == 0 else {
            let isHeld = errno == EWOULDBLOCK
            close(file)
            return !isHeld
        }
        let pid = Array("\(getpid())\n".utf8)
        ftruncate(file, 0)
        _ = pwrite(file, pid, pid.count, 0)
        fd = file
        return true
    }

    /// Versions up to 0.2.7 hold no lock. Only a copy that started earlier
    /// counts, so that two copies never both give way.
    nonisolated static func runningOlderCopy() -> pid_t? {
        guard let id = Bundle.main.bundleIdentifier, let mine = startTime(of: getpid()) else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .map(\.processIdentifier)
            .first { pid in
                guard pid != getpid(), let started = startTime(of: pid) else { return false }
                return started < mine
            }
    }

    nonisolated static func startTime(of pid: pid_t) -> Double? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let start = info.kp_proc.p_starttime
        return Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
    }

    /// Say why nothing opens, and quit.
    func giveWay() -> Never {
        let place = other.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleURL?.path }
        let text = "Skyfall is already running" + (place.map { " from \($0)" } ?? "") + "."
        FileHandle.standardError.write(Data("\(text)\n".utf8))
        // Opened by a person, not by a script or an update.
        if getppid() == 1 {
            let alert = NSAlert()
            alert.messageText = "Skyfall is already running"
            alert.informativeText = (place.map { "It runs from \($0). " } ?? "")
                + "To use this copy, first quit the other one from the menu bar."
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
        exit(1)
    }
}
