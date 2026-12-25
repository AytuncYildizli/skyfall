import Foundation
import SkyfallOnboarding
import SkyfallSession
import XCTest

// ---------------------------------------------------------------------------
// OnboardingState persistence: completion across launches, the schema bump,
// the reset hooks and the choice flags.
// ---------------------------------------------------------------------------

@MainActor
final class OnboardingStateTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() async throws {
        // A path, not a name: a named suite leaves a file in ~/Library/Preferences
        // even after its domain is removed.
        suite = NSTemporaryDirectory() + "skyfall.onboarding.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    func testCompletionSurvivesRelaunch() {
        let first = OnboardingState(defaults: defaults)
        XCTAssertFalse(first.isComplete)
        first.markComplete(.welcome)
        first.markCompleted([.download, .prepare])
        XCTAssertTrue(first.completed.contains(OnboardingStep.welcome.rawValue))
        XCTAssertEqual(first.completed.count, 3)
        XCTAssertFalse(first.isComplete)

        let second = OnboardingState(defaults: defaults)
        XCTAssertEqual(second.completed, first.completed)
        second.markCompleted([.permissions, .tryIt, .done])
        XCTAssertTrue(second.isComplete)
    }

    func testSchemaBumpReRunsSteps() {
        let first = OnboardingState(defaults: defaults)
        first.markCompleted(OnboardingStep.allCases)
        XCTAssertTrue(first.isComplete)

        // A future schema means the old record no longer applies.
        defaults.set(OnboardingState.schemaVersion + 1, forKey: "skyfall.onboarding.schema")
        let future = OnboardingState(defaults: defaults)
        XCTAssertTrue(future.completed.isEmpty)
        XCTAssertFalse(future.isComplete)
        // Also when the app quit before any step was done again.
        XCTAssertFalse(OnboardingState(defaults: defaults).isComplete)
    }

    func testChoicesPersist() {
        let first = OnboardingState(defaults: defaults)
        first.setAcceptedTerms(true)
        first.setIncludeVoice(true)
        first.setVoiceEngine(.appleSpeechAnalyzer)
        first.setStartAtLogin(true)
        first.markTryItDone()
        first.setDownloadStatus(.running(progress: 0.4), for: "gemma")
        first.setPrepareDone(true)

        let second = OnboardingState(defaults: defaults)
        XCTAssertTrue(second.acceptedTerms)
        XCTAssertTrue(second.includeVoice)
        XCTAssertEqual(second.voiceEngine, .appleSpeechAnalyzer)
        XCTAssertEqual(defaults.string(forKey: VoiceSettings.engineKey), VoiceEngineKind.appleSpeechAnalyzer.rawValue)
        XCTAssertTrue(second.startAtLogin)
        XCTAssertTrue(second.tryItCompleted)
        XCTAssertTrue(second.prepareDone)
        XCTAssertEqual(second.downloadStatuses["gemma"], .running(progress: 0.4))
    }

    func testResetWipesEverything() {
        let first = OnboardingState(defaults: defaults)
        first.markCompleted(OnboardingStep.allCases)
        first.setAcceptedTerms(true)
        OnboardingState.reset(defaults: defaults)

        let second = OnboardingState(defaults: defaults)
        XCTAssertTrue(second.completed.isEmpty)
        XCTAssertFalse(second.acceptedTerms)
        XCTAssertFalse(second.isComplete)
    }

    func testResetIfNeededHonoursEnv() {
        let first = OnboardingState(defaults: defaults)
        first.markCompleted(OnboardingStep.allCases)

        setenv("SKYFALL_ONBOARDING_RESET", "1", 1)
        defer { unsetenv("SKYFALL_ONBOARDING_RESET") }
        OnboardingState.resetIfNeeded(defaults: defaults)

        let second = OnboardingState(defaults: defaults)
        XCTAssertTrue(second.completed.isEmpty)
    }
}