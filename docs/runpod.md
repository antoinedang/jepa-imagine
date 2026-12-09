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

Optional: `RUNPOD_GPU_ID` (default `NVIDIA A100 80GB PCIe`), `RUNPOD_VOLUME_ID` to reuse a volume.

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

| Preset | What |
|---|---|
| `smoke` | Tiny CEM + SVD path-planning (GPU e2e check) |
| `prompt-compare-{default,terse,outcome,contact}` | Compare-only; rank prompts by `vjepa2_dtw_cosine_distance` |
| `prompt-{default,terse,outcome,contact}` | Paper CEM planning with that prompt frozen (`look_ahead: -1`) |
| `paper-expert` | Reproduce expert-goal JEPA-WM place CEM (portable ckpt) |
| `runpod` / `paper` | Generated-goal paper CEM (8 episodes) |
| `compare` | Tiny SVD compare-only |

Examples:

```bash
# Prompt ablation screen (minimize DTW V-JEPA distance vs expert)
bash scripts/runpod_run_eval.sh prompt-compare-outcome --video-model-profile wan22_ti2v_5b
bash scripts/runpod_run_eval.sh prompt-compare-contact --video-model-profile wan22_ti2v_5b

# Paper expert baseline
bash scripts/runpod_run_eval.sh paper-expert --eval-episodes 8

# Generated-goal paper budget
bash scripts/runpod_run_eval.sh runpod --video-model-profile wan22_ti2v_5b
```

## Prompt ablation metric

Primary score in `summary.json`:

- `vjepa2_dtw_cosine_distance` (also mirrored as `prompt_ablation_score`)
- Lower is better
- Uniformly samples expert/generated frames, embeds each with V-JEPA (2-frame tubelets), then classical **DTW** over cosine distances so speed/phase offsets do not dominate
- Legacy whole-clip `vjepa2_video_embedding_cosine_distance` is still reported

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
