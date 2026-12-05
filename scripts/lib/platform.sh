# shellcheck shell=bash
# Fonctions communes aux scripts de la plateforme /srv/docker
# (wordpress.sh, platform-backup.sh, platform-fetch.sh,
# platform-restore-test.sh, platform-monitor.sh). Chargé par `source`, ne
# s'exécute pas seul.
#
# Le script appelant définit LOG_PREFIX puis appelle
# `platform_init "<racine>"`, qui fixe ROOT (chemin absolu résolu) et
# REPO_DIR. Les fichiers .env et site.env sont lus, jamais exécutés.

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"

# L'environnement ambiant ne doit changer ni les chemins, ni les noms, ni les
# images : seules les valeurs des fichiers de la plateforme comptent.
unset PLATFORM_ROOT WP_SITE WP_DB_NAME WP_DB_USER WP_TABLE_PREFIX WP_DOMAINS \
	ODOO_IMAGE POSTGRES_IMAGE CADDY_IMAGE MARIADB_IMAGE COUCHDB_IMAGE WORDPRESS_IMAGE \
	WORDPRESS_CLI_IMAGE RESTIC_IMAGE POSTGRES_DB POSTGRES_USER ODOO_DB \
	COMPOSE_PROJECT_NAME COMPOSE_FILE COMPOSE_PROFILES COMPOSE_ENV_FILES

log() {
	echo "[${LOG_PREFIX}] $*" >&2
}

die() {
	log "$*"
	exit 1
}

# Valeur libre à écrire dans un journal à tabulations (backups/*.log) : tabulation, CR et LF
# deviennent des espaces, pour qu'aucune valeur (nom issu d'un ensemble, détail) n'ajoute
# un champ ou une ligne. Seule la copie écrite dans le journal est modifiée.
journal_field() {
	local value="$1"
	printf '%s' "${value//[$'\t\r\n']/ }"
}

# Lit KEY=valeur (dernière occurrence, apostrophes/guillemets retirés).
get_var() {
	local value
	value="$(sed -n "s/^$2=//p" "$1" 2> /dev/null | tail -n 1)"
	value="${value#\'}"
	value="${value%\'}"
	value="${value#\"}"
	printf '%s\n' "${value%\"}"
}

set_var() {
	local file="$1" key="$2" value="$3"
	if grep -q "^${key}=" "${file}"; then
		sed -i.bak "s#^${key}=.*#${key}=${value}#" "${file}"
		rm -f "${file}.bak"
	else
		printf '%s=%s\n' "${key}" "${value}" >> "${file}"
	fi
}

platform_init() {
	[[ "${1:-}" == /* && -d "${1:-}" ]] \
		|| die "racine invalide : '${1:-}' (chemin absolu d'une racine préparée)"
	ROOT="$(cd "$1" && pwd -P)"
	[[ -f "${ROOT}/.env" ]] || die "${ROOT}/.env absent (voir scripts/prepare-platform.sh)"
	[[ "$(get_var "${ROOT}/.env" PLATFORM_ROOT)" == "${ROOT}" ]] \
		|| die "PLATFORM_ROOT de ${ROOT}/.env ne correspond pas à la racine donnée"
}

# Valeur du .env commun.
env_var() {
	get_var "${ROOT}/.env" "$1"
}

platform_compose() {
	local project="$1"
	shift
	docker compose --env-file "${ROOT}/.env" --project-name "odoo-vps-${project}" \
		--file "${REPO_DIR}/platform/${project}/compose.yaml" "$@"
}

require_docker() {
	docker info > /dev/null 2>&1 || die "moteur Docker injoignable"
}

# Image présente sur ce serveur ? La plateforme ne télécharge jamais rien
# (pull_policy: never) : une image supprimée par un nettoyage Docker
# (`docker image prune -a`, `docker system prune -a`) casse la tâche qui
# l'utilise, typiquement restic ou WP-CLI, qui ne tournent pas en permanence.
image_present() {
	docker image inspect "$1" > /dev/null 2>&1
}

# Comment récupérer une image absente, à l'identique.
image_fix_hint() {
	if [[ "$1" == sha256:* ]]; then
		echo "image locale (non téléchargeable) : la recharger depuis une sauvegarde --images (docker image load) ou la reconstruire"
	else
		echo "la récupérer à l'identique : docker pull $1"
	fi
}

# Copie S3 configurée ?
s3_configured() {
	[[ -s "${ROOT}/secrets/backup/restic_repository" ]]
}

is_running() {
	platform_compose "$1" ps --status running --services 2> /dev/null | grep -qx "$2"
}

# Attend qu'un service en marche soit sain (healthcheck), 60 s au plus.
# Retourne 1 s'il n'est pas démarré ou pas sain à temps.
wait_healthy() {
	local project="$1" service="$2" attempt health
	for attempt in $(seq 1 30); do
		is_running "${project}" "${service}" || return 1
		health="$(platform_compose "${project}" ps --format '{{.Health}}' "${service}" 2> /dev/null)"
		[[ "${health}" == "healthy" || -z "${health}" ]] && return 0
		[[ "${attempt}" -eq 1 ]] && log "attente de ${service} (${project})…"
		sleep 2
	done
	return 1
}

# Données PostgreSQL d'Odoo présentes ? Le datadir (uid 999, mode 700) est
# illisible pour l'utilisateur : illisible veut dire initialisé, jamais vide.
pg_has_data() {
	local dir="${ROOT}/odoo/postgres"
	[[ -f "${dir}/PG_VERSION" ]] || [[ -d "${dir}" && ! -r "${dir}" ]]
}

# Données MariaDB présentes ? Même règle : le dossier appartient à l'utilisateur
# du conteneur, illisible veut dire initialisé.
maria_has_data() {
	local dir="${ROOT}/mariadb/data"
	[[ -f "${dir}/ibdata1" || -d "${dir}/mysql" ]] || [[ -d "${dir}" && ! -r "${dir}" ]]
}

# Données CouchDB (Obsidian) présentes ? Même règle que PostgreSQL : le dossier
# appartient à l'utilisateur du conteneur, illisible veut dire initialisé.
couchdb_has_data() {
	local dir="${ROOT}/couchdb/data"
	[[ -f "${dir}/_dbs.couch" || -f "${dir}/_nodes.couch" ]] || [[ -d "${dir}" && ! -r "${dir}" ]]
}

# Date (secondes epoch) d'un identifiant d'ensemble AAAAMMJJTHHMMSSZ (UTC),
# avec GNU date ou BSD date ; 0 si illisible.
set_epoch() {
	date -u -d "${1:0:4}-${1:4:2}-${1:6:2}T${1:9:2}:${1:11:2}:${1:13:2}Z" +%s 2> /dev/null \
		|| date -u -j -f '%Y%m%dT%H%M%SZ' "$1" +%s 2> /dev/null || echo 0
}

# Date de dernière modification d'un fichier (GNU stat ou BSD stat).
file_mtime() {
	stat -c %Y "$1" 2> /dev/null || stat -f %m "$1"
}

# --- Sites WordPress ---

site_env() { echo "${ROOT}/wordpress/$1/site.env"; }
site_secret() { echo "${ROOT}/secrets/wordpress/$1/db_password"; }
db_identifier() { echo "wp_${1//-/_}"; }

all_sites() {
	local env_file
	for env_file in "${ROOT}"/wordpress/*/site.env; do
		[[ -f "${env_file}" ]] || continue
		basename "$(dirname "${env_file}")"
	done
}

wp_compose() {
	local site="$1"
	shift
	docker compose --env-file "${ROOT}/.env" --env-file "$(site_env "${site}")" \
		--project-name "odoo-vps-wp-${site}" \
		--file "${REPO_DIR}/platform/wordpress/compose.yaml" "$@"
}

# Image WordPress effective d'un site (surcharge du site.env, sinon commune).
site_image() {
	local image
	image="$(get_var "$(site_env "$1")" WORDPRESS_IMAGE)"
	[[ -n "${image}" ]] || image="$(env_var WORDPRESS_IMAGE)"
	echo "${image}"
}

# SQL en root MariaDB : secret lu dans le conteneur, SQL sur l'entrée standard.
# shellcheck disable=SC2016
mariadb_root() {
	platform_compose mariadb exec -T mariadb sh -c \
		'MYSQL_PWD="$(cat /run/secrets/mariadb_root_password)" exec mariadb -uroot "$@"' sh "$@"
}

# Outils root sans réseau, dans l'image Caddy (Alpine, déjà présente et
# figée) : lisent ou suppriment les fichiers des conteneurs (uid 100,
# www-data, mysql, root) sans sudo.
tool_image() {
	local image
	image="$(env_var CADDY_IMAGE)"
	[[ -n "${image}" ]] || die "CADDY_IMAGE vide : nécessaire pour manipuler les fichiers des conteneurs"
	echo "${image}"
}

# Archive tar d'un dossier (sur la sortie <fichier>).
root_tar() {
	local source="$1" output="$2"
	docker run --rm --pull never --network none --entrypoint tar \
		-v "${source}:/source:ro" "$(tool_image)" -cf - -C /source . > "${output}"
}

# Supprime un dossier et tout son contenu, quels qu'en soient les propriétaires.
root_remove() {
	local target="$1"
	[[ -e "${target}" ]] || return 0
	docker run --rm --pull never --network none --entrypoint rm \
		-v "$(dirname "${target}"):/parent" "$(tool_image)" -rf "/parent/$(basename "${target}")"
}

# mariadb-dump en root, même principe que mariadb_root (sortie standard).
# shellcheck disable=SC2016
mariadb_root_dump() {
	platform_compose mariadb exec -T mariadb sh -c \
		'MYSQL_PWD="$(cat /run/secrets/mariadb_root_password)" exec mariadb-dump -uroot "$@"' sh "$@"
}

# Empreinte SHA-256 (sha256sum sous Linux, shasum ailleurs), même format.
sha256_tool() {
	if command -v sha256sum > /dev/null 2>&1; then
		echo "sha256sum"
	else
		echo "shasum -a 256"
	fi
}
