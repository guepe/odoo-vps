# Référence des scripts

🇫🇷 Français · [🇬🇧 English](SCRIPTS.md)

Scripts de la plateforme `/srv/docker` (Odoo + WordPress), dans
[`scripts/`](scripts/) : ce qu'ils font, leurs paramètres, leurs prérequis et
leurs effets. Architecture et procédures : [platform/README.fr.md](platform/README.fr.md) ;
commandes du quotidien : [platform/AIDE-MEMOIRE.fr.md](platform/AIDE-MEMOIRE.fr.md).

Ils partagent [`scripts/lib/platform.sh`](scripts/lib/platform.sh) (lecture du
`.env` sans l'exécuter, validation de la racine, appels Compose par projet).
Les scripts de l'ancienne installation sont dans [`legacy/`](legacy/) :
[legacy/SCRIPTS.fr.md](legacy/SCRIPTS.fr.md).

## Vue d'ensemble

| Script | Rôle |
|---|---|
| [`prepare-platform.sh`](#prepare-platformsh) | Préparer l'arborescence, les secrets et la configuration |
| [`check-platform.sh`](#check-platformsh) | Valider statiquement une arborescence préparée |
| [`platform-networks.sh`](#platform-networkssh) | Créer ou vérifier les réseaux Docker externes |
| [`wordpress.sh`](#wordpresssh) | Gérer les sites WordPress |
| [`platform-backup.sh`](#platform-backupsh) | Sauvegarde complète + copie S3 |
| [`platform-fetch.sh`](#platform-fetchsh) | Récupérer un ensemble depuis S3 |
| [`platform-restore-test.sh`](#platform-restore-testsh) | Tester la restauration dans un environnement jetable |
| [`platform-restore.sh`](#platform-restoresh) | Reconstruire la plateforme sur un serveur vierge (`plan`, `apply`, `start`, `stop`, `verify`) |
| [`platform-monitor.sh`](#platform-monitorsh) | Surveillance et alertes Telegram |
| [`platform-image.sh`](#platform-imagesh) | Mettre à jour une image figée par digest |
| [`platform-migrate-odoo.sh`](#platform-migrate-odoosh) | Déplacer Odoo de l'ancienne installation |
| [`platform-odoo.sh`](#platform-odoosh) | Image Odoo, base, modules |

## Langue

Les scripts lisent la variable d'environnement `ODOO_VPS_LANG`, la même que celle de
l'[interface terminal](tui/README.fr.md#langue) : `fr` (défaut) ou `en`, insensible à
la casse. Absente ou avec une valeur inconnue, les messages sont en français :
l'existant ne change pas. Mécanisme : la fonction `msg` de
[`scripts/lib/i18n.sh`](scripts/lib/i18n.sh) et les catalogues
[`messages.fr.sh`](scripts/lib/messages.fr.sh) et
[`messages.en.sh`](scripts/lib/messages.en.sh).

La migration est progressive. Traduit pour l'instant : `check-platform.sh` et
`platform-fetch.sh` (`list`, `list-images`, `load-image`, récupération d'un
ensemble). Les messages communs de [`scripts/lib/platform.sh`](scripts/lib/platform.sh)
le sont aussi : racine invalide, `.env` absent, `PLATFORM_ROOT` différent, moteur
Docker injoignable, `CADDY_IMAGE` vide, attente de santé, aide de correction
d'image. Tout script qui source `platform.sh` (`platform-backup.sh`,
`platform-migrate-odoo.sh`, `platform-image.sh`, `platform-monitor.sh`,
`platform-restore-test.sh`, `platform-odoo.sh`, `platform-restore.sh`,
`wordpress.sh`) affiche donc **ces** messages en anglais avec `ODOO_VPS_LANG=en`,
mais ses propres messages restent en français : la sortie est **mixte** tant que
ces scripts ne sont pas migrés. L'interface terminal transmet sa langue aux
scripts qu'elle lance.

```bash
ODOO_VPS_LANG=en scripts/check-platform.sh /srv/docker
ODOO_VPS_LANG=en scripts/platform-fetch.sh /srv/docker list
```

## `prepare-platform.sh`

Prépare le socle décrit dans [platform/README.fr.md](platform/README.fr.md), dans une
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
Ne charge jamais le `.env` comme un script shell. Un fichier requis est signalé
« absent ou vide » ou, si un dossier n'est pas traversable pour l'utilisateur
courant (UID différent après une restauration), « illisible (accès refusé à
<dossier> …) ».

Idempotent et en lecture seule. Retourne un code non nul si la préparation
est incomplète ou invalide. Cette validation ne confirme pas la présence des
images, leurs versions, les permissions dans les conteneurs ou la capacité à
restaurer ; ces contrôles sont prévus dans les étapes suivantes.

Langue : `check-platform.sh` affiche ses messages en français (défaut) ou en
anglais, voir [Langue](#langue). Exemple : `ODOO_VPS_LANG=en scripts/check-platform.sh /srv/docker`.
Les messages cités ci-dessus (« absent ou vide », « illisible ») sont les français.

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
[platform/README.fr.md](platform/README.fr.md#sites-wordpress--étape-2).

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
[platform/README.fr.md](platform/README.fr.md#sauvegardes-s3-et-test-de-restauration--étape-3).

```bash
scripts/platform-backup.sh <racine>             # tâche planifiée quotidienne
scripts/platform-backup.sh <racine> --images    # point de retour : images exactes en plus
scripts/platform-backup.sh <racine> --images-only  # images non téléchargeables (ID local) vers S3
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

`--images-only` : envoie dans S3 les images référencées par un ID local
(`sha256:…`, par exemple Odoo et PostgreSQL), qui ne se récupèrent pas par
`docker pull`. Un snapshot restic par image (tag `image:<référence>`, jamais le
tag `platform` : la rotation des ensembles n'y touche pas), sans fichier
temporaire ; sauté si le snapshot existe (une référence est immuable). Aucune
purge automatique. Résultat par image dans `backups/images-status.log`
(`SAUVÉ`, `DÉJÀ PRÉSENT`, `ÉCHEC`), jamais dans `backup-status.log`. Code non
nul si une image n'a pas pu être copiée.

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
scripts/platform-fetch.sh <racine> list-images                 # images à ID local dans S3
scripts/platform-fetch.sh <racine> load-image <sha256:…>       # les recharger dans Docker
```

Destination par défaut : `<racine>/backups/s3-<identifiant>/` ; elle ne doit
pas exister. Fichiers appartenant à l'utilisateur courant. Ne touche à aucune
donnée en service. Code non nul si l'ensemble est introuvable, incomplet ou si
une empreinte diffère.

`load-image` recharge une image sauvegardée par `platform-backup.sh --images-only`
(ID local complet exigé), sans rien faire si elle est déjà présente, puis
**vérifie** que la référence existe : certains moteurs Docker ne conservent pas
l'ID d'une image chargée, ce qui est alors une erreur.

Langue : les messages sont en français (défaut) ou en anglais, voir
[Langue](#langue). Exemple : `ODOO_VPS_LANG=en scripts/platform-fetch.sh /srv/docker list`.
Le message `S3 non configuré` (anglais : `S3 not configured: <chemin> missing`)
vient de ce script.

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

## `platform-restore.sh`

Reconstruit la plateforme sur un serveur **vierge** à partir d'un ensemble de
sauvegarde, sans Komodo ni accès au serveur d'origine. Cinq phases
(`plan`, `apply`, `start`, `stop`, `verify`), et des composants restaurés un par un :
`socle` (secrets, `.env`, Caddy), `couchdb`, `odoo` (base PostgreSQL, filestore,
addons), puis `wordpress:<site>` (base et utilisateur du site dans la MariaDB commune, fichiers).

```bash
scripts/platform-restore.sh <racine> plan  latest|<identifiant>|<chemin> [--only socle,couchdb,odoo,wordpress:<site>]
scripts/platform-restore.sh <racine> apply <identifiant> --only socle,couchdb,odoo,wordpress:<site> --confirm=<identifiant> [--pull-images]
scripts/platform-restore.sh <racine> start <identifiant> --only odoo,couchdb,wordpress:<site> --confirm=<identifiant>
scripts/platform-restore.sh <racine> stop  <identifiant> --only odoo,couchdb,wordpress:<site>[,caddy] --confirm=<identifiant>
scripts/platform-restore.sh <racine> verify <identifiant> --only odoo,couchdb,wordpress:<site>[,caddy]
```

`plan` est en **lecture seule** : il vérifie les empreintes, la complétude d'après
le manifeste, l'état **de chaque composant** (vierge : ni données, ni secret hors
`secrets/backup`, ni conteneur `odoo-vps-*`), les images nécessaires (présente,
chargeable depuis l'ensemble, récupérable depuis S3 pour les IDs locaux,
téléchargeable par digest, ou bloquante, y compris l'image propre à un site
quand son `site.env` en fixe une) et l'espace disque (2 fois la taille de
l'ensemble, estimation ; les images à télécharger ou charger ne sont pas
comptées, le plan le signale), puis affiche ce que `apply` ferait, avec la commande à
lancer (même argument que celui donné au plan, `--pull-images` si une image est
à télécharger). Code 0 si c'est possible, 1 sinon.

`apply` restaure les **fichiers** et charge les images, **sans démarrer ni arrêter
aucun service** (pour `odoo`, voir plus bas : un PostgreSQL jetable, sans réseau,
importe les bases puis est supprimé : rien ne reste en marche). Il exige `--only` et `--confirm=<identifiant de l'ensemble>`,
refuse tout composant non vierge avant d'écrire, et n'écrase jamais l'existant :
`secrets/backup` fourni par l'opérateur est conservé, l'ancien `.env` est gardé
sous `.env.avant-restauration`, l'ancien Caddyfile sous
`Caddyfile.avant-restauration`. Les archives sont extraites en conteneur root
(propriétaires et modes d'origine rétablis) dans `backups/.restore-<id>-<pid>/`
puis déplacées par renommage. `socle` doit être restauré avant les autres
composants. Un composant déjà restauré depuis cet ensemble est ignoré (témoin
`backups/.restored`). Aucun téléchargement sans `--pull-images`, et seulement des
références `@sha256`. Résultat par composant dans `backups/restore-runs.log`.
Ne pas lancer en root.

**Composant `odoo`.** Il exige le socle restauré (le mot de passe PostgreSQL vient
de `secrets/odoo/`) et une cible vierge : ni données PostgreSQL, ni contenu dans
`odoo/filestore` et `odoo/addons`, ni conteneur `odoo-vps-odoo-*`. `apply` extrait
filestore et addons dans le dossier de travail, lance un PostgreSQL jetable
(`docker run`, **sans réseau**, avec l'image, l'utilisateur et le secret de
l'ensemble) sur un dossier de données de ce même dossier de travail, y importe les
rôles (l'erreur « le rôle de `POSTGRES_USER` existe déjà » est la seule tolérée)
puis chaque base, et les contrôle : au moins un module installé par base, chaque
fichier joint référencé présent dans le filestore. Ensuite seulement le conteneur
est supprimé et `postgres`, `filestore` et `addons` sont déplacés dans `odoo/` par
renommage. En cas d'échec, `odoo/` reste vierge et le conteneur jetable est
supprimé : on peut relancer. Odoo lui-même n'est jamais démarré.

**Composant `wordpress:<site>`.** Il exige le socle restauré (mots de passe MariaDB et
de chaque site dans `secrets/`). La MariaDB de la plateforme est **commune** à tous
les sites et la sauvegarde n'en contient pas le dossier de données (seulement `db.sql`,
`grants.sql`, `html.tar` et `site.env` par site) : `apply` lance donc **une** MariaDB
jetable (`docker run`, **sans réseau**, image et mot de passe root de l'ensemble) sur
un dossier de travail, et y restaure **tous les sites choisis en une seule exécution**.
Pour chaque site : `CREATE DATABASE` en utf8mb4, `grants.sql` (l'utilisateur et les
droits exacts de la production), puis import de `db.sql` **avec cet utilisateur**, ce
qui prouve que ses droits suffisent ; contrôles : au moins une table et l'option
`siteurl` dans `<préfixe>options`. L'attente du démarrage se fait par une connexion
TCP, que le serveur temporaire de l'initialisation n'accepte pas. Ensuite seulement le
conteneur est supprimé, puis `mariadb/data`, le `html` de chaque site et enfin son
`site.env` (témoin « site présent ») sont posés par renommage. Le plan refuse une
MariaDB déjà initialisée (pour ajouter un site à une plateforme en marche : `wordpress.sh
import`) et avertit si seule une partie des sites de l'ensemble est choisie. En cas
d'échec, rien n'est posé. WordPress lui-même n'est jamais démarré.

**Phase `start`.** Démarre les composants déjà restaurés depuis l'ensemble (témoin
`backups/.restored`), sans rien télécharger ni lire de l'ensemble que son identifiant :
réseaux (`platform-networks.sh`), MariaDB (si un site est demandé et qu'elle ne tourne
pas), sites WordPress, Odoo, CouchDB, puis Caddy **seulement** avec `--only caddy`.
Chaque projet est lancé par `up -d --wait` (contrôles de santé Compose). Elle exige
`--only` et `--confirm`, refuse un composant inconnu, non restauré depuis cet ensemble
ou déjà en marche, et ne démarre jamais `platform-monitor.sh` ni le cron. Pour Caddy,
elle affiche d'abord les domaines du `Caddyfile` et de `sites/*.caddy` et exige un
choix : `--local-tls` (autorité interne de Caddy, **aucune demande ACME** : écrit
`caddy/Caddyfile.local-tls`, copie du Caddyfile restauré avec `local_certs`, que
Compose monte à sa place via `CADDYFILE`) ou `--certificats-reels` (vrais certificats).
Sans l'un des deux, ou avec les deux, elle refuse ; ces options ne concernent que `caddy`. Journal : une ligne `start:<projet>` par
projet (`mariadb`, `wp-<site>`, `odoo`, `couchdb`, `caddy`) dans
`backups/restore-runs.log`. Aucun contrôle HTTP : c'est la phase `verify`.

**Phase `stop`.** Arrête les composants restaurés depuis l'ensemble (même témoin
`backups/.restored` que `start`), dans l'ordre inverse du démarrage : Caddy, CouchDB, Odoo,
sites WordPress, puis MariaDB si des sites ont été arrêtés et qu'aucun autre ne tourne
(MariaDB ne se nomme pas). `docker compose down` par projet, **sans** supprimer ni
volumes, ni images, ni fichiers : les données restent. Elle exige `--only` et `--confirm`,
refuse un composant inconnu ou non restauré depuis cet ensemble (sur un serveur réel, sans
témoin, elle refuse donc tout), et signale sans erreur un composant déjà arrêté
(idempotente). Journal : une ligne `stop:<projet>` par arrêt dans `backups/restore-runs.log`.
Le fichier `caddy/Caddyfile.local-tls` éventuel est conservé.

**Phase `verify`.** Contrôle les composants démarrés, sans rien modifier (seule écriture :
une ligne `verify:<composant>` dans `backups/restore-runs.log`) ni exiger `--confirm`.
Pour chaque composant choisi (`odoo`, `couchdb`, `wordpress:<site>`, avec `--only`) :
ses conteneurs tournent et ne sont ni `unhealthy` ni en redémarrage, puis une requête
HTTP passe par une sonde (`wget` de l'image Caddy, sans téléchargement) sur le réseau
`odoo-vps-proxy`, **sans Caddy ni DNS** : Odoo `/web/health` et `/web/login` à 200,
WordPress `wp-login.php` à 200 (domaine du site en `Host`, `X-Forwarded-Proto: https`),
CouchDB `/_up` à 200 ou 401 (401 : administrateur de la production restauré, accès
anonyme refusé). Jusqu'à 15 essais espacés de 2 s par requête ; sautée si les
conteneurs ne tournent pas. Tous les composants sont contrôlés, code de sortie 1 au
moindre échec. Avec `--only caddy` : Caddy tourne, puis chaque adresse du `Caddyfile` et de
`sites/*.caddy` est appelée par la même sonde, connectée à l'adresse du conteneur Caddy
(nom de site conservé), en HTTP pour `http://site` et `:80` (sans nom : sur l'adresse de
Caddy), en HTTPS pour un nom seul ; chemin selon le service derrière (`/web/login`
Odoo, `/wp-login.php` WordPress, `/_up` CouchDB, `/` sinon : toute réponse sans erreur).
Limites : les identifiants CouchDB restaurés sont hachés, la synchronisation Obsidian
reste à essayer à la main ; la sonde ne contrôle pas le certificat et contourne le DNS.

## `platform-monitor.sh`

Surveille la plateforme et alerte par Telegram au changement d'état. Détail
des contrôles : [platform/README.fr.md](platform/README.fr.md#monitoring--étape-3).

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
[platform/README.fr.md](platform/README.fr.md#mettre-à-jour-une-image--étape-3).

```bash
scripts/platform-image.sh <racine> <VARIABLE> <image:tag>
scripts/platform-image.sh <racine> WORDPRESS_IMAGE <image:tag> --site <site>
```

Télécharge le tag explicite, écrit son digest (`dépôt@sha256:...`) dans le
`.env` commun ou le `site.env` du site, consigne l'ancienne valeur dans
`backups/image-changes.log`, puis affiche la commande de redémarrage à lancer
après une sauvegarde. Variables : `CADDY_IMAGE`, `MARIADB_IMAGE`, `COUCHDB_IMAGE`,
`WORDPRESS_IMAGE`, `WORDPRESS_CLI_IMAGE`, `RESTIC_IMAGE` ; `ODOO_IMAGE` et
`POSTGRES_IMAGE` refusées. Idempotent : sans effet si le digest est déjà
celui configuré. Ne redémarre aucun service.

## `platform-migrate-odoo.sh`

Déplace Odoo de l'installation historique vers la plateforme, sans mise à
niveau, en quatre phases lancées explicitement. Procédure et résultats de la
répétition : [platform/README.fr.md](platform/README.fr.md#déplacement-odoo-sans-mise-à-niveau--étape-4).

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
[platform/README.fr.md](platform/README.fr.md#construire-limage-odoo-et-gérer-les-modules--étape-4).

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

## Interface terminal (`tui/`)

Ce n'est pas un script de la plateforme : [`tui/`](tui/README.fr.md) est une
interface terminal qui ne restaure ni ne démarre rien et lance des scripts existants,
sans shell et sans jamais les modifier (seule écriture : la ligne de `verify` dans
`backups/restore-runs.log`) :

| Écran | Commande lancée |
|---|---|
| Vérifier la configuration | `check-platform.sh <racine>` |
| Lister les sauvegardes / les images S3 | `platform-fetch.sh <racine> list` ou `list-images` |
| Plan de restauration | `platform-restore.sh <racinePlan> plan <ensemble> [--only <composant>]` |
| Services démarrés | `platform-restore.sh <racine> verify <ensemble> --only <composants>` |
| Journaux des tests et de reprise | lecture de `backups/restore-tests.log` et `restore-runs.log` |

Registre d'actions fermé : `apply`, `start`, `stop`, `load-image`, `--confirm` et `--pull-images`
sont refusés par un garde-fou testé. Le code de retour du script est la seule
source de vérité du verdict. Détails, profils et dépannage : [tui/README.fr.md](tui/README.fr.md).

---
