#!/usr/bin/env bash
# Sourceable RunPod / shared-volume environment for JEPA Imagine.
# Default layout assumes the RunPod Network Volume is mounted at /workspace.
#
#   source scripts/runpod_env.sh
#

JEPA_WORKSPACE="${JEPA_WORKSPACE:-/workspace}"
JEPA_IMAGINE_ROOT="${JEPA_IMAGINE_ROOT:-$JEPA_WORKSPACE/jepa-imagine}"
JEPA_CONDA_ENV="${JEPA_CONDA_ENV:-$JEPA_WORKSPACE/conda_envs/jepa-wms}"
JEPA_CACHE_ROOT="${JEPA_CACHE_ROOT:-$JEPA_WORKSPACE/caches}"

export JEPAWM_HOME="$JEPA_IMAGINE_ROOT"
export JEPAWM_DSET="${JEPAWM_DSET:-$JEPA_WORKSPACE/datasets}"
export JEPAWM_LOGS="${JEPAWM_LOGS:-$JEPA_WORKSPACE/logs}"
export JEPAWM_CKPT="${JEPAWM_CKPT:-$JEPA_WORKSPACE/checkpoints}"
export JEPAWM_OSSCKPT="${JEPAWM_OSSCKPT:-$JEPA_WORKSPACE/pretrained_encoders}"

# Persist package / model downloads on the volume across pod restarts.
export UV_CACHE_DIR="${UV_CACHE_DIR:-$JEPA_CACHE_ROOT/uv}"
export PIP_CACHE_DIR="${PIP_CACHE_DIR:-$JEPA_CACHE_ROOT/pip}"
export HF_HOME="${HF_HOME:-$JEPA_CACHE_ROOT/huggingface}"
export TORCH_HOME="${TORCH_HOME:-$JEPA_CACHE_ROOT/torch}"
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-$JEPA_CACHE_ROOT/xdg}"
# Volume-persistent tools (uv binary lives here after first bootstrap).
export PATH="$JEPA_WORKSPACE/bin:$JEPA_WORKSPACE/miniconda3/bin:${PATH:-}"

# Headless MuJoCo on GPU pods.
export MUJOCO_GL="${MUJOCO_GL:-egl}"
export PYOPENGL_PLATFORM="${PYOPENGL_PLATFORM:-egl}"

mkdir -p \
  "$JEPAWM_DSET" \
  "$JEPAWM_LOGS" \
  "$JEPAWM_CKPT" \
  "$JEPAWM_OSSCKPT" \
  "$UV_CACHE_DIR" \
  "$PIP_CACHE_DIR" \
  "$HF_HOME" \
  "$TORCH_HOME" \
  "$XDG_CACHE_HOME" \
  "$(dirname "$JEPA_CONDA_ENV")"

if [[ -f "$JEPA_CONDA_ENV/bin/activate" ]]; then
  # shellcheck disable=SC1091
  source "$JEPA_CONDA_ENV/bin/activate"
elif command -v conda >/dev/null 2>&1; then
  # shellcheck disable=SC1091
  source "$(conda info --base)/etc/profile.d/conda.sh"
  conda activate "$JEPA_CONDA_ENV" 2>/dev/null || true
elif [[ -x "$JEPA_CONDA_ENV/bin/python" ]]; then
  export CONDA_PREFIX="$JEPA_CONDA_ENV"
  export PATH="$JEPA_CONDA_ENV/bin:$PATH"
fi

echo "JEPAWM_HOME=$JEPAWM_HOME"
echo "JEPAWM_DSET=$JEPAWM_DSET"
echo "JEPAWM_LOGS=$JEPAWM_LOGS"
echo "JEPAWM_CKPT=$JEPAWM_CKPT"
echo "JEPAWM_OSSCKPT=$JEPAWM_OSSCKPT"
echo "JEPA_CONDA_ENV=$JEPA_CONDA_ENV"
