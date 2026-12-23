#!/usr/bin/env python3
"""Draw docs/images/agents.png: a coding agent sends a reply through Skyfall.

An illustration with a made-up window. The tools, the ids and the way `look`
lists controls are the app's own (AgentRelay, WindowText), and so is what waits
for a click (AgentTask, AgentSteps). Needs rsvg-convert.

    python3 scripts/make_agents_diagram.py
"""
from __future__ import annotations

from html import escape

from make_click_diagram import AMBER, CYAN, GREEN, INK, MUTED, OUT, VIOLET, W, backdrop, badge, panel, render, svg, text
from make_overview_diagram import TIP, arrow

H = 916
CODE = "Menlo, Monaco, monospace"
# Left edge and width of the three columns.
AGENT, SKYFALL, YOU = (48, 316), (444, 392), (916, 236)
COLUMNS = (
    (AGENT, "The agent", "such as Claude Code"),
    (SKYFALL, "Skyfall", "on this Mac"),
    (YOU, "You", "with a real click"),
)
# color, call, its arguments, what Skyfall does, lines about it, your button, about the button
STEPS = (
    (CYAN, "look", "app: Mail", "Reads the window",
     ("[e12] text area “Message”", "[e14] button “Send”"), "", ()),
    (GREEN, "type", "id: e12, text: “See you Friday”", "First step in this app: asks you",
     ("Then types into that very field.", "If it is gone, the agent must look again."), "Allow",
     ("Mail, until the agent", "disconnects")),
    (AMBER, "click", "id: e14", "Sending is risky: asks every time",
     ("Then clicks that very button and says", "what is in front now."), "Confirm", ("This one step", "")),
)
RULES = (
    (GREEN, "You allow each app", "Before an agent’s first", "step in it."),
    (AMBER, "You confirm risky steps", "Send, delete, buy, give a", "permission. No spoken yes."),
    (VIOLET, "Second opinion", "Gemma checks other steps", "and can have you asked."),
    (CYAN, "Limits for each agent", "Reading only, certain apps,", "or until a set time."),
)


def code(px: float, py: float, s: str, size: int = 15, fill: str = INK, weight: int = 400) -> str:
    return (f'<text x="{px}" y="{py}" font-family="{CODE}" font-size="{size}" fill="{fill}" '
            f'font-weight="{weight}">{escape(s)}</text>')


def draw() -> str:
    p = [backdrop(W, H), TIP,
         text(48, 66, "How agents use your Mac", 34, INK, 700),
         text(48, 96, "An agent says what to do, step by step. Skyfall does it, and you keep the last word.", 17, MUTED)]
    for (px, _), name, detail in COLUMNS:
        p.append(text(px, 150, name, 19, INK, 600) + text(px, 172, detail, 14, MUTED))

    for i, (color, tool, given, title, lines, button, about) in enumerate(STEPS):
        y, h = 194 + i * 148, 124
        (ax, aw), (sx, sw), (yx, yw) = AGENT, SKYFALL, YOU
        p.append(panel(ax, y, aw, h, color) + badge(ax + 28, y + 32, i + 1, color))
        p.append(code(ax + 52, y + 38, tool, 18, color, 700) + code(ax + 16, y + 76, given, 13))
        p.append(panel(sx, y, sw, h, color) + text(sx + 16, y + 36, title, 17, INK, 600))
        for j, line in enumerate(lines):
            p.append(code(sx + 16, y + 70 + j * 24, line, 13, MUTED) if tool == "look"
                     else text(sx + 16, y + 70 + j * 24, line, 14, MUTED))
        # There and back.
        p.append(arrow(f"M{ax + aw} {y + 44}H{sx - 2}") + arrow(f"M{sx} {y + 86}H{ax + aw + 2}"))
        p.append(text((ax + aw + sx) / 2, y + 108, "list" if tool == "look" else "result", 13, MUTED, 400, "middle"))
        if button:
            p.append(panel(yx, y, yw, h, color) + arrow(f"M{sx + sw} {y + 44}H{yx - 2}") + arrow(f"M{yx} {y + 86}H{sx + sw + 2}"))
            p.append(f'<rect x="{yx + 16}" y="{y + 16}" width="100" height="34" rx="9" fill="{color}"/>')
            p.append(text(yx + 66, y + 39, button, 15, "#0b1538", 700, "middle"))
            p += [text(yx + 16, y + 78 + j * 21, line, 14, MUTED) for j, line in enumerate(about)]
        else:
            p.append(text(yx, y + 56, "Nothing to approve: once", 14, MUTED)
                     + text(yx, y + 77, "agents are on, they can read.", 14, MUTED))

    p.append(text(48, 694, "What keeps you in charge", 19, INK, 600))
    w, gap = 264, 16
    for i, (color, title, first, second) in enumerate(RULES):
        px = 48 + i * (w + gap)
        p.append(panel(px, 714, w, 98, color) + text(px + 16, 744, title, 15, color, 600))
        p.append(text(px + 16, 768, first, 14, MUTED) + text(px + 16, 789, second, 14, MUTED))
    for i, note in enumerate((
        "Off until you turn it on in Settings › Agents. Agents can’t act in terminals, System Settings or password apps, "
        "and can’t read password apps.",
        "What an agent reads goes wherever that agent sends it, which may be a hosted model. "
        "Example window; tools and rules as in the app.",
    )):
        p.append(text(48, 852 + i * 24, note, 13, MUTED))
    return svg(W, H, "".join(p))


if __name__ == "__main__":
    out = OUT.with_name("agents.png")
    render(draw(), W * 2, out)
    print(out.name)
