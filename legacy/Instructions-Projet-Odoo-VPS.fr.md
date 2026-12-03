# Projet : Hébergement d'un Odoo personnel sur VPS (Docker)

🇫🇷 Français · [🇬🇧 English](Instructions-Projet-Odoo-VPS.md)

## Objectif

Mettre en place une plateforme Odoo Community moderne, reproductible et
proche de l'expérience Odoo.sh, tout en restant totalement autonome.

L'évolution acceptée vers une plateforme Odoo + WordPress est détaillée dans
[platform/README.fr.md](../platform/README.fr.md) : dépôt `odoo-vps` conservé,
configuration commune sans secrets, secrets par application, MariaDB partagée
avec une base et un utilisateur par site, projets et réseaux explicites,
sauvegarde cohérente et restauration testée avant migration. Son étape 1 est
locale ; l'architecture et la roadmap historiques ci-dessous restent celles
de l'installation Odoo actuelle.

## Architecture cible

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

## Hébergeur

- Hetzner Cloud
- Ubuntu 24.04 LTS
- 2 vCPU
- 8 Go RAM minimum, 16 Go souhaitables pour la plateforme Odoo + WordPress
- 40 Go SSD

## Arborescence historique

```text
./                      # installation actuelle ; cible : platform/README.fr.md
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

- odoo
- postgres
- caddy
- backup (script quotidien)

## Principes

- Toute la configuration est versionnée dans Git.
- Les données PostgreSQL et le filestore restent hors Git.
- Déploiement via Docker Compose.
- Sauvegardes automatiques.
- HTTPS automatique avec Caddy.
- Un domaine ou sous-domaine par instance.

## Roadmap

### Phase 1

- [x] Création du VPS
- [x] Installation Docker
- [x] Installation Docker Compose
- [x] Création de l'utilisateur d'administration
- [x] Firewall (UFW)
- [x] Fail2ban

### Phase 2

- [x] Docker Compose
- [x] PostgreSQL
- [x] Odoo
- [x] Caddy
- [x] Premier démarrage

### Phase 3

- [x] Nom de domaine
- [x] HTTPS
- [ ] Sauvegardes (script écrit et testé, pas encore planifié via cron sur le VPS)
- [x] GitHub
- [x] Déploiement automatique

### Phase 4

- [x] Modules personnalisés (Comics-collections, avec déploiement automatique dédié)
- [x] Monitoring (disque/RAM/CPU/conteneurs + Telegram fait ; uptime externe (UptimeRobot) pas encore configuré)
- [ ] Plusieurs bases
- [ ] Scripts de création d'instances

## Convention Git

    addons/
    config/
    scripts/
    compose.yaml
    .env.example
    README.fr.md

## Objectif final

Pouvoir créer une nouvelle instance Odoo en quelques minutes avec une
simple commande, en gardant une architecture simple, portable et
entièrement maîtrisée.
