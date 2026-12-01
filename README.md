# odoo-vps

🇫🇷 Français · [🇬🇧 English](README.en.md)

Plateforme auto-hébergée **Odoo Community 19 + WordPress** sur un VPS Ubuntu
24.04 : Docker Compose, PostgreSQL 16, MariaDB partagée, Caddy (HTTPS
automatique). Objectifs : simplicité, robustesse, reproductibilité,
documentation complète. Dimensionnement : **8 Go de RAM minimum, 16 Go
souhaitables**.

## En un coup d'œil

```mermaid
flowchart LR
    visiteur(["Visiteur"]) -- "HTTPS" --> caddy["Caddy<br/>seul point d'entrée"]
    caddy --> odoo["Odoo 19"]
    caddy --> wp["Sites WordPress"]
    odoo --> pg[("PostgreSQL 16")]
    wp --> maria[("MariaDB")]
    scripts["scripts/ + cron"] -. "sauvegarde chiffrée" .-> s3[("Stockage S3")]
    scripts -. "alertes" .-> tg["Telegram"]
```

Chaque brique est un projet Compose distinct, relié aux autres par des réseaux
Docker explicites. Les bases n'exposent aucun port et ne sont joignables que
par leurs applications.

Le cycle d'exploitation, entièrement scripté :

```mermaid
flowchart LR
    A["Surveillance<br/>toutes les 5 min"] --> B["Alerte Telegram<br/>au changement d'état"]
    C["Sauvegarde<br/>chaque nuit"] --> D["Copie S3<br/>chiffrée"]
    D --> E["Test de restauration<br/>chaque dimanche"]
    E -- "résultat" --> A
    C -- "statut" --> A
```

Schémas détaillés (réseaux, classes UML, séquences, états) :
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Où lire quoi

| Besoin | Document |
|---|---|
| Vue d'ensemble illustrée (schémas, UML) | [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) |
| Architecture, secrets, procédures (migration, sauvegarde, monitoring, WordPress) | [platform/README.md](platform/README.md) |
| Commandes du quotidien | [platform/AIDE-MEMOIRE.md](platform/AIDE-MEMOIRE.md) |
| Répéter la migration sur un VPS de staging | [platform/STAGING.md](platform/STAGING.md) |
| Reprise sur un serveur vierge depuis S3 | [platform/REPRISE.md](platform/REPRISE.md) |
| Référence des scripts `scripts/` | [SCRIPTS.md](SCRIPTS.md) |
| Interface terminal (démo, vérification, plan de restauration, contrôle des services, journaux), sans restaurer ni démarrer | [tui/README.md](tui/README.md) |
| Ancienne installation (Compose à la racine, `legacy/scripts/`) | [legacy/README.md](legacy/README.md), [legacy/INSTALL.md](legacy/INSTALL.md), [legacy/SCRIPTS.md](legacy/SCRIPTS.md) |
| Règles de travail du dépôt | [AGENTS.md](AGENTS.md) |

## Arborescence

```text
.
├── platform/            # projets Compose (odoo, caddy, mariadb, wordpress, backup) et docs
├── scripts/             # scripts de la plateforme (platform-*.sh, wordpress.sh, ...)
├── tui/                 # interface terminal en lecture seule (OpenTUI, Bun), voir tui/README.md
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

Détection de secrets avant chaque commit (hook versionné, nécessite
[gitleaks](https://github.com/gitleaks/gitleaks), `brew install gitleaks`),
à activer une fois par clone :

```bash
git config core.hooksPath .githooks
```
