#!/usr/bin/env bash
# Fail-fast readiness check on a Runpod volume after bootstrap.
# Catches failure modes the old smoke missed: interactive macros, missing
# ftfy/torchmetrics, paper-relative ckpt paths.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/runpod_env.sh"

cd "$JEPAWM_HOME/jepa-wms"
python setup_macros.py >/dev/null

fail() { echo "PREFLIGHT FAIL: $*" >&2; exit 1; }
ok() { echo "OK  $*"; }

echo "=== JEPA Imagine Runpod preflight ==="
echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] start"

command -v python >/dev/null || fail "python not on PATH (source runpod_env.sh / activate conda)"
ok "python $(python -V 2>&1)"

[[ -f "$JEPAWM_HOME/jepa-wms/macros.py" ]] || fail "macros.py missing — run setup_macros.py"
ok "macros.py present"

MACROS_PRIVATE="$JEPA_IMAGINE_ROOT/robocasa/robocasa/macros_private.py"
[[ -f "$MACROS_PRIVATE" ]] || fail "robocasa macros_private.py missing at $MACROS_PRIVATE (bootstrap must create it non-interactively)"
ok "robocasa macros_private.py present"

CKPT="${JEPAWM_CKPT}/jepa_wm_droid.pth.tar"
[[ -f "$CKPT" ]] || fail "checkpoint missing: $CKPT"
CKPT_BYTES="$(stat -c%s "$CKPT" 2>/dev/null || stat -f%z "$CKPT")"
[[ "$CKPT_BYTES" -gt 1000000000 ]] || fail "checkpoint too small (${CKPT_BYTES} bytes): $CKPT"
ok "checkpoint $CKPT ($CKPT_BYTES bytes)"

SMOKE_PLAN="$JEPAWM_HOME/jepa-wms/configs/evals/video_generation_path_planning/robocasa_pnp_planning_smoke.yaml"
[[ -f "$SMOKE_PLAN" ]] || fail "missing smoke planning config: $SMOKE_PLAN"
grep -q 'jepa_wm_droid.pth.tar' "$SMOKE_PLAN" \
  || fail "smoke planning YAML missing portable checkpoint override (jepa_wm_droid.pth.tar)"
ok "smoke planning YAML uses portable checkpoint"

[[ -d "$JEPAWM_HOME/dinov3" ]] || fail "dinov3 hub repo missing at $JEPAWM_HOME/dinov3"
ok "dinov3 hub checkout present"

DINO_W="$JEPAWM_OSSCKPT/dinov3/dinov3_vitl16_pretrain_lvd1689m-7c1da9a5.pth"
[[ -f "$DINO_W" ]] || fail "DINOv3 ViT-L weights missing: $DINO_W"
ok "DINOv3 weights present"

[[ -d "$HOME/.robocasa/models" ]] || [[ -d "$JEPA_WORKSPACE/robocasa_assets/models" ]] \
  || fail "RoboCasa kitchen assets missing under ~/.robocasa or $JEPA_WORKSPACE/robocasa_assets"
ok "RoboCasa assets present"

[[ -d "$JEPAWM_DSET/robocasa" ]] || fail "RoboCasa dataset missing under $JEPAWM_DSET/robocasa"
ok "RoboCasa dataset present"

python - <<'PY' || fail "Python import check failed"
import importlib
import torch
import diffusers
import robosuite
import robocasa

for mod in ("ftfy", "torchmetrics"):
    importlib.import_module(mod)
    print("import_ok", mod)

print("torch", torch.__version__, "cuda", torch.cuda.is_available())
if torch.cuda.is_available():
    print("gpu", torch.cuda.get_device_name(0))
PY
ok "core Python imports (incl. ftfy, torchmetrics)"

# Prove robocasa setup_macros cannot block us: closed stdin + existing file.
# If someone reintroduces calling it without a skip, this times out.
if command -v timeout >/dev/null 2>&1; then
  set +e
  timeout --foreground 5 env -u PYTHONSTARTUP \
    python "$JEPA_IMAGINE_ROOT/robocasa/robocasa/scripts/setup_macros.py" </dev/null >/tmp/jepa_macros_probe.out 2>&1
  rc=$?
  set -e
  if [[ "$rc" -eq 124 ]]; then
    fail "robocasa setup_macros.py hung on stdin (interactive overwrite) — bootstrap must not call it when macros_private exists"
  fi
  # rc 0 = overwrote (bad if it waited); non-zero exit() after 'n' default from empty input is OK
  ok "setup_macros probe exited $rc within 5s (no hang)"
else
  echo "NOTE: timeout not available; skipped setup_macros hang probe"
fi

if [[ "${JEPA_SKIP_APT:-}" == "1" ]]; then
  ok "JEPA_SKIP_APT=1 (prebaked image path)"
fi

echo
echo "PREFLIGHT PASSED"
echo "Next: bash $JEPA_IMAGINE_ROOT/scripts/runpod_smoke.sh"
