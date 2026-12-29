#!/usr/bin/env bash
set -euo pipefail
dir=$(mktemp -d)
trap 'rm -rf -- "$dir"' EXIT
curl -fsSL https://github.com/MasonVX/filaman-proxmox-installer/archive/refs/heads/main.tar.gz |
  tar -xz --strip-components=1 -C "$dir"
if [[ ${1:-} == --existing ]]; then
  bash "$dir/setup-tools.sh" "${2:-}"
else
  bash "$dir/install-filaman.sh" "$@"
fi
