# Script reference for the legacy installation

🇫🇷 [Français](SCRIPTS.md) · 🇬🇧 English

Scripts from [`legacy/scripts/`](scripts/), which administer the legacy Odoo
installation (`compose.yaml` at the root of the repository). For the `/srv/docker`
platform, see [../SCRIPTS.en.md](../SCRIPTS.en.md).

## Overview

| Script | Role | Where / when | Idempotent |
|---|---|---|---|
| [`bootstrap.sh`](#bootstrapsh) | Provision a new Ubuntu server | Once, as `root` | Yes |
| [`deploy.sh`](#deploysh) | Start or update the stack | At each deployment | Yes |
| [`init-db.sh`](#init-dbsh) | Create the `odoo` database | Once (called by `deploy.sh`) | **No** |
| [`update-modules.sh`](#update-modulessh) | Update Odoo modules (`-u`) | After a `git pull` of addons | Yes |
| [`backup.sh`](#backupsh) | Local backup + encrypted S3 copy | Scheduled task | Yes |
| [`fetch-s3-backup.sh`](#fetch-s3-backupsh) | Retrieve a backup from S3 | When restoring | Yes |
| [`monitor.sh`](#monitorsh) | Monitoring + Telegram alerts | Cron, every 5 min | Yes |

## Common conventions

- `set -euo pipefail`: stops at the first error, including inside a pipe.
- Each script first moves to the repository root (two levels above
  `legacy/scripts/`): it can be run from any directory.
- The configuration comes from `.env` at the root (variables exported with
  `set -a`); a variable already present in the environment is overwritten if
  `.env` also defines it.
- Messages prefixed with the script name (`[backup] ...`).
- One-off tasks go through Compose services with profiles (`odoo-update`,
  `backup-s3`), run with `docker compose run --rm`.

## `bootstrap.sh`

Provisions a **new Ubuntu 24.04** machine: up-to-date system, administration
user, Docker, firewall and Fail2ban.

```bash
# from the local machine, new VPS with key-based root access
ssh root@<ip> 'bash -s' -- <utilisateur> < legacy/scripts/bootstrap.sh

# script already present on the machine
sudo legacy/scripts/bootstrap.sh <utilisateur>
```

| Parameter | Default | Role |
|---|---|---|
| `$1` | `odoo` | Administration user to create |

Steps:

1. `apt-get update` + `apt-get upgrade`.
2. Installs `ca-certificates`, `curl`, `gnupg`, `ufw`, `fail2ban`.
3. Creates the user if it does not exist (no password, `sudo` group).
4. If `/root/.ssh/authorized_keys` exists, copies it to the user's file. ⚠️ This
   **overwrites** their existing keys.
5. Installs Docker and the Compose plugin from the official Docker repository, if
   `docker` is absent. Adds the user to the `docker` group.
6. UFW: allows SSH, 80 and 443, then enables the firewall.
7. Fail2ban: writes `/etc/fail2ban/jail.local` (`sshd` jail), enables and restarts
   the service.

Prerequisites: run as `root` (otherwise it stops with a message). Idempotent:
each step checks the existing state or rewrites the same configuration. After
running, log in again with the created user: the `docker` group only applies to a
new session.

---

## `deploy.sh`

Deploys or updates the stack on a machine where the repository is already cloned.
It is the command run by the CI/CD at each push to `main`.

```bash
legacy/scripts/deploy.sh
```

Steps:

1. **`.env`**: if absent, creates it from `.env.example` with a random
   `POSTGRES_PASSWORD`. If it exists, it is kept as is.
2. **`config/odoo.conf`**: if absent, creates it from `config/odoo.conf.example`
   with a random `admin_passwd` (master password). If it exists, it is kept.
3. **`addons_path` migration**: if `odoo.conf` contains the former default value
   (a single addons repository listed), replaces it with
   `/mnt/extra-addons,/mnt/extra-addons/*` (all repositories in `addons/`). A
   custom value is left untouched.
4. **`filestore/`**: creates it and makes it writable by the Odoo container
   (uid 100). If the rights cannot be changed (directory already owned by the
   container), continues without error.
5. `docker compose up -d --wait --build`: rebuilds the Odoo image if needed and
   waits until the services are ready.
6. Restarts `odoo` if the configuration was migrated in step 3.
7. If the `odoo` database does not exist, runs [`init-db.sh`](#init-dbsh).

Prerequisites: Docker + Compose ([`bootstrap.sh`](#bootstrapsh)), addons cloned
into `addons/`. Idempotent: never regenerates an existing secret and never resets
an existing database.

---

## `init-db.sh`

Creates the single Odoo database `odoo` and sets the password of the `admin`
user.

```bash
legacy/scripts/init-db.sh
```

Steps:

1. `odoo -d odoo -i base --without-demo=True --stop-after-init`: creates the
   database with the `base` module only, without demo data.
2. Sets a random password for `admin` via `odoo shell`.
3. Restarts `odoo` and displays the login and the **temporary password**. Change
   it right away (`Réglages → Mon profil → Changer le mot de passe`, i.e. Settings → My profile → Change password).

Prerequisites: stack running, `config/odoo.conf` in place. Uses `docker
compose run --rm`, not `exec`, so that it goes through the image's entrypoint
(which provides the Postgres connection).

⚠️ **Not idempotent.** Re-run on an existing database, it **resets the admin
password**. `deploy.sh` only calls it if the database does not exist.

---

## `update-modules.sh`

Updates Odoo modules in the database (`-u`), then restarts Odoo.

```bash
legacy/scripts/update-modules.sh                  # default modules
legacy/scripts/update-modules.sh mod_a,mod_b      # explicit list
legacy/scripts/update-modules.sh all              # all installed modules
```

| Variable (`.env`) | Default | Role |
|---|---|---|
| `ODOO_DB` | `odoo` | Database to update |
| `ODOO_UPDATE_MODULES` | `comics_collections,comic_datasource,comic_shop` | Default modules (`$1` takes precedence) |

Steps:

1. Stops `odoo`: its cron worker could lock an `ir_cron` row and make the update
   fail.
2. `docker compose --profile update run --rm odoo-update`: one-off container that
   inherits the `odoo` service (image, volumes, connection), with
   `-u <modules> --stop-after-init`.
3. Restarts `odoo`, **even if the update fails** (`trap`).

Effect: the site is unavailable during the update. Idempotent: re-running an
update already applied changes nothing. Locally, the volumes added to the `odoo`
service in `compose.override.yaml` must be repeated for `odoo-update`.

---

## `backup.sh`

Backs up the database and the filestore locally. If S3 is configured, also sends
an encrypted copy to S3 storage (restic).

```bash
legacy/scripts/backup.sh
```

| Variable (`.env`) | Default | Role |
|---|---|---|
| `BACKUP_RETENTION_DAYS` | `7` | Days of local backups kept |
| `RESTIC_REPOSITORY` | empty | restic S3 repository. Empty = no remote copy |
| `RESTIC_PASSWORD` | — | Encryption key (keep a copy **outside the VPS**) |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` | — | S3 access key |
| `AWS_DEFAULT_REGION` | — | Bucket region (e.g. `gra`, `fr-par`) |
| `BACKUP_S3_KEEP_DAILY` / `_WEEKLY` / `_MONTHLY` | `7` / `4` / `12` | Remote rotation |

Local steps:

1. Compressed `pg_dumpall` → `backups/<horodatage>/db.sql.gz` (the whole
   PostgreSQL cluster, roles and passwords included).
2. Filestore archive → `backups/<horodatage>/filestore.tar.gz`.
3. Deletes the folders in `backups/` older than `BACKUP_RETENTION_DAYS` days.

Remote steps (only if `RESTIC_REPOSITORY` is set), via the one-off service
`backup-s3`:

4. Initializes the restic repository if it does not exist yet (restic returns
   code 10). Any other error (password, network, access) stops the script.
5. Sends the **decompressed** dump (snapshot tagged `db`): restic thus only sends
   what has changed since the previous day.
6. Sends the filestore (snapshot tagged `filestore`).
7. `restic forget --prune`: daily / weekly / monthly rotation.
8. `restic check`: verifies the integrity of the repository.

Prerequisites: `postgres` service running. The S3 bucket must already exist
(otherwise restic retries for many minutes). Non-zero exit code if any step,
local or remote, fails. Provider-specific configuration (OVH, Scaleway, AWS,
Hetzner): see the [README](README.en.md#encrypted-off-site-copy-s3-restic).

---

## `fetch-s3-backup.sh`

Retrieves a backup from the restic S3 repository and rebuilds it **in the format
of a local backup**. Does not touch the live database or filestore.

```bash
legacy/scripts/fetch-s3-backup.sh                         # latest backups
legacy/scripts/fetch-s3-backup.sh <id_db> <id_filestore>  # specific snapshots

# list the available snapshots (and their ids)
docker compose --profile backup run --rm backup-s3 snapshots
```

| Parameter | Default | Role |
|---|---|---|
| `$1` | `latest` | PostgreSQL dump snapshot (tag `db`) |
| `$2` | `latest` | Filestore snapshot (tag `filestore`) |

Variables: the same as for `backup.sh` (`RESTIC_REPOSITORY`, `RESTIC_PASSWORD`,
S3 keys and region). `RESTIC_REPOSITORY` is mandatory.

Result: `backups/<horodatage>-s3/db.sql.gz` + `filestore.tar.gz`. The restore is
then done with the procedure in [INSTALL.en.md](INSTALL.en.md#migrating-data-from-an-old-server).
The restic container runs with the UID/GID of the current user, so the retrieved
files belong to that user (not to `root`). The stack does not need to be running.

---

## `monitor.sh`

Monitors the server and sends a Telegram alert **only when the state changes**:
when a problem appears, then when it is resolved.

```bash
legacy/scripts/monitor.sh
# cron: */5 * * * * /home/odoo/apps/odoo-vps/legacy/scripts/monitor.sh >> /home/odoo/.odoo-vps-monitor.log 2>&1
```

| Variable (`.env`) | Default | Role |
|---|---|---|
| `TELEGRAM_BOT_TOKEN` | **mandatory** | Telegram bot token ([how to get it](README.en.md#getting-the-telegram-bot-and-chat-id)) |
| `TELEGRAM_CHAT_ID` | **mandatory** | Conversation that receives the alerts ([how to get it](README.en.md#getting-the-telegram-bot-and-chat-id)) |
| `MONITOR_DISK_THRESHOLD` | `85` | Disk threshold (%) of the root partition |
| `MONITOR_RAM_THRESHOLD` | `90` | Used RAM threshold (%) |
| `MONITOR_STATE_FILE` | `~/.odoo-vps-monitor.state` | Known problems at the last run |
| `MONITOR_PUBLIC_URL` | empty | Public URL to check via Caddy (empty = no check) |
| `MONITOR_HTTP_TIMEOUT` | `10` | Maximum timeout (s) of an HTTP request |

Checks:

- disk (`df` on `/`) and RAM (`free`) above the thresholds;
- 1-minute CPU load greater than the number of cores;
- `postgres`, `odoo` and `caddy` containers: each must be `running`. A missing
  service (e.g. after `docker compose down`) counts as a problem;
- **Odoo directly**: `http://127.0.0.1:8069/web/health?db_server_status=1` must
  return 200. Odoo returns 500 if it cannot reach PostgreSQL;
- **public site** (if `MONITOR_PUBLIC_URL` is set): `<url>/web/health` must return
  200 via Caddy. A network error, a timeout or an invalid TLS certificate gives
  code `000` in the alert.

Since Odoo is stopped during [`update-modules.sh`](#update-modulessh), an alert
followed by its resolution is normal if the cron runs at that moment.

The state file keeps the problems from the previous run. Only differences trigger
a message (🔴 new problem, ✅ resolved), which avoids spam. Linux only (`df
--output`, `/proc/loadavg`). Does not detect a server that is completely
unreachable: for that, an external monitoring is needed (see README).
