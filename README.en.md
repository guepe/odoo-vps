# odoo-vps

🇫🇷 [Français](README.md) · 🇬🇧 English

Self-hosted **Odoo Community 19 + WordPress** platform on an Ubuntu 24.04 VPS:
Docker Compose, PostgreSQL 16, shared MariaDB, Caddy (automatic HTTPS).
Goals: simplicity, robustness, reproducibility, complete documentation.
Sizing: **8 GB of RAM minimum, 16 GB recommended**.

> The French documentation is the reference; every document has an English
> translation next to it (`*.en.md`), linked from its header.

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
[docs/ARCHITECTURE.en.md](docs/ARCHITECTURE.en.md).

## Where to read what

| Need | Document |
|---|---|
| Illustrated overview (diagrams, UML) | [docs/ARCHITECTURE.en.md](docs/ARCHITECTURE.en.md) ([FR](docs/ARCHITECTURE.md)) |
| Architecture, secrets, procedures (migration, backup, monitoring, WordPress) | [platform/README.en.md](platform/README.en.md) |
| Day-to-day commands | [platform/AIDE-MEMOIRE.en.md](platform/AIDE-MEMOIRE.en.md) |
| Rehearsing the migration on a staging VPS | [platform/STAGING.en.md](platform/STAGING.en.md) |
| Recovery on a blank server from S3 | [platform/REPRISE.en.md](platform/REPRISE.en.md) |
| Reference of the `scripts/` | [SCRIPTS.en.md](SCRIPTS.en.md) |
| Terminal UI (demo, static check, restore plan, service check, logs), restores and starts nothing, French only | [tui/README.md](tui/README.md) |
| Legacy install (root Compose, `legacy/scripts/`) | [legacy/README.en.md](legacy/README.en.md), [legacy/INSTALL.en.md](legacy/INSTALL.en.md), [legacy/SCRIPTS.en.md](legacy/SCRIPTS.en.md) |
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
> [platform/AIDE-MEMOIRE.en.md](platform/AIDE-MEMOIRE.en.md)).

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
