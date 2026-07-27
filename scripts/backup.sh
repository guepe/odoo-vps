#!/usr/bin/env bash
set -euo pipefail

# Sauvegarde de la base PostgreSQL (pg_dumpall) et du filestore Odoo dans
# backups/<horodatage>/, puis purge des sauvegardes trop anciennes.
#
# Usage : scripts/backup.sh
# Prérequis : la stack (compose.yaml) doit être démarrée (service postgres up).
#
# Variable optionnelle :
#   BACKUP_RETENTION_DAYS  nombre de jours de sauvegardes à garder (défaut 7)
#
# Prévu pour être appelé depuis une tâche cron sur le VPS.

cd "$(dirname "${BASH_SOURCE[0]}")/.."

if [[ -f .env ]]; then
	set -a
	# shellcheck disable=SC1091
	source .env
	set +a
fi

RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-7}"
TIMESTAMP="$(date +%Y-%m-%d_%H%M%S)"
DEST="backups/${TIMESTAMP}"

mkdir -p "${DEST}"

echo "[backup] dump PostgreSQL -> ${DEST}/db.sql.gz"
docker compose exec -T postgres pg_dumpall -U "${POSTGRES_USER}" | gzip > "${DEST}/db.sql.gz"

echo "[backup] archive filestore -> ${DEST}/filestore.tar.gz"
tar -czf "${DEST}/filestore.tar.gz" -C filestore .

echo "[backup] purge des sauvegardes de plus de ${RETENTION_DAYS} jours"
find backups -maxdepth 1 -mindepth 1 -type d -mtime "+${RETENTION_DAYS}" -exec rm -rf {} +

echo "[backup] terminé : ${DEST}"
