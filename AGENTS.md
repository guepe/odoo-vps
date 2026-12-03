# AGENTS.md

## Mission

Créer une plateforme Odoo Community auto-hébergée.

## Objectifs

- simplicité
- robustesse
- reproductibilité
- documentation complète

## Technologies

- Ubuntu 24.04
- Docker Compose
- PostgreSQL 16
- Odoo 19 Community
- Caddy

## Règles

- ne jamais casser la compatibilité
- documenter chaque fonctionnalité
- documentation en anglais d'abord (`X.md`), traduction française à côté (`X.fr.md`)
- un commit = une fonctionnalité
- privilégier la simplicité
- scripts idempotents
- shellcheck propre
- aucune dépendance inutile
