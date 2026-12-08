#!/usr/bin/env bash
# Launch a JEPA Imagine eval on RunPod after bootstrap.
#
# Usage:
#   bash scripts/runpod_run_eval.sh smoke
#   bash scripts/runpod_run_eval.sh runpod --video-model-profile wan22_ti2v_5b
#   bash scripts/runpod_run_eval.sh compare --video-model-profile svd --eval-episodes 1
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
  compare)
    FNAME="configs/video_generation/robocasa_pnp.yaml"
    EXTRA=(--debug --eval-episodes 1 --video-model-profile svd)
    ;;
  --fname)
    FNAME="${1:?missing config path after --fname}"
    shift
    EXTRA=()
    ;;
  *)
    # Treat first arg as a config path.
    FNAME="$PRESET"
    EXTRA=()
    ;;
esac

echo "Running: python -m evals.main --fname $FNAME ${EXTRA[*]:-} $*"
exec python -m evals.main --fname "$FNAME" "${EXTRA[@]}" "$@"
