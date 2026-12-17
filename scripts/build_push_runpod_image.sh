#!/usr/bin/env bash
# Build + push the slim RunPod image to GHCR from a machine with Docker.
#
# Prerequisites:
#   - Docker installed and running
#   - GH_TOKEN (or GITHUB_TOKEN) with write:packages
#   - logged-in gh optional (for public visibility)
#
# Usage:
#   export GH_TOKEN=ghp_...
#   bash scripts/build_push_runpod_image.sh
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
IMAGE="${RUNPOD_IMAGE_REPO:-ghcr.io/antoinedang/jepa-imagine-runpod}"
TAG="${RUNPOD_IMAGE_TAG:-cu128}"
TOKEN="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
USER_NAME="${GHCR_USER:-antoinedang}"

if ! command -v docker >/dev/null 2>&1; then
  echo "ERROR: docker not found. Install Docker Desktop (Windows) or docker.io (Linux), then retry." >&2
  exit 1
fi
if [[ -z "$TOKEN" ]]; then
  echo "ERROR: set GH_TOKEN (PAT with write:packages) or GITHUB_TOKEN." >&2
  exit 1
fi

echo "Logging into ghcr.io as $USER_NAME ..."
echo "$TOKEN" | docker login ghcr.io -u "$USER_NAME" --password-stdin

echo "Building $IMAGE:$TAG ..."
docker build -f "$ROOT/scripts/Dockerfile.runpod" -t "$IMAGE:$TAG" -t "$IMAGE:latest" "$ROOT"

echo "Pushing ..."
docker push "$IMAGE:$TAG"
docker push "$IMAGE:latest"

if command -v gh >/dev/null 2>&1; then
  echo "Setting package visibility to public (RunPod pull without registry auth) ..."
  GH_TOKEN="$TOKEN" gh api \
    --method PUT \
    -H "Accept: application/vnd.github+json" \
    "/user/packages/container/jepa-imagine-runpod/visibility" \
    -f visibility=public \
    || echo "WARN: could not set public visibility; do it in GitHub Packages UI if RunPod pull fails."
fi

echo "Done: $IMAGE:$TAG"
echo "Pods should use: RUNPOD_IMAGE=$IMAGE:$TAG"
