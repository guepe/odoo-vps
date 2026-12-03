# odoo-vps : ancienne installation (legacy)

🇫🇷 Français · [🇬🇧 English](README.md)

> Ce dossier regroupe l'ancienne installation Odoo seul (Compose à la racine
> du dépôt, scripts dans `legacy/scripts/`). Pour la plateforme actuelle
> `/srv/docker`, voir le [README racine](../README.fr.md). Les commandes
> ci-dessous se lancent depuis la racine du dépôt.

Plateforme d'hébergement pour une instance Odoo Community personnelle sur VPS,
via Docker Compose — reproductible, versionnée, proche de l'expérience Odoo.sh.

**Évolution vers `/srv/docker` (socle local, étape 1)** : voir
[platform/README.fr.md](../platform/README.fr.md) pour l'architecture Odoo + WordPress,
les secrets séparés, les projets/réseaux explicites et les procédures de
migration, sauvegarde et rollback. Dimensionnement cible : **8 Go minimum,
16 Go souhaitables**. Les instructions ci-dessous décrivent l'installation
Odoo historique ; la cible n'est pas encore déployée.

> **Attention : sur un serveur migré vers `/srv/docker`, le `compose.yaml` de
> la racine de ce dépôt (et celui de `~/apps/odoo-vps`) appartient à
> l'ancienne installation.** Ne jamais y lancer `docker compose pull`,
> `up` ou `down`, ni le confier à un outil (Komodo : Stack, Auto Update) : il
> utilise des tags flottants (`postgres:16`, `caddy:2`) et d'anciens noms de
> conteneurs, sans rapport avec les images figées de la plateforme. Utiliser
> les scripts `scripts/platform-*.sh` (voir
> [platform/AIDE-MEMOIRE.fr.md](../platform/AIDE-MEMOIRE.fr.md)).
Commandes du quotidien de la plateforme :
[platform/AIDE-MEMOIRE.fr.md](../platform/AIDE-MEMOIRE.fr.md).

Le détail du projet (objectif, architecture, roadmap) est décrit dans
[Instructions-Projet-Odoo-VPS.fr.md](Instructions-Projet-Odoo-VPS.fr.md).

**Installer sur un nouveau serveur** (VPS de production ou machine de test
sans DNS) : voir [INSTALL.fr.md](INSTALL.fr.md).

**Référence de tous les scripts** (rôle, paramètres, variables, étapes,
idempotence) : voir [SCRIPTS.fr.md](SCRIPTS.fr.md).

## Architecture

```text
Internet
    │
    ▼
Cloudflare (optionnel)
    │
    ▼
Caddy (HTTPS automatique)
    │
    ▼
Docker Compose
├── Odoo
├── PostgreSQL
└── Backup
```

## Arborescence

```text
.
├── compose.yaml
├── Dockerfile            # image odoo + dépendances Python des addons
├── addons-requirements.txt
├── .env.example
├── config/
│   └── odoo.conf.example
├── caddy/
│   ├── Caddyfile
│   ├── data/            # hors Git (certificats, état ACME)
│   └── config/          # hors Git (cache runtime Caddy)
├── addons/
│   ├── comics-collections/      # hors Git, clone séparé (voir "Addons personnalisés")
│   └── comics-collections-pro/  # hors Git, clone séparé
├── backups/             # hors Git
├── filestore/           # hors Git
├── postgres/            # hors Git
└── legacy/scripts/
```

## Addons personnalisés

Le service `odoo` construit sa propre image (`Dockerfile`) au lieu d'utiliser
l'image officielle telle quelle, pour pouvoir installer les dépendances
Python requises par les addons personnalisés (`addons-requirements.txt`).
`docker compose up --build` (déjà dans `legacy/scripts/deploy.sh`) reconstruit
l'image automatiquement si besoin — rapide grâce au cache Docker quand rien
n'a changé.

Si l'installation échoue avec `Cannot uninstall <paquet>, RECORD file not
found. Hint: The package was installed by debian.`, une dépendance exige une
version plus récente d'un paquet Python fourni par Debian dans l'image
officielle. Ajouter ce paquet à la liste `--ignore-installed` du `Dockerfile`
(actuellement `typing_extensions` et `idna`, requis par `openai`/`anthropic`) :
il est alors installé dans `/usr/local`, prioritaire, sans toucher au paquet
Debian.

Chaque dépôt d'addons est cloné séparément dans `addons/<nom>/` (hors Git de
`odoo-vps`, chacun avec sa propre deploy key en lecture seule). Ce sont des
dépôts Git indépendants, pas des sous-modules : chacun peut avoir son propre
déploiement automatique, sans coupler leur historique à celui de `odoo-vps`.

`addons_path = /mnt/extra-addons,/mnt/extra-addons/*` (`config/odoo.conf`) :
Odoo 19 accepte les jokers, donc **tout dépôt cloné dans `addons/` est pris
en compte automatiquement**, sans modifier la configuration. Un dossier vide
ou sans module est ignoré avec un simple avertissement dans les logs, ce qui
vaut aussi pour `/mnt/extra-addons` lui-même (il ne contient que des dépôts).
Ajouter un dépôt : le cloner dans `addons/<nom>/`, puis `docker compose
restart odoo`. Un même module ne doit exister que dans un seul dépôt : en cas
de doublon, Odoo prend le premier trouvé (ordre alphabétique des dossiers).

`deploy.sh` migre automatiquement un `config/odoo.conf` plus ancien, qui ne
listait que `comics-collections`, vers ce joker (puis redémarre `odoo`).

### Comics-collections

Dépôt : [`guepe/Comics-collections`](https://github.com/guepe/Comics-collections)
(privé, branche `19.0`). Modules gratuits (LGPL-3) : `comics_collections`,
`comic_datasource`. (`comic_shop` est passé dans le dépôt pro ci-dessous ;
`comic_bdgest` a été retiré, non installé.)

Sur le VPS : cloné dans `addons/comics-collections/` via une deploy key
dédiée (lecture seule, alias SSH `github.com-comics-collections`).

Déploiement automatique : chaque push sur `19.0` déclenche
`.github/workflows/deploy.yml` **dans le dépôt Comics-collections** (pas dans
celui-ci), qui se connecte en SSH au VPS et lance :

```bash
cd addons/comics-collections && git pull
cd ~/apps/odoo-vps && legacy/scripts/update-modules.sh
```

### Comics-collections-pro

Dépôt : [`guepe/Comics-collections-pro`](https://github.com/guepe/Comics-collections-pro)
(privé, branche `19.0`). Modules payants (OPL-1), qui dépendent des modules
gratuits ci-dessus :

| Module | Rôle |
|---|---|
| `comic_shop` | Shop en ligne, caisse, bibliothèque client sur le portail |
| `comic_ai` | IA (Claude / OpenAI) : synopsis, traductions, biographies |
| `comic_ai_shop` | IA sur le portail et le shop (s'installe tout seul avec `comic_shop` + `comic_ai`) |

Les dépendances Python de `comic_ai` (`openai`, `anthropic`) sont déjà dans
`addons-requirements.txt`.

Sur le VPS : cloné dans `addons/comics-collections-pro/` via une deploy key
dédiée (lecture seule, alias SSH `github.com-comics-collections-pro`), voir
[INSTALL.fr.md](INSTALL.fr.md#2-créer-les-deploy-keys-github).

Pas encore de déploiement automatique : le dépôt n'a pas de workflow
`deploy.yml`. Voir INSTALL.fr.md, étape 7, pour le mettre en place sur le modèle
de Comics-collections.

**Migration du VPS existant** (où `comic_shop` vient encore de
`addons/comics-collections`) : `comic_shop` a quitté le dépôt
Comics-collections. Dès que ce dépôt est mis à jour sur le VPS (`git pull`
manuel ou push sur `19.0`), Odoo ne trouve plus le code de `comic_shop` alors
que le module est installé. Le dépôt pro doit donc être cloné **avant** ou en
même temps :

```bash
cd ~/apps/odoo-vps
git pull && legacy/scripts/deploy.sh          # addons_path -> /mnt/extra-addons/*
# deploy key comics-collections-pro : voir INSTALL.fr.md, étape 2
git clone -b 19.0 git@github.com-comics-collections-pro:guepe/Comics-collections-pro.git addons/comics-collections-pro
git -C addons/comics-collections pull  # retire l'ancienne copie de comic_shop
legacy/scripts/update-modules.sh              # recharge comic_shop depuis le dépôt pro
```

### Mettre à jour des modules (`legacy/scripts/update-modules.sh`)

`compose.yaml` contient un service ponctuel `odoo-update` (profil `update`,
jamais lancé par `docker compose up`) qui exécute
`odoo -d odoo -u <modules> --stop-after-init --http-port=8070`. Il hérite du
service `odoo` (même image, mêmes volumes, connexion Postgres via
l'entrypoint) : aucun identifiant à passer sur la ligne de commande.

```bash
legacy/scripts/update-modules.sh                 # comics_collections,comic_datasource,comic_shop
legacy/scripts/update-modules.sh mon_module      # autre(s) module(s), séparés par des virgules
legacy/scripts/update-modules.sh all             # tous les modules installés
```

Le script arrête le service `odoo` (`docker compose stop odoo`), lance
`docker compose --profile update run --rm odoo-update`, puis redémarre `odoo`
(`docker compose start odoo`) — y compris si la mise à jour échoue. Arrêter
`odoo` est nécessaire : si son worker cron exécute une tâche planifiée pendant
la mise à jour, la ligne `ir_cron` est verrouillée et Odoo 19 refuse de la
réécrire (`UserError: This cron task is currently being executed and may not
be modified`), ce qui fait échouer le `-u`. Le site est donc indisponible
pendant la durée de la mise à jour. Valeurs par défaut surchargeables dans `.env` :
`ODOO_DB` et `ODOO_UPDATE_MODULES`.

`compose.override.yaml` (local) : les volumes ajoutés au service `odoo` ne
sont pas hérités par `odoo-update` — les y répéter.

L'ancienne commande (`docker compose run --rm odoo odoo -d odoo -u ...
--stop-after-init` puis `docker compose restart odoo`) reste valable.

Sécurité : même principe que le déploiement de `odoo-vps` lui-même — clé SSH
dédiée à ce seul usage, restreinte côté VPS via `command=` dans
`authorized_keys` (secrets `VPS_HOST`/`VPS_USER`/`VPS_SSH_KEY` du dépôt
Comics-collections, distincts de ceux de `odoo-vps`).

Piège rencontré et corrigé : `docker compose exec` sur le conteneur déjà
lancé contourne l'entrypoint de l'image Odoo (qui traduit les variables
d'environnement `HOST`/`USER`/`PASSWORD` en connexion Postgres) — la
commande de mise à jour doit utiliser `docker compose run --rm`, comme
`legacy/scripts/init-db.sh` et `legacy/scripts/update-modules.sh`, pas `exec`.

## Démarrage (local / test)

```bash
legacy/scripts/deploy.sh
```

Une seule commande : génère `.env` et `config/odoo.conf` avec des secrets
aléatoires s'ils n'existent pas encore, prépare les permissions de
`filestore/`, démarre Docker Compose, puis initialise la base au tout premier
lancement (voir "Initialisation de la base" ci-dessous). Idempotent —
relançable après un `git pull` sans rien casser (voir `legacy/scripts/deploy.sh`).

Odoo est accessible :
- via Caddy (flux normal) : `http://localhost` (port 80)
- en direct, pour debug (bypass Caddy) : `http://127.0.0.1:8069`

En local (pas de nom de domaine), `caddy/Caddyfile` doit rester en `:80` :
`https://localhost` échouera puisqu'aucun certificat n'est possible sans
domaine réel. Sur le VPS, `caddy/Caddyfile` pointe sur `odoo.example.com` —
Caddy y obtient et renouvelle automatiquement un certificat Let's Encrypt, et
redirige `http://` vers `https://` automatiquement.

`config/odoo.conf` (généré par `deploy.sh`, gitignored) contient un
`admin_passwd` (mot de passe maître, protège `/web/database/manager`) généré
aléatoirement.

## Initialisation de la base

Faite automatiquement par `legacy/scripts/deploy.sh` au tout premier lancement (peut
aussi être lancée seule : `legacy/scripts/init-db.sh`). Crée et installe la base
unique `odoo` (module `base`, sans données de démo), puis affiche un mot de
passe admin **temporaire** — à changer immédiatement après la première
connexion (`Réglages > Mon profil > Changer le mot de passe`).

Avec `list_db = False` et `dbfilter = ^odoo$` dans `config/odoo.conf`, une
fois cette base créée, Odoo s'y connecte automatiquement : plus de sélecteur
ni de gestionnaire de bases visibles (`/web/database/selector` et
`/web/database/manager` restent chargeables mais inertes — `Access Denied`
sur la liste des bases). Ouvrir l'URL va directement à l'écran de connexion.

Limite actuelle : une seule base fixe (`dbfilter = ^odoo$`). Plusieurs bases
Odoo (Phase 4) demanderont de revoir `dbfilter`/`list_db` et probablement ce
script.

### Piège connu : permissions de `filestore/`

`filestore/`, `postgres/` et `backups/` sont hors Git (voir `.gitignore`), donc
sur un nouveau clone (VPS ou ailleurs), ces dossiers n'existent pas encore.
`deploy.sh` s'en occupe (crée `filestore/` et le rend inscriptible avant de
démarrer), mais si Docker l'a déjà créé lui-même en `root:root` (ex. `docker
compose up` lancé manuellement avant `deploy.sh`), le conteneur Odoo
(`uid=100 gid=101`) ne peut pas y écrire ses sessions → erreur HTTP 500, et
`deploy.sh` ne peut pas non plus corriger un dossier `root:root` sans `sudo`.
Dans ce cas, une seule fois, manuellement :

```bash
sudo chown -R 100:101 filestore
docker compose restart odoo
```

`postgres/` n'a pas ce problème : l'image officielle corrige elle-même les
permissions de son volume au démarrage.

## Sauvegardes

```bash
legacy/scripts/backup.sh
```

Dump PostgreSQL (`pg_dumpall`, compressé) + archive du filestore, dans
`backups/<horodatage>/`. Purge automatiquement les sauvegardes de plus de
`BACKUP_RETENTION_DAYS` jours (7 par défaut). Nécessite que le service
`postgres` soit démarré. Prévu pour être appelé par une tâche cron sur le VPS
une fois celui-ci en place.

### Copie distante chiffrée (S3, restic)

Si `RESTIC_REPOSITORY` est renseigné dans `.env`, `backup.sh` envoie en plus
le dump et le filestore vers un stockage S3 avec
[restic](https://restic.net), via le service ponctuel `backup-s3` de
`compose.yaml` (profil `backup`, image `restic/restic`, rien à installer sur
le VPS). Sans cette variable, le comportement reste celui d'avant :
sauvegarde locale uniquement.

- **Chiffrement côté client** : le fournisseur S3 ne voit que des données
  chiffrées. La clé est `RESTIC_PASSWORD`. **Si elle est perdue, les
  sauvegardes sont irrécupérables** : en garder une copie hors du VPS.
- **Déduplication** : seuls les blocs modifiés sont envoyés. Le dump est
  envoyé décompressé exprès (un fichier gzip change entièrement chaque jour).
- **Rotation** : 7 quotidiennes, 4 hebdomadaires, 12 mensuelles par défaut
  (`BACKUP_S3_KEEP_DAILY`, `_WEEKLY`, `_MONTHLY`).
- **Vérification** : `restic check` à chaque passage.
- Le dépôt est initialisé automatiquement au premier passage. Le **bucket**,
  lui, doit être créé avant dans la console du fournisseur (sinon restic
  réessaie pendant de longues minutes avant d'abandonner).
- Snapshots enregistrés sous le nom d'hôte fixe `odoo-vps` : après une
  migration vers un autre serveur, la chaîne de sauvegardes continue.
- Code de sortie non nul si une étape échoue, locale ou distante.

Mise en place : créer un bucket et une clé d'accès chez le fournisseur,
renseigner `RESTIC_REPOSITORY`, `AWS_DEFAULT_REGION`, `RESTIC_PASSWORD` (ex.
`openssl rand -base64 32`), `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` dans
`.env` (voir `.env.example`), puis lancer `legacy/scripts/backup.sh`.

Compatible avec tout stockage S3. Le fournisseur se choisit uniquement par
l'endpoint et la région, sans changer de code :

| Fournisseur | `RESTIC_REPOSITORY` | `AWS_DEFAULT_REGION` | Clés d'accès |
|---|---|---|---|
| OVHcloud | `s3:https://s3.<région>.io.cloud.ovh.net/<bucket>/odoo-vps` | `gra`, `sbg`, `rbx`, `de`… | Public Cloud → Object Storage → Utilisateurs S3 |
| Scaleway | `s3:https://s3.<région>.scw.cloud/<bucket>/odoo-vps` | `fr-par`, `nl-ams`, `pl-waw` | IAM → Clés API |
| AWS S3 | `s3:https://s3.<région>.amazonaws.com/<bucket>/odoo-vps` | `eu-west-3` (Paris), `eu-central-1`… | IAM → utilisateur dédié |
| Hetzner | `s3:https://<région>.your-objectstorage.com/<bucket>/odoo-vps` | `fsn1`, `nbg1`, `hel1` | Console → Object Storage → S3 credentials |

La région doit correspondre à celle de l'endpoint. Sinon, le fournisseur
refuse la signature des requêtes, avec une erreur du type `region 'us-east-1'
is wrong`. Pour la clé d'accès, se limiter à ce bucket quand le fournisseur le
permet. Le dépôt peut changer de fournisseur : créer un nouveau dépôt ailleurs
(un nouveau `RESTIC_REPOSITORY`) et garder l'ancien le temps que la rotation
le rende inutile. (`restic copy` permet aussi de recopier l'historique.)

Commandes utiles :

```bash
docker compose --profile backup run --rm backup-s3 snapshots   # lister
docker compose --profile backup run --rm backup-s3 stats       # volume
legacy/scripts/fetch-s3-backup.sh                                     # récupérer la dernière
```

`fetch-s3-backup.sh` reconstruit `backups/<horodatage>-s3/` au même format
qu'une sauvegarde locale (`db.sql.gz` + `filestore.tar.gz`), sans toucher à
la base ni au filestore en service. On restaure ensuite avec la procédure
d'[INSTALL.fr.md](INSTALL.fr.md#migrer-les-données-dun-ancien-serveur). Pour un
snapshot précis : `legacy/scripts/fetch-s3-backup.sh <id_db> <id_filestore>`.

Limite : sur macOS (Docker Desktop), restic peut échouer à lire le filestore
monté (`input/output error`), un problème propre au partage de fichiers de
Docker Desktop. Sans effet sur le VPS Linux.

Limite actuelle : `pg_dumpall` sauvegarde tout le cluster PostgreSQL en un
bloc. Quand plusieurs bases Odoo coexisteront (Phase 4), ce script devra
probablement évoluer vers un dump par base.

## Monitoring

```bash
legacy/scripts/monitor.sh
```

Vérifie disque (partition racine), RAM, charge CPU, état des conteneurs
Docker Compose et **réponse HTTP d'Odoo** :

- **en direct** (`http://127.0.0.1:8069/web/health?db_server_status=1`,
  toujours actif) : code 200 seulement si Odoo répond **et** atteint
  PostgreSQL. Détecte un Odoo bloqué ou en erreur alors que son conteneur
  est « running » ;
- **via Caddy** (`MONITOR_PUBLIC_URL`, ex. `https://odoo.example.com`,
  optionnel) : toute la chaîne DNS → Caddy → HTTPS → Odoo, y compris un
  certificat expiré ou invalide.

Envoie une alerte Telegram **uniquement au changement d'état**
(apparition d'un problème, puis résolution) — pas à chaque exécution, pour
éviter le spam. Linux/VPS uniquement (utilise `df --output`, `/proc/loadavg`).

Tourne via cron toutes les 5 minutes sur le VPS :

```
*/5 * * * * /home/odoo/apps/odoo-vps/legacy/scripts/monitor.sh >> /home/odoo/.odoo-vps-monitor.log 2>&1
```

Variables (`.env`) : `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID` (voir
ci-dessous). Optionnelles : `MONITOR_DISK_THRESHOLD` (défaut 85%),
`MONITOR_RAM_THRESHOLD` (défaut 90%), `MONITOR_LOAD_FACTOR` (défaut 1.0 : alerte
si la charge à 1 min dépasse cœurs × facteur), `MONITOR_PUBLIC_URL` (vide par défaut),
`MONITOR_HTTP_TIMEOUT` (défaut 10 s).

Pendant `legacy/scripts/update-modules.sh`, Odoo est arrêté volontairement : une
alerte, puis sa résolution, sont donc normales si le cron tombe pendant la
mise à jour.

Piège rencontré et corrigé : `awk` (gawk, sur Ubuntu) refuse `load` comme nom
de variable (`-v load=...`), c'est un mot réservé — utiliser un autre nom
(`l`, `c`).

Limite volontaire : ceci surveille le VPS **depuis lui-même** — si le VPS est
complètement injoignable (réseau coupé, VPS arrêté), ce script ne peut pas
le détecter ni alerter. C'est le rôle d'un service de monitoring externe :
créer un compte gratuit sur [UptimeRobot](https://uptimerobot.com) (ou
équivalent), ajouter un monitor HTTP(S) sur `https://odoo.example.com`, et
configurer les Alert Contacts Telegram + Email dans leur interface — aucune
configuration côté VPS nécessaire. Pas encore fait à ce jour, à faire à part.

### Obtenir le bot Telegram et le chat ID

Utiliser un bot dédié à ce projet.

1. **Créer le bot** : dans Telegram, ouvrir
   [@BotFather](https://t.me/BotFather), envoyer `/newbot`, puis choisir un
   nom et un identifiant (qui doit finir par `bot`). BotFather répond avec le
   **token** (`123456789:AA...`) : c'est `TELEGRAM_BOT_TOKEN`. Guide officiel :
   [Obtain your bot token](https://core.telegram.org/bots/tutorial#obtain-your-bot-token).
2. **Démarrer la conversation** : ouvrir le bot (lien `t.me/<identifiant>`
   donné par BotFather) et lui envoyer un message quelconque. Sans ça, il n'a
   pas le droit de t'écrire.
3. **Récupérer le chat ID** : ouvrir dans un navigateur
   `https://api.telegram.org/bot<TOKEN>/getUpdates` (remplacer `<TOKEN>`). Le
   nombre affiché dans `"chat":{"id":...}` est `TELEGRAM_CHAT_ID`. Si la
   réponse est vide (`"result":[]`), renvoyer un message au bot et
   recharger la page. Pour un **groupe**, ajouter le bot au groupe, y écrire
   un message : l'ID commence alors par `-`.
4. **Tester** :

   ```bash
   curl -s "https://api.telegram.org/bot<TOKEN>/sendMessage" \
     --data-urlencode "chat_id=<CHAT_ID>" --data-urlencode "text=test odoo-vps"
   ```

Le token donne le contrôle du bot : il reste uniquement dans `.env`, jamais
dans le dépôt. S'il fuit, BotFather permet de le régénérer (`/revoke`).

## Provisioning du VPS (Phase 1)

```bash
ssh root@<ip> 'bash -s' -- <nom_utilisateur> < legacy/scripts/bootstrap.sh
```

A exécuter une seule fois, en root, sur un VPS Ubuntu 24.04 neuf. Met à jour
le système, crée un utilisateur d'administration (sudo + groupe docker, clé
SSH copiée depuis `root`), installe Docker + Docker Compose, configure UFW
(SSH, 80, 443 uniquement) et active Fail2ban sur SSH. Idempotent : peut être
relancé sans effet de bord.

Validé sur le VPS réel (Hetzner, Ubuntu 24.04).

Volontairement séparé du déploiement (voir ci-dessous) : ce script tourne en
`root` sur un VPS où rien n'est encore cloné, l'autre tourne en tant
qu'utilisateur applicatif dans le dépôt.

## Déploiement sur le VPS

Le dépôt est privé sur GitHub (`guepe/odoo-vps`). Le VPS y accède en lecture
via une deploy key dédiée (générée sur le VPS, clé privée jamais sortie du
serveur), sous l'alias SSH `github.com-odoo-vps` dans `~/.ssh/config`.

```bash
# sur le VPS, première fois seulement
git clone git@github.com-odoo-vps:guepe/odoo-vps.git ~/apps/odoo-vps
cd ~/apps/odoo-vps
legacy/scripts/deploy.sh   # génère les secrets, démarre la stack, initialise la base
```

## Déploiement automatique (CI/CD)

Chaque push sur `main` déclenchait [deploy.yml.disabled](deploy.yml.disabled)
(workflow **désactivé**, rangé ici ; pour le réactiver, le copier en
`.github/workflows/deploy.yml`) :
GitHub Actions se connecte en SSH au VPS et lance `git pull && legacy/scripts/deploy.sh`.

Sécurité : la clé SSH utilisée par l'Action est dédiée et restreinte côté VPS.
Dans `~/.ssh/authorized_keys` de l'utilisateur `odoo`, l'option `command=`
force l'exécution de `git pull && legacy/scripts/deploy.sh` **quelle que soit la
commande demandée par le client** (`no-pty`, `no-port-forwarding`,
`no-X11-forwarding`, `no-agent-forwarding` en plus) : même si le secret GitHub
`VPS_SSH_KEY` fuitait, il ne donnerait accès à rien d'autre qu'à relancer ce
déploiement précis — pas de shell libre sur le VPS.

Secrets du dépôt GitHub (`guepe/odoo-vps`) : `VPS_HOST`, `VPS_USER`,
`VPS_SSH_KEY`. La clé privée n'existe que dans ces secrets et dans
`authorized_keys` sur le VPS — jamais dans le dépôt ni ailleurs en clair.

Déclenchement manuel possible aussi (`workflow_dispatch`), depuis l'onglet
Actions du dépôt ou `gh workflow run deploy.yml`.

## Statut

Stack (Odoo 19 + PostgreSQL 16 + Caddy) **déployée et fonctionnelle sur le
VPS réel**, accessible publiquement en HTTPS sur `https://odoo.example.com`
(certificat Let's Encrypt valide, renouvellement automatique par Caddy,
redirection `http → https` automatique), avec sa base "odoo" déjà créée et
initialisée : l'URL va directement à l'écran de connexion, plus de sélecteur
de bases. Chaque push sur `main` déploie automatiquement (GitHub Actions).
Provisioning (Phase 1) validé en conditions réelles. Dépôt GitHub privé en
place avec deploy key.

Sauvegardes : le script (`legacy/scripts/backup.sh`) existe et est testé (copie S3
via restic testée contre un serveur S3 local, pas encore contre un vrai
fournisseur), mais sa
planification (cron sur le VPS) est volontairement mise en pause — à
reprendre plus tard avec une approche plus robuste qu'un simple cron.

Monitoring : disque/RAM/CPU/conteneurs surveillés depuis le VPS via cron +
alertes Telegram, validé en conditions réelles. Monitoring externe (uptime,
via UptimeRobot ou équivalent) pas encore mis en place.

Voir la roadmap dans
[Instructions-Projet-Odoo-VPS.fr.md](Instructions-Projet-Odoo-VPS.fr.md#roadmap).

## Principes

- Toute la configuration est versionnée dans Git (`addons/`, `config/`, `scripts/`, `compose.yaml`, `.env.example`).
- Les données PostgreSQL et le filestore restent hors Git.
- Déploiement via Docker Compose.
- Sauvegardes automatiques.
- HTTPS automatique avec Caddy.
- Un domaine ou sous-domaine par instance.
