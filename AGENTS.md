# JEPA Imagine — agent notes

Concise map for humans and agents working in this repo. Prefer YAML sweeps over code changes.

## North star

Match or beat the V-JEPA world-model paper’s RoboCasa planning results, but replace **expert demonstration goal images** with frames from a video model that imagines the task.

## Layout

| Path | Role |
| --- | --- |
| Parent `jepa-imagine` | Glue: setup, viz wrapper, plans, agent notes. Private: `https://github.com/antoinedang/jepa-imagine` |
| `jepa-wms/` | Fork of facebookresearch/jepa-wms. **All new eval/generation code lives here.** |
| `robocasa/`, `robosuite/` | Personal forks (local sim patches). Rarely touched for imagine work. |

Core imagine code:

- `jepa-wms/evals/video_generation/` — Diffusers generator + `prompts.py`
- `jepa-wms/evals/video_generation_compare/` — expert vs generated comparison
- `jepa-wms/evals/video_generation_path_planning/` — generate then plan toward generated goal
- Configs: `jepa-wms/configs/video_generation/`, `jepa-wms/configs/evals/video_generation_path_planning/`

Also useful: `GOAL_GENERATION_PLAN.md`, `.cursor/rules/jepa-imagine-project.mdc`, `setup.sh`, `visualize_robocasa_one_trajectory.py`.

## Remotes / backup

All four remotes are Antoine’s personal GitHub and are pushed (as of last audit):

- Parent: `antoinedang/jepa-imagine` (**private**)
- Submodules: `antoinedang/jepa-wms`, `antoinedang/robocasa`, `antoinedang/robosuite` (public forks)

After cloning the parent: `git submodule update --init --recursive`. Submodule checkouts are detached at the parent’s pinned SHAs; that is expected.

When changing imagine code: commit + push in `jepa-wms` first, then bump the parent submodule pointer and push the parent.

## Env setup

From repo root, follow `setup.sh` (uv + conda env `jepa-wms`, install submodules editable, download RoboCasa assets/data). Required env vars (also written by setup):

```bash
export JEPAWM_HOME=<repo-root>
export JEPAWM_DSET=$JEPAWM_HOME/datasets
export JEPAWM_LOGS=$JEPAWM_HOME/logs
export JEPAWM_CKPT=$JEPAWM_HOME/checkpoints          # optional
export JEPAWM_OSSCKPT=$JEPAWM_HOME/pretrained_encoders  # optional
```

Video models: from `jepa-wms`, `pip install -e '.[video-generation]'`.

Run evals from **`jepa-wms`** with those env vars set. CUDA is required for generated-goal path planning (`GC_Agent`).

## Entrypoints

```bash
cd jepa-wms

# Expert vs generated comparison (SVD = local smoke; ignores text prompt)
python -m evals.main \
  --fname configs/video_generation/robocasa_pnp.yaml \
  --debug --eval-episodes 1 --video-model-profile svd

# Generate + plan toward generated goal (wrapper already uses tiny CEM smoke planner)
python -m evals.main \
  --fname configs/evals/video_generation_path_planning/robocasa_pnp.yaml \
  --debug
```

CLI overrides: `--video-model-profile`, `--video-subtask`, `--eval-episodes`, `--folder`.

Expert-goal V-JEPA planning (baseline, no generation) still goes through `visualize_robocasa_one_trajectory.py` / `configs/evals/simu_env_planning/...` — see root `README.md`.

## Config conventions

Keep three layers independent and swap by path:

1. **Generation** — `configs/video_generation/robocasa_pnp.yaml` (profiles, prompt, comparison metrics, demo sampling)
2. **Planning** — e.g. `configs/evals/video_generation_path_planning/robocasa_pnp_planning_smoke.yaml` (layers paper place CEM via `base_config`)
3. **Wrapper** — `configs/evals/video_generation_path_planning/robocasa_pnp.yaml` sets `eval_name`, `generation_config`, `planning_config`, seed/episodes

Task, subtask, camera, and RGB/`obs_concat_channels` must match between generation and planning configs (validated in code).

Prompt ablations: copy the generation YAML, change only `video_generation.prompt.prompt_template` (and related description maps); keep seed, episodes, and profile fixed.

Profiles today: `svd`, `cogvideox_5b_i2v` (YAML default), `wan22_ti2v_5b`, `wan22_i2v_a14b`, `ltx_video_098`.

## Status — done

- Video generation via Diffusers adapters (`evals/video_generation/generator.py`)
- Expert-vs-generated comparison (`video_generation_compare`): side-by-side MP4s, pixel MSE/PSNR, optional LPIPS, V-JEPA2 embedding distance
- YAML-templated prompts (`evals/video_generation/prompts.py`)
- Generated-goal planning (`video_generation_path_planning`): last generated frame → `PlanEvaluator.eval(..., episode_override=...)` → CEM
- Artifacts: `generated_goal.png`, `robot_path_following.mp4`, three-panel `side_by_side_with_path_following.mp4`, metrics JSON/CSV
- Smoke planner overrides in `robocasa_pnp_planning_smoke.yaml` (2 CEM iters / 4 samples / 12 steps)
- Unit tests: `jepa-wms/tests/test_video_generation.py`

## Status — not done / next

1. **Prompt fine-tuning** for usable goal poses (YAML `prompt_template` copies; fixed seed/episodes/profile)
2. **Configurable intermediate-frame goals** — `select_generated_goal_frame()` hardcodes `generated_frames[-1]` (`goal_frame_strategy: "last"` in metadata); make offset / horizon YAML-configurable (e.g. +20)
3. **Paper-budget RunPod evals** with stronger video models; local SVD/smoke is pipeline-only
4. **Stricter expert-free planning** — still loads HDF5 for start sampling and planner action/proprio dims / norm stats; Phase 2 ideal is no dataset at goaling runtime
5. Keep generation / planning / wrapper YAMLs easy to swap (architecture already supports this; preserve it in sweeps)

## Guardrails

- Do **not** silently fall back from generated goals to expert goals (`episode_override` path builds `goal_obs` from `generated_goal_frame` only)
- Simulator success stays environment-derived
- Preserve planner `goal_obs` shape/contract (`prepare_obs` / `agent.set_goal`)
- Prefer config changes over code for experiment sweeps

## Gotchas

- Fresh clones leave submodule dirs empty until `git submodule update --init --recursive`.
- `evals/video_generation/README.md` mentions `robocasa_pnp_smoke.yaml`; that wrapper **does not exist**. Use `robocasa_pnp.yaml` (it already points at the smoke planning YAML).
- SVD is image-conditioned only; it does **not** test instruction following.
- Default generation profile in YAML is CogVideoX, not SVD — pass `--video-model-profile svd` for laptop smoke.
- Path planning requires CUDA; comparison-only can be lighter depending on profile offload settings.
- Planning still depends on the RoboCasa dataset even in generated-goal mode (starts + dims/stats).
- Parent repo is private; share access explicitly if another account needs clone.
- Do not commit large assets under `datasets/`, `logs/`, `checkpoints/`, `pretrained_encoders/` (gitignored).
