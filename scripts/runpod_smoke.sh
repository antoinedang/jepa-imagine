#!/usr/bin/env bash
# End-to-end smoke that must catch bootstrap hangs before a long model-compare.
#
# Exercises the SAME path as prod:
#   1) full runpod_bootstrap.sh (with hard timeout — no silent 2h apt/prompt hangs)
#   2) runpod_preflight.sh (deps + macros_private + portable ckpt)
#   3) 1-episode SVD path-planning (portable ckpt YAML)
#
# Usage (on pod, after volume mount):
#   export GH_TOKEN=... HF_TOKEN=...
#   bash scripts/runpod_smoke.sh
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
JEPA_IMAGINE_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$JEPA_IMAGINE_ROOT"

# shellcheck disable=SC1091
source "$SCRIPT_DIR/runpod_env.sh"

export DEBIAN_FRONTEND=noninteractive
export PYTHONUNBUFFERED=1
# Prebaked image sets JEPA_SKIP_APT=1; stock pytorch leaves it unset (bootstrap apt is skip/missing-only).

BOOTSTRAP_TIMEOUT_S="${JEPA_SMOKE_BOOTSTRAP_TIMEOUT_S:-900}"   # 15 min hard cap
EVAL_TIMEOUT_S="${JEPA_SMOKE_EVAL_TIMEOUT_S:-1800}"           # 30 min hard cap
LOG_DIR="${JEPAWM_LOGS:-/workspace/logs}"
mkdir -p "$LOG_DIR"
SMOKE_LOG="$LOG_DIR/smoke_$(date -u +%Y%m%dT%H%M%SZ).log"

ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }
log() { echo "[$(ts)] $*"; }

run_with_timeout() {
  local secs="$1"
  shift
  if command -v timeout >/dev/null 2>&1; then
    # --foreground so Ctrl-C / SSH death still kills the child group
    timeout --foreground -v "$secs" "$@"
  else
    log "WARN: GNU timeout missing — running without wall-clock cap: $*"
    "$@"
  fi
}

# Fail fast if anything tries to read a TTY (interactive overwrite prompts, etc.).
assert_noninteractive() {
  if [[ -t 0 ]]; then
    log "WARN: stdin is a TTY; redirecting from /dev/null for smoke"
  fi
}

assert_noninteractive
exec </dev/null

log "==== SMOKE: bootstrap (timeout ${BOOTSTRAP_TIMEOUT_S}s) ===="
set +e
run_with_timeout "$BOOTSTRAP_TIMEOUT_S" bash "$SCRIPT_DIR/runpod_bootstrap.sh" 2>&1 | tee -a "$SMOKE_LOG"
boot_rc=${PIPESTATUS[0]}
set -e
if [[ "$boot_rc" -eq 124 ]]; then
  log "SMOKE FAIL: bootstrap exceeded ${BOOTSTRAP_TIMEOUT_S}s (hang or apt storm)"
  exit 124
fi
if [[ "$boot_rc" -ne 0 ]]; then
  log "SMOKE FAIL: bootstrap exited $boot_rc"
  exit "$boot_rc"
fi
log "bootstrap OK"

log "==== SMOKE: preflight ===="
bash "$SCRIPT_DIR/runpod_preflight.sh" 2>&1 | tee -a "$SMOKE_LOG"
log "preflight OK"

log "==== SMOKE: 1-ep SVD path-planning (timeout ${EVAL_TIMEOUT_S}s) ===="
# shellcheck disable=SC1091
source "$SCRIPT_DIR/runpod_env.sh"
set +e
run_with_timeout "$EVAL_TIMEOUT_S" \
  bash "$SCRIPT_DIR/runpod_run_eval.sh" smoke 2>&1 | tee -a "$SMOKE_LOG"
eval_rc=${PIPESTATUS[0]}
set -e
if [[ "$eval_rc" -eq 124 ]]; then
  log "SMOKE FAIL: eval exceeded ${EVAL_TIMEOUT_S}s"
  exit 124
fi
if [[ "$eval_rc" -ne 0 ]]; then
  log "SMOKE FAIL: eval exited $eval_rc"
  exit "$eval_rc"
fi

log "==== SMOKE PASSED ===="
log "log=$SMOKE_LOG"
exit 0
