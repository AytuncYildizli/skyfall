# Changelog

## 0.1.0 — 2026-12-20

First public release.

- **Cascade:** instant layer (phrase grammar, per-app keymap, app index,
  compound splitting) → eight-route model router → the route's turn, with two
  safety checks (shuffled-tree consistency, target grounding) and vision
  grounding for targets the AX tree does not contain. Preview-only: proposed
  actions are shown, never injected; `needs_confirmation` on irreversible
  words.
- **Model backend:** in-process LiteRT-LM Core AI (Gemma 4 E2B, Apple Neural
  Engine decode, GPU vision encoder) behind a dlopen'd C library, one
  dedicated inference thread, persistent engine cache, Ctrl-C-safe shutdown.
- **App:** menu-bar extra with non-activating status bar and answer card,
  settings (threshold, microphone, global shortcuts), onboarding window that
  downloads and verifies the model (`config/models.lock`), light and dark.
- **Voice:** sherpa-onnx (Parakeet TDT 0.6B v3 int8, Silero VAD v5) behind a
  VAD gate, benchmarked against Apple SpeechAnalyzer over 540 locally
  synthesized fixtures (`bench/voice/`).
- **Benchmarks:** `bench everyday` / `bench speed` over fixture trees,
  `scripts/bench_compare.py` → `bench/results/RESULTS.md` against a
  cloud-model desktop agent baseline; `scripts/eval_cascade.sh` 17-task
  evaluation; `docs/parity-final.md` records the final acceptance run of the
  Swift port against the Rust reference before the legacy code was removed.
- **Release chain:** `config/app.env` identity, pinned runtime dylibs with
  SHA-256 locks, Developer ID signing, notarization, DMG
  (docs/RELEASING.md).