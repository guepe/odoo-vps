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
│   └── odoo.conf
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
# éditer .env : POSTGRES_PASSWORD au minimum

docker compose up -d
docker compose logs -f odoo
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

Le mot de passe maître Odoo (`admin_passwd`, protège `/web/database/manager`)
n'est pas défini dans `config/odoo.conf` (fichier versionné) : il devra être
renseigné localement avant toute exposition publique.

## Statut

Docker Compose (Odoo + PostgreSQL + Caddy) défini. Testé en local avec succès
(Postgres + Odoo démarrent et sont accessibles). Pas encore déployé sur le VPS
cible. Nom de domaine, HTTPS et durcissement restent à faire (Phase 3). Voir
la roadmap dans
[Instructions-Projet-Odoo-VPS.md](Instructions-Projet-Odoo-VPS.md#roadmap).

## Principes

- Toute la configuration est versionnée dans Git (`addons/`, `config/`, `scripts/`, `compose.yaml`, `.env.example`).
- Les données PostgreSQL et le filestore restent hors Git.
- Déploiement via Docker Compose.
- Sauvegardes automatiques.
- HTTPS automatique avec Caddy.
- Un domaine ou sous-domaine par instance.
