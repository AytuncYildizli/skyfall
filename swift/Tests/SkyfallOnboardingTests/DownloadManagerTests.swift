import CryptoKit
import Foundation
import SkyfallOnboarding
import Synchronization
import XCTest

// ---------------------------------------------------------------------------
// DownloadManager against a stub URLProtocol "server": fresh download,
// Range resume, a server that ignores Range, checksum mismatch, the free
// -space gate, and install (plain move and tar-bz2 extraction).
// ---------------------------------------------------------------------------

/// Serves bytes from an in-memory payload, honouring `Range: bytes=<n>-`
/// (206) unless `ignoresRange` is set (200 with the whole body).
final class StubDownloadProtocol: URLProtocol {
    struct Request {
        var url: String
        var body: Data
        var ignoresRange = false
        var status: Int?
        /// Recorded Range header values, in order, for the assertions.
        var rangeHeaders: [String] = []
        /// How many times the server was asked for this artifact.
        var requests = 0
    }

    private static let payloads = Mutex<[String: Request]>([:])

    static func install(_ request: Request) {
        payloads.withLock { $0[request.url] = request }
    }

    static func recordedRangeHeaders(for url: String) -> [String] {
        payloads.withLock { $0[url]?.rangeHeaders ?? [] }
    }

    static func requestCount(for url: String) -> Int {
        payloads.withLock { $0[url]?.requests ?? 0 }
    }

    static func reset() {
        payloads.withLock { $0 = [:] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url?.absoluteString,
              let payload = Self.payloads.withLock({ $0[url] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        Self.payloads.withLock {
            $0[url]?.rangeHeaders.append(request.value(forHTTPHeaderField: "Range") ?? "")
            $0[url]?.requests += 1
        }

        let offset: Int
        if let range = request.value(forHTTPHeaderField: "Range"),
           range.hasPrefix("bytes="), !payload.ignoresRange {
            offset = Int(range.dropFirst("bytes=".count).dropLast()) ?? 0
        } else {
            offset = 0
        }
        let slice = payload.body.dropFirst(offset)
        let headers: [String: String] = offset > 0
            ? ["Content-Range": "bytes \(offset)-\(payload.body.count - 1)/\(payload.body.count)"]
            : [:]

        guard let response = HTTPURLResponse(
            url: request.url!,
            statusCode: payload.status ?? (offset > 0 ? 206 : 200),
            httpVersion: "HTTP/1.1",
            headerFields: headers
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: slice)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Free space the test dictates.
struct StubVolumeSpace: VolumeSpaceProviding {
    var free: Int64
    func freeBytes(at url: URL) throws -> Int64 { free }
}

final class DownloadManagerTests: XCTestCase {
    private var tmp: URL!
    private var modelsRoot: URL!

    override func setUp() async throws {
        StubDownloadProtocol.reset()
        tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("skyfall-dl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        modelsRoot = tmp.appendingPathComponent("models")
        try FileManager.default.createDirectory(at: modelsRoot, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    private func stubbedSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubDownloadProtocol.self]
        return URLSession(configuration: configuration)
    }

    // MARK: Fetch

    func testFreshDownloadVerifiesAndStages() async throws {
        let body = Data((0..<200_000).map { _ in UInt8.random(in: 0...255) })
        let url = "http://127.0.0.1:1/model.bin"
        StubDownloadProtocol.install(.init(url: url, body: body))
        let subject = ModelArtifact(
            id: "thing", group: "model", name: "Thing", dest: "thing.bin",
            archive: nil, url: url, sha256: Self.sha(body),
            bytes: Int64(body.count), license: "MIT",
            licenseURL: "https://example.com", gated: false
        )

        try await DownloadManager(session: stubbedSession())
            .fetch(subject, modelsRoot: modelsRoot, space: StubVolumeSpace(free: 1 << 40))

        let staged = DownloadManager(session: stubbedSession()).stagedURL(for: subject, modelsRoot: modelsRoot)
        let stagedData = try Data(contentsOf: staged)
        XCTAssertEqual(stagedData, body)
        XCTAssertEqual(StubDownloadProtocol.recordedRangeHeaders(for: url), [""],
                       "a fresh download sends no Range header")
    }

    /// A new user's Mac: no model folder yet, and the real free-space check.
    func testFirstRunWithoutAModelFolder() async throws {
        try FileManager.default.removeItem(at: tmp)
        let body = Data("model".utf8)
        let url = "http://127.0.0.1:1/first-run.bin"
        StubDownloadProtocol.install(.init(url: url, body: body))
        let subject = ModelArtifact(
            id: "first", group: "model", name: "First", dest: "voice/first.bin",
            archive: nil, url: url, sha256: Self.sha(body),
            bytes: Int64(body.count), license: "MIT",
            licenseURL: "https://example.com", gated: false
        )
        let manager = DownloadManager(session: stubbedSession())
        try await manager.fetch(subject, modelsRoot: modelsRoot)
        try manager.install(subject, modelsRoot: modelsRoot)
        XCTAssertTrue(manager.isInstalled(subject, modelsRoot: modelsRoot))
    }

    func testInstalledArtifactSkipsTheFetch() async throws {
        let body = Data((0..<200_000).map { _ in UInt8.random(in: 0...255) })
        let url = "http://127.0.0.1:1/model.bin"
        StubDownloadProtocol.install(.init(url: url, body: body))
        let subject = ModelArtifact(
            id: "thing", group: "model", name: "Thing", dest: "thing.bin",
            archive: nil, url: url, sha256: Self.sha(body),
            bytes: Int64(body.count), license: "MIT",
            licenseURL: "https://example.com", gated: false
        )
        // The artifact is already installed with a matching SHA-256.
        try body.write(to: modelsRoot.appendingPathComponent("thing.bin"))

        var phases: [DownloadPhase] = []
        let manager = DownloadManager(session: stubbedSession())
        manager.onPhase = { phases.append($0) }
        try await manager.fetch(subject, modelsRoot: modelsRoot, space: StubVolumeSpace(free: 1 << 40))

        XCTAssertEqual(
            StubDownloadProtocol.requestCount(for: url), 0,
            "an installed artifact never contacts the server"
        )
        XCTAssertEqual(phases, [.done])

        // The step installs after fetching; with nothing staged the install
        // is a no-op instead of an extraction failure.
        try manager.install(subject, modelsRoot: modelsRoot)
        XCTAssertEqual(phases, [.done, .installing, .done])
    }

    func testResumeSendsRangeAndCompletes() async throws {
        let body = Data((0..<300_000).map { _ in UInt8.random(in: 0...255) })
        let cut = 120_000
        let url = "http://127.0.0.1:1/resume.bin"
        StubDownloadProtocol.install(.init(url: url, body: body))
        let subject = ModelArtifact(
            id: "thing", group: "model", name: "Thing", dest: "thing.bin",
            archive: nil, url: url, sha256: Self.sha(body),
            bytes: Int64(body.count), license: "MIT",
            licenseURL: "https://example.com", gated: false
        )

        // A partial from a paused run: the first `cut` bytes.
        let manager = DownloadManager(session: stubbedSession())
        let staged = manager.stagedURL(for: subject, modelsRoot: modelsRoot)
        try FileManager.default.createDirectory(
            at: staged.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try body.prefix(cut).write(to: staged)

        try await manager.fetch(subject, modelsRoot: modelsRoot, space: StubVolumeSpace(free: 1 << 40))

        XCTAssertEqual(StubDownloadProtocol.recordedRangeHeaders(for: url), ["bytes=\(cut)-"])
        XCTAssertEqual(try Data(contentsOf: staged), body,
                       "the resumed file is the whole payload, partial included")
    }

    private func artifact(_ body: Data, url: String) -> ModelArtifact {
        ModelArtifact(
            id: "thing", group: "model", name: "Thing", dest: "thing.bin",
            archive: nil, url: url, sha256: Self.sha(body),
            bytes: Int64(body.count), license: "MIT",
            licenseURL: "https://example.com", gated: false
        )
    }

    private func stage(_ data: Data, for subject: ModelArtifact, _ manager: DownloadManager) throws -> URL {
        let staged = manager.stagedURL(for: subject, modelsRoot: modelsRoot)
        try FileManager.default.createDirectory(
            at: staged.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try data.write(to: staged)
        return staged
    }

    func testCompleteStagedFileIsNotDownloadedAgain() async throws {
        let body = Data("everything arrived".utf8)
        let url = "http://127.0.0.1:1/complete.bin"
        StubDownloadProtocol.install(.init(url: url, body: Data(), status: 416))
        let subject = artifact(body, url: url)
        let manager = DownloadManager(session: stubbedSession())
        let staged = try stage(body, for: subject, manager)
        try await manager.fetch(subject, modelsRoot: modelsRoot, space: StubVolumeSpace(free: 1 << 40))
        XCTAssertEqual(StubDownloadProtocol.requestCount(for: url), 0)
        XCTAssertEqual(try Data(contentsOf: staged), body)
    }

    func testServerErrorKeepsThePartial() async throws {
        let body = Data((0..<100_000).map { _ in UInt8.random(in: 0...255) })
        let url = "http://127.0.0.1:1/busy.bin"
        StubDownloadProtocol.install(.init(url: url, body: body, status: 503))
        let subject = artifact(body, url: url)
        let manager = DownloadManager(session: stubbedSession())
        let staged = try stage(body.prefix(40_000), for: subject, manager)
        do {
            try await manager.fetch(subject, modelsRoot: modelsRoot, space: StubVolumeSpace(free: 1 << 40))
            XCTFail("expected the status to be reported")
        } catch let error as DownloadManager.ManagerError {
            XCTAssertEqual(error, .unexpectedStatus(503))
        }
        XCTAssertEqual(try Data(contentsOf: staged), body.prefix(40_000))
    }

    func testServerIgnoringRangeRestartsFromZero() async throws {
        let body = Data((0..<150_000).map { _ in UInt8.random(in: 0...255) })
        let url = "http://127.0.0.1:1/ignore-range.bin"
        StubDownloadProtocol.install(.init(url: url, body: body, ignoresRange: true))
        let subject = ModelArtifact(
            id: "thing", group: "model", name: "Thing", dest: "thing.bin",
            archive: nil, url: url, sha256: Self.sha(body),
            bytes: Int64(body.count), license: "MIT",
            licenseURL: "https://example.com", gated: false
        )
        let manager = DownloadManager(session: stubbedSession())
        let staged = manager.stagedURL(for: subject, modelsRoot: modelsRoot)
        try FileManager.default.createDirectory(
            at: staged.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data(repeating: 0xAB, count: 50_000).write(to: staged)

        try await manager.fetch(subject, modelsRoot: modelsRoot, space: StubVolumeSpace(free: 1 << 40))

        XCTAssertEqual(StubDownloadProtocol.recordedRangeHeaders(for: url), ["bytes=50000-"])
        XCTAssertEqual(try Data(contentsOf: staged), body,
                       "a 200 over a partial truncates and refetches from zero")
    }

    func testChecksumMismatchDeletesPartial() async throws {
        let body = Data(repeating: 0x42, count: 60_000)
        let wrong = String(repeating: "0", count: 64)
        let url = "http://127.0.0.1:1/bad.bin"
        StubDownloadProtocol.install(.init(url: url, body: body))
        let subject = ModelArtifact(
            id: "thing", group: "model", name: "Thing", dest: "thing.bin",
            archive: nil, url: url, sha256: wrong,
            bytes: Int64(body.count), license: "MIT",
            licenseURL: "https://example.com", gated: false
        )
        let manager = DownloadManager(session: stubbedSession())

        do {
            try await manager.fetch(subject, modelsRoot: modelsRoot, space: StubVolumeSpace(free: 1 << 40))
            XCTFail("expected a checksum mismatch")
        } catch let error as DownloadManager.ManagerError {
            XCTAssertEqual(error, .checksumMismatch(expected: wrong, actual: Self.sha(body)))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: manager.stagedURL(for: subject, modelsRoot: modelsRoot).path),
                       "the bad partial is deleted so a retry starts clean")
    }

    func testInsufficientSpaceThrows() async throws {
        let body = Data(repeating: 0x01, count: 1_000)
        let url = "http://127.0.0.1:1/tiny.bin"
        StubDownloadProtocol.install(.init(url: url, body: body))
        let subject = ModelArtifact(
            id: "thing", group: "model", name: "Thing", dest: "thing.bin",
            archive: nil, url: url, sha256: Self.sha(body),
            bytes: Int64(body.count), license: "MIT",
            licenseURL: "https://example.com", gated: false
        )
        // required = bytes + bytes / 10 = 1100
        do {
            try await DownloadManager(session: stubbedSession())
                .fetch(subject, modelsRoot: modelsRoot, space: StubVolumeSpace(free: 1_099))
            XCTFail("expected insufficient space")
        } catch let error as DownloadManager.ManagerError {
            XCTAssertEqual(error, .insufficientSpace(free: 1_099, required: 1_100))
        }
        XCTAssertEqual(StubDownloadProtocol.recordedRangeHeaders(for: url), [],
                       "the space gate runs before any request")
    }

    // MARK: Install

    func testInstallMovesStagedFile() async throws {
        let body = Data("hello skyfall".utf8)
        let url = "http://127.0.0.1:1/move.bin"
        StubDownloadProtocol.install(.init(url: url, body: body))
        let subject = ModelArtifact(
            id: "thing", group: "model", name: "Thing", dest: "nested/thing.bin",
            archive: nil, url: url, sha256: Self.sha(body),
            bytes: Int64(body.count), license: "MIT",
            licenseURL: "https://example.com", gated: false
        )
        let manager = DownloadManager(session: stubbedSession())
        try await manager.fetch(subject, modelsRoot: modelsRoot, space: StubVolumeSpace(free: 1 << 40))
        try manager.install(subject, modelsRoot: modelsRoot)

        let dest = modelsRoot.appendingPathComponent("nested/thing.bin")
        XCTAssertEqual(try Data(contentsOf: dest), body)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: manager.stagedURL(for: subject, modelsRoot: modelsRoot).path))
    }

    func testInstallExtractsTarBz2() async throws {
        // Build a tar-bz2 with the single top-level directory the installer
        // expects, using the same /usr/bin/tar the installer shells out to.
        let source = tmp.appendingPathComponent("src")
        let inner = source.appendingPathComponent("sherpa-onnx-v2.0.4-osx-arm64-shared")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try Data("model.onnx-bytes".utf8).write(
            to: inner.appendingPathComponent("model.onnx"))
        let archivePath = tmp.appendingPathComponent("archive.tar.bz2")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.currentDirectoryURL = source
        tar.arguments = ["-cjf", archivePath.path, "sherpa-onnx-v2.0.4-osx-arm64-shared"]
        try tar.run()
        tar.waitUntilExit()
        XCTAssertEqual(tar.terminationStatus, 0)

        let archiveBody = try Data(contentsOf: archivePath)
        let url = "http://127.0.0.1:1/archive.tar.bz2"
        StubDownloadProtocol.install(.init(url: url, body: archiveBody))
        let subject = ModelArtifact(
            id: "voice", group: "voice", name: "Voice", dest: "voice/sherpa",
            archive: "sherpa-onnx-v2.0.4-osx-arm64-shared.tar.bz2", url: url,
            sha256: Self.sha(archiveBody), bytes: Int64(archiveBody.count),
            license: "Apache-2.0", licenseURL: "https://example.com", gated: false
        )
        let manager = DownloadManager(session: stubbedSession())
        try await manager.fetch(subject, modelsRoot: modelsRoot, space: StubVolumeSpace(free: 1 << 40))
        try manager.install(subject, modelsRoot: modelsRoot)

        let extracted = modelsRoot
            .appendingPathComponent("voice/sherpa")
            .appendingPathComponent("sherpa-onnx-v2.0.4-osx-arm64-shared")
            .appendingPathComponent("model.onnx")
        XCTAssertEqual(try String(contentsOf: extracted, encoding: .utf8), "model.onnx-bytes")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: manager.stagedURL(for: subject, modelsRoot: modelsRoot).path))
        // Installed = the archive's own top-level directory holds files.
        XCTAssertTrue(manager.isInstalled(subject, modelsRoot: modelsRoot))
        XCTAssertEqual(
            manager.installedURL(subject, modelsRoot: modelsRoot).lastPathComponent,
            "sherpa-onnx-v2.0.4-osx-arm64-shared"
        )
    }

    func testInstallWithoutFetchThrows() {
        let subject = ModelArtifact(
            id: "thing", group: "model", name: "Thing", dest: "thing.bin",
            archive: nil, url: "http://127.0.0.1:1/none.bin", sha256: "aa",
            bytes: 1, license: "MIT", licenseURL: "https://example.com", gated: false
        )
        XCTAssertThrowsError(
            try DownloadManager(session: stubbedSession()).install(subject, modelsRoot: modelsRoot)
        ) { error in
            XCTAssertEqual(error as? DownloadManager.ManagerError, .extractionFailed(-1))
        }
    }

    // MARK: Install safety + hashing progress

    /// A pre-existing destination may be a hard link to a developer copy
    /// (and a failed or cancelled download must leave it alone): install()
    /// replaces only the directory entry after the checksum matched — the
    /// copy's other name keeps its content.
    func testInstallReplacesDestinationKeepingHardLink() throws {
        let body = Data("fresh download".utf8)
        let old = Data("developer copy".utf8)
        let url = "http://127.0.0.1:1/link.bin"
        let subject = ModelArtifact(
            id: "thing", group: "model", name: "Thing", dest: "thing.bin",
            archive: nil, url: url, sha256: Self.sha(body),
            bytes: Int64(body.count), license: "MIT",
            licenseURL: "https://example.com", gated: false
        )
        // A hard link at the destination: another name for the same file.
        let devCopy = tmp.appendingPathComponent("dev-copy.bin")
        try old.write(to: devCopy)
        let dest = modelsRoot.appendingPathComponent("thing.bin")
        try FileManager.default.linkItem(at: devCopy, to: dest)
        // Stage the verified file directly: install()'s contract is about
        // the destination, not the transport.
        let manager = DownloadManager(session: stubbedSession())
        let staging = manager.stagedURL(for: subject, modelsRoot: modelsRoot)
        try FileManager.default.createDirectory(
            at: staging.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try body.write(to: staging)
        try manager.install(subject, modelsRoot: modelsRoot)
        XCTAssertEqual(try Data(contentsOf: dest), body)
        // The other name survived with its old content.
        XCTAssertEqual(try Data(contentsOf: devCopy), old)
    }

    /// A destination already holds a file (a hard link to a developer
    /// copy); the download fails verification — staging is removed, and the
    /// destination keeps its content: nothing writes into it in place.
    func testFailedDownloadLeavesExistingDestinationAlone() async throws {
        let body = Data("fresh download".utf8)
        let old = Data("developer copy".utf8)
        let url = "http://127.0.0.1:1/fail.bin"
        StubDownloadProtocol.install(.init(url: url, body: body))
        let subject = ModelArtifact(
            id: "thing", group: "model", name: "Thing", dest: "thing.bin",
            archive: nil, url: url, sha256: Self.sha(Data("wrong".utf8)),
            bytes: Int64(body.count), license: "MIT",
            licenseURL: "https://example.com", gated: false
        )
        let devCopy = tmp.appendingPathComponent("dev-copy-fail.bin")
        try old.write(to: devCopy)
        let dest = modelsRoot.appendingPathComponent("thing.bin")
        try FileManager.default.linkItem(at: devCopy, to: dest)
        let manager = DownloadManager(session: stubbedSession())
        do {
            try await manager.fetch(
                subject, modelsRoot: modelsRoot, space: StubVolumeSpace(free: 1 << 40))
            XCTFail("expected a checksum mismatch")
        } catch let error as DownloadManager.ManagerError {
            XCTAssertEqual(
                error, .checksumMismatch(expected: subject.sha256, actual: Self.sha(body)))
        }
        XCTAssertEqual(try Data(contentsOf: dest), old)
        XCTAssertEqual(try Data(contentsOf: devCopy), old)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: manager.stagedURL(for: subject, modelsRoot: modelsRoot).path))
    }

    func testSha256OfFileReportsProgress() throws {
        // 2 MB: one report per 1 MB chunk, ending at exactly 1.
        let data = Data(repeating: 0x41, count: 2 << 20)
        let file = tmp.appendingPathComponent("hash.bin")
        try data.write(to: file)
        var fractions: [Double] = []
        let digest = DownloadManager.sha256OfFile(file) { fractions.append($0) }
        XCTAssertEqual(digest, Self.sha(data))
        XCTAssertEqual(fractions, [0.5, 1.0])
    }

    // MARK: Helpers

    static func sha(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}