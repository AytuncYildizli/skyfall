# Contributing

## Requirements

- macOS 27 or later, Xcode 27+ command line tools (Swift 6.4+).
- For the real-model tests and the benches: the fine-tuned Gemma 4 E2B Core AI model at
  `models/gemma-4-E2B-skyfall_coreai_4k.litertlm` and the runtime dylibs from
  `scripts/fetch_runtime.sh` (both gitignored).
- Accessibility permission for your terminal, for live tree walks.

## Build and test

```sh
cd swift
swift build -c release     # warning-free is the bar
swift test                 # core, session, voice, onboarding suites
SKYFALL_REAL_MODEL=1 swift test   # + the three real-model tests
```

## Conventions

- Swift 6 strict concurrency; the engine lives on one dedicated thread owned
  by a run loop, addressed through channels (the LiteRT handles are not
  `Send`).
- Prompt templates, the id alphabet and the softmax live in one place
  (`SkyfallCore/Model.swift`) — every stage that reaches the model shares
  them.
- Bench numbers are real clocks, preview only; nothing is simulated or
  injected. `bench tasks` is the exception: the model and the live loop are
  real, the apps are simulated, so it counts finished tasks and is not a
  latency number. Tune on its `dev` tasks, only report the `test`,
  `heldout` and `fresh` ones. A benchmark result commits as JSON under `bench/results/` and is
  rendered by `scripts/bench_compare.py`.
- Model processes: run them one at a time under `scripts/memguard.sh`
  (tree-aware peak RSS limit) when measuring or verifying.
- Committed files are linted by `scripts/lint_names.sh`: competitor/legacy
  product names (patterns from `config/denylist.local`, gitignored, or the
  `NAME_DENYLIST` CI secret) and scrub patterns (personal absolute paths,
  emails) committed in the script itself.

## Layout

See the repository layout in the README. The short version: `SkyfallCore` is
the cascade and the model boundary, `SkyfallLiteRT` the dlopen bindings,
`SkyfallVoice` the speech stack, `SkyfallSession` the event contract between
drivers and UI, `SkyfallOnboarding` the download and first-run flow,
`SkyfallApp` the menu-bar app, `skyfall` the CLI.

## Releasing

docs/RELEASING.md, step by step. The first commit and the tags live on
GitHub; CI (`.github/workflows/`) builds, tests and lints every push and
runs the release chain on `v*` tags when the signing secrets exist.