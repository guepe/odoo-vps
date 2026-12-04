# odoo-vps

🇫🇷 Français · [🇬🇧 English](README.md)

Plateforme auto-hébergée **Odoo Community 19 + WordPress** sur un VPS Ubuntu
24.04 : Docker Compose, PostgreSQL 16, MariaDB partagée, Caddy (HTTPS
automatique). Objectifs : simplicité, robustesse, reproductibilité,
documentation complète. Dimensionnement : **8 Go de RAM minimum, 16 Go
souhaitables**.

> L'anglais est la documentation de référence ; chaque document a une traduction
> française à côté (`*.fr.md`), liée depuis son en-tête.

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
[docs/ARCHITECTURE.fr.md](docs/ARCHITECTURE.fr.md).

## État et périmètre

Conçu pour le VPS de son auteur et partagé tel quel. Il migre une installation
Odoo + WordPress existante vers cette organisation, la sauvegarde chaque nuit sur S3
(restic), la surveille et la reconstruit sur un serveur vierge. Il n'y a **pas
d'installeur en une commande** ni d'assistant d'installation neuve : on commence par
lire la documentation et répéter sur un serveur jetable.

| Testé (données de l'auteur, une VM Ubuntu 24.04 x86_64) | Non validé |
|---|---|
| Contrôles statiques et suites de tests (scripts, interface terminal) | Une reprise complète d'un serveur vierge jusqu'à un service public, chronométrée de bout en bout |
| Sauvegarde, copie S3 et test de restauration en environnement jetable | Vrais certificats et bascule DNS (`--certificats-reels`) |
| Reprise étape par étape : fetch, plan, apply, start, verify, essai local de Caddy, stop | Synchronisation d'Obsidian (CouchDB) après une reprise |
| L'interface terminal et son binaire Linux x86_64 | Tout autre système ou architecture ; seuls `check-platform.sh` et `platform-fetch.sh` sont traduits pour l'instant (les messages propres des autres scripts restent en français, y compris dans le journal de l'interface) |

Une restauration réussie ces étapes sur un jeu de données **n'est pas une garantie**
que le vôtre reviendra : répétez votre propre reprise (voir
[platform/REPRISE.fr.md](platform/REPRISE.fr.md)) avant de vous y fier.

## Avant de commencer

- **Prérequis** : Ubuntu 24.04 (x86_64), Docker Engine avec le plugin Compose, git et
  bash ; un utilisateur d'exploitation dans le groupe `docker`, **jamais root ni
  `sudo`** ; 8 Go de RAM au minimum. Pour les sauvegardes : un bucket compatible S3 et
  ses clés. Facultatif : un bot Telegram (alertes), des domaines pointant vers le
  serveur (HTTPS). Pour les tests : `python3` et `shellcheck`. Pour l'interface
  terminal : le binaire de la [release](https://github.com/guepe/odoo-vps/releases), ou Bun.
- **Chemin** : lire cette page et [platform/README.fr.md](platform/README.fr.md) ;
  répéter sur un serveur jetable ([platform/STAGING.fr.md](platform/STAGING.fr.md) pour
  une migration, [platform/REPRISE.fr.md](platform/REPRISE.fr.md) pour une reprise) ;
  seulement ensuite toucher un serveur réel.
- **Ne jamais lancer sur une plateforme existante** :
  - `docker compose pull`, `up` ou `down` avec le `compose.yaml` de la racine (ancienne
    installation, voir l'avertissement plus bas), ni Stack ou Auto Update de Komodo sur
    les projets `odoo-vps-*` ;
  - `scripts/platform-backup.sh` ou son cron sur un serveur de test qui partage le dépôt
    S3 : l'élagage supprimerait de vraies sauvegardes ;
  - `platform-restore.sh apply`, `start` ou `stop` sur un serveur qui sert des
    utilisateurs : ils sont faits pour un serveur vierge ou de test (`apply` refuse une
    cible non vierge) ;
  - `start --only caddy --certificats-reels` ou `platform-monitor.sh` sur un serveur de
    test : vraies demandes de certificats, vraies alertes Telegram ;
  - `platform-migrate-odoo.sh` ou `wordpress.sh import` hors de leur procédure documentée.
- Garder les secrets de sauvegarde (mot de passe restic, clés S3) **hors** du serveur.

## Où lire quoi

| Besoin | Document |
|---|---|
| Vue d'ensemble illustrée (schémas, UML) | [docs/ARCHITECTURE.fr.md](docs/ARCHITECTURE.fr.md) |
| Architecture, secrets, procédures (migration, sauvegarde, monitoring, WordPress) | [platform/README.fr.md](platform/README.fr.md) |
| Commandes du quotidien | [platform/AIDE-MEMOIRE.fr.md](platform/AIDE-MEMOIRE.fr.md) |
| Répéter la migration sur un VPS de staging | [platform/STAGING.fr.md](platform/STAGING.fr.md) |
| Reprise sur un serveur vierge depuis S3 | [platform/REPRISE.fr.md](platform/REPRISE.fr.md) |
| Référence des scripts `scripts/` | [SCRIPTS.fr.md](SCRIPTS.fr.md) |
| Interface terminal (français ou anglais via `ODOO_VPS_LANG` ; démo, vérification, plan de restauration, contrôle des services, journaux), sans restaurer ni démarrer | [tui/README.fr.md](tui/README.fr.md) |
| Ancienne installation (Compose à la racine, `legacy/scripts/`) | [legacy/README.fr.md](legacy/README.fr.md), [legacy/INSTALL.fr.md](legacy/INSTALL.fr.md), [legacy/SCRIPTS.fr.md](legacy/SCRIPTS.fr.md) |
| Règles de travail du dépôt | [AGENTS.md](AGENTS.md) |

## Arborescence

```text
.
├── platform/            # projets Compose (odoo, caddy, mariadb, wordpress, backup) et docs
├── scripts/             # scripts de la plateforme (platform-*.sh, wordpress.sh, ...)
├── tui/                 # interface terminal en lecture seule (OpenTUI, Bun), voir tui/README.fr.md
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
> `scripts/platform-*.sh` (voir [platform/AIDE-MEMOIRE.fr.md](platform/AIDE-MEMOIRE.fr.md)).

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
