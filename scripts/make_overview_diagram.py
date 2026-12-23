#!/usr/bin/env python3
"""Draw docs/images/how-it-works.png: the loop from a request to an action.

The top row decides on one action, the bottom row carries it out and leads back
to reading the screen. An illustration without measurements. Needs rsvg-convert.

    python3 scripts/make_overview_diagram.py
"""
from __future__ import annotations

from make_click_diagram import (AMBER, CYAN, GREEN, INK, MUTED, OUT, VIOLET,
                                backdrop, badge, panel, render, svg, text)

W, H = 1200, 982
SLATE, LINE = "#8a96cf", "#7f8dd0"
TIP = ('<defs><marker id="tip" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="6" markerHeight="6" '
       f'orient="auto"><path d="M0 0L10 5L0 10z" fill="{LINE}"/></marker></defs>')
# color, title, two lines about it, where it runs, what leads to the next step
STEPS = (
    (GREEN, "Instant rules", "Shortcuts, menu commands, app names and",
     "labels that match your words exactly.", "no model", "no match"),
    (CYAN, "Gemma decides what kind of step", "Click, press, type, scroll or open?",
     "A question gets an answer instead.", "Neural Engine", "a click"),
    (VIOLET, "Gemma picks the element", "Scores the elements on the screen, then checks",
     "its choice with the list shuffled.", "Neural Engine", "not in the list"),
    (AMBER, "Look at a screenshot", "Reads its text first. If that doesn’t settle it,",
     "Gemma points at the place.", "Vision on the GPU", ""),
)
# From right to left, the way the loop runs.
ACTING = (
    (GREEN, "May it act here?", ("Skyfall asks for each app:", "Allow Once, Always Allow", "or Just Show Me.")),
    (AMBER, "Check again", ("Is the target still there?", "Deleting or sending waits", "for your yes.")),
    (CYAN, "Act", ("Click, type, press,", "scroll or open.", "⇧⌘Esc stops it.")),
    (VIOLET, "Let it settle", ("Waits until the screen", "stops changing, then", "looks at it again.")),
)
EXAMPLES = ("Click “Archive”", "Press ⌘R", "Type “hello”", "Scroll down", "Open Safari")
ENDINGS = (
    (GREEN, "Done", "Nothing is left to do"),
    (CYAN, "Shown", "You chose Just Show Me"),
    (VIOLET, "Replied", "An answer, or a question to you"),
    (AMBER, "Stopped", "By you, or with the reason"),
)


def arrow(path: str, color: str = LINE) -> str:
    return (f'<path d="{path}" fill="none" stroke="{color}" stroke-width="2" '
            'stroke-linejoin="round" marker-end="url(#tip)"/>')


def draw() -> str:
    p = [backdrop(W, H), TIP,
         text(48, 66, "How Skyfall works", 34, INK, 700),
         text(48, 96, "One action at a time, then another look at the screen. All of it runs on this Mac.", 17, MUTED)]

    # Left: what goes in.
    p.append(panel(48, 136, 244, 104, CYAN))
    p.append(text(64, 166, "Your request", 17, INK, 600) + text(64, 191, "“Archive this email”", 15, CYAN, 600))
    p.append(text(64, 219, "Typed or spoken", 14, MUTED))
    p.append(arrow("M170 240V284"))
    p.append(panel(48, 286, 244, 128, SLATE, 0.16))
    p.append(text(64, 316, "Read the screen", 17, INK, 600))
    for i, line in enumerate(("The buttons, fields and labels", "the app reports to macOS:", "its accessibility tree.")):
        p.append(text(64, 341 + i * 21, line, 14, MUTED))

    # Middle: the quickest way that works. Right: what comes out.
    top, step, height = 136, 122, 92
    p.append(arrow(f"M292 350H316Q326 350 326 340V{top + 56}Q326 {top + 46} 336 {top + 46}H350"))
    for i, (color, title, first, second, where, onward) in enumerate(STEPS):
        y = top + i * step
        p.append(panel(352, y, 520, height, color) + badge(380, y + 27, i + 1, color))
        p.append(text(404, y + 33, title, 17, INK, 600) + text(856, y + 32, where, 13, color, 600, "end"))
        p.append(text(404, y + 57, first, 14, MUTED) + text(404, y + 77, second, 14, MUTED))
        if onward:
            p.append(arrow(f"M380 {y + height}V{y + step - 2}") + text(394, y + height + 20, onward, 13, MUTED))
        p.append(arrow(f"M872 {y + 46}H928"))
    bottom = top + 3 * step + height
    p.append(panel(930, top, 222, bottom - top, GREEN))
    p.append(text(946, 166, "One proposed action", 17, INK, 600))
    p.append(text(946, 191, "For example:", 14, MUTED))
    for i, example in enumerate(EXAMPLES):
        color = GREEN if i == 0 else SLATE
        p.append(panel(946, 208 + i * 50, 190, 38, color, 0.22) + text(962, 232 + i * 50, example, 15))
    for i, line in enumerate(("Never several at once:", "the next one is planned", "from the new screen.")):
        p.append(text(946, 496 + i * 21, line, 14, MUTED))

    # Bottom row, right to left, and back up to the screen.
    row, w, gap = 656, 258, 24
    p.append(arrow(f"M1041 {bottom}V{row - 2}"))
    for i, (color, title, lines) in enumerate(ACTING):
        px = 1152 - w - i * (w + gap)
        p.append(panel(px, row, w, 124, color) + badge(px + 28, row + 27, i + 5, color))
        p.append(text(px + 52, row + 33, title, 17, INK, 600))
        p += [text(px + 52, row + 58 + j * 21, line, 14, MUTED) for j, line in enumerate(lines)]
        if i < len(ACTING) - 1:
            p.append(arrow(f"M{px} {row + 62}H{px - gap + 2}"))
    p.append(arrow(f"M170 {row}V416"))
    p.append(text(186, 530, "Something left", 14, INK, 600) + text(186, 550, "to do: again", 14, MUTED))

    p.append(text(48, 836, "Every request ends in one of four ways", 19, INK, 600))
    w, gap = 264, 16
    for i, (color, title, detail) in enumerate(ENDINGS):
        px = 48 + i * (w + gap)
        p.append(panel(px, 856, w, 72, color))
        p.append(text(px + 16, 885, title, 15, color, 600) + text(px + 16, 909, detail, 14, MUTED))
    return svg(W, H, "".join(p))


if __name__ == "__main__":
    out = OUT.with_name("how-it-works.png")
    render(draw(), W * 2, out)
    print(out.name)
