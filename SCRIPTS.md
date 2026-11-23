# Référence des scripts

Tous les scripts de [`scripts/`](scripts/), avec ce qu'ils font, leurs
paramètres, leurs prérequis et leurs effets. Pour l'installation pas à pas,
voir [INSTALL.md](INSTALL.md). Pour le contexte et les choix techniques, voir
le [README](README.md).

Pour la nouvelle cible `/srv/docker`, voir
[`prepare-platform.sh`](#prepare-platformsh),
[`check-platform.sh`](#check-platformsh),
[`platform-networks.sh`](#platform-networkssh),
[`wordpress.sh`](#wordpresssh),
[`platform-backup.sh`](#platform-backupsh),
[`platform-fetch.sh`](#platform-fetchsh),
[`platform-restore-test.sh`](#platform-restore-testsh),
[`platform-monitor.sh`](#platform-monitorsh),
[`platform-image.sh`](#platform-imagesh),
[`platform-migrate-odoo.sh`](#platform-migrate-odoosh) et
[`platform-odoo.sh`](#platform-odoosh). Ils partagent
[`scripts/lib/platform.sh`](scripts/lib/platform.sh) (lecture du `.env` sans
l'exécuter, validation de la racine, appels Compose par projet). Les autres
scripts administrent toujours l'installation historique.

## Vue d'ensemble

| Script | Rôle | Où / quand | Idempotent |
|---|---|---|---|
| [`bootstrap.sh`](#bootstrapsh) | Provisionner un serveur Ubuntu neuf | Une fois, en `root` | Oui |
| [`deploy.sh`](#deploysh) | Démarrer ou mettre à jour la stack | À chaque déploiement (CI/CD) | Oui |
| [`init-db.sh`](#init-dbsh) | Créer la base `odoo` | Une fois (appelé par `deploy.sh`) | **Non** |
| [`update-modules.sh`](#update-modulessh) | Mettre à jour des modules Odoo (`-u`) | Après un `git pull` d'addons | Oui |
| [`backup.sh`](#backupsh) | Sauvegarde locale + copie S3 chiffrée | Tâche planifiée | Oui |
| [`fetch-s3-backup.sh`](#fetch-s3-backupsh) | Récupérer une sauvegarde depuis S3 | En cas de restauration | Oui |
| [`monitor.sh`](#monitorsh) | Surveillance (système, conteneurs, HTTP) + alertes Telegram | Cron, toutes les 5 min | Oui |

## Conventions communes

- `set -euo pipefail` : le script s'arrête à la première erreur, y compris
  dans un pipe.
- Chaque script historique se place d'abord à la racine du dépôt (`cd "$(dirname
  "${BASH_SOURCE[0]}")/.."`). On peut donc le lancer depuis n'importe quel
  dossier.
- Les scripts historiques qui ont besoin de configuration lisent `.env` (variables
  exportées avec `set -a`). Une variable déjà présente dans l'environnement
  est écrasée si `.env` la définit aussi.
- Messages préfixés par le nom du script (`[backup] ...`) pour s'y retrouver
  dans les logs.
- Les tâches ponctuelles passent par des services Compose à profil
  (`odoo-update`, `backup-s3`), lancés avec `docker compose run --rm`. Ils ne
  démarrent jamais avec `docker compose up`.
- Tous les scripts passent `shellcheck` sans avertissement.

---

## `prepare-platform.sh`

Prépare le socle décrit dans [platform/README.md](platform/README.md), dans une
destination absolue passée explicitement :

```bash
scripts/prepare-platform.sh /tmp/odoo-platform-local
```

Prérequis : Bash et les outils système usuels (`mkdir`, `chmod`, `sed`, `cp`).
Crée les répertoires persistants et privés, le `.env` commun depuis
`platform/.env.example`, et le Caddyfile d'exemple local. N'accepte pas la
racine `/`, les chemins relatifs ou les chemins contenant apostrophe, dollar
ou retour à la ligne. Les chemins avec espaces sont acceptés.

Idempotent : conserve tout fichier existant et son contenu ; impose le mode
700 aux répertoires privés connus sans changer récursivement les données.
Aucun secret n'est généré. Aucun service, réseau Docker, connexion au VPS,
copie de données ou modification de l'installation historique. Les images,
secrets et permissions applicatives restent à fournir avant un démarrage.

## `check-platform.sh`

Valide statiquement une arborescence préparée :

```bash
scripts/check-platform.sh /tmp/odoo-platform-local
```

Prérequis : Bash, Docker CLI avec Compose, `.env` commun, Caddyfile et les
fichiers privés Odoo/MariaDB requis, tous non vides. N'a pas besoin du moteur
Docker : utilise uniquement `docker compose config`. Impose le fichier et le
nom de chacun des trois projets et rejette les références d'images mutables.
Valide aussi chaque site WordPress présent (`wordpress/<site>/site.env`) :
secret non vide, modèle Compose, images WordPress et WP-CLI immuables.
Ne charge jamais le `.env` comme un script shell.

Idempotent et en lecture seule. Retourne un code non nul si la préparation
est incomplète ou invalide. Cette validation ne confirme pas la présence des
images, leurs versions, les permissions dans les conteneurs ou la capacité à
restaurer ; ces contrôles sont prévus dans les étapes suivantes.

## `platform-networks.sh`

Crée les trois réseaux Docker externes de la plateforme, ou vérifie ceux qui
existent :

```bash
scripts/platform-networks.sh
```

| Réseau | Type | Membres |
|---|---|---|
| `odoo-vps-proxy` | bridge | Caddy, Odoo, frontaux WordPress |
| `odoo-vps-odoo-db` | bridge interne | Odoo, PostgreSQL |
| `odoo-vps-wordpress-db` | bridge interne | MariaDB, sites WordPress |

Prérequis : moteur Docker. Idempotent : un réseau existant n'est jamais
modifié ni supprimé ; s'il n'a pas le driver ou le caractère interne
attendus, le script s'arrête en erreur. À lancer une fois avant le premier
démarrage des projets de la plateforme.

## `wordpress.sh`

Gère les sites WordPress de la plateforme : un projet Compose
`odoo-vps-wp-<site>` par site (modèle `platform/wordpress/compose.yaml`), une
base et un utilisateur `wp_<site>` dans la MariaDB partagée. Contexte :
[platform/README.md](platform/README.md#sites-wordpress--étape-2).

```bash
scripts/wordpress.sh <racine> add <site> <domaine> [autres domaines...]
scripts/wordpress.sh <racine> up [<site>]
scripts/wordpress.sh <racine> import <site> <dump.sql[.gz|.bz2|.xz]> <archive.tar[.gz|.bz2|.xz]>
scripts/wordpress.sh <racine> wp <site> <commande wp-cli...>
scripts/wordpress.sh <racine> list
scripts/wordpress.sh <racine> remove <site> [--confirm=<site>]
```

| Commande | Effet |
|---|---|
| `add` | Crée `wordpress/<site>/site.env` et `html/`, le secret `secrets/wordpress/<site>/db_password` (s'il est absent), la base et l'utilisateur ; écrit `caddy/sites/<site>.caddy`, démarre le site, recharge Caddy. Sur un site existant : met à jour les domaines, ne touche pas au secret. |
| `up` | Pour un site ou tous : revérifie base et utilisateur, régénère la config Caddy, démarre, recharge Caddy. |
| `import` | Vérifie d'abord les formats (reconnus par leur contenu : SQL ou tar, bruts ou gzip/bzip2/xz ; zip refusé), détecte le préfixe des tables, recrée la base à vide (root) et charge le dump avec l'utilisateur du site (sans `CREATE DATABASE`/`USE`/`DEFINER`) ; reprend le site complet de l'archive sauf `wp-config.php`, ou `wp-content` seul ; signale les chemins de l'ancien hébergeur dans `.user.ini`/`.htaccess`. |
| `wp` | WP-CLI ponctuel (profil `cli`, uid 33), même base et mêmes fichiers. |
| `list` | Sites, base, domaines, état des conteneurs. |
| `remove` | Demande de retaper le nom (ou `--confirm=<site>`), sauvegarde le site dans `backups/removed-<site>-<date>/` (base, droits, fichiers, `site.env`, secret), puis supprime conteneur, base et utilisateur, config Caddy (rechargé), fichiers et secret. Rien n'est supprimé si la sauvegarde échoue. |

`<racine>` : chemin absolu préparé par `prepare-platform.sh` ; son
`PLATFORM_ROOT` doit correspondre, et l'environnement ambiant
(`PLATFORM_ROOT`, `WP_*`, `COMPOSE_*`) est ignoré. `<site>` : minuscules,
chiffres et tirets, 40 caractères au plus ; base et utilisateur
`wp_<site>`, tirets remplacés par `_`. Les fichiers `.env` et `site.env` sont
lus, jamais exécutés.

Prérequis : réseaux créés (`platform-networks.sh`), projet `odoo-vps-mariadb`
démarré, images WordPress et WP-CLI renseignées et chargées ; Caddy facultatif
(rechargé s'il tourne). `add` et `up` sont idempotents. ⚠️ `import` écrase la
base et les fichiers du site.

## `platform-backup.sh`

Sauvegarde complète de la plateforme en un ensemble identifié, puis copie S3
facultative. Détail du contenu et des choix :
[platform/README.md](platform/README.md#sauvegardes-s3-et-test-de-restauration--étape-3).

```bash
scripts/platform-backup.sh <racine>             # tâche planifiée quotidienne
scripts/platform-backup.sh <racine> --images    # point de retour : images exactes en plus
```

| Paramètre (`.env` commun) | Défaut | Rôle |
|---|---|---|
| `BACKUP_LOCAL_KEEP` | `3` | Ensembles locaux conservés |
| `BACKUP_S3_KEEP_DAILY` / `_WEEKLY` / `_MONTHLY` | `7` / `4` / `12` | Rotation S3 |
| `BACKUP_S3_REGION` | — | Région de l'endpoint S3 |

Étapes : verrou (`backups/.backup.lock`) ; ensemble construit dans
`backups/<id>.partial` : rôles et dump de chaque base Odoo, filestore,
addons et commits ; pour chaque site, dump MariaDB (`--single-transaction`,
ou `--lock-tables` si tables non InnoDB), utilisateur et droits, site complet,
`site.env` ; Caddy (configuration, certificats) ; secrets, `.env` commun ;
manifeste (éléments attendus, versions, images du `.env` et des conteneurs) ;
`SHA256SUMS` ;
renommage en `backups/<id>`. Puis, si `secrets/backup/restic_repository`
existe : initialisation du dépôt si besoin, envoi en un snapshot (tag
`set:<id>`), rotation, `restic check`. Enfin purge locale.

Prérequis : projets démarrés (PostgreSQL d'Odoo s'il a des données, MariaDB
s'il y a des sites). Vérifiés avant tout travail : moteur Docker,
`CADDY_IMAGE` (outil d'archivage) et, si S3 est configuré, `RESTIC_IMAGE`
préalablement présentes ; sinon arrêt immédiat avec la commande de
réparation. Chaque exécution, échec compris, ajoute une ligne à
`backups/backup-status.log`. Sauvegarde à chaud, sans arrêt de service. En cas d'échec : ensemble
partiel supprimé, snapshot S3 partiel retiré, **aucune purge**, code non nul.

## `platform-fetch.sh`

Récupère un ensemble depuis S3 par son identifiant et vérifie ses empreintes.

```bash
scripts/platform-fetch.sh <racine> list
scripts/platform-fetch.sh <racine> <identifiant> [destination]
```

Destination par défaut : `<racine>/backups/s3-<identifiant>/` ; elle ne doit
pas exister. Fichiers appartenant à l'utilisateur courant. Ne touche à aucune
donnée en service. Code non nul si l'ensemble est introuvable, incomplet ou si
une empreinte diffère.

## `platform-restore-test.sh`

Restaure un ensemble dans un environnement jetable et isolé, et vérifie qu'il
est utilisable.

```bash
scripts/platform-restore-test.sh <racine> latest             # dernier ensemble local complet (cron)
scripts/platform-restore-test.sh <racine> <identifiant>      # ensemble local
scripts/platform-restore-test.sh <racine> <chemin absolu>    # ensemble récupéré
```

Conteneurs, réseau Docker **interne** (aucun accès extérieur) et dossiers
propres au test ; aucun port publié ; images de l'ensemble, sans
téléchargement. Vérifie les empreintes, puis la **complétude** (éléments
annoncés par le manifeste ; Odoo et sites WordPress présents sur la
plateforme à la date de l'ensemble) avant toute restauration ; Odoo : rôles et bases, modules
installés, chaque fichier joint référencé présent, Odoo démarré sans tâches
planifiées, `/web/health` et `/web/login` à 200 ; chaque site WordPress :
import avec les droits du site, `siteurl`, `wp-login.php` à 200 sans WP-Cron.
Nettoie tout à la fin, même en cas d'échec, et ajoute une ligne (date,
identifiant, source, résultat, durée, détails) à
`<racine>/backups/restore-tests.log`. Code non nul en cas d'échec.

## `platform-monitor.sh`

Surveille la plateforme et alerte par Telegram au changement d'état. Détail
des contrôles : [platform/README.md](platform/README.md#monitoring--étape-3).

```bash
scripts/platform-monitor.sh <racine>
scripts/platform-monitor.sh <racine> --details   # liste chaque contrôle, sans alerte ni état
# cron : */5 * * * * /srv/docker/odoo-vps/scripts/platform-monitor.sh /srv/docker >> ~/platform-monitor.log 2>&1
```

| Paramètre (`.env` commun) | Défaut | Rôle |
|---|---|---|
| `MONITOR_DISK_THRESHOLD` / `MONITOR_RAM_THRESHOLD` | `85` / `90` | Seuils (%) |
| `MONITOR_LOAD_FACTOR` | `1.0` | Alerte si la charge à 1 min dépasse cœurs × facteur |
| `MONITOR_HTTP_TIMEOUT` | `10` | Délai d'une requête HTTP (s) |
| `MONITOR_ODOO_URL` | `http://127.0.0.1:8069` | Odoo en direct |
| `MONITOR_PUBLIC_URL` | vide | Odoo public, via Caddy |
| `MONITOR_BACKUP_MAX_AGE_HOURS` | `26` | Âge maximal du dernier ensemble |
| `MONITOR_RESTORE_TEST_MAX_AGE_DAYS` | `35` | Âge maximal du dernier test de restauration |
| `MONITOR_DAILY_REPORT` | `07:30` | Heure du compte rendu quotidien (`off` : désactivé) |
| `MONITOR_TIMEZONE` | `Europe/Brussels` | Fuseau de cette heure (pas celui du serveur) |
| `MONITOR_STATE_FILE` | `~/.odoo-vps-platform-monitor.state` | Problèmes connus au passage précédent |

Secrets facultatifs : `secrets/monitor/telegram_bot_token`,
`secrets/monitor/telegram_chat_id` (sinon affichage seulement). Contrôles :
système, moteur Docker, conteneurs de chaque projet (marche et healthcheck),
images présentes sur le serveur, HTTP d'Odoo et de chaque site, résultat de
la dernière sauvegarde, âge de la dernière copie S3 réussie, âge des
sauvegardes, résultat et âge du dernier test de
restauration. Idempotent ; code de sortie 1 tant qu'un problème est en cours.

## `platform-image.sh`

Met à jour une image figée par digest. Contexte :
[platform/README.md](platform/README.md#mettre-à-jour-une-image--étape-3).

```bash
scripts/platform-image.sh <racine> <VARIABLE> <image:tag>
scripts/platform-image.sh <racine> WORDPRESS_IMAGE <image:tag> --site <site>
```

Télécharge le tag explicite, écrit son digest (`dépôt@sha256:...`) dans le
`.env` commun ou le `site.env` du site, consigne l'ancienne valeur dans
`backups/image-changes.log`, puis affiche la commande de redémarrage à lancer
après une sauvegarde. Variables : `CADDY_IMAGE`, `MARIADB_IMAGE`,
`WORDPRESS_IMAGE`, `WORDPRESS_CLI_IMAGE`, `RESTIC_IMAGE` ; `ODOO_IMAGE` et
`POSTGRES_IMAGE` refusées. Idempotent : sans effet si le digest est déjà
celui configuré. Ne redémarre aucun service.

## `platform-migrate-odoo.sh`

Déplace Odoo de l'installation historique vers la plateforme, sans mise à
niveau, en quatre phases lancées explicitement. Procédure et résultats de la
répétition : [platform/README.md](platform/README.md#déplacement-odoo-sans-mise-à-niveau--étape-4).

```bash
scripts/platform-migrate-odoo.sh inventory|freeze-copy|start|rollback|reset-copy <ancien> <racine>
```

| Phase | Prérequis | Effet |
|---|---|---|
| `inventory` | source en marche | inventaire (images par ID, versions, modules, addons) ; images figées dans la cible |
| `freeze-copy` | inventaire fait | arrêt de la source, dump de point de retour, copie des données, secrets et Caddy |
| `start` | copie faite, source arrêtée | démarrage de la cible ; arrêt si images, versions ou modules diffèrent |
| `rollback` | — | arrêt de la cible (données conservées), relance de la source |
| `reset-copy` | cible jamais démarrée | vide les dossiers de données de la cible après un échec de `freeze-copy` |

`<ancien>` : dossier historique (`compose.yaml`, `.env`, `config/odoo.conf`,
`postgres/`, `filestore/`, `addons/`, `caddy/`). Fichiers produits :
`<racine>/backups/migration/` (inventaires, dump `pg_dumpall`, `.env` et
`odoo.conf` de la source, ancien Caddyfile de la cible). La source n'est
jamais modifiée. Chaque phase vérifie le moteur Docker et ses préconditions,
et s'arrête avec un message explicite en cas de problème. Refuse d'être lancé
en root (`sudo`). Chaque copie est vérifiée par empreinte (type, taille,
droits, propriétaire, chemin de chaque entrée).

## `platform-odoo.sh`

Construit l'image Odoo, crée la base, met à jour des modules sur la
plateforme. Contexte :
[platform/README.md](platform/README.md#construire-limage-odoo-et-gérer-les-modules--étape-4).

```bash
scripts/platform-odoo.sh build <racine>
scripts/platform-odoo.sh init <racine>
scripts/platform-odoo.sh update <racine> [modules|all]
```

| Commande | Effet | Idempotent |
|---|---|---|
| `build` | `docker build` du Dockerfile du dépôt ; écrit `ODOO_IMAGE` seulement si vide | oui (n'écrase jamais l'image en service) |
| `init` | crée `ODOO_DB` (`base`, sans démo), mot de passe admin temporaire | oui (sans effet si la base existe) |
| `update` | vérifie que les modules sont installés, arrête Odoo, `-u`, relance Odoo (même en cas d'échec) | oui |

Paramètres (`.env` commun) : `ODOO_DB` (`odoo`), `ODOO_VERSION` (`19.0`),
`ODOO_UPDATE_MODULES` (`comics_collections,comic_datasource,comic_shop`),
`POSTGRES_USER`. Prérequis : projet `odoo-vps-odoo` démarré (PostgreSQL sain)
pour `init` et `update`.

---

## `bootstrap.sh`

Provisionne une machine **Ubuntu 24.04 neuve** : système à jour, utilisateur
d'administration, Docker, firewall et Fail2ban.

```bash
# depuis la machine locale, VPS neuf avec accès root par clé
ssh root@<ip> 'bash -s' -- <utilisateur> < legacy/scripts/bootstrap.sh

# script déjà présent sur la machine
sudo legacy/scripts/bootstrap.sh <utilisateur>
```

| Paramètre | Défaut | Rôle |
|---|---|---|
| `$1` | `odoo` | Utilisateur d'administration à créer |

Étapes :

1. `apt-get update` + `apt-get upgrade`.
2. Installe `ca-certificates`, `curl`, `gnupg`, `ufw`, `fail2ban`.
3. Crée l'utilisateur s'il n'existe pas (sans mot de passe, groupe `sudo`).
4. Si `/root/.ssh/authorized_keys` existe, le copie vers celui de
   l'utilisateur. ⚠️ Cela **écrase** ses clés existantes.
5. Installe Docker et le plugin Compose depuis le dépôt officiel Docker, si
   `docker` est absent. Ajoute l'utilisateur au groupe `docker`.
6. UFW : autorise SSH, 80 et 443, puis active le firewall.
7. Fail2ban : écrit `/etc/fail2ban/jail.local` (jail `sshd`), active et
   redémarre le service.

Prérequis : exécution en `root` (sinon arrêt avec un message). Idempotent :
chaque étape vérifie l'état existant ou réécrit la même configuration.
Après exécution, se reconnecter avec l'utilisateur créé : le groupe `docker`
ne s'applique qu'à une nouvelle session.

---

## `deploy.sh`

Déploie ou met à jour la stack sur une machine où le dépôt est déjà cloné.
C'est la commande lancée par la CI/CD à chaque push sur `main`.

```bash
legacy/scripts/deploy.sh
```

Étapes :

1. **`.env`** : s'il est absent, le crée depuis `.env.example` avec un
   `POSTGRES_PASSWORD` aléatoire. S'il existe, il est conservé tel quel.
2. **`config/odoo.conf`** : s'il est absent, le crée depuis
   `config/odoo.conf.example` avec un `admin_passwd` (mot de passe maître)
   aléatoire. S'il existe, il est conservé.
3. **Migration d'`addons_path`** : si `odoo.conf` contient l'ancienne valeur
   par défaut (un seul dépôt d'addons listé), la remplace par
   `/mnt/extra-addons,/mnt/extra-addons/*` (tous les dépôts de `addons/`).
   Une valeur personnalisée n'est pas touchée.
4. **`filestore/`** : le crée et le rend inscriptible par le conteneur Odoo
   (uid 100). Si les droits ne sont pas modifiables (dossier appartenant déjà
   au conteneur), continue sans erreur.
5. `docker compose up -d --wait --build` : reconstruit l'image Odoo si besoin
   et attend que les services soient prêts.
6. Redémarre `odoo` si la configuration a été migrée à l'étape 3.
7. Si la base `odoo` n'existe pas, lance [`init-db.sh`](#init-dbsh).

Prérequis : Docker + Compose ([`bootstrap.sh`](#bootstrapsh)), addons clonés
dans `addons/`. Idempotent : ne régénère jamais un secret existant et ne
réinitialise jamais une base existante.

---

## `init-db.sh`

Crée la base Odoo unique `odoo` et définit le mot de passe de l'utilisateur
`admin`.

```bash
legacy/scripts/init-db.sh
```

Étapes :

1. `odoo -d odoo -i base --without-demo=True --stop-after-init` : crée la
   base avec le module `base` seul, sans données de démonstration.
2. Définit un mot de passe aléatoire pour `admin` via `odoo shell`.
3. Redémarre `odoo` et affiche le login et le **mot de passe temporaire**. À
   changer tout de suite (Réglages → Mon profil → Changer le mot de passe).

Prérequis : stack démarrée, `config/odoo.conf` en place. Utilise `docker
compose run --rm`, pas `exec`, pour passer par l'entrypoint de l'image (qui
fournit la connexion Postgres).

⚠️ **Pas idempotent.** Relancé sur une base existante, il **réinitialise le
mot de passe admin**. `deploy.sh` ne l'appelle que si la base n'existe pas.

---

## `update-modules.sh`

Met à jour des modules Odoo dans la base (`-u`), puis redémarre Odoo.

```bash
legacy/scripts/update-modules.sh                  # modules par défaut
legacy/scripts/update-modules.sh mod_a,mod_b      # liste explicite
legacy/scripts/update-modules.sh all              # tous les modules installés
```

| Variable (`.env`) | Défaut | Rôle |
|---|---|---|
| `ODOO_DB` | `odoo` | Base à mettre à jour |
| `ODOO_UPDATE_MODULES` | `comics_collections,comic_datasource,comic_shop` | Modules par défaut (`$1` est prioritaire) |

Étapes :

1. Arrête `odoo` : son worker cron pourrait verrouiller une ligne `ir_cron`
   et faire échouer la mise à jour.
2. `docker compose --profile update run --rm odoo-update` : conteneur
   ponctuel qui hérite du service `odoo` (image, volumes, connexion), avec
   `-u <modules> --stop-after-init`.
3. Redémarre `odoo`, **même si la mise à jour échoue** (`trap`).

Effet : site indisponible pendant la mise à jour. Idempotent : relancer une
mise à jour déjà appliquée ne change rien. En local, les volumes ajoutés au
service `odoo` dans `compose.override.yaml` doivent être répétés pour
`odoo-update`.

---

## `backup.sh`

Sauvegarde la base et le filestore en local. Si S3 est configuré, envoie aussi
une copie chiffrée vers un stockage S3 (restic).

```bash
legacy/scripts/backup.sh
```

| Variable (`.env`) | Défaut | Rôle |
|---|---|---|
| `BACKUP_RETENTION_DAYS` | `7` | Jours de sauvegardes locales gardées |
| `RESTIC_REPOSITORY` | vide | Dépôt restic S3. Vide = pas de copie distante |
| `RESTIC_PASSWORD` | — | Clé de chiffrement (copie à garder **hors du VPS**) |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` | — | Clé d'accès S3 |
| `AWS_DEFAULT_REGION` | — | Région du bucket (ex. `gra`, `fr-par`) |
| `BACKUP_S3_KEEP_DAILY` / `_WEEKLY` / `_MONTHLY` | `7` / `4` / `12` | Rotation distante |

Étapes locales :

1. `pg_dumpall` compressé → `backups/<horodatage>/db.sql.gz` (tout le cluster
   PostgreSQL, rôles et mots de passe compris).
2. Archive du filestore → `backups/<horodatage>/filestore.tar.gz`.
3. Supprime les dossiers de `backups/` plus vieux que
   `BACKUP_RETENTION_DAYS` jours.

Étapes distantes (seulement si `RESTIC_REPOSITORY` est renseigné), via le
service ponctuel `backup-s3` :

4. Initialise le dépôt restic s'il n'existe pas encore (restic renvoie le code
   10). Toute autre erreur (mot de passe, réseau, accès) arrête le script.
5. Envoie le dump **décompressé** (snapshot tag `db`) : restic n'envoie ainsi
   que ce qui a changé depuis la veille.
6. Envoie le filestore (snapshot tag `filestore`).
7. `restic forget --prune` : rotation quotidienne / hebdomadaire / mensuelle.
8. `restic check` : vérifie l'intégrité du dépôt.

Prérequis : service `postgres` démarré. Le bucket S3 doit déjà exister
(sinon restic réessaie pendant de longues minutes). Code de sortie non nul si
une étape, locale ou distante, échoue. Configuration par fournisseur (OVH,
Scaleway, AWS, Hetzner) : voir le [README](README.md#copie-distante-chiffrée-s3-restic).

---

## `fetch-s3-backup.sh`

Récupère une sauvegarde depuis le dépôt restic S3 et la reconstruit **au
format d'une sauvegarde locale**. Ne touche ni à la base ni au filestore en
service.

```bash
legacy/scripts/fetch-s3-backup.sh                         # dernières sauvegardes
legacy/scripts/fetch-s3-backup.sh <id_db> <id_filestore>  # snapshots précis

# lister les snapshots disponibles (et leurs id)
docker compose --profile backup run --rm backup-s3 snapshots
```

| Paramètre | Défaut | Rôle |
|---|---|---|
| `$1` | `latest` | Snapshot du dump PostgreSQL (tag `db`) |
| `$2` | `latest` | Snapshot du filestore (tag `filestore`) |

Variables : les mêmes que pour `backup.sh` (`RESTIC_REPOSITORY`,
`RESTIC_PASSWORD`, clés et région S3). `RESTIC_REPOSITORY` est obligatoire.

Résultat : `backups/<horodatage>-s3/db.sql.gz` + `filestore.tar.gz`. La
restauration se fait ensuite avec la procédure d'
[INSTALL.md](INSTALL.md#migrer-les-données-dun-ancien-serveur). Le conteneur
restic tourne avec l'UID/GID de l'utilisateur courant, donc les fichiers
récupérés lui appartiennent (pas à `root`). La stack n'a pas besoin d'être
démarrée.

---

## `monitor.sh`

Surveille le serveur et envoie une alerte Telegram **seulement quand l'état
change** : quand un problème apparaît, puis quand il est résolu.

```bash
legacy/scripts/monitor.sh
# cron : */5 * * * * /home/odoo/apps/odoo-vps/legacy/scripts/monitor.sh >> /home/odoo/.odoo-vps-monitor.log 2>&1
```

| Variable (`.env`) | Défaut | Rôle |
|---|---|---|
| `TELEGRAM_BOT_TOKEN` | **obligatoire** | Jeton du bot Telegram ([comment l'obtenir](README.md#obtenir-le-bot-telegram-et-le-chat-id)) |
| `TELEGRAM_CHAT_ID` | **obligatoire** | Conversation qui reçoit les alertes ([comment l'obtenir](README.md#obtenir-le-bot-telegram-et-le-chat-id)) |
| `MONITOR_DISK_THRESHOLD` | `85` | Seuil disque (%) de la partition racine |
| `MONITOR_RAM_THRESHOLD` | `90` | Seuil RAM utilisée (%) |
| `MONITOR_STATE_FILE` | `~/.odoo-vps-monitor.state` | Problèmes connus au dernier passage |
| `MONITOR_PUBLIC_URL` | vide | URL publique à contrôler via Caddy (vide = pas de contrôle) |
| `MONITOR_HTTP_TIMEOUT` | `10` | Délai max (s) d'une requête HTTP |

Contrôles :

- disque (`df` sur `/`) et RAM (`free`) au-delà des seuils ;
- charge CPU sur 1 minute supérieure au nombre de cœurs ;
- conteneurs `postgres`, `odoo` et `caddy` : chacun doit être `running`.
  Un service absent (ex. après `docker compose down`) compte comme un
  problème ;
- **Odoo en direct** : `http://127.0.0.1:8069/web/health?db_server_status=1`
  doit répondre 200. Odoo renvoie 500 s'il n'atteint pas PostgreSQL ;
- **site public** (si `MONITOR_PUBLIC_URL` est renseigné) :
  `<url>/web/health` doit répondre 200 via Caddy. Une erreur réseau, un délai
  dépassé ou un certificat TLS invalide donne le code `000` dans l'alerte.

Odoo étant arrêté pendant [`update-modules.sh`](#update-modulessh), une
alerte suivie de sa résolution est normale si le cron tombe à ce moment-là.

Le fichier d'état garde les problèmes du passage précédent. Seules les
différences déclenchent un message (🔴 nouveau problème, ✅ résolu), ce qui
évite le spam. Linux uniquement (`df --output`, `/proc/loadavg`). Ne détecte
pas un serveur complètement injoignable : pour ça, il faut un monitoring
externe (voir README).
