#!/usr/bin/env bash
# Regenerate bench/voice/wavs/ from bench/voice/commands.txt and
# bench/voice/manifest.json.
#
#   scripts/make_voice_wavs.sh [output-dir]
#
# The 540 fixtures are 30 commands x 3 voices x 2 speech rates x 3 noise
# beds, rendered locally with `say`(1) - no network, no audio leaves the
# Mac. The wavs are gitignored (50 MB of speech); this script recreates them
# for a voice benchmark run. The noise beds and levels below are measured
# back from the committed fixtures: the bed covers the whole file (leading
# silence included) at ~1480 RMS int16, pink is one-pole-filtered white
# noise, hum is a ~167 Hz sine (the mains-hum bed in the fixtures).
#
# Recipe per manifest entry:
#   say -v <voice> [-r 220 when rate == 20, else the voice default]
#   afconvert to 16 kHz mono int16
#   8080 samples of leading silence (the manifest's speech_start_sample)
#   the rendered speech, then silence to total_samples - speech_end_sample
#   tail, with the noise bed added over everything.
#
# Regenerated wavs will not be bit-identical to the round-6 originals (the
# generator mixed them with the same recipe but not the same RNG seed);
# manifest.json keeps the committed fixtures' speech sample offsets.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
out="${1:-$root/bench/voice/wavs}"

python3 - "$root" "$out" <<'EOF'
import array
import math
import random
import subprocess
import sys
import tempfile
import wave
from pathlib import Path

root, outdir = Path(sys.argv[1]), Path(sys.argv[2])
outdir.mkdir(parents=True, exist_ok=True)

manifest = (root / "bench/voice/manifest.json").read_text()
import json
entries = json.loads(manifest)["entries"]

BED_RMS = 1480.0
HUM_HZ = 167.0
SR = 16000


def say_text(text: str, voice: str, rate: float) -> array.array:
    with tempfile.TemporaryDirectory() as tmp:
        aiff = Path(tmp) / "s.aiff"
        cmd = ["say", "-v", voice, "-o", str(aiff)]
        if rate == 20:
            cmd += ["-r", "220"]
        cmd += [text]
        subprocess.run(cmd, check=True, capture_output=True)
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
    dest = outdir / e["file"]
    if dest.exists():
        continue
    speech = say_text(e["command"], e["voice"], e["rate"])
    lead = e["speech_start_sample"]
    tail = e["total_samples"] - e["speech_end_sample"]
    total = lead + len(speech) + tail
    samples = [0.0] * lead + [float(v) for v in speech] + [0.0] * tail

    if e["noise"] == "pink":
        bed = scale_rms(pink_noise(total, seed=i), BED_RMS)
    elif e["noise"] == "hum":
        bed = [BED_RMS * math.sqrt(2) * math.sin(2 * math.pi * HUM_HZ * n / SR)
               for n in range(total)]
    else:
        bed = None
    if bed is not None:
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
    print(f"{e['file']} ({total} samples)")
EOF
echo "wrote $(ls "$out" | wc -l | tr -d ' ') wavs to $out"