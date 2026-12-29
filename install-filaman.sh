#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly COMPOSE_TEMPLATE="${SCRIPT_DIR}/templates/compose.yaml"

CTID=""
IP_CIDR=""
GATEWAY=""
BRIDGE="vmbr0"
HOSTNAME="filaman"
ROOTFS_STORAGE=""
TEMPLATE_STORAGE=""
CORES="2"
MEMORY="2048"
SWAP="512"
DISK_GB="8"
PORT="8000"
ADMIN_EMAIL="admin@example.com"
ADMIN_PASSWORD=""
ADMIN_PASSWORD_GENERATED="false"
SKIP_IP_CHECK="false"
CONSOLE_MODE="tty"
TMP_DIR=""
CONTAINER_CREATED="false"

step=0
log() {
  step=$((step+1))
  if [[ -t 1 && -z ${NO_COLOR:-} ]]; then printf '\033[1;36m'; fi
  printf '[FilaMan %d/6] %s' "$step" "$*"
  if [[ -t 1 && -z ${NO_COLOR:-} ]]; then printf '\033[0m'; fi
  printf '\n'
}
die() { printf '[FilaMan] ERROR: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Install FilaMan in a new Debian 12 LXC on Proxmox.

Required:
  --ip CIDR                 Static IPv4 address, e.g. 192.168.178.60/24
  --gateway IP              IPv4 gateway, e.g. 192.168.178.1

Options:
  --console-shell           Give Proxmox console users a direct root shell
  --ctid ID                 Container ID (default: next available ID)
  --bridge NAME             Network bridge (default: vmbr0)
  --hostname NAME           Hostname (default: filaman)
  --storage NAME            LXC storage (default: auto-detect)
  --template-storage NAME   Template storage (default: auto-detect)
  --cores N                 CPU cores (default: 2)
  --memory MB               RAM in MiB (default: 2048)
  --swap MB                 Swap in MiB (default: 512)
  --disk GB                 Root disk in GiB (default: 8)
  --port PORT               FilaMan port (default: 8000)
  --admin-email EMAIL       Initial admin account (default: admin@example.com)
  --admin-password PASS     Admin password (default: securely generated)
  --skip-ip-check           Skip the ping check for an IP already in use
  -h, --help                Show this help

Example:
  ./install-filaman.sh \
    --ip 192.168.178.60/24 \
    --gateway 192.168.178.1
EOF
}

require_value() {
  [[ $# -ge 2 && -n "$2" ]] || die "Missing value for $1."
}

prompt() {
  local answer
  read -r -p "$1 [${!2:-auto}]: " answer
  if [[ -n $answer ]]; then printf -v "$2" '%s' "$answer"; fi
}

if (( $# == 0 )) && [[ -t 0 ]]; then
  echo "FilaMan | Debian 12 | Static IPv4 | Docker Compose"
  read -r -p "1) Standard (2 cores, 2048 MiB RAM, 8 GiB disk)  2) Expert [1]: " mode
  [[ ${mode:-1} =~ ^[12]$ ]] || die "Invalid mode."
  read -r -p "Static IPv4 address with prefix (required): " IP_CIDR
  read -r -p "Gateway (required): " GATEWAY
  prompt "Admin email" ADMIN_EMAIL
  if [[ $mode == 2 ]]; then
    prompt "Container ID" CTID
    prompt "Hostname" HOSTNAME
    prompt "Bridge" BRIDGE
    prompt "Root storage" ROOTFS_STORAGE
    prompt "Template storage" TEMPLATE_STORAGE
    prompt "CPU cores" CORES
    prompt "RAM (MiB)" MEMORY
    prompt "Swap (MiB)" SWAP
    prompt "Disk (GiB)" DISK_GB
    prompt "Web port" PORT
  fi
  read -r -p "Grant console users a direct root shell? [y/N] " answer
  if [[ $answer == [yY] ]]; then CONSOLE_MODE=shell; fi
  echo "$HOSTNAME | $IP_CIDR via $GATEWAY | $BRIDGE | port $PORT | console $CONSOLE_MODE"
  read -r -p "Create this new LXC? [y/N] " answer
  [[ $answer == [yY] ]] || exit 0
fi

while [[ $# -gt 0 ]]; do
  case "$1" in
    --ip) require_value "$@"; IP_CIDR="$2"; shift 2 ;;
    --gateway) require_value "$@"; GATEWAY="$2"; shift 2 ;;
    --ctid) require_value "$@"; CTID="$2"; shift 2 ;;
    --bridge) require_value "$@"; BRIDGE="$2"; shift 2 ;;
    --hostname) require_value "$@"; HOSTNAME="$2"; shift 2 ;;
    --storage) require_value "$@"; ROOTFS_STORAGE="$2"; shift 2 ;;
    --template-storage) require_value "$@"; TEMPLATE_STORAGE="$2"; shift 2 ;;
    --cores) require_value "$@"; CORES="$2"; shift 2 ;;
    --memory) require_value "$@"; MEMORY="$2"; shift 2 ;;
    --swap) require_value "$@"; SWAP="$2"; shift 2 ;;
    --disk) require_value "$@"; DISK_GB="$2"; shift 2 ;;
    --port) require_value "$@"; PORT="$2"; shift 2 ;;
    --admin-email) require_value "$@"; ADMIN_EMAIL="$2"; shift 2 ;;
    --admin-password) require_value "$@"; ADMIN_PASSWORD="$2"; shift 2 ;;
    --skip-ip-check) SKIP_IP_CHECK="true"; shift ;;
    --console-shell) CONSOLE_MODE="shell"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "Unknown option: $1" ;;
  esac
done

cleanup() {
  if [[ -n "$TMP_DIR" && "$TMP_DIR" == /tmp/filaman-proxmox.* ]]; then
    rm -rf -- "$TMP_DIR"
  fi
}

on_error() {
  local exit_code=$?
  local line=$1
  printf '[FilaMan] ERROR: Installation failed at line %s.\n' "$line" >&2
  if [[ "$CONTAINER_CREATED" == "true" ]]; then
    printf '[FilaMan] Incomplete LXC %s was retained for diagnostics.\n' "$CTID" >&2
    printf '[FilaMan] Logs: pct exec %s -- journalctl -u docker --no-pager -n 100\n' "$CTID" >&2
  fi
  exit "$exit_code"
}

trap cleanup EXIT
trap 'on_error "$LINENO"' ERR

[[ $EUID -eq 0 ]] || die "This script must run as root on the Proxmox host."
[[ -n "$IP_CIDR" ]] || die "--ip is required; DHCP is not used."
[[ -n "$GATEWAY" ]] || die "--gateway is required; DHCP is not used."
[[ -f "$COMPOSE_TEMPLATE" ]] || die "Missing template: $COMPOSE_TEMPLATE"
[[ -f "$SCRIPT_DIR/filaman-update" ]] || die "Missing filaman-update script."
[[ -f "$SCRIPT_DIR/setup-tools.sh" ]] || die "Missing setup-tools.sh."

for command_name in pct pveam pvesh pvesm python3 openssl ip ping; do
  command -v "$command_name" >/dev/null 2>&1 || die "Required command not found: $command_name"
done

[[ "$HOSTNAME" =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$ ]] || die "Invalid hostname: $HOSTNAME"
[[ "$ADMIN_EMAIL" =~ ^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$ ]] || die "Invalid admin email address."

for numeric_value in "$CORES" "$MEMORY" "$SWAP" "$DISK_GB" "$PORT"; do
  [[ "$numeric_value" =~ ^[0-9]+$ ]] || die "Numeric option contains an invalid value: $numeric_value"
done
CORES=$((10#$CORES))
MEMORY=$((10#$MEMORY))
SWAP=$((10#$SWAP))
DISK_GB=$((10#$DISK_GB))
PORT=$((10#$PORT))
(( CORES >= 1 && MEMORY >= 512 && DISK_GB >= 4 )) || die "At least 1 CPU, 512 MiB RAM, and 4 GiB disk are required."
(( PORT >= 1 && PORT <= 65535 )) || die "Port must be between 1 and 65535."

if [[ -z "$ADMIN_PASSWORD" ]]; then
  ADMIN_PASSWORD="$(openssl rand -hex 16)"
  ADMIN_PASSWORD_GENERATED="true"
fi
(( ${#ADMIN_PASSWORD} >= 12 )) || die "The admin password must be at least 12 characters long."
if [[ "$ADMIN_PASSWORD" =~ [[:space:]\$#\\\"\'] ]]; then
  die "The admin password must not contain whitespace or any of these characters: \$, #, \\, \" or '."
fi

python3 - "$IP_CIDR" "$GATEWAY" <<'PY'
import ipaddress
import sys

try:
    interface = ipaddress.IPv4Interface(sys.argv[1])
    gateway = ipaddress.IPv4Address(sys.argv[2])
except ipaddress.AddressValueError as exc:
    raise SystemExit(f"Invalid IPv4 configuration: {exc}")

if interface.network.prefixlen > 30:
    raise SystemExit("The IPv4 network must provide at least two usable addresses.")
if interface.ip in (interface.network.network_address, interface.network.broadcast_address):
    raise SystemExit("The container IP must not be a network or broadcast address.")
if gateway not in interface.network:
    raise SystemExit("The gateway is outside the specified IPv4 network.")
if gateway == interface.ip:
    raise SystemExit("The container IP and gateway must be different.")
PY

IP_ADDRESS="${IP_CIDR%/*}"
ip link show "$BRIDGE" >/dev/null 2>&1 || die "Bridge $BRIDGE does not exist."

if [[ "$SKIP_IP_CHECK" != "true" ]] && ping -c 1 -W 1 "$IP_ADDRESS" >/dev/null 2>&1; then
  die "IP $IP_ADDRESS is already responding. Use --skip-ip-check only if it is definitely available."
fi

if [[ -z "$CTID" ]]; then
  CTID="$(pvesh get /cluster/nextid)"
fi
[[ "$CTID" =~ ^[1-9][0-9]{2,8}$ ]] || die "The container ID must be between 100 and 999999999."
if [[ -e "/etc/pve/lxc/${CTID}.conf" ]] || pct status "$CTID" >/dev/null 2>&1; then
  die "Container ID $CTID is already in use."
fi

if [[ -z "$ROOTFS_STORAGE" ]]; then
  ROOTFS_STORAGE="$(pvesm status --content rootdir --enabled 1 2>/dev/null | awk 'NR > 1 && $3 == "active" { print $1; exit }')"
fi
[[ -n "$ROOTFS_STORAGE" ]] || die "No active LXC storage found; specify --storage."

if [[ -z "$TEMPLATE_STORAGE" ]]; then
  TEMPLATE_STORAGE="$(pvesm status --content vztmpl --enabled 1 2>/dev/null | awk 'NR > 1 && $3 == "active" { print $1; exit }')"
fi
[[ -n "$TEMPLATE_STORAGE" ]] || die "No active template storage found; specify --template-storage."

log "Updating the Proxmox template list."
pveam update

HOST_ARCH="$(dpkg --print-architecture)"
TEMPLATE="$(pveam available --section system | awk -v arch="$HOST_ARCH" '$2 ~ ("^debian-12-standard_.*_" arch "\\.tar\\.(zst|gz)$") { print $2 }' | sort -V | tail -n 1)"
[[ -n "$TEMPLATE" ]] || die "No Debian 12 template found for $HOST_ARCH."
TEMPLATE_VOLID="${TEMPLATE_STORAGE}:vztmpl/${TEMPLATE}"

if ! pveam list "$TEMPLATE_STORAGE" | awk -v volume="$TEMPLATE_VOLID" '$1 == volume { found=1 } END { exit !found }'; then
  log "Downloading $TEMPLATE."
  pveam download "$TEMPLATE_STORAGE" "$TEMPLATE"
else
  log "Using existing template $TEMPLATE."
fi

log "Creating unprivileged LXC $CTID with static IP $IP_CIDR."
pct create "$CTID" "$TEMPLATE_VOLID" \
  --hostname "$HOSTNAME" \
  --cores "$CORES" \
  --memory "$MEMORY" \
  --swap "$SWAP" \
  --rootfs "${ROOTFS_STORAGE}:${DISK_GB}" \
  --net0 "name=eth0,bridge=${BRIDGE},ip=${IP_CIDR},gw=${GATEWAY},type=veth" \
  --features "keyctl=1,nesting=1" \
  --unprivileged 1 \
  --onboot 1 \
  --cmode "$CONSOLE_MODE" \
  --ostype debian \
  --start 0
CONTAINER_CREATED="true"

log "Starting LXC $CTID."
pct start "$CTID"

CONTAINER_READY="false"
for _ in $(seq 1 30); do
  if pct exec "$CTID" -- true >/dev/null 2>&1; then
    CONTAINER_READY="true"
    break
  fi
  sleep 2
done
[[ "$CONTAINER_READY" == "true" ]] || die "The LXC did not become ready in time."

log "Installing Docker Engine and Compose inside the LXC."
# The quoted script is intentionally evaluated inside the LXC.
# shellcheck disable=SC2016
pct exec "$CTID" -- bash -lc '
  set -Eeuo pipefail
  export DEBIAN_FRONTEND=noninteractive
  apt-get -o Acquire::Retries=3 update
  apt-get install -y ca-certificates curl gnupg openssl
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  . /etc/os-release
  printf "deb [arch=%s signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian %s stable\n" "$(dpkg --print-architecture)" "$VERSION_CODENAME" > /etc/apt/sources.list.d/docker.list
  apt-get -o Acquire::Retries=3 update
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  systemctl enable --now docker
'

TMP_DIR="$(mktemp -d /tmp/filaman-proxmox.XXXXXX)"
SECRET_KEY="$(openssl rand -hex 32)"
CSRF_SECRET_KEY="$(openssl rand -hex 32)"
OIDC_ENC_KEY="$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '\n')"

cat > "${TMP_DIR}/.env" <<EOF
DATABASE_URL=sqlite+aiosqlite:////app/data/filaman.db
SECRET_KEY=${SECRET_KEY}
CSRF_SECRET_KEY=${CSRF_SECRET_KEY}
ADMIN_EMAIL=${ADMIN_EMAIL}
ADMIN_PASSWORD=${ADMIN_PASSWORD}
ADMIN_DISPLAY_NAME=Admin
ADMIN_LANGUAGE=de
ADMIN_SUPERADMIN=true
DEBUG=false
CORS_ORIGINS=*
PORT=${PORT}
LOG_LEVEL=INFO
LOG_FORMAT=text
OIDC_ENC_KEY=${OIDC_ENC_KEY}
EOF

pct exec "$CTID" -- install -d -m 0750 /opt/filaman
pct push "$CTID" "$COMPOSE_TEMPLATE" /opt/filaman/compose.yaml
pct push "$CTID" "${TMP_DIR}/.env" /opt/filaman/.env
pct exec "$CTID" -- chmod 0644 /opt/filaman/compose.yaml
pct exec "$CTID" -- chmod 0600 /opt/filaman/.env

log "Validating the Compose configuration and starting FilaMan."
pct exec "$CTID" -- bash -lc 'cd /opt/filaman && docker compose config --quiet && docker compose pull && docker compose up -d'

HEALTH=""
for _ in $(seq 1 48); do
  HEALTH="$(pct exec "$CTID" -- docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' filaman-system-app 2>/dev/null || true)"
  if [[ "$HEALTH" == "healthy" ]]; then
    break
  fi
  if [[ "$HEALTH" == "exited" || "$HEALTH" == "dead" ]]; then
    pct exec "$CTID" -- bash -lc 'cd /opt/filaman && docker compose logs --tail 100' || true
    die "FilaMan exited unexpectedly."
  fi
  sleep 5
done
[[ "$HEALTH" == "healthy" ]] || die "FilaMan did not become healthy in time (status: ${HEALTH:-unknown})."

bash "$SCRIPT_DIR/setup-tools.sh" "$CTID"
printf '\nFilaMan is installed.\n'
printf '  LXC-ID:       %s\n' "$CTID"
printf '  Hostname:     %s\n' "$HOSTNAME"
printf '  URL:          http://%s:%s\n' "$IP_ADDRESS" "$PORT"
printf '  Admin email:  %s\n' "$ADMIN_EMAIL"
if [[ "$ADMIN_PASSWORD_GENERATED" == "true" ]]; then
  printf '  Admin password: %s\n' "$ADMIN_PASSWORD"
fi
printf '  Configuration: /opt/filaman (inside the LXC)\n'
printf '\nRun update inside the LXC or pct exec %s -- /usr/local/bin/update on the host.\n' "$CTID"
