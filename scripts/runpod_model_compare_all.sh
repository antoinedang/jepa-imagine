#!/usr/bin/env bash
# Run the local-model compare screen, one profile per process, resumable across pods.
#
# Launch detached so an SSH drop cannot kill it:
#   nohup bash scripts/runpod_model_compare_all.sh [--smoke] [--timeout 3h] [profiles...] \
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
PROFILES=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --smoke) RUN_SMOKE=1; shift ;;
    --timeout) TIMEOUT="${2:?}"; shift 2 ;;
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
for p in "${PROFILES[@]}"; do
  if [[ -f "$STATUS_DIR/$p.done" ]]; then
    say "==== MODEL_COMPARE_SKIP $p (already done: $(cat "$STATUS_DIR/$p.done")) ===="
    continue
  fi
  rm -f "$STATUS_DIR/$p.fail"
  ts > "$STATUS_DIR/$p.running"
  console="$JEPAWM_LOGS/model_compare_${p}.console.log"
  say "==== MODEL_COMPARE_START $p (timeout $TIMEOUT) log=$console ===="
  timeout --foreground -v "$TIMEOUT" \
    bash "$SCRIPT_DIR/runpod_run_eval.sh" model-compare --video-model-profile "$p" >"$console" 2>&1
  rc=$?
  rm -f "$STATUS_DIR/$p.running"
  run_dir="$(grep -oE 'Saved video-generation comparison to [^ ]+' "$console" | tail -1 | awk '{print $NF}')"
  if [[ $rc -eq 0 ]]; then
    echo "$(ts) $run_dir" > "$STATUS_DIR/$p.done"
    say "==== MODEL_COMPARE_DONE $p $run_dir ===="
  else
    echo "$(ts) rc=$rc" > "$STATUS_DIR/$p.fail"
    say "==== MODEL_COMPARE_FAIL $p rc=$rc (124=timeout); tail: ===="
    tail -n 20 "$console"
    fail=1
  fi
  if [[ -n "$EPHEMERAL_HF_CACHE" ]]; then
    # Xet downloads leave a top-level blobs/ dir that models--* globbing misses.
    find "${EPHEMERAL_HF_CACHE:?}" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
  fi
done
say "==== ALL_MODEL_COMPARES_DONE fail=$fail ===="
exit "$fail"
