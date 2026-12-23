#!/usr/bin/env python3
"""Draw docs/images/click-cascade.png: four requests on one window, each found
in a different way.

The window is made up, but the results are not: `--fixture DIR` writes it as a
screenshot and an accessibility tree, and the four requests were run on those:

    python3 scripts/make_click_diagram.py --fixture DIR
    skyfall act --tasks-file DIR/tasks.txt --tree-file DIR/tree.txt \\
        --image DIR/window.png --front com.apple.mail --json

REQUESTS and UNSURE hold the results: the median of runs 3 to 12 on an Apple M4
Pro with the model loaded, without the time to read the screen (2026-12-23).
Needs rsvg-convert.
"""
from __future__ import annotations

import subprocess
import sys
from html import escape
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / "docs/images/click-cascade.png"
INK, MUTED = "#ffffff", "#aeb8e4"
CYAN, VIOLET, GREEN, AMBER = "#3fc1ff", "#b07cff", "#4fd68b", "#ffc15e"
FONT = "Helvetica Neue, Helvetica, Arial, sans-serif"
WW, WH = 1040, 720  # the mock window, in points

W, H = 1200, 880
WX, WY, SCALE = 48, 136, 0.5  # where the drawing puts it
# color, request, how the target was found, two lines about it, time, clicked point
REQUESTS = (
    (GREEN, "Click Archive", "Instant rule", "The words match exactly one label.",
     "No model runs.", "under 1 ms", (676, 40)),
    (CYAN, "Pass this message on to someone", "Gemma picks from the list", "Every element is scored; Forward gets over 0.99.",
     "The list is shuffled and scored again to be sure.", "0.29 s", (549, 40)),
    (VIOLET, "Press the Track parcel button", "Text on the screenshot", "Not in the list, but one line of text says it.",
     "Asks before it clicks.", "0.29 s", (635, 602)),
    (AMBER, "Click the picture of the truck", "Gemma looks at the screenshot", "Not in the list, not written anywhere.",
     "Gemma points at the place. Asks before it clicks.", "1.1 s", (597, 406)),
)
# request, what happened, Skyfall's reply
UNSURE = (
    ("Write back to the sender", "The shuffled list gave a lower score", "“Did you mean Reply?”"),
    ("Answer this email", "Reply scored 0.50, it takes 0.9", "“Can you say it another way?”"),
    ("Print this message", "No element fits", "“Nothing on this screen matches print.”"),
)
# role, label, x, y, w, h: all the app reports. The picture's contents are missing.
TREE = (
    ("AXMenuBarItem", "Mail", 0, 0, 1, 1),
    ("AXButton", "Get Mail", 250, 18, 120, 44),
    ("AXButton", "Reply", 382, 18, 96, 44),
    ("AXButton", "Forward", 490, 18, 118, 44),
    ("AXButton", "Archive", 620, 18, 112, 44),
    ("AXTextField", "Search", 770, 18, 246, 44),
    ("AXCell", "Inbox", 16, 96, 198, 46),
    ("AXCell", "Drafts", 16, 150, 198, 46),
    ("AXCell", "Sent", 16, 204, 198, 46),
    ("AXCell", "Junk", 16, 258, 198, 46),
    ("AXStaticText", "Your parcel is on its way", 264, 104, 500, 44),
    ("AXStaticText", "From: Northwind Post", 264, 150, 400, 30),
)


def text(px: float, py: float, s: str, size: float = 15, fill: str = INK,
         weight: int = 400, anchor: str = "start") -> str:
    return (f'<text x="{px:.1f}" y="{py:.1f}" font-size="{size}" fill="{fill}" '
            f'font-weight="{weight}" text-anchor="{anchor}">{escape(s)}</text>')


def rect(px: float, py: float, w: float, h: float, r: float, fill: str, extra: str = "") -> str:
    return f'<rect x="{px}" y="{py}" width="{w}" height="{h}" rx="{r}" fill="{fill}" {extra}/>'


def window() -> str:
    p = [rect(0, 0, WW, WH, 0, "#ffffff"), rect(0, 0, 230, WH, 0, "#e6e9f2"),
         rect(230, 0, WW - 230, 80, 0, "#f3f5fa")]
    for i, color in enumerate(("#ff5f57", "#febc2e", "#28c840")):
        p.append(f'<circle cx="{34 + i * 30}" cy="40" r="9" fill="{color}"/>')
    for role, label, px, py, w, h in TREE:
        if role == "AXButton":
            p.append(rect(px, py, w, h, 10, "#dfe4ef") + text(px + w / 2, py + 30, label, 22, "#2a3350", 500, "middle"))
        elif role == "AXTextField":
            p.append(rect(px, py, w, h, 10, "#ffffff", 'stroke="#cdd4e4"') + text(px + 16, py + 30, label, 22, "#8a93ab"))
        elif role == "AXCell":
            if label == "Inbox":
                p.append(rect(px, py, w, h, 10, "#c9d6f7"))
            p.append(text(px + 18, py + 31, label, 22, "#2a3350"))
    p.append(text(264, 138, "Your parcel is on its way", 32, "#1b2340", 700))
    p.append(text(264, 174, "From: Northwind Post", 21, "#69738f"))
    # The picture in the message.
    p.append(rect(264, 204, 742, 484, 18, "#dff0ff"))
    p.append('<circle cx="900" cy="288" r="36" fill="#ffd76a"/>')
    p.append(rect(264, 506, 742, 10, 0, "#8fa6c4"))
    p.append(rect(440, 320, 230, 150, 12, "#f0643c"))
    p.append('<path d="M682 372h74l50 52v46H682z" fill="#c94a26"/><path d="M700 388h48l32 36h-80z" fill="#e9f6ff"/>')
    for cx in (500, 610, 746):
        p.append(f'<circle cx="{cx}" cy="476" r="31" fill="#2b3350"/><circle cx="{cx}" cy="476" r="13" fill="#c8d0e0"/>')
    p.append(rect(520, 562, 230, 72, 14, "#2563eb") + text(635, 607, "Track parcel", 26, "#ffffff", 700, "middle"))
    return "".join(p)


def panel(px: float, py: float, w: float, h: float, color: str, fill: float = 0.13) -> str:
    return rect(px, py, w, h, 12, color, f'fill-opacity="{fill}" stroke="{color}" stroke-opacity="0.75"')


def badge(cx: float, cy: float, number: int, color: str) -> str:
    return (f'<circle cx="{cx}" cy="{cy}" r="13" fill="{color}" stroke="#0b1538" stroke-width="2.5"/>'
            + text(cx, cy + 5, str(number), 15, "#0b1538", 700, "middle"))


def backdrop(w: int, h: int) -> str:
    """The dark blue card behind every drawing in the README."""
    return ('<defs><linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">'
            '<stop offset="0" stop-color="#07122e"/><stop offset="0.6" stop-color="#151d58"/>'
            '<stop offset="1" stop-color="#2a0f52"/></linearGradient></defs>' + rect(0, 0, w, h, 24, "url(#bg)"))


def draw() -> str:
    p = [backdrop(W, H),
         f'<defs><clipPath id="window"><rect width="{WW}" height="{WH}" rx="22"/></clipPath></defs>',
         text(48, 66, "How Skyfall finds what to click", 34, INK, 700),
         text(48, 96, "One window, four requests. The quickest way that works is used, all of it on this Mac.", 17, MUTED),
         f'<g transform="translate({WX} {WY}) scale({SCALE})" clip-path="url(#window)">{window()}</g>']

    # Beside the clicked point, so that the badge leaves the label readable.
    offsets = ((0, -20), (0, -20), (-76, 0), (0, 0))
    for i, (color, *_, (cx, cy)) in enumerate(REQUESTS):
        dx, dy = offsets[i]
        p.append(badge(WX + cx * SCALE + dx, WY + cy * SCALE + dy, i + 1, color))

    # What the app tells about its window.
    p.append(panel(48, 512, 520, 124, "#7482c4", 0.16))
    p.append(text(66, 540, "The list the app gives Skyfall", 15, INK, 600))
    p.append(text(550, 540, "accessibility tree", 13, MUTED, 400, "end"))
    chip_x = 66.0
    for label in ("Get Mail", "Reply", "Forward", "Archive", "Search", "Inbox"):
        w = 24 + len(label) * 7.4
        color = {"Archive": GREEN, "Forward": CYAN}.get(label, "#8a96cf")
        p.append(rect(round(chip_x, 1), 554, round(w, 1), 28, 8, color, f'fill-opacity="0.22" stroke="{color}" stroke-opacity="0.75"'))
        p.append(text(chip_x + w / 2, 573, label, 14, INK, 400, "middle"))
        chip_x += w + 8
    p.append(text(chip_x + 2, 573, "…", 14, MUTED))
    p.append(text(66, 614, "Missing: what is inside the picture, such as the button and the truck.", 14, MUTED))

    for i, (color, said, title, first, second, took, _) in enumerate(REQUESTS):
        top = 136 + i * 127
        p.append(panel(592, top, 560, 119, color))
        p.append(badge(620, top + 27, i + 1, color))
        p.append(text(644, top + 33, f"“{said}”", 17, color, 600))
        p.append(text(1134, top + 33, took, 17, INK, 600, "end"))
        p.append(text(644, top + 59, title, 16, INK, 600))
        p.append(text(644, top + 82, first, 14, MUTED) + text(644, top + 102, second, 14, MUTED))

    p.append(text(48, 692, "When it isn’t sure, it doesn’t click", 19, INK, 600))
    w, gap = 357.3, 16
    for i, (said, why, reply) in enumerate(UNSURE):
        px = 48 + i * (w + gap)
        p.append(panel(px, 712, w, 92, "#8a96cf"))
        p.append(text(px + 16, 739, f"“{said}”", 15, "#b9c3f2", 600))
        p.append(text(px + 16, 763, why, 14, MUTED) + text(px + 16, 786, reply, 15, INK, 600))
    p.append(text(48, 842, "Made-up window, real results. Times: Apple M4 Pro, model loaded, screen already read.", 13, MUTED))
    return svg(W, H, "".join(p))


def svg(w: int, h: int, body: str) -> str:
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" font-family="{FONT}">{body}</svg>'


def render(source: str, width: int, out: Path) -> None:
    subprocess.run(["rsvg-convert", "-w", str(width), "-o", str(out)], input=source.encode(), check=True)


def fixture(folder: Path) -> None:
    folder.mkdir(parents=True, exist_ok=True)
    render(svg(WW, WH, window()), WW, folder / "window.png")
    (folder / "tree.txt").write_text("".join("|".join(map(str, e)) + "\n" for e in TREE))
    (folder / "tasks.txt").write_text("".join(f"{r[0 if r in UNSURE else 1]}\n" for r in REQUESTS + UNSURE))


if __name__ == "__main__":
    if sys.argv[1:2] == ["--fixture"]:
        fixture(Path(sys.argv[2]))
    else:
        render(draw(), W * 2, OUT)
        print(OUT.name)
