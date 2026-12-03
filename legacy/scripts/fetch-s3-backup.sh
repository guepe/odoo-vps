#!/usr/bin/env bash
set -euo pipefail

# Récupère une sauvegarde depuis le dépôt restic S3 et la reconstruit dans
# backups/<horodatage>-s3/ au même format qu'une sauvegarde locale
# (db.sql.gz + filestore.tar.gz). La restauration se fait ensuite avec la
# procédure habituelle (INSTALL.fr.md, « Migrer les données d'un ancien serveur »).
# Ne touche ni à la base ni au filestore en service.
#
# Usage :
#   legacy/scripts/fetch-s3-backup.sh                       # dernières sauvegardes
#   legacy/scripts/fetch-s3-backup.sh <id_db> <id_filestore> # snapshots précis
#
# Lister les snapshots disponibles :
#   docker compose --profile backup run --rm backup-s3 snapshots
#
# Variables (.env) : RESTIC_REPOSITORY, RESTIC_PASSWORD, AWS_ACCESS_KEY_ID,
# AWS_SECRET_ACCESS_KEY (et AWS_DEFAULT_REGION si le fournisseur l'exige).
# Ne nécessite pas que la stack soit démarrée.

cd "$(dirname "${BASH_SOURCE[0]}")/../.."

if [[ -f .env ]]; then
	set -a
	# shellcheck disable=SC1091
	source .env
	set +a
fi

if [[ -z "${RESTIC_REPOSITORY:-}" ]]; then
	echo "[fetch-s3] RESTIC_REPOSITORY vide dans .env" >&2
	exit 1
fi

DB_SNAPSHOT="${1:-latest}"
FILESTORE_SNAPSHOT="${2:-latest}"
RESTIC_HOST="odoo-vps"
DIR_NAME="$(date +%Y-%m-%d_%H%M%S)-s3"
DEST="backups/${DIR_NAME}"

# Lancé avec l'UID/GID courant : les fichiers restaurés dans backups/
# appartiennent à l'utilisateur, pas à root, et restent supprimables.
restic() {
	docker compose --profile backup run --rm -T \
		--user "$(id -u):$(id -g)" backup-s3 "$@"
}

mkdir -p "${DEST}"

echo "[fetch-s3] dump PostgreSQL (${DB_SNAPSHOT}) -> ${DEST}/db.sql.gz"
restic dump --host "${RESTIC_HOST}" --tag db "${DB_SNAPSHOT}" /db.sql \
	| gzip > "${DEST}/db.sql.gz"

echo "[fetch-s3] filestore (${FILESTORE_SNAPSHOT}) -> ${DEST}/filestore.tar.gz"
restic restore --host "${RESTIC_HOST}" --tag filestore \
	"${FILESTORE_SNAPSHOT}:/data/filestore" --target "/backups/${DIR_NAME}/filestore"
tar -czf "${DEST}/filestore.tar.gz" -C "${DEST}/filestore" .
rm -rf "${DEST}/filestore"

echo "[fetch-s3] terminé : ${DEST}"
