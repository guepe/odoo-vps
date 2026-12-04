# Reprise sur un serveur vierge

🇫🇷 Français · [🇬🇧 English](REPRISE.md)

Procédure pour remettre en place la plateforme sur un serveur neuf à partir
d'un ensemble de sauvegarde S3, sans Komodo et sans accès au serveur d'origine.
Elle décrit ce qui a été **réellement exécuté** le 2026-12-01 sur une VM
Ubuntu 24.04 (x86_64, Docker 29.10.1, Compose 5.8.1), puis ce qui reste à faire.

## Ce qui est couvert, et ce qui ne l'est pas

| Étape | État |
|---|---|
| Récupérer un ensemble depuis S3 et vérifier ses empreintes | testé |
| Planifier la restauration (lecture seule) | testé |
| Restaurer le socle (secrets, `.env`, Caddy) et CouchDB | testé |
| Charger les images (téléchargement par digest, rechargement depuis S3) | testé |
| Prouver que l'ensemble est restaurable (Odoo, WordPress, CouchDB) | testé, environnement jetable |
| Restaurer réellement Odoo dans la racine | testé (`apply --only odoo` : 92 modules et 786 fichiers joints contrôlés, puis déplacés en place) |
| Restaurer réellement WordPress dans la racine | testé (`apply --only wordpress:<site>` : 40 tables et `siteurl` contrôlés, puis déplacés en place ; un vrai MariaDB rouvre le dossier posé) |
| Démarrer les services (MariaDB, WordPress, Odoo, CouchDB) | testé (`start` : conteneurs sains, Odoo `/web/health` à 200) |
| Contrôler que les services répondent (`verify`) | testé (conteneurs sains, Odoo, WordPress et CouchDB répondent, par le réseau Docker) |
| Démarrer Caddy en essai local (`--local-tls`) | testé (`start --only caddy --local-tls` : Caddy tourne, `local_certs` accepté, aucune demande ACME) |
| Contrôler chaque adresse de Caddy (`verify --only caddy`) | testé (`:80` → Odoo `/web/login` et `http://<site>` → WordPress `wp-login.php`, 200 ; certificat non contrôlé, DNS contourné) |
| Arrêter ce qui a été démarré (`stop`) | testé (Caddy, CouchDB, Odoo, WordPress puis MariaDB arrêtés dans l'ordre, données conservées ; un second `stop` signale « déjà arrêté ») |
| Vrais certificats, bascule DNS | **non fait** |

À ce stade, la procédure restaure un ensemble, démarre les services et essaie Caddy
avec une autorité de certification interne : les services tournent et répondent, mais
rien n'a été exposé au public.

**Ce n'est pas une garantie de reprise complète.** Chaque étape ci-dessus a été jouée
sur un seul ensemble, une seule VM et un seul site, une étape à la fois. Une reprise
complète depuis un serveur vierge jusqu'à un service public, chronométrée de bout en
bout, n'a pas été faite ; ni l'émission de vrais certificats, ni la bascule DNS, ni la
vérification que les notes Obsidian se synchronisent. Répétez votre propre reprise sur
un serveur jetable avant de vous y fier.

## À conserver hors du serveur

Un sinistre emporte le serveur et avec lui tout ce qui s'y trouve. Il faut avoir
ailleurs (gestionnaire de mots de passe, coffre) :

- l'accès au dépôt Git (le dépôt amont est public et se clone sans clé ; gardez une
  **clé de déploiement** SSH en lecture seule si votre copie est privée) ;
- les trois secrets de sauvegarde : `restic_repository` (`s3:https://<point d'accès>/<bucket>/<dossier>`),
  `restic_password` (la clé de chiffrement restic) et `aws_credentials` (format AWS,
  `[default]`, `aws_access_key_id`, `aws_secret_access_key`). **Une clé S3 en lecture
  seule suffit** pour tout ce qui suit ;
- la référence de l'image restic : `restic/restic:0.18.1` (voir aussi [STAGING.fr.md](STAGING.fr.md)).
  Sans elle, rien ne peut être récupéré : le `.env` d'un serveur neuf est vide ;
- l'**UID et le GID** de l'utilisateur qui exploite la plateforme (ici 1000:1000).

## Précautions

- **Ne jamais lancer `platform-backup.sh` ni activer le cron sur un serveur de
  test** qui partage le dépôt S3 : le nom d'hôte restic est fixé à `odoo-vps`
  et l'élagage (`forget --host odoo-vps`) supprimerait des sauvegardes réelles.
  Une clé en lecture seule l'interdit.
- L'ensemble restauré contient les **domaines et certificats de production**
  (Caddy) et les **identifiants Telegram** (`secrets/monitor/`). Sur un serveur
  de test, ne pas démarrer Caddy (demandes ACME réelles) ni
  `platform-monitor.sh` (alertes réelles).
- Ne pas lancer les scripts en root : `platform-restore.sh apply` le refuse.

## Étapes

### 1. Le serveur et l'utilisateur d'exploitation

Ubuntu 24.04, Docker Engine avec le plugin Compose, git. Créer l'utilisateur
d'exploitation dans le groupe `docker`, **avec le même UID et le même GID que
sur le serveur d'origine** :

```bash
adduser --disabled-password --gecos "" odoo
usermod -aG docker odoo
```

`apply` rétablit les propriétaires d'origine des fichiers. Si l'utilisateur
d'exploitation n'a pas le bon UID, il ne peut plus lire `secrets/` (mode 700) et
`check-platform.sh` répondait `fichier absent ou vide` alors que le fichier existe
(il répond désormais `fichier illisible (accès refusé à …)`).

Si l'UID 1000 est déjà pris (utilisateur créé à l'installation de la VM), le
renuméroter d'abord, puis aligner `odoo`. Ces commandes échouent tant que
l'utilisateur a une session ouverte (`user … is currently used by process`) : les
lancer depuis la console de la VM, ou depuis un service
(`systemd-run`) qui coupe ses sessions (`loginctl terminate-user`).

```bash
usermod -u 1900 <autre-utilisateur> && groupmod -g 1900 <autre-utilisateur>
usermod -u 1000 odoo && groupmod -g 1000 odoo
id odoo        # uid=1000(odoo) gid=1000(odoo) groups=…,988(docker)
install -d -o odoo -g odoo /srv/docker
```

Faire ceci **avant** toute autre manipulation. La suite se fait en `odoo`.

### 2. Le dépôt

Ajouter la clé de déploiement (lecture seule) au dépôt GitHub, puis, en `odoo` :

```bash
mkdir -p ~/.ssh && chmod 700 ~/.ssh
ssh-keygen -t ed25519 -f ~/.ssh/odoo-vps-deploy -N "" -C "odoo-vps-reprise"
cat ~/.ssh/odoo-vps-deploy.pub        # à ajouter en Settings > Deploy keys, sans écriture
cat >> ~/.ssh/config <<'EOF'
Host github.com-odoo-vps
  HostName github.com
  User git
  IdentityFile ~/.ssh/odoo-vps-deploy
  IdentitiesOnly yes
  StrictHostKeyChecking accept-new
EOF
chmod 600 ~/.ssh/config
ssh -T git@github.com-odoo-vps         # « Hi … You've successfully authenticated »
git clone git@github.com-odoo-vps:guepe/odoo-vps.git /srv/docker/odoo-vps
cd /srv/docker/odoo-vps
```

Si la clé existe déjà dans un coffre, la copier à la place de `ssh-keygen`.

### 3. La racine

```bash
scripts/prepare-platform.sh /srv/docker
```

**Ne pas lancer `check-platform.sh` ici** : il échoue (`secrets/odoo/postgres_password`),
ce qui est normal, aucun secret n'existe encore. Il ne devient utile qu'après la
restauration du socle (étape 8).

### 4. Les secrets de sauvegarde et l'image restic

Créer les trois fichiers dans `/srv/docker/secrets/backup/` (mode 600), sans les
faire transiter par un terminal partagé :

```bash
umask 077
nano /srv/docker/secrets/backup/restic_repository
nano /srv/docker/secrets/backup/restic_password
nano /srv/docker/secrets/backup/aws_credentials
```

Puis l'image restic, épinglée par digest dans le `.env` :

```bash
scripts/platform-image.sh /srv/docker RESTIC_IMAGE restic/restic:0.18.1
```

### 5. Lister et récupérer un ensemble

```bash
scripts/platform-fetch.sh /srv/docker list
scripts/platform-fetch.sh /srv/docker <identifiant>
```

`list` affiche les instantanés restic. L'identifiant à utiliser est dans la
colonne `Tags`, sous la forme `set:<identifiant>` (par exemple
`set:20261201T023001Z`), **pas** l'ID du snapshot. `list` crée le réseau Docker
`odoo-vps-backup_default` et un conteneur restic éphémère. La seconde commande
écrit l'ensemble dans `/srv/docker/backups/s3-<identifiant>/` (357 Mo dans notre
cas) et vérifie ses empreintes.

### 6. Le plan

```bash
scripts/platform-restore.sh /srv/docker plan s3-<identifiant>
```

Le plan est en lecture seule. Il vérifie les empreintes, la complétude, l'état
de chaque composant, les images et l'espace disque. Les composants annoncés
`odoo` et `wordpress:<site>` sont désormais applicables (étape 8).

Limites du plan constatées :

- Jusqu'à la correction livrée avec cette procédure, il ne contrôlait que
  l'image WordPress **commune** : un site avec sa propre image dans son
  `site.env` passait pour prêt, et le test de l'étape 9 échouait ensuite sur
  `No such image`. Le plan contrôle désormais l'image de chaque site
  (`image WORDPRESS_IMAGE (site <site>)`) : avec un script plus ancien, la lire à
  la main :
  ```bash
  grep -r "^WORDPRESS_IMAGE=" /srv/docker/backups/s3-<identifiant>/wordpress/
  ```
- L'espace disque annoncé (2 fois l'ensemble) ne compte pas les images : cinq
  images (MariaDB, WordPress, WP-CLI, Odoo, PostgreSQL) ont pris environ 5,4 Go,
  contre 714 Mo annoncés. Le plan le dit désormais (`N image(s) à télécharger ou
  charger : taille non comptée`) sans chiffrer : à prévoir en plus.
- Jusqu'à la correction suivante, la commande « pour appliquer » qu'il affichait
  reprenait l'identifiant de l'ensemble, pas le nom du dossier `s3-<identifiant>`
  créé à l'étape 5, et omettait `--pull-images` (déduit du code, vérifié par des
  tests, pas sur la VM). Elle reprend désormais l'argument donné au plan et ajoute
  `--pull-images` si besoin ; avec un script plus ancien, utiliser celle de l'étape 8.
- Il peut répondre PRÊT avec Docker injoignable (simple avertissement).

### 7. Les images

Le plan liste, par variable, ce qui manque. Deux cas :

```bash
# image avec un digest : téléchargement
docker pull <image>@sha256:<digest>
# image sans digest (ID local, Odoo et PostgreSQL) : rechargement depuis S3
scripts/platform-fetch.sh /srv/docker load-image sha256:<ID>
```

Faire de même pour l'image propre à chaque site relevée à l'étape 6. Le
rechargement depuis S3 fonctionne avec la clé en lecture seule. Relancer le plan :
plus aucune image ne doit manquer.

### 8. Restaurer le socle, CouchDB, Odoo et WordPress

```bash
scripts/platform-restore.sh /srv/docker apply s3-<identifiant> \
  --only socle,couchdb,odoo,wordpress:<site> --confirm=<identifiant> [--pull-images]
```

L'argument est le **nom du dossier** (`s3-<identifiant>`), la confirmation est
l'**identifiant** de l'ensemble. `--pull-images` est nécessaire si l'image Caddy
est absente : `apply` s'en sert pour extraire les archives. `apply` restaure des
fichiers : il ne démarre ni n'arrête aucun service (pour Odoo, un PostgreSQL
jetable sans réseau importe les bases puis disparaît), refuse un composant non
vierge, et conserve l'existant (`.env.avant-restauration`,
`Caddyfile.avant-restauration`). Pour Odoo, les bases sont contrôlées (modules
installés, fichiers joints présents) avant d'être posées : en cas d'échec,
`odoo/` reste vierge et on peut relancer. Pour WordPress, la MariaDB de la plateforme est commune à tous les sites et la sauvegarde n'en contient pas le dossier de données : `apply` en construit une neuve, jetable et sans réseau, dans laquelle il restaure **tous les sites choisis en une seule exécution** (base, utilisateur et droits d'origine, import avec les seuls droits du site, contrôle des tables et de `siteurl`), puis pose `mariadb/data`, le `html` de chaque site et son `site.env`. Une MariaDB déjà initialisée est refusée (renvoi vers `scripts/wordpress.sh import`) : listez donc tous les sites voulus dans la même commande. Vérifications ensuite :

```bash
ls -ln /srv/docker /srv/docker/secrets    # tout en 1000 1000
cat /srv/docker/backups/restore-runs.log  # chaque composant : result=ok
scripts/check-platform.sh /srv/docker     # configuration valide
```

### 9. Prouver que l'ensemble est restaurable

```bash
nohup scripts/platform-restore-test.sh /srv/docker /srv/docker/backups/s3-<identifiant> \
  > ~/restore-test.out 2>&1 &
sleep 2; tail -f ~/restore-test.out
```

Environnement jetable, réseau interne, aucun port publié, `/srv/docker` non
touché. Résultat attendu (notre ensemble, 65 s) : Odoo 92 modules et 786 fichiers
joints présents, `/web/health` et `/web/login` à 200 ; WordPress 40 tables et
`wp-login.php` à 200 ; CouchDB `/_up` à 200. Le résultat est ajouté à
`backups/restore-tests.log`. Une image absente fait échouer le test au milieu
avec l'erreur Docker brute (`No such image`) : la télécharger et relancer.

### 10. Démarrer les services

```bash
scripts/platform-restore.sh /srv/docker start s3-<identifiant> \
  --only wordpress:<site>,odoo,couchdb --confirm=<identifiant>
```

`start` ne démarre que des composants **déjà restaurés depuis cet ensemble** (témoin
`backups/.restored`) et refuse tout composant déjà en marche. Il crée les réseaux
Docker manquants, puis démarre dans l'ordre : MariaDB (si un site est demandé et
qu'elle ne tourne pas), les sites WordPress, Odoo, CouchDB, et Caddy seulement avec
`--only caddy`. Chaque projet est lancé par `up -d --wait` : on attend ses contrôles
de santé Compose, rien de plus. Rien n'est téléchargé : les images doivent déjà être
là (étape 7). Le journal `backups/restore-runs.log` reçoit une ligne par projet
démarré (`start:mariadb`, `start:wp-<site>`, `start:odoo`, `start:couchdb`).

Constaté sur la VM (notre ensemble) : cinq conteneurs démarrés en 30 s, MariaDB,
WordPress, PostgreSQL et CouchDB `healthy` ; Odoo n'a pas de contrôle de santé
Compose (`--wait` attend seulement qu'il tourne), `/web/health` répond 200 ;
CouchDB `/_up` répond 401, car l'administrateur de la production est restauré :
c'est la preuve que l'accès anonyme est refusé, pas une panne.

**Caddy** : `--only caddy` exige un choix explicite, après avoir affiché les domaines
du `Caddyfile` et de `sites/*.caddy` :

- `--local-tls` (essai, serveur de test) : Caddy démarre avec `local_certs`, son
  autorité interne, **sans aucune demande ACME**. Le Caddyfile restauré n'est pas
  modifié : `start` écrit `caddy/Caddyfile.local-tls` (le même, avec `local_certs`
  dans son bloc d'options globales) et Compose le monte à la place. Les domaines sont
  ceux de la production, mais rien n'est demandé à Let's Encrypt.
- `--certificats-reels` (vraie reprise, après la bascule DNS) : le Caddyfile restauré,
  avec les certificats restaurés ; Caddy peut demander de vrais certificats.

Sans l'un des deux, ou avec les deux, `start` refuse. Exécuté sur la VM le 2026-12-03 : Caddy démarre et
aucune demande ACME n'est faite. Le Caddyfile restauré de cette VM ne sert que du HTTP
(`:80` et `http://<site>`) : aucun TLS n'y est servi.

**Arrêter** : `stop` arrête, dans l'ordre inverse, ce que la reprise a démarré (Caddy,
CouchDB, Odoo, sites WordPress, puis MariaDB quand plus aucun site ne tourne).

```bash
scripts/platform-restore.sh /srv/docker stop s3-<identifiant> \
  --only caddy,couchdb,odoo,wordpress:<site> --confirm=<identifiant>
```

`docker compose down` par projet, **sans** supprimer ni volumes, ni images, ni fichiers :
les données restent, `start` peut relancer. `--only` et `--confirm` sont obligatoires ;
`stop` refuse un composant non restauré depuis cet ensemble (donc, sur un serveur réel
sans témoin `backups/.restored`, il refuse tout) et signale sans erreur un composant déjà
arrêté. MariaDB ne se nomme pas : elle s'arrête avec le dernier site WordPress.

### 11. Vérifier que les services répondent

```bash
scripts/platform-restore.sh /srv/docker verify s3-<identifiant> \
  --only wordpress:<site>,odoo,couchdb
```

`verify` ne modifie rien (seule écriture : une ligne `verify:<composant>` dans
`backups/restore-runs.log`) et n'exige pas `--confirm`. Pour chaque composant, il
contrôle que ses conteneurs tournent et ne sont ni `unhealthy` ni en redémarrage, puis
fait une requête HTTP par une sonde sur le réseau Docker de la plateforme, **sans
Caddy ni DNS** : Odoo `/web/health` et `/web/login` à 200, WordPress `wp-login.php` à
200 (avec le domaine du site en en-tête `Host`), CouchDB `/_up` à 200 ou 401. Chaque
requête a jusqu'à 15 essais espacés de 2 s, car un service vient de démarrer ; si les
conteneurs d'un composant ne tournent pas, sa requête est sautée. Tous les composants
sont contrôlés même après un échec ; le code de sortie est 1 s'il y en a un.

Constaté sur la VM : tout répond, `tout est conforme`, code 0 ; avec seulement
WordPress en marche, `HTTP 500` (base arrêtée) et `aucun conteneur en marche` pour
Odoo, code 1.

**Ce que `verify` ne prouve pas.** CouchDB répond 401 parce que l'administrateur de
la production est restauré : le mot de passe est haché, `verify` ne peut pas se
connecter, donc ne prouve pas que les notes Obsidian se synchronisent (à essayer à la
main depuis Obsidian). Sans `caddy` dans `--only`, Caddy, le DNS et les certificats ne
sont pas vérifiés.

**`verify` avec `caddy`** (après `start --only caddy --local-tls`, voir étape 10) :
`--only caddy` contrôle que Caddy tourne, puis appelle **chaque adresse** du `Caddyfile`
et de `sites/*.caddy` avec la même sonde, connectée à l'adresse du conteneur Caddy sur
le réseau `odoo-vps-proxy` (le nom de site reste celui de l'adresse : SNI et `Host`).
Le schéma suit l'adresse : `http://site` et `:80` en HTTP (un bloc `:80` sans nom est
appelé sur l'adresse de Caddy), un nom seul ou `https://` en HTTPS. Chemin selon le service derrière le domaine : `/web/login` (Odoo), `/wp-login.php`
(WordPress), `/_up` (CouchDB, 200 ou 401), `/` sinon (toute réponse sans erreur). Une
réponse 502 ou 503 signale que Caddy est là mais ne joint pas son service. Ce que cela
prouve : Caddy démarre avec le Caddyfile restauré, il route chaque adresse
vers le bon service, avec le schéma de cette adresse. Ce que cela **ne prouve pas** : la sonde ne contrôle pas le
certificat (autorité interne en essai) et contourne le DNS ; ni la résolution publique,
ni les vrais certificats, ni l'ouverture des ports 80/443 depuis Internet.

## Ce qui reste à faire
- Vrais certificats et bascule DNS : à faire lors d'une vraie reprise (`--certificats-reels`).
- Une reprise complète chronométrée, jusqu'au service rendu, n'a pas été réalisée.
- Synchronisation d'Obsidian (CouchDB), à essayer à la main depuis Obsidian.
