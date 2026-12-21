#!/usr/bin/env bash
# Create / reuse a Runpod Network Volume + GPU pod, then bootstrap JEPA Imagine.
#
# Prerequisites:
#   RUNPOD_API_KEY, GH_TOKEN, HF_TOKEN
#   SSH public key on the Runpod account (runpodctl ssh add-key --key-file ~/.ssh/id_ed25519.pub)
# Optional:
#   RUNPOD_VOLUME_ID, RUNPOD_DATACENTER, RUNPOD_GPU_ID, DINOV3_VITL_URL, JEPA_LOCAL_ROOT
#
# Usage:
#   export RUNPOD_API_KEY=... GH_TOKEN=... HF_TOKEN=...
#   bash scripts/runpod_provision.sh
#   bash scripts/runpod_provision.sh --smoke
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
JEPA_LOCAL_ROOT="${JEPA_LOCAL_ROOT:-$REPO_ROOT}"

# Load repo-local secrets if present (gitignored .env).
if [[ -f "$REPO_ROOT/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "$REPO_ROOT/.env"
  set +a
fi

# Default: 48GB A40 is enough for Wan5B+offload + JEPA-WM CEM and much cheaper than A100.
# Override e.g. RUNPOD_GPU_ID="NVIDIA GeForce RTX 4090" (24GB) or "NVIDIA A100 80GB PCIe".
RUNPOD_GPU_ID="${RUNPOD_GPU_ID:-NVIDIA A40}"
RUNPOD_VOLUME_NAME="${RUNPOD_VOLUME_NAME:-jepa-imagine}"
RUNPOD_VOLUME_SIZE_GB="${RUNPOD_VOLUME_SIZE_GB:-200}"
RUNPOD_DATACENTER="${RUNPOD_DATACENTER:-}"
RUNPOD_POD_NAME="${RUNPOD_POD_NAME:-jepa-imagine}"
# Prefer OS-deps-prebaked image (see scripts/Dockerfile.runpod + runpod-image workflow).
RUNPOD_IMAGE="${RUNPOD_IMAGE:-ghcr.io/antoinedang/jepa-imagine-runpod:cu128}"
# The GHCR image is private: without a valid registry auth (`runpodctl registry list`) pods exit
# instantly, and with a stale token they hang in "initializing" while billing.
RUNPOD_REGISTRY_AUTH_ID="${RUNPOD_REGISTRY_AUTH_ID:-}"
RUNPOD_CONTAINER_DISK_GB="${RUNPOD_CONTAINER_DISK_GB:-40}"
DO_SMOKE=0

for arg in "$@"; do
  case "$arg" in
    --smoke) DO_SMOKE=1 ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
  esac
done

need_env() {
  [[ -n "${!1:-}" ]] || { echo "Missing required env var: $1" >&2; exit 1; }
}
need_env RUNPOD_API_KEY
need_env GH_TOKEN
need_env HF_TOKEN

ensure_runpodctl() {
  if command -v runpodctl >/dev/null 2>&1; then
    return 0
  fi
  echo "Installing runpodctl ..."
  local url
  case "$(uname -s)-$(uname -m)" in
    Linux-x86_64) url="https://github.com/runpod/runpodctl/releases/latest/download/runpodctl-linux-amd64" ;;
    Darwin-arm64) url="https://github.com/runpod/runpodctl/releases/latest/download/runpodctl-darwin-arm64" ;;
    Darwin-x86_64) url="https://github.com/runpod/runpodctl/releases/latest/download/runpodctl-darwin-amd64" ;;
    *) echo "Install runpodctl manually: https://docs.runpod.io/runpodctl/overview" >&2; exit 1 ;;
  esac
  curl -fsSL "$url" -o /tmp/runpodctl
  chmod +x /tmp/runpodctl
  mkdir -p "$HOME/.local/bin"
  mv /tmp/runpodctl "$HOME/.local/bin/runpodctl"
  export PATH="$HOME/.local/bin:$PATH"
}

json_get() {
  python -c 'import json,sys; d=json.load(sys.stdin); print(d.get(sys.argv[1],"") or "")' "$1"
}

ensure_runpodctl
runpodctl config --apiKey "$RUNPOD_API_KEY" >/dev/null

# Ensure at least one SSH key exists on the account.
if ! runpodctl ssh list-keys >/dev/null 2>&1; then
  echo "WARN: could not list SSH keys; if bootstrap SSH fails, run: runpodctl ssh add-key --key-file ~/.ssh/id_ed25519.pub" >&2
fi

echo "=== Resolving network volume ==="
VOLUME_ID="${RUNPOD_VOLUME_ID:-}"
if [[ -z "$VOLUME_ID" ]]; then
  VOLUME_ID="$(
    RUNPOD_VOLUME_NAME="$RUNPOD_VOLUME_NAME" runpodctl network-volume list 2>/dev/null | python - <<'PY' || true
import json, os, sys
name = os.environ["RUNPOD_VOLUME_NAME"]
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(0)
items = data if isinstance(data, list) else data.get("networkVolumes") or data.get("items") or []
for item in items:
    if isinstance(item, dict) and item.get("name") == name:
        print(item.get("id") or "")
        break
PY
  )"
fi

if [[ -z "$VOLUME_ID" ]]; then
  [[ -n "$RUNPOD_DATACENTER" ]] || {
    echo "No volume found. Set RUNPOD_DATACENTER (runpodctl datacenter list) or RUNPOD_VOLUME_ID." >&2
    exit 1
  }
  echo "Creating network volume '$RUNPOD_VOLUME_NAME' (${RUNPOD_VOLUME_SIZE_GB}GB) in $RUNPOD_DATACENTER ..."
  CREATE_OUT="$(runpodctl network-volume create \
    --name "$RUNPOD_VOLUME_NAME" \
    --size "$RUNPOD_VOLUME_SIZE_GB" \
    --data-center-id "$RUNPOD_DATACENTER")"
  echo "$CREATE_OUT"
  VOLUME_ID="$(echo "$CREATE_OUT" | json_get id)"
  [[ -n "$VOLUME_ID" ]] || { echo "Could not parse volume id" >&2; exit 1; }
fi
echo "Using network volume: $VOLUME_ID"

DC_ARGS=()
if [[ -n "$RUNPOD_DATACENTER" ]]; then
  DC_ARGS=(--data-center-ids "$RUNPOD_DATACENTER")
fi
if [[ "$RUNPOD_IMAGE" == ghcr.io/* ]]; then
  need_env RUNPOD_REGISTRY_AUTH_ID
  DC_ARGS+=(--registry-auth-id "$RUNPOD_REGISTRY_AUTH_ID")
fi

echo "=== Creating GPU pod ($RUNPOD_GPU_ID) ==="
POD_JSON="$(runpodctl pod create \
  --name "$RUNPOD_POD_NAME" \
  --image "$RUNPOD_IMAGE" \
  --gpu-id "$RUNPOD_GPU_ID" \
  --gpu-count 1 \
  --container-disk-in-gb "$RUNPOD_CONTAINER_DISK_GB" \
  --volume-mount-path /workspace \
  --network-volume-id "$VOLUME_ID" \
  --ports "22/tcp" \
  --ssh \
  --cloud-type SECURE \
  --wait \
  "${DC_ARGS[@]}")"
echo "$POD_JSON"
POD_ID="$(echo "$POD_JSON" | json_get id)"
[[ -n "$POD_ID" ]] || { echo "Could not parse pod id" >&2; exit 1; }
echo "Pod ready: $POD_ID"

echo "=== Resolving SSH ==="
SSH_INFO="$(runpodctl ssh info "$POD_ID")"
echo "$SSH_INFO"
SSH_CMD="$(echo "$SSH_INFO" | python - <<'PY'
import json, sys, re
raw = sys.stdin.read()
try:
    data = json.loads(raw)
except Exception:
    # Plaintext fallback: first line starting with ssh
    for line in raw.splitlines():
        if line.strip().startswith("ssh "):
            print(line.strip())
            break
    sys.exit(0)
# Common shapes: {"command": "ssh ..."} or nested
for key in ("command", "sshCommand", "cmd"):
    if isinstance(data.get(key), str) and data[key].startswith("ssh "):
        print(data[key])
        sys.exit(0)
text = json.dumps(data)
match = re.search(r"ssh [^\"\\]+", text)
if match:
    print(match.group(0))
PY
)"
[[ -n "$SSH_CMD" ]] || { echo "Could not parse SSH command from: runpodctl ssh info $POD_ID" >&2; exit 1; }
echo "SSH command: $SSH_CMD"

# Upload DINOv3 weights if present locally (Meta-gated; avoids re-requesting URL).
LOCAL_DINO="$JEPA_LOCAL_ROOT/pretrained_encoders/dinov3/dinov3_vitl16_pretrain_lvd1689m-7c1da9a5.pth"
REMOTE_BOOTSTRAP="$(mktemp)"
cat > "$REMOTE_BOOTSTRAP" <<EOF
#!/usr/bin/env bash
set -euo pipefail
export GH_TOKEN='$GH_TOKEN'
export HF_TOKEN='$HF_TOKEN'
export DINOV3_VITL_URL='${DINOV3_VITL_URL:-}'
export HUGGING_FACE_HUB_TOKEN="\$HF_TOKEN"
if [[ ! -d /workspace/jepa-imagine/.git ]]; then
  git clone --recurse-submodules "https://x-access-token:\${GH_TOKEN}@github.com/antoinedang/jepa-imagine.git" /workspace/jepa-imagine
fi
cd /workspace/jepa-imagine
git remote set-url origin "https://x-access-token:\${GH_TOKEN}@github.com/antoinedang/jepa-imagine.git"
git fetch --all --prune || true
git checkout main
git pull --ff-only || true
git submodule update --init --recursive
bash scripts/runpod_bootstrap.sh
bash scripts/runpod_preflight.sh
EOF

# Extract host/port/key from SSH command for scp.
# Example: ssh root@1.2.3.4 -p 22123 -i /path/key
SSH_HOST="$(echo "$SSH_CMD" | awk '{for(i=1;i<=NF;i++) if($i ~ /@/) print $i}')"
SSH_PORT="$(echo "$SSH_CMD" | awk '{for(i=1;i<=NF;i++) if($i=="-p"){print $(i+1); exit}}')"
SSH_KEY="$(echo "$SSH_CMD" | awk '{for(i=1;i<=NF;i++) if($i=="-i"){print $(i+1); exit}}')"
SCP_ARGS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null)
[[ -n "$SSH_PORT" ]] && SCP_ARGS+=(-P "$SSH_PORT")
[[ -n "$SSH_KEY" ]] && SCP_ARGS+=(-i "$SSH_KEY")

echo "=== Preparing remote workspace ==="
# shellcheck disable=SC2086
$SSH_CMD "mkdir -p /workspace/pretrained_encoders/dinov3 /tmp"
if [[ -f "$LOCAL_DINO" ]]; then
  echo "Uploading local DINOv3 weights ..."
  scp "${SCP_ARGS[@]}" "$LOCAL_DINO" "${SSH_HOST}:/workspace/pretrained_encoders/dinov3/"
else
  echo "Local DINOv3 weights missing at $LOCAL_DINO (set DINOV3_VITL_URL if needed)"
fi
scp "${SCP_ARGS[@]}" "$REMOTE_BOOTSTRAP" "${SSH_HOST}:/tmp/jepa_bootstrap_remote.sh"
rm -f "$REMOTE_BOOTSTRAP"

echo "=== Remote bootstrap + preflight ==="
# shellcheck disable=SC2086
$SSH_CMD "bash /tmp/jepa_bootstrap_remote.sh"

if [[ "$DO_SMOKE" -eq 1 ]]; then
  echo "=== Remote smoke eval ==="
  # shellcheck disable=SC2086
  $SSH_CMD "bash -lc 'source /workspace/jepa-imagine/scripts/runpod_env.sh && bash /workspace/jepa-imagine/scripts/runpod_run_eval.sh smoke'"
fi

cat <<EOF

=== Provision complete ===
Pod id     : $POD_ID
Volume id  : $VOLUME_ID
SSH        : $SSH_CMD

Next evals on the pod:
  bash /workspace/jepa-imagine/scripts/runpod_run_eval.sh model-compare --video-model-profile wan22_ti2v_5b
  bash /workspace/jepa-imagine/scripts/runpod_run_eval.sh prompt-compare-physics --video-model-profile wan22_ti2v_5b
  bash /workspace/jepa-imagine/scripts/runpod_run_eval.sh paper-expert
  bash /workspace/jepa-imagine/scripts/runpod_run_eval.sh runpod --video-model-profile wan22_ti2v_5b
  bash /workspace/jepa-imagine/scripts/runpod_run_eval.sh lookahead20 --video-model-profile wan22_ti2v_5b
EOF
