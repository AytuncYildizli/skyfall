import Foundation

// ---------------------------------------------------------------------------
// DownloadFooter — what the download step's footer button does and the line
// beside it. A pure value, so the one rule that matters is testable: the
// footer (always on screen) carries the step's action in every state, and a
// disabled button always says why.
// ---------------------------------------------------------------------------

struct DownloadFooter: Equatable {
    enum Action: Equatable {
        case download, resume, retry, pause, next

        var title: String {
            switch self {
            case .download: return "Download"
            case .resume: return "Resume"
            case .retry: return "Try Again"
            case .pause: return "Pause"
            case .next: return "Continue"
            }
        }
    }

    var action: Action
    var enabled: Bool
    var hint: String

    static func make(
        busy: Bool, checking: Bool, verified: Bool, paused: Bool,
        termsAccepted: Bool, failure: String?, remainingBytes: Int64
    ) -> DownloadFooter {
        // Downloading: the footer shows the progress bar in place of a hint.
        if busy { return DownloadFooter(action: .pause, enabled: true, hint: "") }
        if verified {
            return DownloadFooter(
                action: .next, enabled: termsAccepted,
                hint: termsAccepted ? "Downloaded and verified" : "Accept the model license to continue"
            )
        }
        let action: Action = failure != nil ? .retry : (paused ? .resume : .download)
        if checking {
            return DownloadFooter(action: action, enabled: false, hint: "Checking for an existing model…")
        }
        if !termsAccepted {
            return DownloadFooter(action: action, enabled: false, hint: "Accept the model license to download")
        }
        if let failure {
            return DownloadFooter(action: action, enabled: true, hint: failure)
        }
        let size = sizeLabel(remainingBytes)
        return DownloadFooter(
            action: action, enabled: true,
            hint: paused ? "Paused" : "\(size) to download"
        )
    }

    static func sizeLabel(_ bytes: Int64) -> String {
        bytes >= 1_000_000_000
            ? String(format: "%.1f GB", Double(bytes) / 1_000_000_000)
            : String(format: "%.0f MB", Double(bytes) / 1_000_000)
    }
}
