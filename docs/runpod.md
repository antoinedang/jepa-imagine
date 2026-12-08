# RunPod deploy (plan A)

Stock **PyTorch** template + **Network Volume** + git clone. The conda env and download caches live on the volume so a new pod skips reinstall when deps have not changed.

## Volume layout

Mount your Network Volume at `/workspace` (RunPod default):

```text
/workspace/
  jepa-imagine/           # git clone (code)
  conda_envs/jepa-wms/    # persistent Python env
  caches/                 # uv, pip, Hugging Face, Torch Hub
  datasets/               # JEPAWM_DSET
  checkpoints/            # jepa_wm_droid.pth.tar
  pretrained_encoders/    # DINOv3 etc.
  logs/                   # JEPAWM_LOGS
  robocasa_assets/        # ~20GB kitchen assets (symlinked to ~/.robocasa)
```

## One-time / first pod

1. Create a Network Volume and attach it when launching a GPU pod (PyTorch template, CUDA).
2. In the web terminal:

```bash
git clone --recurse-submodules https://github.com/antoinedang/jepa-imagine.git /workspace/jepa-imagine
bash /workspace/jepa-imagine/scripts/runpod_bootstrap.sh
```

Bootstrap will:

- create `conda_envs/jepa-wms` on the volume if missing
- install packages only when the dependency fingerprint changes
- download RoboCasa kitchen assets, eval data, and the JEPA-WM DROID checkpoint onto the volume when absent
- regenerate `jepa-wms/macros.py` from `JEPAWM_*`

## Later pods (same volume)

```bash
bash /workspace/jepa-imagine/scripts/runpod_bootstrap.sh   # fast no-op if fingerprint matches
source /workspace/jepa-imagine/scripts/runpod_env.sh
bash /workspace/jepa-imagine/scripts/runpod_run_eval.sh smoke
```

Paper-budget path planning (change profile as needed):

```bash
bash /workspace/jepa-imagine/scripts/runpod_run_eval.sh runpod \
  --video-model-profile wan22_ti2v_5b
```

Presets:

| Preset | Config |
|---|---|
| `smoke` | tiny CEM + SVD (pipeline check) |
| `runpod` / `paper` | `robocasa_pnp_runpod.yaml` (full place CEM, 8 episodes) |
| `compare` | video vs expert comparison only |

## Caching behavior

| What | Where | Reinstalled when? |
|---|---|---|
| Conda env | `/workspace/conda_envs/jepa-wms` | Only if missing |
| pip/uv wheels | `/workspace/caches/{pip,uv}` | Reused every install |
| HF / Torch Hub | `/workspace/caches/{huggingface,torch}` | Reused |
| Fingerprint stamp | `/workspace/.jepa_imagine_bootstrap_stamp` | Pip install skipped if stamp matches `pyproject.toml` / setup files / bootstrap script |

Force a clean Python reinstall:

```bash
rm /workspace/.jepa_imagine_bootstrap_stamp
bash /workspace/jepa-imagine/scripts/runpod_bootstrap.sh
```

## Notes

- Headless rendering uses `MUJOCO_GL=egl` (set by `runpod_env.sh`).
- DINOv3 weights may still need a one-time manual download into `pretrained_encoders/dinov3/` depending on hub vs local load paths.
- Unit tests are local/WSL; treat the first `smoke` RunPod job as the GPU e2e check.
- Keep `macros.py` uncommitted — always regenerate on the pod via `setup_macros.py`.
