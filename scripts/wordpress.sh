#!/usr/bin/env bash
# Les commandes passées aux conteneurs (sh -c '...') utilisent volontairement
# des apostrophes : leurs $VARIABLES sont évaluées dans le conteneur.
# mariadb_root reçoit son SQL par l'entrée standard, souvent sans argument.
# shellcheck disable=SC2016,SC2119
set -euo pipefail

# Sites WordPress de la plateforme /srv/docker (voir platform/README.fr.md).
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
#   import <site> <dump.sql[.gz|.bz2|.xz]> <archive.tar[.gz|.bz2|.xz]>
#       remplace la base et les fichiers du site par ceux d'un site existant
#   wp <site> <commande wp-cli...>
#       lance WP-CLI sur le site (ex. : wp blog plugin list)
#   list
#       sites, domaines, base, état des conteneurs
#   remove <site> [--confirm=<site>]
#       supprime le site après l'avoir sauvegardé dans
#       <racine>/backups/removed-<site>-<date>/ ; demande de retaper son nom
#       (ou --confirm=<site> pour un usage non interactif)
#
# <racine> : chemin absolu préparé par scripts/prepare-platform.sh.
# <site> : minuscules, chiffres, tirets (ex. my-blog) ; base et
# utilisateur MariaDB : wp_<site> avec les tirets remplacés par « _ ».
# Prérequis : réseaux (scripts/platform-networks.sh) et MariaDB démarrée.
# add et up sont idempotents ; import écrase la base et les fichiers du site ;
# remove est irréversible hors de sa sauvegarde.

LOG_PREFIX="wordpress"
# shellcheck source=lib/platform.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/platform.sh"

usage() {
	sed -n '/^# Usage/,/^# add et up/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' >&2
	exit 1
}

[[ $# -ge 2 ]] || usage
platform_init "$1"
shift

check_site_name() {
	[[ "$1" =~ ^[a-z0-9][a-z0-9-]{0,39}$ && "$1" != *- ]] \
		|| die "nom de site invalide : '$1' (minuscules, chiffres, tirets ; 40 caractères max)"
}

site_dir() { echo "${ROOT}/wordpress/$1"; }

require_site() {
	check_site_name "$1"
	[[ -f "$(site_env "$1")" ]] || die "site inconnu : '$1' (voir : list)"
}

require_mariadb() {
	is_running mariadb mariadb \
		|| die "MariaDB n'est pas démarrée (projet odoo-vps-mariadb, voir platform/README.fr.md)"
	wait_healthy mariadb mariadb || die "MariaDB démarrée mais pas prête après 60 s"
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

# Domaine valide pour Caddy : [http(s)://]nom[:port], sans chemin. Une
# barre oblique finale est retirée ; un chemin est refusé (pour Caddy, une
# adresse avec chemin ne vaut que pour ce chemin exact : les autres pages
# partiraient vers la règle par défaut, par exemple Odoo).
normalize_domain() {
	local domain="${1%/}" host
	host="${domain#http://}"
	host="${host#https://}"
	[[ "${host}" =~ ^[A-Za-z0-9.-]+(:[0-9]+)?$ ]] \
		|| die "domaine invalide : '$1' (attendu : nom[:port], éventuellement précédé de http:// ou https://, sans chemin)"
	echo "${domain}"
}

write_caddy_snippet() {
	local site="$1" domains="" domain
	# Normalisé ici aussi : un simple « up » répare un site.env plus ancien.
	for domain in $(get_var "$(site_env "${site}")" WP_DOMAINS); do
		domains="${domains:+${domains} }$(normalize_domain "${domain}")"
	done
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
	# Domaines vérifiés et normalisés avant toute écriture.
	local normalized=() domain
	for domain in "$@"; do
		normalized+=("$(normalize_domain "${domain}")") || exit 1
	done
	set -- "${normalized[@]}"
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

# Commande qui lit un fichier décompressé, choisie d'après ses premiers octets
# (pas son extension) : brut, gzip, bzip2 ou xz. Le zip est refusé.
decompressor() {
	local magic command
	magic="$(head -c 6 "$1" | od -An -tx1 | tr -d ' \n')"
	case "${magic}" in
		1f8b*) command="gzip -dc" ;;
		425a68*) command="bzip2 -dc" ;;
		fd377a585a00*) command="xz -dc" ;;
		504b0304*) die "$1 : zip non pris en charge ; convertir : unzip site.zip -d site && tar -czf site.tar.gz -C site ." ;;
		*) command="cat" ;;
	esac
	command -v "${command%% *}" > /dev/null || die "$1 : ${command%% *} absent sur ce serveur (apt install ${command%% *})"
	echo "${command}"
}

cmd_import() {
	[[ $# -eq 3 ]] || usage
	local site="$1" dump="$2" archive="$3"
	require_site "${site}"
	[[ -f "${dump}" ]] || die "dump introuvable : ${dump}"
	[[ -f "${archive}" ]] || die "archive introuvable : ${archive}"

	# Formats vérifiés AVANT toute action sur le site : un fichier illisible ne
	# doit jamais conduire à vider sa base.
	# `|| exit 1` : un die dans $(...) ne quitte que le sous-shell.
	local reader areader signature command
	command="$(decompressor "${dump}")" || exit 1
	read -ra reader <<< "${command}"
	command="$(decompressor "${archive}")" || exit 1
	read -ra areader <<< "${command}"
	signature="$({ "${reader[@]}" "${dump}" 2> /dev/null || true; } | head -c 4096 | tr -dc '\0' | wc -c | tr -d ' ')"
	[[ "${signature}" == "0" ]] || die "${dump} : ne ressemble pas à un dump SQL (contenu binaire après décompression)"
	signature="$({ "${areader[@]}" "${archive}" 2> /dev/null || true; } | head -c 263 | tail -c 6 | tr -d '\0 ')"
	[[ "${signature}" == "ustar" ]] || die "${archive} : pas une archive tar (.tar, .tar.gz, .tar.bz2, .tar.xz)"
	log "formats reconnus : dump (${reader[*]}), archive (${areader[*]})"
	require_mariadb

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
	# L'archive est décompressée ici et transmise en tar brut par l'entrée
	# standard : l'image WordPress n'a pas à connaître bzip2 ou xz.
	log "import des fichiers (${archive})"
	"${areader[@]}" "${archive}" | wp_compose "${site}" run --rm --no-deps -T --user 0 \
		--entrypoint sh wordpress -c '
			set -e
			mkdir -p /tmp/import
			tar -xf - -C /tmp/import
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

cmd_remove() {
	[[ $# -ge 1 && $# -le 2 ]] || usage
	local site="$1" answer=""
	require_site "${site}"
	if [[ $# -eq 2 ]]; then
		[[ "$2" == --confirm=* ]] || usage
		answer="${2#--confirm=}"
	elif [[ -t 0 ]]; then
		read -r -p "Supprimer définitivement le site ${site} ? Retaper son nom pour confirmer : " answer
	else
		die "confirmation requise : lancer dans un terminal, ou ajouter --confirm=${site}"
	fi
	[[ "${answer}" == "${site}" ]] || die "confirmation incorrecte : rien n'a été supprimé"
	require_mariadb

	# 1. Sauvegarde complète du site AVANT toute suppression (set -e : si elle
	# échoue, rien n'est supprimé). Hors des ensembles de la plateforme : ni
	# purgée par la rotation, ni prise par « latest ».
	local db keep
	db="$(db_identifier "${site}")"
	keep="${ROOT}/backups/removed-${site}-$(date -u +%Y%m%dT%H%M%SZ)"
	(umask 077 && mkdir -p "${keep}")
	log "sauvegarde du site dans ${keep}"
	mariadb_root_dump --single-transaction --quick --routines --events --triggers \
		--default-character-set=utf8mb4 "${db}" > "${keep}/db.sql"
	mariadb_root -N -e "SHOW CREATE USER '${db}'@'%'; SHOW GRANTS FOR '${db}'@'%'" \
		| sed 's/$/;/' > "${keep}/grants.sql"
	root_tar "$(site_dir "${site}")/html" "${keep}/html.tar"
	cp "$(site_env "${site}")" "${keep}/site.env"
	(umask 077 && cp "$(site_secret "${site}")" "${keep}/db_password")
	[[ -s "${keep}/db.sql" && -s "${keep}/html.tar" ]] || die "sauvegarde incomplète : rien n'a été supprimé"

	# 2. Suppression, dans l'ordre : conteneur, base et utilisateur, Caddy,
	# fichiers, secret.
	log "arrêt et suppression du conteneur"
	wp_compose "${site}" down > /dev/null 2>&1
	log "suppression de la base ${db} et de son utilisateur"
	mariadb_root <<-EOF
		DROP DATABASE IF EXISTS \`${db}\`;
		DROP USER IF EXISTS '${db}'@'%';
	EOF
	rm -f "${ROOT}/caddy/sites/${site}.caddy"
	reload_caddy
	log "suppression des fichiers du site"
	root_remove "$(site_dir "${site}")"
	rm -rf "$(dirname "$(site_secret "${site}")")"
	log "site ${site} supprimé. Sauvegarde conservée : ${keep}"
	log "pour le restaurer : add ${site} <domaines>, puis import ${site} ${keep}/db.sql ${keep}/html.tar"
	log "penser à retirer ses noms des fichiers hosts et, le cas échéant, son DNS"
}

command="$1"
shift
case "${command}" in
	add) cmd_add "$@" ;;
	up) cmd_up "$@" ;;
	import) cmd_import "$@" ;;
	wp) cmd_wp "$@" ;;
	list) cmd_list ;;
	remove) cmd_remove "$@" ;;
	*) usage ;;
esac
