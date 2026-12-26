import AppKit
import Foundation
import SkyfallCore
import SkyfallOnboarding
import SkyfallSession

// ---------------------------------------------------------------------------
// SkyfallApp — the agent app (mock: GUI.png)
//
//   SkyfallApp                 live (RealSession)
//   SkyfallApp --mcp           relay between a coding agent (stdio) and the app
//   SkyfallApp --demo          scripted timeline (DemoSession)
//   SkyfallApp --snapshots     render bench/gui/*.png and exit
//   SkyfallApp --readme-frames render the README demo's mock PNG frames
//   SkyfallApp --focus-test    --demo + panel/focus assertions, then exit
//   SkyfallApp --dark          force Dark Mode (design review)
//   SkyfallApp --light         force Light Mode (design review)
//   SkyfallApp --allow-capture debug-only: log the panel frames for a capture
//                              script (panels are always capturable)
//   SkyfallApp --onboarding-autopilot debug-only: the scripted fresh-user
//                              onboarding run (a release assembly needs
//                              SKYFALL_DEBUG=1; the fake model is served
//                              from a loopback test server)
// ---------------------------------------------------------------------------

let arguments = Array(CommandLine.arguments.dropFirst())

// Started by a coding agent: pass its calls on to the running app. No window,
// no Dock icon, and nothing but the protocol on stdout.
if arguments.first == "--mcp" { AgentRelay.run() }

var demoMode = false
var focusTest = false
var snapshotsRequested = false
var visualProofRequested = false
var readmeFramesRequested = false
var onboardingSnapshotsRequested = false
var snapshotsDir: String? = nil
var realCheckWav: String? = nil
var requestText: String? = nil
var logEvents = false
var allowCapture = false
var darkAppearance = false
var lightAppearance = false
var onboardingAutopilot = false
var axDumpPath: String? = nil

var index = 0
while index < arguments.count {
    switch arguments[index] {
    case "--demo":
        demoMode = true
    case "--focus-test":
        focusTest = true
    case "--log-events":
        logEvents = true
    case "--allow-capture":
        allowCapture = true
    case "--dark":
        darkAppearance = true
    case "--light":
        lightAppearance = true
    case "--snapshots":
        snapshotsRequested = true
        index += 1
        if index < arguments.count, !arguments[index].hasPrefix("--") {
            snapshotsDir = arguments[index]
        }
    case "--visual-proof":
        visualProofRequested = true
        index += 1
        if index < arguments.count, !arguments[index].hasPrefix("--") {
            snapshotsDir = arguments[index]
        }
    case "--readme-frames":
        readmeFramesRequested = true
        index += 1
        if index < arguments.count, !arguments[index].hasPrefix("--") {
            snapshotsDir = arguments[index]
        }
    case "--onboarding-snapshots":
        onboardingSnapshotsRequested = true
        index += 1
        if index < arguments.count, !arguments[index].hasPrefix("--") {
            snapshotsDir = arguments[index]
        }
    case "--onboarding-autopilot":
        onboardingAutopilot = true
    case "--ax-dump":
        index += 1
        if index < arguments.count, !arguments[index].hasPrefix("--") {
            axDumpPath = arguments[index]
        }
    case "--real-check":
        index += 1
        if index < arguments.count { realCheckWav = arguments[index] }
    case "--request":
        index += 1
        if index < arguments.count { requestText = arguments[index] }
    default:
        break
    }
    index += 1
}

// --real-check: one fixture WAV through the voice stack (VAD + ASR), under
// scripts/memguard.sh like every model process.
if let realCheckWav {
    do {
        let session = RealSession()
        let transcript = try await session.voiceCheck(wav: URL(fileURLWithPath: realCheckWav))
        print(transcript)
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("real-check failed: \(error)\n".utf8))
        exit(1)
    }
}

if visualProofRequested {
    let dir = URL(fileURLWithPath: snapshotsDir ?? "/tmp/yondu-visual-proof")
    _ = NSApplication.shared
    try Snapshots.renderVisualProof(to: dir)
    exit(0)
}

if snapshotsRequested || readmeFramesRequested || onboardingSnapshotsRequested {
    do {
        let dir: URL
        if let snapshotsDir {
            dir = URL(fileURLWithPath: snapshotsDir)
        } else {
            dir = SkyfallCore.repoRoot().appendingPathComponent("bench/gui")
        }
        _ = NSApplication.shared // AppKit for ImageRenderer's font/icon path.
        if onboardingSnapshotsRequested {
            try await Snapshots.renderOnboarding(to: dir)
        } else if readmeFramesRequested {
            try Snapshots.renderReadmeFrames(to: dir)
        } else {
            try Snapshots.renderAll(to: dir)
        }
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("snapshots failed: \(error)\n".utf8))
        exit(1)
    }
}

// --onboarding-autopilot: debug-only (a release assembly needs
// SKYFALL_DEBUG=1). Start the loopback test server and write the fake model
// lock before the onboarding controller reads it.
var autopilotServer: AutopilotModelServer?
if onboardingAutopilot {
    guard OnboardingAutopilot.allowed else {
        FileHandle.standardError.write(Data(
            "--onboarding-autopilot is debug-only: use a debug assembly, or set SKYFALL_DEBUG=1\n".utf8
        ))
        exit(2)
    }
    // A fresh-user run: the walk starts at Welcome with nothing completed.
    OnboardingState.reset()
    do {
        autopilotServer = try OnboardingAutopilot.installFakeModel()
    } catch {
        FileHandle.standardError.write(Data("autopilot setup failed: \(error)\n".utf8))
        exit(1)
    }
}

// --ax-dump <path>: debug-only. Write the frontmost app's accessibility
// tree in the tree-file format (role|label|x|y|w|h, one element per line)
// and exit, so a tree can be inspected or replayed through `skyfall act`.
if let axDumpPath {
    // Skyfall may read every window; the program that starts it may not.
    guard OnboardingAutopilot.allowed else {
        FileHandle.standardError.write(Data(
            "--ax-dump is debug-only: use a debug assembly, or set SKYFALL_DEBUG=1\n".utf8
        ))
        exit(2)
    }
    do {
        _ = NSApplication.shared // AppKit for NSWorkspace's frontmost app.
        let tree = try liveTree(excludePid: Int32(ProcessInfo.processInfo.processIdentifier))
        var lines = [
            "# ax-dump app=\(tree.app?.name ?? "?") pid=\(tree.app?.pid ?? 0) walkMs=\(Int(tree.walkMs)) elements=\(tree.elements.count)"
        ]
        for element in tree.elements {
            lines.append(
                "\(element.role)|\(element.label)|\(Int(element.x))|\(Int(element.y))|\(Int(element.width))|\(Int(element.height))"
            )
        }
        try lines.joined(separator: "\n").write(
            to: URL(fileURLWithPath: axDumpPath), atomically: true, encoding: .utf8
        )
        print("ax-dump: \(tree.elements.count) elements from \(tree.app?.name ?? "?") -> \(axDumpPath)")
    } catch {
        FileHandle.standardError.write(Data("ax-dump failed: \(error)\n".utf8))
        exit(1)
    }
    exit(0)
}

let app = NSApplication.shared
// Agent app: no Dock icon, no menu bar of its own (the menu bar extra lives
// in the status item).
app.setActivationPolicy(.accessory)
let delegate = AppDelegate(
    demo: demoMode, focusTest: focusTest,
    logEvents: logEvents, requestText: requestText,
    allowCapture: allowCapture, darkAppearance: darkAppearance, lightAppearance: lightAppearance,
    autopilot: onboardingAutopilot
)
app.delegate = delegate
app.run()
