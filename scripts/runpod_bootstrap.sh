#!/usr/bin/env bash
# Idempotent RunPod bootstrap for JEPA Imagine (plan A).
#
# Caches the conda env + pip/uv/HF/torch caches on the Network Volume so a new
# pod only reinstalls when dependency fingerprints change.
#
# Usage (on a RunPod PyTorch template with volume at /workspace):
#   bash /workspace/jepa-imagine/scripts/runpod_bootstrap.sh
#   # or clone first:
#   git clone --recurse-submodules https://github.com/antoinedang/jepa-imagine.git /workspace/jepa-imagine
#   bash /workspace/jepa-imagine/scripts/runpod_bootstrap.sh
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# Prefer the repo that contains this script (works even if JEPA_WORKSPACE differs).
export JEPA_IMAGINE_ROOT="${JEPA_IMAGINE_ROOT:-$REPO_ROOT}"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/runpod_env.sh"
export JEPAWM_HOME="$JEPA_IMAGINE_ROOT"
MARKER_FILE="$JEPA_WORKSPACE/.jepa_imagine_bootstrap_stamp"
CKPT_URL="${JEPA_WM_CKPT_URL:-https://dl.fbaipublicfiles.com/jepa-wms/droid_jepa-wm_noprop.pth.tar}"
CKPT_PATH="$JEPAWM_CKPT/jepa_wm_droid.pth.tar"

fingerprint_deps() {
  JEPAWM_HOME="$JEPA_IMAGINE_ROOT" python - <<'PY'
import hashlib
import os
from pathlib import Path

base = Path(os.environ["JEPAWM_HOME"])
paths = [
    "jepa-wms/pyproject.toml",
    "robosuite/setup.py",
    "robocasa/requirements.txt",
    "scripts/runpod_bootstrap.sh",
]
digest = hashlib.sha256()
for rel in paths:
    path = base / rel
    digest.update(rel.encode())
    digest.update(path.read_bytes() if path.is_file() else b"MISSING")
print(digest.hexdigest()[:24])
PY
}

ensure_repo() {
  if [[ ! -d "$JEPA_IMAGINE_ROOT/.git" ]]; then
    echo "Cloning jepa-imagine into $JEPA_IMAGINE_ROOT ..."
    git clone --recurse-submodules https://github.com/antoinedang/jepa-imagine.git "$JEPA_IMAGINE_ROOT"
  else
    echo "Repo present at $JEPA_IMAGINE_ROOT"
    git -C "$JEPA_IMAGINE_ROOT" submodule update --init --recursive
  fi
  cd "$JEPA_IMAGINE_ROOT"
}

ensure_system_packages() {
  if command -v apt-get >/dev/null 2>&1; then
    sudo apt-get update -y
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y \
      python3-dev build-essential libopengl0 git curl wget ffmpeg \
      libgl1-mesa-glx libglib2.0-0 || true
  fi
}

ensure_uv() {
  if ! command -v uv >/dev/null 2>&1; then
    curl -LsSf https://astral.sh/uv/install.sh | sh
    export PATH="$HOME/.local/bin:$PATH"
  fi
}

ensure_conda_env() {
  if [[ -x "$JEPA_CONDA_ENV/bin/python" ]]; then
    echo "Cached conda env found: $JEPA_CONDA_ENV"
    return 0
  fi
  echo "Creating conda env on volume: $JEPA_CONDA_ENV"
  if ! command -v conda >/dev/null 2>&1; then
    echo "conda not found; installing Miniconda into $JEPA_WORKSPACE/miniconda3"
    MINICONDA_SH="$JEPA_CACHE_ROOT/miniconda.sh"
    mkdir -p "$JEPA_CACHE_ROOT"
    wget -q "https://repo.anaconda.com/miniconda/Miniconda3-latest-Linux-x86_64.sh" -O "$MINICONDA_SH"
    bash "$MINICONDA_SH" -b -p "$JEPA_WORKSPACE/miniconda3"
    # shellcheck disable=SC1091
    source "$JEPA_WORKSPACE/miniconda3/etc/profile.d/conda.sh"
  else
    # shellcheck disable=SC1091
    source "$(conda info --base)/etc/profile.d/conda.sh"
  fi
  conda create -y -p "$JEPA_CONDA_ENV" python=3.10 ffmpeg=7 -c conda-forge
}

activate_env() {
  if [[ -f "$JEPA_CONDA_ENV/bin/activate" ]]; then
    # shellcheck disable=SC1091
    source "$JEPA_CONDA_ENV/bin/activate"
  else
    # shellcheck disable=SC1091
    source "$(conda info --base)/etc/profile.d/conda.sh"
    conda activate "$JEPA_CONDA_ENV"
  fi
  hash -r
  python -V
}

install_python_packages() {
  cd "$JEPA_IMAGINE_ROOT"
  ensure_uv
  export PATH="$HOME/.local/bin:$PATH"

  echo "Installing jepa-wms (+ video-generation) ..."
  cd jepa-wms
  uv pip install -e ".[dev]"
  uv pip install -e ".[video-generation]"
  cd ..

  echo "Installing robosuite ..."
  cd robosuite
  uv pip install -e .
  cd ..

  echo "Installing robocasa ..."
  cd robocasa
  uv pip install -e .
  cd ..
}

ensure_assets() {
  # Kitchen assets (~20GB) — skip if already on volume.
  local assets_dir="$HOME/.robocasa"
  if [[ -d "$JEPA_WORKSPACE/robocasa_assets" ]]; then
    mkdir -p "$HOME"
    ln -sfn "$JEPA_WORKSPACE/robocasa_assets" "$assets_dir"
  fi
  if [[ ! -d "$assets_dir/models" ]] && [[ ! -d "$JEPA_WORKSPACE/robocasa_assets/models" ]]; then
    echo "Downloading RoboCasa kitchen assets onto the volume (one-time, ~20GB) ..."
    mkdir -p "$JEPA_WORKSPACE/robocasa_assets"
    ln -sfn "$JEPA_WORKSPACE/robocasa_assets" "$assets_dir"
    cd "$JEPA_IMAGINE_ROOT/robocasa"
    python robocasa/scripts/download_kitchen_assets.py
    python robocasa/scripts/setup_macros.py || true
    cd "$JEPA_IMAGINE_ROOT"
  else
    echo "RoboCasa assets already present — skipping download"
    ln -sfn "$JEPA_WORKSPACE/robocasa_assets" "$HOME/.robocasa" 2>/dev/null || true
  fi

  if [[ ! -f "$CKPT_PATH" ]]; then
    echo "Downloading JEPA-WM DROID checkpoint → $CKPT_PATH"
    wget -c "$CKPT_URL" -O "$CKPT_PATH"
  else
    echo "Checkpoint already on volume: $CKPT_PATH"
  fi

  if [[ ! -d "$JEPAWM_DSET/robocasa" ]] && [[ -z "$(ls -A "$JEPAWM_DSET" 2>/dev/null || true)" ]]; then
    echo "Downloading RoboCasa eval dataset into $JEPAWM_DSET ..."
    cd "$JEPA_IMAGINE_ROOT/jepa-wms"
    python src/scripts/download_data.py --dataset robocasa || {
      echo "WARN: dataset download failed or needs manual setup; continuing."
    }
    cd "$JEPA_IMAGINE_ROOT"
  else
    echo "Dataset directory non-empty — skipping robocasa download"
  fi
}

write_macros() {
  cd "$JEPA_IMAGINE_ROOT/jepa-wms"
  python setup_macros.py
  cd "$JEPA_IMAGINE_ROOT"
}

print_ready() {
  cat <<EOF

=== JEPA Imagine RunPod ready ===
Volume workspace : $JEPA_WORKSPACE
Conda env        : $JEPA_CONDA_ENV
Repo             : $JEPA_IMAGINE_ROOT
Checkpoint       : $CKPT_PATH

Next:
  source $JEPA_IMAGINE_ROOT/scripts/runpod_env.sh
  bash $JEPA_IMAGINE_ROOT/scripts/runpod_run_eval.sh smoke
  # or paper budget:
  bash $JEPA_IMAGINE_ROOT/scripts/runpod_run_eval.sh runpod --video-model-profile wan22_ti2v_5b

DINOv3 weights (if planning fails to load the encoder): place under
  $JEPAWM_OSSCKPT/dinov3/
See https://ai.meta.com/resources/models-and-libraries/dinov3-downloads/
EOF
}

main() {
  ensure_repo
  ensure_system_packages
  ensure_conda_env
  activate_env

  local fp
  fp="$(cd "$JEPA_IMAGINE_ROOT" && JEPAWM_HOME="$JEPA_IMAGINE_ROOT" fingerprint_deps)"
  local need_install=1
  if [[ -f "$MARKER_FILE" ]] && [[ -x "$JEPA_CONDA_ENV/bin/python" ]]; then
    local old
    old="$(cat "$MARKER_FILE")"
    if [[ "$old" == "$fp" ]]; then
      echo "Dependency fingerprint unchanged ($fp) — skipping pip installs"
      need_install=0
    else
      echo "Fingerprint changed ($old -> $fp) — reinstalling Python packages"
    fi
  fi

  if [[ "$need_install" -eq 1 ]]; then
    install_python_packages
    echo "$fp" > "$MARKER_FILE"
  fi

  write_macros
  ensure_assets
  write_macros
  print_ready
}

main "$@"
