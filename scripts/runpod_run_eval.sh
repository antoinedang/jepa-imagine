#!/usr/bin/env bash
# Launch a JEPA Imagine eval on Runpod after bootstrap.
#
# Usage:
#   bash scripts/runpod_run_eval.sh smoke
#   bash scripts/runpod_run_eval.sh prompt-compare-outcome --video-model-profile wan22_ti2v_5b
#   bash scripts/runpod_run_eval.sh paper-expert
#   bash scripts/runpod_run_eval.sh lookahead20 --video-model-profile wan22_ti2v_5b
#   bash scripts/runpod_run_eval.sh runpod --video-model-profile wan22_ti2v_5b
#   bash scripts/runpod_run_eval.sh --fname configs/evals/.../custom.yaml
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/runpod_env.sh"

cd "$JEPAWM_HOME/jepa-wms"
python setup_macros.py >/dev/null

PRESET="${1:-smoke}"
shift || true

case "$PRESET" in
  smoke)
    FNAME="configs/evals/video_generation_path_planning/robocasa_pnp.yaml"
    EXTRA=(--debug --eval-episodes 1 --video-model-profile svd)
    ;;
  runpod|paper)
    FNAME="configs/evals/video_generation_path_planning/robocasa_pnp_runpod.yaml"
    EXTRA=(--debug)
    ;;
  paper-expert)
    # Reproduce JEPA-WM paper-style expert-goal planning (portable ckpt); decode off; 8 eps.
    FNAME="configs/evals/simu_env_planning/rcasa_custom/jepa-wm/place_paper_expert_runpod.yaml"
    EXTRA=(--debug)
    ;;
  compare)
    FNAME="configs/video_generation/robocasa_pnp.yaml"
    EXTRA=(--debug --eval-episodes 1 --video-model-profile svd)
    ;;
  model-compare)
    # Compare-only model screen (override profile on CLI).
    FNAME="configs/video_generation/robocasa_pnp.yaml"
    EXTRA=(--debug --eval-episodes 8)
    ;;
  prompt-compare-default|prompt-compare-terse|prompt-compare-outcome|prompt-compare-contact|prompt-compare-physics|prompt-compare-camera_lock|prompt-compare-spatial|prompt-compare-negative_heavy)
    VARIANT="${PRESET#prompt-compare-}"
    FNAME="configs/video_generation/prompts/robocasa_pnp_compare_${VARIANT}.yaml"
    EXTRA=(--debug)
    ;;
  prompt-default|prompt-terse|prompt-outcome|prompt-contact|prompt-physics|prompt-camera_lock|prompt-spatial|prompt-negative_heavy)
    # Full planning wrappers with a frozen prompt (final-frame goals, paper CEM, decode off).
    FNAME="configs/evals/video_generation_path_planning/robocasa_pnp_${PRESET/-/_}.yaml"
    EXTRA=(--debug)
    ;;
  lookahead5|lookahead10|lookahead20)
    FNAME="configs/evals/video_generation_path_planning/robocasa_pnp_${PRESET}.yaml"
    EXTRA=(--debug)
    ;;
  --fname)
    FNAME="${1:?missing config path after --fname}"
    shift
    EXTRA=()
    ;;
  *)
    FNAME="$PRESET"
    EXTRA=()
    ;;
esac

echo "Running: python -m evals.main --fname $FNAME ${EXTRA[*]:-} $*"
exec python -m evals.main --fname "$FNAME" "${EXTRA[@]}" "$@"
