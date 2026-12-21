#!/usr/bin/env python3
"""Draw docs/images/speed-comparison.png from the speed JSONs.

Median time from request to first action, Skyfall against the baseline (a
leading open-source cloud agent; its JSON stays in a gitignored directory).
Every plotted number is computed from the files. Needs rsvg-convert.

    python3 scripts/make_speed_chart.py
"""
from __future__ import annotations

import argparse
import subprocess
from html import escape
from pathlib import Path

from bench_compare import ROOT, load, pct

ROWS = (
    ("search", "Search"),
    ("click", "Click something on screen"),
    ("find", "Open the find bar"),
    ("scroll", "Scroll down"),
)
W, H = 1200, 826
LEFT, RIGHT, TOP = 350, 1090, 212
ROW, BAR = 100, 24
INK, MUTED, GRID, AXIS = "#191919", "#666666", "#e7e7e7", "#c2c2c2"
OURS, THEIRS = "#257de0", "#f47230"
FONT = "Helvetica Neue, Helvetica, Arial, sans-serif"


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


def text(x: float, y: float, s: str, size: int, fill: str = INK,
         weight: int = 400, anchor: str = "start") -> str:
    return (f'<text x="{x:.1f}" y="{y:.1f}" font-size="{size}" fill="{fill}" '
            f'font-weight="{weight}" text-anchor="{anchor}">{escape(s)}</text>')


def bar(y: float, width: float, fill: str) -> str:
    """Square at the baseline, 4px rounded at the data end."""
    width = max(width, 2)
    r = min(4, width / 2)
    return (f'<path fill="{fill}" d="M{LEFT},{y} h{width - r:.1f} q{r},0 {r},{r} '
            f'v{BAR - 2 * r} q0,{r} -{r},{r} h-{width - r:.1f} z"/>')


def draw(ours: dict, theirs: dict) -> str:
    pairs = [(label, median(ours, k), median(theirs, k)) for k, label in ROWS]
    top = max(max(a, b) for _, a, b in pairs)
    step = 500
    limit = step * (int(top // step) + 1)
    scale = (RIGHT - LEFT) / limit
    bottom = TOP + ROW * len(pairs)

    out = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" '
        f'viewBox="0 0 {W} {H}" font-family="{FONT}">',
        f'<rect width="{W}" height="{H}" fill="#ffffff"/>',
        text(48, 66, "Time to first action", 34, weight=700),
        text(48, 100, "Median time from request to first action. Shorter is faster.", 19, MUTED),
        f'<rect x="48" y="132" width="16" height="16" rx="3" fill="{OURS}"/>',
        text(74, 146, "Skyfall (on-device)", 18),
        f'<rect x="268" y="132" width="16" height="16" rx="3" fill="{THEIRS}"/>',
        text(294, 146, "Leading open-source agent (cloud models)", 18),
    ]
    for tick in range(0, limit + 1, step):
        x = LEFT + tick * scale
        out.append(f'<line x1="{x:.1f}" x2="{x:.1f}" y1="{TOP - 12}" y2="{bottom}" '
                   f'stroke="{GRID if tick else AXIS}"/>')
        out.append(text(x, bottom + 26, f"{tick:,}" + (" ms" if tick == limit else ""),
                        16, MUTED, anchor="middle"))
    for i, (label, a, b) in enumerate(pairs):
        y = TOP + i * ROW + (ROW - 2 * BAR - 2) / 2
        out.append(text(LEFT - 20, y + BAR + 7, label, 20, weight=500, anchor="end"))
        for yy, value, fill in ((y, a, OURS), (y + BAR + 2, b, THEIRS)):
            out.append(bar(yy, value * scale, fill))
            out.append(text(LEFT + max(value * scale, 2) + 10, yy + 18, ms(value), 18))

    ours_answer = median(ours, "answer") / 1000
    theirs_answer = median(theirs, "answer", "answer_ms") / 1000
    runs = len(ours["results"]["search"]), len(theirs["results"]["search"])
    notes = (
        f"Skyfall: real local model, preview mode, {runs[0]} runs on {chip(ours)}, {ours['date']}; timed from the parsed screen. "
        "No speech-to-text on either side.",
        f"Cloud agent: its own published benchmark, {runs[1]} runs on {chip(theirs)}; simulated app, "
        "with model and safety-check delays set to its measured medians.",
        "Search: Skyfall opens the web results page by rule, without the model; the cloud agent types into a search field.",
        f"Not charted: written answers. The cloud agent shows its first text after {theirs_answer:.1f} s; "
        f"Skyfall's full answer takes {ours_answer:.1f} s.",
    )
    for i, note in enumerate(notes):
        out.append(text(48, bottom + 78 + i * 26, note, 15, MUTED))
    out.append("</svg>")
    return "\n".join(out)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--speed", type=Path, default=ROOT / "bench/results/speed.json")
    ap.add_argument("--baseline", type=Path,
                    default=ROOT / "build/baseline/speed-release-measured-model.json")
    ap.add_argument("--out", type=Path, default=ROOT / "docs/images/speed-comparison.png")
    args = ap.parse_args()
    svg = draw(load(args.speed), load(args.baseline))
    subprocess.run(["rsvg-convert", "--zoom", "2", "-o", str(args.out)],
                   input=svg.encode(), check=True)
    print(f"wrote {args.out}")


if __name__ == "__main__":
    main()
