#!/usr/bin/env bash
# Cold-start setup for JEPA Imagine (local / WSL / any Linux box).
# Idempotent: safe to re-run. Does not require an AI assistant.
#
# Prerequisites:
#   - conda (or micromamba) on PATH
#   - git, curl/wget
#   - Optional: HF_TOKEN for gated Hugging Face assets (RoboCasa dataset, some video models)
#   - Optional: DINOv3 ViT-L weights (Meta gated) — see step printed at the end if missing
#
# Usage:
#   bash init.sh
#   HF_TOKEN=hf_... bash init.sh
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"

if [[ -f "$ROOT/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "$ROOT/.env"
  set +a
fi

ENV_NAME="${JEPA_CONDA_ENV_NAME:-jepa-wms}"
CKPT_URL="${JEPA_WM_CKPT_URL:-https://dl.fbaipublicfiles.com/jepa-wms/droid_jepa-wm_noprop.pth.tar}"
CKPT_PATH="$ROOT/checkpoints/jepa_wm_droid.pth.tar"
DINO_REPO="$ROOT/dinov3"
DINO_WEIGHT_NAME="dinov3_vitl16_pretrain_lvd1689m-7c1da9a5.pth"
DINO_WEIGHT_PATH="$ROOT/pretrained_encoders/dinov3/$DINO_WEIGHT_NAME"
MIN_CKPT_BYTES=1000000000

log() { printf '\n==> %s\n' "$*"; }
have() { command -v "$1" >/dev/null 2>&1; }

file_size() {
  local path="$1"
  if [[ -f "$path" ]]; then
    stat -c%s "$path" 2>/dev/null || stat -f%z "$path"
  else
    echo 0
  fi
}

download_min() {
  local url="$1" dest="$2" min_bytes="$3"
  local tmp="${dest}.partial"
  mkdir -p "$(dirname "$dest")"
  log "Downloading $url"
  wget -c "$url" -O "$tmp"
  local bytes
  bytes="$(file_size "$tmp")"
  if [[ "$bytes" -lt "$min_bytes" ]]; then
    echo "ERROR: download too small ($bytes < $min_bytes): $url" >&2
    rm -f "$tmp"
    exit 1
  fi
  mv -f "$tmp" "$dest"
}

log "Submodules"
git submodule update --init --recursive

if ! have conda; then
  echo "ERROR: conda not found. Install Miniconda/Anaconda, then re-run." >&2
  exit 1
fi
# shellcheck disable=SC1091
source "$(conda info --base)/etc/profile.d/conda.sh"

if ! have uv; then
  log "Installing uv"
  curl -LsSf https://astral.sh/uv/install.sh | sh
  export PATH="$HOME/.local/bin:$PATH"
fi

if ! conda env list | awk '{print $1}' | grep -qx "$ENV_NAME"; then
  log "Creating conda env $ENV_NAME (python 3.10 + ffmpeg)"
  conda create -y -n "$ENV_NAME" python=3.10 ffmpeg -c conda-forge
else
  log "Conda env $ENV_NAME already exists"
fi
conda activate "$ENV_NAME"

if have apt-get; then
  log "System packages (may prompt for sudo)"
  sudo apt-get update -y
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y \
    python3-dev build-essential git curl wget ffmpeg libglib2.0-0 libgl1 libopengl0 \
    || sudo DEBIAN_FRONTEND=noninteractive apt-get install -y \
    python3-dev build-essential git curl wget ffmpeg libglib2.0-0 libgl1-mesa-glx libopengl0 \
    || true
fi

if [[ -n "${HF_TOKEN:-}" ]]; then
  export HUGGING_FACE_HUB_TOKEN="$HF_TOKEN"
  huggingface-cli login --token "$HF_TOKEN" --add-to-git-credential 2>/dev/null || true
fi

log "Python packages: jepa-wms"
cd "$ROOT/jepa-wms"
uv pip install -e ".[dev]"
uv pip install -e ".[video-generation]"
cd "$ROOT"

log "Python packages: robosuite"
cd "$ROOT/robosuite"
uv pip install -e .
cd "$ROOT"

log "Python packages: robocasa + kitchen assets (~20GB, skipped if present)"
cd "$ROOT/robocasa"
uv pip install -e .
if [[ ! -d "$HOME/.robocasa/models" ]]; then
  python robocasa/scripts/download_kitchen_assets.py
fi
python robocasa/scripts/setup_macros.py || true
cd "$ROOT"

log "Workspace directories + env vars"
mkdir -p datasets logs checkpoints pretrained_encoders/dinov3
export JEPAWM_HOME="$ROOT"
export JEPAWM_DSET="$ROOT/datasets"
export JEPAWM_LOGS="$ROOT/logs"
export JEPAWM_CKPT="$ROOT/checkpoints"
export JEPAWM_OSSCKPT="$ROOT/pretrained_encoders"

# Persist for future shells (append once).
ENV_BLOCK="# JEPA Imagine
export JEPAWM_HOME=\"$ROOT\"
export JEPAWM_DSET=\"$ROOT/datasets\"
export JEPAWM_LOGS=\"$ROOT/logs\"
export JEPAWM_CKPT=\"$ROOT/checkpoints\"
export JEPAWM_OSSCKPT=\"$ROOT/pretrained_encoders\""
if [[ -f "$HOME/.bashrc" ]] && ! grep -q 'JEPA Imagine' "$HOME/.bashrc" 2>/dev/null; then
  printf '\n%s\n' "$ENV_BLOCK" >> "$HOME/.bashrc"
  log "Appended JEPAWM_* exports to ~/.bashrc"
fi

cd "$ROOT/jepa-wms"
python setup_macros.py
cd "$ROOT"

log "JEPA-WM DROID checkpoint"
# Prefer a real file under checkpoints/. If an older layout left the weights at
# the repo root, link them in place (common on this workspace).
if [[ "$(file_size "$CKPT_PATH")" -lt "$MIN_CKPT_BYTES" ]]; then
  if [[ "$(file_size "$ROOT/jepa_wm_droid.pth.tar")" -ge "$MIN_CKPT_BYTES" ]]; then
    ln -sfn "$ROOT/jepa_wm_droid.pth.tar" "$CKPT_PATH"
    log "Linked existing $ROOT/jepa_wm_droid.pth.tar → $CKPT_PATH"
  else
    download_min "$CKPT_URL" "$CKPT_PATH" "$MIN_CKPT_BYTES"
  fi
else
  log "Checkpoint present: $CKPT_PATH ($(file_size "$CKPT_PATH") bytes)"
fi

log "DINOv3 hub checkout (code)"
if [[ ! -f "$DINO_REPO/hubconf.py" ]]; then
  git clone --depth 1 https://github.com/facebookresearch/dinov3.git "$DINO_REPO"
else
  log "DINOv3 repo already at $DINO_REPO"
fi

log "RoboCasa eval dataset"
if [[ ! -d "$JEPAWM_DSET/robocasa" ]]; then
  if [[ -z "${HF_TOKEN:-}" ]]; then
    echo "WARN: $JEPAWM_DSET/robocasa missing and HF_TOKEN unset."
    echo "      Request access at https://huggingface.co/datasets/facebook/jepa-wms"
    echo "      then re-run: HF_TOKEN=hf_... bash init.sh"
  else
    cd "$ROOT/jepa-wms"
    python src/scripts/download_data.py --dataset robocasa
    cd "$ROOT"
  fi
else
  log "Dataset present: $JEPAWM_DSET/robocasa"
fi

log "DINOv3 ViT-L weights"
if [[ "$(file_size "$DINO_WEIGHT_PATH")" -gt 500000000 ]]; then
  log "Weights present: $DINO_WEIGHT_PATH"
elif [[ -n "${DINOV3_VITL_URL:-}" ]]; then
  download_min "$DINOV3_VITL_URL" "$DINO_WEIGHT_PATH" 500000000
else
  echo
  echo "ACTION REQUIRED (one-time, gated by Meta):"
  echo "  1. Request weights: https://ai.meta.com/resources/models-and-libraries/dinov3-downloads/"
  echo "  2. Save as: $DINO_WEIGHT_PATH"
  echo "  Or re-run with: DINOV3_VITL_URL='<url from Meta email>' bash init.sh"
  echo "  (Planning evals need this; video-compare-only / prompt DTW metric do not.)"
fi

cat <<EOF

=== init.sh complete ===
Activate:
  conda activate $ENV_NAME
  source ~/.bashrc   # or export the JEPAWM_* vars printed above

Quick checks:
  cd jepa-wms && python -m pytest tests/test_video_generation.py tests/test_generated_goal_schedule.py -q
  python -m evals.main --fname configs/video_generation/robocasa_pnp_laptop_smoke.yaml --debug

Runpod:
  see docs/runpod.md
  bash scripts/runpod_provision.sh --smoke

Prompt ablation (on a GPU box / Runpod):
  bash scripts/runpod_run_eval.sh prompt-compare-outcome --video-model-profile wan22_ti2v_5b
EOF
