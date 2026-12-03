# Architecture de la plateforme

🇫🇷 Français · [🇬🇧 English](ARCHITECTURE.md)

Vue d'ensemble illustrée de la plateforme **Odoo Community 19 + WordPress**
sous `/srv/docker`. Les schémas sont écrits en [Mermaid](https://mermaid.js.org/)
(rendus directement par GitHub et par VS Code) : ils vivent dans le dépôt,
donc se relisent et se corrigent comme du code.

Ce document donne la vue d'ensemble. Les détails, les commandes et les
garde-fous sont dans [platform/README.fr.md](../platform/README.fr.md) ; les
commandes du quotidien dans [platform/AIDE-MEMOIRE.fr.md](../platform/AIDE-MEMOIRE.fr.md) ;
les scripts dans [SCRIPTS.fr.md](../SCRIPTS.fr.md).

## Sommaire

1. [Principes](#1-principes)
2. [Vue d'ensemble](#2-vue-densemble)
3. [Déploiement : projets Compose et réseaux](#3-déploiement--projets-compose-et-réseaux)
4. [Modèle de domaine (classes UML)](#4-modèle-de-domaine-classes-uml)
5. [Arborescence et secrets](#5-arborescence-et-secrets)
6. [Parcours d'une requête](#6-parcours-dune-requête)
7. [Ajouter un site WordPress](#7-ajouter-un-site-wordpress)
8. [Sauvegarde et copie S3](#8-sauvegarde-et-copie-s3)
9. [Test de restauration](#9-test-de-restauration)
10. [Migration depuis l'ancienne installation](#10-migration-depuis-lancienne-installation)
11. [Monitoring et alertes](#11-monitoring-et-alertes)
12. [Planification](#12-planification)
13. [Les scripts et leurs dépendances](#13-les-scripts-et-leurs-dépendances)
14. [Reprise sur un serveur vierge](#14-reprise-sur-un-serveur-vierge)
15. [Interface terminal](#15-interface-terminal)

---

## 1. Principes

| Principe | Mise en œuvre |
|---|---|
| Simplicité | Docker Compose, un projet par brique, aucune dépendance inutile |
| Reproductibilité | Images figées par digest (`@sha256:…`), `pull_policy: never`, tout le code dans Git |
| Séparation des secrets | Un fichier par secret, monté seulement dans le service concerné (`*_FILE`) |
| Un seul point d'entrée public | Caddy (ports 80 et 443). Aucune base n'expose de port |
| Données hors Git | Tout ce qui est persistant vit sous `PLATFORM_ROOT`, jamais dans le dépôt |
| Scripts idempotents | Relançables sans effet de bord, `shellcheck` propre |
| Retour arrière | La source de la migration reste intacte, la sauvegarde est testée par restauration |

## 2. Vue d'ensemble

```mermaid
flowchart LR
    visiteur(["Visiteur"]):::ext
    admin(["Administrateur"]):::ext
    cron(["cron du serveur"]):::ext
    tg["Telegram"]:::ext
    s3[("Stockage S3<br/>copies restic chiffrées")]:::ext
    gh["GitHub<br/>dépôt odoo-vps"]:::ext

    subgraph vps["VPS Ubuntu 24.04 - Docker"]
        direction LR
        caddy["Caddy<br/>HTTPS automatique"]
        odoo["Odoo 19"]
        pg[("PostgreSQL 16")]
        wp["Sites WordPress<br/>un conteneur par site"]
        maria[("MariaDB<br/>une base par site")]
        scripts["scripts/<br/>platform-*.sh, wordpress.sh"]
        data[("PLATFORM_ROOT<br/>/srv/docker")]
    end

    visiteur -- "HTTPS" --> caddy
    caddy --> odoo
    caddy --> wp
    odoo --> pg
    wp --> maria
    admin -- "SSH" --> scripts
    gh -- "git pull" --> scripts
    cron --> scripts
    scripts -- "pilote" --> caddy
    scripts -- "pilote" --> odoo
    scripts -- "pilote" --> wp
    scripts -- "sauvegarde" --> s3
    scripts -- "alertes" --> tg
    odoo -.- data
    pg -.- data
    wp -.- data
    maria -.- data
    caddy -.- data

    classDef ext fill:#eef,stroke:#88a
```

Le dépôt `odoo-vps` fournit les fichiers Compose et les scripts. Les données,
les secrets et les certificats sont sous `PLATFORM_ROOT` (`/srv/docker`), hors
Git.

## 3. Déploiement : projets Compose et réseaux

Chaque brique est un **projet Compose distinct** (`--project-name` explicite),
relié aux autres par trois **réseaux Docker externes**, créés une fois par
`platform-networks.sh`.

```mermaid
flowchart TB
    internet(["Internet"])

    subgraph proxy["Réseau odoo-vps-proxy"]
        direction LR
        caddy["odoo-vps-caddy<br/>service caddy<br/>ports 80 et 443"]
        odoo["odoo-vps-odoo<br/>service odoo<br/>alias odoo-app"]
        wp1["odoo-vps-wp-site1<br/>service wordpress<br/>alias wp-site1"]
        wp2["odoo-vps-wp-site2<br/>service wordpress<br/>alias wp-site2"]
    end

    subgraph odb["Réseau odoo-vps-odoo-db (interne)"]
        direction LR
        odoo2["odoo-vps-odoo<br/>service odoo"]
        pg["odoo-vps-odoo<br/>service postgres"]
    end

    subgraph wdb["Réseau odoo-vps-wordpress-db (interne)"]
        direction LR
        maria["odoo-vps-mariadb<br/>service mariadb<br/>alias wordpress-db"]
        wp1b["wp-site1"]
        wp2b["wp-site2"]
        cli["service cli<br/>WP-CLI à la demande"]
    end

    bk["odoo-vps-backup<br/>service restic<br/>à la demande, sans réseau applicatif"]

    internet --> caddy
    caddy --> odoo
    caddy --> wp1
    caddy --> wp2
    odoo2 --> pg
    wp1b --> maria
    wp2b --> maria
    cli --> maria
    diag["127.0.0.1:8069<br/>accès diagnostic"] -.-> odoo
```

À retenir :

- Les deux réseaux de bases sont `internal` : aucune sortie vers Internet, aucun
  port publié sur l'hôte.
- Le conteneur `odoo` est sur deux réseaux (proxy et base), de même que
  chaque site WordPress (proxy et MariaDB). Un site WordPress n'atteint jamais
  PostgreSQL, et Odoo n'atteint jamais MariaDB.
- Le service `cli` (WP-CLI, profil `cli`) et le projet `backup` (restic) ne
  tournent qu'à la demande.
- Chaque site a son propre utilisateur MariaDB, limité à sa base `wp_<site>`
  (jamais root, jamais `GRANT OPTION`).

## 4. Modèle de domaine (classes UML)

Les notions manipulées par les fichiers Compose et les scripts, avec leurs
relations.

```mermaid
classDiagram
    direction LR

    class Plateforme {
        PLATFORM_ROOT
        .env commun sans secret
    }
    class ProjetCompose {
        name
        fichier compose.yaml
    }
    class Service {
        nom
        healthcheck
        pull_policy = never
    }
    class Image {
        reference immuable
        digest sha256
    }
    class Reseau {
        nom
        interne : bool
        externe : bool
    }
    class Secret {
        chemin du fichier
        mode 440 ou 444
    }
    class Volume {
        dossier sous PLATFORM_ROOT
        bind mount
    }
    class SiteWordPress {
        identifiant
        domaines
        prefixe des tables
        base et utilisateur wp_site
    }
    class EnsembleSauvegarde {
        identifiant UTC
        manifest.txt
        SHA256SUMS
    }
    class CopieS3 {
        snapshot restic
        tag set:identifiant
    }
    class Script {
        nom
        idempotent
    }

    Plateforme "1" *-- "many" ProjetCompose
    ProjetCompose "1" *-- "many" Service
    Service "many" --> "1" Image : utilise
    Service "many" --> "many" Reseau : rejoint
    Service "many" --> "many" Secret : lit via FILE
    Service "many" --> "many" Volume : monte
    SiteWordPress "1" --> "1" ProjetCompose : odoo-vps-wp-site
    SiteWordPress "1" --> "1" Secret : db_password
    Plateforme "1" --> "many" EnsembleSauvegarde : backups
    EnsembleSauvegarde "1" --> "0..1" CopieS3 : copie
    EnsembleSauvegarde ..> Image : enregistre les images
    Script ..> Plateforme : lit le .env sans l'exécuter
    Script ..> ProjetCompose : pilote
    Script ..> EnsembleSauvegarde : crée ou restaure
```

## 5. Arborescence et secrets

```text
/srv/docker/                     PLATFORM_ROOT, hors Git
├── odoo-vps/                    ce dépôt (Compose, scripts)
├── .env                         chemins, images, noms non secrets
├── secrets/                     mode 700
│   ├── odoo/                    postgres_password, odoo.conf
│   ├── mariadb/                 root_password
│   ├── wordpress/<site>/        db_password
│   ├── backup/                  restic_repository, restic_password, aws_credentials
│   └── monitor/                 telegram_bot_token, telegram_chat_id
├── caddy/                       Caddyfile, sites/<site>.caddy, data/ (certificats), config/
├── odoo/                        addons/, filestore/, postgres/
├── mariadb/data/
├── wordpress/<site>/            site.env, html/
└── backups/<identifiant>/       ensembles cohérents + backup-status.log, restore-tests.log
```

Quel service lit quel secret :

```mermaid
flowchart LR
    s1["postgres_password"] --> pg["postgres"]
    s1 --> odoo["odoo"]
    s2["odoo.conf<br/>lecture seule"] --> odoo
    s3["mariadb/root_password"] --> maria["mariadb"]
    s4["wordpress/site/db_password"] --> wp["wordpress du site"]
    s4 --> cli["cli du site"]
    s5["backup/*"] --> restic["restic"]
    s6["monitor/*"] --> mon["platform-monitor.sh"]
```

Le mot de passe root MariaDB n'est jamais monté dans WordPress : les scripts le
lisent dans le conteneur MariaDB pour créer ou vérifier la base d'un site.

## 6. Parcours d'une requête

```mermaid
sequenceDiagram
    autonumber
    actor V as Visiteur
    participant C as Caddy
    participant O as Odoo
    participant P as PostgreSQL
    participant W as WordPress du site
    participant M as MariaDB

    V->>C: HTTPS https://odoo.example.com
    Note over C: certificat Let's Encrypt, renouvelé par Caddy
    C->>O: HTTP odoo-app:8069
    O->>P: requêtes SQL
    P-->>O: données
    O-->>C: page
    C-->>V: réponse

    V->>C: HTTPS https://site.example.com
    C->>W: HTTP wp-site:80
    W->>M: requêtes SQL avec l'utilisateur wp_site
    M-->>W: données
    W-->>C: page
    C-->>V: réponse
```

Le routage vient du `Caddyfile` (Odoo) et d'un fichier
`caddy/sites/<site>.caddy` par site WordPress, généré par `wordpress.sh`.

## 7. Ajouter un site WordPress

`scripts/wordpress.sh <racine> add <site> <domaines…>`, puis `import` pour
reprendre un site existant.

```mermaid
sequenceDiagram
    autonumber
    actor A as Administrateur
    participant S as wordpress.sh
    participant M as MariaDB
    participant W as Projet odoo-vps-wp-site
    participant C as Caddy

    A->>S: add site domaine1 domaine2
    S->>S: créer site.env et html/
    S->>S: générer secrets/wordpress/site/db_password
    S->>M: créer wp_site et son utilisateur, ALL PRIVILEGES sur cette base seulement
    S->>W: up --wait
    Note over W: healthcheck : wp-config.php créé, Apache répond
    W-->>S: site prêt
    S->>S: écrire caddy/sites/site.caddy
    S->>C: recharger la configuration
    S-->>A: site créé

    opt site existant à reprendre
        A->>S: import site dump archive
        S->>S: vérifier les deux fichiers avant toute action
        S->>W: arrêter WordPress
        S->>M: recréer la base vide puis charger le dump avec l'utilisateur du site
        S->>W: restaurer les fichiers, préfixe des tables détecté
        S->>W: redémarrer
    end
```

## 8. Sauvegarde et copie S3

`scripts/platform-backup.sh <racine>`, chaque nuit. Les services restent en
ligne (sauvegarde à chaud, chaque dump est cohérent en lui-même).

```mermaid
sequenceDiagram
    autonumber
    participant K as cron
    participant B as platform-backup.sh
    participant D as Docker
    participant E as backups/identifiant.partial
    participant R as restic
    participant S as Stockage S3

    K->>B: 02h30
    B->>D: moteur Docker et images présentes ?
    alt contrôle en échec
        B-->>K: arrêt immédiat, ligne ÉCHEC dans backup-status.log
    end
    B->>E: dumps Odoo (globals, bases) et MariaDB (par site)
    B->>E: archives filestore, addons, sites, Caddy, secrets
    B->>E: manifest.txt et SHA256SUMS
    B->>E: renommer .partial en identifiant (atomique)
    opt S3 configuré
        B->>R: envoyer l'ensemble en un snapshot (tag set:identifiant)
        R->>S: copie chiffrée
        S-->>R: ok
        B->>R: rotation 7 quotidiens, 4 hebdomadaires, 12 mensuels
        B->>R: restic check
        B->>E: purge locale, 3 ensembles gardés, seulement après succès de l'envoi
    end
    B-->>K: ligne SUCCÈS dans backup-status.log
```

Contenu d'un ensemble : voir
[platform/README.fr.md](../platform/README.fr.md#ensemble-de-sauvegarde). Garde-fous :
verrou contre deux sauvegardes simultanées, construction dans un `.partial`
supprimé en cas d'échec, rien n'est purgé tant que la copie S3 n'a pas réussi.

## 9. Test de restauration

`scripts/platform-restore-test.sh <racine> <identifiant | latest>` prouve
qu'une sauvegarde est réellement restaurable, dans un environnement jetable.

```mermaid
flowchart TD
    A["Ensemble local<br/>ou copie S3 récupérée par platform-fetch.sh"] --> B{"Empreintes<br/>SHA256SUMS ok ?"}
    B -- non --> X["ÉCHEC<br/>consigné dans restore-tests.log"]
    B -- oui --> C{"Complétude :<br/>tout ce que le manifeste annonce<br/>et tout ce qui existait est présent ?"}
    C -- non --> X
    C -- oui --> D["Réseau Docker interne jetable<br/>sans accès extérieur, aucun port publié"]
    D --> E["Odoo : import des bases<br/>pièces jointes présentes dans le filestore<br/>démarrage sans cron ni -i ni -u"]
    D --> F["Chaque site WordPress :<br/>import avec les seuls droits du site<br/>démarrage sans WP-Cron"]
    E --> G{"/web/health et /web/login<br/>répondent 200 ?"}
    F --> H{"wp-login.php<br/>répond 200 ?"}
    G -- non --> X
    H -- non --> X
    G -- oui --> OK["SUCCÈS<br/>durée consignée dans restore-tests.log"]
    H -- oui --> OK
```

## 10. Migration depuis l'ancienne installation

`scripts/platform-migrate-odoo.sh <ancien> <racine>` déplace Odoo **sans mise à
niveau** : mêmes images (par ID), mêmes données copiées à l'identique. La
source n'est jamais modifiée, elle reste le point de retour.

```mermaid
stateDiagram-v2
    [*] --> Source_en_service
    Source_en_service --> Inventaire : inventory
    note right of Inventaire
        source encore en marche
        relève images, versions, modules
    end note
    Inventaire --> Copie_gelee : freeze-copy
    note right of Copie_gelee
        début de la coupure
        dump de point de retour
        copie et comparaison des empreintes
    end note
    Copie_gelee --> Copie_gelee : échec puis reset-copy
    Copie_gelee --> Cible_demarree : start
    note right of Cible_demarree
        arrêt si images, versions
        ou modules diffèrent
        /web/health doit répondre 200
    end note
    Cible_demarree --> Source_en_service : rollback
    Cible_demarree --> Cible_validee : tests manuels réussis
    Cible_validee --> Source_en_sommeil : compose.yaml renommé en compose.yaml.legacy
    Source_en_sommeil --> [*]
```

Pour revenir en arrière après la mise en sommeil, il faut d'abord remettre le
fichier `compose.yaml` (`mv compose.yaml.legacy compose.yaml`), puis lancer
`rollback`.

## 11. Monitoring et alertes

`scripts/platform-monitor.sh <racine>` tourne toutes les 5 minutes. Il alerte
sur Telegram **uniquement au changement d'état**.

```mermaid
flowchart LR
    subgraph controles["Contrôles"]
        direction TB
        c1["Disque, RAM, charge CPU<br/>MONITOR_DISK_THRESHOLD, MONITOR_RAM_THRESHOLD, MONITOR_LOAD_FACTOR"]
        c2["Conteneurs et healthchecks"]
        c3["HTTP : Odoo, site public, chaque WordPress"]
        c4["Moteur Docker et images présentes"]
        c5["Sauvegarde et copie S3 de moins de 26 h"]
        c6["Test de restauration de moins de 35 jours"]
    end
    controles --> m["platform-monitor.sh"]
    m --> etat[("fichier d'état")]
    m -- "changement d'état" --> tg["Telegram"]
    m -- "07h30" --> rapport["compte rendu quotidien"]
    rapport --> tg
```

```mermaid
stateDiagram-v2
    [*] --> OK
    OK --> Probleme : un contrôle échoue
    Probleme --> OK : le contrôle repasse au vert
    note right of Probleme
        message 🔴 envoyé une seule fois
        code de sortie 1 tant que le problème dure
    end note
    note right of OK
        message ✅ de résolution
    end note
```

`--details` liste chaque contrôle avec sa valeur sans envoyer d'alerte ni
modifier l'état. Les tâches se surveillent mutuellement : une sauvegarde
absente depuis 26 h, un test de restauration en échec ou trop ancien, ou
l'absence du compte rendu quotidien, signalent une tâche arrêtée.

## 12. Planification

| Quand (heure du serveur) | Tâche | Script |
|---|---|---|
| Toutes les 5 minutes | Surveillance et alertes | `platform-monitor.sh` |
| 07h30 (fuseau `MONITOR_TIMEZONE`) | Compte rendu quotidien | `platform-monitor.sh` |
| Chaque nuit, 02h30 | Sauvegarde complète et copie S3 | `platform-backup.sh` |
| Chaque dimanche, 04h00 | Test de restauration de la dernière sauvegarde | `platform-restore-test.sh` |

```mermaid
gantt
    title Une semaine type
    dateFormat HH:mm
    axisFormat %H:%M
    section Chaque nuit
    Sauvegarde et copie S3 : 02:30, 60m
    section Dimanche
    Test de restauration : 04:00, 30m
    section Chaque jour
    Compte rendu Telegram : 07:30, 5m
```

Les heures de cron sont celles du serveur (souvent UTC : `timedatectl`).

## 13. Les scripts et leurs dépendances

```mermaid
flowchart TD
    lib["scripts/lib/platform.sh<br/>lecture du .env, validation de la racine, appels Compose"]

    prep["prepare-platform.sh<br/>arborescence, secrets, .env"]
    check["check-platform.sh<br/>contrôle statique"]
    net["platform-networks.sh<br/>réseaux Docker"]
    wps["wordpress.sh<br/>sites WordPress"]
    odoo["platform-odoo.sh<br/>image, base, modules"]
    img["platform-image.sh<br/>images figées par digest"]
    mig["platform-migrate-odoo.sh<br/>déplacement depuis l'ancienne install"]
    bak["platform-backup.sh<br/>ensemble et copie S3"]
    fet["platform-fetch.sh<br/>récupération depuis S3"]
    rt["platform-restore-test.sh<br/>test de restauration"]
    mon["platform-monitor.sh<br/>surveillance"]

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
    bak -.->|"produit l'ensemble"| rt
    bak -.->|"statut"| mon
    rt -.->|"résultat"| mon
```

Les scripts de l'ancienne installation (`legacy/scripts/`) sont indépendants
de ceux-ci : voir [legacy/README.fr.md](../legacy/README.fr.md).

## 14. Reprise sur un serveur vierge

Procédure pas à pas : [platform/REPRISE.fr.md](../platform/REPRISE.fr.md). Elle remet la
plateforme en place **sans l'ancien serveur et sans Komodo**, à partir d'un
ensemble de sauvegarde S3. Seuls trois éléments doivent exister ailleurs : une
clé de déploiement du dépôt, les trois secrets de sauvegarde (une clé S3 en
lecture seule suffit) et la référence de l'image restic.

```mermaid
sequenceDiagram
    autonumber
    actor O as Opérateur
    participant V as Serveur vierge
    participant G as Dépôt Git
    participant R as restic (image épinglée)
    participant S as Stockage S3

    O->>V: utilisateur d'exploitation, même UID et GID que l'original
    V->>G: git clone (clé de déploiement)
    V->>V: prepare-platform.sh
    O->>V: secrets/backup (3 fichiers), RESTIC_IMAGE
    V->>R: platform-fetch.sh list
    R->>S: instantanés (tag set:identifiant)
    V->>R: platform-fetch.sh identifiant
    R->>S: lit l'ensemble
    V->>V: backups/s3-identifiant, empreintes vérifiées
    V->>V: platform-restore.sh plan (lecture seule)
    V->>V: images : docker pull ou load-image
    V->>V: platform-restore.sh apply, socle, CouchDB, Odoo et WordPress
    V->>V: platform-restore-test.sh (environnement jetable)
    V->>V: platform-restore.sh start, puis start --only caddy --local-tls (essai)
    V->>V: platform-restore.sh verify (conteneurs, HTTP, adresses Caddy)
    Note over V: pas encore : vrais certificats, bascule DNS, reprise complète chronométrée
```

```mermaid
flowchart LR
    subgraph fait["Existe et testé"]
        direction LR
        F1["fetch"] --> F2["plan"] --> F3["apply<br/>socle, CouchDB, Odoo, WordPress"] --> F4["restore-test"] --> F5["start<br/>Caddy : essai local"] --> F6["verify"]
    end
    subgraph reste["Pas fait"]
        direction LR
        R4["Vrais certificats"] --> R5["Bascule DNS"]
    end
    F6 -.-> R4
```

Ce qui a été constaté lors d'une reprise réelle sur une VM vierge, et qui explique
l'ordre des étapes :

- **L'UID de l'opérateur doit être celui du serveur d'origine** : `apply` rétablit
  les propriétaires d'origine, et `secrets/` est en mode 700.
- **Le plan lit un ensemble local** : il ne va pas chercher S3. La récupération
  (`platform-fetch.sh <identifiant>`) est une étape distincte, qui écrit sur disque.
- **Les images viennent de deux sources** : téléchargement par digest pour celles
  qui en ont un, rechargement depuis S3 (`load-image`) pour Odoo et PostgreSQL,
  dont l'image n'a qu'un ID local.
- **`apply` ne laisse rien en marche.** Il refuse un composant non vierge, n'écrase
  jamais l'existant, et consigne chaque composant dans `backups/restore-runs.log`.
  Pour Odoo, un PostgreSQL jetable sans réseau importe les bases dans un dossier de
  travail, qui est contrôlé puis déplacé en place : en cas d'échec, `odoo/` reste
  vierge. Pour WordPress, une MariaDB jetable commune restaure tous les
  sites choisis (la sauvegarde n'en contient pas le dossier de données), puis est
  posée de la même façon. Les quatre composants sont applicables.
- **Sur un serveur de test**, ne démarrer ni Caddy (domaines de production,
  demandes de certificats réelles) ni `platform-monitor.sh` (alertes réelles), et
  ne jamais lancer `platform-backup.sh` : l'élagage restic est par nom d'hôte.

## 15. Interface terminal

[`tui/`](../tui/README.fr.md) est une couche d'**observation** posée au-dessus des
scripts : elle ne contient aucune logique de plateforme. Elle lance des scripts
existants avec un tableau d'arguments (sans shell), affiche leur sortie et leur
code de retour, et ne contacte rien d'autre. Elle ne restaure ni ne démarre rien
(`apply` et `start` en sont exclus) ; seule écriture : la ligne que `verify` ajoute
au journal de reprise. Le mode **DÉMO** (par défaut)
n'exécute aucun script.

```mermaid
flowchart LR
    op(["Opérateur<br/>clavier"]) --> tui["tui/<br/>OpenTUI + Bun"]
    tui -- "registre fermé<br/>sans shell" --> chk["check-platform.sh"]
    tui --> fet["platform-fetch.sh<br/>list, list-images"]
    tui --> rst["platform-restore.sh<br/>plan, verify"]
    tui -. "lecture" .-> log[("backups/<br/>restore-tests.log<br/>restore-runs.log")]
    fet -. "lecture" .-> s3[("Stockage S3")]
    rst -. "image absente" .-> s3
    tui ~~~ apply["Jamais lancés :<br/>apply, start, stop, load-image,<br/>--confirm, --pull-images"]
```

- L'écran d'ouverture est une **synthèse** : dernier résultat de chaque action de la
  session et verdict global (échec > incomplet > avertissements > bon ; jamais de
  vert si l'un des cinq contrôles n'a pas été lancé). `Entrée` y lance les cinq
  contrôles en lecture seule (`check`, `list`, `images`, `plan`, `verify`), jamais
  `apply` ni `start`. Rien n'est conservé entre deux lancements.
- Un profil (`tui/profiles.json`, ignoré par git) désigne la racine de la
  plateforme et une racine de reprise **vierge** pour le plan. La sous-commande
  `init` le crée ou le met à jour (idempotente, elle n'ouvre pas l'interface).
- Le plan lit un ensemble **local** : l'ensemble doit être récupéré avant avec
  `platform-fetch.sh <racine> <id>` (écriture sur disque, hors de l'interface).
- Le verdict « Plan sans blocage signalé » n'est pas une garantie de reprise :
  les avertissements (Docker injoignable, composants partiels) restent affichés.
- Déploiement : un binaire autonome (Bun embarqué) à copier sur la machine ; rien
  n'est requis sur un serveur de production.

---

*Les schémas se modifient directement dans ce fichier. Pour les prévisualiser,
ouvrir le fichier sur GitHub ou utiliser l'aperçu Markdown de VS Code (extension
Mermaid si nécessaire).*
