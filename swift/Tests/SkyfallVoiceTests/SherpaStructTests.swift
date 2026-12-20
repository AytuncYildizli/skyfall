import CSherpaOnnx
import Foundation
import SherpaLayoutProbe
import SkyfallVoice
import XCTest

// ---------------------------------------------------------------------------
// Round-6 regression tests
//
// Layout: every config struct SkyfallVoice passes across the dlopen'd C API
// must match the C header's sizeof/offsetof. The probe target computes the C
// values; the Swift side compares MemoryLayout's. The bug these pin: the old
// hand-written Swift mirrors laid out nested-struct fields with the inner
// struct's size instead of its padded sizeof, so SherpaOnnxVadModelConfig's
// sample_rate sat at offset 28 where C reads 32 (and num_threads at 32 where
// C reads 36) - ONNX Runtime received a garbage num_threads and the Silero
// VAD thread pool allocated ~100 GB. Sizes still matched (88), so the old
// code had nothing to catch it with.
//
// VAD reset: two consecutive files through one SherpaCandidate must give the
// same per-threshold endpoints as each file run through a fresh candidate.
// ---------------------------------------------------------------------------

/// <root>/swift/Tests/SkyfallVoiceTests/<this file>
private var repoRoot: URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
}

final class SherpaStructLayoutTests: XCTestCase {
    func testFeatureConfig() {
        let probe = SherpaProbeFeatureConfig()
        let layout = MemoryLayout<SherpaOnnxFeatureConfig>.self
        XCTAssertEqual(layout.size, Int(probe.size))
        XCTAssertEqual(layout.stride, Int(probe.stride))
        XCTAssertEqual(Int(probe.offset_count), 2)
        let pairs: [(Int?, Int)] = [
            (layout.offset(of: \.sample_rate), Int(SherpaProbeOffset(probe, 0))),
            (layout.offset(of: \.feature_dim), Int(SherpaProbeOffset(probe, 1))),
        ]
        XCTAssertEqual(Int(probe.offset_count), pairs.count)
        for (swiftOffset, probeOffset) in pairs {
            XCTAssertEqual(swiftOffset, probeOffset)
        }
    }

    func testTransducerModelConfig() {
        let probe = SherpaProbeTransducerModelConfig()
        let layout = MemoryLayout<SherpaOnnxOfflineTransducerModelConfig>.self
        XCTAssertEqual(layout.size, Int(probe.size))
        XCTAssertEqual(layout.stride, Int(probe.stride))
        XCTAssertEqual(Int(probe.offset_count), 3)
        let pairs: [(Int?, Int)] = [
            (layout.offset(of: \.encoder), Int(SherpaProbeOffset(probe, 0))),
            (layout.offset(of: \.decoder), Int(SherpaProbeOffset(probe, 1))),
            (layout.offset(of: \.joiner), Int(SherpaProbeOffset(probe, 2))),
        ]
        XCTAssertEqual(Int(probe.offset_count), pairs.count)
        for (swiftOffset, probeOffset) in pairs {
            XCTAssertEqual(swiftOffset, probeOffset)
        }
    }

    func testSingleModelConfig() {
        let probe = SherpaProbeSingleModelConfig()
        let layout = MemoryLayout<SherpaOnnxOfflineParaformerModelConfig>.self
        XCTAssertEqual(layout.size, Int(probe.size))
        XCTAssertEqual(layout.stride, Int(probe.stride))
        XCTAssertEqual(Int(probe.offset_count), 1)
        let pairs: [(Int?, Int)] = [
            (layout.offset(of: \.model), Int(SherpaProbeOffset(probe, 0))),
        ]
        XCTAssertEqual(Int(probe.offset_count), pairs.count)
        for (swiftOffset, probeOffset) in pairs {
            XCTAssertEqual(swiftOffset, probeOffset)
        }
    }

    func testWhisperModelConfig() {
        let probe = SherpaProbeWhisperModelConfig()
        let layout = MemoryLayout<SherpaOnnxOfflineWhisperModelConfig>.self
        XCTAssertEqual(layout.size, Int(probe.size))
        XCTAssertEqual(layout.stride, Int(probe.stride))
        XCTAssertEqual(Int(probe.offset_count), 7)
        let pairs: [(Int?, Int)] = [
            (layout.offset(of: \.encoder), Int(SherpaProbeOffset(probe, 0))),
            (layout.offset(of: \.decoder), Int(SherpaProbeOffset(probe, 1))),
            (layout.offset(of: \.language), Int(SherpaProbeOffset(probe, 2))),
            (layout.offset(of: \.task), Int(SherpaProbeOffset(probe, 3))),
            (layout.offset(of: \.tail_paddings), Int(SherpaProbeOffset(probe, 4))),
            (layout.offset(of: \.enable_token_timestamps), Int(SherpaProbeOffset(probe, 5))),
            (layout.offset(of: \.enable_segment_timestamps), Int(SherpaProbeOffset(probe, 6))),
        ]
        XCTAssertEqual(Int(probe.offset_count), pairs.count)
        for (swiftOffset, probeOffset) in pairs {
            XCTAssertEqual(swiftOffset, probeOffset)
        }
    }

    func testLMConfig() {
        let probe = SherpaProbeLMConfig()
        let layout = MemoryLayout<SherpaOnnxOfflineLMConfig>.self
        XCTAssertEqual(layout.size, Int(probe.size))
        XCTAssertEqual(layout.stride, Int(probe.stride))
        XCTAssertEqual(Int(probe.offset_count), 2)
        let pairs: [(Int?, Int)] = [
            (layout.offset(of: \.model), Int(SherpaProbeOffset(probe, 0))),
            (layout.offset(of: \.scale), Int(SherpaProbeOffset(probe, 1))),
        ]
        XCTAssertEqual(Int(probe.offset_count), pairs.count)
        for (swiftOffset, probeOffset) in pairs {
            XCTAssertEqual(swiftOffset, probeOffset)
        }
    }

    func testSenseVoiceModelConfig() {
        let probe = SherpaProbeSenseVoiceModelConfig()
        let layout = MemoryLayout<SherpaOnnxOfflineSenseVoiceModelConfig>.self
        XCTAssertEqual(layout.size, Int(probe.size))
        XCTAssertEqual(layout.stride, Int(probe.stride))
        XCTAssertEqual(Int(probe.offset_count), 3)
        let pairs: [(Int?, Int)] = [
            (layout.offset(of: \.model), Int(SherpaProbeOffset(probe, 0))),
            (layout.offset(of: \.language), Int(SherpaProbeOffset(probe, 1))),
            (layout.offset(of: \.use_itn), Int(SherpaProbeOffset(probe, 2))),
        ]
        XCTAssertEqual(Int(probe.offset_count), pairs.count)
        for (swiftOffset, probeOffset) in pairs {
            XCTAssertEqual(swiftOffset, probeOffset)
        }
    }

    func testMoonshineModelConfig() {
        let probe = SherpaProbeMoonshineModelConfig()
        let layout = MemoryLayout<SherpaOnnxOfflineMoonshineModelConfig>.self
        XCTAssertEqual(layout.size, Int(probe.size))
        XCTAssertEqual(layout.stride, Int(probe.stride))
        XCTAssertEqual(Int(probe.offset_count), 5)
        let pairs: [(Int?, Int)] = [
            (layout.offset(of: \.preprocessor), Int(SherpaProbeOffset(probe, 0))),
            (layout.offset(of: \.encoder), Int(SherpaProbeOffset(probe, 1))),
            (layout.offset(of: \.uncached_decoder), Int(SherpaProbeOffset(probe, 2))),
            (layout.offset(of: \.cached_decoder), Int(SherpaProbeOffset(probe, 3))),
            (layout.offset(of: \.merged_decoder), Int(SherpaProbeOffset(probe, 4))),
        ]
        XCTAssertEqual(Int(probe.offset_count), pairs.count)
        for (swiftOffset, probeOffset) in pairs {
            XCTAssertEqual(swiftOffset, probeOffset)
        }
    }

    func testOfflineModelConfig() {
        let probe = SherpaProbeOfflineModelConfig()
        let layout = MemoryLayout<SherpaOnnxOfflineModelConfig>.self
        XCTAssertEqual(layout.size, Int(probe.size))
        XCTAssertEqual(layout.stride, Int(probe.stride))
        XCTAssertEqual(Int(probe.offset_count), 15)
        let pairs: [(Int?, Int)] = [
            (layout.offset(of: \.transducer), Int(SherpaProbeOffset(probe, 0))),
            (layout.offset(of: \.paraformer), Int(SherpaProbeOffset(probe, 1))),
            (layout.offset(of: \.nemo_ctc), Int(SherpaProbeOffset(probe, 2))),
            (layout.offset(of: \.whisper), Int(SherpaProbeOffset(probe, 3))),
            (layout.offset(of: \.tdnn), Int(SherpaProbeOffset(probe, 4))),
            (layout.offset(of: \.tokens), Int(SherpaProbeOffset(probe, 5))),
            (layout.offset(of: \.num_threads), Int(SherpaProbeOffset(probe, 6))),
            (layout.offset(of: \.debug), Int(SherpaProbeOffset(probe, 7))),
            (layout.offset(of: \.provider), Int(SherpaProbeOffset(probe, 8))),
            (layout.offset(of: \.model_type), Int(SherpaProbeOffset(probe, 9))),
            (layout.offset(of: \.modeling_unit), Int(SherpaProbeOffset(probe, 10))),
            (layout.offset(of: \.bpe_vocab), Int(SherpaProbeOffset(probe, 11))),
            (layout.offset(of: \.telespeech_ctc), Int(SherpaProbeOffset(probe, 12))),
            (layout.offset(of: \.sense_voice), Int(SherpaProbeOffset(probe, 13))),
            (layout.offset(of: \.moonshine), Int(SherpaProbeOffset(probe, 14))),
        ]
        XCTAssertEqual(Int(probe.offset_count), pairs.count)
        for (swiftOffset, probeOffset) in pairs {
            XCTAssertEqual(swiftOffset, probeOffset)
        }
    }

    func testCtcFstDecoderConfig() {
        let probe = SherpaProbeCtcFstDecoderConfig()
        let layout = MemoryLayout<SherpaOnnxOfflineCtcFstDecoderConfig>.self
        XCTAssertEqual(layout.size, Int(probe.size))
        XCTAssertEqual(layout.stride, Int(probe.stride))
        XCTAssertEqual(Int(probe.offset_count), 2)
        let pairs: [(Int?, Int)] = [
            (layout.offset(of: \.graph), Int(SherpaProbeOffset(probe, 0))),
            (layout.offset(of: \.max_active), Int(SherpaProbeOffset(probe, 1))),
        ]
        XCTAssertEqual(Int(probe.offset_count), pairs.count)
        for (swiftOffset, probeOffset) in pairs {
            XCTAssertEqual(swiftOffset, probeOffset)
        }
    }

    func testHomophoneReplacerConfig() {
        let probe = SherpaProbeHomophoneReplacerConfig()
        let layout = MemoryLayout<SherpaOnnxHomophoneReplacerConfig>.self
        XCTAssertEqual(layout.size, Int(probe.size))
        XCTAssertEqual(layout.stride, Int(probe.stride))
        XCTAssertEqual(Int(probe.offset_count), 3)
        let pairs: [(Int?, Int)] = [
            (layout.offset(of: \.dict_dir), Int(SherpaProbeOffset(probe, 0))),
            (layout.offset(of: \.lexicon), Int(SherpaProbeOffset(probe, 1))),
            (layout.offset(of: \.rule_fsts), Int(SherpaProbeOffset(probe, 2))),
        ]
        XCTAssertEqual(Int(probe.offset_count), pairs.count)
        for (swiftOffset, probeOffset) in pairs {
            XCTAssertEqual(swiftOffset, probeOffset)
        }
    }

    func testOfflineRecognizerConfig() {
        let probe = SherpaProbeOfflineRecognizerConfig()
        let layout = MemoryLayout<SherpaOnnxOfflineRecognizerConfig>.self
        XCTAssertEqual(layout.size, Int(probe.size))
        XCTAssertEqual(layout.stride, Int(probe.stride))
        XCTAssertEqual(Int(probe.offset_count), 12)
        let pairs: [(Int?, Int)] = [
            (layout.offset(of: \.feat_config), Int(SherpaProbeOffset(probe, 0))),
            (layout.offset(of: \.model_config), Int(SherpaProbeOffset(probe, 1))),
            (layout.offset(of: \.lm_config), Int(SherpaProbeOffset(probe, 2))),
            (layout.offset(of: \.decoding_method), Int(SherpaProbeOffset(probe, 3))),
            (layout.offset(of: \.max_active_paths), Int(SherpaProbeOffset(probe, 4))),
            (layout.offset(of: \.hotwords_file), Int(SherpaProbeOffset(probe, 5))),
            (layout.offset(of: \.hotwords_score), Int(SherpaProbeOffset(probe, 6))),
            (layout.offset(of: \.rule_fsts), Int(SherpaProbeOffset(probe, 7))),
            (layout.offset(of: \.rule_fars), Int(SherpaProbeOffset(probe, 8))),
            (layout.offset(of: \.blank_penalty), Int(SherpaProbeOffset(probe, 9))),
            (layout.offset(of: \.hr), Int(SherpaProbeOffset(probe, 10))),
            (layout.offset(of: \.ctc_fst_decoder_config), Int(SherpaProbeOffset(probe, 11))),
        ]
        XCTAssertEqual(Int(probe.offset_count), pairs.count)
        for (swiftOffset, probeOffset) in pairs {
            XCTAssertEqual(swiftOffset, probeOffset)
        }
    }

    func testSileroVadModelConfig() {
        let probe = SherpaProbeSileroVadModelConfig()
        let layout = MemoryLayout<SherpaOnnxSileroVadModelConfig>.self
        XCTAssertEqual(layout.size, Int(probe.size))
        XCTAssertEqual(layout.stride, Int(probe.stride))
        XCTAssertEqual(Int(probe.offset_count), 6)
        let pairs: [(Int?, Int)] = [
            (layout.offset(of: \.model), Int(SherpaProbeOffset(probe, 0))),
            (layout.offset(of: \.threshold), Int(SherpaProbeOffset(probe, 1))),
            (layout.offset(of: \.min_silence_duration), Int(SherpaProbeOffset(probe, 2))),
            (layout.offset(of: \.min_speech_duration), Int(SherpaProbeOffset(probe, 3))),
            (layout.offset(of: \.window_size), Int(SherpaProbeOffset(probe, 4))),
            (layout.offset(of: \.max_speech_duration), Int(SherpaProbeOffset(probe, 5))),
        ]
        XCTAssertEqual(Int(probe.offset_count), pairs.count)
        for (swiftOffset, probeOffset) in pairs {
            XCTAssertEqual(swiftOffset, probeOffset)
        }
    }

    func testTenVadModelConfig() {
        let probe = SherpaProbeTenVadModelConfig()
        let layout = MemoryLayout<SherpaOnnxTenVadModelConfig>.self
        XCTAssertEqual(layout.size, Int(probe.size))
        XCTAssertEqual(layout.stride, Int(probe.stride))
        XCTAssertEqual(Int(probe.offset_count), 6)
        let pairs: [(Int?, Int)] = [
            (layout.offset(of: \.model), Int(SherpaProbeOffset(probe, 0))),
            (layout.offset(of: \.threshold), Int(SherpaProbeOffset(probe, 1))),
            (layout.offset(of: \.min_silence_duration), Int(SherpaProbeOffset(probe, 2))),
            (layout.offset(of: \.min_speech_duration), Int(SherpaProbeOffset(probe, 3))),
            (layout.offset(of: \.window_size), Int(SherpaProbeOffset(probe, 4))),
            (layout.offset(of: \.max_speech_duration), Int(SherpaProbeOffset(probe, 5))),
        ]
        XCTAssertEqual(Int(probe.offset_count), pairs.count)
        for (swiftOffset, probeOffset) in pairs {
            XCTAssertEqual(swiftOffset, probeOffset)
        }
    }

    func testVadModelConfig() {
        let probe = SherpaProbeVadModelConfig()
        let layout = MemoryLayout<SherpaOnnxVadModelConfig>.self
        XCTAssertEqual(layout.size, Int(probe.size))
        XCTAssertEqual(layout.stride, Int(probe.stride))
        XCTAssertEqual(Int(probe.offset_count), 6)
        let pairs: [(Int?, Int)] = [
            (layout.offset(of: \.silero_vad), Int(SherpaProbeOffset(probe, 0))),
            (layout.offset(of: \.sample_rate), Int(SherpaProbeOffset(probe, 1))),
            (layout.offset(of: \.num_threads), Int(SherpaProbeOffset(probe, 2))),
            (layout.offset(of: \.provider), Int(SherpaProbeOffset(probe, 3))),
            (layout.offset(of: \.debug), Int(SherpaProbeOffset(probe, 4))),
            (layout.offset(of: \.ten_vad), Int(SherpaProbeOffset(probe, 5))),
        ]
        XCTAssertEqual(Int(probe.offset_count), pairs.count)
        for (swiftOffset, probeOffset) in pairs {
            XCTAssertEqual(swiftOffset, probeOffset)
        }
        // The round-6 bug pins: C reads sample_rate at 32 and num_threads at
        // 36 (the embedded Silero config is padded to its full sizeof 32);
        // the old Swift mirror had them at 28 and 32. Sizes matched (88),
        // which is why no size check ever caught it.
        XCTAssertEqual(Int(probe.size), 88)
        XCTAssertEqual(Int(SherpaProbeOffset(probe, 1)), 32)
        XCTAssertEqual(Int(SherpaProbeOffset(probe, 2)), 36)
    }

    func testSpeechSegment() {
        let probe = SherpaProbeSpeechSegment()
        let layout = MemoryLayout<SherpaOnnxSpeechSegment>.self
        XCTAssertEqual(layout.size, Int(probe.size))
        XCTAssertEqual(layout.stride, Int(probe.stride))
        XCTAssertEqual(Int(probe.offset_count), 3)
        let pairs: [(Int?, Int)] = [
            (layout.offset(of: \.start), Int(SherpaProbeOffset(probe, 0))),
            (layout.offset(of: \.samples), Int(SherpaProbeOffset(probe, 1))),
            (layout.offset(of: \.n), Int(SherpaProbeOffset(probe, 2))),
        ]
        XCTAssertEqual(Int(probe.offset_count), pairs.count)
        for (swiftOffset, probeOffset) in pairs {
            XCTAssertEqual(swiftOffset, probeOffset)
        }
    }

    func testOfflineRecognizerResult() {
        let probe = SherpaProbeOfflineRecognizerResult()
        let layout = MemoryLayout<SherpaOnnxOfflineRecognizerResult>.self
        XCTAssertEqual(layout.size, Int(probe.size))
        XCTAssertEqual(layout.stride, Int(probe.stride))
        XCTAssertEqual(Int(probe.offset_count), 16)
        let pairs: [(Int?, Int)] = [
            (layout.offset(of: \.text), Int(SherpaProbeOffset(probe, 0))),
            (layout.offset(of: \.timestamps), Int(SherpaProbeOffset(probe, 1))),
            (layout.offset(of: \.count), Int(SherpaProbeOffset(probe, 2))),
            (layout.offset(of: \.tokens), Int(SherpaProbeOffset(probe, 3))),
            (layout.offset(of: \.tokens_arr), Int(SherpaProbeOffset(probe, 4))),
            (layout.offset(of: \.json), Int(SherpaProbeOffset(probe, 5))),
            (layout.offset(of: \.lang), Int(SherpaProbeOffset(probe, 6))),
            (layout.offset(of: \.emotion), Int(SherpaProbeOffset(probe, 7))),
            (layout.offset(of: \.event), Int(SherpaProbeOffset(probe, 8))),
            (layout.offset(of: \.durations), Int(SherpaProbeOffset(probe, 9))),
            (layout.offset(of: \.ys_log_probs), Int(SherpaProbeOffset(probe, 10))),
            (layout.offset(of: \.segment_timestamps), Int(SherpaProbeOffset(probe, 11))),
            (layout.offset(of: \.segment_durations), Int(SherpaProbeOffset(probe, 12))),
            (layout.offset(of: \.segment_texts), Int(SherpaProbeOffset(probe, 13))),
            (layout.offset(of: \.segment_texts_arr), Int(SherpaProbeOffset(probe, 14))),
            (layout.offset(of: \.segment_count), Int(SherpaProbeOffset(probe, 15))),
        ]
        XCTAssertEqual(Int(probe.offset_count), pairs.count)
        for (swiftOffset, probeOffset) in pairs {
            XCTAssertEqual(swiftOffset, probeOffset)
        }
    }
}

// ---------------------------------------------------------------------------
// VAD reset equivalence
// ---------------------------------------------------------------------------

final class SherpaVadResetTests: XCTestCase {
    func testConsecutiveFilesMatchAloneRuns() throws {
        let root = repoRoot
        guard let libPath = sherpaLibraryPath(modelsRoot: root.appendingPathComponent("models")) else {
            throw XCTSkip("libsherpa-onnx-c-api.dylib not found under models/voice/sherpa-onnx")
        }
        let silero = root.appendingPathComponent("models/voice/silero_vad_v5.onnx")
        let modelDir = root.appendingPathComponent("models/voice/sherpa-onnx-moonshine-tiny-en-int8")
        guard FileManager.default.fileExists(atPath: silero.path),
              FileManager.default.fileExists(atPath: modelDir.path) else {
            throw XCTSkip("Silero/Moonshine models not downloaded")
        }

        let manifest = try VoiceManifest.load(root.appendingPathComponent("bench/voice/manifest.json"))
        let entries = Array(manifest.entries.filter {
            $0.voice == "Samantha" && $0.ratePercent == 0 && $0.noise == "clean"
        }.prefix(2))
        XCTAssertEqual(entries.count, 2)

        let library = try SherpaLibrary(path: libPath.path)
        func candidate() throws -> SherpaCandidate {
            try SherpaCandidate(
                library: library, model: .moonshine,
                paths: SherpaModelPaths(
                    directory: modelDir,
                    tokens: modelDir.appendingPathComponent("tokens.txt")
                ),
                vadModel: silero
            )
        }
        func spec(for entry: ManifestEntry) -> CommandSpec {
            CommandSpec(
                id: String(entry.id.split(separator: "--").first ?? Substring(entry.id)),
                text: entry.command, group: entry.group, tree: nil
            )
        }
        func wav(_ entry: ManifestEntry) throws -> WavFile {
            try WavFile.read(root.appendingPathComponent("bench/voice/wavs").appendingPathComponent(entry.file))
        }

        // Each file alone: a fresh candidate per file.
        let aloneA = try candidate().run(try wav(entries[0]), entry: entries[0], spec: spec(for: entries[0]))
        let aloneB = try candidate().run(try wav(entries[1]), entry: entries[1], spec: spec(for: entries[1]))
        // Back to back through one candidate: run() must reset every VAD.
        let shared = try candidate()
        let seqA = try shared.run(try wav(entries[0]), entry: entries[0], spec: spec(for: entries[0]))
        let seqB = try shared.run(try wav(entries[1]), entry: entries[1], spec: spec(for: entries[1]))

        // Endpoints are chunk-quantised (20 ms feed chunks) plus sub-ms clock
        // jitter; 80 ms covers both runs of the same file.
        let tolerance = 80.0
        for (alone, seq, name) in [(aloneA, seqA, "file A"), (aloneB, seqB, "file B")] {
            XCTAssertEqual(
                Set(alone.endpointMs.keys), Set(seq.endpointMs.keys),
                "\(name): endpoint keys differ"
            )
            for key in alone.endpointMs.keys.sorted() {
                XCTAssertEqual(
                    alone.endpointMs[key]!, seq.endpointMs[key]!, accuracy: tolerance,
                    "\(name): endpoint \(key) drifted (alone \(alone.endpointMs[key]!), consecutive \(seq.endpointMs[key]!))"
                )
            }
        }
    }
}