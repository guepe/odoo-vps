#!/usr/bin/env bash
set -euo pipefail

# Valide le socle préparé, sans démarrer de conteneur ni contacter le daemon.
# Compose doit être installé ; les images sont seulement des références.
# Usage : scripts/check-platform.sh /chemin/absolu/vers/la/racine

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
# shellcheck source=scripts/lib/i18n.sh
source "${REPO_DIR}/scripts/lib/i18n.sh"
if [[ $# -ne 1 || "$1" != /* || ! -d "$1" ]]; then
	{ msg check.usage; echo; } >&2
	exit 1
fi
PLATFORM_DIR="$(cd "$1" && pwd -P)"

# Pourquoi un fichier requis n'est pas utilisable : absent ou vide, ou illisible
# faute de droits sur un de ses dossiers (typiquement après une restauration
# faite avec un autre UID que celui de l'utilisateur courant).
file_problem() {
	local relative="${1#"${PLATFORM_DIR}"/}" dir="${PLATFORM_DIR}" part
	local -a parts
	if [[ "${relative}" == */* ]]; then
		IFS=/ read -ra parts <<< "${relative%/*}"
		for part in "${parts[@]}"; do
			dir="${dir}/${part}"
			if [[ -d "${dir}" && ! -x "${dir}" ]]; then
				msg check.illisible_acces "${dir}" "${dir}"
				echo
				return
			fi
		done
	fi
	if [[ -e "$1" && ! -r "$1" ]]; then
		msg check.illisible_droits "$1"
		echo
	else
		msg check.absent_ou_vide
		echo
	fi
}

for required in .env caddy/Caddyfile secrets/odoo/postgres_password secrets/odoo/odoo.conf secrets/mariadb/root_password; do
	if [[ ! -s "${PLATFORM_DIR}/${required}" ]]; then
		echo "[check-platform] $(msg check.fichier "$(file_problem "${PLATFORM_DIR}/${required}")" "${PLATFORM_DIR}/${required}")" >&2
		exit 1
	fi
done

for project in caddy odoo mariadb; do
	compose=(docker compose --env-file "${PLATFORM_DIR}/.env"
		--project-name "odoo-vps-${project}"
		--file "${REPO_DIR}/platform/${project}/compose.yaml")
	resolved_root="$("${compose[@]}" config --environment | sed -n 's/^PLATFORM_ROOT=//p')"
	if [[ "${resolved_root}" != "${PLATFORM_DIR}" ]]; then
		echo "[check-platform] $(msg check.racine_differente)" >&2
		exit 1
	fi
	"${compose[@]}" config --quiet
	images="$("${compose[@]}" config --images)"
	while IFS= read -r image; do
		if [[ ! "${image}" =~ ^([^[:space:]]+@)?sha256:[a-f0-9]{64}$ ]]; then
			echo "[check-platform] $(msg check.image_mutable "${project}")" >&2
			exit 1
		fi
	done <<< "${images}"
	echo "[check-platform] $(msg check.ok_images "${project}")"
done

# CouchDB (Obsidian) : facultatif, validé seulement si COUCHDB_IMAGE est renseigné.
couchdb_image="$(sed -n 's/^COUCHDB_IMAGE=//p' "${PLATFORM_DIR}/.env" | tail -n 1 | tr -d "'\"")"
if [[ -n "${couchdb_image}" ]]; then
	compose=(docker compose --env-file "${PLATFORM_DIR}/.env"
		--project-name odoo-vps-couchdb
		--file "${REPO_DIR}/platform/couchdb/compose.yaml")
	"${compose[@]}" config --quiet
	if [[ ! "${couchdb_image}" =~ ^([^[:space:]]+@)?sha256:[a-f0-9]{64}$ ]]; then
		echo "[check-platform] $(msg check.image_mutable couchdb)" >&2
		exit 1
	fi
	echo "[check-platform] $(msg check.ok_image couchdb)"
fi

# Copie S3 (platform/backup) : validée seulement si elle est configurée.
if [[ -s "${PLATFORM_DIR}/secrets/backup/restic_repository" ]]; then
	for required in restic_password aws_credentials; do
		if [[ ! -s "${PLATFORM_DIR}/secrets/backup/${required}" ]]; then
			echo "[check-platform] $(msg check.backup_fichier "$(file_problem "${PLATFORM_DIR}/secrets/backup/${required}")" "${PLATFORM_DIR}/secrets/backup/${required}")" >&2
			exit 1
		fi
	done
	compose=(docker compose --env-file "${PLATFORM_DIR}/.env"
		--project-name odoo-vps-backup
		--file "${REPO_DIR}/platform/backup/compose.yaml")
	"${compose[@]}" config --quiet
	image="$("${compose[@]}" config --images)"
	if [[ ! "${image}" =~ ^([^[:space:]]+@)?sha256:[a-f0-9]{64}$ ]]; then
		echo "[check-platform] $(msg check.image_mutable backup)" >&2
		exit 1
	fi
	echo "[check-platform] $(msg check.ok_image backup)"
fi

# Sites WordPress (scripts/wordpress.sh) : un projet par dossier de site.
for site_env in "${PLATFORM_DIR}"/wordpress/*/site.env; do
	[[ -f "${site_env}" ]] || continue
	site="$(basename "$(dirname "${site_env}")")"
	if [[ ! -s "${PLATFORM_DIR}/secrets/wordpress/${site}/db_password" ]]; then
		echo "[check-platform] $(msg check.site_secret "${site}" "$(file_problem "${PLATFORM_DIR}/secrets/wordpress/${site}/db_password")" "${PLATFORM_DIR}/secrets/wordpress/${site}/db_password")" >&2
		exit 1
	fi
	compose=(docker compose --env-file "${PLATFORM_DIR}/.env" --env-file "${site_env}"
		--project-name "odoo-vps-wp-${site}"
		--file "${REPO_DIR}/platform/wordpress/compose.yaml")
	"${compose[@]}" config --quiet
	# --profiles cli : vérifie aussi l'image WP-CLI.
	images="$("${compose[@]}" --profile cli config --images)"
	while IFS= read -r image; do
		if [[ ! "${image}" =~ ^([^[:space:]]+@)?sha256:[a-f0-9]{64}$ ]]; then
			echo "[check-platform] $(msg check.image_mutable "wp-${site}")" >&2
			exit 1
		fi
	done <<< "${images}"
	echo "[check-platform] $(msg check.ok_images "wp-${site}")"
done

echo "[check-platform] $(msg check.fin)"
