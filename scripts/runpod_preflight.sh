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

# Fixture meshes are gitignored; a robocasa checkout/reset replaces the fixtures symlink with
# tracked XML only, and every kitchen load then fails on a missing .obj.
PKG_ASSETS="$JEPA_IMAGINE_ROOT/robocasa/robocasa/models/assets"
[[ -n "$(find -L "$PKG_ASSETS/fixtures" -name '*.obj' -print -quit 2>/dev/null)" ]] \
  || fail "RoboCasa fixture meshes missing under $PKG_ASSETS/fixtures (re-run runpod_bootstrap.sh to relink)"
ok "RoboCasa fixture meshes present"

[[ -d "$JEPAWM_DSET/robocasa" ]] || fail "RoboCasa dataset missing under $JEPAWM_DSET/robocasa"
ok "RoboCasa dataset present"

python - <<'PY' || fail "Python import check failed"
import importlib
import torch
import diffusers
import robosuite
import robocasa

for mod in ("ftfy", "torchmetrics", "sentencepiece", "cosmos_guardrail"):
    importlib.import_module(mod)
    print("import_ok", mod)

from transformers.convert_slow_tokenizer import import_protobuf

# SentencePiece tokenizers (CogVideoX/LTX T5) fall back to a broken tiktoken path if this fails,
# e.g. when robocasa's tianshou pin downgrades protobuf below transformers' gencode version.
import_protobuf()
print("import_ok transformers sentencepiece protobuf")

print("torch", torch.__version__, "cuda", torch.cuda.is_available())
if torch.cuda.is_available():
    print("gpu", torch.cuda.get_device_name(0))
PY
ok "core Python imports (incl. ftfy, torchmetrics)"

# Do NOT invoke robocasa setup_macros.py here — it uses input() and can block
# under SSH TTYs. Bootstrap must create macros_private via cp (checked above).

if [[ "${JEPA_SKIP_APT:-}" == "1" ]]; then
  ok "JEPA_SKIP_APT=1 (prebaked image path)"
fi

echo
echo "PREFLIGHT PASSED"
echo "Next: bash $JEPA_IMAGINE_ROOT/scripts/runpod_smoke.sh"
