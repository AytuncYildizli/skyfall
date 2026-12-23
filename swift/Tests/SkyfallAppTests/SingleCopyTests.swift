import Foundation
import Testing
@testable import SkyfallApp

@MainActor
@Suite("One copy at a time")
struct SingleCopyTests {
    private let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("skyfall-lock-\(UUID().uuidString)/running.lock")

    @Test("The second copy gives way and names the first")
    func second() {
        let first = SingleCopy(url: url, olderCopy: { nil })
        let second = SingleCopy(url: url, olderCopy: { nil })
        #expect(first.claim())
        #expect(first.claim())
        #expect(!second.claim())
        #expect(second.other == getpid())
        #expect(first.other == nil)
    }

    @Test("A relaunched copy starts once the old one has quit")
    func relaunch() async {
        var first: SingleCopy? = SingleCopy(url: url, olderCopy: { nil })
        #expect(first?.claim() == true)
        let second = SingleCopy(url: url, olderCopy: { nil })
        #expect(await !second.claim(within: .milliseconds(150)))
        first = nil
        #expect(await second.claim(within: .seconds(2)))
    }

    @Test("A version without the lock counts too")
    func olderVersion() {
        var older: pid_t? = 42
        let copy = SingleCopy(url: url, olderCopy: { older })
        #expect(!copy.claim())
        #expect(copy.other == 42)
        older = nil
        #expect(copy.claim())
    }

    @Test("Start times are read")
    func startTimes() throws {
        let mine = try #require(SingleCopy.startTime(of: getpid()))
        let parent = try #require(SingleCopy.startTime(of: getppid()))
        #expect(parent <= mine)
        #expect(mine <= Date().timeIntervalSince1970)
    }
}
