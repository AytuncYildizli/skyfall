# RESULTS — round 6 voice spike

Machine arm64, macOS 27.2.1 · 2026-12-20 · sherpa-onnx v2.0.4 (prebuilt osx-arm64 shared), Silero VAD v5, Apple SpeechAnalyzer/SpeechTranscriber (system). Assets and checksums: `ASSETS.md`; raw JSON: `results-*.json`, per-file JSONL: `results-*.jsonl`.

## Candidates

| candidate | model size | load ms | peak RSS MiB | peak footprint MiB | idle CPU % | busy CPU % |
|---|---:|---:|---:|---:|---:|---:|
| apple-vad | — | 43 | 62 | 37 | 1.6 | 2.2 |
| apple | — | 50 | 26 | 11 | 1.4 | 1.6 |
| sherpa-moonshine | 119 MB | 316 | 246 | 224 | 3.3 | 23.2 |
| sherpa-parakeet | 640 MB | 739 | 1128 | 1115 | 3.3 | 25.0 |
| sherpa-whisper | 432 MB | 264 | 616 | 594 | 3.4 | 34.4 |

## apple-vad

Model size — · load 43 ms

### Latency (paced) — peak RSS 62 MiB · footprint 37 MiB · idle CPU 1.6% · busy CPU 2.2%

**clean** (30 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 1380 ms | 1758 ms |
| endpoint vad_200 (n=0) | — ms | — ms |
| endpoint vad_300 (n=30) | 396 ms | 407 ms |
| endpoint vad_500 (n=0) | — ms | — ms |
| final transcript | 1747 ms | 1770 ms |

WER mean 0.029 · exact 93.3% · intent agreements 26/27 · stop detected 3/3 · speculative lead median -640 ms (p90 -459)

**pink noise (10 dB SNR)** (30 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 1459 ms | 1840 ms |
| endpoint vad_200 (n=0) | — ms | — ms |
| endpoint vad_300 (n=29) | 437 ms | 487 ms |
| endpoint vad_500 (n=0) | — ms | — ms |
| final transcript | 1474 ms | 1750 ms |

WER mean 0.111 · exact 80.0% · intent agreements 26/27 · stop detected 3/3 · speculative lead median -753 ms (p90 -563)

### Accuracy (unpaced, all fixtures) — peak RSS 62 MiB · footprint 29 MiB · busy CPU 28.8%

**all** (540 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 27 ms | 32 ms |
| endpoint vad_200 (n=0) | — ms | — ms |
| endpoint vad_300 (n=530) | 1 ms | 1 ms |
| endpoint vad_500 (n=0) | — ms | — ms |
| final transcript | 44 ms | 53 ms |

WER mean 0.179 · exact 72.0% · intent agreements 455/486 · stop detected 51/54 · speculative lead median -30 ms (p90 -27)

**clean** (180 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 27 ms | 32 ms |
| endpoint vad_200 (n=0) | — ms | — ms |
| endpoint vad_300 (n=180) | 1 ms | 1 ms |
| endpoint vad_500 (n=0) | — ms | — ms |
| final transcript | 43 ms | 53 ms |

WER mean 0.108 · exact 79.4% · intent agreements 155/162 · stop detected 18/18 · speculative lead median -30 ms (p90 -27)

**noisy (pink + hum, 10 dB SNR)** (360 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 27 ms | 32 ms |
| endpoint vad_200 (n=0) | — ms | — ms |
| endpoint vad_300 (n=350) | 1 ms | 1 ms |
| endpoint vad_500 (n=0) | — ms | — ms |
| final transcript | 44 ms | 53 ms |

WER mean 0.214 · exact 68.3% · intent agreements 300/324 · stop detected 33/36 · speculative lead median -30 ms (p90 -28)


## apple

Model size — · load 50 ms

### Latency (paced) — peak RSS 26 MiB · footprint 11 MiB · idle CPU 1.4% · busy CPU 1.6%

**clean** (30 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 579 ms | 682 ms |
| endpoint vad_200 (n=0) | — ms | — ms |
| endpoint vad_300 (n=0) | — ms | — ms |
| endpoint vad_500 (n=0) | — ms | — ms |
| final transcript | 1426 ms | 1763 ms |

WER mean 0.029 · exact 93.3% · intent agreements 26/27 · stop detected 3/3 · speculative lead median -660 ms (p90 -465)

**pink noise (10 dB SNR)** (30 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 582 ms | 1528 ms |
| endpoint vad_200 (n=0) | — ms | — ms |
| endpoint vad_300 (n=0) | — ms | — ms |
| endpoint vad_500 (n=0) | — ms | — ms |
| final transcript | 1475 ms | 1758 ms |

WER mean 0.111 · exact 80.0% · intent agreements 26/27 · stop detected 3/3 · speculative lead median -772 ms (p90 -535)

### Accuracy (unpaced, all fixtures) — peak RSS 26 MiB · footprint 9 MiB · busy CPU 16.2%

**all** (540 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 25 ms | 31 ms |
| endpoint vad_200 (n=0) | — ms | — ms |
| endpoint vad_300 (n=0) | — ms | — ms |
| endpoint vad_500 (n=0) | — ms | — ms |
| final transcript | 46 ms | 52 ms |

WER mean 0.179 · exact 72.0% · intent agreements 455/486 · stop detected 51/54 · speculative lead median -32 ms (p90 -27)

**clean** (180 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 25 ms | 31 ms |
| endpoint vad_200 (n=0) | — ms | — ms |
| endpoint vad_300 (n=0) | — ms | — ms |
| endpoint vad_500 (n=0) | — ms | — ms |
| final transcript | 45 ms | 51 ms |

WER mean 0.108 · exact 79.4% · intent agreements 155/162 · stop detected 18/18 · speculative lead median -33 ms (p90 -27)

**noisy (pink + hum, 10 dB SNR)** (360 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 25 ms | 32 ms |
| endpoint vad_200 (n=0) | — ms | — ms |
| endpoint vad_300 (n=0) | — ms | — ms |
| endpoint vad_500 (n=0) | — ms | — ms |
| final transcript | 47 ms | 53 ms |

WER mean 0.214 · exact 68.3% · intent agreements 300/324 · stop detected 33/36 · speculative lead median -31 ms (p90 -27)


## sherpa-moonshine

Model size 119 MB · load 316 ms

### Latency (paced) — peak RSS 246 MiB · footprint 224 MiB · idle CPU 3.3% · busy CPU 23.2%

**clean** (30 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 1241 ms | 1629 ms |
| endpoint vad_200 (n=30) | 299 ms | 317 ms |
| endpoint vad_300 (n=30) | 396 ms | 408 ms |
| endpoint vad_500 (n=30) | 581 ms | 601 ms |
| final transcript | 595 ms | 612 ms |

WER mean 0.103 · exact 80.0% · intent agreements 25/27 · stop detected 2/3 · speculative lead median -308 ms (p90 -304)

**pink noise (10 dB SNR)** (30 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 1294 ms | 1739 ms |
| endpoint vad_200 (n=30) | 341 ms | 383 ms |
| endpoint vad_300 (n=30) | 440 ms | 482 ms |
| endpoint vad_500 (n=30) | 632 ms | 675 ms |
| final transcript | 638 ms | 684 ms |

WER mean 0.421 · exact 33.3% · intent agreements 25/27 · stop detected 1/3 · speculative lead median -352 ms (p90 -243)

### Accuracy (unpaced, all fixtures) — peak RSS 244 MiB · footprint 192 MiB · busy CPU 803.4%

**all** (540 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 17 ms | 24 ms |
| endpoint vad_200 (n=538) | 2 ms | 3 ms |
| endpoint vad_300 (n=538) | 11 ms | 15 ms |
| endpoint vad_500 (n=538) | 21 ms | 27 ms |
| final transcript | 30 ms | 40 ms |

WER mean 0.454 · exact 39.8% · intent agreements 437/486 · stop detected 16/54 · speculative lead median -10 ms (p90 -9)

**clean** (180 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 17 ms | 24 ms |
| endpoint vad_200 (n=180) | 2 ms | 2 ms |
| endpoint vad_300 (n=180) | 11 ms | 14 ms |
| endpoint vad_500 (n=180) | 21 ms | 26 ms |
| final transcript | 29 ms | 38 ms |

WER mean 0.377 · exact 50.0% · intent agreements 146/162 · stop detected 7/18 · speculative lead median -10 ms (p90 -9)

**noisy (pink + hum, 10 dB SNR)** (360 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 17 ms | 24 ms |
| endpoint vad_200 (n=358) | 2 ms | 3 ms |
| endpoint vad_300 (n=358) | 11 ms | 15 ms |
| endpoint vad_500 (n=358) | 21 ms | 28 ms |
| final transcript | 30 ms | 40 ms |

WER mean 0.493 · exact 34.7% · intent agreements 291/324 · stop detected 9/36 · speculative lead median -10 ms (p90 -9)


## sherpa-parakeet

Model size 640 MB · load 739 ms

### Latency (paced) — peak RSS 1128 MiB · footprint 1115 MiB · idle CPU 3.3% · busy CPU 25.0%

**clean** (30 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 1271 ms | 1647 ms |
| endpoint vad_200 (n=30) | 302 ms | 320 ms |
| endpoint vad_300 (n=30) | 398 ms | 408 ms |
| endpoint vad_500 (n=30) | 581 ms | 601 ms |
| final transcript | 620 ms | 634 ms |

WER mean 0.000 · exact 100.0% · intent agreements 27/27 · stop detected 3/3 · speculative lead median -339 ms (p90 -328)

**pink noise (10 dB SNR)** (30 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 1275 ms | 1752 ms |
| endpoint vad_200 (n=30) | 341 ms | 386 ms |
| endpoint vad_300 (n=30) | 438 ms | 485 ms |
| endpoint vad_500 (n=30) | 631 ms | 681 ms |
| final transcript | 665 ms | 705 ms |

WER mean 0.124 · exact 80.0% · intent agreements 27/27 · stop detected 3/3 · speculative lead median -384 ms (p90 -242)

### Accuracy (unpaced, all fixtures) — peak RSS 996 MiB · footprint 823 MiB · busy CPU 519.5%

**all** (540 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 34 ms | 45 ms |
| endpoint vad_200 (n=538) | 2 ms | 3 ms |
| endpoint vad_300 (n=538) | 28 ms | 36 ms |
| endpoint vad_500 (n=538) | 55 ms | 70 ms |
| final transcript | 80 ms | 103 ms |

WER mean 0.157 · exact 77.4% · intent agreements 456/486 · stop detected 39/54 · speculative lead median -28 ms (p90 -23)

**clean** (180 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 33 ms | 45 ms |
| endpoint vad_200 (n=180) | 2 ms | 2 ms |
| endpoint vad_300 (n=180) | 28 ms | 36 ms |
| endpoint vad_500 (n=180) | 52 ms | 70 ms |
| final transcript | 77 ms | 102 ms |

WER mean 0.089 · exact 85.0% · intent agreements 153/162 · stop detected 14/18 · speculative lead median -28 ms (p90 -24)

**noisy (pink + hum, 10 dB SNR)** (360 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 34 ms | 45 ms |
| endpoint vad_200 (n=358) | 2 ms | 3 ms |
| endpoint vad_300 (n=358) | 28 ms | 37 ms |
| endpoint vad_500 (n=358) | 55 ms | 71 ms |
| final transcript | 80 ms | 103 ms |

WER mean 0.191 · exact 73.6% · intent agreements 303/324 · stop detected 25/36 · speculative lead median -28 ms (p90 -23)


## sherpa-whisper

Model size 432 MB · load 264 ms

### Latency (paced) — peak RSS 616 MiB · footprint 594 MiB · idle CPU 3.4% · busy CPU 34.4%

**clean** (30 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 1295 ms | 1701 ms |
| endpoint vad_200 (n=30) | 299 ms | 321 ms |
| endpoint vad_300 (n=30) | 398 ms | 416 ms |
| endpoint vad_500 (n=30) | 581 ms | 604 ms |
| final transcript | 653 ms | 673 ms |

WER mean 0.056 · exact 93.3% · intent agreements 26/27 · stop detected 3/3 · speculative lead median -381 ms (p90 -364)

**pink noise (10 dB SNR)** (30 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 1302 ms | 1788 ms |
| endpoint vad_200 (n=30) | 341 ms | 383 ms |
| endpoint vad_300 (n=30) | 436 ms | 484 ms |
| endpoint vad_500 (n=30) | 629 ms | 679 ms |
| final transcript | 699 ms | 741 ms |

WER mean 0.253 · exact 60.0% · intent agreements 25/27 · stop detected 2/3 · speculative lead median -420 ms (p90 -316)

### Accuracy (unpaced, all fixtures) — peak RSS 347 MiB · footprint 488 MiB · busy CPU 418.8%

**all** (540 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 70 ms | 87 ms |
| endpoint vad_200 (n=538) | 2 ms | 3 ms |
| endpoint vad_300 (n=538) | 64 ms | 78 ms |
| endpoint vad_500 (n=538) | 127 ms | 155 ms |
| final transcript | 188 ms | 232 ms |

WER mean 0.277 · exact 61.5% · intent agreements 453/486 · stop detected 30/54 · speculative lead median -63 ms (p90 -57)

**clean** (180 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 69 ms | 85 ms |
| endpoint vad_200 (n=180) | 2 ms | 3 ms |
| endpoint vad_300 (n=180) | 64 ms | 77 ms |
| endpoint vad_500 (n=180) | 126 ms | 154 ms |
| final transcript | 187 ms | 225 ms |

WER mean 0.195 · exact 70.0% · intent agreements 153/162 · stop detected 11/18 · speculative lead median -63 ms (p90 -58)

**noisy (pink + hum, 10 dB SNR)** (360 files)

| metric | median | p90 |
|---|---:|---:|
| first partial (from speech start) | 70 ms | 88 ms |
| endpoint vad_200 (n=358) | 2 ms | 3 ms |
| endpoint vad_300 (n=358) | 64 ms | 78 ms |
| endpoint vad_500 (n=358) | 127 ms | 156 ms |
| final transcript | 189 ms | 233 ms |

WER mean 0.319 · exact 57.2% · intent agreements 300/324 · stop detected 19/36 · speculative lead median -62 ms (p90 -57)



## Echo / barge-in

Skipped: no microphone permission. `AVCaptureDevice.authorizationStatus(for: .audio)` reports
`notDetermined` for the unattended run; `requestAccess` would block on the TCC prompt with no human
to answer it, so `echo` now treats not-determined as unavailable and writes
`bench/voice/echo-result.json` with `{"kind": "echo", "skipped": "no microphone permission (notDetermined)"}`.
Both capture modes (plain, and input node with `setVoiceProcessingEnabled(true)`) and the leakage
analysis (capture RMS vs playback window, VAD speech starts = false barge-ins, non-empty transcripts,
plain-mode mitigation: raised gate 0.7 + transcript overlap ≥ 0.6 dropped) are implemented in
`skyfall-voice-bench echo` and ready to run the moment a terminal is granted mic access.

Human barge-in cannot be automated: `skyfall-voice-bench bargein --rounds 4` plays each spoken reply
through the engine's output node while the same tap captures the mic; a human interrupts mid-reply;
Ctrl-C (or the round count) ends the session. Each captured segment is VAD-segmented, transcribed and
classified against the playback window: a segment whose transcript overlaps the currently playing
reply by ≥ 0.6 is speaker leakage, anything else is a true barge-in. `--voice-processing` flips Apple's
echo cancellation on the input node for the second round of comparisons.

## Latency budget for one spoken click

End of speech → endpoint → final transcript → cascade decide (`bench/results/speed.json`, 30 runs,
medians: search 82 ms, click/vision 837 ms) → first proposed action. Clean, latency-set medians in ms.

| candidate | endpoint after speech end | final transcript | + decide search / click | proposed action search / click |
|---|---:|---:|---:|---:|
| sherpa-moonshine | 396 (vad_300) | 595 | 82 / 837 | 677 / 1432 |
| sherpa-parakeet | 398 (vad_300) | 620 | 82 / 837 | 702 / 1457 |
| sherpa-whisper | 398 (vad_300) | 653 | 82 / 837 | 735 / 1490 |
| apple | 1449 (own finalisation) | 1449 | 82 / 837 | 1531 / 2286 |
| apple-vad | 396 (vad_300) · 1630 own | 1747 | 82 / 837 | 1829 / 2584 |

The baseline's published endpoint is ~520 ms and its end-of-speech-to-acknowledged-action medians are
1194 ms (search) / 1660 ms (click) with its measured model, 7–30 ms with none (`bench/results/RESULTS.md`).

- The silero endpoint at the 300 ms threshold (396–398 ms) is 120 ms inside the baseline's published 520 ms.
- Sherpa candidates put the whole speech path (endpoint + final + decide) at ~0.7 s for a rule-resolved
  click on a tree (search path) and ~1.5 s when the cascade falls through to vision grounding — both
  inside the baseline's measured-model numbers.
- Apple's own finalisation waits ~1.4 s after speech end before the final transcript exists, which is
  800 ms more than the sherpa path; the VAD gate on top of it does not recover the time (the gate holds
  the first input until a segment pops, pushing the first partial from 580 to 1380 ms).

## Recommendation

Adopt **sherpa-parakeet int8 + Silero VAD at the 300 ms threshold**.

- Accuracy where it matters: 100 % exact / 27-of-27 intent on the clean paced set, 80 % exact on pink
  noise; on the unpaced 540-file set, WER 0.157, exact 77.4 %, intent 456/486 (one agreement ahead of
  apple's 455/486, the best of the five) and the only candidate with a clean-set WER of 0.000.
- Latency: endpoint 398 ms, final 620 ms (median), first partial ~1.27 s from speech start while still
  streaming; speculative partials resolve ~330 ms after speech end, i.e. ~70 ms before the endpoint.
- Cost: 640 MB on disk, 1128 MiB peak RSS, 25 % busy CPU. The 1.1 GB is the price of the model; the
  memory blowup that motivated this round is gone (the C-header layout fix in SPEC-voice-fix.md).

Fallbacks, in order:

1. **sherpa-moonshine** (119 MB, 246 MiB RSS) when footprint dominates — identical endpoint behaviour
   (396/595 ms) and clean-set exact 80 %, but noisy exact drops to 33 % and the accuracy set to 39.8 %.
2. **sherpa-whisper base** (432 MB, 616 MiB RSS) is dominated by parakeet: same endpoint, slower final
   (653 ms), noisy exact 60 % vs 80 %.
3. **Apple SpeechAnalyzer** as an always-on second opinion, not the latency path: 26 MiB in-process RSS
   (the model runs out-of-process), intent agreements 455/486 on par with parakeet, the best stop-word
   detection of the five (51/54 vs parakeet's 39/54), but 1449 ms endpoint→final and 16 % busy CPU for
   the daemon. The VAD-gated variant buys nothing on latency and costs accuracy on nothing
   (identical WER/exact) — it is only worth it to cut analyzer work.

AEC: unmeasured (echo skipped, no mic permission). Keep `setVoiceProcessingEnabled(true)` on the capture
input node once mic access exists; without it, rely on the plain-mode mitigation already implemented
(raised VAD gate + ≥ 0.6 transcript-overlap drop) and re-run `echo` before trusting barge-in.

Risks: parakeet's 1.1 GB RSS is the single biggest allocation in the app and is resident for the session
lifetime; silero's 300 ms threshold trades ~100 ms of endpoint latency against false barge-ins on short
utterances ("stop" is ~250 ms of speech); noisy 10 dB-SNR exact match (80 %) is the weakest number in the
stack and the one the echo/barge-in work will stress first.

## Early transcripts for planning ahead (2026-12-23, M4 Pro)

Planning ahead only pays when the early text equals the final transcript. Three
streaming models were compared with one extra Parakeet decode at the pause.

| early text from | clips | equals the final transcript |
|---|---:|---:|
| streaming NeMo CTC, 80 ms | 540 | 6 % |
| streaming zipformer, 20M | 540 | 8 % |
| streaming Kroko | 540 | 11 % |
| Parakeet at the pause | 270 (clean, pink, hum) | 89 % (92 / 82 / 92 %) |

The streaming models mostly lacked the last word when the utterance closed: they
need more audio after it than the 300 ms there are. They were given no extra
silence, so this does not measure their accuracy as such. None was adopted.

`PauseDetector` hears the pause about 100 ms after the speech, the decode takes
50-90 ms. With partials every second, as in the app, a plan made ahead could be
used in 14 of 16 paced clips (0 before) and 41 of 62 natural ones (0 before).
The gain is small: rules decide most of these requests in 2 ms anyway. Two
clips the model decided finished 69 and 177 ms sooner; the median of the rest
did not change.

    skyfall-voice-bench pause --noises pink --every 2

## Finish checklist

- `swift build -c release` after touching every source file: **0 warnings**.
- `swift test` under memguard (peak 558 MB): **54 tests, all pass** — 25 XCTest cases (17
  `SherpaStructLayoutTests` C-vs-Swift offset checks for every config struct handed to C,
  `SherpaVadResetTests.testConsecutiveFilesMatchAloneRuns` for the VAD-reset fix, 7 spike units)
  plus 29 swift-testing `SkyfallCore` tests.
- `$TMPDIR/litert_coreai_*`: 0 before the round-6 runs, 0 after (report only, nothing deleted).
- No model/voice process left running: the only `pgrep -fl skyfall` matches are the session's own
  `splash serve` and `sysguard` wrappers (their command lines contain the repo path).

## Wake phrase

"Hey Skyfall" is looked for in Parakeet's transcript. Synthetic clips: "Hey Skyfall"
alone, with a request after it, "Okay Skyfall, …" and "Skyfall, …" (the last with "the
name alone is enough" on), five clips per voice. `skyfall-voice-bench wake <directory>`
checks a directory of clips; names starting with `neg` must not be recognized.

| Clips | Recognized |
| --- | --- |
| Nine English voices, clean | 44 of 45 |
| Eight of them in pink noise, 10 dB SNR | 26 of 40 |
| A Polish voice reading English | 1 of 5 |
| Sentences near the phrase ("Hey Siri, …", "I watched Skyfall last night") | 0 of 24 (none is right) |
| Ordinary commands without the phrase | 0 of 194 (none is right) |

No real voices and no far microphone were measured.
