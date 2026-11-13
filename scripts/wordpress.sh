#!/usr/bin/env bash
# Les commandes passées aux conteneurs (sh -c '...') utilisent volontairement
# des apostrophes : leurs $VARIABLES sont évaluées dans le conteneur.
# shellcheck disable=SC2016
set -euo pipefail

# Sites WordPress de la plateforme /srv/docker (voir platform/README.md).
# Un projet Compose par site (odoo-vps-wp-<site>, modèle
# platform/wordpress/compose.yaml), une base et un utilisateur dédiés par site
# dans la MariaDB partagée, servi par Caddy.
#
# Usage : scripts/wordpress.sh <racine> <commande> ...
#   add <site> <domaine> [autres domaines...]
#       crée le site (ou met à jour ses domaines), sa base, son utilisateur,
#       son secret, le démarre et recharge Caddy
#   up [<site>]
#       (re)démarre un site ou tous, revérifie base/utilisateur, recharge Caddy
#   import <site> <dump.sql[.gz]> <archive.tar[.gz]>
#       remplace la base et les fichiers du site par ceux d'un site existant
#   wp <site> <commande wp-cli...>
#       lance WP-CLI sur le site (ex. : wp blog plugin list)
#   list
#       sites, domaines, base, état des conteneurs
#
# <racine> : chemin absolu préparé par scripts/prepare-platform.sh.
# <site> : minuscules, chiffres, tirets (ex. ph-delaval) ; base et
# utilisateur MariaDB : wp_<site> avec les tirets remplacés par « _ ».
# Prérequis : réseaux (scripts/platform-networks.sh) et MariaDB démarrée.
# add et up sont idempotents ; import écrase la base et les fichiers du site.

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"

# L'environnement ambiant ne doit pas changer les chemins ni les noms.
unset PLATFORM_ROOT WP_SITE WP_DB_NAME WP_DB_USER WP_TABLE_PREFIX WP_DOMAINS \
	WORDPRESS_IMAGE WORDPRESS_CLI_IMAGE COMPOSE_PROJECT_NAME COMPOSE_FILE \
	COMPOSE_PROFILES COMPOSE_ENV_FILES

usage() {
	sed -n '/^# Usage/,/^# add et up/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' >&2
	exit 1
}

log() {
	echo "[wordpress] $*" >&2
}

die() {
	log "$*"
	exit 1
}

[[ $# -ge 2 ]] || usage
[[ "$1" == /* && -d "$1" ]] || die "racine invalide : '$1' (chemin absolu d'une racine préparée)"
ROOT="$(cd "$1" && pwd -P)"
shift
[[ -f "${ROOT}/.env" ]] || die "${ROOT}/.env absent (voir scripts/prepare-platform.sh)"

# Lit KEY=valeur sans exécuter le fichier (il n'est jamais « sourcé »).
get_var() {
	local value
	value="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"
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

[[ "$(get_var "${ROOT}/.env" PLATFORM_ROOT)" == "${ROOT}" ]] \
	|| die "PLATFORM_ROOT de ${ROOT}/.env ne correspond pas à la racine donnée"

check_site_name() {
	[[ "$1" =~ ^[a-z0-9][a-z0-9-]{0,39}$ && "$1" != *- ]] \
		|| die "nom de site invalide : '$1' (minuscules, chiffres, tirets ; 40 caractères max)"
}

site_dir() { echo "${ROOT}/wordpress/$1"; }
site_env() { echo "${ROOT}/wordpress/$1/site.env"; }
site_secret() { echo "${ROOT}/secrets/wordpress/$1/db_password"; }
db_identifier() { echo "wp_${1//-/_}"; }

require_site() {
	check_site_name "$1"
	[[ -f "$(site_env "$1")" ]] || die "site inconnu : '$1' (voir : list)"
}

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

platform_compose() {
	local project="$1"
	shift
	docker compose --env-file "${ROOT}/.env" --project-name "odoo-vps-${project}" \
		--file "${REPO_DIR}/platform/${project}/compose.yaml" "$@"
}

is_running() {
	platform_compose "$1" ps --status running --services 2> /dev/null | grep -qx "$2"
}

# SQL exécuté en root MariaDB (secret lu dans le conteneur, jamais sur la
# ligne de commande). Le SQL arrive par l'entrée standard.
mariadb_root() {
	platform_compose mariadb exec -T mariadb sh -c \
		'MYSQL_PWD="$(cat /run/secrets/mariadb_root_password)" exec mariadb -uroot'
}

require_mariadb() {
	is_running mariadb mariadb \
		|| die "MariaDB n'est pas démarrée (projet odoo-vps-mariadb, voir platform/README.md)"
}

# Base et utilisateur du site : création idempotente, mot de passe resynchronisé
# avec le secret, droits limités à sa base (ni root, ni GRANT OPTION).
ensure_database() {
	local site="$1" db password
	db="$(db_identifier "${site}")"
	password="$(cat "$(site_secret "${site}")")"
	[[ "${password}" =~ ^[A-Za-z0-9]+$ ]] || die "secret de ${site} : caractères alphanumériques attendus"
	mariadb_root <<-EOF
		CREATE DATABASE IF NOT EXISTS \`${db}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
		CREATE USER IF NOT EXISTS '${db}'@'%' IDENTIFIED BY '${password}';
		ALTER USER '${db}'@'%' IDENTIFIED BY '${password}';
		GRANT ALL PRIVILEGES ON \`${db}\`.* TO '${db}'@'%';
	EOF
}

write_caddy_snippet() {
	local site="$1" domains
	domains="$(get_var "$(site_env "${site}")" WP_DOMAINS)"
	cat > "${ROOT}/caddy/sites/${site}.caddy" <<-EOF
		# Généré par scripts/wordpress.sh (site ${site}). Ne pas modifier à la main :
		# changer les domaines avec « scripts/wordpress.sh <racine> add ${site} <domaines> ».
		${domains// /, } {
		    reverse_proxy wp-${site}:80
		}
	EOF
}

reload_caddy() {
	if ! grep -q '^import /etc/caddy/sites/\*\.caddy' "${ROOT}/caddy/Caddyfile"; then
		log "ATTENTION : ${ROOT}/caddy/Caddyfile n'importe pas /etc/caddy/sites/*.caddy (voir platform/caddy/Caddyfile.example)"
	fi
	if is_running caddy caddy; then
		local output
		output="$(platform_compose caddy exec -T caddy caddy reload --config /etc/caddy/Caddyfile 2>&1)" \
			|| die "échec du rechargement de Caddy : ${output}"
		log "Caddy rechargé"
	else
		log "Caddy non démarré : la configuration des sites sera lue à son démarrage"
	fi
}

start_site() {
	local site="$1"
	ensure_database "${site}"
	write_caddy_snippet "${site}"
	log "démarrage de ${site}"
	wp_compose "${site}" up -d --wait wordpress
}

cmd_add() {
	[[ $# -ge 2 ]] || usage
	local site="$1"
	shift
	check_site_name "${site}"
	local env_file secret db
	env_file="$(site_env "${site}")"
	secret="$(site_secret "${site}")"
	db="$(db_identifier "${site}")"
	mkdir -p "$(site_dir "${site}")/html" "${ROOT}/caddy/sites"
	(umask 077 && mkdir -p "$(dirname "${secret}")")

	if [[ -f "${env_file}" ]]; then
		log "site ${site} existant : domaines mis à jour ($*)"
		set_var "${env_file}" WP_DOMAINS "$*"
	else
		log "création du site ${site} ($*)"
		cat > "${env_file}" <<-EOF
			# Site WordPress ${site} (paramètres non secrets), créé par scripts/wordpress.sh.
			WP_SITE=${site}
			WP_DB_NAME=${db}
			WP_DB_USER=${db}
			# Préfixe des tables : ajusté automatiquement par « import ».
			WP_TABLE_PREFIX=wp_
			# Domaines servis par Caddy, séparés par des espaces (le premier sert
			# aux contrôles). Préfixe http:// pour un test local sans HTTPS.
			WP_DOMAINS=$*
			# Optionnel : image PHP/Apache propre à ce site (référence immuable).
			#WORDPRESS_IMAGE=
		EOF
	fi

	# Lisible dans le conteneur par www-data (fichier monté tel quel) ; sur
	# l'hôte, protégé par les dossiers secrets/ en mode 700.
	if [[ ! -s "${secret}" ]]; then
		(umask 077 && openssl rand -hex 32 > "${secret}")
		chmod 444 "${secret}"
		log "secret de base créé : ${secret}"
	fi

	require_mariadb
	start_site "${site}"
	reload_caddy
	log "site ${site} prêt : base ${db}. Nouveau site : terminer l'installation dans le navigateur ;"
	log "site existant : scripts/wordpress.sh ${ROOT} import ${site} <dump> <archive>"
}

cmd_up() {
	local sites
	if [[ $# -ge 1 ]]; then
		require_site "$1"
		sites="$1"
	else
		sites="$(all_sites)"
	fi
	[[ -n "${sites}" ]] || { log "aucun site WordPress"; return 0; }
	require_mariadb
	local site
	for site in ${sites}; do
		start_site "${site}"
	done
	reload_caddy
}

cmd_import() {
	[[ $# -eq 3 ]] || usage
	local site="$1" dump="$2" archive="$3"
	require_site "${site}"
	[[ -f "${dump}" ]] || die "dump introuvable : ${dump}"
	[[ -f "${archive}" ]] || die "archive introuvable : ${archive}"
	require_mariadb

	local reader=(cat)
	[[ "${dump}" == *.gz ]] && reader=(gunzip -c)

	# Le préfixe des tables doit être celui du site d'origine.
	local prefix
	prefix="$("${reader[@]}" "${dump}" | grep -m1 -oE 'CREATE TABLE `[A-Za-z0-9_]*options`' \
		| sed -E 's/CREATE TABLE `(.*)options`/\1/' || true)"
	if [[ -n "${prefix}" ]]; then
		log "préfixe des tables détecté : ${prefix}"
		set_var "$(site_env "${site}")" WP_TABLE_PREFIX "${prefix}"
	else
		log "préfixe non détecté : $(get_var "$(site_env "${site}")" WP_TABLE_PREFIX) conservé"
	fi
	if "${reader[@]}" "${dump}" | grep -qiE 'ENGINE=(MyISAM|Aria)'; then
		log "ATTENTION : tables non transactionnelles (MyISAM/Aria) dans le dump"
	fi

	log "arrêt de WordPress pendant l'import"
	wp_compose "${site}" stop wordpress

	local db password
	db="$(db_identifier "${site}")"
	password="$(cat "$(site_secret "${site}")")"
	log "base ${db} recréée à vide"
	mariadb_root <<-EOF
		DROP DATABASE IF EXISTS \`${db}\`;
		CREATE DATABASE \`${db}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
		GRANT ALL PRIVILEGES ON \`${db}\`.* TO '${db}'@'%';
	EOF

	# Chargé avec l'utilisateur du site, pas root : le dump ne peut agir que
	# sur sa base. Retirés : CREATE DATABASE / USE (dump multi-bases) et les
	# DEFINER (comptes de l'ancien hébergeur, refusés sans droits root).
	# Mot de passe transmis par l'environnement (-e sans valeur), jamais en
	# argument visible.
	log "import de la base (${dump})"
	"${reader[@]}" "${dump}" \
		| sed -E -e '/^(CREATE DATABASE|USE) /d' -e 's/DEFINER=`[^`]*`@`[^`]*`//g' \
		| MYSQL_PWD="${password}" platform_compose mariadb exec -T -e MYSQL_PWD mariadb \
			mariadb -u "${db}" "${db}"

	# Fichiers : extraits dans un conteneur (root), pour remettre www-data
	# propriétaire sans sudo. Archive d'un site complet (wp-includes trouvé
	# sur 3 niveaux, ex. public_html/) : tout le site est repris, versions
	# comprises, sauf wp-config.php (celui de la plateforme, sans les
	# identifiants de l'ancien hébergeur). Sinon : wp-content seul.
	local archive_abs
	archive_abs="$(cd "$(dirname "${archive}")" && pwd -P)/$(basename "${archive}")"
	log "import des fichiers (${archive})"
	wp_compose "${site}" run --rm --no-deps -T --user 0 \
		-v "${archive_abs}:/import/archive:ro" --entrypoint sh wordpress -c '
			set -e
			mkdir -p /tmp/import
			tar -xf /import/archive -C /tmp/import
			version="$(find /tmp/import -maxdepth 4 -path "*/wp-includes/version.php" | head -n 1)"
			if [ -n "$version" ]; then
				src="$(dirname "$(dirname "$version")")"
				echo "[wordpress] site complet trouvé : ${src#/tmp/import}" >&2
				find /var/www/html -mindepth 1 -maxdepth 1 ! -name wp-config.php -exec rm -rf {} +
				(cd "$src" && tar -cf - --exclude=./wp-config.php .) | tar -xf - -C /var/www/html
			else
				src="$(find /tmp/import -maxdepth 3 -type d -name wp-content | head -n 1)"
				[ -n "$src" ] || src=/tmp/import
				echo "[wordpress] wp-content seul : ${src#/tmp/import}" >&2
				rm -rf /var/www/html/wp-content
				cp -a "$src" /var/www/html/wp-content
			fi
			chown -R www-data:www-data /var/www/html
			for file in /var/www/html/.user.ini /var/www/html/.htaccess; do
				if [ -f "$file" ] && grep -qE "auto_prepend_file|/home/|/var/www/vhosts/" "$file"; then
					echo "[wordpress] ATTENTION : chemin de l ancien hébergeur dans ${file#/var/www/html/} (à vérifier)" >&2
				fi
			done'

	log "redémarrage du site"
	wp_compose "${site}" up -d --wait wordpress
	log "import terminé. Si le domaine change (simulation d'abord avec --dry-run) :"
	log "  scripts/wordpress.sh ${ROOT} wp ${site} search-replace 'https://ancien' 'https://nouveau' --skip-columns=guid"
}

cmd_wp() {
	[[ $# -ge 2 ]] || usage
	local site="$1"
	shift
	require_site "${site}"
	wp_compose "${site}" --profile cli run --rm cli wp "$@"
}

cmd_list() {
	local site found=0
	for site in $(all_sites); do
		found=1
		echo "${site}  base: $(db_identifier "${site}")  domaines: $(get_var "$(site_env "${site}")" WP_DOMAINS)"
		wp_compose "${site}" ps --format '{{.Service}}: {{.State}}' 2> /dev/null | sed 's/^/    /' || true
	done
	[[ "${found}" -eq 1 ]] || echo "aucun site WordPress"
}

command="$1"
shift
case "${command}" in
	add) cmd_add "$@" ;;
	up) cmd_up "$@" ;;
	import) cmd_import "$@" ;;
	wp) cmd_wp "$@" ;;
	list) cmd_list ;;
	*) usage ;;
esac
