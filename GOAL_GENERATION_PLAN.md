# Goal Generation Plan

Goal: generate the goal observation with a video model, while using the expert final state only as a grounding signal for the target/success condition.

Core idea:
- the video model produces the visual goal, not the full state target
- the expert final state is still useful as a fallback/grounding signal because it gives a valid success criterion when the generated video is imperfect
- the generated goal must still fit the same interface as normal goal observations

Where it matters:
- [evals/simu_env_planning/planning/plan_evaluator.py](evals/simu_env_planning/planning/plan_evaluator.py)
- `PlanEvaluator.set_episode()` builds `init_obs`, `goal_obs`, `expert_obses`
- `PlanEvaluator.eval()` calls `agent.set_goal(...)`

Current target path:
1. confirm expert goal baseline works
2. add an explicit `imagine` / generative goal branch
3. generate a goal observation with the right shape and dtype
4. ensure `prepare_obs(...)` and `agent.set_goal(...)` accept it
5. run a short eval to check logs, distances, and success metrics

Rules:
- do not break the planner contract: `goal_obs["visual"]` and `goal_obs["proprio"]` must match the model input shape
- default to expert final state if generation is unstable or mismatched
- keep the first implementation simple; do not redesign the planner before the integration works

Checkpoint list:
- [ ] expert final observation is a valid goal
- [ ] expert final state is stored as `self.state_g`
- [ ] generated goal has correct visual/proprio shape
- [ ] `agent.set_goal(...)` accepts it
- [ ] eval loop runs end-to-end with generated goal
- [ ] metrics remain interpretable against expert baseline

Definition of done:
- generative goal path runs without crashing
- goal observation matches expected schema
- expert final state remains the stable anchor
- planner evaluates against a valid generated goal
