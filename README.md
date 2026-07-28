# odoo-vps

Plateforme d'hébergement pour une instance Odoo Community personnelle sur VPS,
via Docker Compose — reproductible, versionnée, proche de l'expérience Odoo.sh.

Le détail du projet (objectif, architecture, roadmap) est décrit dans
[Instructions-Projet-Odoo-VPS.md](Instructions-Projet-Odoo-VPS.md).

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
├── .env.example
├── config/
│   └── odoo.conf.example
├── caddy/
│   ├── Caddyfile
│   ├── data/            # hors Git (certificats, état ACME)
│   └── config/          # hors Git (cache runtime Caddy)
├── addons/              # modules Odoo personnalisés
├── backups/             # hors Git
├── filestore/           # hors Git
├── postgres/            # hors Git
└── scripts/
```

## Démarrage (local / test)

```bash
cp .env.example .env
cp config/odoo.conf.example config/odoo.conf
# éditer .env : POSTGRES_PASSWORD au minimum
# éditer config/odoo.conf : ajouter une vraie valeur pour admin_passwd

docker compose up -d
docker compose logs -f odoo

# première fois seulement (voir "Initialisation de la base" ci-dessous) :
scripts/init-db.sh
```

Odoo est accessible :
- via Caddy (flux normal) : `http://localhost` (port 80)
- en direct, pour debug (bypass Caddy) : `http://127.0.0.1:8069`

Pas de HTTPS pour l'instant : aucun nom de domaine n'est encore configuré.
Le `Caddyfile` sert simplement de reverse proxy HTTP (`:80 → odoo:8069`).
Le port 443 est publié par `compose.yaml` mais rien n'écoute encore derrière
(pas de bloc HTTPS dans le Caddyfile) : `https://localhost` échouera, c'est
attendu. En Phase 3, remplacer `:80` par le vrai domaine dans
`caddy/Caddyfile` suffira à activer un certificat Let's Encrypt automatique.

`config/odoo.conf` (généré depuis le template, gitignored) doit contenir un
vrai `admin_passwd` (mot de passe maître, protège `/web/database/manager`)
avant toute exposition publique.

## Initialisation de la base

```bash
scripts/init-db.sh
```

A lancer une seule fois par environnement, après le premier
`docker compose up -d`. Crée et installe la base unique `odoo` (module
`base`, sans données de démo), puis affiche un mot de passe admin
**temporaire** — à changer immédiatement après la première connexion
(`Réglages > Mon profil > Changer le mot de passe`).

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
sur un nouveau clone (VPS ou ailleurs), ces dossiers n'existent pas encore : au
premier `docker compose up`, Docker les crée automatiquement en `root:root`.
Le conteneur Odoo tourne en `uid=100 gid=101` (utilisateur `odoo` de l'image) et
ne peut pas y écrire ses sessions/filestore → erreur HTTP 500.

Avant (ou juste après) le premier démarrage sur un nouvel environnement :

```bash
sudo chown -R 100:101 filestore
docker compose restart odoo   # si déjà démarré en erreur
```

`postgres/` n'a pas ce problème : l'image officielle corrige elle-même les
permissions de son volume au démarrage.

## Sauvegardes

```bash
scripts/backup.sh
```

Dump PostgreSQL (`pg_dumpall`, compressé) + archive du filestore, dans
`backups/<horodatage>/`. Purge automatiquement les sauvegardes de plus de
`BACKUP_RETENTION_DAYS` jours (7 par défaut). Nécessite que le service
`postgres` soit démarré. Prévu pour être appelé par une tâche cron sur le VPS
une fois celui-ci en place.

Limite actuelle : `pg_dumpall` sauvegarde tout le cluster PostgreSQL en un
bloc. Quand plusieurs bases Odoo coexisteront (Phase 4), ce script devra
probablement évoluer vers un dump par base.

## Provisioning du VPS (Phase 1)

```bash
ssh root@<ip> 'bash -s' -- <nom_utilisateur> < scripts/bootstrap.sh
```

A exécuter une seule fois, en root, sur un VPS Ubuntu 24.04 neuf. Met à jour
le système, crée un utilisateur d'administration (sudo + groupe docker, clé
SSH copiée depuis `root`), installe Docker + Docker Compose, configure UFW
(SSH, 80, 443 uniquement) et active Fail2ban sur SSH. Idempotent : peut être
relancé sans effet de bord.

Validé sur le VPS réel (Hetzner, Ubuntu 24.04).

## Déploiement sur le VPS

Le dépôt est privé sur GitHub (`guepe/odoo-vps`). Le VPS y accède en lecture
via une deploy key dédiée (générée sur le VPS, clé privée jamais sortie du
serveur), sous l'alias SSH `github.com-odoo-vps` dans `~/.ssh/config`.

```bash
# sur le VPS, première fois
git clone git@github.com-odoo-vps:guepe/odoo-vps.git ~/apps/odoo-vps
cd ~/apps/odoo-vps
cp .env.example .env                        # puis renseigner POSTGRES_PASSWORD (généré, jamais commité)
cp config/odoo.conf.example config/odoo.conf # puis renseigner admin_passwd (généré, jamais commité)
sudo chown -R 100:101 filestore              # voir "Piège connu" plus haut

docker compose up -d
scripts/init-db.sh   # une seule fois : crée la base "odoo" + mot de passe admin temporaire

# mises à jour suivantes
cd ~/apps/odoo-vps && git pull && docker compose up -d
```

Pas encore automatisé (Phase 3 : "Déploiement automatique") — le `git pull` +
`docker compose up -d` se fait pour l'instant à la main sur le VPS.

## Statut

Stack (Odoo 19 + PostgreSQL 16 + Caddy) **déployée et fonctionnelle sur le
VPS réel**, accessible publiquement en HTTP sur son IP, avec sa base "odoo"
déjà créée et initialisée : l'URL va directement à l'écran de connexion, plus
de sélecteur de bases. Sauvegardes et provisioning (Phase 1) validés en
conditions réelles. Dépôt GitHub privé en place avec deploy key.

Restent à faire (Phase 3) : nom de domaine, HTTPS réelle (Let's Encrypt via
Caddy), déploiement automatique (CI/CD). Voir la roadmap dans
[Instructions-Projet-Odoo-VPS.md](Instructions-Projet-Odoo-VPS.md#roadmap).

## Principes

- Toute la configuration est versionnée dans Git (`addons/`, `config/`, `scripts/`, `compose.yaml`, `.env.example`).
- Les données PostgreSQL et le filestore restent hors Git.
- Déploiement via Docker Compose.
- Sauvegardes automatiques.
- HTTPS automatique avec Caddy.
- Un domaine ou sous-domaine par instance.
