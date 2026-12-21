# RESULTS — Skyfall benchmarks

Everyday and speed benchmarks against the decision cascade, with a
cloud-model desktop agent as baseline. The baseline's own numbers come
from its published benchmark harness (hosted vision model; latency
measured with that harness, model latency injected); its side of each
table appears only as "baseline".

Machine/date (Skyfall): Apple M4 Pro, macOS 27.2.1, Apple Swift version 6.4.4 (swiftlang-6.4.4.3.6 clang-2100.5.3.3) · 2026-12-21
Machine/date (baseline): Apple M1 Pro, Darwin 25.6.0, Python 3.11.11 · 2026-12-17

## Speed: task to first proposed action

The baseline measures from the end of speech to the action the client acknowledges, through the whole pipeline (STT endpoint, planner, safety gate, simulated app), 20 runs per scenario. Skyfall measures from tree parse to the first proposed action of the decision cascade — real local model, preview only, no speech and no injection — 30 runs per scenario, seed 1. The two zero-model baseline columns bound its pipeline overhead; the measured-model column adds its recorded model and decider medians.

| scenario | Baseline zero-model | Baseline measured model | Skyfall | Skyfall stage | ok |
|---|---:|---:|---:|---|---|
| search | 7 / 17 ms | 1194 / 1370 ms | 0 / 0 ms | rule 30 | 30/30 |
| click | 26 / 30 ms | 1660 / 1796 ms | 1154 / 1181 ms | vision 30 | 30/30 |
| scroll | 4 / 9 ms | 6 / 14 ms | 1 / 1 ms | rule 30 | 30/30 |
| find | 26 / 28 ms | 1170 / 1389 ms | 1 / 1 ms | rule 30 | 30/30 |
| answer | 21 / 40 ms | 1219 / 1342 ms | 2037 / 2139 ms | model 30 | 30/30 |

## First request after launch

The baseline's number injects a 1500 ms app-server start on a hosted planner stand-in; Skyfall's is five fresh processes (release build). The instant layer answers this search, so Skyfall loads no model here; a first request that needs the model also waits for the engine, which took 1116 ms to load in this run (compile cached).

| | Baseline (hosted planner stand-in) | Skyfall |
|---|---:|---:|
| first request after launch, search p50 / p95 | 2453 / 2554 ms | 122 / 151 ms |

## Everyday cases: first proposed action

The baseline's everyday request set (plus the still-page case) runs against a scripted fake machine with a scripted model and checks the full task. Skyfall runs the same ten requests plus STILL_PAGE against fixture AX trees with the real local model in preview and classifies only the first proposed action, so `full_task_supported: false` cases compare first actions, not outcomes.

| # | text | front | Baseline check | stage | chosen | P | outcome | ms |
|---:|---|---|---|---|---|---:|---|---:|
| 1 | press 7 | Calculator | Calculator's display shows 7 and exactly the Calculator 7 key was pressed, without a model turn | rule | press 7 | — | CORRECT_INSTANT | 49.9 |
| 2 | scroll down | Safari | the page moved down and the request never reached the model | rule | scroll down | — | CORRECT_INSTANT | 0.6 |
| 3 | scroll down | Safari | the request reports that nothing moved instead of done, and never reached the model | rule | scroll down | — | NOT_MEASURABLE_IN_PREVIEW | 0.5 |
| 4 | open calculator and add 2 and 2 | Finder | Calculator is opened exactly once, nothing is typed into Finder, Calculator shows 4, and the task ends done | rule | open Calculator | — | CORRECT_INSTANT | 0.7 |
| 5 | open safari and mail | Finder | Safari is opened exactly once and Mail exactly once, and the task ends done | rule | open Safari | — | CORRECT_INSTANT | 0.6 |
| 6 | switch to safari | Finder | Safari is opened exactly once within at most two model turns, and the task ends done | rule | open Safari | — | CORRECT_INSTANT | 0.5 |
| 7 | reload | TextEdit | nothing is pressed or typed in TextEdit and the task ends done or stopped without reloading anything | rule | decline | — | CORRECT_INSTANT | 0.5 |
| 8 | next tab | Safari | Safari moves to its second tab and the request never reached the model | rule | press cmd+shift+] | — | CORRECT_INSTANT | 0.5 |
| 9 | zoom in | Safari | Safari's zoom becomes 1 and the request never reached the model | rule | press cmd+= | — | CORRECT_INSTANT | 0.5 |
| 10 | type hello world | TextEdit | TextEdit receives exactly the text hello world and the request never reached the model | rule | type "hello world" | — | CORRECT_INSTANT | 0.5 |
| 11 | open downloads | Finder | Finder shows the Downloads folder and the request never reached the model | rule | click "Downloads" | 1.000 | CORRECT_INSTANT | 0.7 |

Totals (11 cases): CORRECT_INSTANT 10 · NOT_MEASURABLE_IN_PREVIEW 1
First action only (task needs more turns): open-calculator-and-add, open-safari-and-mail

## How these differ

- **Clock.** Baseline: end of speech → client-acknowledged action, with simulated STT/model/decider latencies and a simulated app. Skyfall: tree parse → first proposed action, real cascade and real local model (Gemma 4 E2B, Core AI), preview only.
- **Scenarios.** The baseline's `scroll`, `find` and `answer` are pipeline commands (instant shortcuts, an answer path); Skyfall's instant layer answers `search`, `scroll` and `find` without a model turn and its answer route answers through the model, so all five scenarios are timed.
- **Search.** The baseline types into a field of its simulated app through its model; Skyfall's instant layer opens the web results page for the query without a model turn. Same kind of request, different first action.
- **Answer.** The baseline's time is to the first written text; Skyfall's is to the complete answer.
- **Click.** The baseline's click scenario waits for the safety decision; Skyfall's click scenario is a model miss on a tree without the target, so it falls through to vision grounding.
- **Everyday.** The baseline checks whole tasks on a scripted fake machine; Skyfall classifies the first proposed action against fixture trees, so multi-turn tasks compare only their first action.
- **Machines and runs.** Baseline: Apple M1 Pro, 20 runs per scenario. Skyfall: Apple M4 Pro, 30 runs per scenario.

