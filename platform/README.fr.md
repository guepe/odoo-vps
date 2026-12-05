# Socle de la plateforme sous /srv/docker

🇫🇷 Français · [🇬🇧 English](README.md)

Cette évolution conserve le dépôt **odoo-vps**. Elle vise Ubuntu 24.04,
Docker Compose, Odoo 19 Community, PostgreSQL 16, Caddy et une MariaDB partagée
pour WordPress. Dimensionnement : **8 Go de RAM minimum, 16 Go souhaitables**.
La capacité réelle dépendra des workers, des sites et des mesures en charge.
Prévoir aussi l'espace pour la source, la cible et une restauration complète.

## État et étapes

**Étape 1 : socle local.** Les fichiers de ce dossier préparent les projets
Compose, les chemins persistants et la séparation des secrets. Les scripts
`prepare-platform.sh` et `check-platform.sh` ne démarrent aucun service.
Le Compose racine, son `.env`, ses données, ses scripts de déploiement et le
workflow GitHub (rangés dans `legacy/`) restent ceux de l'installation historique. Ne pas les utiliser
pour administrer la cible. Le `.env` historique conserve temporairement ses
secrets ; leur déplacement aura lieu lors de la migration, sans les régénérer.

Les étapes suivantes sont distinctes de ce premier commit :

1. Socle local et validation statique : livré.
2. WordPress local : un projet par site, une base et un utilisateur par site
   dans l'unique MariaDB, import avec détection du préfixe, secrets par site.
   Aucun mode `dedicated`, aucune commande `set-db-mode`. Livré : voir
   [Sites WordPress](#sites-wordpress--étape-2).
3. Sauvegarde cohérente de la plateforme, copie S3 et restauration complète
   testée dans des données isolées. Livré : voir
   [Sauvegardes, S3 et test de restauration](#sauvegardes-s3-et-test-de-restauration--étape-3).
   Avec le [monitoring](#monitoring--étape-3) et la
   [mise à jour des images](#mettre-à-jour-une-image--étape-3).
   La simulation du rollback est faite avec l'étape 4.
4. Préparation puis répétition locale du déplacement Odoo, avec les images
   exactes, les addons et les données d'origine, sans mise à niveau.
   Livré : voir [Déplacement Odoo](#déplacement-odoo-sans-mise-à-niveau--étape-4),
   rollback répété.
5. Migration réelle, puis bascule WordPress suivant la procédure ci-dessous.

Avant la production, tout se répète sur le VPS de staging avec la checklist
[STAGING.fr.md](STAGING.fr.md).

**Commandes du quotidien** : [AIDE-MEMOIRE.fr.md](AIDE-MEMOIRE.fr.md).

**Reprise sur un serveur vierge** : [REPRISE.fr.md](REPRISE.fr.md).

Le VPS n'est pas concerné par l'étape 1. Le résultat des tests et le commit
sont à relire avant de poursuivre. La migration réelle reste une opération
ultérieure à convenir ; aucun changement DNS ou de déploiement automatique
n'est réalisé ici.

## Organisation cible

```text
/srv/docker/
├── odoo-vps/                   # dépôt Git conservé, sources des Compose/scripts
├── .env                       # paramètres communs, aucune valeur secrète
├── secrets/                   # hors Git, accès privé sur l'hôte
│   ├── odoo/
│   │   ├── postgres_password  # mot de passe existant, identique côté Odoo/PG
│   │   └── odoo.conf          # configuration existante, dont admin_passwd
│   ├── mariadb/root_password
│   ├── wordpress/<site>/db_password  # mot de passe MariaDB du site
│   ├── backup/                # restic_repository, restic_password, aws_credentials
│   └── monitor/               # telegram_bot_token, telegram_chat_id
├── caddy/
│   ├── Caddyfile
│   ├── sites/<site>.caddy     # généré par scripts/wordpress.sh
│   ├── data/                  # certificats et état ACME à conserver
│   └── config/
├── odoo/
│   ├── addons/                # copies exactes des dépôts, commits relevés
│   ├── filestore/             # /var/lib/odoo complet
│   └── postgres/              # /var/lib/postgresql/data, PostgreSQL 16
├── mariadb/data/
├── wordpress/<site>/
│   ├── site.env               # paramètres non secrets du site
│   └── html/                  # site WordPress complet (cœur, extensions, médias)
└── backups/<identifiant>/      # ensembles cohérents et manifestes
```

Tous les montages utilisent `PLATFORM_ROOT` dans le `.env` commun. Le nom du
dossier courant ou l'emplacement du dépôt ne changent donc pas les chemins.
Les montages refusent de créer silencieusement une source absente.

Les projets ont des noms explicites : `odoo-vps-caddy`, `odoo-vps-odoo` et
`odoo-vps-mariadb`. Les sites sont `odoo-vps-wp-<site>` ; un identifiant de
site contient des minuscules ASCII, chiffres et tirets (ex. `my-blog`).
Sa base et son utilisateur MariaDB s'appellent `wp_<site>`, tirets remplacés
par `_` (ex. `wp_my_blog`) : un tiret n'est pas un identifiant SQL simple.
Utiliser aussi `--project-name` dans les commandes, car une variable ambiante
`COMPOSE_PROJECT_NAME` peut surcharger le `name` d'un fichier Compose.

Les réseaux sont externes et portent des noms constants :

- `odoo-vps-proxy` : Caddy, Odoo et les futurs frontaux WordPress ; alias
  `odoo-app` pour Odoo et, plus tard, `wp-<site>` par site.
- `odoo-vps-odoo-db` : Odoo et PostgreSQL seulement.
- `odoo-vps-wordpress-db` : MariaDB et les futurs sites WordPress seulement ;
  alias `wordpress-db` pour MariaDB.

Les bases n'exposent aucun port sur l'hôte et ne rejoignent pas le réseau du
proxy. Odoo conserve son accès de diagnostic `127.0.0.1:8069`. Caddy est le
seul point d'entrée public. MariaDB est commune aux sites : chaque utilisateur
n'aura des droits que sur sa base, jamais les droits root ni `GRANT OPTION`.
Les sites partageront toutefois le serveur et le réseau MariaDB ; une forte
isolation entre clients n'est pas un objectif de cette version.

Les réseaux sont créés une fois avant le démarrage de la cible par
`scripts/platform-networks.sh`, idempotent : il crée les réseaux absents et
vérifie ceux qui existent (driver `bridge`, réseaux de bases `internal`) sans
jamais les modifier ni les supprimer. Compose ne gère pas leur cycle de vie.
Voir la [documentation Docker sur les réseaux externes](https://docs.docker.com/reference/compose-file/networks/).

## Secrets et images

Le `.env` commun contient les chemins, les références d'images et les noms
non secrets des bases et utilisateurs. Il n'est jamais utilisé comme script
shell par les nouveaux scripts. Les mots de passe sont des fichiers propres
à chaque application, montés uniquement dans les services concernés via
`secrets` et lus avec `*_FILE`.
Voir les [secrets Compose](https://docs.docker.com/compose/how-tos/use-secrets/)
et le [support PASSWORD_FILE dans l'image Odoo 19](https://github.com/odoo/docker/blob/master/19.0/entrypoint.sh).

Le mot de passe maître Odoo reste dans la copie privée de `odoo.conf`, qui
est montée en lecture seule. Conserver les réglages existants, notamment
`dbfilter`, `addons_path`, `proxy_mode` et les paramètres de workers. Si un
`db_password` explicite y figure, il doit correspondre au fichier de secret.

Les secrets Compose locaux sont des montages de fichiers, pas un coffre
chiffré. `secrets/` est en mode 700. Sur Ubuntu, donner aux fichiers utilisés
par Odoo un propriétaire/groupe correspondant à l'image source et un mode
lisible par son utilisateur (habituellement `100:101`, mode 440). Ne pas
compter sur `uid`/`gid` dans Compose pour changer le propriétaire d'un secret
basé sur un fichier. Le script prépare les dossiers mais n'attribue pas les
permissions applicatives : elles seront validées avec les images réelles.
Les identifiants MariaDB root ne sont jamais montés dans WordPress.

Les exemples sont versionnés, les secrets et les données ne le sont jamais.
Les clés S3/restic et Telegram quitteront le `.env` historique lors de
l'adaptation des scripts, dans leurs fichiers privés respectifs. Conserver
une copie de la clé restic hors du serveur et du bucket.

Toutes les références d'images sont obligatoires et immuables (`@sha256:…`
ou ID local `sha256:…`). Le contrôle statique rejette un tag mutable.
Tous les services ont `pull_policy: never` : les images devront être chargées
explicitement avant un démarrage. Le Compose Odoo n'a ni `build`, ni service
d'initialisation/mise à jour, ni commande `-u`. Le Dockerfile historique reste
inchangé et n'est pas exécuté pendant un déplacement.

## Préparation et validation en local

Depuis le dépôt, utiliser une destination locale distincte des données
actuelles. Exemple temporaire, sans Docker actif ni connexion au VPS :

```bash
PLATFORM_TEST_DIR="$(mktemp -d /tmp/odoo-platform.XXXXXX)"
scripts/prepare-platform.sh "$PLATFORM_TEST_DIR"
```

Le script crée le `.env` commun et un Caddyfile local seulement s'ils
n'existent pas. Une nouvelle exécution conserve les fichiers, les secrets
et les données existants. Aucun mot de passe n'est généré : la migration
devra reprendre ceux d'Odoo ; les futurs secrets WordPress seront créés à
l'étape 2. Le Caddyfile local est un exemple, pas la configuration HTTPS cible.

Après renseignement des références d'images et des fichiers privés :

```bash
scripts/check-platform.sh "$PLATFORM_TEST_DIR"
```

Le contrôle utilise uniquement `docker compose config` ; il ne contacte pas
le moteur Docker. Il vérifie les fichiers requis, la correspondance de
`PLATFORM_ROOT` avec la destination, le modèle Compose et les références
d'images immuables. Il ne vérifie ni le contenu de `odoo.conf`, ni
les versions réellement exécutées, ni la lisibilité des fichiers dans les
conteneurs. Les tests utilisent des valeurs fictives dans un dossier
temporaire et une socket Docker inexistante :

```bash
python3 -m unittest discover -s tests -v
shellcheck scripts/*.sh
```

Pour inspecter un projet manuellement, toujours sélectionner son fichier,
son `.env` et son nom explicites. Exemple sans démarrage :

```bash
docker compose --env-file "$PLATFORM_TEST_DIR/.env" \
  --project-name odoo-vps-odoo \
  --file platform/odoo/compose.yaml config --quiet
```

## Sites WordPress — étape 2

Chaque site est un projet Compose distinct, `odoo-vps-wp-<site>`, construit
depuis le modèle commun [`wordpress/compose.yaml`](wordpress/compose.yaml) et
géré par [`scripts/wordpress.sh`](../scripts/wordpress.sh) (référence :
[SCRIPTS.fr.md](../SCRIPTS.fr.md#wordpresssh)).

```bash
R=/srv/docker
scripts/wordpress.sh "$R" add my-blog my-blog.exemple.be www.my-blog.exemple.be
scripts/wordpress.sh "$R" import my-blog export.sql.gz site.tar.gz
scripts/wordpress.sh "$R" wp my-blog plugin list
scripts/wordpress.sh "$R" list
```

**Indépendance des sites.** Tout le site est persistant
(`<racine>/wordpress/<site>/html`) : cœur, extensions, thèmes, `.htaccess`,
`.user.ini` et mises à jour faites depuis l'administration survivent à la
recréation du conteneur. L'image ne fixe que PHP et Apache ; un site peut
utiliser sa propre image en ajoutant `WORDPRESS_IMAGE=` (référence immuable)
à son `site.env`. Réglages PHP communs : [`wordpress/php.ini`](wordpress/php.ini)
(envoi de 64 Mo, 256 Mo de mémoire).

**Base.** Une base et un utilisateur `wp_<site>` par site dans la MariaDB
partagée, avec `ALL PRIVILEGES` sur cette seule base : ni root, ni
`GRANT OPTION`, aucune visibilité sur les autres bases. `add` et `up` les
créent ou les revérifient (idempotent) avec le secret root MariaDB, lu dans
le conteneur MariaDB et jamais monté dans WordPress.

**Secrets.** Le mot de passe du site est
`<racine>/secrets/wordpress/<site>/db_password`, généré par `add` (64 caractères
hexadécimaux), jamais régénéré ensuite. Il est lu par l'image via
`WORDPRESS_DB_PASSWORD_FILE`. Le fichier est en mode 444 : monté tel quel dans
le conteneur, il doit être lisible par `www-data` ; sur l'hôte, il est protégé
par les dossiers `secrets/` en mode 700. Les clés de session WordPress sont
générées par l'image dans le `wp-config.php` du site, hors Git.

**Durcissement par défaut.** `DISALLOW_FILE_EDIT` : l'éditeur de code de
l'administration est désactivé, les mises à jour restent possibles. Le
conteneur WordPress est sur le réseau proxy (alias `wp-<site>`) et sur le
réseau MariaDB, jamais sur celui d'Odoo. WP-CLI tourne en `www-data` et
n'accède qu'à la base.

**Démarrage.** Le service a un healthcheck (fichiers copiés au premier
démarrage, `wp-config.php` créé, Apache qui répond) : `add` et `up` attendent
un site réellement prêt avant de rendre la main.

**Caddy.** `add` écrit `<racine>/caddy/sites/<site>.caddy` (domaines →
`wp-<site>:80`) et recharge Caddy. Le Caddyfile doit contenir
`import /etc/caddy/sites/*.caddy` (voir
[`caddy/Caddyfile.example`](caddy/Caddyfile.example)) ; une racine préparée
avant cette étape doit l'ajouter à la main, le script le signale sinon.

### Import d'un site existant

`import <site> <dump> <archive>`, sur un site déjà créé. Le dump peut être en
SQL brut ou compressé (gzip, bzip2, xz), l'archive un `.tar` brut ou
compressé de même ; le format est reconnu d'après le contenu du fichier, pas
son extension. Les deux fichiers sont vérifiés **avant** toute action sur le
site (zip refusé avec la commande de conversion, dump binaire ou archive
non tar refusés) :

1. Détection du préfixe des tables (table `<préfixe>options`), écrit dans
   `site.env`. Avertissement si le dump contient des tables MyISAM/Aria.
2. WordPress arrêté, base recréée à vide par root, puis chargée **avec
   l'utilisateur du site** : le dump ne peut agir que sur sa base. Les lignes
   `CREATE DATABASE` / `USE` d'un dump multi-bases et les clauses `DEFINER`
   (comptes de l'ancien hébergeur) sont retirées.
3. Fichiers : si l'archive contient un site complet (`wp-includes` trouvé
   jusqu'à 4 niveaux, ex. `public_html/`), tout le site est repris **avec ses
   versions**, sauf `wp-config.php`, qui reste celui de la plateforme (aucun
   identifiant de l'ancien hébergeur n'est repris). Sinon, `wp-content` seul
   est remplacé. Extraction dans un conteneur, propriétaire `www-data`.
4. Avertissement si `.user.ini` ou `.htaccess` contiennent un chemin de
   l'ancien hébergeur (`auto_prepend_file` de Wordfence, `/home/...`) : à
   corriger avant la mise en service.
5. Redémarrage du site.

`import` écrase la base et les fichiers du site : il sert à la répétition puis
au **dernier import** de la procédure de migration ci-dessous. Si le domaine
change : `wp <site> search-replace 'https://ancien' 'https://nouveau'
--skip-columns=guid`, d'abord avec `--dry-run`.

### Limites de l'étape 2

- Sauvegarde, restauration et monitoring des sites : voir l'étape 3 ci-dessous.
- Emails : `mail()` ne fonctionne pas dans le conteneur ; prévoir une
  extension SMTP par site.
- Suppression d'un site : `scripts/wordpress.sh <racine> remove <site>`. Le
  nom du site est demandé une seconde fois (ou `--confirm=<site>`). Le site
  est d'abord sauvegardé dans `backups/removed-<site>-<date>/` (base, droits,
  fichiers, `site.env`, secret) ; rien n'est supprimé si cette sauvegarde
  échoue. Puis conteneur, base et utilisateur, configuration Caddy (Caddy
  rechargé), fichiers (sans `sudo`) et secret. Ce dossier n'est ni purgé par
  la rotation ni pris par `latest` : le supprimer à la main quand il n'est
  plus utile. Restauration : `add <site> <domaines>`, puis `import <site>
  <dossier>/db.sql <dossier>/html.tar`.

### Tests

Statique, sans moteur Docker : `python3 -m unittest discover -s tests -v`
(modèle Compose du site, réseaux, secrets absents de la configuration, image
par site, validation `check-platform.sh`, noms de sites, préparation d'un
site sans régénérer son secret).

Intégration locale réalisée pour cette étape, dans une racine temporaire avec
les images locales en `sha256:` : réseaux créés puis revérifiés, MariaDB et
Caddy démarrés depuis leurs Compose, deux sites créés, isolation vérifiée
(`wp_dst` ne voit que sa base, refus d'accès à `wp_src`, droits limités),
mot de passe absent de `docker inspect`, import d'un export « hébergeur »
(`--databases`, trigger avec `DEFINER` étranger, `public_html/` complet avec
son propre `wp-config.php`, `.user.ini` à chemin absolu), import `wp-content`
seul, changement de domaine, réponses HTTP via Caddy, idempotence de `add`
et `up`.

## Déplacement Odoo sans mise à niveau — étape 4

[`scripts/platform-migrate-odoo.sh`](../scripts/platform-migrate-odoo.sh)
(référence : [SCRIPTS.fr.md](../SCRIPTS.fr.md#platform-migrate-odoosh)) déplace
Odoo de l'installation historique vers la plateforme **sans aucune mise à
niveau** : mêmes images (par ID, jamais un tag), mêmes données copiées à
l'identique, aucun build, pull, initialisation, `-i` ou `-u`, aucun appel à
l'ancien `deploy.sh`. La source n'est jamais modifiée : c'est une **copie**,
la source arrêtée et intacte reste le point de retour.

```bash
A=~/apps/odoo-vps        # installation historique
R=/srv/docker            # racine préparée (prepare-platform.sh), CADDY_IMAGE renseignée
scripts/platform-migrate-odoo.sh inventory   "$A" "$R"   # source en marche
scripts/platform-migrate-odoo.sh freeze-copy "$A" "$R"   # début de la coupure
scripts/platform-migrate-odoo.sh start       "$A" "$R"
scripts/platform-migrate-odoo.sh rollback    "$A" "$R"   # seulement si besoin
scripts/platform-migrate-odoo.sh reset-copy  "$A" "$R"   # après un échec de freeze-copy
```

**Ancienne installation mise en sommeil.** Une fois la migration validée,
pour éviter qu'un `docker compose` (ou Komodo) la relance ou la mette à jour
par erreur, renommer son fichier Compose :

```bash
mv "$A/compose.yaml" "$A/compose.yaml.legacy"      # mise en sommeil (le .env reste)
```

Le script refuse alors tout l'ancien dossier (« ancien dossier invalide :
compose.yaml et .env attendus »), **y compris pour le rollback**. Pour revenir
en arrière, remettre le fichier **avant** de lancer la phase :

```bash
mv "$A/compose.yaml.legacy" "$A/compose.yaml"      # puis seulement :
scripts/platform-migrate-odoo.sh rollback "$A" "$R"
```

Après un rollback, laisser le fichier sous son nom d'origine : la source est
de nouveau l'installation en service.

Toujours avec l'utilisateur du groupe `docker`, **jamais avec `sudo`** : le
script le refuse, car des fichiers créés en root bloqueraient la suite.

| Phase | Effet | Garde-fous |
|---|---|---|
| `inventory` | Relève projet, fichiers Compose, montages, **ID des images** Odoo/PostgreSQL/Caddy des conteneurs, `odoo --version`, `SHOW server_version`, `PG_VERSION`, **version de chaque module installé**, commits et modifications locales des addons → `backups/migration/inventory.txt`. Écrit `ODOO_IMAGE`/`POSTGRES_IMAGE` (IDs exacts), `POSTGRES_USER`/`POSTGRES_DB` dans le `.env` de la cible. | Exige Odoo 19 et PostgreSQL 16 ; refuse si la cible a déjà d'autres images. |
| `freeze-copy` | Arrête Odoo et Caddy de la source, **dump de point de retour** (`pg_dumpall`, plus `.env` et `odoo.conf` de la source) dans `backups/migration/`, arrête PostgreSQL proprement, puis copie `postgres/`, `filestore/`, `addons/`, `caddy/data`, `caddy/config` par un conteneur root (propriétaires et modes conservés). Reprend le mot de passe PostgreSQL et `odoo.conf` existants comme secrets (jamais régénérés) et le Caddyfile (`odoo:8069` → `odoo-app:8069`, import des sites ajouté). | Refuse de copier tant qu'un conteneur de la source tourne ; ne remplit jamais une destination non vide (vérifié en root : un dossier illisible n'est jamais pris pour vide) ; compare l'**empreinte** de chaque arbre (type, taille des fichiers, droits, propriétaire, chemin de chaque entrée ; pas `du`, qui mesure des blocs alloués différents pour un même contenu). En cas d'échec : message explicite, source toujours arrêtée et intacte ; `reset-copy` vide la cible, puis relancer `freeze-copy` (PostgreSQL de la source est redémarré seul pour le dump). |
| `start` | Crée les réseaux si besoin, démarre Odoo (et Caddy) sur la plateforme, relève les mêmes faits que l'inventaire. | Refuse si la source tourne (jamais deux installations sur les mêmes données ou ports). **Arrêt si images, versions ou modules diffèrent de l'inventaire** ; `/web/health` doit répondre 200. |
| `reset-copy` | Vide les dossiers de données de la cible (`odoo/*`, `caddy/data`, `caddy/config`) par un conteneur root, pour recommencer `freeze-copy`. | Refusé si la cible a déjà démarré (ses écritures seraient perdues) ou si son projet Odoo a des conteneurs. |
| `rollback` | Arrête la cible sans rien supprimer, relance la source sur ses données intactes (sans build), vérifie `/web/health`. | Rappelle que les écritures faites sur la cible après réouverture ne sont pas reprises. |

Entre `start` et la réouverture, tester à la main : connexion, pièces
jointes, addons, tâches planifiées et HTTPS. Ensuite seulement, adapter les
chemins cron/SSH et les workflows des dépôts principal et addons (ils ne
doivent plus appeler l'ancien `deploy.sh` ou `update-modules.sh`), puis
lancer une sauvegarde (`platform-backup.sh`) et son test de restauration.
Pour un point de retour complet avant de toucher à la source, une sauvegarde
`platform-backup.sh --images` de l'installation historique n'est pas
possible (autre organisation) : le dump, l'inventaire et la source intacte
en tiennent lieu ; un snapshot du serveur chez l'hébergeur les complète.

`ODOO_DIAGNOSTIC_ADDRESS` (`.env` commun, défaut `127.0.0.1:8069`) change
l'adresse de diagnostic d'Odoo si le port est déjà pris ; elle reste limitée
à l'hôte.

### Répétition locale réalisée

Source : **copie** de l'installation historique locale (code versionné,
`.env`, `odoo.conf`, base PostgreSQL 16 de 172 Mo, filestore, dépôts
addons et addons-pro), dans un dossier `odoo-vps`
comme sur le VPS, avec l'image historique construite par son Dockerfile
(`odoo-vps-odoo:19.0`). Résultats :

- `inventory` : Odoo `19.0-20261102`, PostgreSQL 16.15, 89 modules installés
  et leurs versions, commits des deux dépôts ; images figées par ID.
- `freeze-copy` : point de retour (dump de 22 Mo), copies contrôlées
  (base 4 456 entrées / 176 Mo, filestore 894 / 16 Mo, addons 3 336 / 29 Mo).
  Un premier essai a échoué sur un dossier en mode 0500 (particularité de
  Docker Desktop sous macOS, sans effet sous Linux) : il a révélé un arrêt
  sans message, corrigé (échec explicite), et validé la reprise.
- `start` : images, versions et 89 modules **identiques** à l'inventaire,
  aucune trace de mise à niveau dans les logs, `/web/login` à 200 en direct
  et via Caddy, 537 pièces jointes.
- `rollback` : source relancée saine sur ses données intactes ; une écriture
  faite sur la cible n'y figure pas ; `start` refusé tant que la source
  tourne ; retour vers la cible possible ensuite, ses données conservées.
- Sauvegarde de la cible puis test de restauration **avec l'image et les
  données réelles** : 89 modules, 461 fichiers joints tous présents, HTTP 200.
  Point de retour `--images` : 2,8 Go, archive contenant bien l'image exacte
  (ID vérifié), supprimé ensuite.

Constat hors migration : la source locale journalise déjà « `comic_shop`
n'est pas chargé », car son `odoo.conf` ne liste que `comics-collections`
alors que `comic_shop` est passé dans addons-pro. La migration
reproduit fidèlement cet état, comme elle le doit. Sur le VPS, le corriger
**avant** ou **après** la migration, jamais pendant : `addons_path =
/mnt/extra-addons,/mnt/extra-addons/*` et le dépôt pro cloné (README
principal, « Migration du VPS existant »).

## Construire l'image Odoo et gérer les modules — étape 4

Le Compose Odoo de la plateforme n'a volontairement ni build, ni
initialisation, ni `-u`. Ces opérations passent par
[`scripts/platform-odoo.sh`](../scripts/platform-odoo.sh) (référence :
[SCRIPTS.fr.md](../SCRIPTS.fr.md#platform-odoosh)) :

```bash
R=/srv/docker
scripts/platform-odoo.sh build "$R"                    # image depuis le Dockerfile du dépôt
scripts/platform-odoo.sh init "$R"                     # nouvelle base (premier démarrage)
scripts/platform-odoo.sh update "$R"                   # modules par défaut (ODOO_UPDATE_MODULES)
scripts/platform-odoo.sh update "$R" comic_shop,comic_ai
```

- `build` construit `odoo-vps-odoo:<version>-<date>` (dépendances Python de
  `addons-requirements.txt`). Il écrit l'ID dans `ODOO_IMAGE` **seulement si
  elle est vide** (nouveau serveur) ; sinon il l'affiche sans rien changer :
  remplacer l'image d'un Odoo en service est une mise à niveau, à faire après
  `platform-backup.sh` et `platform-restore-test.sh`. Une migration ne
  construit rien (phase `inventory`).
- `init` crée `ODOO_DB` (module `base`, sans démo) et affiche un mot de passe
  admin temporaire, transmis à Odoo par l'entrée standard. Sans effet si la
  base existe : contrairement à l'ancien `init-db.sh`, il ne réinitialise
  jamais le mot de passe d'une base en service.
- `update` vérifie d'abord que chaque module demandé est **installé** (Odoo
  ignore sans erreur un module inconnu ou absent : une faute de frappe
  passerait pour un succès), puis arrête Odoo, lance `-u` avec l'image en
  service et relance Odoo, même en cas d'échec. Coupure le temps de la mise
  à jour. Pour installer un nouveau module : depuis l'interface Odoo
  (Applications), puis `update` aux mises à jour suivantes.

Tests : refus statiques (commande inconnue, PostgreSQL absent). Intégration
sur une racine neuve : `build` (ODOO_IMAGE vide puis renseignée), `init`
(base créée, connexion admin par l'API avec le mot de passe temporaire
acceptée, mauvais mot de passe refusé), second `init` sans effet, `update`
de modules installés (Odoo relancé, `/web/health` à 200), module inexistant
et nom invalide refusés **sans arrêter Odoo**.

## Point de retour et restauration des données

Pour Odoo, la phase `rollback` de `platform-migrate-odoo.sh` applique ce
retour quand la source est restée arrêtée et intacte (cas normal, répété en
local). Les étapes ci-dessous couvrent le cas général, y compris une source
modifiée depuis le gel.

Un `git revert` ne restaure pas une base ou un filestore. Avant migration,
créer un ensemble identifié contenant : dump SQL, fichiers persistants,
configurations privées, images exactes, code/addons, inventaire et empreintes.
Un snapshot fournisseur peut le compléter ; il doit être pris après gel des
écritures et, pour un datadir brut, arrêt propre des bases, sur tous les
volumes concernés. Ne pas considérer une copie de volume à chaud comme un
point de retour cohérent.

Procédure de retour à répéter localement :

1. Remettre la maintenance et arrêter toutes les écritures de la cible,
   y compris cron, workers, webhooks et déploiements. Archiver séparément son
   état avant toute restauration pour conserver les éventuelles nouvelles
   écritures et pouvoir les analyser.
2. Arrêter ses conteneurs sans supprimer les données. Rétablir les images,
   le code, les configurations et les secrets d'origine à partir de
   l'inventaire. Restaurer l'ensemble du même identifiant dans des répertoires
   vides : soit le snapshot froid complet, soit le dump SQL dans une base
   neuve avec les rôles/droits et les fichiers persistants correspondants.
   Ne pas importer un ancien dump par-dessus une base modifiée.
3. Relancer la source sur ces données restaurées. Si la source conservée
   intacte est utilisée directement, vérifier qu'elle correspond exactement
   au point de retour retenu et qu'aucun processus n'a écrit depuis le gel.
4. Tester connexion, fichiers, comptes et HTTPS, puis rétablir routage/DNS
   vers la source. Garder la cible fermée aux écritures pendant propagation.
   Réactiver tâches et déploiements de la source après vérification.

Un retour à l'état avant migration abandonne les écritures intervenues après
réouverture de la cible. La répétition et la décision de réouverture doivent
tenir compte de ce point ; une bascule retour sans perte après réouverture
exige un dernier export de la cible gelée et sa restauration compatible sur
la source. Ne jamais rouvrir deux serveurs en écriture sur un même site.

## Sauvegardes, S3 et test de restauration — étape 3

Trois scripts, références dans [SCRIPTS.fr.md](../SCRIPTS.fr.md) :

```bash
R=/srv/docker
scripts/platform-backup.sh "$R"                     # ensemble local + copie S3
scripts/platform-fetch.sh "$R" list                 # ensembles présents dans S3
scripts/platform-fetch.sh "$R" 20261113T020000Z     # récupération par identifiant
scripts/platform-restore-test.sh "$R" 20261113T020000Z            # ensemble local
scripts/platform-restore-test.sh "$R" "$R/backups/s3-20261113T020000Z"  # copie S3
```

Les scripts historiques `backup.sh` et `fetch-s3-backup.sh` restent ceux de
l'installation actuelle ; ils ne sauvegardent pas la nouvelle plateforme.

### Ensemble de sauvegarde

Un identifiant unique (`AAAAMMJJTHHMMSSZ`, UTC) pour tout le contenu :

| Fichier | Contenu |
|---|---|
| `odoo/globals.sql` | rôles PostgreSQL (`pg_dumpall --globals-only`) |
| `odoo/db-<base>.sql` | dump cohérent de chaque base (`pg_dump --create`), client de la même image |
| `odoo/filestore.tar`, `odoo/addons.tar` | `/var/lib/odoo` complet, addons exacts |
| `wordpress/<site>/db.sql` | `mariadb-dump --single-transaction --quick --routines --events --triggers` ; `--lock-tables` si le site a des tables non InnoDB |
| `wordpress/<site>/grants.sql`, `site.env` | utilisateur et droits du site, paramètres |
| `wordpress/<site>/html.tar` | site complet (cœur, extensions, médias, `wp-config.php`) |
| `couchdb/data.tar`, `couchdb/local.tar` | CouchDB (Obsidian) : données et réglages (dont le compte administrateur), copie à chaud ; seulement si CouchDB est utilisé |
| `caddy/caddy.tar` | Caddyfile, `sites/`, certificats et état ACME |
| `secrets.tar`, `platform.env` | secrets de toutes les applications, `.env` commun |
| `images/*.tar` | images exactes, seulement avec `--images` (les images à ID local se sauvegardent à part : `--images-only`) |
| `manifest.txt` | ce que l'ensemble doit contenir (`attendu=odoo`, `attendu=couchdb`, `attendu=wordpress:<site>`, relevé sur la plateforme avant la sauvegarde), versions (PostgreSQL, Odoo, MariaDB, WordPress), images du `.env` et images réellement utilisées par chaque conteneur, commits des addons et du dépôt |
| `SHA256SUMS` | empreinte de chaque fichier |

Les archives de fichiers sont créées par un conteneur root sans réseau (image
Caddy déjà présente) : elles lisent les fichiers des conteneurs (uid 100,
`www-data`, root) sans `sudo`. Les dumps ne sont pas compressés : restic
compresse et déduplique. L'ensemble et son dossier sont privés (mode 700).

**Vérifications de départ.** Avant tout travail, la sauvegarde contrôle le
moteur Docker et la présence des images nécessaires (outil d'archivage, et
restic si S3 est configuré). La plateforme ne télécharge jamais rien
(`pull_policy: never`) : une image supprimée par un nettoyage Docker
(`docker image prune -a`, `docker system prune -a`) cassait la copie S3 en
cours de route, après la sauvegarde locale. L'arrêt est maintenant immédiat,
avec l'image en cause et la commande pour la récupérer (`docker pull
<dépôt>@sha256:…`, identique par construction ; une image locale `sha256:…`
se recharge depuis une sauvegarde `--images`). **Ne jamais nettoyer les
images avec `-a` sur ce serveur.** Cela vaut aussi pour les outils de gestion
Docker : l'option *Auto Prune* de Komodo (élagage quotidien des images) a
supprimé restic et wp-cli, utilisées seulement à la demande. La désactiver
sur ce serveur (Komodo : Servers, Config).

**Résultat de chaque exécution.** `backups/backup-status.log` reçoit une
ligne par exécution, y compris un échec survenu dès les vérifications :
`TS<TAB>set=ID<TAB>result=R<TAB>step=S<TAB>s3=X` : date, ensemble, `result=ok|failed`,
étape en cours (`preflight`, `lock`, `odoo`, `wordpress`, `couchdb`, `base_files`,
`s3_copy`, `local_purge`), état de la copie S3
(`s3=sent|failed|not_attempted|not_configured`). Le monitor lit ces champs à leur
position exacte. Un ancien journal (`resultat=SUCCÈS`) n'est pas lu : voir
[docs/UPGRADE-journals.fr.md](../docs/UPGRADE-journals.fr.md) pour la bascule et le retour arrière.

**Atomicité.** L'ensemble est construit dans `<id>.partial` et renommé
seulement s'il est complet ; en cas d'échec il est supprimé, rien n'est purgé
et le code de sortie est non nul. Un verrou empêche deux sauvegardes
simultanées.

**Cohérence : sauvegarde à chaud (décision de l'étape 2).** Les services ne
sont pas arrêtés. Chaque dump est cohérent en lui-même ; les fichiers sont
copiés juste après les dumps. Écart possible : un fichier joint ou un média
ajouté entre-temps, présent dans les fichiers mais pas en base, sans effet.
Le cas inverse (fichier supprimé entre dump et copie) est détecté par le test
de restauration. **Pour un point de retour de migration**, arrêter d'abord
toutes les écritures (voir plus haut) puis lancer la sauvegarde, avec
`--images` pour conserver les images exactes.

### Copie S3

Activée par trois fichiers dans `<racine>/secrets/backup/` (jamais dans le
`.env`), lus via `*_FILE` par le projet `odoo-vps-backup`
([`backup/compose.yaml`](backup/compose.yaml)) : `restic_repository`
(`s3:https://<endpoint>/<bucket>/<dossier>`), `restic_password` (clé de
chiffrement, **copie à garder hors du serveur et du bucket**) et
`aws_credentials` (format AWS : `[default]`, `aws_access_key_id = ...`,
`aws_secret_access_key = ...`). Région : `BACKUP_S3_REGION` dans le `.env`
commun (`gra` OVHcloud, `fr-par` Scaleway, etc.). Le bucket doit exister.

- Un **snapshot restic unique par ensemble** (tag `set:<id>`) : l'ensemble
  figé est transmis en archive tar par l'entrée standard, jamais lu dans les
  données vives, sans montage.
- Envoi en échec : le snapshot éventuellement partiel est retiré du dépôt,
  l'ensemble local est conservé, aucune purge.
- Rotation S3 (`BACKUP_S3_KEEP_DAILY/_WEEKLY/_MONTHLY`, défaut 7/4/12), puis
  `restic check`. Purge locale (`BACKUP_LOCAL_KEEP` ensembles, défaut 3)
  **seulement après** la réussite de l'envoi.
- `platform-fetch.sh` récupère **par identifiant** (jamais deux snapshots
  `latest` indépendants), vérifie les empreintes, dans
  `<racine>/backups/s3-<id>/`.

### Test de restauration

`platform-restore-test.sh` restaure un ensemble (local ou récupéré de S3)
dans un environnement jetable : conteneurs et dossiers propres au test, sur un
**réseau Docker interne** créé pour l'occasion (aucun accès extérieur :
courriels, webhooks, paiements et tâches externes ne peuvent partir ; aucun
port publié). Images : celles enregistrées dans l'ensemble, sans
téléchargement. Vérifications :

1. empreintes de tous les fichiers ;
2. **complétude**, avant toute restauration : chaque élément annoncé par le
   manifeste (`attendu=`) est présent ; et, pour un ensemble de cette
   plateforme, Odoo y figure si PostgreSQL a des données, ainsi que chaque
   site WordPress qui existait déjà à la date de l'ensemble. Ce second
   contrôle ne dépend pas de la sauvegarde : il attrape une sauvegarde qui
   aurait sauté un élément sans erreur (cas réel corrigé : Odoo omis si
   PostgreSQL était arrêté). Un ensemble vide est refusé. L'échec nomme
   l'élément manquant, par exemple `ensemble incomplet, absent :
   odoo(données présentes sur la plateforme)` ;
3. Odoo : import des rôles et des bases, modules installés, **chaque fichier
   joint référencé en base présent dans le filestore**, puis Odoo démarré sur
   ces données avec la même image et la configuration de l'ensemble, sans
   tâches planifiées ni `-i`/`-u` : `/web/health?db_server_status=1` et
   `/web/login` doivent répondre 200 ;
4. chaque site WordPress : base et utilisateur recréés, import **avec les
   seuls droits du site**, option `siteurl` présente, site démarré sans
   WP-Cron : `wp-login.php` doit répondre 200 pour son domaine.

Le résultat, l'identifiant, la source et la durée sont ajoutés à
`<racine>/backups/restore-tests.log`. À faire avant la migration, puis
régulièrement et après tout changement de format ou de version.

### Tests réalisés (étape 3)

Statique : 27 tests (modèle restic sans secret dans la configuration, ni
montage ; validation conditionnelle ; arguments des scripts). Intégration
locale, racine temporaire, S3 local : Odoo (base initialisée, fichiers
joints), MariaDB, Caddy et un site WordPress démarrés depuis leurs Compose ;
sauvegarde complète puis envoi S3 ; test de restauration réussi en 12 s
(14 modules, 12 fichiers joints, HTTP 200 Odoo et WordPress) ; récupération
S3 par identifiant, copie identique à l'ensemble local, test de restauration
de cette copie réussi. Échecs vérifiés : ensemble altéré (empreintes), fichier
joint supprimé du filestore (1/12 détecté), sauvegarde interrompue (`.partial`
supprimé, aucune purge, code 1), sauvegarde concurrente refusée, rotation
locale à 3 ensembles après succès. Le test a aussi révélé une course au
premier démarrage de WordPress, corrigée par un healthcheck : `up --wait`
attend un site réellement prêt.

Reste à faire : la simulation du rollback suppose la répétition du
déplacement d'Odoo, elle est donc intégrée à l'étape 4.

## Monitoring — étape 3

`scripts/platform-monitor.sh <racine>`, à lancer par cron toutes les
5 minutes (référence : [SCRIPTS.fr.md](../SCRIPTS.fr.md#platform-monitorsh)).
**Savoir ce qui est surveillé** : `scripts/platform-monitor.sh <racine>
--details` liste chaque contrôle avec sa valeur (✓ / ✗), les contrôles non
actifs (·) et l'état de Telegram, sans envoyer d'alerte ni modifier l'état.
Alerte Telegram **uniquement au changement d'état** (🔴 apparition,
✅ résolution) ; les problèmes en cours sont affichés à chaque passage. Code
de sortie 1 tant qu'un problème est en cours.

| Contrôle | Problème signalé |
|---|---|
| Disque de la racine (`df -P`), RAM et charge CPU (Linux, `/proc`) | au-delà des seuils (`MONITOR_DISK_THRESHOLD`, `MONITOR_RAM_THRESHOLD`, charge à 1 min > cœurs × `MONITOR_LOAD_FACTOR`, défaut 1.0) |
| Conteneurs : Caddy, Odoo + PostgreSQL, MariaDB (s'il y a des sites), CouchDB (si `COUCHDB_IMAGE` est renseigné), chaque site | absent, arrêté, ou healthcheck en échec |
| Odoo direct `/web/health?db_server_status=1` (`MONITOR_ODOO_URL`) | pas de réponse 200 (500 si PostgreSQL ne répond plus) |
| Odoo public `MONITOR_PUBLIC_URL/web/health` (facultatif) | idem, y compris DNS, HTTPS et certificat |
| Chaque site WordPress : `WP_HEALTH_URL` du `site.env`, sinon `<premier domaine>/wp-login.php` | pas de réponse 200 (500 si MariaDB ne répond plus) |
| Moteur Docker et images (Odoo, PostgreSQL, Caddy, MariaDB, WordPress, WP-CLI, restic) | moteur injoignable (un seul problème), image absente du serveur, avec la commande pour la récupérer |
| Dernière exécution de la sauvegarde (dernière ligne de `backup-status.log`) | `result=failed`, avec l'`step` |
| Dernière copie S3 réussie (dernière ligne avec `s3=sent`, même si son `result` est `failed`) | aucune, ou plus vieille que `MONITOR_BACKUP_MAX_AGE_HOURS` (26 h) : une sauvegarde locale récente ne dit pas que la copie hors du serveur est partie |
| Dernier ensemble complet de `backups/` | absent ou plus vieux que `MONITOR_BACKUP_MAX_AGE_HOURS` (26 h) |
| Dernière ligne de `backups/restore-tests.log` (champ `result=`) | absente, `result=failed`, ou plus vieille que `MONITOR_RESTORE_TEST_MAX_AGE_DAYS` (35 j) |

**Compte rendu quotidien** (`MONITOR_DAILY_REPORT`, défaut 07:30, heure de
`MONITOR_TIMEZONE`, défaut Europe/Brussels, indépendante du fuseau du
serveur ; `off` pour désactiver) : au premier passage après cette heure, un
message « ✅ N contrôles OK » ou la liste des problèmes en cours. **Son
absence un matin signale que le monitoring lui-même ne tourne plus.** Une
adresse injoignable (nom inconnu, connexion refusée, délai, certificat) est
signalée comme telle plutôt que par « HTTP 000 ».

Secrets Telegram en fichiers : `<racine>/secrets/monitor/telegram_bot_token`
et `telegram_chat_id` (création du bot : README principal, « Obtenir le bot
Telegram et le chat ID »). Le jeton est passé à `curl` par sa configuration,
jamais en argument. Sans ces fichiers, rien n'est envoyé : affichage
seulement. Comme pour l'installation historique, une panne complète du
serveur ne peut pas être détectée depuis lui-même : prévoir un contrôle
externe (UptimeRobot ou équivalent) sur les URL publiques.

Tests : 3 tests statiques (alerte unique puis « en cours », contrôles de
sauvegarde et de restauration, résolution). Intégration locale : plateforme
complète, alertes « aucune sauvegarde / aucun test » résolues après
`platform-backup.sh` et `platform-restore-test.sh` ; arrêt de WordPress et de
MariaDB détecté (conteneurs et HTTP 502), sans nouvelle alerte au passage
suivant, puis résolutions au redémarrage. Ce test a révélé que `wordpress.sh up`
lancé juste après un redémarrage de MariaDB échouait : `wordpress.sh` et
`platform-backup.sh` attendent désormais que MariaDB soit saine (60 s au plus).

## Planification — tâches automatiques

Rien ne tourne tout seul tant que ces tâches ne sont pas installées, par
`crontab -e` de l'utilisateur du groupe `docker` (jamais root) :

```
# Monitoring toutes les 5 minutes (compte rendu quotidien à 7 h 30)
*/5 * * * * /srv/docker/odoo-vps/scripts/platform-monitor.sh /srv/docker >> /home/odoo/platform-monitor.log 2>&1
# Sauvegarde complète + copie S3 chaque nuit à 2 h 30 (heure du serveur)
30 2 * * * /srv/docker/odoo-vps/scripts/platform-backup.sh /srv/docker >> /home/odoo/platform-backup.log 2>&1
# Images non téléchargeables (ID local : Odoo, PostgreSQL) vers S3, chaque nuit à 3 h 15
# (sans changement d'image, simple requête S3)
15 3 * * * /srv/docker/odoo-vps/scripts/platform-backup.sh /srv/docker --images-only >> /home/odoo/platform-images.log 2>&1
# Test de restauration de la dernière sauvegarde, chaque dimanche à 4 h
0 4 * * 0 /srv/docker/odoo-vps/scripts/platform-restore-test.sh /srv/docker latest >> /home/odoo/platform-restore-test.log 2>&1
```

Les heures de cron sont celles du serveur (souvent UTC : `timedatectl`).
Les tâches se surveillent mutuellement : une sauvegarde manquante depuis
26 h, un test de restauration en échec ou plus vieux que 35 jours, et
l'absence du compte rendu quotidien signalent une tâche arrêtée.

Rotation des journaux, une fois (`sudo`), dans
`/etc/logrotate.d/odoo-vps-platform` :

```
/home/odoo/platform-*.log {
    weekly
    rotate 8
    compress
    missingok
    notifempty
    copytruncate
}
```

Pendant la sauvegarde, les services restent en ligne ; la charge du serveur
augmente le temps de la copie. Sur le staging (ensemble de 431 Mo), le test
de restauration prend 56 s ; mesurer la durée de la sauvegarde elle-même
(`time scripts/platform-backup.sh`) avant de fixer l'heure en production.

## Mettre à jour une image — étape 3

Les images sont figées par digest et jamais téléchargées par Compose
(`pull_policy: never`). Pour appliquer un correctif de sécurité :

```bash
R=/srv/docker
scripts/platform-image.sh "$R" CADDY_IMAGE caddy:2.10                 # .env commun
scripts/platform-image.sh "$R" WORDPRESS_IMAGE wordpress:6.8-php8.4-apache --site my-blog
```

Le script télécharge le tag **explicite** demandé, résout son digest
(`dépôt@sha256:...`), l'écrit dans le `.env` commun (ou dans le `site.env`
d'un seul site, pour la version de PHP de ce site) et consigne l'ancienne
valeur dans `<racine>/backups/image-changes.log`. Il ne redémarre rien et
affiche la commande à lancer **après une sauvegarde**. Retour arrière :
remettre l'ancienne valeur du journal et relancer la même commande.

Images acceptées : `CADDY_IMAGE`, `MARIADB_IMAGE`, `COUCHDB_IMAGE`, `WORDPRESS_IMAGE`,
`WORDPRESS_CLI_IMAGE`, `RESTIC_IMAGE`. `ODOO_IMAGE` et `POSTGRES_IMAGE` sont
refusées : leur changement touche aux données (mise à niveau d'Odoo ou de
PostgreSQL) et suit une procédure planifiée, avec sauvegarde et test de
restauration. Pour MariaDB, rester dans la même version majeure (ex. `11.4`)
sauf mise à niveau préparée. Rythme conseillé : vérifier les nouvelles
versions chaque mois, ou dès qu'un avis de sécurité concerne une image.

Tests : refus vérifiés sans moteur Docker (images porteuses de données,
variable inconnue, tag absent ou déjà figé, `--site` mal employé, site
inconnu). Intégration locale : écriture du digest de `caddy:2`, deuxième
passage sans changement, journal, référence acceptée par Compose.

## CouchDB pour Obsidian (LiveSync)

Service facultatif : `platform/couchdb/compose.yaml` (projet `odoo-vps-couchdb`),
pour le plugin Obsidian *Self-hosted LiveSync*. Il n'est utilisé que si
`COUCHDB_IMAGE` est renseigné dans le `.env` commun.

- Jamais exposé publiquement : joignable par Caddy, sur le réseau `proxy` (alias
  `couchdb-app`, port 5984), et sur l'hôte seulement (`127.0.0.1:5984`, réglable par
  `COUCHDB_LOCAL_ADDRESS`), par exemple pour `tailscale serve`. LiveSync exige
  HTTPS, fourni par Caddy ou Tailscale.
- Données dans `<racine>/couchdb/data`, réglages dans `<racine>/couchdb/local.d/`
  (dossiers créés par `prepare-platform.sh`).
- Image figée par digest, `pull_policy: never`, mise à jour par
  `scripts/platform-image.sh <racine> COUCHDB_IMAGE couchdb:3`.

Mise en service :

```bash
R=/srv/docker
scripts/platform-image.sh "$R" COUCHDB_IMAGE couchdb:3
# Administrateur (obligatoire, CouchDB 3 refuse de démarrer sans) :
printf '[admins]\nadmin = <mot-de-passe-fort>\n' > "$R/couchdb/local.d/10-admin.ini"
chmod 600 "$R/couchdb/local.d/10-admin.ini"
scripts/check-platform.sh "$R"
docker compose --env-file "$R/.env" --project-name odoo-vps-couchdb \
  --file platform/couchdb/compose.yaml up -d --wait
```

CouchDB remplace le mot de passe en clair par son haché au premier démarrage.
Les réglages recommandés par LiveSync (CORS, `require_valid_user`, tailles de
requête) se placent dans un autre fichier de `local.d/`. Exposition : ajouter
un site au Caddyfile, par exemple
`obsidian.exemple.be { reverse_proxy couchdb-app:5984 }`.

**Sauvegarde.** Sans configuration : si CouchDB a des données (ou tourne),
`platform-backup.sh` ajoute `couchdb/data.tar` et `couchdb/local.tar` à
l'ensemble, donc à la copie S3. Copie à chaud : les fichiers de CouchDB ne sont
qu'ajoutés en fin de fichier, une copie interrompue se relit au dernier état
cohérent. **Test de restauration.** `platform-restore-test.sh` démarre l'image
enregistrée dans l'ensemble sur les données restaurées, réseau isolé, avec un
administrateur propre au test (le mot de passe sauvegardé est haché), et exige
`/_up` à 200 et des bases visibles si l'ensemble contient des fichiers de base.
Un CouchDB annoncé ou présent sur la plateforme mais absent de l'ensemble fait
échouer le test. **Monitoring.** Conteneur (en marche, sain) et image présente,
si `COUCHDB_IMAGE` est renseigné.

## Migration WordPress et DNS

La procédure concernera chaque site séparément, sur la MariaDB partagée :

1. Inventorier versions WordPress/PHP/SQL, extensions, préfixe réel des tables,
   taille des données, tâches externes et DNS A/AAAA (et le proxy éventuel).
   Conserver les versions applicatives pendant le déplacement. Réduire le
   TTL suffisamment tôt et attendre l'ancien TTL avant la bascule.
2. Créer la base et l'utilisateur dédiés au site, son secret privé et ses
   fichiers. Faire un premier import pour la répétition ; tester sans changer
   le DNS public, avec un fichier hosts ou `curl --resolve`. Garder les
   services externes et les tâches du clone neutralisés.
3. Préparer un certificat valide pour le domaine final avant la bascule.
   Le fichier hosts et `curl --resolve` ne suffisent pas pour une validation
   ACME publique. Prévoir une copie autorisée du certificat existant ou une
   validation DNS-01 distincte (avec son plugin Caddy si nécessaire), à valider
   lors de la préparation. Aucune dépendance DNS n'est ajoutée au socle ici.
4. Mettre la source en maintenance en bloquant **toutes** les écritures
   (public, administration, API, cron, commandes planifiées, webhooks).
   Produire le dernier dump cohérent et la dernière copie des fichiers ;
   exporter aussi comptes/droits et conserver ce point de retour.
5. Remplacer l'import de répétition par ce **dernier import** dans une base
   propre, synchroniser les derniers fichiers et vérifier les empreintes.
   Conserver le préfixe réel. Si le domaine change, employer une commande qui
   respecte les données sérialisées (par exemple WP-CLI `search-replace` avec
   simulation préalable), jamais une substitution brute du dump. Voir
   [la migration WordPress](https://developer.wordpress.org/advanced-administration/upgrade/migrating/).
6. Vérifier le HTTPS de la cible pour le domaine final : chaîne de confiance,
   certificat, redirection HTTP, absence de contenu mixte. Tester connexion,
   médias, permaliens, formulaires et fonctions métier, sans produire de
   transactions réelles. Comparer comptages SQL et fichiers avec la source.
7. Basculer A/AAAA et le proxy éventuel, contrôler plusieurs résolveurs et le
   trafic HTTPS. Garder la source en maintenance pendant la propagation.
   Réouvrir uniquement la cible après validation et activer ses tâches.
8. En cas d'échec, geler la cible et suivre la procédure de retour avec le
   point cohérent SQL/fichiers retenu, puis rétablir les anciens DNS.
   Garder l'ancien hébergement et sa sauvegarde jusqu'à validation finale et
   à une restauration S3 réussie. Ne supprimer aucune source à la bascule.
