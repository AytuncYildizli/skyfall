#!/usr/bin/env python3
"""Render RESULTS.md: Skyfall's bench results against a baseline.

Reads the speed JSONs written by `skyfall bench speed` and `skyfall bench
everyday`, plus the baseline's published speed JSONs (a cloud-model desktop
agent; its numbers live under a gitignored directory given on the command
line, never vendored), and writes the rendered markdown comparison. Stdlib
only.

    python3 scripts/bench_compare.py --baseline-dir build/baseline \
        [--out bench/results/RESULTS.md]
"""
from __future__ import annotations

import argparse
import json
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCENARIOS = ("search", "click", "scroll", "find", "answer")


def pct(xs: list[float], q: float) -> float:
    """Linear interpolation, the same definition the Swift port uses."""
    if not xs:
        return float("nan")
    sorted_ = sorted(xs)
    if len(sorted_) == 1:
        return sorted_[0]
    lo = int(q * (len(sorted_) - 1))
    hi = min(lo + 1, len(sorted_) - 1)
    frac = q * (len(sorted_) - 1) - lo
    return sorted_[lo] * (1.0 - frac) + sorted_[hi] * frac


def fmt_ms(pair: tuple[float | None, float | None]) -> str:
    lo, hi = pair
    if lo is None or hi is None:
        return "—"
    return f"{lo:.0f} / {hi:.0f} ms"


def load(path: Path) -> dict:
    return json.loads(path.read_text())


def baseline_action_ms(results: dict, scenario: str) -> tuple[float | None, float | None]:
    runs = results.get(scenario) or []
    # An answer has no action; its clock is the first written text.
    key = "answer_ms" if scenario == "answer" else "action_ms"
    xs = [r[key] for r in runs if r.get(key) is not None]
    if not xs:
        return (None, None)
    return (pct(xs, 0.50), pct(xs, 0.95))


def chosen_text(action: dict | None) -> str:
    if action is None:
        return "—"
    kind = action.get("type")
    if kind == "click":
        return f'click "{action.get("label", "")}"'
    if kind == "press":
        return f'press {action.get("keys", "")}'
    if kind == "type":
        return f'type "{action.get("text", "")}"'
    if kind == "scroll":
        return f'scroll {action.get("dir", "")}'
    if kind == "open":
        return f'open {action.get("app", "")}'
    return kind or "—"


def speed_table(ours: dict, zero: dict, measured: dict) -> str:
    rows = ["| scenario | Baseline zero-model | Baseline measured model | Skyfall | Skyfall stage | ok |",
            "|---|---:|---:|---:|---|---|"]
    for scenario in SCENARIOS:
        runs = (ours.get("results") or {}).get(scenario) or []
        action = [r["action_ms"] for r in runs if r.get("action_ms") is not None]
        pair = (pct(action, 0.50), pct(action, 0.95)) if action else (None, None)
        stages = Counter(r["stage"] for r in runs)
        stage_text = ", ".join(f"{stage} {n}" for stage, n in sorted(stages.items())) or "—"
        ok = sum(1 for r in runs if r["ok"])
        rows.append(
            f"| {scenario} "
            f"| {fmt_ms(baseline_action_ms(zero['results'], scenario))} "
            f"| {fmt_ms(baseline_action_ms(measured['results'], scenario))} "
            f"| {fmt_ms(pair)} | {stage_text} | {ok}/{len(runs)} |"
        )
    return "\n".join(rows)


def engine_load_ms(ours: dict) -> float:
    """The speed run's one engine load, stamped on its model scenarios."""
    return next(r["load_ms"] for r in ours["results"]["click"] if r.get("load_ms") is not None)


def first_request_table(ours: dict, planner: dict) -> str:
    runs = ((ours.get("results") or {}).get("first_request")) or []
    xs = [r["first_request_ms"] for r in runs if r.get("first_request_ms") is not None]
    ours_pair = (pct(xs, 0.50), pct(xs, 0.95)) if xs else (None, None)
    # The baseline's first-request-after-launch rows (hosted planner stand-in):
    # the app-server start is injected (1500 ms), so the number is pipeline
    # start plus a simulated launch, not a measured engine load.
    pair = baseline_action_ms(planner["results"], "search")
    rows = [
        "| | Baseline (hosted planner stand-in) | Skyfall |",
        "|---|---:|---:|",
        f"| first request after launch, search p50 / p95 "
        f"| {fmt_ms(pair)} | {fmt_ms(ours_pair)} |",
    ]
    return "\n".join(rows)


def everyday_table(everyday: dict) -> str:
    rows = [
        "| # | text | front | Baseline check | stage | chosen | P | outcome | ms |",
        "|---:|---|---|---|---|---|---:|---|---:|",
    ]
    results = everyday.get("results") or []
    for i, case in enumerate(results, 1):
        p = case.get("p")
        rows.append(
            f"| {i} | {case['text']} | {case['front']} | {case['check']} "
            f"| {case['stage']} | {chosen_text(case.get('chosen'))} "
            f"| {p:.3f} | {case['outcome']} | {case['ms']:.1f} |"
            if p is not None
            else f"| {i} | {case['text']} | {case['front']} | {case['check']} "
            f"| {case['stage']} | {chosen_text(case.get('chosen'))} "
            f"| — | {case['outcome']} | {case['ms']:.1f} |"
        )
    outcomes = Counter(case["outcome"] for case in results)
    totals = " · ".join(f"{outcome} {n}" for outcome, n in sorted(outcomes.items()))
    fails = [case["id"] for case in results if case.get("fails_instant_check")]
    partial = [case["id"] for case in results if not case.get("full_task_supported", True)]
    rows.append("")
    rows.append(f"Totals ({len(results)} cases): {totals}")
    if fails:
        rows.append(f"Instant cases that went to the model anyway: {', '.join(fails)}")
    if partial:
        rows.append(f"First action only (task needs more turns): {', '.join(partial)}")
    return "\n".join(rows)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--speed", default=str(ROOT / "bench/results/speed.json"))
    ap.add_argument("--everyday", default=str(ROOT / "bench/results/everyday.json"))
    ap.add_argument("--baseline-dir", default=str(ROOT / "build/baseline"),
                    help="Directory with the baseline's published speed JSONs (gitignored).")
    ap.add_argument("--baseline-zero", default=None)
    ap.add_argument("--baseline-measured", default=None)
    ap.add_argument("--baseline-planner", default=None)
    ap.add_argument("--out", default=str(ROOT / "bench/results/RESULTS.md"))
    args = ap.parse_args()

    baseline_dir = Path(args.baseline_dir)
    zero_path = Path(args.baseline_zero or baseline_dir / "speed-release-zero-model.json")
    measured_path = Path(args.baseline_measured or baseline_dir / "speed-release-measured-model.json")
    planner_path = Path(args.baseline_planner or baseline_dir / "speed-codex-baseline.json")

    ours = load(Path(args.speed))
    everyday = load(Path(args.everyday))
    zero = load(zero_path)
    measured = load(measured_path)
    planner = load(planner_path)

    out: list[str] = []
    out.append("# RESULTS — Skyfall benchmarks")
    out.append("")
    out.append("Everyday and speed benchmarks against the decision cascade, with a")
    out.append("cloud-model desktop agent as baseline. The baseline's own numbers come")
    out.append("from its published benchmark harness (hosted vision model; latency")
    out.append("measured with that harness, model latency injected); its side of each")
    out.append("table appears only as \"baseline\".")
    out.append("")
    out.append(f"Machine/date (Skyfall): {ours.get('machine')} · {ours.get('date')}")
    out.append(f"Machine/date (baseline): {measured.get('machine')} · {measured.get('date')}")
    out.append("")
    out.append("## Speed: task to first proposed action")
    out.append("")
    out.append(
        "The baseline measures from the end of speech to the action the client "
        "acknowledges, through the whole pipeline (STT endpoint, planner, "
        "safety gate, simulated app), 20 runs per scenario. Skyfall measures "
        "from tree parse to the first proposed action of the decision cascade "
        "— real local model, preview only, no speech and no injection — 30 "
        "runs per scenario, seed 1. The two zero-model baseline columns bound "
        "its pipeline overhead; the measured-model column adds its recorded "
        "model and decider medians."
    )
    out.append("")
    out.append(speed_table(ours, zero, measured))
    out.append("")
    out.append("## First request after launch")
    out.append("")
    out.append(
        "The baseline's number injects a 1500 ms app-server start on a hosted "
        "planner stand-in; Skyfall's is five fresh processes (release build). The "
        "instant layer answers this search, so Skyfall loads no model here; a "
        "first request that needs the model also waits for the engine, which "
        f"took {engine_load_ms(ours):.0f} ms to load in this run (compile cached)."
    )
    out.append("")
    out.append(first_request_table(ours, planner))
    out.append("")
    out.append("## Everyday cases: first proposed action")
    out.append("")
    out.append(
        "The baseline's everyday request set (plus the still-page case) runs "
        "against a scripted fake machine with a scripted model and checks the full task. "
        "Skyfall runs the same ten requests plus STILL_PAGE against fixture "
        "AX trees with the real local model in preview and classifies only "
        "the first proposed action, so `full_task_supported: false` cases "
        "compare first actions, not outcomes."
    )
    out.append("")
    out.append(everyday_table(everyday))
    out.append("")
    out.append("## How these differ")
    out.append("")
    out.append("- **Clock.** Baseline: end of speech → client-acknowledged action, with simulated STT/model/decider latencies and a simulated app. Skyfall: tree parse → first proposed action, real cascade and real local model (Gemma 4 E2B, Core AI), preview only.")
    out.append("- **Scenarios.** The baseline's `scroll`, `find` and `answer` are pipeline commands (instant shortcuts, an answer path); Skyfall's instant layer answers `search`, `scroll` and `find` without a model turn and its answer route answers through the model, so all five scenarios are timed.")
    out.append("- **Search.** The baseline types into a field of its simulated app through its model; Skyfall's instant layer opens the web results page for the query without a model turn. Same kind of request, different first action.")
    out.append("- **Answer.** The baseline's time is to the first written text; Skyfall's is to the complete answer.")
    out.append("- **Click.** The baseline's click scenario waits for the safety decision; Skyfall's click scenario is a model miss on a tree without the target, so it falls through to vision grounding.")
    out.append("- **Everyday.** The baseline checks whole tasks on a scripted fake machine; Skyfall classifies the first proposed action against fixture trees, so multi-turn tasks compare only their first action.")
    out.append("- **Machines and runs.** Baseline: Apple M1 Pro, 20 runs per scenario. Skyfall: Apple M4 Pro, 30 runs per scenario.")
    out.append("")

    path = Path(args.out)
    path.write_text("\n".join(out) + "\n")
    print(f"wrote {path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())