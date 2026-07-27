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
├── compose.yaml       # à venir (Phase 2)
├── .env.example        # à venir (Phase 2)
├── config/
│   └── odoo.conf       # à venir (Phase 2)
├── addons/              # modules Odoo personnalisés
├── backups/             # hors Git
├── filestore/           # hors Git
├── postgres/            # hors Git
└── scripts/
```

## Statut

Projet en cours de mise en place. Voir la roadmap dans
[Instructions-Projet-Odoo-VPS.md](Instructions-Projet-Odoo-VPS.md#roadmap).

## Principes

- Toute la configuration est versionnée dans Git (`addons/`, `config/`, `scripts/`, `compose.yaml`, `.env.example`).
- Les données PostgreSQL et le filestore restent hors Git.
- Déploiement via Docker Compose.
- Sauvegardes automatiques.
- HTTPS automatique avec Caddy.
- Un domaine ou sous-domaine par instance.
