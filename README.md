# odoo-vps

🇫🇷 [Français](README.fr.md) · 🇬🇧 English

Self-hosted **Odoo Community 19 + WordPress** platform on an Ubuntu 24.04 VPS:
Docker Compose, PostgreSQL 16, shared MariaDB, Caddy (automatic HTTPS).
Goals: simplicity, robustness, reproducibility, complete documentation.
Sizing: **8 GB of RAM minimum, 16 GB recommended**.

> English is the reference documentation; every document has a French
> translation next to it (`*.fr.md`), linked from its header.

## At a glance

```mermaid
flowchart LR
    visitor(["Visitor"]) -- "HTTPS" --> caddy["Caddy<br/>single entry point"]
    caddy --> odoo["Odoo 19"]
    caddy --> wp["WordPress sites"]
    odoo --> pg[("PostgreSQL 16")]
    wp --> maria[("MariaDB")]
    scripts["scripts/ + cron"] -. "encrypted backup" .-> s3[("S3 storage")]
    scripts -. "alerts" .-> tg["Telegram"]
```

Each building block is a separate Compose project, linked to the others by
explicit Docker networks. The databases expose no port and are reachable only
by their own applications.

The operating cycle, fully scripted:

```mermaid
flowchart LR
    A["Monitoring<br/>every 5 min"] --> B["Telegram alert<br/>on state change"]
    C["Backup<br/>every night"] --> D["Encrypted<br/>S3 copy"]
    D --> E["Restore test<br/>every Sunday"]
    E -- "result" --> A
    C -- "status" --> A
```

Detailed diagrams (networks, UML classes, sequences, states):
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Status and scope

Built for one operator's own VPS and shared as is. It migrates an existing
Odoo + WordPress installation into this layout, backs it up every night to S3
(restic), monitors it and rebuilds it on a blank server. There is **no one-command
installer** and no fresh-install wizard: the way in is to read the documentation and
rehearse on a throwaway server first.

| Tested (author's data, one Ubuntu 24.04 x86_64 VM) | Not validated |
|---|---|
| Static checks and the test suites (script tests, terminal UI tests) | A complete recovery from a blank server to a public service, timed end to end |
| Backup, S3 copy and restore test in a throwaway environment | Real certificates and the DNS cutover (`--certificats-reels`) |
| Recovery step by step: fetch, plan, apply, start, verify, Caddy local trial, stop | Obsidian (CouchDB) synchronisation after a recovery |
| The terminal UI and its Linux x86_64 binary | Any other OS or architecture; only `check-platform.sh` and `platform-fetch.sh` are translated so far (the other scripts' own messages stay in French, also in the UI log) |

A restore that passed these steps on one data set **is not a guarantee** that yours
will come back: rehearse your own recovery (see
[platform/REPRISE.md](platform/REPRISE.md)) before relying on it.

## Before you start

- **Prerequisites**: Ubuntu 24.04 (x86_64), Docker Engine with the Compose plugin,
  git and bash; an operating user in the `docker` group, **never root or `sudo`**;
  8 GB of RAM at least. For backups: an S3-compatible bucket and its keys. Optional:
  a Telegram bot (alerts), domains pointing to the server (HTTPS). To run the tests:
  `python3` and `shellcheck`. For the terminal UI: the
  [release](https://github.com/guepe/odoo-vps/releases) binary, or Bun.
- **Path**: read this page and [platform/README.md](platform/README.md); rehearse on
  a throwaway server ([platform/STAGING.md](platform/STAGING.md) for a migration,
  [platform/REPRISE.md](platform/REPRISE.md) for a recovery); only then touch a real one.
- **Never run on an existing platform**:
  - `docker compose pull`, `up` or `down` with the root `compose.yaml` (legacy install,
    see the warning below), and no Komodo Stack or Auto Update on `odoo-vps-*` projects;
  - `scripts/platform-backup.sh` or its cron on a test server that shares the S3
    repository: pruning would delete real backups;
  - `platform-restore.sh apply`, `start` or `stop` on a server that serves users: they are
    made for a blank or test server (`apply` refuses a target that is not blank);
  - `start --only caddy --certificats-reels` or `platform-monitor.sh` on a test
    server: real certificate requests, real Telegram alerts;
  - `platform-migrate-odoo.sh` or `wordpress.sh import` outside their documented procedure.
- Keep the backup secrets (restic password, S3 keys) **outside** the server.

## Where to read what

| Need | Document |
|---|---|
| Illustrated overview (diagrams, UML) | [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) ([FR](docs/ARCHITECTURE.fr.md)) |
| Architecture, secrets, procedures (migration, backup, monitoring, WordPress) | [platform/README.md](platform/README.md) |
| Day-to-day commands | [platform/AIDE-MEMOIRE.md](platform/AIDE-MEMOIRE.md) |
| Rehearsing the migration on a staging VPS | [platform/STAGING.md](platform/STAGING.md) |
| Recovery on a blank server from S3 | [platform/REPRISE.md](platform/REPRISE.md) |
| Reference of the `scripts/` | [SCRIPTS.md](SCRIPTS.md) |
| Terminal UI (French or English via `ODOO_VPS_LANG`; demo, static check, restore plan, service check, logs), restores and starts nothing | [tui/README.md](tui/README.md) |
| Legacy install (root Compose, `legacy/scripts/`) | [legacy/README.md](legacy/README.md), [legacy/INSTALL.md](legacy/INSTALL.md), [legacy/SCRIPTS.md](legacy/SCRIPTS.md) |
| Working rules of the repository | [AGENTS.md](AGENTS.md) |

## Layout

```text
.
├── platform/            # Compose projects (odoo, caddy, mariadb, wordpress, backup) and docs
├── scripts/             # platform scripts (platform-*.sh, wordpress.sh, ...)
├── tui/                 # read-only terminal UI (OpenTUI, Bun), see tui/README.md
├── docs/                # illustrated architecture (Mermaid diagrams)
├── tests/               # script tests (python3 -m unittest tests.test_platform)
├── legacy/              # legacy install: scripts, docs, disabled workflow
├── Dockerfile           # Odoo image (+ addons-requirements.txt), used by the platform
├── compose.yaml         # legacy install Compose, do not use it on a migrated server
├── caddy/, config/      # legacy install configuration
└── addons/              # custom addons, not in Git (separate clones)
```

> **Warning: on a server migrated to `/srv/docker`, the `compose.yaml` at the
> repository root (and the one in `~/apps/odoo-vps`) belongs to the legacy
> install.** Never run `docker compose pull`, `up` or `down` there, and never
> hand it to a tool (Komodo: Stack, Auto Update): it uses floating tags
> (`postgres:16`, `caddy:2`) and old container names, unrelated to the
> platform's pinned images. Use the `scripts/platform-*.sh` scripts (see
> [platform/AIDE-MEMOIRE.md](platform/AIDE-MEMOIRE.md)).

## Checks

```bash
shellcheck scripts/*.sh scripts/lib/*.sh legacy/scripts/*.sh
python3 -m unittest tests.test_platform
```

Secret detection before every commit (versioned hook, requires
[gitleaks](https://github.com/gitleaks/gitleaks), `brew install gitleaks`),
to enable once per clone:

```bash
git config core.hooksPath .githooks
```
