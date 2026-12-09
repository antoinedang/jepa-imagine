# Runpod deploy (plan A)

Stock **PyTorch** image + **Network Volume** + git clone. The conda env and download caches live on the volume so a new pod skips reinstall when deps have not changed.

Official CLI docs: [runpodctl overview](https://docs.runpod.io/runpodctl/overview). Prefer **Secure Cloud** + `22/tcp` so SSH is reachable.

## What you must provide (once)

| Secret / asset | Why |
|---|---|
| `RUNPOD_API_KEY` | Create volume/pod via `runpodctl` |
| SSH public key on the Runpod account | `runpodctl ssh add-key --key-file ~/.ssh/id_ed25519.pub` |
| `GH_TOKEN` | Parent repo `antoinedang/jepa-imagine` is **private** |
| `HF_TOKEN` | Gated `facebook/jepa-wms` RoboCasa dataset (+ WAN weights if gated) |
| DINOv3 ViT-L weights | Meta-gated (not a bug in your existing laptop install). Upload from `pretrained_encoders/dinov3/` **or** set `DINOV3_VITL_URL` |
| `RUNPOD_DATACENTER` (first time) | e.g. `US-KS-2` — volume and GPU must share a DC |

Optional: `RUNPOD_GPU_ID` (default **`NVIDIA A40`** / 48GB), `RUNPOD_VOLUME_ID` to reuse a volume.

## Optional closed API ceilings (later)

Not required for Runpod. Profiles `kling_goapi_26`, `wan26_kie`, `seedance_byteplus` call hosted I2V APIs (~$0.20–$1.50/clip; ~$4–12 for an 8-ep screen of all three). Set `GOAPI_API_KEY` / `KIE_API_KEY` / `ARK_API_KEY` in `.env` when you want that compare-only ceiling.

## VRAM need and cheaper GPUs

You do **not** need an A100 for the default ablation stack.

| Piece | Peak VRAM (practical) |
|---|---|
| Wan 2.2 TI2V-**5B** @ ~480², 33–49 frames, `cpu_offload: true` | **≥24GB** (official 4090-class with offload). 80GB only removes offload for speed. |
| CogVideoX-5B / LTX 0.9.8 with offload | **24–48GB** |
| Cosmos Predict2 **2B** Video2World @ 480p | **~24–40GB** with offload |
| Cosmos Predict2 **14B** / Hunyuan I2V / Wan **A14B** | Prefer **≥48GB**; 80GB if you disable offload |
| JEPA-WM place CEM (DINOv3-L, paper 15×300) | Usually **well under 24GB** once the video model is unloaded / offloaded |
| `decode_each_iteration` | Extra viz cost only — **forced off** on paper + look-ahead path-planning evals |

**Cheaper Secure Cloud picks** ([runpod.io/pricing](https://www.runpod.io/pricing), Dec 2026):

| Tier | GPU | Secure $/hr | Why |
|---|---|---|---|
| 24GB | **RTX A5000** | ~$0.27 | Cheapest 24GB; fine for Wan5B+offload ablations |
| 24GB | **RTX 3090** | ~$0.50 | Good price/perf for Wan5B screen |
| 24GB | **RTX 4090** | ~$0.89 | Fast consumer card; Wan5B sweet spot |
| 48GB | **A40** (default) | ~$0.59 | Best $/GB for 5B + headroom / occasional 14B tries |
| 48GB | **RTX A6000** | ~$0.69 | Similar tier to A40 |
| 48GB | L40 / L40S | ~$0.82–$1.09 | Faster than A40; still ≪ A100 |
| 80GB | A100 PCIe | ~$2.09 | Only if you want no-offload Wan or heavy 14B |

Community Cloud is cheaper (e.g. 4090 ~$0.34, A40 ~$0.35) but less reliable for long SSH jobs. Prefer Secure for paper CEM sweeps.

```bash
export RUNPOD_GPU_ID="NVIDIA A40"                 # default in provision script
# export RUNPOD_GPU_ID="NVIDIA GeForce RTX 4090"  # 24GB Wan5B screen
# export RUNPOD_GPU_ID="NVIDIA RTX A5000"         # cheapest 24GB
```

## One-shot from your laptop

```bash
export RUNPOD_API_KEY=...
export GH_TOKEN=...          # GitHub PAT with repo read on jepa-imagine
export HF_TOKEN=...          # Hugging Face token with access to facebook/jepa-wms
export RUNPOD_DATACENTER=US-KS-2   # first time only
# optional if weights are not under pretrained_encoders/dinov3/:
# export DINOV3_VITL_URL='...'

bash scripts/runpod_provision.sh --smoke
```

This will:

1. Install/configure `runpodctl` if needed
2. Create or reuse the `jepa-imagine` network volume
3. Launch a Secure Cloud GPU pod with the volume at `/workspace` and wait for SSH
4. Upload local DINOv3 weights when present
5. Clone the private repo, run `runpod_bootstrap.sh`, then `runpod_preflight.sh`
6. With `--smoke`, run the SVD path-planning smoke eval

## Volume layout

```text
/workspace/
  jepa-imagine/           # git clone (code + public submodules)
  conda_envs/jepa-wms/    # persistent Python env
  caches/                 # uv, pip, Hugging Face, Torch Hub
  datasets/               # JEPAWM_DSET (RoboCasa HDF5)
  checkpoints/            # jepa_wm_droid.pth.tar (~2.6GB)
  pretrained_encoders/    # DINOv3 weights under dinov3/
  logs/                   # JEPAWM_LOGS
  robocasa_assets/        # ~20GB kitchen assets (symlinked to ~/.robocasa)
```

## Manual / later pods (same volume)

```bash
bash /workspace/jepa-imagine/scripts/runpod_bootstrap.sh   # fast no-op if fingerprint matches
bash /workspace/jepa-imagine/scripts/runpod_preflight.sh
source /workspace/jepa-imagine/scripts/runpod_env.sh
bash /workspace/jepa-imagine/scripts/runpod_run_eval.sh smoke
```

## Eval presets

Ablations default to **8 episodes**. Paper CEM stays **15 iterations × 300 samples**. `decode_each_iteration` is **off** for paper-expert and all generated-goal path-planning wrappers.

| Preset | What |
|---|---|
| `smoke` | Tiny CEM + SVD path-planning (GPU e2e check) |
| `model-compare` | Compare-only 8 eps; pass `--video-model-profile …` |
| `prompt-compare-{default,terse,outcome,contact,physics,camera_lock,spatial,negative_heavy}` | Compare-only; rank by `vjepa2_dtw_cosine_distance` |
| `prompt-{same variants}` | Paper CEM planning with that prompt frozen (`look_ahead: -1`) |
| `paper-expert` | Expert-goal JEPA-WM place CEM (decode off, 8 eps) |
| `runpod` / `paper` | Generated-goal paper CEM, final frame (8 eps) |
| `lookahead{5,10,20}` | Paper CEM + advance-when-close look-ahead (8 eps, decode off) |
| `compare` | Tiny SVD compare-only |

### Recommended sweep order

1. **Model screen** (compare-only, fixed prompt/seed/subtask=`place`):
   `wan22_ti2v_5b`, `wan22_ti2v_5b_quality`, `ltx_video_098`, `cogvideox_5b_i2v`, `cosmos_predict2_2b_480p` (+ optional `wan22_i2v_a14b` / Hunyuan on 48GB+).
2. **Prompt screen** (freeze best model): `prompt-compare-*` → pick lowest DTW.
3. **`paper-expert`** baseline (same CEM).
4. **Generated-goal** `runpod` with frozen prompt (`look_ahead: -1`).
5. **Look-ahead** `lookahead5|10|20` — report simulator success, not DTW.

Examples:

```bash
# Model screen
bash scripts/runpod_run_eval.sh model-compare --video-model-profile wan22_ti2v_5b
bash scripts/runpod_run_eval.sh model-compare --video-model-profile cosmos_predict2_2b_480p

# Prompt ablation screen
bash scripts/runpod_run_eval.sh prompt-compare-outcome --video-model-profile wan22_ti2v_5b
bash scripts/runpod_run_eval.sh prompt-compare-physics --video-model-profile wan22_ti2v_5b
bash scripts/runpod_run_eval.sh prompt-compare-camera_lock --video-model-profile wan22_ti2v_5b

# Paper expert + generated-goal + look-ahead (all 8 eps, decode off, paper CEM)
bash scripts/runpod_run_eval.sh paper-expert
bash scripts/runpod_run_eval.sh runpod --video-model-profile wan22_ti2v_5b
bash scripts/runpod_run_eval.sh lookahead20 --video-model-profile wan22_ti2v_5b
```

## Knobs (what they mean; what to freeze)

| Knob | Meaning | Ablation rule |
|---|---|---|
| **guidance / steps** | `guidance_scale` = how hard the sampler follows the text (and negatives). `num_inference_steps` = denoising iterations (quality vs time). | Screen with fixed model profiles (`*_quality` / `*_fast`); do not retune mid look-ahead sweep. |
| **resolution / frames** | `width`×`height` and `num_frames` set clip detail and length (goal schedule indexes these frames). | Keep fixed once a model profile is chosen so look-ahead indices stay comparable. |
| **CEM budget** | Paper place planner is **15×300** elites. | **Keep fixed** for fair expert vs generated-goal vs look-ahead baselines. Smoke configs only use tiny CEM. |
| **subtask** | `place` vs `reach-pick-place` etc. Changes both the expert slice and the prompt stage. | Default ablations use **`place`**. Full stack is a separate experiment (`--video-subtask`). |

## Prompt ablation metric

Primary score in `summary.json`:

- `vjepa2_dtw_cosine_distance` (also mirrored as `prompt_ablation_score`)
- Lower is better
- Uniformly samples expert/generated frames, embeds each with V-JEPA (2-frame tubelets), then classical **DTW** over cosine distances so speed/phase offsets do not dominate
- Legacy whole-clip `vjepa2_video_embedding_cosine_distance` is still reported

Decision metric after prompt freeze: simulator **`path_following_success_rate`**.

## Caching behavior

| What | Where | Reinstalled when? |
|---|---|---|
| Conda env | `/workspace/conda_envs/jepa-wms` | Only if missing |
| pip/uv wheels | `/workspace/caches/{pip,uv}` | Reused every install |
| HF / Torch Hub | `/workspace/caches/{huggingface,torch}` | Reused |
| Fingerprint stamp | `/workspace/.jepa_imagine_bootstrap_stamp` | Pip install skipped if stamp matches |

Force a clean Python reinstall:

```bash
rm /workspace/.jepa_imagine_bootstrap_stamp
bash /workspace/jepa-imagine/scripts/runpod_bootstrap.sh
```

## Notes

- Headless rendering uses `MUJOCO_GL=egl` (set by `runpod_env.sh`).
- Keep `macros.py` uncommitted — always regenerate via `setup_macros.py`.
- Checkpoint downloads are size-checked (≥1GB) so a truncated wget cannot silently pass.
- DINOv3 code is cloned from `facebookresearch/dinov3` into `$JEPAWM_HOME/dinov3` (required by the local hub loader).
