#!/usr/bin/env bash
# Idempotent Runpod bootstrap for JEPA Imagine (plan A).
#
# Caches the conda env + pip/uv/HF/torch caches on the Network Volume so a new
# pod only reinstalls when dependency fingerprints change.
#
# Required for a clean machine:
#   GH_TOKEN / GITHUB_TOKEN  — parent repo antoinedang/jepa-imagine is private
#   HF_TOKEN                 — facebook/jepa-wms dataset (+ optional gated video models)
# Optional:
#   DINOV3_VITL_URL          — Meta gated DINOv3 ViT-L weight URL (else upload weights)
#   JEPA_WM_CKPT_URL         — override JEPA-WM checkpoint URL
#
# Usage (on a Runpod PyTorch template with volume at /workspace):
#   export GH_TOKEN=... HF_TOKEN=...
#   bash /workspace/jepa-imagine/scripts/runpod_bootstrap.sh
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
export JEPA_IMAGINE_ROOT="${JEPA_IMAGINE_ROOT:-$REPO_ROOT}"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/runpod_env.sh"
export JEPAWM_HOME="$JEPA_IMAGINE_ROOT"
MARKER_FILE="$JEPA_WORKSPACE/.jepa_imagine_bootstrap_stamp"
CKPT_URL="${JEPA_WM_CKPT_URL:-https://dl.fbaipublicfiles.com/jepa-wms/droid_jepa-wm_noprop.pth.tar}"
CKPT_PATH="$JEPAWM_CKPT/jepa_wm_droid.pth.tar"
MIN_CKPT_BYTES=1000000000
DINO_WEIGHT_NAME="dinov3_vitl16_pretrain_lvd1689m-7c1da9a5.pth"
DINO_WEIGHT_PATH="$JEPAWM_OSSCKPT/dinov3/$DINO_WEIGHT_NAME"

github_token() {
  echo "${GH_TOKEN:-${GITHUB_TOKEN:-}}"
}

clone_url() {
  local token
  token="$(github_token)"
  if [[ -n "$token" ]]; then
    echo "https://x-access-token:${token}@github.com/antoinedang/jepa-imagine.git"
  else
    echo "https://github.com/antoinedang/jepa-imagine.git"
  fi
}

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

file_size() {
  local path="$1"
  if [[ -f "$path" ]]; then
    stat -c%s "$path" 2>/dev/null || stat -f%z "$path"
  else
    echo 0
  fi
}

download_with_min_size() {
  local url="$1"
  local dest="$2"
  local min_bytes="$3"
  local tmp="${dest}.partial"
  mkdir -p "$(dirname "$dest")"
  echo "Downloading $url → $dest"
  wget -c "$url" -O "$tmp"
  local bytes
  bytes="$(file_size "$tmp")"
  if [[ "$bytes" -lt "$min_bytes" ]]; then
    echo "ERROR: download too small ($bytes < $min_bytes bytes): $url" >&2
    rm -f "$tmp"
    return 1
  fi
  mv -f "$tmp" "$dest"
}

ensure_repo() {
  if [[ ! -d "$JEPA_IMAGINE_ROOT/.git" ]]; then
    echo "Cloning jepa-imagine into $JEPA_IMAGINE_ROOT ..."
    if [[ -z "$(github_token)" ]]; then
      echo "WARN: GH_TOKEN/GITHUB_TOKEN unset; private clone of antoinedang/jepa-imagine will fail." >&2
    fi
    git clone --recurse-submodules "$(clone_url)" "$JEPA_IMAGINE_ROOT"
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
      python3-dev build-essential git curl wget ffmpeg \
      libglib2.0-0 libgl1 libopengl0 \
      || sudo DEBIAN_FRONTEND=noninteractive apt-get install -y \
      python3-dev build-essential git curl wget ffmpeg \
      libglib2.0-0 libgl1-mesa-glx libopengl0 \
      || true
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
  conda create -y -p "$JEPA_CONDA_ENV" python=3.10 ffmpeg -c conda-forge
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

  if [[ -n "${HF_TOKEN:-}" ]]; then
    export HUGGING_FACE_HUB_TOKEN="$HF_TOKEN"
    huggingface-cli login --token "$HF_TOKEN" --add-to-git-credential 2>/dev/null || true
  fi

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

ensure_dinov3() {
  local dinov3_dir="$JEPA_IMAGINE_ROOT/dinov3"
  if [[ ! -f "$dinov3_dir/hubconf.py" ]]; then
    echo "Cloning facebookresearch/dinov3 into $dinov3_dir ..."
    rm -rf "$dinov3_dir"
    git clone --depth 1 https://github.com/facebookresearch/dinov3.git "$dinov3_dir"
  else
    echo "DINOv3 hub repo present: $dinov3_dir"
  fi

  mkdir -p "$(dirname "$DINO_WEIGHT_PATH")"
  if [[ -f "$DINO_WEIGHT_PATH" ]] && [[ "$(file_size "$DINO_WEIGHT_PATH")" -gt 500000000 ]]; then
    echo "DINOv3 weights present: $DINO_WEIGHT_PATH"
    return 0
  fi
  if [[ -n "${DINOV3_VITL_URL:-}" ]]; then
    download_with_min_size "$DINOV3_VITL_URL" "$DINO_WEIGHT_PATH" 500000000
    return 0
  fi
  # Not a broken local install — Meta gates the file. Existing machines that already
  # ran setup have this under pretrained_encoders/dinov3/; fresh pods need upload/URL.
  echo "ERROR: DINOv3 ViT-L weights missing at $DINO_WEIGHT_PATH" >&2
  echo "  These weights are Meta-gated (same as upstream JEPA-WM). On a machine that" >&2
  echo "  already works locally, copy pretrained_encoders/dinov3/$DINO_WEIGHT_NAME here," >&2
  echo "  or set DINOV3_VITL_URL from https://ai.meta.com/resources/models-and-libraries/dinov3-downloads/" >&2
  return 1
}

ensure_assets() {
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

  if [[ "$(file_size "$CKPT_PATH")" -lt "$MIN_CKPT_BYTES" ]]; then
    download_with_min_size "$CKPT_URL" "$CKPT_PATH" "$MIN_CKPT_BYTES"
  else
    echo "Checkpoint already on volume: $CKPT_PATH ($(file_size "$CKPT_PATH") bytes)"
  fi

  if [[ ! -d "$JEPAWM_DSET/robocasa" ]]; then
    if [[ -z "${HF_TOKEN:-}" ]]; then
      echo "ERROR: RoboCasa dataset missing and HF_TOKEN unset (facebook/jepa-wms is gated)." >&2
      return 1
    fi
    echo "Downloading RoboCasa eval dataset into $JEPAWM_DSET ..."
    cd "$JEPA_IMAGINE_ROOT/jepa-wms"
    export HUGGING_FACE_HUB_TOKEN="$HF_TOKEN"
    python src/scripts/download_data.py --dataset robocasa
    cd "$JEPA_IMAGINE_ROOT"
    [[ -d "$JEPAWM_DSET/robocasa" ]] || {
      echo "ERROR: dataset download did not produce $JEPAWM_DSET/robocasa" >&2
      return 1
    }
  else
    echo "Dataset directory present — skipping robocasa download"
  fi
}

write_macros() {
  cd "$JEPA_IMAGINE_ROOT/jepa-wms"
  python setup_macros.py
  cd "$JEPA_IMAGINE_ROOT"
}

print_ready() {
  cat <<EOF

=== JEPA Imagine Runpod ready ===
Volume workspace : $JEPA_WORKSPACE
Conda env        : $JEPA_CONDA_ENV
Repo             : $JEPA_IMAGINE_ROOT
Checkpoint       : $CKPT_PATH
DINOv3 weights   : $DINO_WEIGHT_PATH

Next:
  bash $JEPA_IMAGINE_ROOT/scripts/runpod_preflight.sh
  bash $JEPA_IMAGINE_ROOT/scripts/runpod_run_eval.sh smoke
  bash $JEPA_IMAGINE_ROOT/scripts/runpod_run_eval.sh model-compare --video-model-profile wan22_ti2v_5b
  bash $JEPA_IMAGINE_ROOT/scripts/runpod_run_eval.sh prompt-compare-physics --video-model-profile wan22_ti2v_5b
  bash $JEPA_IMAGINE_ROOT/scripts/runpod_run_eval.sh paper-expert
  bash $JEPA_IMAGINE_ROOT/scripts/runpod_run_eval.sh runpod --video-model-profile wan22_ti2v_5b
  bash $JEPA_IMAGINE_ROOT/scripts/runpod_run_eval.sh lookahead20 --video-model-profile wan22_ti2v_5b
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
  ensure_dinov3
  ensure_assets
  write_macros
  print_ready
}

main "$@"
