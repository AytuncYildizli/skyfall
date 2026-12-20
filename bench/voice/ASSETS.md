# ASSETS — voice spike binaries and models

Everything under `models/voice/` (gitignored via `/models/`). Downloaded once on
2026-12-19 on the bench Mac; nothing is fetched at runtime and no audio leaves
the machine. SHA-256 of every file actually used, plus the published checksum
cross-checks where the release provides them.

## sherpa-onnx runtime (C API, dlopen)

| Item | Source |
|---|---|
| Package | sherpa-onnx v2.0.4, prebuilt macOS shared library (arm64) |
| URL | https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/sherpa-onnx-v2.0.4-osx-arm64-shared.tar.bz2 |
| Tarball SHA-256 | `c90764fa60b1a9df34e67e2770a41d1f55e7e412c0f8a38cf43415b5ab8e028e` |
| Published check | release `checksum.txt` lists the same value for `sherpa-onnx-v2.0.4-osx-arm64-shared.tar.bz2` — verified |
| Bundles | onnxruntime 1.17.1 (dylibs in `lib/`) |
| Location | `models/voice/sherpa-onnx/sherpa-onnx-v2.0.4-osx-arm64-shared/` (`lib/`, `include/sherpa-onnx/`, `bin/`) |

Loaded with `dlopen`/`dlsym` from `lib/libsherpa-onnx-c-api.dylib` (same pattern
as `SkyfallLiteRT`); `lib/` is exported as `DYLD_LIBRARY_PATH` so the c-api dylib
resolves `libonnxruntime.dylib` at load.

| File | SHA-256 |
|---|---|
| `lib/libsherpa-onnx-c-api.dylib` | `5668326ab575752b9a3414ac1b7a5c5be482a4ac9dc83a94d7a9badeb56e82e2` |
| `lib/libsherpa-onnx-cxx-api.dylib` | `a0f8e8507e118af98770d1a3af34ef581030b31504b07fe7888aa5f3b5244b64` |
| `lib/libonnxruntime.dylib` | `3567d114f7299d559993e536d605a6f46d7bc9d2542004accc80ee9bf5457f0b` |

## Silero VAD

| Item | Source |
|---|---|
| Model | silero_vad_v5.onnx |
| URL | https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad_v5.onnx |
| SHA-256 | `6b99cbfd39246b6706f98ec13c7c50c6b299181f2474fa05cbc8046acc274396` |
| Location | `models/voice/silero_vad_v5.onnx` |

Used both standalone (endpoint thresholds 200/300/500 ms) and as the VAD gate in
front of Apple SpeechAnalyzer (`apple-vad` candidate).

## Moonshine tiny English (int8)

| Item | Source |
|---|---|
| Model | Moonshine tiny English, int8 ONNX export (csukuangfj export of UseMoonshine/moonshine-tiny-en) |
| URL | https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-moonshine-tiny-en-int8.tar.bz2 |
| Tarball SHA-256 | `d5fe6ec4334fef36255b2a4010412cad4c007e33103fec62fb5d17cad88086f2` |
| Location | `models/voice/sherpa-onnx-moonshine-tiny-en-int8/` |

| File | SHA-256 |
|---|---|
| `preprocess.onnx` | `f33addce61a143460fe753b5ee5b7db255e5140b5b779c065b94f6c83ff0bf4e` |
| `encode.int8.onnx` | `8774dfba578de027ec6595c2c654a0836434489bc963a0db124a7f181f571acb` |
| `uncached_decode.int8.onnx` | `216737000dd5881a17aa043f6bbd286add33e4c3b0ae257153e2ec15438bdc41` |
| `cached_decode.int8.onnx` | `2aff28bba6a03d8dcf5c9feac45462629bae37317442299f28115ad09da773f6` |
| `tokens.txt` | `1165c2aeb9f72f457a83be2d459a09054f27490acd9b41bd43794dfd25e296ea` |

## Parakeet TDT 0.6B v3 (int8)

| Item | Source |
|---|---|
| Model | nemo parakeet-tdt-0.6b-v3, int8 ONNX export (csukuangfj) |
| URL | https://huggingface.co/csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8/resolve/main/{encoder,decoder,joiner}.int8.onnx, tokens.txt |
| Location | `models/voice/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8/` |

| File | SHA-256 |
|---|---|
| `encoder.int8.onnx` | `269c3819b33395c9a85b68afa6378d76cb52ccb2f38cb9e657285c23e0a1ebe8` |
| `decoder.int8.onnx` | `0222a86147299d4dee90edf95b6d13827edb42ad8b7c9cf0b2582f030937c0b5` |
| `joiner.int8.onnx` | `cbd02f3696e9944970111fb439d9c3fd365a80374565f13f2b9c7007d253fc98` |
| `tokens.txt` | `d58544679ea4bc6ac563d1f545eb7d474bd6cfa467f0a6e2c1dc1c7d37e3c35d` |

## Whisper base (int8)

| Item | Source |
|---|---|
| Model | OpenAI whisper base, int8 ONNX export (sherpa-onnx asr-models) |
| URL | https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-whisper-base.tar.bz2 |
| Location | `models/voice/sherpa-onnx-whisper-base/` |

| File | SHA-256 |
|---|---|
| `base-encoder.int8.onnx` | `0b8fb1304b6109976038efff5ace81720e00386f3ff6b54ee8c75291ca0a1e11` |
| `base-decoder.int8.onnx` | `9759d217388a01b3a4c7c15533201067b48ae819c4daafc8624e64b9409dc02d` |
| `base-tokens.txt` | `b34b360dbb493e781e479794586d661700670d65564001f23024971d1f2fa126` |

The tarball also carries the fp32 `base-encoder.onnx` / `base-decoder.onnx`; the
benchmark loads the int8 variants (spec: "Whisper base int8").

## Apple SpeechAnalyzer / SpeechTranscriber

System framework (`Speech.framework`, macOS 26+), in process — no download. The
`en_US` transcription asset is installed through
`AssetInstallationRequest`/`AssetInvocators` at first use if missing.

## Test audio

Generated locally by `/usr/bin/say` (macOS 27.2.1 voices Samantha, Daniel, Sandy
— all `en_US`): 30 commands × 3 voices × 2 rates (default, +20%) = 180 clean
WAVs (16 kHz mono LEI16, 0.5 s leading / 1.5 s trailing silence), plus noisy
copies (pink noise + 60 Hz fan hum at 10 dB SNR) for Samantha at default rate =
60 files. Manifest with per-file speech boundaries: `bench/voice/manifest.json`.