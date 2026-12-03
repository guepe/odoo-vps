#!/usr/bin/env bash
set -euo pipefail

# Met à jour une image figée par digest (correctifs de sécurité) : télécharge
# un tag explicite, résout son digest immuable (dépôt@sha256:...) et l'écrit
# dans le .env commun, ou dans le site.env d'un seul site WordPress. L'ancienne
# valeur est consignée dans <racine>/backups/image-changes.log (retour arrière).
# Ne redémarre rien : affiche la commande à lancer, après une sauvegarde.
#
# Usage :
#   scripts/platform-image.sh <racine> <VARIABLE> <image:tag>
#   scripts/platform-image.sh <racine> WORDPRESS_IMAGE <image:tag> --site <site>
#
# VARIABLE : CADDY_IMAGE, MARIADB_IMAGE, COUCHDB_IMAGE, WORDPRESS_IMAGE, WORDPRESS_CLI_IMAGE,
# RESTIC_IMAGE. ODOO_IMAGE et POSTGRES_IMAGE sont refusées : leur changement
# touche aux données (mise à niveau d'Odoo ou de PostgreSQL) et suit une
# procédure planifiée (platform/README.fr.md).
# Exemple : scripts/platform-image.sh /srv/docker CADDY_IMAGE caddy:2.10

LOG_PREFIX="platform-image"
# shellcheck source=lib/platform.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/platform.sh"

[[ $# -eq 3 || $# -eq 5 ]] || die "usage : scripts/platform-image.sh <racine> <VARIABLE> <image:tag> [--site <site>]"
platform_init "$1"
VAR="$2"
TAG="$3"

case "${VAR}" in
	CADDY_IMAGE | MARIADB_IMAGE | COUCHDB_IMAGE | WORDPRESS_IMAGE | WORDPRESS_CLI_IMAGE | RESTIC_IMAGE) ;;
	ODOO_IMAGE | POSTGRES_IMAGE)
		die "${VAR} : changement refusé ici (mise à niveau applicative ou de base, procédure planifiée)" ;;
	*) die "variable inconnue : ${VAR}" ;;
esac
[[ "${TAG}" == *:* && "${TAG}" != *@* ]] || die "tag explicite attendu (ex. caddy:2.10), pas « ${TAG} »"

TARGET="${ROOT}/.env"
SCOPE="commun"
if [[ $# -eq 5 ]]; then
	[[ "$4" == "--site" && "${VAR}" == "WORDPRESS_IMAGE" ]] || die "--site ne s'applique qu'à WORDPRESS_IMAGE"
	TARGET="$(site_env "$5")"
	[[ -f "${TARGET}" ]] || die "site inconnu : $5"
	SCOPE="site $5"
fi

log "téléchargement de ${TAG}"
docker pull -q "${TAG}" > /dev/null
repository="${TAG%:*}"
digest="$(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "${TAG}" \
	| grep -E "^(docker.io/(library/)?)?${repository}@sha256:[a-f0-9]{64}$" | head -n 1 || true)"
[[ -n "${digest}" ]] || die "digest introuvable pour ${TAG}"

old="$(get_var "${TARGET}" "${VAR}")"
if [[ "${old}" == "${digest}" ]]; then
	log "${VAR} (${SCOPE}) déjà à jour : ${digest}"
	exit 0
fi
set_var "${TARGET}" "${VAR}" "${digest}"
printf '%s\t%s\t%s\tancienne=%s\tnouvelle=%s\ttag=%s\n' \
	"$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${VAR}" "${SCOPE}" "${old:-vide}" "${digest}" "${TAG}" \
	>> "${ROOT}/backups/image-changes.log"
log "${VAR} (${SCOPE}) : ${old:-vide} -> ${digest}"
log "retour arrière possible : ancienne valeur dans ${ROOT}/backups/image-changes.log"

case "${VAR}" in
	CADDY_IMAGE) project="caddy" ;;
	MARIADB_IMAGE) project="mariadb" ;;
	COUCHDB_IMAGE) project="couchdb" ;;
	*) project="" ;;
esac
log "à appliquer après une sauvegarde (scripts/platform-backup.sh ${ROOT}) :"
if [[ -n "${project}" ]]; then
	log "  docker compose --env-file ${ROOT}/.env --project-name odoo-vps-${project} --file ${REPO_DIR}/platform/${project}/compose.yaml up -d --wait"
elif [[ "${VAR}" == "WORDPRESS_IMAGE" ]]; then
	log "  scripts/wordpress.sh ${ROOT} up${5:+ $5}"
else
	log "  rien à redémarrer : utilisée au prochain lancement ponctuel"
fi
