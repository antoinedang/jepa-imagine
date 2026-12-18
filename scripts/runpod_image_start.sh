#!/usr/bin/env bash
# Container entrypoint for the slim RunPod image.
# RunPod passes the account SSH key as $PUBLIC_KEY; stock runpod/* images start
# sshd themselves, so a custom image must do it or the pod is unreachable.
set -euo pipefail

if [[ -n "${PUBLIC_KEY:-}" ]]; then
  mkdir -p /root/.ssh
  chmod 700 /root/.ssh
  echo "$PUBLIC_KEY" >> /root/.ssh/authorized_keys
  chmod 600 /root/.ssh/authorized_keys
fi

ssh-keygen -A >/dev/null 2>&1
mkdir -p /var/run/sshd
/usr/sbin/sshd

# Keep RunPod env (PUBLIC_KEY, RUNPOD_*) visible to SSH login shells.
printenv | grep -E '^(RUNPOD_|PUBLIC_KEY|NVIDIA_|CUDA_)' \
  | sed 's/^\([^=]*\)=\(.*\)$/export \1="\2"/' > /etc/profile.d/runpod_env.sh || true

exec sleep infinity
