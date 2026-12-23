#!/usr/bin/env python3
"""Draw docs/images/speed-comparison.png from the speed JSONs.

Median time from request to first action, Skyfall against the baseline (a
leading open-source cloud agent; its JSON stays in a gitignored directory).
Every plotted number is computed from the files. Needs rsvg-convert.

    python3 scripts/make_speed_chart.py
"""
from __future__ import annotations

import argparse
from pathlib import Path

from bench_compare import ROOT, load, pct
from make_click_diagram import INK, MUTED, backdrop, panel, render, svg, text

ROWS = (
    ("search", "Search"),
    ("click", "Click something on screen"),
    ("find", "Open the find bar"),
    ("scroll", "Scroll down"),
)
W, H = 1200, 904
LEFT, RIGHT, TOP = 300, 1090, 180
ROW, BAR = 84, 24
GRID, AXIS = "#2c3772", "#5a68ab"
# Darker than the cyan and amber of the other drawings: large areas glare.
OURS, THEIRS = "#2a9be0", "#d98a1f"


def median(data: dict, scenario: str, key: str = "action_ms") -> float:
    runs = data["results"][scenario]
    xs = [r[key] for r in runs if r.get(key) is not None]
    if not xs or len(xs) != len(runs) or not all(r["ok"] for r in runs):
        raise SystemExit(f"{scenario}: incomplete or failed runs, not drawing")
    return pct(xs, 0.5)


def ms(value: float) -> str:
    return "under 1 ms" if value < 1 else f"{value:,.0f} ms"


def chip(data: dict) -> str:
    return data["machine"].split(",")[0]


def bar(y: float, width: float, fill: str) -> str:
    """Square at the baseline, 4px rounded at the data end."""
    width = max(width, 2)
    r = min(4, width / 2)
    return (f'<path fill="{fill}" d="M{LEFT},{y} h{width - r:.1f} q{r},0 {r},{r} '
            f'v{BAR - 2 * r} q0,{r} -{r},{r} h-{width - r:.1f} z"/>')


def draw(ours: dict, theirs: dict, everyday: dict) -> str:
    pairs = [(label, median(ours, k), median(theirs, k)) for k, label in ROWS]
    top = max(max(a, b) for _, a, b in pairs)
    step = 500
    limit = step * (int(top // step) + 1)
    scale = (RIGHT - LEFT) / limit
    bottom = TOP + ROW * len(pairs)

    out = [
        backdrop(W, H),
        text(48, 66, "How fast Skyfall acts", 34, INK, 700),
        text(48, 96, "Median time from request to first action. Shorter is faster.", 17, MUTED),
        f'<rect x="48" y="126" width="14" height="14" rx="4" fill="{OURS}"/>',
        text(72, 138, "Skyfall, on this Mac", 15),
        f'<rect x="240" y="126" width="14" height="14" rx="4" fill="{THEIRS}"/>',
        text(264, 138, "Leading open-source agent, cloud models", 15),
    ]
    for tick in range(0, limit + 1, step):
        x = LEFT + tick * scale
        out.append(f'<line x1="{x:.1f}" x2="{x:.1f}" y1="{TOP - 8}" y2="{bottom}" '
                   f'stroke="{GRID if tick else AXIS}"/>')
        out.append(text(x, bottom + 24, f"{tick:,}" + (" ms" if tick == limit else ""),
                        13, MUTED, anchor="middle"))
    for i, (label, a, b) in enumerate(pairs):
        y = TOP + i * ROW + (ROW - 2 * BAR - 2) / 2
        out.append(text(48, y + BAR + 7, label, 17, weight=600))
        for yy, value, fill in ((y, a, OURS), (y + BAR + 2, b, THEIRS)):
            out.append(bar(yy, value * scale, fill))
            out.append(text(LEFT + max(value * scale, 2) + 10, yy + 17, ms(value), 15))

    first = [r["first_request_ms"] for r in ours["results"]["first_request"]]
    ours_answer = median(ours, "answer") / 1000
    theirs_answer = median(theirs, "answer", "answer_ms") / 1000
    outcomes = [case["outcome"] for case in everyday["results"]]
    right = sum(o.startswith("CORRECT") for o in outcomes)
    unmeasured = outcomes.count("NOT_MEASURABLE_IN_PREVIEW")
    if right + unmeasured != len(outcomes):
        raise SystemExit("everyday: some first actions are wrong, reword the card")
    out.append(text(48, 606, "More from the same benchmarks", 19, INK, 600))
    w, gap = 357.3, 16
    for i, (value, title, *lines) in enumerate((
        (f"{pct(first, 0.5):.0f} ms", "First search after launch",
         f"Median of {len(first)} fresh starts.", "A rule answers it, so no model is loaded."),
        (f"{ours_answer:.1f} s", "A full written answer",
         "Not the same clock: the cloud agent’s time is", f"to its first text, {theirs_answer:.1f} s."),
        (f"{right} of {len(outcomes)}", "Everyday requests start right",
         "The first action is the correct one.", f"Not measurable in preview mode: {unmeasured}."),
    )):
        px = 48 + i * (w + gap)
        out.append(panel(px, 626, w, 132, "#8a96cf"))
        out.append(text(px + 16, 664, value, 28, INK, 700) + text(px + 16, 692, title, 15, INK, 600))
        out += [text(px + 16, 716 + j * 20, line, 14, MUTED) for j, line in enumerate(lines)]

    runs = len(ours["results"]["search"]), len(theirs["results"]["search"])
    for i, note in enumerate((
        f"Skyfall: real local model, preview mode, {runs[0]} runs on {chip(ours)}, {ours['date']}; timed from the parsed screen. "
        "No speech-to-text on either side.",
        f"Cloud agent: its own published benchmark, {runs[1]} runs on {chip(theirs)}; simulated app, "
        "with model and safety-check delays set to its measured medians.",
        "Search: Skyfall opens the web results page by rule, without the model; the cloud agent types into a search field.",
    )):
        out.append(text(48, 798 + i * 24, note, 13, MUTED))
    return svg(W, H, "".join(out))


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--speed", type=Path, default=ROOT / "bench/results/speed.json")
    ap.add_argument("--everyday", type=Path, default=ROOT / "bench/results/everyday.json")
    ap.add_argument("--baseline", type=Path,
                    default=ROOT / "build/baseline/speed-release-measured-model.json")
    ap.add_argument("--out", type=Path, default=ROOT / "docs/images/speed-comparison.png")
    args = ap.parse_args()
    render(draw(load(args.speed), load(args.baseline), load(args.everyday)), W * 2, args.out)
    print(f"wrote {args.out}")


if __name__ == "__main__":
    main()
