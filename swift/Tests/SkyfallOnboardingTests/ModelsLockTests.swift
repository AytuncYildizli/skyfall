import Foundation
import SkyfallCore
import SkyfallOnboarding
import XCTest

// ---------------------------------------------------------------------------
// models.lock parsing: sections, optional keys, error paths, and the
// committed lock in config/ (the manifest the app ships).
// ---------------------------------------------------------------------------

final class ModelsLockTests: XCTestCase {
    private static let sample = """
    # comment lines and blank lines are ignored

    [model]
    id: gemma-4-E2B-it_coreai_4k
    name: Gemma 4 E2B (Core AI, 4k context)
    dest: gemma-4-E2B-it_coreai_4k.litertlm
    url: https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/resolve/main/gemma-4-E2B-it_coreai_4k.litertlm
    sha256: b2fd0e7f8ec13f99b446b1d618459e7c1ad8da1b46f08f08c858293e
    bytes: 3193123456
    license: Gemma Terms of Use
    license_url: https://ai.google.dev/gemma/terms
    gated: false

    [voice]
    id: sherpa-onnx-runtime
    name: sherpa-onnx runtime (macOS arm64, shared)
    dest: voice/sherpa-onnx
    archive: sherpa-onnx-v2.0.4-osx-arm64-shared.tar.bz2
    url: https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/sherpa-onnx-v2.0.4-osx-arm64-shared.tar.bz2
    sha256: c90700
    bytes: 488251891
    license: Apache-2.0
    license_url: https://github.com/k2-fsa/sherpa-onnx/blob/master/LICENSE
    gated: false

    id: silero-vad
    name: Silero VAD v5
    dest: voice/silero_vad_v5.onnx
    url: https://github.com/snakers4/silero-vad/raw/master/src/silero_vad/data/silero_vad_v5.onnx
    sha256: 6b99
    bytes: 2313101
    license: MIT
    license_url: https://github.com/snakers4/silero-vad/blob/master/LICENSE
    gated: false
    """

    func testParsesSectionsAndOptionalKeys() throws {
        let lock = try ModelsLock.parse(Self.sample)
        XCTAssertEqual(lock.artifacts.count, 3)
        XCTAssertEqual(lock.model.count, 1)
        XCTAssertEqual(lock.voice.count, 2)

        let model = try XCTUnwrap(lock.model.first)
        XCTAssertEqual(model.id, "gemma-4-E2B-it_coreai_4k")
        XCTAssertEqual(model.group, "model")
        XCTAssertEqual(model.dest, "gemma-4-E2B-it_coreai_4k.litertlm")
        XCTAssertEqual(model.bytes, 3_193_123_456)
        XCTAssertNil(model.archive)
        XCTAssertFalse(model.gated)
        XCTAssertEqual(model.sizeLabel, "3.2 GB")

        let runtime = try XCTUnwrap(lock.voice.first { $0.id == "sherpa-onnx-runtime" })
        XCTAssertEqual(runtime.archive, "sherpa-onnx-v2.0.4-osx-arm64-shared.tar.bz2")

        let vad = try XCTUnwrap(lock.voice.first { $0.id == "silero-vad" })
        XCTAssertEqual(vad.dest, "voice/silero_vad_v5.onnx")
        XCTAssertEqual(vad.sizeLabel, "2 MB")
    }

    func testMissingRequiredKeyThrows() {
        let broken = """
        [model]
        id: x
        name: X
        dest: x.bin
        url: https://example.com/x.bin
        sha256: aa
        bytes: 10
        license: MIT
        """
        XCTAssertThrowsError(try ModelsLock.parse(broken)) { error in
            XCTAssertEqual(error as? ModelsLock.LockError, .missingKey("id/name/dest/url/sha256/bytes/license/license_url"))
        }
    }

    func testNonIntegerBytesThrows() {
        let broken = """
        [model]
        id: x
        name: X
        dest: x.bin
        url: https://example.com/x.bin
        sha256: aa
        bytes: lots
        license: MIT
        license_url: https://example.com
        """
        XCTAssertThrowsError(try ModelsLock.parse(broken)) { error in
            XCTAssertEqual(error as? ModelsLock.LockError, .missingKey("bytes (integer)"))
        }
    }

    func testEmptyInputThrows() {
        XCTAssertThrowsError(try ModelsLock.parse("# nothing but comments\n")) { error in
            XCTAssertEqual(error as? ModelsLock.LockError, .missingKey("at least one artifact"))
        }
    }

    /// The committed manifest parses and carries the real artifacts.
    func testCommittedLockParses() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // SkyfallOnboardingTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // swift
            .deletingLastPathComponent() // repo root
        let lock = try ModelsLock.load(url: repoRoot.appendingPathComponent("config/models.lock"))
        XCTAssertFalse(lock.model.isEmpty)
        for artifact in lock.artifacts {
            XCTAssertFalse(artifact.id.isEmpty)
            XCTAssertFalse(artifact.url.isEmpty)
            XCTAssertFalse(artifact.sha256.isEmpty)
            XCTAssertGreaterThan(artifact.bytes, 0)
            XCTAssertFalse(artifact.license.isEmpty)
            XCTAssertFalse(artifact.licenseURL.isEmpty)
        }
    }
}