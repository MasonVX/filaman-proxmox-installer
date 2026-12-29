#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
[[ ${1:-} =~ ^[1-9][0-9]{2,8}$ ]] || { echo "Usage: bash setup-tools.sh CTID" >&2; exit 2; }
pct exec "$1" -- test -f /opt/filaman/compose.yaml
pct exec "$1" -- docker inspect --type container filaman-system-app >/dev/null
pct exec "$1" -- bash -c '
  file=/usr/local/bin/update
  if [[ -e $file || -L $file ]]; then
    grep -Fq "cd /opt/filaman" "$file" || { echo "Existing update command belongs to another application." >&2; exit 1; }
  fi'
pct push "$1" ./filaman-update /usr/local/bin/update --perms 0755
pct exec "$1" -- bash -c '
  hook="if [[ \$- == *i* && -t 1 ]]; then /usr/local/bin/update welcome || true; fi"
  grep -Fxq "$hook" /root/.bashrc || printf "\n%s\n" "$hook" >> /root/.bashrc'
pct exec "$1" -- /usr/local/bin/update welcome
