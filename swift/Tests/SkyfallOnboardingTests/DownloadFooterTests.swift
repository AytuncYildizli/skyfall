@testable import SkyfallOnboarding
import XCTest

final class DownloadFooterTests: XCTestCase {
    private func footer(
        busy: Bool = false, checking: Bool = false, verified: Bool = false,
        paused: Bool = false, terms: Bool = true, failure: String? = nil
    ) -> DownloadFooter {
        .make(
            busy: busy, checking: checking, verified: verified, paused: paused,
            termsAccepted: terms, failure: failure, remainingBytes: 3_193_123_456
        )
    }

    func testFreshUserSeesDownloadAndWhyItIsDisabled() {
        let value = footer(terms: false)
        XCTAssertEqual(value.action, .download)
        XCTAssertFalse(value.enabled)
        XCTAssertEqual(value.hint, "Accept the model license to download")
    }

    func testAcceptedTermsEnableTheDownload() {
        XCTAssertEqual(footer(), DownloadFooter(action: .download, enabled: true, hint: "3.2 GB to download"))
    }

    func testRunningPausedAndFailed() {
        XCTAssertEqual(footer(busy: true, paused: true).action, .pause)
        XCTAssertEqual(footer(paused: true).action, .resume)
        let failed = footer(failure: "The server responded with status 503.")
        XCTAssertEqual(failed.action, .retry)
        XCTAssertTrue(failed.enabled)
        XCTAssertEqual(failed.hint, "The server responded with status 503.")
    }

    func testCheckingWaits() {
        XCTAssertFalse(footer(checking: true).enabled)
    }

    /// A model found on disk still needs the license before Continue.
    func testVerifiedContinuesOnlyWithTerms() {
        XCTAssertEqual(footer(verified: true).action, .next)
        XCTAssertTrue(footer(verified: true).enabled)
        XCTAssertFalse(footer(verified: true, terms: false).enabled)
    }
}
