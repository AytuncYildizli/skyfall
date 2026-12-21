@testable import SkyfallOnboarding
import XCTest

@MainActor
final class DownloadBarTests: XCTestCase {
    func testBarFollowsTheLiveDownload() {
        let live = DownloadProgress(
            artifactID: "m", received: 77, total: 100, bytesPerSecond: 1, timeRemaining: 23
        )
        // While downloading the recorded status has no fraction.
        XCTAssertEqual(OnboardingRootView.barFraction(live: live, recorded: nil), 0.77, accuracy: 0.001)
        XCTAssertEqual(OnboardingRootView.barFraction(live: nil, recorded: 0.4), 0.4)
        XCTAssertEqual(OnboardingRootView.barFraction(live: nil, recorded: nil), 0)
    }
}
