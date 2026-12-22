# Third-party notices

Everything Skyfall links, dlopens or downloads at runtime, with its license.
Code and scripts in this repository are MIT (see `LICENSE`); the items below
are not.

## Swift package dependencies

| Package | License | Use |
|---|---|---|
| [swift-argument-parser](https://github.com/apple/swift-argument-parser) (Apple, 1.5.0) | Apache-2.0 | The `skyfall` CLI and the app's command surface |
| [AppUpdater](https://github.com/mxcl/AppUpdater) (Max Howell, 4.2.2) | Unlicense | Updates from GitHub releases |
| [Version](https://github.com/mxcl/Version) (Max Howell, 2.2.4) | Apache-2.0 | Used by AppUpdater |

## Runtime libraries (bundled, pinned in `config/runtime.lock`)

| Library | Source | License |
|---|---|---|
| `liblitert-lm.dylib` | `litert-lm-nightly 0.21.0.dev20261217` (PyPI) | [Google AI Edge LiteRT](https://github.com/google-ai-edge/LiteRT) — Apache-2.0 |
| `libLiteRtDispatch_AppleCoreAI.dylib` | `ai-edge-litert-sdk-apple-coreai-nightly 2.6.0.dev20261218` (PyPI) | Apache-2.0 (Apple Core AI dispatch for LiteRT) |
| `libsherpa-onnx-c-api.dylib`, `libonnxruntime.dylib` | sherpa-onnx 2.0.4 macOS arm64 shared tarball (GitHub release) | [Apache-2.0](https://github.com/k2-fsa/sherpa-onnx/blob/v2.0.4/LICENSE) (bundles [onnxruntime](https://github.com/microsoft/onnxruntime), MIT) |

## Models (downloaded by onboarding, pinned in `config/models.lock`)

| Model | License |
|---|---|
| [Gemma 4 E2B Skyfall](https://huggingface.co/KamilPyc/gemma-4-E2B-skyfall-coreai) (Core AI, 4k context), a fine-tune of `google/gemma-4-E2B-it-qat-mobile-transformers` | [Apache-2.0](https://huggingface.co/KamilPyc/gemma-4-E2B-skyfall-coreai#licence) |
| Parakeet TDT 0.6B v3 int8 (sherpa-onnx export) | CC-BY-4.0 (weights), Apache-2.0 (packaging) |
| Silero VAD v5 | [MIT](https://github.com/snakers4/silero-vad/blob/master/LICENSE) |

SHA-256 of every artifact above: `config/models.lock`, `config/runtime.lock`
and `bench/voice/ASSETS.md`.

## System components (not distributed)

- macOS frameworks: ScreenCaptureKit, ApplicationServices (AX), Speech /
  SpeechAnalyzer, AVFoundation, AppKit, Combine.
- The `say`(1) system voices (Samantha, Daniel, Sandy) used to synthesize the
  540 voice fixtures in `bench/voice/` — regenerated locally by
  `scripts/make_voice_wavs.sh`, not distributed.