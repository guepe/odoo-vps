# Projet : Hébergement d'un Odoo personnel sur VPS (Docker)

## Objectif

Mettre en place une plateforme Odoo Community moderne, reproductible et
proche de l'expérience Odoo.sh, tout en restant totalement autonome.

## Architecture cible

``` text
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

## Hébergeur

-   Hetzner Cloud
-   Ubuntu 24.04 LTS
-   2 vCPU
-   4 Go RAM minimum
-   40 Go SSD

## Arborescence

``` text
/srv/odoo/
├── compose.yaml
├── .env
├── config/
│   └── odoo.conf
├── addons/
├── backups/
├── filestore/
├── postgres/
└── scripts/
```

## Conteneurs

-   odoo
-   postgres
-   caddy
-   backup (script quotidien)

## Principes

-   Toute la configuration est versionnée dans Git.
-   Les données PostgreSQL et le filestore restent hors Git.
-   Déploiement via Docker Compose.
-   Sauvegardes automatiques.
-   HTTPS automatique avec Caddy.
-   Un domaine ou sous-domaine par instance.

## Roadmap

### Phase 1

-   [ ] Création du VPS
-   [ ] Installation Docker
-   [ ] Installation Docker Compose
-   [ ] Création de l'utilisateur d'administration
-   [ ] Firewall (UFW)
-   [ ] Fail2ban

### Phase 2

-   [ ] Docker Compose
-   [ ] PostgreSQL
-   [ ] Odoo
-   [ ] Caddy
-   [ ] Premier démarrage

### Phase 3

-   [ ] Nom de domaine
-   [ ] HTTPS
-   [ ] Sauvegardes
-   [ ] GitHub
-   [ ] Déploiement automatique

### Phase 4

-   [ ] Modules personnalisés
-   [ ] Monitoring
-   [ ] Plusieurs bases
-   [ ] Scripts de création d'instances

## Convention Git

    addons/
    config/
    scripts/
    compose.yaml
    .env.example
    README.md

## Objectif final

Pouvoir créer une nouvelle instance Odoo en quelques minutes avec une
simple commande, en gardant une architecture simple, portable et
entièrement maîtrisée.
