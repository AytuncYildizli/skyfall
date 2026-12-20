#!/usr/bin/env bash
# Regenerate bench/voice/wavs/ filler fixtures from
# bench/voice/filler-manifest.json (round 10b item 1, the filler gate).
#
#   scripts/make_filler_wavs.sh [output-dir]
#
# Every entry is rendered twice (clean and pink noise) with `say`(1) - no
# network, no audio leaves the Mac. A multi-part entry speaks each part back
# to back with `pause_after_ms` of silence between, so the 300 ms VAD
# threshold closes a segment at every pause and the gate's fragment path runs
# end to end. The noise beds and levels match scripts/make_voice_wavs.sh:
# the bed covers the whole file (leading silence included) at ~1480 RMS
# int16, pink is one-pole-filtered white noise.
#
# Recipe per entry x noise:
#   say -v Samantha <part> for every part
#   afconvert to 16 kHz mono int16
#   8080 samples of leading silence, the parts with their pauses between,
#   4800 samples of tail, with the noise bed added over everything.
#
# Regenerated wavs are not bit-identical to a previous render (the generator
# mixes the bed with the same recipe but a different RNG seed per noise);
# filler-manifest.json keeps the parts, pauses and expected requests.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
out="${1:-$root/bench/voice/wavs}"

python3 - "$root" "$out" <<'EOF'
import array
import json
import math
import random
import subprocess
import sys
import tempfile
import wave
from pathlib import Path

root, outdir = Path(sys.argv[1]), Path(sys.argv[2])
outdir.mkdir(parents=True, exist_ok=True)

manifest = (root / "bench/voice/filler-manifest.json").read_text()
entries = json.loads(manifest)["entries"]

BED_RMS = 1480.0
SR = 16000
LEAD = 8080
TAIL = 4800
NOISES = ["clean", "pink"]


def say_text(text: str, voice: str) -> array.array:
    with tempfile.TemporaryDirectory() as tmp:
        aiff = Path(tmp) / "s.aiff"
        subprocess.run(["say", "-v", voice, "-o", str(aiff), text],
                       check=True, capture_output=True)
        wav = Path(tmp) / "s.wav"
        subprocess.run(
            ["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1",
             str(aiff), str(wav)],
            check=True, capture_output=True)
        w = wave.open(str(wav))
        a = array.array("h")
        a.frombytes(w.readframes(w.getnframes()))
        return a


def pink_noise(n: int, seed: int) -> list[float]:
    rng = random.Random(seed)
    x = 0.0
    out = []
    for _ in range(n):
        w = rng.uniform(-1.0, 1.0)
        x = 0.97 * x + 0.03 * w  # one-pole low-pass: white -> pink-ish
        out.append(x)
    return out


def scale_rms(values: list[float], target: float) -> list[float]:
    rms = math.sqrt(sum(v * v for v in values) / len(values))
    if rms == 0:
        return values
    k = target / rms
    return [v * k for v in values]


for i, e in enumerate(entries):
    for ni, noise in enumerate(NOISES):
        dest = outdir / f"{e['id']}-{e['voice'].lower()}-r0-{noise}.wav"
        if dest.exists():
            continue
        samples = [0.0] * LEAD
        for pi, part in enumerate(e["parts"]):
            speech = say_text(part["text"], e["voice"])
            samples += [float(v) for v in speech]
            if pi < len(e["parts"]) - 1 or part["pause_after_ms"] > 0:
                samples += [0.0] * int(part["pause_after_ms"] / 1000.0 * SR)
        samples += [0.0] * TAIL

        if noise == "pink":
            bed = scale_rms(pink_noise(len(samples), seed=i * 10 + ni), BED_RMS)
            samples = [s + b for s, b in zip(samples, bed)]

        pcm = array.array("h")
        for s in samples:
            v = int(round(max(-32768.0, min(32767.0, s))))
            pcm.append(v)
        with wave.open(str(dest), "wb") as w:
            w.setnchannels(1)
            w.setsampwidth(2)
            w.setframerate(SR)
            w.writeframes(pcm.tobytes())
        print(f"{dest.name} ({len(samples)} samples)")
EOF
echo "wrote $(ls "$out" | grep -c '^filler-') filler wavs to $out"