#!/usr/bin/env bash
# Fail-fast readiness check on a Runpod volume after bootstrap.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/runpod_env.sh"

cd "$JEPAWM_HOME/jepa-wms"
python setup_macros.py >/dev/null

fail() { echo "PREFLIGHT FAIL: $*" >&2; exit 1; }
ok() { echo "OK  $*"; }

echo "=== JEPA Imagine Runpod preflight ==="

command -v python >/dev/null || fail "python not on PATH (source runpod_env.sh / activate conda)"
ok "python $(python -V 2>&1)"

[[ -f "$JEPAWM_HOME/jepa-wms/macros.py" ]] || fail "macros.py missing — run setup_macros.py"
ok "macros.py present"

CKPT="${JEPAWM_CKPT}/jepa_wm_droid.pth.tar"
[[ -f "$CKPT" ]] || fail "checkpoint missing: $CKPT"
CKPT_BYTES="$(stat -c%s "$CKPT" 2>/dev/null || stat -f%z "$CKPT")"
[[ "$CKPT_BYTES" -gt 1000000000 ]] || fail "checkpoint too small (${CKPT_BYTES} bytes): $CKPT"
ok "checkpoint $CKPT ($CKPT_BYTES bytes)"

[[ -d "$JEPAWM_HOME/dinov3" ]] || fail "dinov3 hub repo missing at $JEPAWM_HOME/dinov3"
ok "dinov3 hub checkout present"

DINO_W="$JEPAWM_OSSCKPT/dinov3/dinov3_vitl16_pretrain_lvd1689m-7c1da9a5.pth"
[[ -f "$DINO_W" ]] || fail "DINOv3 ViT-L weights missing: $DINO_W (upload or set DINOV3_VITL_URL during bootstrap)"
ok "DINOv3 weights present"

[[ -d "$HOME/.robocasa/models" ]] || [[ -d "$JEPA_WORKSPACE/robocasa_assets/models" ]] \
  || fail "RoboCasa kitchen assets missing under ~/.robocasa or $JEPA_WORKSPACE/robocasa_assets"
ok "RoboCasa assets present"

[[ -d "$JEPAWM_DSET/robocasa" ]] || fail "RoboCasa dataset missing under $JEPAWM_DSET/robocasa (HF gated — need HF_TOKEN)"
ok "RoboCasa dataset present"

python - <<'PY' || fail "Python import check failed"
import torch
import diffusers
import robosuite
import robocasa
print("torch", torch.__version__, "cuda", torch.cuda.is_available())
if torch.cuda.is_available():
    print("gpu", torch.cuda.get_device_name(0))
PY
ok "core Python imports"

echo
echo "PREFLIGHT PASSED"
echo "Next: bash $JEPA_IMAGINE_ROOT/scripts/runpod_run_eval.sh smoke"
