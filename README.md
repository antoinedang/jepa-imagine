# JEPA Imagine

Replace expert demonstration **goal images** in V-JEPA / JEPA-WM RoboCasa planning with frames from a video generation model that imagines the task. Experiments are YAML-driven (generation, planning, and eval wrappers as separate configs).

- Parent repo: [antoinedang/jepa-imagine](https://github.com/antoinedang/jepa-imagine)
- Core code: `jepa-wms/evals/video_generation*`
- Submodules: `jepa-wms`, `robocasa`, `robosuite`

## Quick start (anyone)

From a Linux / WSL machine with conda:

```bash
git clone --recurse-submodules https://github.com/antoinedang/jepa-imagine.git
cd jepa-imagine

# Hugging Face token: needed for the gated RoboCasa dataset (and some video models).
# Create one at https://huggingface.co/settings/tokens after accepting
# https://huggingface.co/datasets/facebook/jepa-wms
export HF_TOKEN=hf_...

bash init.sh
conda activate jepa-wms
```

`init.sh` is idempotent. It installs deps, downloads the public JEPA-WM DROID checkpoint, clones the DINOv3 hub repo, pulls RoboCasa kitchen assets + eval data (with `HF_TOKEN`), and writes `JEPAWM_*` env vars.

### One gated weight you must place by hand

DINOv3 **ViT-L** backbone weights are gated by Meta (same as upstream JEPA-WM). Request them at [DINOv3 downloads](https://ai.meta.com/resources/models-and-libraries/dinov3-downloads/), then either:

```bash
# put the file here (name must match):
mkdir -p pretrained_encoders/dinov3
# dinov3_vitl16_pretrain_lvd1689m-7c1da9a5.pth → pretrained_encoders/dinov3/
```

or re-run with the URL from Meta’s email:

```bash
DINOV3_VITL_URL='https://...' bash init.sh
```

Planning evals need those weights. Prompt-ablation **compare-only** (V-JEPA DTW distance) does not.

### Sanity checks

```bash
cd jepa-wms
python -m pytest tests/test_video_generation.py tests/test_generated_goal_schedule.py -q

# Laptop / small-GPU video compare smoke (SVD)
python -m evals.main --fname configs/video_generation/robocasa_pnp_laptop_smoke.yaml --debug
```

## Layout after setup

```text
jepa-imagine/
  jepa-wms/                 # world model + video-generation evals
  robocasa/ robosuite/      # sim
  dinov3/                   # local torch.hub checkout (cloned by init.sh)
  datasets/                 # JEPAWM_DSET (RoboCasa HDF5)
  checkpoints/              # jepa_wm_droid.pth.tar (~2.6GB)
  pretrained_encoders/      # DINOv3 .pth weights
  logs/                     # JEPAWM_LOGS
  scripts/runpod_*.sh       # Runpod provision / bootstrap / eval
  docs/runpod.md
```

Env vars (also appended to `~/.bashrc` by `init.sh`):

| Variable | Default |
|---|---|
| `JEPAWM_HOME` | repo root |
| `JEPAWM_DSET` | `$JEPAWM_HOME/datasets` |
| `JEPAWM_LOGS` | `$JEPAWM_HOME/logs` |
| `JEPAWM_CKPT` | `$JEPAWM_HOME/checkpoints` |
| `JEPAWM_OSSCKPT` | `$JEPAWM_HOME/pretrained_encoders` |

## Experiment loop

Ablations use **8 episodes**, paper CEM **15×300**, and **`decode_each_iteration: false`** on paper + look-ahead path-planning.

1. **Model screen (compare-only)** — fixed prompt/seed/`place`; rank profiles by DTW V-JEPA distance.
2. **Prompt screen (compare-only)** — freeze best model; try physics / outcome / contact / camera-lock / … prompts.
3. **Paper expert baseline** — JEPA-WM place CEM with expert goals.
4. **Generated-goal planning** — same CEM; goals from frozen prompt (`look_ahead: -1`).
5. **Look-ahead sweep** — `lookahead5|10|20`; score simulator task success.

Details: [`jepa-wms/evals/video_generation/README.md`](jepa-wms/evals/video_generation/README.md), VRAM/GPU picks: [`docs/runpod.md`](docs/runpod.md).

### VRAM (short answer)

Wan 2.2 **5B** with offload needs **≥24GB**. Prefer **A40 48GB (~$0.59/hr Secure)** or **4090/A5000 24GB**; A100 80GB (~$2.09/hr) is optional speed headroom, not a requirement. Full table in `docs/runpod.md`.

### Prompt ablation metric (DTW)

For each video we sample frames, embed each with V-JEPA, then run **Dynamic Time Warping** on the matrix of **cosine distances** between expert and generated frame embeddings. DTW finds a monotonic alignment that can stretch/compress time (speed changes, pauses) while preserving order. The reported score is mean cosine distance along that path — lower is better.

```bash
bash scripts/runpod_run_eval.sh model-compare --video-model-profile wan22_ti2v_5b
bash scripts/runpod_run_eval.sh prompt-compare-physics --video-model-profile wan22_ti2v_5b
bash scripts/runpod_run_eval.sh prompt-compare-outcome --video-model-profile wan22_ti2v_5b
```

## Runpod

Full guide: [`docs/runpod.md`](docs/runpod.md).

```bash
export RUNPOD_API_KEY=...
export GH_TOKEN=...          # if this parent repo is private
export HF_TOKEN=...
export RUNPOD_DATACENTER=US-KS-2   # first volume create
# optional: export RUNPOD_GPU_ID="NVIDIA A40"   # default; or RTX 4090 / A5000
bash scripts/runpod_provision.sh --smoke
```

On the pod:

```bash
bash scripts/runpod_preflight.sh
bash scripts/runpod_run_eval.sh smoke
bash scripts/runpod_run_eval.sh paper-expert
bash scripts/runpod_run_eval.sh runpod --video-model-profile wan22_ti2v_5b
bash scripts/runpod_run_eval.sh lookahead20 --video-model-profile wan22_ti2v_5b
```

## Expert-goal planning (laptop screening)

Legacy expert-goal CEM smoke (not the generated-video path):

```bash
conda activate jepa-wms
cd jepa-wms
python -m evals.main \
  --fname configs/evals/simu_env_planning/rcasa_custom/jepa-wm/place_L2_cem_sourcedset_H3_nas1_maxnorm005_scaleact_repeat5_fskip5_max60_ctxt2.yaml \
  --debug --devices cuda:0 --eval-episodes 1 --quick-preview
```

Visualization helper (optional):

```bash
python visualize_robocasa_one_trajectory.py --agent expert --n 1
```

## Guardrails

- Feature branches + PRs; no direct `main`
- No silent expert-goal fallback when evaluating generated goals; keep `normalize_action: false`
- Prefer YAML for sweeps
