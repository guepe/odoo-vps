# Script reference

🇫🇷 [Français](SCRIPTS.fr.md) · 🇬🇧 English

Scripts for the `/srv/docker` platform (Odoo + WordPress), in
[`scripts/`](scripts/): what they do, their parameters, their prerequisites and
their effects. Architecture and procedures: [platform/README.md](platform/README.md);
day-to-day commands: [platform/AIDE-MEMOIRE.md](platform/AIDE-MEMOIRE.md).

They share [`scripts/lib/platform.sh`](scripts/lib/platform.sh) (reading the
`.env` without executing it, validating the root, per-project Compose calls).
The scripts of the former installation are in [`legacy/`](legacy/):
[legacy/SCRIPTS.md](legacy/SCRIPTS.md).

## Overview

| Script | Role |
|---|---|
| [`prepare-platform.sh`](#prepare-platformsh) | Prepare the directory layout, secrets and configuration |
| [`check-platform.sh`](#check-platformsh) | Statically validate a prepared directory layout |
| [`platform-networks.sh`](#platform-networkssh) | Create or verify the external Docker networks |
| [`wordpress.sh`](#wordpresssh) | Manage WordPress sites |
| [`platform-backup.sh`](#platform-backupsh) | Full backup + S3 copy |
| [`platform-fetch.sh`](#platform-fetchsh) | Retrieve a set from S3 |
| [`platform-restore-test.sh`](#platform-restore-testsh) | Test the restore in a disposable environment |
| [`platform-restore.sh`](#platform-restoresh) | Rebuild the platform on a blank server (`plan`, `apply`, `start`, `stop`, `verify`) |
| [`platform-monitor.sh`](#platform-monitorsh) | Monitoring and Telegram alerts |
| [`platform-image.sh`](#platform-imagesh) | Update an image pinned by digest |
| [`platform-migrate-odoo.sh`](#platform-migrate-odoosh) | Move Odoo from the former installation |
| [`platform-odoo.sh`](#platform-odoosh) | Odoo image, database, modules |

## Language

The scripts read the `ODOO_VPS_LANG` environment variable, the same as the
[terminal UI](tui/README.md#language): `fr` (default) or `en`, case-insensitive.
When it is absent or has an unknown value, messages are in French, so existing
setups do not change. Mechanism: the `msg` function of
[`scripts/lib/i18n.sh`](scripts/lib/i18n.sh) and the catalogues
[`messages.fr.sh`](scripts/lib/messages.fr.sh) and
[`messages.en.sh`](scripts/lib/messages.en.sh).

The migration is progressive. Translated so far: `check-platform.sh` and
`platform-fetch.sh` (`list`, `list-images`, `load-image`, fetching a set). The
common messages of [`scripts/lib/platform.sh`](scripts/lib/platform.sh) are
translated too: invalid root, missing `.env`, `PLATFORM_ROOT` mismatch, Docker
engine unreachable, empty `CADDY_IMAGE`, health wait, image repair hint. Every
script that sources `platform.sh` (`platform-backup.sh`, `platform-migrate-odoo.sh`,
`platform-image.sh`, `platform-monitor.sh`, `platform-restore-test.sh`,
`platform-odoo.sh`, `platform-restore.sh`, `wordpress.sh`) therefore prints
**those** messages in English with `ODOO_VPS_LANG=en`, but its own messages stay in
French: the output is **mixed** until these scripts are migrated. The terminal UI
passes its language to the scripts it launches.

```bash
ODOO_VPS_LANG=en scripts/check-platform.sh /srv/docker
ODOO_VPS_LANG=en scripts/platform-fetch.sh /srv/docker list
```

## `prepare-platform.sh`

Prepares the base described in [platform/README.md](platform/README.md), in
an absolute destination passed explicitly:

```bash
scripts/prepare-platform.sh /tmp/odoo-platform-local
```

Prerequisites: Bash and the usual system tools (`mkdir`, `chmod`, `sed`, `cp`).
Creates the persistent, private directories, the common `.env` from
`platform/.env.example`, and the sample local Caddyfile. It does not accept the
root `/`, relative paths, or paths containing an apostrophe, a dollar sign or a
newline. Paths with spaces are accepted.

Idempotent: keeps any existing file and its contents; enforces mode 700 on the
known private directories without changing the data recursively. No secret is
generated. No service, Docker network, connection to the VPS, data copy or
change to the historical installation. Images, secrets and application
permissions still have to be provided before a startup.

## `check-platform.sh`

Statically validates a prepared directory layout:

```bash
scripts/check-platform.sh /tmp/odoo-platform-local
```

Prerequisites: Bash, Docker CLI with Compose, the common `.env`, the Caddyfile
and the required private Odoo/MariaDB files, all non-empty. Does not need the
Docker engine: it only uses `docker compose config`. Enforces the file and the
name of each of the three projects, and rejects mutable image references.
Also validates each WordPress site present (`wordpress/<site>/site.env`): non-empty
secret, Compose template, immutable WordPress and WP-CLI images.
Never loads the `.env` as a shell script. A required file is reported as
"absent ou vide" (absent or empty) or, when a directory cannot be traversed by
the current user (different UID after a restore), as "illisible (accès refusé à
<directory> …)" (unreadable).

Idempotent and read-only. Returns a non-zero code if the preparation is
incomplete or invalid. This validation does not confirm the presence of the
images, their versions, the permissions inside the containers or the ability to
restore; these checks are planned for the following steps.

Language: `check-platform.sh` prints its messages in French (default) or English,
see [Language](#language). Example: `ODOO_VPS_LANG=en scripts/check-platform.sh /srv/docker`.
The messages quoted above ("absent ou vide", "illisible") are the French ones.

## `platform-networks.sh`

Creates the three external Docker networks of the platform, or verifies those
that already exist:

```bash
scripts/platform-networks.sh
```

| Network | Type | Members |
|---|---|---|
| `odoo-vps-proxy` | bridge | Caddy, Odoo, WordPress front-ends |
| `odoo-vps-odoo-db` | internal bridge | Odoo, PostgreSQL |
| `odoo-vps-wordpress-db` | internal bridge | MariaDB, WordPress sites |

Prerequisites: Docker engine. Idempotent: an existing network is never modified
or deleted; if it does not have the expected driver or internal setting, the
script stops with an error. Run it once before the first startup of the
platform's projects.

## `wordpress.sh`

Manages the platform's WordPress sites: one Compose project
`odoo-vps-wp-<site>` per site (template `platform/wordpress/compose.yaml`), one
database and one user `wp_<site>` in the shared MariaDB. Context:
[platform/README.md](platform/README.md#wordpress-sites--step-2).

```bash
scripts/wordpress.sh <racine> add <site> <domaine> [autres domaines...]
scripts/wordpress.sh <racine> up [<site>]
scripts/wordpress.sh <racine> import <site> <dump.sql[.gz|.bz2|.xz]> <archive.tar[.gz|.bz2|.xz]>
scripts/wordpress.sh <racine> wp <site> <commande wp-cli...>
scripts/wordpress.sh <racine> list
scripts/wordpress.sh <racine> remove <site> [--confirm=<site>]
```

| Command | Effect |
|---|---|
| `add` | Creates `wordpress/<site>/site.env` and `html/`, the secret `secrets/wordpress/<site>/db_password` (if absent), the database and the user; writes `caddy/sites/<site>.caddy`, starts the site, reloads Caddy. On an existing site: updates the domains, does not touch the secret. |
| `up` | For one site or all: rechecks database and user, regenerates the Caddy config, starts, reloads Caddy. |
| `import` | First checks the formats (recognized by their content: SQL or tar, raw or gzip/bzip2/xz; zip refused), detects the table prefix, recreates the database empty (root) and loads the dump with the site's user (without `CREATE DATABASE`/`USE`/`DEFINER`); restores the full site from the archive except `wp-config.php`, or `wp-content` only; reports the former host's paths in `.user.ini`/`.htaccess`. |
| `wp` | One-off WP-CLI (profile `cli`, uid 33), same database and same files. |
| `list` | Sites, database, domains, container status. |
| `remove` | Asks to retype the name (or `--confirm=<site>`), backs up the site to `backups/removed-<site>-<date>/` (database, rights, files, `site.env`, secret), then deletes the container, database and user, Caddy config (reloaded), files and secret. Nothing is deleted if the backup fails. |

`<racine>` (root): absolute path prepared by `prepare-platform.sh`; its
`PLATFORM_ROOT` must match, and the ambient environment (`PLATFORM_ROOT`, `WP_*`,
`COMPOSE_*`) is ignored. `<site>`: lowercase letters, digits and hyphens, 40
characters at most; database and user `wp_<site>`, hyphens replaced by `_`. The
`.env` and `site.env` files are read, never executed.

Prerequisites: networks created (`platform-networks.sh`), project `odoo-vps-mariadb`
started, WordPress and WP-CLI images set and loaded; Caddy optional (reloaded if
it is running). `add` and `up` are idempotent. ⚠️ `import` overwrites the site's
database and files.

## `platform-backup.sh`

Full backup of the platform as one identified set, then an optional S3 copy.
Details of the content and choices:
[platform/README.md](platform/README.md#backups-s3-and-restore-test--step-3).

```bash
scripts/platform-backup.sh <racine>             # scheduled daily task
scripts/platform-backup.sh <racine> --images    # restore point: exact images included as well
scripts/platform-backup.sh <racine> --images-only  # non-pullable images (local ID) to S3
```

| Parameter (common `.env`) | Default | Role |
|---|---|---|
| `BACKUP_LOCAL_KEEP` | `3` | Local sets kept |
| `BACKUP_S3_KEEP_DAILY` / `_WEEKLY` / `_MONTHLY` | `7` / `4` / `12` | S3 rotation |
| `BACKUP_S3_REGION` | — | Region of the S3 endpoint |

Steps: lock (`backups/.backup.lock`); set built in `backups/<id>.partial`: roles
and dump of each Odoo database, filestore, addons and commits; for each site, a
MariaDB dump (`--single-transaction`, or `--lock-tables` if tables are not
InnoDB), user and rights, full site, `site.env`; Caddy (configuration,
certificates); secrets, common `.env`; manifest (expected elements, versions,
images from the `.env` and the containers); `SHA256SUMS`; rename to
`backups/<id>`. Then, if `secrets/backup/restic_repository` exists: repository
initialization if needed, upload as one snapshot (tag `set:<id>`), rotation,
`restic check`. Finally, local purge.

`--images-only`: sends to S3 the images referenced by a local ID (`sha256:…`,
for example Odoo and PostgreSQL), which cannot be fetched with `docker pull`.
One restic snapshot per image (tag `image:<reference>`, never the `platform`
tag: the set rotation does not touch them), no temporary file; skipped when
the snapshot already exists (a reference is immutable). No automatic purge.
Result per image in `backups/images-status.log` (`SAUVÉ`, `DÉJÀ PRÉSENT`,
`ÉCHEC`), never in `backup-status.log`. Non-zero exit code if an image could
not be copied.

Prerequisites: projects started (Odoo's PostgreSQL if it has data, MariaDB if
there are sites). Checked before any work: Docker engine, `CADDY_IMAGE` (archiving
tool) and, if S3 is configured, `RESTIC_IMAGE` already present; otherwise it stops
immediately with the repair command. Every run, failures included, adds a line to
`backups/backup-status.log`. Hot backup, without stopping services. On failure:
partial set deleted, partial S3 snapshot removed, **no purge**, non-zero exit code.

## `platform-fetch.sh`

Retrieves a set from S3 by its identifier and verifies its checksums.

```bash
scripts/platform-fetch.sh <racine> list
scripts/platform-fetch.sh <racine> <identifiant> [destination]
scripts/platform-fetch.sh <racine> list-images                 # local-ID images in S3
scripts/platform-fetch.sh <racine> load-image <sha256:…>       # load them back into Docker
```

Default destination: `<racine>/backups/s3-<identifiant>/`; it must not already
exist. Files belong to the current user. Does not touch any live data. Non-zero
exit code if the set is not found, incomplete, or if a checksum differs.

`load-image` reloads an image saved by `platform-backup.sh --images-only` (full
local ID required), doing nothing if it is already present, then **verifies**
that the reference exists: some Docker engines do not keep a loaded image's ID,
which is then an error.

Language: the messages are in French (default) or English, see
[Language](#language). Example: `ODOO_VPS_LANG=en scripts/platform-fetch.sh /srv/docker list`.
The `S3 not configured: <path> missing` message (French: `S3 non configuré`) comes
from this script.

## `platform-restore-test.sh`

Restores a set into a disposable, isolated environment, and checks that it is
usable.

```bash
scripts/platform-restore-test.sh <racine> latest             # latest complete local set (cron)
scripts/platform-restore-test.sh <racine> <identifiant>      # local set
scripts/platform-restore-test.sh <racine> <chemin absolu>    # retrieved set
```

Containers, **internal** Docker network (no external access) and directories
dedicated to the test; no published port; images from the set, without download.
Verifies the checksums, then the **completeness** (elements announced by the
manifest; Odoo and WordPress sites present on the platform at the date of the
set) before any restore. Odoo: roles and databases, installed modules, each
referenced attached file present, Odoo started without scheduled tasks,
`/web/health` and `/web/login` returning 200. Each WordPress site: import with
the site's rights, `siteurl`, `wp-login.php` returning 200 without WP-Cron.
Cleans everything up at the end, even on failure, and adds a line (date,
identifier, source, result, duration, details) to
`<racine>/backups/restore-tests.log`. Non-zero exit code on failure.

## `platform-restore.sh`

Rebuilds the platform on a **blank** server from a backup set, without Komodo
and without access to the original server. Five phases
(`plan`, `apply`, `start`, `stop`, `verify`), and components restored one at a time: `socle`
(secrets, `.env`, Caddy), `couchdb`, `odoo` (PostgreSQL database, filestore,
addons), then `wordpress:<site>` (the site's database and user in the shared MariaDB, files).

```bash
scripts/platform-restore.sh <racine> plan  latest|<identifiant>|<chemin> [--only socle,couchdb,odoo,wordpress:<site>]
scripts/platform-restore.sh <racine> apply <identifiant> --only socle,couchdb,odoo,wordpress:<site> --confirm=<identifiant> [--pull-images]
scripts/platform-restore.sh <racine> start <identifiant> --only odoo,couchdb,wordpress:<site> --confirm=<identifiant>
scripts/platform-restore.sh <racine> stop  <identifiant> --only odoo,couchdb,wordpress:<site>[,caddy] --confirm=<identifiant>
scripts/platform-restore.sh <racine> verify <identifiant> --only odoo,couchdb,wordpress:<site>[,caddy]
```

`plan` is **read-only**: it checks the checksums, the completeness against the
manifest, the state **of each component** (blank: no data, no secret outside
`secrets/backup`, no `odoo-vps-*` container), the required images (present,
loadable from the set, recoverable from S3 for local IDs, pullable by digest, or
blocking, including a site's own image when its `site.env` sets one) and the disk space (twice the set size, an estimate; images to pull or load are
not counted, the plan says so), then prints what
`apply` would do, with the command to run (same argument as given to the plan,
`--pull-images` if an image must be pulled). Exit code 0 if possible, 1 otherwise.

`apply` restores the **files** and loads the images, **without starting or
stopping any service** (for `odoo`, see below: a throwaway PostgreSQL with no
network imports the databases and is then removed: nothing is left running). It requires `--only` and `--confirm=<set identifier>`,
refuses any non-blank component before writing, and never overwrites anything
existing: the operator's `secrets/backup` is kept, the previous `.env` is kept as
`.env.avant-restauration`, the previous Caddyfile as `Caddyfile.avant-restauration`.
Archives are extracted in a root container (original owners and modes restored)
into `backups/.restore-<id>-<pid>/` and then moved into place by rename. `socle`
must be restored before the other components. A component already restored from
this set is skipped (marker `backups/.restored`). No download without
`--pull-images`, and only `@sha256` references. Result per component in
`backups/restore-runs.log`. Do not run as root.

**The `odoo` component.** It requires the base restored (the PostgreSQL password
comes from `secrets/odoo/`) and a blank target: no PostgreSQL data, nothing in
`odoo/filestore` and `odoo/addons`, no `odoo-vps-odoo-*` container. `apply`
extracts the filestore and addons into the work folder, starts a throwaway
PostgreSQL (`docker run`, **no network**, with the set's image, user and secret) on
a data folder inside that same work folder, imports the roles (the "role of
`POSTGRES_USER` already exists" error is the only one tolerated) and then each
database, and checks them: at least one installed module per database, every
referenced attachment present in the filestore. Only then is the container removed
and `postgres`, `filestore` and `addons` moved into `odoo/` by rename. On failure,
`odoo/` stays blank and the throwaway container is removed: it can be run again.
Odoo itself is never started.

**Component `wordpress:<site>`.** It needs the base restored (MariaDB and per-site
passwords in `secrets/`). The platform's MariaDB is **shared** by all sites and the
backup does not contain its data folder (only `db.sql`, `grants.sql`, `html.tar` and
`site.env` per site): `apply` therefore starts **one** throwaway MariaDB (`docker
run`, **no network**, the set's image and root password) on a work folder, and
restores **all the selected sites in a single run** in it. For each site: `CREATE
DATABASE` in utf8mb4, `grants.sql` (the exact production user and grants), then the
import of `db.sql` **with that user**, which proves its rights are sufficient;
checks: at least one table and the `siteurl` option in `<prefix>options`. Startup
is awaited through a TCP connection, which the temporary initialisation server does
not accept. Only then is the container removed, and `mariadb/data`, each site's
`html` and finally its `site.env` (the "site exists" marker) are moved into place by
rename. The plan refuses an already initialised MariaDB (to add a site to a running
platform: `wordpress.sh import`) and warns when only some of the set's sites are
selected. On failure nothing is placed. WordPress itself is never started.

**`start` phase.** Starts the components already restored from the set (marker
`backups/.restored`), downloading nothing and reading only the set's identifier from
it: networks (`platform-networks.sh`), MariaDB (if a site is requested and it is not
running), WordPress sites, Odoo, CouchDB, then Caddy **only** with `--only caddy`.
Each project is launched with `up -d --wait` (Compose health checks). It requires
`--only` and `--confirm`, refuses an unknown component, one not restored from this
set or already running, and never starts `platform-monitor.sh` or cron. For Caddy it
first prints the domains of the `Caddyfile` and `sites/*.caddy` and requires a choice:
`--local-tls` (Caddy's internal CA, **no ACME request**: writes
`caddy/Caddyfile.local-tls`, a copy of the restored Caddyfile with `local_certs`, which
Compose mounts instead via `CADDYFILE`) or `--certificats-reels` (real certificates).
Without either, or with both, it refuses; these options only apply to `caddy`. Journal: one `start:<project>` line per project
(`mariadb`, `wp-<site>`, `odoo`, `couchdb`, `caddy`) in `backups/restore-runs.log`. No
HTTP check: that is the `verify` phase.

**`stop` phase.** Stops the components restored from the set (same `backups/.restored`
marker as `start`), in reverse start order: Caddy, CouchDB, Odoo, WordPress sites, then
MariaDB if sites were stopped and no other runs (MariaDB cannot be named). `docker compose
down` per project, **without** removing volumes, images or files: the data stays. It
requires `--only` and `--confirm`, refuses an unknown component or one not restored from
this set (on a real server, with no marker, it therefore refuses everything), and reports
an already stopped component without error (idempotent). Journal: one `stop:<project>`
line per stop in `backups/restore-runs.log`. A `caddy/Caddyfile.local-tls` file, if any,
is kept.

**`verify` phase.** Checks the started components, changing nothing (only write: a
`verify:<component>` line in `backups/restore-runs.log`) and without `--confirm`. For
each chosen component (`odoo`, `couchdb`, `wordpress:<site>`, with `--only`): its
containers run and are neither `unhealthy` nor restarting, then an HTTP request goes
through a probe (the Caddy image's `wget`, no download) on the `odoo-vps-proxy`
network, **without Caddy or DNS**: Odoo `/web/health` and `/web/login` at 200,
WordPress `wp-login.php` at 200 (the site's domain as `Host`, `X-Forwarded-Proto:
https`), CouchDB `/_up` at 200 or 401 (401: production administrator restored,
anonymous access refused). Up to 15 attempts 2 s apart per request; skipped if the
containers are not running. Every component is checked, exit code 1 on any failure.
With `--only caddy`: Caddy runs, then every address of the `Caddyfile` and
`sites/*.caddy` is called by the same probe, connected to the Caddy container's address
(site name kept), over HTTP for `http://site` and `:80` (nameless: on Caddy's address),
over HTTPS for a bare name; path depends on the service behind it
(`/web/login` Odoo, `/wp-login.php` WordPress, `/_up` CouchDB, `/` otherwise: any
non-error answer). Limits: the restored CouchDB credentials are hashed, Obsidian
synchronisation is still to be tried by hand; the probe does not check the certificate
and bypasses DNS.

## `platform-monitor.sh`

Monitors the platform and sends a Telegram alert when the state changes. Details
of the checks: [platform/README.md](platform/README.md#monitoring--step-3).

```bash
scripts/platform-monitor.sh <racine>
scripts/platform-monitor.sh <racine> --details   # lists each check, without alert or state
# cron: */5 * * * * /srv/docker/odoo-vps/scripts/platform-monitor.sh /srv/docker >> ~/platform-monitor.log 2>&1
```

| Parameter (common `.env`) | Default | Role |
|---|---|---|
| `MONITOR_DISK_THRESHOLD` / `MONITOR_RAM_THRESHOLD` | `85` / `90` | Thresholds (%) |
| `MONITOR_LOAD_FACTOR` | `1.0` | Alert if the 1-minute load exceeds cores × factor |
| `MONITOR_HTTP_TIMEOUT` | `10` | Timeout of an HTTP request (s) |
| `MONITOR_ODOO_URL` | `http://127.0.0.1:8069` | Odoo directly |
| `MONITOR_PUBLIC_URL` | empty | Public Odoo, via Caddy |
| `MONITOR_BACKUP_MAX_AGE_HOURS` | `26` | Maximum age of the latest set |
| `MONITOR_RESTORE_TEST_MAX_AGE_DAYS` | `35` | Maximum age of the latest restore test |
| `MONITOR_DAILY_REPORT` | `07:30` | Time of the daily report (`off`: disabled) |
| `MONITOR_TIMEZONE` | `Europe/Brussels` | Time zone of this time (not the server's) |
| `MONITOR_STATE_FILE` | `~/.odoo-vps-platform-monitor.state` | Known problems at the previous run |

Optional secrets: `secrets/monitor/telegram_bot_token`,
`secrets/monitor/telegram_chat_id` (otherwise display only). Checks: system,
Docker engine, containers of each project (running state and healthcheck), images
present on the server, HTTP of Odoo and of each site, result of the latest
backup, age of the latest successful S3 copy, age of the backups, result and age
of the latest restore test. Idempotent; exit code 1 as long as a problem is
ongoing.

## `platform-image.sh`

Updates an image pinned by digest. Context:
[platform/README.md](platform/README.md#updating-an-image--step-3).

```bash
scripts/platform-image.sh <racine> <VARIABLE> <image:tag>
scripts/platform-image.sh <racine> WORDPRESS_IMAGE <image:tag> --site <site>
```

Pulls the explicit tag, writes its digest (`dépôt@sha256:...`) into the common
`.env` or the site's `site.env`, records the old value in
`backups/image-changes.log`, then displays the restart command to run after a
backup. Variables: `CADDY_IMAGE`, `MARIADB_IMAGE`, `COUCHDB_IMAGE`, `WORDPRESS_IMAGE`,
`WORDPRESS_CLI_IMAGE`, `RESTIC_IMAGE`; `ODOO_IMAGE` and `POSTGRES_IMAGE` are
refused. Idempotent: no effect if the digest is already the configured one. Does
not restart any service.

## `platform-migrate-odoo.sh`

Moves Odoo from the historical installation to the platform, without upgrade, in
four phases launched explicitly. Procedure and results of the rehearsal:
[platform/README.md](platform/README.md#odoo-move-without-upgrade--step-4).

```bash
scripts/platform-migrate-odoo.sh inventory|freeze-copy|start|rollback|reset-copy <ancien> <racine>
```

| Phase | Prerequisites | Effect |
|---|---|---|
| `inventory` | source running | inventory (images by ID, versions, modules, addons); images pinned in the target |
| `freeze-copy` | inventory done | source stopped, restore-point dump, copy of data, secrets and Caddy |
| `start` | copy done, source stopped | target started; stops if images, versions or modules differ |
| `rollback` | — | target stopped (data kept), source restarted |
| `reset-copy` | target never started | empties the target's data directories after a failed `freeze-copy` |

`<ancien>` (old): historical directory (`compose.yaml`, `.env`, `config/odoo.conf`,
`postgres/`, `filestore/`, `addons/`, `caddy/`). Files produced:
`<racine>/backups/migration/` (inventories, `pg_dumpall` dump, source `.env` and
`odoo.conf`, old Caddyfile of the target). The source is never modified. Each
phase checks the Docker engine and its preconditions, and stops with an explicit
message on any problem. Refuses to run as root (`sudo`). Each copy is verified by
checksum (type, size, rights, owner, path of each entry).

## `platform-odoo.sh`

Builds the Odoo image, creates the database, updates modules on the platform.
Context:
[platform/README.md](platform/README.md#building-the-odoo-image-and-managing-modules--step-4).

```bash
scripts/platform-odoo.sh build <racine>
scripts/platform-odoo.sh init <racine>
scripts/platform-odoo.sh update <racine> [modules|all]
```

| Command | Effect | Idempotent |
|---|---|---|
| `build` | `docker build` of the repository's Dockerfile; writes `ODOO_IMAGE` only if empty | yes (never overwrites the running image) |
| `init` | creates `ODOO_DB` (`base`, without demo data), temporary admin password | yes (no effect if the database exists) |
| `update` | checks that the modules are installed, stops Odoo, `-u`, restarts Odoo (even on failure) | yes |

Parameters (common `.env`): `ODOO_DB` (`odoo`), `ODOO_VERSION` (`19.0`),
`ODOO_UPDATE_MODULES` (`comics_collections,comic_datasource,comic_shop`),
`POSTGRES_USER`. Prerequisite: project `odoo-vps-odoo` started (healthy PostgreSQL)
for `init` and `update`.

---

## Terminal UI (`tui/`)

Not a platform script: [`tui/`](tui/README.md) is a **read-only**
terminal interface that restores and starts nothing and runs existing scripts, without
a shell and without ever modifying them (only write: `verify`'s line in
`backups/restore-runs.log`):

| Screen | Command run |
|---|---|
| Check the configuration | `check-platform.sh <root>` |
| List S3 backups / images | `platform-fetch.sh <root> list` or `list-images` |
| Restore plan | `platform-restore.sh <planRoot> plan <set> [--only <component>]` |
| Started services | `platform-restore.sh <root> verify <set> --only <components>` |
| Test and recovery logs | reads `backups/restore-tests.log` and `restore-runs.log` |

The action registry is closed: `apply`, `start`, `stop`, `load-image`, `--confirm` and
`--pull-images` are rejected by a tested guard. The script's exit code is the
only source of truth for the verdict. Details, profiles and troubleshooting:
[tui/README.md](tui/README.md).

---
