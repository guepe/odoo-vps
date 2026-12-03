#!/usr/bin/env bash
set -euo pipefail

# Récupère un ensemble de sauvegarde depuis le dépôt restic S3, par son
# identifiant (jamais en associant des snapshots « latest » indépendants),
# puis vérifie ses empreintes.
#
# Usage :
#   scripts/platform-fetch.sh <racine> list               # ensembles disponibles
#   scripts/platform-fetch.sh <racine> <identifiant> [destination]
#   scripts/platform-fetch.sh <racine> list-images        # images à ID local sauvegardées
#   scripts/platform-fetch.sh <racine> load-image <sha256:...>
#       charge dans Docker une image à ID local sauvegardée par
#       `platform-backup.sh --images-only`, puis vérifie qu'elle porte bien
#       la même référence (sinon échec : l'ID n'est pas conservé par ce moteur)
#
# Destination par défaut : <racine>/backups/s3-<identifiant>/. Elle ne doit
# pas exister. Ne touche à aucune donnée en service. L'ensemble récupéré se
# teste avec scripts/platform-restore-test.sh.
# Prérequis : secrets de <racine>/secrets/backup/ (voir platform/backup/compose.yaml),
# RESTIC_IMAGE chargée.

LOG_PREFIX="platform-fetch"
# shellcheck source=lib/platform.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/platform.sh"

[[ $# -ge 2 && $# -le 3 ]] || die "$(msg fetch.usage)"
platform_init "$1"
[[ -s "${ROOT}/secrets/backup/restic_repository" ]] || die "$(msg fetch.s3_absent "${ROOT}/secrets/backup/restic_repository")"

if [[ "$2" == "list" ]]; then
	platform_compose backup run --rm -T restic snapshots --host odoo-vps --tag platform --compact
	exit 0
fi

if [[ "$2" == "list-images" ]]; then
	# Deux lignes d'en-tête, puis les snapshots d'images (tag image:<référence>).
	platform_compose backup run --rm -T restic snapshots --host odoo-vps --compact \
		| awk 'NR <= 2 || /image:/'
	exit 0
fi

if [[ "$2" == "load-image" ]]; then
	[[ $# -eq 3 && "$3" =~ ^sha256:[a-f0-9]{64}$ ]] \
		|| die "$(msg fetch.load_usage)"
	REF="$3"
	require_docker
	if image_present "${REF}"; then
		log "$(msg fetch.image_presente "${REF}")"
		exit 0
	fi
	log "$(msg fetch.image_chargement "${REF}")"
	platform_compose backup run --rm -T restic \
		dump --host odoo-vps --tag "image:${REF}" latest /image.tar | docker image load > /dev/null \
		|| die "$(msg fetch.image_introuvable "${REF}")"
	image_present "${REF}" \
		|| die "$(msg fetch.image_id_perdu "${REF}")"
	log "$(msg fetch.image_ok "${REF}")"
	exit 0
fi

ID="$2"
[[ "${ID}" =~ ^[0-9]{8}T[0-9]{6}Z$ ]] || die "$(msg fetch.id_invalide "${ID}")"
DEST="${3:-${ROOT}/backups/s3-${ID}}"
[[ "${DEST}" == /* ]] || die "$(msg fetch.dest_relative)"
[[ ! -e "${DEST}" ]] || die "$(msg fetch.dest_existe "${DEST}")"
mkdir -p "$(dirname "${DEST}")"
PARENT="$(cd "$(dirname "${DEST}")" && pwd -P)"
STAGING="${PARENT}/.fetch-${ID}-$$"
mkdir "${STAGING}"
trap 'rm -rf "${STAGING}"' EXIT

# Archive extraite par l'utilisateur courant : les fichiers lui appartiennent.
log "$(msg fetch.recuperation "${ID}")"
platform_compose backup run --rm -T restic \
	dump --host odoo-vps --tag "set:${ID}" latest /platform-set.tar | tar -xf - -C "${STAGING}" \
	|| die "$(msg fetch.set_introuvable "${ID}")"
[[ -f "${STAGING}/${ID}/SHA256SUMS" ]] || die "$(msg fetch.set_incomplet "${ID}")"

read -ra SHA <<< "$(sha256_tool)"
log "$(msg fetch.verif)"
(cd "${STAGING}/${ID}" && "${SHA[@]}" -c --quiet SHA256SUMS) || die "$(msg fetch.empreintes)"
mv "${STAGING}/${ID}" "${DEST}"
log "$(msg fetch.ok "${ID}" "${DEST}")"
