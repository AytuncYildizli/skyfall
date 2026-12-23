#!/usr/bin/env python3
"""Draw docs/images/voice-pipeline.png: one spoken request on a time axis.

An illustration, not a measurement. The fixed times in it are the app's own:
the 500 ms lead-in (SpeechSegmenter), the 300 ms silence threshold, the 1 s
partials and the 700 ms join window (RealSession), 100 ms of quiet for a pause
(PauseDetector). Needs rsvg-convert.

    python3 scripts/make_voice_diagram.py
"""
from __future__ import annotations

import math
import random
import subprocess
from html import escape
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / "docs/images/voice-pipeline.png"
W, H = 1200, 850
LEFT, SCALE = 262, 240  # x of 0 s, pixels per second
START, STOP, CLOSED, END = 0.8, 2.5, 2.8, 3.7  # speech start/end, endpoint, axis end
PAUSE, DECODE = STOP + 0.1, 0.07  # the pause is noticed; one transcription
FINAL = CLOSED + DECODE
INK, MUTED = "#ffffff", "#aeb8e4"
CYAN, VIOLET, GREEN, AMBER = "#3fc1ff", "#b07cff", "#4fd68b", "#ffc15e"
FONT = "Helvetica Neue, Helvetica, Arial, sans-serif"
# (start, end, loudness) of each spoken word, in seconds.
WORDS = ((0.8, 1.16, 0.75, "Okay,"), (1.3, 1.6, 0.9, "open"),
         (1.64, 1.78, 0.5, "the"), (1.82, 2.5, 1.0, "calendar"))


def x(seconds: float) -> float:
    return LEFT + seconds * SCALE


def text(px: float, py: float, s: str, size: int = 15, fill: str = INK,
         weight: int = 400, anchor: str = "start") -> str:
    return (f'<text x="{px:.1f}" y="{py:.1f}" font-size="{size}" fill="{fill}" '
            f'font-weight="{weight}" text-anchor="{anchor}">{escape(s)}</text>')


def box(px: float, py: float, w: float, h: float, color: str, fill: float = 0.2, r: int = 9) -> str:
    return (f'<rect x="{px:.1f}" y="{py}" width="{w:.1f}" height="{h}" rx="{r}" fill="{color}" '
            f'fill-opacity="{fill}" stroke="{color}" stroke-opacity="0.75"/>')


def block(a: float, b: float, y: float, color: str, label: str) -> str:
    """A bar from a to b seconds with its label inside."""
    return box(x(a), y, x(b) - x(a), 36, color) + text(x(a) + 12, y + 23, label)


def lane(y: float, name: str, detail: str) -> str:
    return text(48, y + 15, name, 17, INK, 600) + text(48, y + 35, detail, 13, MUTED)


def waveform(mid: float) -> str:
    rng = random.Random(7)
    out = []
    t = 0.01
    while t < END:
        level = 0.035 + rng.random() * 0.03
        color = "#6573b5"
        for a, b, loud, _ in WORDS:
            if a <= t <= b:
                level = loud * math.sin(math.pi * (t - a + 0.03) / (b - a + 0.06)) ** 0.6
                level *= 0.55 + 0.45 * rng.random()
                color = "url(#wave)"
        h = max(3.0, level * 84)
        out.append(f'<rect x="{x(t):.1f}" y="{mid - h / 2:.1f}" width="3.4" height="{h:.1f}" '
                   f'rx="1.7" fill="{color}"/>')
        t += 0.0235
    return "".join(out)


def outcome(px: float, w: float, color: str, said: str, title: str, detail: str) -> str:
    return (box(px, 704, w, 92, color, 0.13, 12) + text(px + 16, 731, said, 15, color, 600)
            + text(px + 16, 756, title, 15, INK, 600) + text(px + 16, 777, detail, 13, MUTED))


def draw() -> str:
    p = [text(48, 66, "How Skyfall listens", 34, INK, 700),
         text(48, 96, "One spoken request, all of it on this Mac. The work starts before you finish talking.",
              17, MUTED)]

    # What the audio around the words is for.
    p.append(f'<rect x="{x(START - 0.5):.1f}" y="150" width="{0.5 * SCALE:.1f}" height="118" fill="{CYAN}" fill-opacity="0.13"/>')
    p.append(f'<rect x="{x(STOP):.1f}" y="150" width="{0.3 * SCALE:.1f}" height="118" fill="{AMBER}" fill-opacity="0.16"/>')
    p.append(text(x(START - 0.25), 142, "500 ms lead-in", 13, CYAN, 600, "middle"))
    p.append(text(x(STOP + 0.15), 142, "300 ms quiet", 13, AMBER, 600, "middle"))
    for a, b, _, word in WORDS:
        p.append(text(x((a + b) / 2), 142, word, 15, INK, 600, "middle"))
    for at, color in ((START, CYAN), (CLOSED, AMBER)):
        p.append(f'<line x1="{x(at):.1f}" x2="{x(at):.1f}" y1="150" y2="{590 if at == START else 326}" stroke="{color}" '
                 f'stroke-opacity="0.55" stroke-dasharray="3 5"/>')

    p.append(lane(188, "Microphone", "16 kHz, one channel"))
    p.append(waveform(209))

    p.append(lane(290, "Voice detection", "Silero VAD, 20 ms steps"))
    p.append(block(0, START - 0.03, 290, "#7482c4", "Quiet: nothing decoded"))
    p.append(block(START, CLOSED, 290, CYAN, "Speech, until 300 ms of quiet close it"))

    p.append(lane(366, "Head start", "before the sentence ends"))
    p.append(block(START, 1.93, 366, GREEN, "Read the screen, prepare Gemma"))
    p.append(block(PAUSE + DECODE, 3.28, 366, GREEN, "Plan the action"))

    p.append(lane(442, "Speech to text", "Parakeet TDT, on the CPU"))
    p.append(block(1.8, 1.8 + DECODE, 442, VIOLET, ""))
    p.append(block(PAUSE, PAUSE + DECODE, 442, VIOLET, ""))
    p.append(block(CLOSED, FINAL, 442, VIOLET, ""))
    p.append(text(x(1.8) - 12, 465, "“Okay, open the…”", 15, MUTED, 400, "end"))
    p.append(text(x(PAUSE) - 12, 465, "At the pause", 15, INK, 400, "end"))
    p.append(text(x(FINAL) + 12, 465, "Final text", 15))

    p.append(lane(518, "Clean-up", "fillers and your corrections"))
    p.append(block(FINAL, END, 518, GREEN, "Open the calendar"))
    p.append(text(x(FINAL) - 12, 541, "“Okay,” is dropped, the request stays", 15, MUTED, 400, "end"))

    # Time axis.
    p.append(f'<line x1="{x(0)}" x2="{x(END):.1f}" y1="590" y2="590" stroke="#5a68ab"/>')
    for s in range(4):
        p.append(f'<line x1="{x(s)}" x2="{x(s)}" y1="590" y2="596" stroke="#5a68ab"/>')
        p.append(text(x(s), 614, f"{s} s", 13, MUTED, 400, "middle"))

    p.append(text(48, 682, "Not every sentence is a request", 19, INK, 600))
    w, gap = 209, 15
    for i, item in enumerate((
        (GREEN, "“Open the calendar”", "Request", "Decided right away"),
        (CYAN, "“Show me…”", "Unfinished", "Waits 700 ms for the rest"),
        (VIOLET, "“Yes” / “No”", "Answer", "To the question on screen"),
        (AMBER, "“Stop”", "Stop", "Ends the running request"),
        ("#8a96cf", "“Um, okay”", "Filler", "Ignored"),
    )):
        p.append(outcome(48 + i * (w + gap), w, *item))

    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" font-family="{FONT}">'
            '<defs><linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">'
            '<stop offset="0" stop-color="#07122e"/><stop offset="0.6" stop-color="#151d58"/>'
            '<stop offset="1" stop-color="#2a0f52"/></linearGradient>'
            f'<linearGradient id="wave" gradientUnits="userSpaceOnUse" x1="{x(START)}" y1="0" x2="{x(STOP)}" y2="0">'
            f'<stop offset="0" stop-color="{CYAN}"/><stop offset="1" stop-color="{VIOLET}"/></linearGradient></defs>'
            f'<rect width="{W}" height="{H}" rx="24" fill="url(#bg)"/>' + "".join(p) + "</svg>")


if __name__ == "__main__":
    subprocess.run(["rsvg-convert", "-w", str(W * 2), "-o", str(OUT)], input=draw().encode(), check=True)
    print(OUT.name)
