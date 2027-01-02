#!/usr/bin/env bash
# Idempotent Runpod bootstrap for JEPA Imagine (plan A).
#
# What lives on the Network Volume (/workspace) across pods:
#   conda env, uv binary, pip/uv/HF/torch caches, repo, ckpt, DINO, RoboCasa assets/data
#
# What does NOT (fresh container rootfs every pod):
#   apt packages under /usr — that was the multi-hour tax. Prefer image
#   scripts/Dockerfile.runpod (system deps baked in). Bootstrap only apt-installs
#   *missing* packages with --no-upgrade; skips entirely when already present.
#
# Required for a clean machine:
#   GH_TOKEN / GITHUB_TOKEN  — parent repo antoinedang/jepa-imagine is private
#   HF_TOKEN                 — facebook/jepa-wms dataset (+ optional gated video models)
# Optional:
#   DINOV3_VITL_URL          — Meta gated DINOv3 ViT-L weight URL (else upload weights)
#   JEPA_WM_CKPT_URL         — override JEPA-WM checkpoint URL
#   JEPA_SKIP_APT=1          — never touch apt (use with a prebaked image)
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

log_ts() {
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*"
}

pkg_installed() {
  dpkg -s "$1" >/dev/null 2>&1
}

ensure_system_packages() {
  if [[ "${JEPA_SKIP_APT:-}" == "1" ]]; then
    log_ts "JEPA_SKIP_APT=1 — not touching apt"
    return 0
  fi
  if ! command -v apt-get >/dev/null 2>&1; then
    return 0
  fi
  # Runpod containers are usually already root and often lack sudo.
  local SUDO=""
  if [[ "$(id -u)" -ne 0 ]] && command -v sudo >/dev/null 2>&1; then
    SUDO="sudo"
  fi

  # Only packages we actually need. Never apt-get upgrade — that was the
  # multi-hour storm (update indexes → upgrade git and a huge dep tree).
  local required=(python3-dev build-essential git curl wget ffmpeg libglib2.0-0)
  local missing=()
  local p
  for p in "${required[@]}"; do
    pkg_installed "$p" || missing+=("$p")
  done
  # libgl packaging differs across Ubuntu images
  if ! pkg_installed libgl1 && ! pkg_installed libgl1-mesa-glx; then
    missing+=(libgl1)
  fi
  if ! pkg_installed libopengl0; then
    missing+=(libopengl0)
  fi

  if [[ ${#missing[@]} -eq 0 ]]; then
    log_ts "System packages already present — skipping apt"
    return 0
  fi

  log_ts "apt installing missing only: ${missing[*]}"
  $SUDO apt-get update -y
  if ! DEBIAN_FRONTEND=noninteractive $SUDO apt-get install -y --no-install-recommends --no-upgrade "${missing[@]}"; then
    # Older images may lack libgl1; fall back to mesa package name.
    local fallback=()
    for p in "${missing[@]}"; do
      if [[ "$p" == "libgl1" ]]; then
        fallback+=(libgl1-mesa-glx)
      else
        fallback+=("$p")
      fi
    done
    DEBIAN_FRONTEND=noninteractive $SUDO apt-get install -y --no-install-recommends --no-upgrade "${fallback[@]}" || true
  fi
  log_ts "apt done"
}

ensure_uv() {
  # Prefer a volume-persistent uv so we do not re-download on every pod.
  local vol_bin="$JEPA_WORKSPACE/bin"
  mkdir -p "$vol_bin"
  export PATH="$vol_bin:$HOME/.local/bin:$PATH"
  if [[ -x "$vol_bin/uv" ]]; then
    return 0
  fi
  if command -v uv >/dev/null 2>&1; then
    # Copy whatever is on PATH onto the volume once.
    cp -f "$(command -v uv)" "$vol_bin/uv" 2>/dev/null || true
    [[ -x "$vol_bin/uv" ]] && return 0
  fi
  log_ts "Installing uv onto volume at $vol_bin ..."
  curl -LsSf https://astral.sh/uv/install.sh | sh
  export PATH="$HOME/.local/bin:$PATH"
  if command -v uv >/dev/null 2>&1; then
    cp -f "$(command -v uv)" "$vol_bin/uv"
    chmod +x "$vol_bin/uv"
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
  # Recent Miniconda requires accepting Anaconda ToS before create/install.
  conda tos accept --override-channels --channel https://repo.anaconda.com/pkgs/main 2>/dev/null || true
  conda tos accept --override-channels --channel https://repo.anaconda.com/pkgs/r 2>/dev/null || true
  conda create -y -p "$JEPA_CONDA_ENV" python=3.10 ffmpeg -c conda-forge
}

activate_env() {
  # Activate by PATH: `conda activate` can fail silently and leave base python first.
  export CONDA_PREFIX="$JEPA_CONDA_ENV"
  export PATH="$JEPA_CONDA_ENV/bin:$PATH"
  hash -r
  python -V
  if [[ "$(command -v python)" != "$JEPA_CONDA_ENV/bin/python" ]]; then
    echo "ERROR: python resolves to $(command -v python), expected $JEPA_CONDA_ENV/bin/python" >&2
    exit 1
  fi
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

# Always run after env activate — fingerprint skip must not leave these missing.
ensure_critical_runtime_deps() {
  ensure_uv
  export PATH="$HOME/.local/bin:$PATH"
  # ftfy: Wan Diffusers prompt cleaning. torchmetrics: DINOv3 hubconf -> eval.utils.
  # protobuf: robocasa pins tianshou==0.4.10 (protobuf~=3.19), which downgrades the jepa-wms pin;
  # transformers 5 then cannot convert SentencePiece tokenizers (CogVideoX/LTX T5) and wandb breaks.
  # cosmos-guardrail: NVIDIA's required safety checker for the Diffusers Cosmos pipelines. Its metadata
  # asks for numpy>=1.26 / scikit-image>=0.25.2, which drags numpy to 2.x and breaks robosuite's pinned
  # numba; it runs fine on numpy 1.23, so install it and retinaface/scikit-image without dep resolution.
  local numpy_pin
  numpy_pin="$(python -c 'import numpy; print(numpy.__version__)')"
  echo "Ensuring critical runtime deps (ftfy, torchmetrics, protobuf, cosmos-guardrail; numpy==$numpy_pin) ..."
  uv pip install ftfy torchmetrics "protobuf>=7,<8" better-profanity "nltk>=3.9.1" "peft>=0.14.0" \
    "attrs>=25.1.0" imageio-ffmpeg "numpy==$numpy_pin"
  uv pip install --no-deps "cosmos-guardrail>=0.3.2" "retinaface-py>=0.0.2" "scikit-image==0.25.2"
  # The guardrail's text filter tokenizes with NLTK. NLTK refuses to read data from a group/world-
  # writable directory (the network volume is one), so it goes on the private container disk.
  mkdir -p "$HOME/nltk_data" && chmod 700 "$HOME/nltk_data"
  python -c "import nltk; [nltk.download(p, download_dir='$HOME/nltk_data', quiet=True) for p in ('punkt_tab', 'punkt', 'averaged_perceptron_tagger_eng', 'wordnet')]; nltk.data.find('tokenizers/punkt_tab')"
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
  local pkg_assets="$JEPA_IMAGINE_ROOT/robocasa/robocasa/models/assets"
  # S3/preseed layout: /workspace/robocasa_models_assets/{textures,fixtures,objects,generative_textures}
  local preseed="$JEPA_WORKSPACE/robocasa_models_assets"
  if [[ -d "$preseed/textures" || -d "$preseed/fixtures" ]]; then
    echo "Linking S3-preseeding RoboCasa assets from $preseed into package path ..."
    mkdir -p "$pkg_assets" "$pkg_assets/objects"
    for name in textures fixtures generative_textures; do
      if [[ -d "$preseed/$name" ]]; then
        rm -rf "$pkg_assets/$name"
        ln -sfn "$preseed/$name" "$pkg_assets/$name"
      fi
    done
    if [[ -d "$preseed/objects" ]]; then
      for src in "$preseed/objects"/*; do
        [[ -d "$src" ]] || continue
        base="$(basename "$src")"
        rm -rf "$pkg_assets/objects/$base"
        ln -sfn "$src" "$pkg_assets/objects/$base"
      done
    fi
    mkdir -p "$JEPA_WORKSPACE/robocasa_assets"
    # Preflight looks for ~/.robocasa/models or robocasa_assets/models
    ln -sfn "$pkg_assets" "$JEPA_WORKSPACE/robocasa_assets/models"
    ln -sfn "$JEPA_WORKSPACE/robocasa_assets" "$assets_dir"
  fi
  if [[ -d "$JEPA_WORKSPACE/robocasa_assets" ]]; then
    mkdir -p "$HOME"
    ln -sfn "$JEPA_WORKSPACE/robocasa_assets" "$assets_dir"
  fi
  if [[ ! -d "$pkg_assets/textures" ]] && [[ ! -d "$assets_dir/models" ]] && [[ ! -d "$JEPA_WORKSPACE/robocasa_assets/models" ]]; then
    echo "Downloading RoboCasa kitchen assets onto the volume (one-time, ~20GB) ..."
    mkdir -p "$JEPA_WORKSPACE/robocasa_assets"
    ln -sfn "$JEPA_WORKSPACE/robocasa_assets" "$assets_dir"
    cd "$JEPA_IMAGINE_ROOT/robocasa"
    python robocasa/scripts/download_kitchen_assets.py
    cd "$JEPA_IMAGINE_ROOT"
  else
    echo "RoboCasa assets already present — skipping download"
    ln -sfn "$JEPA_WORKSPACE/robocasa_assets" "$HOME/.robocasa" 2>/dev/null || true
  fi
  # Never call setup_macros.py interactively — it blocks on "overwrite? (y/n)"
  # when macros_private.py already exists (killed the model-compare pod for ~2h).
  ensure_robocasa_macros_private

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

ensure_robocasa_macros_private() {
  local macros_private="$JEPA_IMAGINE_ROOT/robocasa/robocasa/macros_private.py"
  local macros_src="$JEPA_IMAGINE_ROOT/robocasa/robocasa/macros.py"
  if [[ -f "$macros_private" ]]; then
    echo "robocasa macros_private.py already present — skipping setup_macros"
    return 0
  fi
  if [[ ! -f "$macros_src" ]]; then
    echo "WARN: $macros_src missing; cannot create macros_private.py" >&2
    return 0
  fi
  echo "Creating robocasa macros_private.py (non-interactive)"
  cp -f "$macros_src" "$macros_private"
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
  log_ts "bootstrap start"
  ensure_repo
  log_ts "repo ready"
  ensure_system_packages
  ensure_conda_env
  activate_env
  log_ts "conda env ready"

  local fp
  fp="$(cd "$JEPA_IMAGINE_ROOT" && JEPAWM_HOME="$JEPA_IMAGINE_ROOT" fingerprint_deps)"
  local need_install=1
  if [[ -f "$MARKER_FILE" ]] && [[ -x "$JEPA_CONDA_ENV/bin/python" ]]; then
    local old
    old="$(cat "$MARKER_FILE")"
    if [[ "$old" == "$fp" ]]; then
      log_ts "Dependency fingerprint unchanged ($fp) — skipping pip installs"
      need_install=0
    else
      log_ts "Fingerprint changed ($old -> $fp) — reinstalling Python packages"
    fi
  fi

  if [[ "$need_install" -eq 1 ]]; then
    install_python_packages
    echo "$fp" > "$MARKER_FILE"
  fi

  # Outside fingerprint gate: cached envs previously skipped pyproject bumps for these.
  ensure_critical_runtime_deps

  write_macros
  ensure_dinov3
  ensure_assets
  write_macros
  log_ts "bootstrap ready"
  print_ready
}

main "$@"
