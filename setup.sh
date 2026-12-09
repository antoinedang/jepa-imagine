#!/usr/bin/env bash
# Back-compat wrapper. Prefer: bash init.sh
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec bash "$ROOT/init.sh" "$@"
