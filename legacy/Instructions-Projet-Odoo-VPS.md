# Project: Hosting a personal Odoo on a VPS (Docker)

🇫🇷 [Français](Instructions-Projet-Odoo-VPS.fr.md) · 🇬🇧 English

## Goal

Set up a modern, reproducible Odoo Community platform, close to the Odoo.sh
experience, while remaining fully self-reliant.

The accepted evolution towards an Odoo + WordPress platform is detailed in
[platform/README.md](../platform/README.md): `odoo-vps` repository kept,
common configuration without secrets, secrets per application, MariaDB shared with
one database and one user per site, explicit projects and networks, consistent
backup and restore tested before migration. Its step 1 is local; the historical
architecture and roadmap below remain those of the current Odoo installation.

## Target architecture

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

## Hosting provider

- Hetzner Cloud
- Ubuntu 24.04 LTS
- 2 vCPU
- 8 GB RAM minimum, 16 GB recommended for the Odoo + WordPress platform
- 40 GB SSD

## Historical layout

```text
./                      # current installation; target: platform/README.fr.md
├── compose.yaml
├── .env
├── config/
│   └── odoo.conf
├── addons/
├── backups/
├── filestore/
├── postgres/
└── scripts/
```

## Containers

- odoo
- postgres
- caddy
- backup (daily script)

## Principles

- All configuration is versioned in Git.
- PostgreSQL data and the filestore stay out of Git.
- Deployment via Docker Compose.
- Automatic backups.
- Automatic HTTPS with Caddy.
- One domain or subdomain per instance.

## Roadmap

### Phase 1

- [x] VPS creation
- [x] Docker installation
- [x] Docker Compose installation
- [x] Creation of the administration user
- [x] Firewall (UFW)
- [x] Fail2ban

### Phase 2

- [x] Docker Compose
- [x] PostgreSQL
- [x] Odoo
- [x] Caddy
- [x] First startup

### Phase 3

- [x] Domain name
- [x] HTTPS
- [ ] Backups (script written and tested, not yet scheduled via cron on the VPS)
- [x] GitHub
- [x] Automatic deployment

### Phase 4

- [x] Custom modules (Comics-collections, with dedicated automatic deployment)
- [x] Monitoring (disk/RAM/CPU/containers + Telegram done; external uptime (UptimeRobot) not configured yet)
- [ ] Multiple databases
- [ ] Instance creation scripts

## Git convention

    addons/
    config/
    scripts/
    compose.yaml
    .env.example
    README.fr.md

## Final goal

Being able to create a new Odoo instance in a few minutes with a single command,
while keeping a simple, portable and fully controlled architecture.
