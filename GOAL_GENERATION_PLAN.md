# Goal Generation Plan

Goal: evaluate pretrained image-and-text-to-video models as robot task imagers, then use generated video as the goal observation for V-JEPA world-model planning — aiming for paper-comparable RoboCasa results without expert demonstration images as goals.

## Phase 1: Expert-vs-Generated Comparison — DONE

RoboCasa PnP comparison eval + shared `video_generation` config:

1. sample an expert trajectory and its initial simulator state
2. restore that state in RoboCasa and render the conditioning image
3. build a prompt from the task and subtask (YAML-templated)
4. generate video from simulator image + prompt only (expert frames are references, not model inputs)
5. compare generated vs demonstration: side-by-side MP4s + metrics

Config: `jepa-wms/configs/video_generation/robocasa_pnp.yaml`  
Docs: `jepa-wms/evals/video_generation/README.md`

## Phase 2: Generated-Goal Planning — DONE (final-frame only)

`video_generation_path_planning` runs comparison then plans toward the last generated frame via `PlanEvaluator.eval(..., episode_override=...)`.

- Wrapper: `configs/evals/video_generation_path_planning/robocasa_pnp.yaml`
- Smoke planner overrides: `robocasa_pnp_planning_smoke.yaml`
- Goal selection: `select_generated_goal_frame()` → currently `generated_frames[-1]`

Still open relative to the stricter Phase 2 rules:

- planning still loads the dataset for start sampling and action/proprio dims / normalization stats
- generated-goal mode is not yet proven with dataset access fully disabled

## Phase 3: Experimentation & Quality — NEXT

1. Fine-tune generation prompts for usable goal poses (YAML prompt ablations)
2. YAML-configurable intermediate-frame goals (e.g. target frame at horizon H, not only endpoint)
3. Keep experiments YAML-composable: generation / planning / eval wrapper as separate files
4. RunPod paper-budget sweeps with stronger video models; local SVD/smoke is pipeline-only
5. Match or approach paper success rates on the same RoboCasa evals

## Verification

- [ ] One-episode comparison: inspect conditioning, expert, generated, side-by-side
- [ ] Metrics/metadata written per episode and aggregate
- [ ] Same starts/seeds across model profiles
- [ ] End-to-end generated-goal smoke path (tiny CEM) completes
- [ ] Generated-goal eval with dataset access disabled for goaling
- [ ] Simulator success remains environment-derived
- [ ] Intermediate-frame goal selection configurable from YAML
- [ ] Paper-budget RunPod results vs expert-goal baseline
