# JEPA Imagine

This workspace combines V-JEPA world-model planning with RoboCasa simulation and trajectory visualization. See [setup.sh](setup.sh) for local/WSL setup, and [docs/runpod.md](docs/runpod.md) for RunPod (Network Volume + cached conda env).

## RoboCasa Playback

Save expert dataset playback as a video:

```bash
python visualize_robocasa_one_trajectory.py --agent expert --n 1
```

## VJEPA Local Screening

The original evaluation YAML is configured for 15 CEM iterations, 300 candidates, a 60-step episode, and `action_skip: 5`. With one planned action repeated across five environment steps, that is up to 12 planning calls per episode. At the observed rate of about 271 seconds per model rollout step, one planning call is about 3 hours 23 minutes and one full episode about 40 hours 39 minutes. These are rough estimates; hardware, plots, and setup affect runtime.

### Pipeline Smoke Test

This uses the evaluator's built-in quick-debug overrides (2 iterations, 2 candidates, one episode). Run from `jepa-wms`:

```bash
conda activate jepa-wms
cd jepa-wms
python -m evals.main \
  --fname configs/evals/simu_env_planning/rcasa_custom/jepa-wm/place_L2_cem_sourcedset_H3_nas1_maxnorm005_scaleact_repeat5_fskip5_max60_ctxt2.yaml \
  --debug --devices cuda:0 --eval-episodes 1 --quick-preview
```

This checks model loading, simulator rollout, and output generation. It is not a performance evaluation.

### Five-Episode Pilot

The dedicated [local screening config](jepa-wms/configs/evals/simu_env_planning/rcasa_custom/jepa-wm/place_L2_cem_sourcedset_H3_nas1_maxnorm005_scaleact_repeat5_fskip5_max60_ctxt2_local_screen.yaml) keeps the original checkpoint, task, horizon, and action skip, but reduces CEM to 3 iterations, 32 candidates, and 8 elites. It evaluates five episodes, stops after success, and keeps optional plots enabled. Results use a separate directory under `${JEPAWM_LOGS}/robocasa_local_screen`.

The visualization wrapper defaults to `/mnt/c/Users/antoi/Documents/Projects/Git/jepa-imagine/jepa_wm_droid.pth.tar` for every VJEPA config. Override it with `--checkpoint`; provide a local path or a URL. Relative local paths are resolved from the workspace root or `jepa-wms`.

Run from the workspace root:

```bash
conda activate jepa-wms
python visualize_robocasa_one_trajectory.py \
  --agent vjepa \
  --eval-config configs/evals/simu_env_planning/rcasa_custom/jepa-wm/place_L2_cem_sourcedset_H3_nas1_maxnorm005_scaleact_repeat5_fskip5_max60_ctxt2_local_screen.yaml \
  --n 5 --device cuda:0
```

To choose a different local checkpoint, add `--checkpoint checkpoints/another-model.pth.tar`.

To time one pilot episode before running all five, change `--n 5` to `--n 1`. A small pilot is directional evidence only; use the original evaluation budget for benchmark-quality results. Optional plots add runtime and disk I/O.

## Full Evaluation

The original YAML specifies 32 episodes. To run all of them, pass `--n 32` because the visualization wrapper's default is one episode:

```bash
python visualize_robocasa_one_trajectory.py \
  --agent vjepa \
  --eval-config configs/evals/simu_env_planning/rcasa_custom/jepa-wm/place_L2_cem_sourcedset_H3_nas1_maxnorm005_scaleact_repeat5_fskip5_max60_ctxt2.yaml \
  --n 32 --device cuda:0
```

At the observed laptop rate, the full original budget could take on the order of 54 days. Use a faster GPU for that run and benchmark one episode first.
