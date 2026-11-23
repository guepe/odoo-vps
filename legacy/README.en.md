# odoo-vps: legacy installation

🇫🇷 [Français](README.md) · 🇬🇧 English

> This folder contains the legacy installation of Odoo alone (Compose at the root
> of the repository, scripts in `legacy/scripts/`). For the current platform
> `/srv/docker`, see the [root README](../README.en.md). The commands below
> are run from the root of the repository.

Hosting platform for a personal Odoo Community instance on a VPS, via Docker
Compose — reproducible, versioned, close to the Odoo.sh experience.

**Evolution towards `/srv/docker` (local base, step 1)**: see
[platform/README.en.md](../platform/README.en.md) for the Odoo + WordPress
architecture, separate secrets, explicit projects/networks, and the migration,
backup and rollback procedures. Target sizing: **8 GB minimum, 16 GB
recommended**. The instructions below describe the historical Odoo installation;
the target is not deployed yet.

> **Warning: on a server migrated to `/srv/docker`, the `compose.yaml` at the
> root of this repository (and the one in `~/apps/odoo-vps`) belongs to the
> legacy installation.** Never run `docker compose pull`, `up` or `down` there,
> nor hand it over to a tool (Komodo: Stack, Auto Update): it uses floating tags
> (`postgres:16`, `caddy:2`) and old container names, unrelated to the platform's
> frozen images. Use the `scripts/platform-*.sh` scripts (see
> [platform/AIDE-MEMOIRE.en.md](../platform/AIDE-MEMOIRE.en.md)).
Day-to-day platform commands:
[platform/AIDE-MEMOIRE.en.md](../platform/AIDE-MEMOIRE.en.md).

The project details (goal, architecture, roadmap) are described in
[Instructions-Projet-Odoo-VPS.en.md](Instructions-Projet-Odoo-VPS.en.md).

**Installing on a new server** (production VPS or test machine without DNS):
see [INSTALL.en.md](INSTALL.en.md).

**Reference for all scripts** (role, parameters, variables, steps,
idempotence): see [SCRIPTS.en.md](SCRIPTS.en.md).

## Architecture

```text
Internet
    │
    ▼
Cloudflare (optional)
    │
    ▼
Caddy (automatic HTTPS)
    │
    ▼
Docker Compose
├── Odoo
├── PostgreSQL
└── Backup
```

## Directory layout

```text
.
├── compose.yaml
├── Dockerfile            # odoo image + Python dependencies of the addons
├── addons-requirements.txt
├── .env.example
├── config/
│   └── odoo.conf.example
├── caddy/
│   ├── Caddyfile
│   ├── data/            # outside Git (certificates, ACME state)
│   └── config/          # outside Git (Caddy runtime cache)
├── addons/
│   ├── comics-collections/      # outside Git, separate clone (see "Custom addons")
│   └── comics-collections-pro/  # outside Git, separate clone
├── backups/             # outside Git
├── filestore/           # outside Git
├── postgres/            # outside Git
└── legacy/scripts/
```

## Custom addons

The `odoo` service builds its own image (`Dockerfile`) instead of using the
official image as is, so that it can install the Python dependencies required by
the custom addons (`addons-requirements.txt`). `docker compose up --build`
(already in `legacy/scripts/deploy.sh`) automatically rebuilds the image when
needed — fast thanks to the Docker cache when nothing has changed.

If the installation fails with `Cannot uninstall <paquet>, RECORD file not
found. Hint: The package was installed by debian.`, a dependency requires a
newer version of a Python package provided by Debian in the official image. Add
this package to the `--ignore-installed` list of the `Dockerfile` (currently
`typing_extensions` and `idna`, required by `openai`/`anthropic`): it is then
installed in `/usr/local`, which takes precedence, without touching the Debian
package.

Each addons repository is cloned separately into `addons/<nom>/` (outside the
Git of `odoo-vps`, each with its own read-only deploy key). They are independent
Git repositories, not submodules: each can have its own automatic deployment,
without coupling their history to that of `odoo-vps`.

`addons_path = /mnt/extra-addons,/mnt/extra-addons/*` (`config/odoo.conf`): Odoo
19 accepts wildcards, so **any repository cloned into `addons/` is automatically
taken into account**, without changing the configuration. An empty folder or one
without a module is ignored with a simple warning in the logs, which also applies
to `/mnt/extra-addons` itself (it only contains repositories). To add a
repository: clone it into `addons/<nom>/`, then `docker compose restart odoo`. A
given module must exist in only one repository: in case of duplicates, Odoo takes
the first one found (alphabetical order of the folders).

`deploy.sh` automatically migrates an older `config/odoo.conf`, which only listed
`comics-collections`, to this wildcard (then restarts `odoo`).

### Comics-collections

Repository: [`guepe/Comics-collections`](https://github.com/guepe/Comics-collections)
(private, branch `19.0`). Free modules (LGPL-3): `comics_collections`,
`comic_datasource`. (`comic_shop` moved to the pro repository below;
`comic_bdgest` was removed, not installed.)

On the VPS: cloned into `addons/comics-collections/` via a dedicated deploy key
(read-only, SSH alias `github.com-comics-collections`).

Automatic deployment: every push to `19.0` triggers
`.github/workflows/deploy.yml` **in the Comics-collections repository** (not in
this one), which connects via SSH to the VPS and runs:

```bash
cd addons/comics-collections && git pull
cd ~/apps/odoo-vps && legacy/scripts/update-modules.sh
```

### Comics-collections-pro

Repository: [`guepe/Comics-collections-pro`](https://github.com/guepe/Comics-collections-pro)
(private, branch `19.0`). Paid modules (OPL-1), which depend on the free modules
above:

| Module | Role |
|---|---|
| `comic_shop` | Online shop, checkout, customer library on the portal |
| `comic_ai` | AI (Claude / OpenAI): synopsis, translations, biographies |
| `comic_ai_shop` | AI on the portal and the shop (installs automatically with `comic_shop` + `comic_ai`) |

The Python dependencies of `comic_ai` (`openai`, `anthropic`) are already in
`addons-requirements.txt`.

On the VPS: cloned into `addons/comics-collections-pro/` via a dedicated deploy
key (read-only, SSH alias `github.com-comics-collections-pro`), see
[INSTALL.en.md](INSTALL.en.md#2-create-the-github-deploy-keys).

No automatic deployment yet: the repository has no `deploy.yml` workflow. See
INSTALL.md, step 7, to set it up following the Comics-collections model.

**Migration of the existing VPS** (where `comic_shop` still comes from
`addons/comics-collections`): `comic_shop` has left the Comics-collections
repository. As soon as that repository is updated on the VPS (manual `git pull`
or push to `19.0`), Odoo can no longer find the code of `comic_shop` while the
module is installed. The pro repository must therefore be cloned **before** or at
the same time:

```bash
cd ~/apps/odoo-vps
git pull && legacy/scripts/deploy.sh          # addons_path -> /mnt/extra-addons/*
# deploy key comics-collections-pro: see INSTALL.md, step 2
git clone -b 19.0 git@github.com-comics-collections-pro:guepe/Comics-collections-pro.git addons/comics-collections-pro
git -C addons/comics-collections pull  # removes the old copy of comic_shop
legacy/scripts/update-modules.sh              # reloads comic_shop from the pro repository
```

### Updating modules (`legacy/scripts/update-modules.sh`)

`compose.yaml` contains a one-off service `odoo-update` (profile `update`, never
started by `docker compose up`) which runs
`odoo -d odoo -u <modules> --stop-after-init --http-port=8070`. It inherits from
the `odoo` service (same image, same volumes, Postgres connection via the
entrypoint): no credentials need to be passed on the command line.

```bash
legacy/scripts/update-modules.sh                 # comics_collections,comic_datasource,comic_shop
legacy/scripts/update-modules.sh mon_module      # other module(s), comma-separated
legacy/scripts/update-modules.sh all             # all installed modules
```

The script stops the `odoo` service (`docker compose stop odoo`), runs
`docker compose --profile update run --rm odoo-update`, then restarts `odoo`
(`docker compose start odoo`) — including if the update fails. Stopping `odoo` is
necessary: if its cron worker runs a scheduled task during the update, the
`ir_cron` row is locked and Odoo 19 refuses to rewrite it (`UserError: This cron
task is currently being executed and may not be modified`), which makes the `-u`
fail. The site is therefore unavailable for the duration of the update. Default
values can be overridden in `.env`: `ODOO_DB` and `ODOO_UPDATE_MODULES`.

`compose.override.yaml` (local): the volumes added to the `odoo` service are not
inherited by `odoo-update` — repeat them there.

The old command (`docker compose run --rm odoo odoo -d odoo -u ... --stop-after-init`
then `docker compose restart odoo`) remains valid.

Security: same principle as the deployment of `odoo-vps` itself — an SSH key
dedicated to this single use, restricted on the VPS side via `command=` in
`authorized_keys` (secrets `VPS_HOST`/`VPS_USER`/`VPS_SSH_KEY` of the
Comics-collections repository, distinct from those of `odoo-vps`).

Pitfall encountered and fixed: `docker compose exec` on the already running
container bypasses the entrypoint of the Odoo image (which translates the
`HOST`/`USER`/`PASSWORD` environment variables into a Postgres connection) — the
update command must use `docker compose run --rm`, like
`legacy/scripts/init-db.sh` and `legacy/scripts/update-modules.sh`, not `exec`.

## Startup (local / test)

```bash
legacy/scripts/deploy.sh
```

A single command: generates `.env` and `config/odoo.conf` with random secrets if
they do not exist yet, prepares the permissions of `filestore/`, starts Docker
Compose, then initializes the database on the very first launch (see "Database
initialization" below). Idempotent — can be re-run after a `git pull` without
breaking anything (see `legacy/scripts/deploy.sh`).

Odoo is accessible:
- via Caddy (normal flow): `http://localhost` (port 80)
- directly, for debugging (bypassing Caddy): `http://127.0.0.1:8069`

Locally (no domain name), `caddy/Caddyfile` must stay on `:80`: `https://localhost`
will fail since no certificate is possible without a real domain. On the VPS,
`caddy/Caddyfile` points to `comics.belspace.net` — Caddy automatically obtains
and renews a Let's Encrypt certificate, and redirects `http://` to `https://`
automatically.

`config/odoo.conf` (generated by `deploy.sh`, gitignored) contains an
`admin_passwd` (master password, protects `/web/database/manager`) generated
randomly.

## Database initialization

Done automatically by `legacy/scripts/deploy.sh` on the very first launch (can
also be run on its own: `legacy/scripts/init-db.sh`). Creates and installs the
single `odoo` database (`base` module, without demo data), then displays a
**temporary** admin password — to be changed immediately after the first login
(**Réglages > Mon profil > Changer le mot de passe** (Settings > My Profile > Change Password)).

With `list_db = False` and `dbfilter = ^odoo$` in `config/odoo.conf`, once this
database is created, Odoo connects to it automatically: no more visible selector
or database manager (`/web/database/selector` and `/web/database/manager` remain
loadable but inert — `Access Denied` on the database list). Opening the URL goes
directly to the login screen.

Current limitation: a single fixed database (`dbfilter = ^odoo$`). Multiple Odoo
databases (Phase 4) will require revising `dbfilter`/`list_db` and probably this
script.

### Known pitfall: `filestore/` permissions

`filestore/`, `postgres/` and `backups/` are outside Git (see `.gitignore`), so
on a new clone (VPS or elsewhere), these folders do not exist yet. `deploy.sh`
takes care of it (creates `filestore/` and makes it writable before starting),
but if Docker has already created it itself as `root:root` (e.g. `docker compose
up` run manually before `deploy.sh`), the Odoo container (`uid=100 gid=101`)
cannot write its sessions there → HTTP 500 error, and `deploy.sh` cannot fix a
`root:root` folder without `sudo` either. In that case, once, manually:

```bash
sudo chown -R 100:101 filestore
docker compose restart odoo
```

`postgres/` does not have this problem: the official image fixes the permissions
of its volume itself at startup.

## Backups

```bash
legacy/scripts/backup.sh
```

PostgreSQL dump (`pg_dumpall`, compressed) + archive of the filestore, in
`backups/<horodatage>/`. Automatically purges backups older than
`BACKUP_RETENTION_DAYS` days (7 by default). Requires the `postgres` service to be
running. Meant to be called by a cron job on the VPS once it is in place.

### Encrypted off-site copy (S3, restic)

If `RESTIC_REPOSITORY` is set in `.env`, `backup.sh` additionally sends the dump
and the filestore to an S3 storage with [restic](https://restic.net), via the
one-off `backup-s3` service of `compose.yaml` (profile `backup`, image
`restic/restic`, nothing to install on the VPS). Without this variable, the
behavior stays as before: local backup only.

- **Client-side encryption**: the S3 provider only sees encrypted data. The key is
  `RESTIC_PASSWORD`. **If it is lost, the backups are unrecoverable**: keep a copy
  outside the VPS.
- **Deduplication**: only modified blocks are sent. The dump is sent uncompressed
  on purpose (a gzip file changes entirely every day).
- **Rotation**: 7 daily, 4 weekly, 12 monthly by default (`BACKUP_S3_KEEP_DAILY`,
  `_WEEKLY`, `_MONTHLY`).
- **Verification**: `restic check` on each run.
- The repository is initialized automatically on the first run. The **bucket**,
  however, must be created beforehand in the provider's console (otherwise restic
  retries for several minutes before giving up).
- Snapshots are recorded under the fixed hostname `odoo-vps`: after a migration to
  another server, the backup chain continues.
- Non-zero exit code if a step fails, local or remote.

Setup: create a bucket and an access key with the provider, set
`RESTIC_REPOSITORY`, `AWS_DEFAULT_REGION`, `RESTIC_PASSWORD` (e.g.
`openssl rand -base64 32`), `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` in `.env`
(see `.env.example`), then run `legacy/scripts/backup.sh`.

Compatible with any S3 storage. The provider is chosen only through the endpoint
and the region, without changing any code:

| Provider | `RESTIC_REPOSITORY` | `AWS_DEFAULT_REGION` | Access keys |
|---|---|---|---|
| OVHcloud | `s3:https://s3.<région>.io.cloud.ovh.net/<bucket>/odoo-vps` | `gra`, `sbg`, `rbx`, `de`… | Public Cloud → Object Storage → S3 users |
| Scaleway | `s3:https://s3.<région>.scw.cloud/<bucket>/odoo-vps` | `fr-par`, `nl-ams`, `pl-waw` | IAM → API keys |
| AWS S3 | `s3:https://s3.<région>.amazonaws.com/<bucket>/odoo-vps` | `eu-west-3` (Paris), `eu-central-1`… | IAM → dedicated user |
| Hetzner | `s3:https://<région>.your-objectstorage.com/<bucket>/odoo-vps` | `fsn1`, `nbg1`, `hel1` | Console → Object Storage → S3 credentials |

The region must match the endpoint's region. Otherwise, the provider rejects the
request signatures, with an error such as `region 'us-east-1' is wrong`. For the
access key, limit it to this bucket when the provider allows it. The repository
can change provider: create a new repository elsewhere (a new `RESTIC_REPOSITORY`)
and keep the old one until rotation makes it useless. (`restic copy` can also copy
the history over.)

Useful commands:

```bash
docker compose --profile backup run --rm backup-s3 snapshots   # list
docker compose --profile backup run --rm backup-s3 stats       # storage size
legacy/scripts/fetch-s3-backup.sh                                     # fetch the latest one
```

`fetch-s3-backup.sh` rebuilds `backups/<horodatage>-s3/` in the same format as a
local backup (`db.sql.gz` + `filestore.tar.gz`), without touching the running
database or filestore. You then restore with the procedure in
[INSTALL.en.md](INSTALL.en.md#migrating-data-from-an-old-server). For a
specific snapshot: `legacy/scripts/fetch-s3-backup.sh <id_db> <id_filestore>`.

Limitation: on macOS (Docker Desktop), restic may fail to read the mounted
filestore (`input/output error`), a problem specific to Docker Desktop's file
sharing. No effect on the Linux VPS.

Current limitation: `pg_dumpall` backs up the whole PostgreSQL cluster as a single
block. When multiple Odoo databases coexist (Phase 4), this script will probably
need to evolve to one dump per database.

## Monitoring

```bash
legacy/scripts/monitor.sh
```

Checks disk (root partition), RAM, CPU load, the state of Docker Compose
containers and **Odoo's HTTP response**:

- **direct** (`http://127.0.0.1:8069/web/health?db_server_status=1`, always
  active): returns 200 only if Odoo responds **and** reaches PostgreSQL. Detects an
  Odoo that is stuck or in error while its container is "running";
- **via Caddy** (`MONITOR_PUBLIC_URL`, e.g. `https://comics.belspace.net`,
  optional): the whole chain DNS → Caddy → HTTPS → Odoo, including an expired or
  invalid certificate.

Sends a Telegram alert **only on a state change** (a problem appears, then when it
is resolved) — not on every run, to avoid spam. Linux/VPS only (uses
`df --output`, `/proc/loadavg`).

Runs via cron every 5 minutes on the VPS:

```
*/5 * * * * /home/odoo/apps/odoo-vps/legacy/scripts/monitor.sh >> /home/odoo/.odoo-vps-monitor.log 2>&1
```

Variables (`.env`): `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID` (see below).
Optional: `MONITOR_DISK_THRESHOLD` (default 85%), `MONITOR_RAM_THRESHOLD`
(default 90%), `MONITOR_LOAD_FACTOR` (default 1.0: alerts if the 1-minute load
exceeds cores × factor), `MONITOR_PUBLIC_URL` (empty by default),
`MONITOR_HTTP_TIMEOUT` (default 10 s).

During `legacy/scripts/update-modules.sh`, Odoo is stopped on purpose: an alert,
followed by its resolution, is therefore normal if the cron runs during the update.

Pitfall encountered and fixed: `awk` (gawk, on Ubuntu) refuses `load` as a
variable name (`-v load=...`), it is a reserved word — use another name (`l`, `c`).

Deliberate limitation: this monitors the VPS **from itself** — if the VPS is
completely unreachable (network cut, VPS stopped), this script can neither detect
it nor send an alert. That is the role of an external monitoring service: create a
free account on [UptimeRobot](https://uptimerobot.com) (or equivalent), add an
HTTP(S) monitor on `https://comics.belspace.net`, and configure the Telegram and
Email Alert Contacts in their interface — no configuration on the VPS side is
needed. Not done yet; to be handled separately.

### Getting the Telegram bot and chat ID

Use a bot dedicated to this project.

1. **Create the bot**: in Telegram, open
   [@BotFather](https://t.me/BotFather), send `/newbot`, then choose a name and an
   identifier (which must end with `bot`). BotFather replies with the **token**
   (`123456789:AA...`): that is `TELEGRAM_BOT_TOKEN`. Official guide:
   [Obtain your bot token](https://core.telegram.org/bots/tutorial#obtain-your-bot-token).
2. **Start the conversation**: open the bot (the `t.me/<identifier>` link given by
   BotFather) and send it any message. Without this, it is not allowed to write to
   you.
3. **Get the chat ID**: open in a browser
   `https://api.telegram.org/bot<TOKEN>/getUpdates` (replace `<TOKEN>`). The number
   shown in `"chat":{"id":...}` is `TELEGRAM_CHAT_ID`. If the response is empty
   (`"result":[]`), send a message to the bot and reload the page. For a **group**,
   add the bot to the group and write a message there: the ID then starts with `-`.
4. **Test**:

   ```bash
   curl -s "https://api.telegram.org/bot<TOKEN>/sendMessage" \
     --data-urlencode "chat_id=<CHAT_ID>" --data-urlencode "text=test odoo-vps"
   ```

The token gives control of the bot: it stays only in `.env`, never in the
repository. If it leaks, BotFather lets you regenerate it (`/revoke`).

## VPS provisioning (Phase 1)

```bash
ssh root@<ip> 'bash -s' -- <nom_utilisateur> < legacy/scripts/bootstrap.sh
```

To be run only once, as root, on a fresh Ubuntu 24.04 VPS. Updates the system,
creates an administration user (sudo + docker group, SSH key copied from `root`),
installs Docker + Docker Compose, configures UFW (SSH, 80, 443 only) and enables
Fail2ban on SSH. Idempotent: can be re-run without side effects.

Validated on the real VPS (Hetzner, Ubuntu 24.04).

Deliberately separate from the deployment (see below): this script runs as `root`
on a VPS where nothing is cloned yet, whereas the other one runs as the
application user inside the repository.

## Deployment on the VPS

The repository is private on GitHub (`guepe/odoo-vps`). The VPS reads it via a
dedicated deploy key (generated on the VPS, private key never leaving the server),
under the SSH alias `github.com-odoo-vps` in `~/.ssh/config`.

```bash
# on the VPS, first time only
git clone git@github.com-odoo-vps:guepe/odoo-vps.git ~/apps/odoo-vps
cd ~/apps/odoo-vps
legacy/scripts/deploy.sh   # generates the secrets, starts the stack, initializes the database
```

## Automatic deployment (CI/CD)

Every push to `main` used to trigger [deploy.yml.disabled](deploy.yml.disabled)
(workflow **disabled**, stored here; to re-enable it, copy it to
`.github/workflows/deploy.yml`): GitHub Actions connects via SSH to the VPS and
runs `git pull && legacy/scripts/deploy.sh`.

Security: the SSH key used by the Action is dedicated and restricted on the VPS
side. In the `~/.ssh/authorized_keys` of the `odoo` user, the `command=` option
forces the execution of `git pull && legacy/scripts/deploy.sh` **whatever command
the client requests** (plus `no-pty`, `no-port-forwarding`, `no-X11-forwarding`,
`no-agent-forwarding`): even if the GitHub secret `VPS_SSH_KEY` leaked, it would
give access to nothing other than re-running this specific deployment — no free
shell on the VPS.

GitHub repository secrets (`guepe/odoo-vps`): `VPS_HOST`, `VPS_USER`,
`VPS_SSH_KEY`. The private key exists only in these secrets and in
`authorized_keys` on the VPS — never in the repository or anywhere else in plain
text.

Manual triggering is also possible (`workflow_dispatch`), from the repository's
Actions tab or with `gh workflow run deploy.yml`.

## Status

Stack (Odoo 19 + PostgreSQL 16 + Caddy) **deployed and working on the real VPS**,
publicly reachable over HTTPS at `https://comics.belspace.net` (valid Let's
Encrypt certificate, automatic renewal by Caddy, automatic `http → https`
redirect), with its "odoo" database already created and initialized: the URL goes
directly to the login screen, with no database selector. Every push to `main`
deploys automatically (GitHub Actions). Provisioning (Phase 1) validated in real
conditions. Private GitHub repository in place with a deploy key.

Backups: the script (`legacy/scripts/backup.sh`) exists and is tested (S3 copy via
restic tested against a local S3 server, not yet against a real provider), but its
scheduling (cron on the VPS) is deliberately on hold — to be resumed later with a
more robust approach than a simple cron.

Monitoring: disk/RAM/CPU/containers monitored from the VPS via cron + Telegram
alerts, validated in real conditions. External monitoring (uptime, via UptimeRobot
or equivalent) not set up yet.

See the roadmap in
[Instructions-Projet-Odoo-VPS.en.md](Instructions-Projet-Odoo-VPS.en.md#roadmap).

## Principles

- All configuration is versioned in Git (`addons/`, `config/`, `scripts/`, `compose.yaml`, `.env.example`).
- PostgreSQL data and the filestore stay out of Git.
- Deployment via Docker Compose.
- Automatic backups.
- Automatic HTTPS with Caddy.
- One domain or subdomain per instance.
