#!/usr/bin/env bash
set -euo pipefail

# Sauvegarde de la base PostgreSQL (pg_dumpall) et du filestore Odoo dans
# backups/<horodatage>/, puis purge des sauvegardes trop anciennes.
# Si RESTIC_REPOSITORY est renseigné, envoie aussi une copie chiffrée vers un
# stockage S3 via restic (service `backup-s3` de compose.yaml), puis applique
# la rotation distante (quotidiennes / hebdomadaires / mensuelles).
#
# Usage : legacy/scripts/backup.sh
# Prérequis : la stack (compose.yaml) doit être démarrée (service postgres up).
#
# Variables optionnelles (.env) :
#   BACKUP_RETENTION_DAYS   jours de sauvegardes locales à garder (défaut 7)
#   RESTIC_REPOSITORY       dépôt restic S3 (vide = pas de copie distante)
#   RESTIC_PASSWORD         clé de chiffrement du dépôt (à conserver HORS du VPS)
#   AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY, AWS_DEFAULT_REGION
#   BACKUP_S3_KEEP_DAILY    sauvegardes quotidiennes gardées sur S3 (défaut 7)
#   BACKUP_S3_KEEP_WEEKLY   sauvegardes hebdomadaires gardées (défaut 4)
#   BACKUP_S3_KEEP_MONTHLY  sauvegardes mensuelles gardées (défaut 12)
#
# Prévu pour être appelé depuis une tâche planifiée sur le VPS. Code de sortie
# non nul si une étape échoue (locale ou distante).

cd "$(dirname "${BASH_SOURCE[0]}")/../.."

if [[ -f .env ]]; then
	set -a
	# shellcheck disable=SC1091
	source .env
	set +a
fi

RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-7}"
TIMESTAMP="$(date +%Y-%m-%d_%H%M%S)"
DEST="backups/${TIMESTAMP}"

# Nom d'hôte fixe dans les snapshots restic : la chaîne de sauvegardes (et sa
# rotation) continue à l'identique après une migration vers un autre serveur.
RESTIC_HOST="odoo-vps"

restic() {
	docker compose --profile backup run --rm -T backup-s3 "$@"
}

mkdir -p "${DEST}"

echo "[backup] dump PostgreSQL -> ${DEST}/db.sql.gz"
docker compose exec -T postgres pg_dumpall -U "${POSTGRES_USER}" | gzip > "${DEST}/db.sql.gz"

echo "[backup] archive filestore -> ${DEST}/filestore.tar.gz"
tar -czf "${DEST}/filestore.tar.gz" -C filestore .

echo "[backup] purge des sauvegardes de plus de ${RETENTION_DAYS} jours"
find backups -maxdepth 1 -mindepth 1 -type d -mtime "+${RETENTION_DAYS}" -exec rm -rf {} +

echo "[backup] sauvegarde locale terminée : ${DEST}"

if [[ -z "${RESTIC_REPOSITORY:-}" ]]; then
	echo "[backup] RESTIC_REPOSITORY vide : pas de copie distante (S3)"
	exit 0
fi

# Initialise le dépôt au premier passage (idempotent). `cat config` renvoie
# le code 10 quand le dépôt n'existe pas encore (restic >= 0.17) ; tout autre
# échec (mot de passe, réseau, identifiants) doit arrêter le script.
config_status=0
config_error="$(restic cat config 2>&1 > /dev/null)" || config_status=$?
if [[ "${config_status}" -eq 10 ]]; then
	echo "[backup] initialisation du dépôt restic ${RESTIC_REPOSITORY}"
	restic init
elif [[ "${config_status}" -ne 0 ]]; then
	echo "[backup] dépôt restic inaccessible (code ${config_status}) :" >&2
	echo "${config_error}" >&2
	exit 1
fi

# Le dump est envoyé décompressé : un fichier gzip change entièrement d'un
# jour à l'autre, alors qu'en clair restic ne renvoie que les blocs modifiés.
echo "[backup] S3 : envoi du dump PostgreSQL"
gunzip -c "${DEST}/db.sql.gz" \
	| restic backup --host "${RESTIC_HOST}" --tag db --stdin --stdin-filename db.sql

echo "[backup] S3 : envoi du filestore"
restic backup --host "${RESTIC_HOST}" --tag filestore /data/filestore

echo "[backup] S3 : rotation des sauvegardes distantes"
restic forget --host "${RESTIC_HOST}" --prune \
	--keep-daily "${BACKUP_S3_KEEP_DAILY:-7}" \
	--keep-weekly "${BACKUP_S3_KEEP_WEEKLY:-4}" \
	--keep-monthly "${BACKUP_S3_KEEP_MONTHLY:-12}"

echo "[backup] S3 : vérification de l'intégrité du dépôt"
restic check

echo "[backup] copie distante terminée"
