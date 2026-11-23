# odoo-vps

Plateforme auto-hébergée **Odoo Community 19 + WordPress** sur un VPS Ubuntu
24.04 : Docker Compose, PostgreSQL 16, MariaDB partagée, Caddy (HTTPS
automatique). Objectifs : simplicité, robustesse, reproductibilité,
documentation complète. Dimensionnement : **8 Go de RAM minimum, 16 Go
souhaitables**.

## Où lire quoi

| Besoin | Document |
|---|---|
| Vue d'ensemble illustrée (schémas, UML) | [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) |
| Architecture, secrets, procédures (migration, sauvegarde, monitoring, WordPress) | [platform/README.md](platform/README.md) |
| Commandes du quotidien | [platform/AIDE-MEMOIRE.md](platform/AIDE-MEMOIRE.md) |
| Répéter la migration sur un VPS de staging | [platform/STAGING.md](platform/STAGING.md) |
| Référence des scripts `scripts/` | [SCRIPTS.md](SCRIPTS.md) |
| Ancienne installation (Compose à la racine, `legacy/scripts/`) | [legacy/README.md](legacy/README.md), [legacy/INSTALL.md](legacy/INSTALL.md), [legacy/SCRIPTS.md](legacy/SCRIPTS.md) |
| Règles de travail du dépôt | [AGENTS.md](AGENTS.md) |

## Arborescence

```text
.
├── platform/            # projets Compose (odoo, caddy, mariadb, wordpress, backup) et docs
├── scripts/             # scripts de la plateforme (platform-*.sh, wordpress.sh, ...)
├── docs/                # architecture illustrée (schémas Mermaid)
├── tests/               # tests des scripts (python3 -m unittest tests.test_platform)
├── legacy/              # ancienne installation : scripts, docs, workflow désactivé
├── Dockerfile           # image Odoo (+ addons-requirements.txt), utilisée par la plateforme
├── compose.yaml         # Compose de l'ancienne installation, ne pas l'utiliser sur un serveur migré
├── caddy/, config/      # configuration de l'ancienne installation
└── addons/              # addons personnalisés, hors Git (clones séparés)
```

> **Attention : sur un serveur migré vers `/srv/docker`, le `compose.yaml` de
> la racine (et celui de `~/apps/odoo-vps`) appartient à l'ancienne
> installation.** Ne jamais y lancer `docker compose pull`, `up` ou `down`, ni
> le confier à un outil (Komodo : Stack, Auto Update) : il utilise des tags
> flottants (`postgres:16`, `caddy:2`) et d'anciens noms de conteneurs, sans
> rapport avec les images figées de la plateforme. Utiliser les scripts
> `scripts/platform-*.sh` (voir [platform/AIDE-MEMOIRE.md](platform/AIDE-MEMOIRE.md)).

## Vérifications

```bash
shellcheck scripts/*.sh scripts/lib/*.sh legacy/scripts/*.sh
python3 -m unittest tests.test_platform
```
