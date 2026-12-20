#!/usr/bin/env bash
# Regenerate bench/natural/wavs/ from bench/natural/manifest.json (round 11,
# the natural command set).
#
#   scripts/make_natural_wavs.sh [output-dir]
#
# Every entry is rendered twice (clean and pink noise) with `say`(1) at the
# entry's voice and rate - no network, no audio leaves the Mac. The recipe
# matches scripts/make_filler_wavs.sh at 24 kHz: 0.5 s of leading silence,
# the utterance, 1.5 s of tail, with the noise bed added over everything at
# ~1480 RMS int16 (pink is one-pole-filtered white noise).
#
# File names follow the manifest loader: "<id>--<voice>--r<rate>--<noise>.wav",
# e.g. "c1-1--samantha--r150--clean.wav".
#
# Regenerated wavs are not bit-identical to a previous render (the bed mixes
# with the same recipe but a different RNG seed per noise); the manifest keeps
# the commands, voices, rates, splits and the grading fields.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
out="${1:-$root/bench/natural/wavs}"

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

entries = json.loads((root / "bench/natural/manifest.json").read_text())["entries"]

BED_RMS = 1480.0
SR = 24000
LEAD = 12000  # 0.5 s at 24 kHz
TAIL = 36000  # 1.5 s at 24 kHz
NOISES = ["clean", "pink"]


def say_text(text: str, voice: str, rate: float) -> array.array:
    with tempfile.TemporaryDirectory() as tmp:
        aiff = Path(tmp) / "s.aiff"
        cmd = ["say", "-v", voice, "-o", str(aiff)]
        if rate > 0:
            cmd += ["-r", str(rate)]
        cmd.append(text)
        subprocess.run(cmd, check=True, capture_output=True)
        wav = Path(tmp) / "s.wav"
        subprocess.run(
            ["afconvert", "-f", "WAVE", "-d", "LEI16@24000", "-c", "1",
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


def rate_text(rate: float) -> str:
    return str(int(rate)) if rate == int(rate) else str(rate)


for i, e in enumerate(entries):
    rate = float(e.get("rate", 0))
    for ni, noise in enumerate(NOISES):
        dest = outdir / f"{e['id']}--{e['voice'].lower()}--r{rate_text(rate)}--{noise}.wav"
        if dest.exists():
            continue
        samples = [0.0] * LEAD
        samples += [float(v) for v in say_text(e["command"], e["voice"], rate)]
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
echo "wrote $(ls "$out" | grep -c -- '--r') natural wavs to $out"