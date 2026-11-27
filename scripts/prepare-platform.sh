#!/usr/bin/env bash
set -euo pipefail

# Prépare uniquement des répertoires et exemples de configuration.
# Aucun appel Docker, réseau, SSH, sudo ou copie des données existantes.
# Usage : scripts/prepare-platform.sh /chemin/absolu/vers/la/racine
# Idempotent : aucun fichier existant n'est remplacé, aucun secret généré.

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"

if [[ $# -ne 1 || "$1" != /* || "$1" == *"'"* || "$1" == *'$'* || "$1" == *$'\n'* || "$1" == *$'\r'* ]]; then
	echo "Usage : scripts/prepare-platform.sh /chemin/absolu/vers/la/racine" >&2
	exit 1
fi

umask 077
mkdir -p "$1"
PLATFORM_DIR="$(cd "$1" && pwd -P)"
if [[ "${PLATFORM_DIR}" == / ]]; then
	echo "[prepare-platform] la racine du système n'est pas une destination valide" >&2
	exit 1
fi

# Vérifie aussi le chemin résolu (p. ex. parent accessible par un lien).
if [[ "${PLATFORM_DIR}" == *"'"* || "${PLATFORM_DIR}" == *'$'* || "${PLATFORM_DIR}" == *$'\n'* || "${PLATFORM_DIR}" == *$'\r'* ]]; then
	echo "[prepare-platform] chemin incompatible avec le fichier .env" >&2
	exit 1
fi

for directory in \
	caddy/data caddy/config caddy/sites \
	odoo/addons odoo/filestore odoo/postgres \
	mariadb/data couchdb/data couchdb/local.d wordpress backups \
	secrets/odoo secrets/mariadb secrets/wordpress secrets/backup secrets/monitor; do
	mkdir -p "${PLATFORM_DIR}/${directory}"
done
# Les secrets restent privés même si le dossier existait déjà. Pas de chmod
# récursif : les fichiers applicatifs gardent leurs propriétaires et modes.
for directory in secrets secrets/odoo secrets/mariadb secrets/wordpress secrets/backup secrets/monitor; do
	chmod 700 "${PLATFORM_DIR}/${directory}"
done

if [[ ! -e "${PLATFORM_DIR}/.env" && ! -L "${PLATFORM_DIR}/.env" ]]; then
	{
		printf "PLATFORM_ROOT='%s'\n" "${PLATFORM_DIR}"
		sed '/^PLATFORM_ROOT=/d' "${REPO_DIR}/platform/.env.example"
	} > "${PLATFORM_DIR}/.env"
fi

if [[ ! -e "${PLATFORM_DIR}/caddy/Caddyfile" && ! -L "${PLATFORM_DIR}/caddy/Caddyfile" ]]; then
	cp "${REPO_DIR}/platform/caddy/Caddyfile.example" "${PLATFORM_DIR}/caddy/Caddyfile"
fi

echo "[prepare-platform] arborescence préparée : ${PLATFORM_DIR}"
echo "[prepare-platform] aucun service démarré ; images et secrets à fournir avant utilisation"
