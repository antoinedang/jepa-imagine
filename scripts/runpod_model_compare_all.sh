#!/usr/bin/env bash
# Run the local-model compare screen, one profile per process, resumable across pods.
#
# Launch detached so an SSH drop cannot kill it:
#   nohup bash scripts/runpod_model_compare_all.sh [--smoke] [--timeout 3h] \
#     [--tasks cab,sink,microwave,stove] [--prompts baseline,timeline] [--episodes N] [profiles...] \
#     > /workspace/logs/model_compare_all.out 2>&1 < /dev/null &
#
# Each profile runs in its own Python process: a crash/OOM/timeout marks that profile
# failed and the loop moves on. Profiles with a `.done` marker are skipped on re-run,
# and generated videos are reused from the volume cache, so a restart only redoes work
# that never finished.
set -uo pipefail
exec </dev/null

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

RUN_SMOKE=0
TIMEOUT="3h"
EPHEMERAL_HF_CACHE=""
TASKS=""
EPISODES=""
PROMPTS=""
PROFILES=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --smoke) RUN_SMOKE=1; shift ;;
    --timeout) TIMEOUT="${2:?}"; shift 2 ;;
    # Comma list of configs/video_generation/counter_to_x/<task>.yaml (e.g. cab,sink,microwave,stove);
    # each (profile, task) is its own resumable unit. Omit for the PnPCounterTop model-compare preset.
    --tasks) TASKS="${2:?}"; shift 2 ;;
    --episodes) EPISODES="${2:?}"; shift 2 ;;
    # Comma list of configs/video_generation/counter_to_x/prompts/<variant>.yaml overlays (needs --tasks);
    # each (profile, task, variant) is its own resumable unit.
    --prompts) PROMPTS="${2:?}"; shift 2 ;;
    # Download model weights to this (container-disk) dir and delete them after each profile,
    # for models too large to keep on the network volume.
    --ephemeral-hf-cache) EPHEMERAL_HF_CACHE="${2:?}"; shift 2 ;;
    *) PROFILES+=("$1"); shift ;;
  esac
done
if [[ ${#PROFILES[@]} -eq 0 ]]; then
  PROFILES=(wan22_ti2v_5b wan22_ti2v_5b_quality ltx_video_098 cogvideox_5b_i2v cosmos_predict2_2b_480p)
fi

ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }
say() { echo "[$(ts)] $*"; }

# shellcheck disable=SC1091
source "$SCRIPT_DIR/runpod_env.sh" >/dev/null
STATUS_DIR="$JEPAWM_LOGS/model_compare_status"
mkdir -p "$STATUS_DIR"

if [[ "$RUN_SMOKE" == 1 ]]; then
  say "==== SMOKE ===="
  if ! bash "$SCRIPT_DIR/runpod_smoke.sh"; then
    say "==== SMOKE FAILED — not starting model compare ===="
    exit 1
  fi
else
  # Always re-run bootstrap: a git checkout/reset of robocasa replaces the asset symlinks
  # (e.g. fixtures/) with tracked dirs that lack the gitignored meshes.
  say "==== BOOTSTRAP + PREFLIGHT ===="
  if ! timeout --foreground -v 900 bash "$SCRIPT_DIR/runpod_bootstrap.sh" \
    || ! bash "$SCRIPT_DIR/runpod_preflight.sh"; then
    say "==== BOOTSTRAP/PREFLIGHT FAILED — not starting model compare ===="
    exit 1
  fi
fi

cd "$ROOT/jepa-wms"
if [[ -n "$EPHEMERAL_HF_CACHE" ]]; then
  mkdir -p "$EPHEMERAL_HF_CACHE"
  export HF_HUB_CACHE="$EPHEMERAL_HF_CACHE"
  say "Model weights go to ephemeral HF cache $HF_HUB_CACHE ($(df -h --output=avail "$HF_HUB_CACHE" | tail -1) free)"
fi
fail=0
IFS=',' read -r -a TASK_LIST <<<"${TASKS:-_}"
IFS=',' read -r -a PROMPT_LIST <<<"${PROMPTS:-_}"
if [[ -n "$PROMPTS" && -z "$TASKS" ]]; then
  say "--prompts needs --tasks"; exit 2
fi
for variant in "${PROMPT_LIST[@]}"; do
  if [[ "$variant" != "_" && ! -f "$ROOT/jepa-wms/configs/video_generation/counter_to_x/prompts/${variant}.yaml" ]]; then
    say "Unknown prompt variant $variant"; exit 2
  fi
done
for p in "${PROFILES[@]}"; do
  for task in "${TASK_LIST[@]}"; do
  for variant in "${PROMPT_LIST[@]}"; do
  unit="$p"
  eval_args=(model-compare --video-model-profile "$p")
  if [[ "$task" != "_" ]]; then
    unit="${p}@${task}"
    eval_args=(--fname "configs/video_generation/counter_to_x/${task}.yaml" --debug --video-model-profile "$p")
  fi
  if [[ "$variant" != "_" ]]; then
    unit="${unit}@${variant}"
    eval_args+=(--overlay "configs/video_generation/counter_to_x/prompts/${variant}.yaml")
  fi
  [[ -n "$EPISODES" ]] && eval_args+=(--eval-episodes "$EPISODES")
  if [[ -f "$STATUS_DIR/$unit.done" ]]; then
    say "==== MODEL_COMPARE_SKIP $unit (already done: $(cat "$STATUS_DIR/$unit.done")) ===="
    continue
  fi
  rm -f "$STATUS_DIR/$unit.fail"
  ts > "$STATUS_DIR/$unit.running"
  console="$JEPAWM_LOGS/model_compare_${unit}.console.log"
  say "==== MODEL_COMPARE_START $unit (timeout $TIMEOUT) log=$console ===="
  timeout --foreground -v "$TIMEOUT" \
    bash "$SCRIPT_DIR/runpod_run_eval.sh" "${eval_args[@]}" >"$console" 2>&1
  rc=$?
  rm -f "$STATUS_DIR/$unit.running"
  run_dir="$(grep -oE 'Saved video-generation comparison to [^ ]+' "$console" | tail -1 | awk '{print $NF}')"
  if [[ $rc -eq 0 ]]; then
    echo "$(ts) $run_dir" > "$STATUS_DIR/$unit.done"
    say "==== MODEL_COMPARE_DONE $unit $run_dir ===="
  else
    echo "$(ts) rc=$rc" > "$STATUS_DIR/$unit.fail"
    say "==== MODEL_COMPARE_FAIL $unit rc=$rc (124=timeout); tail: ===="
    tail -n 20 "$console"
    fail=1
  fi
  done
  done
  # Weights are deleted only after every task of this profile, so they download once per profile.
  if [[ -n "$EPHEMERAL_HF_CACHE" ]]; then
    # Xet downloads leave a top-level blobs/ dir that models--* globbing misses.
    find "${EPHEMERAL_HF_CACHE:?}" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
  fi
done
say "==== ALL_MODEL_COMPARES_DONE fail=$fail ===="
exit "$fail"
