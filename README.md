# FilaMan on Proxmox

One-shot installation of FilaMan in a new, unprivileged Debian 12 LXC. Network configuration is strictly static; there is no DHCP fallback.

## Installation

Run on the Proxmox host as root. Review the [bootstrap script](bootstrap.sh) first.

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/MasonVX/filaman-proxmox-installer/main/bootstrap.sh)
```

Standard mode asks for the static address, gateway, admin email and console access.
Expert mode also configures resources, storage, networking and port. Supplying
CLI options skips the menu. Set NO_COLOR=1 to disable progress colors.

Copy the directory to the Proxmox host:

```bash
scp -r FilaMan-Proxmox root@PROXMOX-IP:/root/
ssh root@PROXMOX-IP
cd /root/FilaMan-Proxmox
```

Run the installer as root:

```bash
./install-filaman.sh \
  --ip 192.168.178.60/24 \
  --gateway 192.168.178.1
```

The next available LXC ID and suitable storage locations are detected automatically. Override them when needed:

```bash
./install-filaman.sh \
  --ctid 120 \
  --ip 192.168.178.60/24 \
  --gateway 192.168.178.1 \
  --bridge vmbr0 \
  --storage local-lvm \
  --template-storage local \
  --admin-email admin@example.com
```

Run `./install-filaman.sh --help` to see all options.

## Result

- Debian 12 in an unprivileged LXC with `nesting` and `keyctl`
- Docker Engine and Docker Compose from Docker's official repository
- official image `ghcr.io/fire-devils/filaman-system:latest`
- persistent SQLite data in the `filaman_data` Docker volume
- automatically generated secrets and, by default, an admin password
- FilaMan on port `8000`, configurable with `--port`

FilaMan's configuration files are stored at `/opt/filaman` inside the LXC. Caddy is intentionally not configured.

## Console and updates

Add `--console-shell` during installation only if everyone with Proxmox console
access should have root access inside the LXC. The default keeps the login prompt.
SSH and the FilaMan web login are unchanged.

For an existing installation, run these commands as root on the Proxmox host
from the updated installer directory. Replace 120 with your container ID.
Check that the destination is unused before copying. The last step is optional.

```bash
bash setup-tools.sh 120
pct set 120 --cmode shell
```

Reopen the console. Use `pct set 120 --cmode tty` to restore the login prompt.
Inside the LXC, run `update status`, `update logs`, or `update` as root.
Interactive root Bash sessions display the installed version, IP and URL.
On an image change, update stops FilaMan and archives the SQLite data volume,
.env and compose.yaml under /var/backups/filaman inside the LXC. Keep these
archives private and monitor disk usage. There is no automatic pruning.
If backup fails, the old container is restarted. Application migrations are
not automatically rolled back. Keep independent Proxmox backups.
Debian and Docker packages remain unchanged.

After a healthy update, the updater keeps the previous image tagged as
`ghcr.io/fire-devils/filaman-system:filaman-rollback-<image-id>` and removes
older matching rollback tags. Other tags and untracked images from earlier
installations are left alone. No global prune runs. The space estimate uses
the change in free space on the Docker filesystem and may include other writes.
Restoring an old image may also require restoring its matching database backup.

## Operations

```bash
# Status
pct exec CTID -- bash -lc 'cd /opt/filaman && docker compose ps'

# Logs
pct exec CTID -- bash -lc 'cd /opt/filaman && docker compose logs --tail 100'

# Update
pct exec CTID -- /usr/local/bin/update
```

## Sources

The Compose structure and environment variables are based on the [official FilaMan repository](https://github.com/Fire-Devils/filaman-system) and the [official installation documentation](https://docu.filaman.app/Docs/En/20-Installation-Raspberry-Pi).
