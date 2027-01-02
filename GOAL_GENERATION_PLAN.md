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

## Ideas for Later (not scheduled)

### Impossible-task prompts

Ask for something the scene cannot satisfy, e.g. pick up an object that is not on the counter, or place
into a fixture that is not there. A good imaginer should leave the scene alone (or show a failed search)
instead of inventing a fake object in view. Worth a rating flag ("hallucinated object") and a small
fixed set of impossible prompts per task. It is a safety property for planning too: a hallucinated goal
frame sends the planner toward a state that cannot exist.

### Dropping the single fixed external camera

Failure seen in the counter-to-X screen: models finish the task off-camera (e.g. the cabinet is barely in
view), which defeats imagination as a goal source. Options to get rid of the camera requirement:

- **Robot-mounted 360° camera.** Render an equirectangular view from a camera on the robot base, so the
  destination is always somewhere in view regardless of placement.
- **Six cardinal views instead of one.** From that 360° camera (or directly from MuJoCo, since views can be
  rendered artificially from the robot's pose), render 6 perspective views (front/back/left/right/up/down,
  a cube map). Generate video per view, or one tiled video.
- **Planning question (open).** The world model is trained on one external view. Options: plan in the view
  that contains the destination; plan with a multi-view objective (sum of per-view latent distances);
  or encode the cube map as one tiled frame. Each needs the WM to see that camera layout in training or
  fine-tuning.
- **World-model extrapolation (later).** Combine with a WorldLabs-style 3D world model that extrapolates
  the scene beyond the frame, so off-frame destinations can still be imagined consistently.

## Verification

- [ ] One-episode comparison: inspect conditioning, expert, generated, side-by-side
- [ ] Metrics/metadata written per episode and aggregate
- [ ] Same starts/seeds across model profiles
- [ ] End-to-end generated-goal smoke path (tiny CEM) completes
- [ ] Generated-goal eval with dataset access disabled for goaling
- [ ] Simulator success remains environment-derived
- [ ] Intermediate-frame goal selection configurable from YAML
- [ ] Paper-budget RunPod results vs expert-goal baseline
