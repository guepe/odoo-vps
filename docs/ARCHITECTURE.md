# Platform architecture

🇫🇷 [Français](ARCHITECTURE.fr.md) · 🇬🇧 English

An illustrated overview of the **Odoo Community 19 + WordPress** platform under
`/srv/docker`. The diagrams are written in [Mermaid](https://mermaid.js.org/)
(rendered directly by GitHub and VS Code): they live in the repository, so they
are reviewed and fixed like code.

This document gives the big picture. Details, commands and safeguards are in
[platform/README.md](../platform/README.md); day-to-day commands in
[platform/AIDE-MEMOIRE.md](../platform/AIDE-MEMOIRE.md); the scripts in
[SCRIPTS.md](../SCRIPTS.md). The English documents are the reference; this page and
those documents are translated into French (`*.fr.md`).

## Contents

1. [Principles](#1-principles)
2. [Overview](#2-overview)
3. [Deployment: Compose projects and networks](#3-deployment-compose-projects-and-networks)
4. [Domain model (UML classes)](#4-domain-model-uml-classes)
5. [Directory layout and secrets](#5-directory-layout-and-secrets)
6. [Life of a request](#6-life-of-a-request)
7. [Adding a WordPress site](#7-adding-a-wordpress-site)
8. [Backup and S3 copy](#8-backup-and-s3-copy)
9. [Restore test](#9-restore-test)
10. [Migration from the legacy install](#10-migration-from-the-legacy-install)
11. [Monitoring and alerts](#11-monitoring-and-alerts)
12. [Scheduling](#12-scheduling)
13. [The scripts and their dependencies](#13-the-scripts-and-their-dependencies)
14. [Recovery on a blank server](#14-recovery-on-a-blank-server)
15. [Terminal UI](#15-terminal-ui)

---

## 1. Principles

| Principle | Implementation |
|---|---|
| Simplicity | Docker Compose, one project per building block, no needless dependency |
| Reproducibility | Images pinned by digest (`@sha256:…`), `pull_policy: never`, all code in Git |
| Secret separation | One file per secret, mounted only in the service that needs it (`*_FILE`) |
| A single public entry point | Caddy (ports 80 and 443). No database exposes a port |
| Data outside Git | Everything persistent lives under `PLATFORM_ROOT`, never in the repository |
| Idempotent scripts | Safe to rerun, clean `shellcheck` |
| Way back | The migration source stays intact, backups are tested by restoring them |

## 2. Overview

```mermaid
flowchart LR
    visitor(["Visitor"]):::ext
    admin(["Administrator"]):::ext
    cron(["server cron"]):::ext
    tg["Telegram"]:::ext
    s3[("S3 storage<br/>encrypted restic copies")]:::ext
    gh["GitHub<br/>odoo-vps repository"]:::ext

    subgraph vps["Ubuntu 24.04 VPS - Docker"]
        direction LR
        caddy["Caddy<br/>automatic HTTPS"]
        odoo["Odoo 19"]
        pg[("PostgreSQL 16")]
        wp["WordPress sites<br/>one container per site"]
        maria[("MariaDB<br/>one database per site")]
        scripts["scripts/<br/>platform-*.sh, wordpress.sh"]
        data[("PLATFORM_ROOT<br/>/srv/docker")]
    end

    visitor -- "HTTPS" --> caddy
    caddy --> odoo
    caddy --> wp
    odoo --> pg
    wp --> maria
    admin -- "SSH" --> scripts
    gh -- "git pull" --> scripts
    cron --> scripts
    scripts -- "drives" --> caddy
    scripts -- "drives" --> odoo
    scripts -- "drives" --> wp
    scripts -- "backs up" --> s3
    scripts -- "alerts" --> tg
    odoo -.- data
    pg -.- data
    wp -.- data
    maria -.- data
    caddy -.- data

    classDef ext fill:#eef,stroke:#88a
```

The `odoo-vps` repository provides the Compose files and the scripts. Data,
secrets and certificates live under `PLATFORM_ROOT` (`/srv/docker`), outside
Git.

## 3. Deployment: Compose projects and networks

Each building block is a **separate Compose project** (explicit
`--project-name`), linked to the others by three **external Docker networks**,
created once by `platform-networks.sh`.

```mermaid
flowchart TB
    internet(["Internet"])

    subgraph proxy["Network odoo-vps-proxy"]
        direction LR
        caddy["odoo-vps-caddy<br/>caddy service<br/>ports 80 and 443"]
        odoo["odoo-vps-odoo<br/>odoo service<br/>alias odoo-app"]
        wp1["odoo-vps-wp-site1<br/>wordpress service<br/>alias wp-site1"]
        wp2["odoo-vps-wp-site2<br/>wordpress service<br/>alias wp-site2"]
    end

    subgraph odb["Network odoo-vps-odoo-db (internal)"]
        direction LR
        odoo2["odoo-vps-odoo<br/>odoo service"]
        pg["odoo-vps-odoo<br/>postgres service"]
    end

    subgraph wdb["Network odoo-vps-wordpress-db (internal)"]
        direction LR
        maria["odoo-vps-mariadb<br/>mariadb service<br/>alias wordpress-db"]
        wp1b["wp-site1"]
        wp2b["wp-site2"]
        cli["cli service<br/>WP-CLI on demand"]
    end

    bk["odoo-vps-backup<br/>restic service<br/>on demand, no application network"]

    internet --> caddy
    caddy --> odoo
    caddy --> wp1
    caddy --> wp2
    odoo2 --> pg
    wp1b --> maria
    wp2b --> maria
    cli --> maria
    diag["127.0.0.1:8069<br/>diagnostic access"] -.-> odoo
```

Key points:

- Both database networks are `internal`: no way out to the Internet, no port
  published on the host.
- The `odoo` container is on two networks (proxy and database), and so is each
  WordPress site (proxy and MariaDB). A WordPress site never reaches
  PostgreSQL, and Odoo never reaches MariaDB.
- The `cli` service (WP-CLI, `cli` profile) and the `backup` project (restic)
  only run on demand.
- Each site has its own MariaDB user, limited to its `wp_<site>` database
  (never root, never `GRANT OPTION`).

## 4. Domain model (UML classes)

The notions handled by the Compose files and the scripts, and how they relate.

```mermaid
classDiagram
    direction LR

    class Platform {
        PLATFORM_ROOT
        common .env without secrets
    }
    class ComposeProject {
        name
        compose.yaml file
    }
    class Service {
        name
        healthcheck
        pull_policy = never
    }
    class Image {
        immutable reference
        sha256 digest
    }
    class Network {
        name
        internal : bool
        external : bool
    }
    class Secret {
        file path
        mode 440 or 444
    }
    class Volume {
        folder under PLATFORM_ROOT
        bind mount
    }
    class WordPressSite {
        identifier
        domains
        table prefix
        wp_site database and user
    }
    class BackupSet {
        UTC identifier
        manifest.txt
        SHA256SUMS
    }
    class S3Copy {
        restic snapshot
        tag set:identifier
    }
    class Script {
        name
        idempotent
    }

    Platform "1" *-- "many" ComposeProject
    ComposeProject "1" *-- "many" Service
    Service "many" --> "1" Image : uses
    Service "many" --> "many" Network : joins
    Service "many" --> "many" Secret : reads via FILE
    Service "many" --> "many" Volume : mounts
    WordPressSite "1" --> "1" ComposeProject : odoo-vps-wp-site
    WordPressSite "1" --> "1" Secret : db_password
    Platform "1" --> "many" BackupSet : backups
    BackupSet "1" --> "0..1" S3Copy : copy
    BackupSet ..> Image : records the images
    Script ..> Platform : reads the .env without executing it
    Script ..> ComposeProject : drives
    Script ..> BackupSet : creates or restores
```

## 5. Directory layout and secrets

```text
/srv/docker/                     PLATFORM_ROOT, outside Git
├── odoo-vps/                    this repository (Compose, scripts)
├── .env                         paths, images, non-secret names
├── secrets/                     mode 700
│   ├── odoo/                    postgres_password, odoo.conf
│   ├── mariadb/                 root_password
│   ├── wordpress/<site>/        db_password
│   ├── backup/                  restic_repository, restic_password, aws_credentials
│   └── monitor/                 telegram_bot_token, telegram_chat_id
├── caddy/                       Caddyfile, sites/<site>.caddy, data/ (certificates), config/
├── odoo/                        addons/, filestore/, postgres/
├── mariadb/data/
├── wordpress/<site>/            site.env, html/
└── backups/<identifier>/        consistent sets + backup-status.log, restore-tests.log
```

Which service reads which secret:

```mermaid
flowchart LR
    s1["postgres_password"] --> pg["postgres"]
    s1 --> odoo["odoo"]
    s2["odoo.conf<br/>read-only"] --> odoo
    s3["mariadb/root_password"] --> maria["mariadb"]
    s4["wordpress/site/db_password"] --> wp["the site's wordpress"]
    s4 --> cli["the site's cli"]
    s5["backup/*"] --> restic["restic"]
    s6["monitor/*"] --> mon["platform-monitor.sh"]
```

The MariaDB root password is never mounted in WordPress: the scripts read it
inside the MariaDB container to create or check a site's database.

## 6. Life of a request

```mermaid
sequenceDiagram
    autonumber
    actor V as Visitor
    participant C as Caddy
    participant O as Odoo
    participant P as PostgreSQL
    participant W as Site WordPress
    participant M as MariaDB

    V->>C: HTTPS https://odoo.example.com
    Note over C: Let's Encrypt certificate, renewed by Caddy
    C->>O: HTTP odoo-app:8069
    O->>P: SQL queries
    P-->>O: data
    O-->>C: page
    C-->>V: response

    V->>C: HTTPS https://site.example.com
    C->>W: HTTP wp-site:80
    W->>M: SQL queries as user wp_site
    M-->>W: data
    W-->>C: page
    C-->>V: response
```

Routing comes from the `Caddyfile` (Odoo) and from one
`caddy/sites/<site>.caddy` file per WordPress site, generated by
`wordpress.sh`.

## 7. Adding a WordPress site

`scripts/wordpress.sh <root> add <site> <domains…>`, then `import` to bring in
an existing site.

```mermaid
sequenceDiagram
    autonumber
    actor A as Administrator
    participant S as wordpress.sh
    participant M as MariaDB
    participant W as Project odoo-vps-wp-site
    participant C as Caddy

    A->>S: add site domain1 domain2
    S->>S: create site.env and html/
    S->>S: generate secrets/wordpress/site/db_password
    S->>M: create wp_site and its user, ALL PRIVILEGES on that database only
    S->>W: up --wait
    Note over W: healthcheck: wp-config.php created, Apache answers
    W-->>S: site ready
    S->>S: write caddy/sites/site.caddy
    S->>C: reload the configuration
    S-->>A: site created

    opt existing site to bring in
        A->>S: import site dump archive
        S->>S: check both files before any action
        S->>W: stop WordPress
        S->>M: recreate an empty database then load the dump as the site user
        S->>W: restore the files, table prefix detected
        S->>W: restart
    end
```

## 8. Backup and S3 copy

`scripts/platform-backup.sh <root>`, every night. Services stay online (hot
backup, each dump is consistent on its own).

```mermaid
sequenceDiagram
    autonumber
    participant K as cron
    participant B as platform-backup.sh
    participant D as Docker
    participant E as backups/identifier.partial
    participant R as restic
    participant S as S3 storage

    K->>B: 02:30
    B->>D: Docker engine and images present?
    alt check fails
        B-->>K: immediate stop, FAILURE line in backup-status.log
    end
    B->>E: Odoo dumps (globals, databases) and MariaDB dumps (per site)
    B->>E: archives of filestore, addons, sites, Caddy, secrets
    B->>E: manifest.txt and SHA256SUMS
    B->>E: rename .partial to identifier (atomic)
    opt S3 configured
        B->>R: send the set as one snapshot (tag set:identifier)
        R->>S: encrypted copy
        S-->>R: ok
        B->>R: rotation 7 daily, 4 weekly, 12 monthly
        B->>R: restic check
        B->>E: local purge, 3 sets kept, only after the upload succeeded
    end
    B-->>K: SUCCESS line in backup-status.log
```

Contents of a set: see
[platform/README.md](../platform/README.md#backup-set).
Safeguards: a lock prevents two simultaneous backups, the set is built in a
`.partial` folder deleted on failure, nothing is purged until the S3 copy has
succeeded.

## 9. Restore test

`scripts/platform-restore-test.sh <root> <identifier | latest>` proves that a
backup can really be restored, in a throwaway environment.

```mermaid
flowchart TD
    A["Local set<br/>or S3 copy fetched by platform-fetch.sh"] --> B{"SHA256SUMS<br/>checksums ok?"}
    B -- no --> X["FAILURE<br/>recorded in restore-tests.log"]
    B -- yes --> C{"Completeness:<br/>is everything the manifest announces<br/>and everything that existed present?"}
    C -- no --> X
    C -- yes --> D["Throwaway internal Docker network<br/>no outside access, no published port"]
    D --> E["Odoo: databases imported<br/>attachments present in the filestore<br/>started without cron, -i or -u"]
    D --> F["Each WordPress site:<br/>imported with the site's rights only<br/>started without WP-Cron"]
    E --> G{"/web/health and /web/login<br/>answer 200?"}
    F --> H{"wp-login.php<br/>answers 200?"}
    G -- no --> X
    H -- no --> X
    G -- yes --> OK["SUCCESS<br/>duration recorded in restore-tests.log"]
    H -- yes --> OK
```

## 10. Migration from the legacy install

`scripts/platform-migrate-odoo.sh <old> <root>` moves Odoo **without any
upgrade**: same images (by ID), same data copied as is. The source is never
modified, it remains the way back.

```mermaid
stateDiagram-v2
    [*] --> Source_in_service
    Source_in_service --> Inventory : inventory
    note right of Inventory
        source still running
        records images, versions, modules
    end note
    Inventory --> Frozen_copy : freeze-copy
    note right of Frozen_copy
        start of the downtime
        return-point dump
        copy and checksum comparison
    end note
    Frozen_copy --> Frozen_copy : failure then reset-copy
    Frozen_copy --> Target_started : start
    note right of Target_started
        stop if images, versions
        or modules differ
        /web/health must answer 200
    end note
    Target_started --> Source_in_service : rollback
    Target_started --> Target_validated : manual tests passed
    Target_validated --> Source_dormant : compose.yaml renamed to compose.yaml.legacy
    Source_dormant --> [*]
```

To go back after the source was put to sleep, first restore the `compose.yaml`
file (`mv compose.yaml.legacy compose.yaml`), then run `rollback`.

## 11. Monitoring and alerts

`scripts/platform-monitor.sh <root>` runs every 5 minutes. It alerts on
Telegram **only when the state changes**.

```mermaid
flowchart LR
    subgraph checks["Checks"]
        direction TB
        c1["Disk, RAM, CPU load<br/>MONITOR_DISK_THRESHOLD, MONITOR_RAM_THRESHOLD, MONITOR_LOAD_FACTOR"]
        c2["Containers and healthchecks"]
        c3["HTTP: Odoo, public site, each WordPress"]
        c4["Docker engine and images present"]
        c5["Backup and S3 copy less than 26 h old"]
        c6["Restore test less than 35 days old"]
    end
    checks --> m["platform-monitor.sh"]
    m --> state[("state file")]
    m -- "state change" --> tg["Telegram"]
    m -- "07:30" --> report["daily report"]
    report --> tg
```

```mermaid
stateDiagram-v2
    [*] --> OK
    OK --> Problem : a check fails
    Problem --> OK : the check turns green again
    note right of Problem
        🔴 message sent once
        exit code 1 while the problem lasts
    end note
    note right of OK
        ✅ resolution message
    end note
```

`--details` lists every check with its value without sending an alert or
changing the state. The jobs watch each other: a backup missing for 26 h, a
failed or too old restore test, or the absence of the daily report, signal a
job that has stopped.

## 12. Scheduling

| When (server time) | Job | Script |
|---|---|---|
| Every 5 minutes | Monitoring and alerts | `platform-monitor.sh` |
| 07:30 (`MONITOR_TIMEZONE` time zone) | Daily report | `platform-monitor.sh` |
| Every night, 02:30 | Full backup and S3 copy | `platform-backup.sh` |
| Every Sunday, 04:00 | Restore test of the latest backup | `platform-restore-test.sh` |

```mermaid
gantt
    title A typical week
    dateFormat HH:mm
    axisFormat %H:%M
    section Every night
    Backup and S3 copy : 02:30, 60m
    section Sunday
    Restore test : 04:00, 30m
    section Every day
    Telegram report : 07:30, 5m
```

Cron times are the server's (often UTC: `timedatectl`).

## 13. The scripts and their dependencies

```mermaid
flowchart TD
    lib["scripts/lib/platform.sh<br/>reads the .env, validates the root, Compose calls"]

    prep["prepare-platform.sh<br/>layout, secrets, .env"]
    check["check-platform.sh<br/>static check"]
    net["platform-networks.sh<br/>Docker networks"]
    wps["wordpress.sh<br/>WordPress sites"]
    odoo["platform-odoo.sh<br/>image, database, modules"]
    img["platform-image.sh<br/>images pinned by digest"]
    mig["platform-migrate-odoo.sh<br/>move from the legacy install"]
    bak["platform-backup.sh<br/>set and S3 copy"]
    fet["platform-fetch.sh<br/>fetch from S3"]
    rt["platform-restore-test.sh<br/>restore test"]
    mon["platform-monitor.sh<br/>monitoring"]

    lib --> prep
    lib --> wps
    lib --> odoo
    lib --> img
    lib --> mig
    lib --> bak
    lib --> fet
    lib --> rt
    lib --> mon

    prep --> check
    net --> mig
    net --> wps
    prep --> mig
    bak --> fet
    fet --> rt
    bak -.->|"produces the set"| rt
    bak -.->|"status"| mon
    rt -.->|"result"| mon
```

The legacy install scripts (`legacy/scripts/`) are independent of these: see
[legacy/README.md](../legacy/README.md).

## 14. Recovery on a blank server

Step-by-step procedure: [platform/REPRISE.md](../platform/REPRISE.md). It
brings the platform back **without the old server and without Komodo**, from an
S3 backup set. Only three things must exist elsewhere: a deploy key for the
repository, the three backup secrets (a read-only S3 key is enough) and the
restic image reference.

```mermaid
sequenceDiagram
    autonumber
    actor O as Operator
    participant V as Blank server
    participant G as Git repository
    participant R as restic (pinned image)
    participant S as S3 storage

    O->>V: operating user, same UID and GID as the original
    V->>G: git clone (deploy key)
    V->>V: prepare-platform.sh
    O->>V: secrets/backup (3 files), RESTIC_IMAGE
    V->>R: platform-fetch.sh list
    R->>S: snapshots (tag set:identifier)
    V->>R: platform-fetch.sh identifier
    R->>S: reads the set
    V->>V: backups/s3-identifier, checksums verified
    V->>V: platform-restore.sh plan (read-only)
    V->>V: images: docker pull or load-image
    V->>V: platform-restore.sh apply, base, CouchDB, Odoo and WordPress
    V->>V: platform-restore-test.sh (throwaway environment)
    V->>V: platform-restore.sh start, then start --only caddy --local-tls (trial)
    V->>V: platform-restore.sh verify (containers, HTTP, Caddy addresses)
    Note over V: not yet: real certificates, DNS cutover, timed full recovery
```

```mermaid
flowchart LR
    subgraph done["Exists and tested"]
        direction LR
        F1["fetch"] --> F2["plan"] --> F3["apply<br/>base, CouchDB, Odoo, WordPress"] --> F4["restore-test"] --> F5["start<br/>Caddy: local trial"] --> F6["verify"]
    end
    subgraph todo["Not done"]
        direction LR
        R4["Real certificates"] --> R5["DNS cutover"]
    end
    F6 -.-> R4
```

What a real recovery on a blank VM showed, and why the steps are in this order:

- **The operator's UID must be the original server's**: `apply` restores the
  original owners, and `secrets/` is mode 700.
- **The plan reads a local set**: it does not fetch from S3. Fetching
  (`platform-fetch.sh <identifier>`) is a separate step that writes to disk.
- **Images come from two sources**: pull by digest for those that have one,
  reload from S3 (`load-image`) for Odoo and PostgreSQL, whose image only has a
  local ID.
- **`apply` leaves nothing running.** It refuses a non-blank component, never
  overwrites what exists, and records each component in `backups/restore-runs.log`.
  For Odoo, a throwaway PostgreSQL with no network imports the databases into a work
  folder, which is checked and then moved into place: on failure `odoo/` stays
  blank. For WordPress, one shared throwaway MariaDB restores all the selected sites
  (the backup does not contain its data folder) and is then placed the same way. All
  four components can be applied.
- **On a test server**, start neither Caddy (production domains, real certificate
  requests) nor `platform-monitor.sh` (real alerts), and never run
  `platform-backup.sh`: restic pruning is per host name.

## 15. Terminal UI

[`tui/`](../tui/README.md) is an **observation** layer on top of
the scripts: it holds no platform logic. It runs existing scripts with an argument
array (no shell), shows their output and exit code, and contacts nothing else. It
restores and starts nothing (`apply` and `start` are excluded); its only possible
write is the line `verify` appends to the recovery log. **DEMO** mode (the
default) runs no script.

```mermaid
flowchart LR
    op(["Operator<br/>keyboard"]) --> tui["tui/<br/>OpenTUI + Bun"]
    tui -- "closed registry<br/>no shell" --> chk["check-platform.sh"]
    tui --> fet["platform-fetch.sh<br/>list, list-images"]
    tui --> rst["platform-restore.sh<br/>plan, verify"]
    tui -. "read" .-> log[("backups/<br/>restore-tests.log<br/>restore-runs.log")]
    fet -. "read" .-> s3[("S3 storage")]
    rst -. "missing image" .-> s3
    tui ~~~ apply["Never run:<br/>apply, start, stop, load-image,<br/>--confirm, --pull-images"]
```

- The opening screen is a **summary**: last result of each action in the session
  and a global verdict (failure > incomplete > warnings > good; never green if any
  of the five checks has not run). `Enter` there runs the five read-only checks
  (`check`, `list`, `images`, `plan`, `verify`), never `apply` or `start`. Nothing
  is kept between two launches.
- A profile (`tui/profiles.json`, git-ignored) names the platform root and a
  **blank** recovery root for the plan. The `init` subcommand creates or updates it
  (idempotent, it does not open the interface).
- The plan reads a **local** set: fetch it first with
  `platform-fetch.sh <root> <id>` (writes to disk, outside the UI).
- "Plan without reported blocker" is not a recovery guarantee: warnings (Docker
  unreachable, partial components) stay visible.
- Deployment: a standalone binary (Bun embedded) copied to the machine; nothing
  is required on a production server.

---

*The diagrams are edited directly in this file. To preview them, open the file
on GitHub or use VS Code's Markdown preview (Mermaid extension if needed).*
