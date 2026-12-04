#!/usr/bin/env bash
# Commandes passées aux conteneurs entre apostrophes : évaluées dans le conteneur.
# shellcheck disable=SC2016
set -euo pipefail

# Test de restauration complet d'un ensemble de sauvegarde, dans un
# environnement jetable et isolé : conteneurs, réseau Docker *interne* (aucun
# accès extérieur : courriels, webhooks et tâches externes neutralisés),
# dossiers temporaires et noms propres au test. Aucun port publié, aucune
# donnée en service touchée.
#
# Vérifie : empreintes ; Odoo (rôles et bases importés, modules installés,
# chaque fichier joint référencé présent dans le filestore, réponses HTTP
# /web/health et /web/login) ; CouchDB (démarrage sur les données restaurées,
# réponse à /_up, bases présentes) ; chaque site WordPress (import avec son propre
# utilisateur et ses seuls droits, options présentes, réponse HTTP de
# wp-login.php). Odoo démarre sans tâches planifiées, WordPress sans WP-Cron.
#
# Usage : scripts/platform-restore-test.sh <racine> <latest | identifiant | chemin d'un ensemble>
#   latest      : dernier ensemble local complet (pour une tâche planifiée)
#   identifiant : ensemble local <racine>/backups/<id>
#   chemin      : ensemble récupéré par scripts/platform-fetch.sh
#
# Images : celles enregistrées dans l'ensemble (platform.env, site.env),
# déjà présentes localement (aucun téléchargement).
# Résultat, identifiant et durée ajoutés à <racine>/backups/restore-tests.log.

LOG_PREFIX="restore-test"
# shellcheck source=lib/platform.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/platform.sh"

[[ $# -eq 2 ]] || die "usage : scripts/platform-restore-test.sh <racine> <latest|identifiant|chemin>"
platform_init "$1"
if [[ "$2" == "latest" ]]; then
	# Dernier ensemble local complet (les .partial et s3-* sont exclus).
	SET="$(find "${ROOT}/backups" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*T[0-9]*Z' \
		| grep -E '/[0-9]{8}T[0-9]{6}Z$' | sort | tail -n 1 || true)"
	[[ -n "${SET}" ]] || die "aucun ensemble complet dans ${ROOT}/backups"
elif [[ "$2" == /* ]]; then
	SET="$2"
else
	SET="${ROOT}/backups/$2"
fi
[[ -f "${SET}/SHA256SUMS" && -f "${SET}/manifest.txt" ]] || die "ensemble invalide ou incomplet : ${SET}"
SET="$(cd "${SET}" && pwd -P)"
SET_ID="$(get_var "${SET}/manifest.txt" id)"
START="$(date +%s)"
TAG="odoo-vps-restoretest-$$"
TMP="${ROOT}/backups/.${TAG}"
NETWORK="${TAG}"
RESULT="ÉCHEC"
RESULT_CODE="failed"   # code écrit dans le journal (RESULT : message affiché)
DETAILS=""
read -ra SHA <<< "$(sha256_tool)"

image_of() { get_var "${SET}/platform.env" "$1"; }
PROBE_IMAGE="$(image_of CADDY_IMAGE)"

cleanup() {
	local container
	for container in $(docker ps -aq --filter "name=^${TAG}-"); do
		# -v : supprime aussi les volumes anonymes (données PostgreSQL/MariaDB du test).
		docker rm -f -v "${container}" > /dev/null 2>&1 || true
	done
	docker network rm "${NETWORK}" > /dev/null 2>&1 || true
	# Fichiers écrits par les conteneurs : supprimés depuis un conteneur.
	if [[ -d "${TMP}" ]]; then
		docker run --rm --pull never --network none -v "$(dirname "${TMP}"):/parent" \
			--entrypoint rm "${PROBE_IMAGE}" -rf "/parent/$(basename "${TMP}")" > /dev/null 2>&1 \
			|| rm -rf "${TMP}"
	fi
	local duration=$(($(date +%s) - START))
	printf '%s\tset=%s\tsource=%s\tresult=%s\tduree=%ss\t%s\n' \
		"$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(journal_field "${SET_ID:-?}")" "$(journal_field "${SET}")" "${RESULT_CODE}" "${duration}" "$(journal_field "${DETAILS}")" \
		>> "${ROOT}/backups/restore-tests.log"
	log "résultat : ${RESULT} (${duration} s) — consigné dans ${ROOT}/backups/restore-tests.log"
}
trap cleanup EXIT

fail() {
	DETAILS="$*"
	die "$*"
}

# Réponse HTTP vue depuis le réseau isolé (wget de l'image Caddy, Alpine).
http_status() {
	local url="$1"
	shift
	docker run --rm --pull never --network "${NETWORK}" --entrypoint wget "${PROBE_IMAGE}" \
		-q -S -O /dev/null -T 10 "$@" "${url}" 2>&1 | awk '/^  HTTP\//{code=$2} END{print code+0}'
}

# Attend qu'une commande réussisse (60 essais, 2 s).
wait_for() {
	local what="$1"
	shift
	local attempt
	for attempt in $(seq 1 60); do
		"$@" > /dev/null 2>&1 && return 0
		sleep 2
	done
	fail "${what} : pas prêt après 120 s (essai ${attempt})"
}

log "ensemble ${SET_ID} : vérification des empreintes"
(cd "${SET}" && "${SHA[@]}" -c --quiet SHA256SUMS) || fail "empreintes invalides"

# --- Complétude : l'ensemble contient-il tout ce qu'il doit contenir ? ---
# Un test qui ne restaure que ce qui est présent ne voit pas ce qui manque :
# Odoo absent de l'ensemble donnait un SUCCÈS. Deux contrôles, avant toute
# restauration : ce que la sauvegarde a annoncé, et ce qui existe réellement
# sur la plateforme (indépendant de la sauvegarde, couvre aussi les anciens
# ensembles sans annonce).
has_component() {
	case "$1" in
		odoo) [[ -s "${SET}/odoo/globals.sql" && -s "${SET}/odoo/filestore.tar" ]] \
			&& compgen -G "${SET}/odoo/db-*.sql" > /dev/null ;;
		wordpress:*) [[ -s "${SET}/wordpress/${1#wordpress:}/db.sql" \
			&& -s "${SET}/wordpress/${1#wordpress:}/html.tar" ]] ;;
		couchdb) [[ -s "${SET}/couchdb/data.tar" && -s "${SET}/couchdb/local.tar" ]] ;;
		*) return 1 ;;
	esac
}
MISSING=""
while read -r component; do
	[[ -n "${component}" ]] || continue
	has_component "${component}" || MISSING="${MISSING} ${component}(annoncé)"
done < <(sed -n 's/^attendu=//p' "${SET}/manifest.txt")
if [[ "$(get_var "${SET}/manifest.txt" platform_root)" == "${ROOT}" ]]; then
	if pg_has_data && ! has_component odoo; then
		MISSING="${MISSING} odoo(données présentes sur la plateforme)"
	fi
	if couchdb_has_data && ! has_component couchdb; then
		MISSING="${MISSING} couchdb(données présentes sur la plateforme)"
	fi
	set_time="$(set_epoch "${SET_ID}")"
	for site in $(all_sites); do
		# Site déjà là au moment de l'ensemble : il doit y figurer.
		if [[ "$(file_mtime "$(site_env "${site}")")" -lt "${set_time}" ]] \
			&& ! has_component "wordpress:${site}"; then
			MISSING="${MISSING} wordpress:${site}(présent sur la plateforme)"
		fi
	done
else
	log "ensemble d'une autre racine : contrôle par rapport à la plateforme ignoré"
fi
[[ -z "${MISSING}" ]] || fail "ensemble incomplet, absent :${MISSING}"
if ! has_component odoo && ! has_component couchdb && ! compgen -G "${SET}/wordpress/*/db.sql" > /dev/null; then
	fail "ensemble vide : ni Odoo, ni CouchDB, ni site WordPress"
fi
log "ensemble complet : $(sed -n 's/^attendu=//p' "${SET}/manifest.txt" | tr '\n' ' ')"

mkdir -p "${TMP}"
docker network create --internal "${NETWORK}" > /dev/null

# --- Odoo ---
if [[ -f "${SET}/odoo/globals.sql" ]]; then
	pg="${TAG}-postgres"
	log "Odoo : PostgreSQL temporaire ($(image_of POSTGRES_IMAGE))"
	docker run -d --pull never --name "${pg}" --network "${NETWORK}" \
		-e POSTGRES_PASSWORD="$(openssl rand -hex 16)" "$(image_of POSTGRES_IMAGE)" > /dev/null
	wait_for "PostgreSQL" docker exec "${pg}" pg_isready -U postgres -h 127.0.0.1
	psql_test() { docker exec -i "${pg}" psql -U postgres -v ON_ERROR_STOP=1 -q "$@"; }
	# Requêtes sans entrée standard (-i absent) : ne consomment pas celle
	# des boucles « while read » qui les entourent.
	psql_query() { docker exec "${pg}" psql -U postgres -v ON_ERROR_STOP=1 -q -AtX "$@"; }

	log "Odoo : rôles et bases"
	# Le rôle « postgres » existe déjà dans la base neuve : seule erreur tolérée.
	docker exec -i "${pg}" psql -U postgres -q -d postgres < "${SET}/odoo/globals.sql" 2>&1 \
		| grep -v 'role "postgres" already exists' | grep -i error && fail "import des rôles en erreur"
	for dump in "${SET}"/odoo/db-*.sql; do
		[[ -f "${dump}" ]] || continue
		psql_test -d postgres < "${dump}" > /dev/null || fail "import de $(basename "${dump}") en erreur"
	done

	mkdir -p "${TMP}/odoo/filestore" "${TMP}/odoo/addons"
	tar -xf "${SET}/odoo/filestore.tar" -C "${TMP}/odoo/filestore"
	tar -xf "${SET}/odoo/addons.tar" -C "${TMP}/odoo/addons"
	# Copie de test : Odoo (uid 100) doit pouvoir y écrire ses sessions.
	chmod -R a+rwX "${TMP}/odoo/filestore"

	while read -r db; do
		modules="$(psql_query -d "${db}" -c "SELECT count(*) FROM ir_module_module WHERE state='installed'")"
		[[ "${modules}" -gt 0 ]] || fail "Odoo ${db} : aucun module installé"
		missing=0
		total=0
		while read -r fname; do
			[[ -n "${fname}" ]] || continue
			total=$((total + 1))
			[[ -f "${TMP}/odoo/filestore/filestore/${db}/${fname}" ]] || missing=$((missing + 1))
		done < <(psql_query -d "${db}" -c "SELECT DISTINCT store_fname FROM ir_attachment WHERE store_fname IS NOT NULL")
		[[ "${missing}" -eq 0 ]] || fail "Odoo ${db} : ${missing}/${total} fichiers joints absents du filestore"
		log "Odoo ${db} : ${modules} modules installés, ${total} fichiers joints tous présents"
		DETAILS="${DETAILS}odoo:${db}:modules=${modules}:fichiers=${total} "
	done < <(sed -n 's/^odoo_database=//p' "${SET}/manifest.txt")

	# Odoo sur les données restaurées : même image, configuration de
	# l'ensemble, sans tâches planifiées, sans -i ni -u.
	mkdir -p "${TMP}/secrets"
	tar -xf "${SET}/secrets.tar" -C "${TMP}/secrets" ./odoo
	chmod -R a+rX "${TMP}/secrets"
	odoo="${TAG}-odoo"
	log "Odoo : démarrage sur les données restaurées ($(image_of ODOO_IMAGE))"
	docker run -d --pull never --name "${odoo}" --network "${NETWORK}" \
		-e HOST="${pg}" -e USER="$(get_var "${SET}/platform.env" POSTGRES_USER | grep . || echo odoo)" \
		-e PASSWORD_FILE=/run/secrets/postgres_password \
		-v "${TMP}/secrets/odoo/postgres_password:/run/secrets/postgres_password:ro" \
		-v "${TMP}/secrets/odoo/odoo.conf:/etc/odoo/odoo.conf:ro" \
		-v "${TMP}/odoo/filestore:/var/lib/odoo" \
		-v "${TMP}/odoo/addons:/mnt/extra-addons:ro" \
		"$(image_of ODOO_IMAGE)" odoo --max-cron-threads=0 > /dev/null
	health_ok() { [[ "$(http_status "http://${odoo}:8069/web/health?db_server_status=1")" == 200 ]]; }
	wait_for "Odoo /web/health" health_ok
	login="$(http_status "http://${odoo}:8069/web/login")"
	[[ "${login}" == 200 ]] || fail "Odoo /web/login : HTTP ${login} (logs : docker logs ${odoo})"
	log "Odoo : /web/health et /web/login répondent 200"
fi

# --- WordPress ---
SITES=""
for site_dir in "${SET}"/wordpress/*/; do
	[[ -f "${site_dir}db.sql" ]] && SITES="${SITES} $(basename "${site_dir}")"
done
if [[ -n "${SITES}" ]]; then
	maria="${TAG}-mariadb"
	log "WordPress : MariaDB temporaire ($(image_of MARIADB_IMAGE))"
	docker run -d --pull never --name "${maria}" --network "${NETWORK}" \
		-e MARIADB_ROOT_PASSWORD="$(openssl rand -hex 16)" "$(image_of MARIADB_IMAGE)" > /dev/null
	wait_for "MariaDB" docker exec "${maria}" healthcheck.sh --connect --innodb_initialized
	maria_root() { docker exec -i "${maria}" sh -c 'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" exec mariadb -uroot "$@"' sh "$@"; }
	mkdir -p "${TMP}/secrets"
	tar -xf "${SET}/secrets.tar" -C "${TMP}/secrets" ./wordpress
	chmod -R a+rX "${TMP}/secrets"

	for site in ${SITES}; do
		src="${SET}/wordpress/${site}"
		db="$(get_var "${src}/site.env" WP_DB_NAME)"
		prefix="$(get_var "${src}/site.env" WP_TABLE_PREFIX)"
		domain="$(get_var "${src}/site.env" WP_DOMAINS)"
		domain="${domain%% *}"
		domain="${domain#*://}"
		image="$(get_var "${src}/site.env" WORDPRESS_IMAGE)"
		[[ -n "${image}" ]] || image="$(image_of WORDPRESS_IMAGE)"
		password="$(cat "${TMP}/secrets/wordpress/${site}/db_password")"

		# Comme une vraie restauration : base et utilisateur du site, import
		# avec ses seuls droits.
		maria_root <<-EOF
			CREATE DATABASE \`${db}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
			CREATE USER '${db}'@'%' IDENTIFIED BY '${password}';
			GRANT ALL PRIVILEGES ON \`${db}\`.* TO '${db}'@'%';
		EOF
		MYSQL_PWD="${password}" docker exec -i -e MYSQL_PWD "${maria}" mariadb -u "${db}" "${db}" < "${src}/db.sql" \
			|| fail "WordPress ${site} : import SQL en erreur"
		tables="$(maria_root -N -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='${db}'")"
		siteurl="$(maria_root -N -e "SELECT option_value FROM \`${db}\`.\`${prefix}options\` WHERE option_name='siteurl'")"
		[[ -n "${siteurl}" ]] || fail "WordPress ${site} : option siteurl absente (${prefix}options)"

		mkdir -p "${TMP}/wordpress/${site}"
		tar -xf "${src}/html.tar" -C "${TMP}/wordpress/${site}"
		chmod -R a+rX "${TMP}/wordpress/${site}"
		wp="${TAG}-wp-${site}"
		docker run -d --pull never --name "${wp}" --network "${NETWORK}" \
			-e WORDPRESS_DB_HOST="${maria}" -e WORDPRESS_DB_NAME="${db}" -e WORDPRESS_DB_USER="${db}" \
			-e WORDPRESS_DB_PASSWORD_FILE=/run/secrets/db_password -e WORDPRESS_TABLE_PREFIX="${prefix}" \
			-e WORDPRESS_CONFIG_EXTRA="define('DISABLE_WP_CRON', true);" \
			-v "${TMP}/secrets/wordpress/${site}/db_password:/run/secrets/db_password:ro" \
			-v "${TMP}/wordpress/${site}:/var/www/html" "${image}" > /dev/null
		wp_ok() {
			[[ "$(http_status "http://${wp}/wp-login.php" --header "Host: ${domain}" \
				--header "X-Forwarded-Proto: https")" == 200 ]]
		}
		wait_for "WordPress ${site} wp-login.php" wp_ok
		log "WordPress ${site} : ${tables} tables, siteurl ${siteurl}, wp-login.php répond 200"
		DETAILS="${DETAILS}wp:${site}:tables=${tables} "
	done
fi

# --- CouchDB ---
if [[ -f "${SET}/couchdb/data.tar" ]]; then
	couch_image="$(image_of COUCHDB_IMAGE)"
	[[ -n "${couch_image}" ]] || fail "CouchDB : COUCHDB_IMAGE absente de platform.env"
	mkdir -p "${TMP}/couchdb/data" "${TMP}/couchdb/local.d"
	tar -xf "${SET}/couchdb/data.tar" -C "${TMP}/couchdb/data"
	tar -xf "${SET}/couchdb/local.tar" -C "${TMP}/couchdb/local.d"
	# Administrateur propre au test : le mot de passe de la sauvegarde est
	# haché, il ne permet pas de se connecter. Copie jetable : rien n'est modifié
	# dans l'ensemble.
	couch_password="$(openssl rand -hex 16)"
	printf '[admins]\nrestoretest = %s\n' "${couch_password}" > "${TMP}/couchdb/local.d/99-restoretest.ini"
	# Copie de test : l'utilisateur du conteneur (couchdb) doit pouvoir y écrire.
	chmod -R a+rwX "${TMP}/couchdb"
	couch="${TAG}-couchdb"
	log "CouchDB : démarrage sur les données restaurées (${couch_image})"
	docker run -d --pull never --name "${couch}" --network "${NETWORK}" \
		-v "${TMP}/couchdb/data:/opt/couchdb/data" \
		-v "${TMP}/couchdb/local.d:/opt/couchdb/etc/local.d" \
		"${couch_image}" > /dev/null
	couch_auth="Authorization: Basic $(printf 'restoretest:%s' "${couch_password}" | base64 | tr -d '\n')"
	up_ok() { [[ "$(http_status "http://${couch}:5984/_up" --header "${couch_auth}")" == 200 ]]; }
	wait_for "CouchDB /_up" up_ok
	databases="$(docker run --rm --pull never --network "${NETWORK}" --entrypoint wget "${PROBE_IMAGE}" \
		-q -O - -T 10 --header "${couch_auth}" "http://${couch}:5984/_all_dbs")"
	# Des fichiers de base d'utilisateur dans la sauvegarde, mais aucune base
	# visible : les données n'ont pas été relues.
	files="$(tar -tf "${SET}/couchdb/data.tar" | grep -c '^\./shards/.*\.couch$' || true)"
	if [[ "${files}" -gt 0 && "${databases}" == "[]" ]]; then
		fail "CouchDB : ${files} fichier(s) de base dans la sauvegarde mais _all_dbs est vide"
	fi
	log "CouchDB : /_up répond 200, bases : ${databases}"
	DETAILS="${DETAILS}couchdb:fichiers=${files} "
fi

RESULT="SUCCÈS"
RESULT_CODE="ok"
