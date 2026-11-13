#!/usr/bin/env bash
set -euo pipefail

# Récupère un ensemble de sauvegarde depuis le dépôt restic S3, par son
# identifiant (jamais en associant des snapshots « latest » indépendants),
# puis vérifie ses empreintes.
#
# Usage :
#   scripts/platform-fetch.sh <racine> list               # ensembles disponibles
#   scripts/platform-fetch.sh <racine> <identifiant> [destination]
#
# Destination par défaut : <racine>/backups/s3-<identifiant>/. Elle ne doit
# pas exister. Ne touche à aucune donnée en service. L'ensemble récupéré se
# teste avec scripts/platform-restore-test.sh.
# Prérequis : secrets de <racine>/secrets/backup/ (voir platform/backup/compose.yaml),
# RESTIC_IMAGE chargée.

LOG_PREFIX="platform-fetch"
# shellcheck source=lib/platform.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/platform.sh"

[[ $# -ge 2 && $# -le 3 ]] || die "usage : scripts/platform-fetch.sh <racine> list|<identifiant> [destination]"
platform_init "$1"
[[ -s "${ROOT}/secrets/backup/restic_repository" ]] || die "S3 non configuré : ${ROOT}/secrets/backup/restic_repository absent"

if [[ "$2" == "list" ]]; then
	platform_compose backup run --rm -T restic snapshots --host odoo-vps --tag platform --compact
	exit 0
fi

ID="$2"
[[ "${ID}" =~ ^[0-9]{8}T[0-9]{6}Z$ ]] || die "identifiant invalide : '${ID}' (ex. 20261113T020000Z, voir : list)"
DEST="${3:-${ROOT}/backups/s3-${ID}}"
[[ "${DEST}" == /* ]] || die "destination : chemin absolu attendu"
[[ ! -e "${DEST}" ]] || die "la destination existe déjà : ${DEST}"
mkdir -p "$(dirname "${DEST}")"
PARENT="$(cd "$(dirname "${DEST}")" && pwd -P)"
STAGING="${PARENT}/.fetch-${ID}-$$"
mkdir "${STAGING}"
trap 'rm -rf "${STAGING}"' EXIT

# Archive extraite par l'utilisateur courant : les fichiers lui appartiennent.
log "récupération de l'ensemble ${ID}"
platform_compose backup run --rm -T restic \
	dump --host odoo-vps --tag "set:${ID}" latest /platform-set.tar | tar -xf - -C "${STAGING}" \
	|| die "ensemble ${ID} introuvable dans le dépôt (voir : list)"
[[ -f "${STAGING}/${ID}/SHA256SUMS" ]] || die "ensemble ${ID} incomplet dans le dépôt"

read -ra SHA <<< "$(sha256_tool)"
log "vérification des empreintes"
(cd "${STAGING}/${ID}" && "${SHA[@]}" -c --quiet SHA256SUMS) || die "empreintes invalides"
mv "${STAGING}/${ID}" "${DEST}"
log "ensemble ${ID} récupéré et vérifié : ${DEST}"
