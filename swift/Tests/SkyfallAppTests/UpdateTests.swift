import Foundation
import Testing
@testable import SkyfallApp

@MainActor @Suite struct UpdateTests {
    private struct Failure: LocalizedError { var errorDescription: String? { "No connection." } }

    /// What happened, in order.
    @MainActor private final class Log { var steps: [String] = [] }

    private func model(
        _ log: Log, version: String? = "9.0.0", prepareFails: Bool = false, replaceFails: Bool = false
    ) -> UpdateModel {
        let model = UpdateModel {
            log.steps.append("check")
            return version.map { version in
                FoundUpdate(version: version) {
                    log.steps.append("prepare")
                    if prepareFails { throw Failure() }
                    return {
                        log.steps.append("replace")
                        if replaceFails { throw Failure() }
                    }
                }
            }
        }
        model.beforeInstall = { log.steps.append("stop") }
        model.installFailed = { log.steps.append("resume") }
        return model
    }

    @Test("Checking never installs; installing stops Skyfall only once the download is verified")
    func order() async {
        let log = Log()
        let model = model(log)
        await model.check(quietly: true)
        #expect(model.state == .available("9.0.0"))
        #expect(log.steps == ["check"])
        await model.install()
        #expect(log.steps == ["check", "prepare", "stop", "replace"])
    }

    @Test("A download that fails leaves Skyfall running, and trying again starts over")
    func prepareFails() async {
        let log = Log()
        let model = model(log, prepareFails: true)
        await model.check()
        await model.install()
        #expect(model.state == .failed("No connection."))
        #expect(log.steps == ["check", "prepare"])
        await model.install()
        #expect(log.steps == ["check", "prepare"])
        await model.check()
        #expect(model.state == .available("9.0.0"))
    }

    @Test("When the app cannot be replaced, the old one goes on")
    func replaceFails() async {
        let log = Log()
        let model = model(log, replaceFails: true)
        await model.check()
        await model.install()
        #expect(log.steps == ["check", "prepare", "stop", "replace", "resume"])
        #expect(model.state == .failed("No connection."))
    }

    @Test("A quiet check says nothing without news; one asked for answers")
    func quiet() async {
        let current = model(Log(), version: nil)
        await current.check(quietly: true)
        #expect(current.state == .idle)
        await current.check()
        #expect(current.state == .upToDate)
        // The window may still be open: "idle" would show it searching forever.
        await current.check(quietly: true)
        #expect(current.state == .upToDate)

        let offline = UpdateModel { throw Failure() }
        await offline.check(quietly: true)
        #expect(offline.state == .idle)
        await offline.check()
        #expect(offline.state == .failed("No connection."))
    }

    @Test("A version that was withdrawn is no longer on offer")
    func withdrawn() async {
        @MainActor final class Release { var version: String? = "9.0.0" }
        let release = Release()
        let model = UpdateModel {
            release.version.map { version in FoundUpdate(version: version) { return {} } }
        }
        await model.check(quietly: true)
        #expect(model.available == "9.0.0")
        release.version = nil
        await model.check(quietly: true)
        #expect(model.available == nil)
        #expect(model.state == .upToDate)
    }
}
