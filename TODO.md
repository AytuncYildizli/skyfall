# Skyfall: fine-tune Gemma 4 E2B and keep Neural Engine decode

Follow this in order. Do not start a fine-tune until the stock rebuild in Phase B loads in Skyfall and decode stays on the NPU. If Phase B succeeds, the next step is the actual training in Phase C.

Repo: `/Users/kamilpyc/Developer/skyfall` on `main`.
Do not commit unless asked. Leave `promo/` untracked.
Do not overwrite the official model file.

## Goal

Prove that a rebuilt Core AI `.litertlm` can run on this Mac’s Neural Engine, then repeat the same rebuild with merged fine-tuned weights.

Skyfall always loads one filename and one backend:

- File name: `gemma-4-E2B-skyfall_coreai_4k.litertlm` (the published fine-tune; the steps below start from the official `gemma-4-E2B-it_coreai_4k.litertlm`)
- Engine: NPU decode, GPU vision, CPU audio
- Context: 4096 tokens
- Runtime: LiteRT-LM nightly `0.21.0.dev20261217` + Apple Core AI SDK `2.6.0.dev20261218`

A live LoRA adapter cannot sit on the compiled ANE graph. Merge the adapter into the weights first, then export and compile.

## Success criteria

The stock rebuild is a pass only if all of these are true:

1. The rebuilt file is a 15-section `.litertlm`.
2. Decoder and drafter sections contain Core AI payloads (`APPLE_SILICON`, `producer: coreai-core`).
3. `litert-lm run … --backend=npu --vision-backend=gpu --audio-backend=cpu` answers a text prompt.
4. `skyfall act … --model <rebuilt file>` loads and returns a decision.
5. First load specializes for this Mac and writes a cache under the model’s `litert-cache/`.
6. Decode stays on the NPU. A CPU/GPU fallback is a fail for this experiment.

If the stock rebuild fails, stop the ANE fine-tune path. A fine-tune can still run locally on GPU, but Skyfall would need a GPU backend for that file. The current engine is hardcoded to NPU.

## Machine facts, as of 20 Dec 2026

- Mac: Apple M4 Pro, 48 GB, macOS 27.2.1, Xcode 27.3.
- Official bundle: `/Users/kamilpyc/Developer/skyfall/models/gemma-4-E2B-it_coreai_4k.litertlm`
  - Size: 3,193,123,456 bytes
  - SHA-256: `b2fd0e7f8e1c13ff99b4046b1d6184595e8ad607c71ad8dba1b46f08c858293e`
- Same file is also under `~/Library/Application Support/Skyfall/models/`.
- LiteRT venv: `/Users/kamilpyc/Developer/skyfall/.venv-litert` (Python 3.13).
- Tools already present: `litert-lm`, `litert-lm-peek`, `litert-lm-builder`.
- Dispatch library: `.venv-litert/lib/python3.13/site-packages/ai_edge_litert_sdk_apple_coreai/vendors/apple_coreai/dispatch`
- Not installed yet: `litert-torch`, `ai-edge-litert` AOT compiler, `mlx-lm`, training stack.
- Stock Hugging Face instruct weights are not on disk.
- Hugging Face token file exists at `~/.cache/huggingface/token`. `google/gemma-4-E2B-it` is gated.
- Free disk was about 48 GB. This work needs tens of GB. Check `df -h` before every large download or export.
- Python 3.14 is installed at `/opt/homebrew/bin/python3.14`. Google’s Apple Core AI AOT docs require Python 3.14.

Official 15-section layout of the Core AI bundle:

| Section | Type | Notes |
|---|---|---|
| 0 | LlmMetadata | `max_num_tokens: 4096`, Gemma 4 templates |
| 1 | ExecutorMetadata | local KV 512–544, global KV 4096, sliding window 512 |
| 2 | SP tokenizer | |
| 3 | embedder | |
| 4 | per-layer embedder | ~1.4 GB |
| 5 | audio encoder | CPU |
| 6 | audio adapter | CPU |
| 7 | end of audio | |
| 8 | vision encoder | fp16 activations, GPU at runtime |
| 9 | vision adapter | CPU |
| 10 | end of vision | |
| 11 | prefill_decode | ~1.1 GB, already Core AI compiled |
| 12 | mtp_drafter | already Core AI compiled |
| 13 | mtp_aux | |
| 14 | aux | backend `cpu,gpu,npu` |

Unpack with:

```sh
mkdir -p /tmp/skyfall-coreai-official
/Users/kamilpyc/Developer/skyfall/.venv-litert/bin/litert-lm unpack \
  /Users/kamilpyc/Developer/skyfall/models/gemma-4-E2B-it_coreai_4k.litertlm \
  --output-dir /tmp/skyfall-coreai-official \
  --allow-overwrite
```

Keep the official file untouched. Work in a scratch directory with at least 40 GB free, for example:

```sh
export SKYFALL_REBUILD="$HOME/Developer/skyfall-rebuild"
mkdir -p "$SKYFALL_REBUILD"/{official,stock-hf,stock-export,stock-compiled,stock-pack,logs}
```

## Constraints

- Local-first: no hosted inference.
- Fine-tune the ordinary instruct checkpoint `google/gemma-4-E2B-it`. Do not start from `google/gemma-4-E2B-it-qat-mobile-transformers`. `litert-torch export_hf` does not load that QAT mobile checkpoint.
- The official Core AI file uses Gemma’s mixed 2/4/8-bit mobile quantization. A post-training fine-tune of the ordinary instruct weights will not keep that recipe unless the export does. Record the recipe you actually used.
- `litert-torch export_hf` of custom safetensors is documented for CPU/GPU `.litertlm`. The NPU AOT flags on that page are Google Tensor, Qualcomm, MediaTek, and Intel OpenVINO. There is no published `--aot_backend` for Apple Core AI.
- LiteRT can AOT-compile an ordinary `.tflite` with the `apple_coreai` backend. That is not yet a published Gemma LLM recipe. This session has to prove it.
- Apple’s own Gemma 4 export in `apple/coreai-models` writes `.aimodel` assets for Apple’s Core AI runtime. Skyfall loads a LiteRT-LM Core AI bundle. Do not swap those formats.
- Apple’s Gemma 4 page said AOT compile was broken on Xcode 27.2 beta. This Mac has Xcode 27.3. Still use LiteRT’s portable Core AI compile, and prove it here.
- Freeze vision and audio towers. Skyfall’s ANE path only needs a new decoder and drafter.
- Do not change `config/models.lock` or the official SHA until a rebuilt file has passed the NPU checks.
- Do not point the installed app at an experimental file until the CLI load works.

## Phase A — Control: official file still runs on the NPU

This is the baseline. If this fails, stop and fix the runtime before any rebuild.

- [ ] Confirm the official file hash:

```sh
shasum -a 256 /Users/kamilpyc/Developer/skyfall/models/gemma-4-E2B-it_coreai_4k.litertlm
```

- [ ] Peek the 15 sections:

```sh
/Users/kamilpyc/Developer/skyfall/.venv-litert/bin/litert-lm-peek \
  --litertlm_file /Users/kamilpyc/Developer/skyfall/models/gemma-4-E2B-it_coreai_4k.litertlm
```

- [ ] Run the official file on the NPU:

```sh
/Users/kamilpyc/Developer/skyfall/.venv-litert/bin/litert-lm run \
  /Users/kamilpyc/Developer/skyfall/models/gemma-4-E2B-it_coreai_4k.litertlm \
  --backend=npu --vision-backend=gpu --audio-backend=cpu \
  --prompt="What is the capital of France?"
```

- [ ] Run one Skyfall CLI decision against the official file:

```sh
cd /Users/kamilpyc/Developer/skyfall
./swift/.build/release/skyfall act "scroll down" --no-vision \
  --model models/gemma-4-E2B-it_coreai_4k.litertlm
```

If the release binary is missing, build it with `cd swift && swift build -c release`.

- [ ] Unpack the official bundle and confirm sections 11 and 12 contain `APPLE_SILICON` and `coreai-core`.

- [ ] Optional pack control: pack the unpacked official directory back to a new file, then repeat the NPU run. This proves pack/unpack itself does not break ANE load.

```sh
/Users/kamilpyc/Developer/skyfall/.venv-litert/bin/litert-lm pack \
  /tmp/skyfall-coreai-official \
  --output "$SKYFALL_REBUILD/official/repacked-official.litertlm" \
  --allow-overwrite
```

Write the Phase A result in `$SKYFALL_REBUILD/logs/phase-a.md`.

## Phase B — Stock rebuild spike

Use the official instruct weights. Do not fine-tune yet.

### B1. Download the stock checkpoint

- [ ] Check free disk. Need room for the HF checkpoint, export intermediates, compiled TFLite files, and a 3 GB pack.
- [ ] Create a separate export venv. Do not install training or export packages into `.venv-litert`.

```sh
python3.14 -m venv "$SKYFALL_REBUILD/venv-export"
source "$SKYFALL_REBUILD/venv-export/bin/activate"
python -m pip install --upgrade pip
python -m pip install --upgrade --pre \
  litert-torch-nightly litert-lm-nightly huggingface_hub
```

- [ ] Log in to Hugging Face if needed, accept the Gemma license, then download:

```sh
export HF_TOKEN="$(cat "$HOME/.cache/huggingface/token")"
huggingface-cli download google/gemma-4-E2B-it \
  --local-dir "$SKYFALL_REBUILD/stock-hf"
```

If `huggingface-cli` is missing, use `hf download` or `python -c` with `huggingface_hub.snapshot_download`.

### B2. Export a CPU/GPU `.litertlm` from the stock weights

This file is an intermediate. Skyfall’s NPU path will refuse it. Keep it so the decoder and drafter TFLite graphs can be extracted.

- [ ] Export with the documented Gemma 4 flags, plus vision if the exporter needs the multimodal checkpoint:

```sh
litert-torch export_hf \
  --model="$SKYFALL_REBUILD/stock-hf" \
  --output_dir="$SKYFALL_REBUILD/stock-export" \
  --externalize_embedder \
  --jinja_chat_template_override=litert-community/gemma-4-E2B-it-litert-lm
```

If the exporter needs explicit multimodal flags, follow the current `export_hf` help and the Gemma 4 E2B fine-tune colab in `google-ai-edge/litert-lm`. Record every flag.

- [ ] Confirm the export runs on CPU or GPU:

```sh
/Users/kamilpyc/Developer/skyfall/.venv-litert/bin/litert-lm run \
  "$SKYFALL_REBUILD/stock-export/model.litertlm" \
  --prompt="What is the capital of France?"
```

- [ ] Unpack the export and list its sections. Compare them with the official 15-section layout. Note missing MTP, vision, audio, or 4k executor metadata.

```sh
/Users/kamilpyc/Developer/skyfall/.venv-litert/bin/litert-lm unpack \
  "$SKYFALL_REBUILD/stock-export/model.litertlm" \
  --output-dir "$SKYFALL_REBUILD/stock-export/unpacked" \
  --allow-overwrite
```

The official Core AI file is a 4k bundle. If the export used a different cache length, re-export with a 4096 cache before compiling.

Quantization: default `export_hf` is INT8. The official mobile file is mixed 2/4/8-bit. For this spike, a working NPU load matters more than matching the official recipe. Record the recipe. After the spike works, try a closer Gemma 4 recipe such as `gemma4_mixed48_b32_octav` from the LiteRT-LM fine-tune colab.

### B3. Compile the decoder and drafter for Core AI

Use a Python 3.14 venv. Google’s AOT docs say compilation needs macOS arm64 or Linux x86_64 with Python 3.14.

- [ ] Install the compiler packages:

```sh
python3.14 -m venv "$SKYFALL_REBUILD/venv-coreai"
source "$SKYFALL_REBUILD/venv-coreai/bin/activate"
python -m pip install --upgrade pip
python -m pip install --pre \
  ai-edge-litert-nightly ai-edge-litert-sdk-apple-coreai-nightly
python -c "import ai_edge_litert_sdk_apple_coreai as sdk; print(sdk.get_dispatch_lib_dir())"
```

- [ ] Compile each uncompiled decoder/drafter TFLite with the portable Apple silicon target:

```python
from ai_edge_litert.aot import aot_compile
from ai_edge_litert.aot.vendors.apple_coreai import apple_coreai_backend  # noqa: F401
from ai_edge_litert.aot.vendors.apple_coreai import target as apple_target

result = aot_compile.aot_compile(
    "SectionXX_prefill_decode.tflite",
    output_dir="stock-compiled/decode",
    target=apple_target.Target(soc_model=apple_target.SocModel.APPLE_SILICON),
)
```

Repeat for the drafter.

- [ ] Confirm each compiled TFLite contains `APPLE_SILICON` and `coreai-core`.
- [ ] If compile fails, save the full error. Common causes: dynamic shapes, unsupported ops, missing static cache length, or compiling an already-compiled official section. Compile the newly exported graphs, not the official Core AI sections.

### B4. Pack a 15-section Core AI bundle

Skyfall expects the official section set. The safest first pack is:

- tokenizer, embedders, vision, audio, metadata, and aux pieces from the official unpack, unless the stock export produced a required replacement
- newly compiled `prefill_decode` and `mtp_drafter`
- official `model.toml` as the pack recipe, with those two `data_path` values pointed at the compiled files

- [ ] Copy `/tmp/skyfall-coreai-official/model.toml` into `$SKYFALL_REBUILD/stock-pack/`.
- [ ] Point section 11 and section 12 at the compiled TFLite files.
- [ ] Keep `max_num_tokens` and executor cache lengths at 4096 / 512.
- [ ] Pack:

```sh
/Users/kamilpyc/Developer/skyfall/.venv-litert/bin/litert-lm pack \
  "$SKYFALL_REBUILD/stock-pack" \
  --output "$SKYFALL_REBUILD/stock-pack/gemma-4-E2B-it_coreai_4k.litertlm" \
  --allow-overwrite
```

- [ ] Peek the packed file and confirm 15 sections, decoder/drafter present, context 4096.

If the stock export’s decoder cannot share the official embedders or metadata, stop and record the mismatch. Do not invent a new Skyfall runtime in this spike.

### B5. Load the stock rebuild on the NPU

- [ ] Run:

```sh
/Users/kamilpyc/Developer/skyfall/.venv-litert/bin/litert-lm run \
  "$SKYFALL_REBUILD/stock-pack/gemma-4-E2B-it_coreai_4k.litertlm" \
  --backend=npu --vision-backend=gpu --audio-backend=cpu \
  --prompt="What is the capital of France?"
```

First load should specialize for this Mac. Official 4k compile is about 27 seconds on M4. Later loads should reuse `$SKYFALL_REBUILD/stock-pack/litert-cache/`.

- [ ] Run Skyfall against the rebuilt file:

```sh
cd /Users/kamilpyc/Developer/skyfall
./swift/.build/release/skyfall act "What is 2+2?" --no-vision \
  --model "$SKYFALL_REBUILD/stock-pack/gemma-4-E2B-it_coreai_4k.litertlm"
```

- [ ] Confirm NPU use from the runtime logs: Core AI dispatch library loaded, no silent CPU decode fallback.
- [ ] Write `$SKYFALL_REBUILD/logs/phase-b.md` with commands, hashes, compile results, load times, and pass/fail.

**Gate:** continue to Phase C only if Phase B passed. If Phase B failed, stop the ANE fine-tune path and report the failure. GPU fallback is a separate product change: Skyfall’s engine currently calls `settings_create(model, "npu", "gpu", "cpu")`.

If Phase B passed, the rebuild path is proven. The next step is the actual training below. Do not skip dataset conversion and jump straight to LoRA.

## Phase C — Actual training, after the stock rebuild succeeds

Start this only after Phase B passed and `$SKYFALL_REBUILD/logs/phase-b.md` says the rebuilt file stayed on the NPU.

The training target is Skyfall’s cascade, not a screenshot click model:

- input: frontmost app, request text, linearized AX tree
- output: one cascade decision — click, press, type, scroll, open, answer, decline, or ask
- click labels must name an AX element, not a raw pixel
- type labels must name the field and the payload
- decline / ask when the current tree cannot finish the request

Keep the official Skyfall benches as eval. Public macOS sets are extra training material after conversion.

### C1. Collect the training list

Work in `$SKYFALL_REBUILD/data/`. Check free disk before every download. This Mac had about 48–51 GB free.

Local Skyfall sets, already on disk:

| Source | Path | Use |
|---|---|---|
| Everyday bench | `/Users/kamilpyc/Developer/skyfall/bench/everyday/` | 11 fixture cases. Train only if a case is not also the eval. |
| Natural commands | `/Users/kamilpyc/Developer/skyfall/bench/natural/` | 62 spoken commands. `dev` may train. `test` stays eval only. |
| Natural trees | `/Users/kamilpyc/Developer/skyfall/bench/natural/trees/` | Mail, Reminders, Calendar, Notes, Messages, Safari, Finder trees. |
| Everyday trees | `/Users/kamilpyc/Developer/skyfall/bench/everyday/*_tree.txt` | Calculator, Finder, Safari, TextEdit. |
| Fixture tree | `/Users/kamilpyc/Developer/skyfall/tests/fixtures/skyfall_fixture_tree.txt` | Receipt-style fixture used by live tests. |
| Promo commands | five requests, Finder in front | Eval only: receipts, invoice reply, Reminders, GitHub star, Do Not Disturb. |

Public macOS sets to add:

| Dataset | What it has | Size / license | Skyfall use |
|---|---|---|---|
| [macpaw-research/GUIrilla-Task](https://huggingface.co/datasets/macpaw-research/GUIrilla-Task) | Real macOS screenshots, AX JSON, click or type labels, element boxes | 25,606 train + 1,565 test. Uncompressed train is 47.8 GB. CC-BY-NC-4.0 | Best public match. Convert AX + action to cascade labels. Download text/AX fields first. Do not pull the full image dump unless disk allows. Non-commercial license. |
| [macpaw-research/GUIrilla-Gold](https://huggingface.co/datasets/macpaw-research/GUIrilla-Gold) | Manually checked GUIrilla test rows | Same schema as GUIrilla-Task | Eval only. |
| [sc3484/macbench](https://huggingface.co/datasets/sc3484/macbench) | macOS screens, AX trees, click/type/toggle, plus `absent`, `ambiguous`, `irreversible` | Card currently lists 14k–20k commands. Labels CC BY-NC 4.0 | Strong for decline, ask, and confirmation cases. Convert AX targets only. Non-commercial license. |
| [macpaw-research/Screen2AX-Task](https://huggingface.co/datasets/macpaw-research/Screen2AX-Task) | macOS screenshot, command, target box | 5,934 rows, 713 MB, Apache-2.0 | Usable after the box is matched to an AX element. Drop rows with no AX match. |
| [macpaw-research/Screen2AX-Tree](https://huggingface.co/datasets/macpaw-research/Screen2AX-Tree) | macOS screenshot + AX tree | 1,127 rows, 618 MB, Apache-2.0 | Tree-format reference. No action labels, so not a standalone train set. |
| [xlangai/AgentNet](https://huggingface.co/datasets/xlangai/AgentNet) | 22.6K desktop trajectories on Windows, macOS, and Ubuntu | MIT | Use the macOS split only. Convert a step only when the target can be grounded to an AX element. Coordinate-only PyAutoGUI clicks are not Skyfall labels. |
| [macOSWorld](https://github.com/showlab/macosworld) | 202 interactive macOS tasks, 30 apps | Benchmark | Eval ideas and task wording. Not a ready SFT dump. |

Do not treat these as macOS training data:

- `preethamBelweave/macos-ax-agent-sft` — the system prompt says macOS, but the source is OSWorld Ubuntu trajectories.
- `markov-ai/computer-use` — OSWorld, not macOS.
- `GumbiiDigital/macos-gui-agent-train` — screenshot click JSON, almost all clicks, mixed sources including GUIrilla. Prefer the original GUIrilla rows.
- ScreenSpot-v2 — grounding eval, not a Skyfall cascade set.

- [ ] Inventory local Skyfall files and write `$SKYFALL_REBUILD/data/sources.md`.
- [ ] Download the public sets that fit on disk. Prefer AX/text columns over screenshots.
- [ ] Record license, row count, and local path for each downloaded set.
- [ ] Keep GUIrilla-Gold, MacBench held-out apps, Skyfall natural `test`, and the five promo commands out of training.

### C2. Convert every source into Skyfall labels

Write one JSONL file per split:

- `$SKYFALL_REBUILD/data/train.jsonl`
- `$SKYFALL_REBUILD/data/valid.jsonl`
- `$SKYFALL_REBUILD/data/eval-skyfall.jsonl`

Each training row should look like a cascade turn:

```json
{
  "id": "guirilla-1855",
  "source": "macpaw-research/GUIrilla-Task",
  "front": "Prayer Notes",
  "task": "Access Prayer Notes support page",
  "tree": "AXButton Support ...",
  "route": "click",
  "action": {"type": "click", "label": "Support"}
}
```

Conversion rules:

- [ ] Linearize the AX tree in the same shape Skyfall already feeds the model: role, label, enabled, shortlist-friendly text.
- [ ] Cap the tree so the prompt stays inside the 4096-token Core AI window.
- [ ] Map a click box to the AX element whose bounds contain that box. If two elements match, mark the row `ask` or drop it.
- [ ] Map `type <text>` to the focused or labelled field plus the payload.
- [ ] Map MacBench `absent=true` to `decline`.
- [ ] Map MacBench `ambiguous=true` to `ask`.
- [ ] Map MacBench `irreversible=true` as a normal action label, and keep Skyfall’s confirmation gate outside the model.
- [ ] Map AgentNet / trajectory steps to one next action. Include the previous action only if the live loop prompt will also include history.
- [ ] Drop rows whose target is an icon with no AX node. Skyfall’s first path is the tree, not a pixel click.
- [ ] Drop rows that need a hosted screenshot model. Training stays local.
- [ ] Mix the sets. Do not let GUIrilla clicks drown the local Skyfall commands. A practical first mix is: all converted local `dev` rows, then a capped sample of public AX rows.
- [ ] Count routes after conversion. If `open`, `decline`, or `ask` are missing, add local Skyfall rows for those routes before training.

This fine-tune will not finish the promo tasks by itself. App choice and the live keep-going loop still have to work. Train the remaining model mistakes: wrong route, wrong element, wrong app, and failing to decline or ask.

### C3. Measure the stock model before training

- [ ] Run the official Core AI file on `eval-skyfall.jsonl` and on `bench/natural` test, with Finder or the labelled front app.
- [ ] Save the baseline in `$SKYFALL_REBUILD/logs/baseline-official.md`.
- [ ] Repeat the same eval with the Phase B stock rebuild. The rebuild must not be worse than the official file before any fine-tune.

### C4. Train a LoRA adapter on this Mac

48 GB is enough for a LoRA of E2B. Prefer MLX on this machine.

- [ ] Create a training venv. Do not reuse `.venv-litert`.
- [ ] Install `mlx-lm` or the current Gemma 4 LoRA stack that can load `google/gemma-4-E2B-it`.
- [ ] Train text-decoder LoRA only. Freeze vision and audio.
- [ ] Point the trainer at `$SKYFALL_REBUILD/data/train.jsonl` and `valid.jsonl`.
- [ ] Save the adapter separately from the base weights.
- [ ] Stop if validation loss falls and Skyfall eval gets worse. Keep the best checkpoint, not the last one.

A documented local pattern is:

```sh
python -m mlx_lm lora \
  --model google/gemma-4-E2B-it \
  --train --data "$SKYFALL_REBUILD/data" \
  --fine-tune-type lora \
  --adapter-path "$SKYFALL_REBUILD/lora"
```

Check the current `mlx-lm` flags before running. If MLX writes nested keys, convert the merged checkpoint back to the Hugging Face Gemma 4 layout before export: `model.language_model.*`, tokenizer, processor, vision/audio towers from the base repo.

### C5. Merge the adapter into the weights

- [ ] Fuse LoRA into the base checkpoint.
- [ ] Save a full Hugging Face safetensors directory with tokenizer, config, and chat template.
- [ ] Confirm Transformers can load the merged directory and generate one Skyfall-style answer.
- [ ] Do not export an adapter-only directory.

### C6. Repeat Phase B with the merged weights

- [ ] Export the merged checkpoint with the same flags that worked in B2.
- [ ] Compile decoder and drafter with the same Core AI compile that worked in B3.
- [ ] Pack the same 15-section layout that worked in B4.
- [ ] Load with `--backend=npu` and `skyfall act --model`.
- [ ] Re-run the C3 eval. The fine-tune is useful only if held-out Skyfall decisions beat the official model and decode stays on the NPU.
- [ ] Write `$SKYFALL_REBUILD/logs/phase-c.md`.

Only after that comparison should anyone consider changing `config/models.lock`.

## Phase D — App check, only after CLI success

The app looks for `gemma-4-E2B-skyfall_coreai_4k.litertlm` inside the model root. `SKYFALL_MODEL_PATH` overrides that root.

- [ ] Make a scratch model root that contains the rebuilt file under that filename, plus a fresh `litert-cache/`.
- [ ] Launch the app with that root. Do not replace the installed official file.
- [ ] Confirm first-load specialization and one preview decision.
- [ ] Leave live mode off unless the user asks to try it.

## Stop and report

Stop and write the report if any of these happen:

- official NPU baseline fails
- disk drops below ~15 GB free
- stock export cannot produce decoder/drafter TFLite graphs
- Core AI compile rejects the Gemma graphs
- packed file loads only on CPU/GPU
- Skyfall cannot load the packed file
- merged fine-tune export changes section layout in a way the official pack cannot absorb

The report should say:

1. Which phase passed or failed
2. Exact commands and package versions
3. File hashes
4. Whether decode stayed on the NPU
5. Whether a fine-tune is now unblocked
6. If Phase B passed, whether Phase C training started, which datasets were converted, and the held-out scores
7. What remains uncommitted

## Out of scope for this session

- Promo clips
- Changing the official model lock
- Hosted training or hosted inference
- Shipping a GPU backend, unless Phase B failed and the user asks for that fallback
- Committing rebuild scripts unless the user asks
- Training before the stock rebuild has passed the NPU checks
