#!/usr/bin/env bash
# Commandes passées aux conteneurs entre apostrophes : évaluées dans le conteneur.
# shellcheck disable=SC2016
set -euo pipefail

# Reconstruction de la plateforme /srv/docker sur un serveur VIERGE à partir
# d'un ensemble de sauvegarde (scripts/platform-backup.sh, récupéré depuis S3
# par scripts/platform-fetch.sh). Fonctionne sans Komodo, sans MiniSh, sans
# accès au serveur d'origine.
#
# Composants (restaurés un par un, dans cet ordre) :
#   socle           secrets, .env commun, Caddy (configuration, certificats)
#   couchdb         données et réglages CouchDB
#   odoo            base PostgreSQL (rôles, bases), filestore, addons
#   wordpress:<site>   base et utilisateur du site (MariaDB commune), fichiers
#
# Phases :
#   plan   LECTURE SEULE. Vérifie l'ensemble (empreintes, complétude), l'état
#          de chaque composant (doit être vierge), les images, l'espace disque,
#          puis affiche ce que apply ferait. Code de sortie 0 si possible, 1 sinon.
#   apply  Restaure les FICHIERS des composants choisis et charge les images
#          nécessaires. Ne démarre et n'arrête aucun service (pour Odoo, un
#          PostgreSQL jetable sans réseau importe les bases, puis est supprimé :
#          rien ne reste en marche). Exige --only et
#          --confirm=<identifiant de l'ensemble>. Un composant déjà restauré
#          depuis cet ensemble est ignoré (témoin <racine>/backups/.restored).
#
#   start  Démarre les composants déjà restaurés depuis cet ensemble (témoin
#          backups/.restored), sans rien télécharger : réseaux, MariaDB, sites
#          WordPress, Odoo, CouchDB, puis Caddy seulement s'il est demandé
#          (--only caddy, avec un choix explicite : --local-tls, autorité interne et
#          aucune demande ACME, pour un essai ; ou --certificats-reels, vrais
#          certificats pour les domaines de l'ensemble). Exige --only et --confirm. Refuse un composant déjà en marche. Attend
#          les contrôles de santé Compose ; aucun contrôle HTTP (phase verify).
#
#   stop   Arrête les composants restaurés depuis cet ensemble (même témoin que start),
#          dans l'ordre inverse : Caddy, CouchDB, Odoo, sites WordPress, puis MariaDB
#          si des sites ont été arrêtés et qu'aucun autre ne tourne. `docker compose
#          down` par projet, sans supprimer ni volumes ni images : les données restent.
#          Exige --only (odoo, couchdb, wordpress:<site>, caddy) et --confirm. Refuse un
#          composant non restauré depuis cet ensemble (donc un serveur réel) ; un
#          composant déjà arrêté est signalé, sans erreur.
#
#   verify Contrôle les composants démarrés : conteneurs en marche et sains, puis
#          une requête HTTP par composant (Odoo /web/health et /web/login,
#          WordPress wp-login.php, CouchDB /_up : 200 ou 401), par une sonde sur le
#          réseau Docker (ni Caddy, ni DNS). Exige --only (odoo, couchdb,
#          wordpress:<site>, caddy), ne modifie rien (seul le journal), code 1 au moindre
#          échec. Avec caddy : Caddy en marche, puis chaque adresse du Caddyfile et de
#          sites/*.caddy est appelée par la même sonde, connectée à l'adresse du conteneur
#          Caddy (nom de site conservé), avec le schéma de l'adresse : http:// et :80 en
#          HTTP, un nom seul en HTTPS. Chemin d'après le service derrière (odoo-app
#          /web/login, wp-<site> /wp-login.php, couchdb-app /_up, autre : toute réponse
#          sans erreur). Le certificat n'est pas contrôlé et le DNS est contourné.
#
# Usage :
#   scripts/platform-restore.sh <racine> plan  <latest|identifiant|chemin> [--only c1,c2]
#   scripts/platform-restore.sh <racine> apply <latest|identifiant|chemin> --only c1,c2 \
#       --confirm=<identifiant> [--pull-images]
#   scripts/platform-restore.sh <racine> start <latest|identifiant|chemin> --only c1,c2 \
#       --confirm=<identifiant> [--local-tls | --certificats-reels]   (les deux : caddy seulement)
#   scripts/platform-restore.sh <racine> stop <latest|identifiant|chemin> --only c1,c2 \
#       --confirm=<identifiant>
#   scripts/platform-restore.sh <racine> verify <latest|identifiant|chemin> --only c1,c2
#   latest      : dernier ensemble local complet
#   identifiant : ensemble local <racine>/backups/<id>
#   chemin      : ensemble récupéré par scripts/platform-fetch.sh
#
# Règles : un composant est « vierge » s'il n'a ni données, ni secret (hors
# secrets/backup, fourni par l'opérateur pour récupérer l'ensemble), ni
# conteneur odoo-vps-* ; rien n'existant n'est jamais écrasé (secrets/backup de
# l'opérateur conservé, ancien .env gardé sous .env.avant-restauration, ancien
# Caddyfile sous Caddyfile.avant-restauration). Les archives sont extraites en
# conteneur root dans backups/.restore-<id>-<pid>/ puis déplacées par
# renommage. Aucun téléchargement sans --pull-images (références @sha256 seules).
# Journal : <racine>/backups/restore-runs.log. Ne pas lancer en root.

LOG_PREFIX="platform-restore"
# shellcheck source=lib/platform.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/platform.sh"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

AVAILABLE_APPLY="socle couchdb odoo wordpress"
usage() {
	die "usage : scripts/platform-restore.sh <racine> plan|apply|start|stop|verify <latest|identifiant|chemin> [--only c1,c2] [--confirm=<id>] [--pull-images] [--local-tls|--certificats-reels]"
}

[[ $# -ge 3 ]] || usage
platform_init "$1"
PHASE="$2"
SET_ARG="$3"
shift 3
case "${PHASE}" in
	plan | apply | start | stop | verify) ;;
	*) die "phase inconnue : '${PHASE}' (disponibles : plan, apply, start, stop, verify)" ;;
esac
ONLY=""
CONFIRM=""
PULL_IMAGES=0
LOCAL_TLS=0
REAL_CERTS=0
while [[ $# -gt 0 ]]; do
	case "$1" in
		--only)
			[[ $# -ge 2 ]] || usage
			ONLY="$2"
			shift 2 ;;
		--only=*)
			ONLY="${1#--only=}"
			shift ;;
		--confirm=*)
			[[ "${PHASE}" == "apply" || "${PHASE}" == "start" || "${PHASE}" == "stop" ]] || die "--confirm ne s'utilise qu'avec apply, start ou stop"
			CONFIRM="${1#--confirm=}"
			shift ;;
		--local-tls | --certificats-reels)
			[[ "${PHASE}" == "start" ]] || die "$1 ne s'utilise qu'avec start"
			if [[ "$1" == "--local-tls" ]]; then LOCAL_TLS=1; else REAL_CERTS=1; fi
			shift ;;
		--pull-images)
			[[ "${PHASE}" == "apply" ]] || die "--pull-images ne s'utilise qu'avec apply"
			PULL_IMAGES=1
			shift ;;
		*) die "option inconnue : $1" ;;
	esac
done

if [[ "${SET_ARG}" == "latest" ]]; then
	SET="$(find "${ROOT}/backups" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*T[0-9]*Z' \
		| grep -E '/[0-9]{8}T[0-9]{6}Z$' | sort | tail -n 1 || true)"
	[[ -n "${SET}" ]] || die "aucun ensemble complet dans ${ROOT}/backups"
elif [[ "${SET_ARG}" == /* ]]; then
	SET="${SET_ARG}"
else
	SET="${ROOT}/backups/${SET_ARG}"
fi
[[ -f "${SET}/SHA256SUMS" && -f "${SET}/manifest.txt" ]] || die "ensemble invalide ou incomplet : ${SET}"
SET="$(cd "${SET}" && pwd -P)"
MANIFEST="${SET}/manifest.txt"
SET_ID="$(get_var "${MANIFEST}" id)"

# =====================================================================
# start : démarre les composants déjà restaurés depuis cet ensemble.
# Ne lit rien de l'ensemble que son identifiant (les empreintes ont été
# contrôlées par plan et apply). Ordre : réseaux, MariaDB, sites WordPress,
# Odoo, CouchDB, puis Caddy, seulement s'il est demandé.
# =====================================================================
start_component_restored() {
	local marker="$1"
	[[ -f "${ROOT}/backups/.restored" ]] || return 1
	awk -F'\t' -v id="${SET_ID}" -v c="${marker}" '$1 == id && $2 == c { found = 1 } END { exit !found }' \
		"${ROOT}/backups/.restored"
}
start_running() {
	docker ps --filter "name=^$1" --format '{{.Names}}' | tr '\n' ' '
}
# Routes de Caddy : « schéma hôte port service » par adresse de site (service : hôte du premier
# reverse_proxy du bloc, « - » si aucun ; hôte « - » pour une adresse sans nom comme :80).
# Schéma : celui de l'adresse (http://, https://), sinon http pour le port 80 et https pour un
# nom (HTTPS automatique de Caddy). Jokers et snippets ignorés.
caddy_routes() {
	awk '
		/^[^ \t#}({]/ && /\{[ \t]*$/ {
			ligne = $0; sub(/[ \t]*\{[ \t]*$/, "", ligne); gsub(/,[ \t]*/, " ", ligne)
			n = split(ligne, adr, " "); amont = ""; dedans = 1; next
		}
		dedans && amont == "" && /^[ \t]*reverse_proxy[ \t]/ {
			t = $2; if (t ~ /^[\/*]/) t = $3
			sub(/^[a-z]+:\/\//, "", t); sub(/:.*/, "", t); amont = t; next
		}
		dedans && /^\}/ {
			for (i = 1; i <= n; i++) {
				a = adr[i]; sch = ""
				if (a ~ /^https:\/\//) { sch = "https"; sub(/^https:\/\//, "", a) }
				else if (a ~ /^http:\/\//) { sch = "http"; sub(/^http:\/\//, "", a) }
				port = ""; h = a
				if (h ~ /^:[0-9]+$/) { port = substr(h, 2); h = "-"; if (sch == "") sch = (port + 0 == 443 ? "https" : "http") }
				else if (h ~ /:[0-9]+$/) { port = h; sub(/^.*:/, "", port); sub(/:[0-9]+$/, "", h) }
				if (h == "" || h ~ /\*/) continue
				if (sch == "") sch = (port + 0 == 80 ? "http" : "https")
				if (port == "") port = (sch == "http" ? 80 : 443)
				print sch, h, port, (amont == "" ? "-" : amont)
			}
			dedans = 0
		}
	' "${ROOT}/caddy/Caddyfile" "${ROOT}"/caddy/sites/*.caddy 2> /dev/null || true
}
# Domaines servis par Caddy : adresses de site (lignes « adresse {  ») du Caddyfile et de sites/*.caddy.
caddy_domains() {
	awk '/^[^ \t#}({]/ && /\{[ \t]*$/ { sub(/[ \t]*\{[ \t]*$/, ""); gsub(/,[ \t]*/, " "); print }' \
		"${ROOT}/caddy/Caddyfile" "${ROOT}"/caddy/sites/*.caddy 2> /dev/null | tr '\n' ' '
}
# Caddyfile d'essai : celui de la plateforme avec `local_certs` (autorité interne
# de Caddy, aucune demande ACME) dans son bloc d'options globales, créé s'il n'y
# en a pas. Le Caddyfile restauré n'est jamais modifié.
caddy_local_tls_file() {
	local src="${ROOT}/caddy/Caddyfile" dst="${ROOT}/caddy/Caddyfile.local-tls"
	if grep -Eq '^[ 	]*local_certs([ 	]|$)' "${src}"; then
		cp "${src}" "${dst}.new"
	else
		awk '
			!fait && /^[ \t]*(#.*)?$/ { print; next }
			!fait {
				fait = 1
				if ($0 ~ /^\{[ \t]*(#.*)?$/) { print; print "\tlocal_certs"; next }
				print "{\n\tlocal_certs\n}\n"
			}
			{ print }
		' "${src}" > "${dst}.new"
	fi || die "caddy : impossible d'écrire ${dst} (propriétaire du dossier caddy/ ?)"
	mv "${dst}.new" "${dst}"
	echo "${dst}"
}
start_record() {
	printf '%s\tset=%s\tcomponent=start:%s\tresult=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
		"$(journal_field "${SET_ID}")" "$(journal_field "$1")" "$2" >> "${ROOT}/backups/restore-runs.log"
}
start_up() {
	local label="$1"
	shift
	log "démarrage de ${label}"
	if ! "$@" up -d --wait > /dev/null 2>&1; then
		start_record "${label}" "failed"
		die "démarrage de ${label} en échec (docker compose logs : projet odoo-vps-${label})"
	fi
	start_record "${label}" "ok"
}
phase_start() {
	local comp site project running sites="" want_odoo=0 want_couch=0 want_caddy=0 want_maria=0 domains
	[[ "$(id -u)" -ne 0 ]] || die "ne pas lancer avec sudo ni en root : utiliser l'utilisateur du groupe docker"
	[[ -n "${ONLY}" ]] || die "--only obligatoire avec start (composants : odoo, couchdb, wordpress:<site>, caddy)"
	require_docker
	for comp in ${ONLY//,/ }; do
		case "${comp}" in
			odoo) want_odoo=1; project=odoo ;;
			couchdb) want_couch=1; project=couchdb ;;
			caddy) want_caddy=1; project=caddy ;;
			wordpress:?*)
				sites="${sites:+${sites} }${comp#wordpress:}"
				want_maria=1
				project="wp-${comp#wordpress:}"
				[[ -f "$(site_env "${comp#wordpress:}")" ]] || die "site WordPress ${comp#wordpress:} absent (${ROOT}/wordpress/${comp#wordpress:}/site.env)" ;;
			*) die "composant inconnu : ${comp} (démarrables : odoo, couchdb, wordpress:<site>, caddy)" ;;
		esac
		if [[ "${comp}" == caddy ]]; then
			start_component_restored socle || die "caddy : le socle n'a pas été restauré depuis cet ensemble (backups/.restored)"
		else
			start_component_restored "${comp}" || die "${comp} n'a pas été restauré depuis cet ensemble (backups/.restored)"
		fi
		running="$(start_running "odoo-vps-${project}-")"
		[[ -z "${running}" ]] || die "${comp} est déjà en marche (${running% }) : start ne redémarre rien"
	done
	if [[ "${want_caddy}" -eq 1 ]]; then
		[[ -f "${ROOT}/caddy/Caddyfile" && -n "$(env_var CADDY_IMAGE)" ]] || die "caddy : Caddyfile ou CADDY_IMAGE absent"
		domains="$(caddy_domains)"
		[[ $((LOCAL_TLS + REAL_CERTS)) -le 1 ]] || die "caddy : choisir --local-tls ou --certificats-reels, pas les deux"
		[[ $((LOCAL_TLS + REAL_CERTS)) -eq 1 ]] \
			|| die "caddy : choix obligatoire. --local-tls : autorité interne, aucune demande ACME (essai). --certificats-reels : vrais certificats pour ${domains:-aucun domaine détecté} (les domaines de la production sur un serveur de test)"
		if [[ "${LOCAL_TLS}" -eq 1 ]]; then
			log "Caddy démarrera avec local_certs : autorité interne, aucune demande ACME, pour : ${domains:-aucun domaine détecté}"
		else
			log "attention : Caddy va demander de vrais certificats pour : ${domains:-aucun domaine détecté}"
			log "attention : sur un serveur de test, ces domaines sont ceux de la production"
		fi
	else
		[[ $((LOCAL_TLS + REAL_CERTS)) -eq 0 ]] || die "--local-tls et --certificats-reels ne concernent que caddy"
	fi
	[[ "${CONFIRM}" == "${SET_ID}" ]] \
		|| die "confirmation requise : relancer avec --confirm=${SET_ID} (après avoir lu ce qui précède)"

	"${SCRIPT_DIR}/platform-networks.sh" > /dev/null
	if [[ "${want_maria}" -eq 1 && -z "$(start_running odoo-vps-mariadb-)" ]]; then
		start_up mariadb platform_compose mariadb
	fi
	for site in ${sites}; do
		start_up "wp-${site}" wp_compose "${site}"
	done
	[[ "${want_odoo}" -eq 0 ]] || start_up odoo platform_compose odoo
	[[ "${want_couch}" -eq 0 ]] || start_up couchdb platform_compose couchdb
	if [[ "${want_caddy}" -eq 1 ]]; then
		if [[ "${LOCAL_TLS}" -eq 1 ]]; then
			CADDYFILE="$(caddy_local_tls_file)"
			export CADDYFILE
		else
			unset CADDYFILE
		fi
		start_up caddy platform_compose caddy
	fi
	log "terminé : composants démarrés (${ONLY}), conteneurs sains selon leurs contrôles Compose. Aucun contrôle HTTP ici : lancer la phase verify."
}
if [[ "${PHASE}" == "start" ]]; then
	phase_start
	exit 0
fi

# =====================================================================
# stop : arrête les composants restaurés depuis cet ensemble, dans l'ordre
# inverse de start. Rien n'est supprimé (ni volumes, ni images, ni fichiers).
# Le témoin backups/.restored limite l'arrêt à ce que la reprise a posé : sur
# un serveur réel (sans témoin), stop refuse.
# =====================================================================
stop_down() {
	local label="$1" project="$2"
	shift 2
	if [[ -z "$(start_running "odoo-vps-${project}-")" ]]; then
		log "${label} : déjà arrêté"
		return 0
	fi
	log "arrêt de ${label}"
	if ! "$@" down > /dev/null 2>&1; then
		start_record_stop "${label}" "failed"
		die "arrêt de ${label} en échec (docker compose logs : projet odoo-vps-${project})"
	fi
	start_record_stop "${label}" "ok"
}
start_record_stop() {
	printf '%s\tset=%s\tcomponent=stop:%s\tresult=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
		"$(journal_field "${SET_ID}")" "$(journal_field "$1")" "$2" >> "${ROOT}/backups/restore-runs.log"
}
phase_stop() {
	local comp site sites="" want_odoo=0 want_couch=0 want_caddy=0
	[[ "$(id -u)" -ne 0 ]] || die "ne pas lancer avec sudo ni en root : utiliser l'utilisateur du groupe docker"
	[[ -n "${ONLY}" ]] || die "--only obligatoire avec stop (composants : odoo, couchdb, wordpress:<site>, caddy)"
	require_docker
	for comp in ${ONLY//,/ }; do
		case "${comp}" in
			odoo) want_odoo=1 ;;
			couchdb) want_couch=1 ;;
			caddy) want_caddy=1 ;;
			wordpress:?*)
				sites="${sites:+${sites} }${comp#wordpress:}"
				[[ -f "$(site_env "${comp#wordpress:}")" ]] || die "site WordPress ${comp#wordpress:} absent (${ROOT}/wordpress/${comp#wordpress:}/site.env)" ;;
			*) die "composant inconnu : ${comp} (arrêtables : odoo, couchdb, wordpress:<site>, caddy ; MariaDB s'arrête avec le dernier site)" ;;
		esac
		if [[ "${comp}" == caddy ]]; then
			start_component_restored socle || die "caddy : le socle n'a pas été restauré depuis cet ensemble (backups/.restored)"
		else
			start_component_restored "${comp}" || die "${comp} n'a pas été restauré depuis cet ensemble (backups/.restored)"
		fi
	done
	[[ "${CONFIRM}" == "${SET_ID}" ]] \
		|| die "confirmation requise : relancer avec --confirm=${SET_ID} (stop arrête ces services ; aucune donnée n'est supprimée)"

	[[ "${want_caddy}" -eq 0 ]] || stop_down caddy caddy platform_compose caddy
	[[ "${want_couch}" -eq 0 ]] || stop_down couchdb couchdb platform_compose couchdb
	[[ "${want_odoo}" -eq 0 ]] || stop_down odoo odoo platform_compose odoo
	for site in ${sites}; do
		stop_down "wp-${site}" "wp-${site}" wp_compose "${site}"
	done
	if [[ -n "${sites}" && -z "$(start_running odoo-vps-wp-)" && -n "$(start_running odoo-vps-mariadb-)" ]]; then
		stop_down mariadb mariadb platform_compose mariadb
	fi
	log "terminé : composants arrêtés (${ONLY}), données conservées."
}
if [[ "${PHASE}" == "stop" ]]; then
	phase_stop
	exit 0
fi

# =====================================================================
# verify : les composants démarrés tournent et répondent. Rien n'est modifié
# (seule écriture : le journal). Les requêtes passent par une sonde sur le
# réseau Docker de la plateforme : ni Caddy, ni DNS. Chaque composant : ses
# conteneurs en marche et sains, puis une requête HTTP (sautée si les conteneurs
# ne vont pas : elle ne peut pas répondre).
# =====================================================================
COMP_OK=1
verify_problem() {
	COMP_OK=0
	log "ÉCHEC : $*"
}
verify_running() {
	local label="$1" prefix="$2" lines
	lines="$(docker ps --filter "name=^${prefix}" --format '{{.Names}} {{.Status}}')"
	if [[ -z "${lines}" ]]; then
		verify_problem "${label} : aucun conteneur en marche (${prefix}*)"
		return 1
	elif grep -qE 'unhealthy|Restarting' <<< "${lines}"; then
		verify_problem "${label} : conteneur en mauvaise santé ($(grep -E 'unhealthy|Restarting' <<< "${lines}" | head -n 1))"
		return 1
	else
		log "${label} : conteneurs en marche"
	fi
}
# verify_http <libellé> <url> <codes acceptés> [arguments wget] : jusqu'à 15 essais.
# wget sort en erreur hors 2xx (401 compris) : le code HTTP se lit dans sa sortie, pas dans son statut.
verify_http() {
	local label="$1" url="$2" accepted="$3" code="" attempt
	shift 3
	for attempt in $(seq 1 15); do
		code="$(docker run --rm --pull never --network odoo-vps-proxy --entrypoint wget "$(env_var CADDY_IMAGE)" \
			-q -S -O /dev/null -T 10 "$@" "${url}" 2>&1 | awk '/^  HTTP\//{code=$2} END{print code+0}' || true)"
		case " ${accepted} " in
			*" ${code} "*) log "${label} : HTTP ${code}"; return 0 ;;
		esac
		sleep "${VERIFY_RETRY_DELAY:-2}"
	done
	verify_problem "${label} : HTTP ${code} (attendu : ${accepted})"
}
# verify_via_caddy <url> <codes acceptés> [domaine adresse] : comme verify_http, mais vers Caddy.
# Avec « domaine adresse », le nom de site reste celui du domaine (SNI, Host) et seule l'adresse
# est imposée : le DNS est contourné. Le wget de l'image (BusyBox) ne contrôle pas le certificat.
verify_via_caddy() {
	local url="$1" accepted="$2" host="${3:-}" ip="${4:-}" code="" attempt hostarg=()
	[[ -z "${host}" ]] || hostarg=(--add-host "${host}:${ip}")
	for attempt in $(seq 1 15); do
		code="$(docker run --rm --pull never --network odoo-vps-proxy ${hostarg[@]+"${hostarg[@]}"} --entrypoint wget "$(env_var CADDY_IMAGE)" \
			-q -S -O /dev/null -T 10 "${url}" 2>&1 | awk '/^  HTTP\//{code=$2} END{print code+0}' || true)"
		case " ${accepted} " in
			*" ${code} "*) log "Caddy ${url} : HTTP ${code}"; return 0 ;;
		esac
		sleep "${VERIFY_RETRY_DELAY:-2}"
	done
	verify_problem "Caddy ${url} : HTTP ${code} (attendu : ${accepted})"
}
verify_caddy() {
	local container ip routes scheme host port upstream path accepted hp
	verify_running "Caddy" odoo-vps-caddy- || return 0
	routes="$(caddy_routes)"
	if [[ -z "${routes}" ]]; then
		verify_problem "Caddy : aucun site à contrôler dans ${ROOT}/caddy/Caddyfile ni sites/*.caddy"
		return 0
	fi
	container="$(docker ps --filter "name=^odoo-vps-caddy-" --format '{{.Names}}' | head -n 1)"
	ip="$(docker inspect -f '{{(index .NetworkSettings.Networks "odoo-vps-proxy").IPAddress}}' "${container}" 2> /dev/null || true)"
	if [[ -z "${ip}" ]]; then
		verify_problem "Caddy : adresse de ${container} introuvable sur le réseau odoo-vps-proxy"
		return 0
	fi
	while read -r scheme host port upstream; do
		case "${upstream}" in
			odoo-app) path="/web/login"; accepted="200" ;;
			wp-*) path="/wp-login.php"; accepted="200" ;;
			couchdb-app) path="/_up"; accepted="200 401" ;;
			*) path="/"; accepted="200 204 301 302 303 307 308 401 403 404" ;;
		esac
		if [[ "${host}" == "-" ]]; then
			verify_via_caddy "${scheme}://${ip}:${port}${path}" "${accepted}"
		else
			hp="${host}"
			{ [[ "${scheme}" == http && "${port}" == 80 ]] || [[ "${scheme}" == https && "${port}" == 443 ]]; } || hp="${host}:${port}"
			verify_via_caddy "${scheme}://${hp}${path}" "${accepted}" "${host}" "${ip}"
		fi
	done <<< "${routes}"
}
verify_component() {
	local comp="$1" site domain
	COMP_OK=1
	case "${comp}" in
		caddy) verify_caddy ;;
		odoo)
			verify_running "Odoo" odoo-vps-odoo- && {
				verify_http "Odoo /web/health" "http://odoo-app:8069/web/health?db_server_status=1" 200
				verify_http "Odoo /web/login" "http://odoo-app:8069/web/login" 200
			} ;;
		couchdb)
			# 401 : l'administrateur de la production est restauré, l'accès anonyme est refusé.
			verify_running "CouchDB" odoo-vps-couchdb- \
				&& verify_http "CouchDB /_up" "http://couchdb-app:5984/_up" "200 401" ;;
		wordpress:*)
			site="${comp#wordpress:}"
			domain="$(get_var "$(site_env "${site}")" WP_DOMAINS)"
			domain="${domain%% *}"
			domain="${domain#*://}"
			domain="${domain%%/*}"
			verify_running "WordPress ${site}" "odoo-vps-wp-${site}-" \
				&& verify_http "WordPress ${site} wp-login.php" "http://wp-${site}/wp-login.php" 200 \
					--header "Host: ${domain}" --header "X-Forwarded-Proto: https" ;;
	esac
	if [[ "${COMP_OK}" -eq 1 ]]; then
		printf '%s\tset=%s\tcomponent=verify:%s\tresult=ok\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(journal_field "${SET_ID}")" "$(journal_field "${comp}")" \
			>> "${ROOT}/backups/restore-runs.log"
	else
		printf '%s\tset=%s\tcomponent=verify:%s\tresult=failed\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(journal_field "${SET_ID}")" "$(journal_field "${comp}")" \
			>> "${ROOT}/backups/restore-runs.log"
	fi
}
phase_verify() {
	local comp failed=0
	[[ -n "${ONLY}" ]] || die "--only obligatoire avec verify (composants : odoo, couchdb, wordpress:<site>, caddy)"
	require_docker
	[[ -n "$(env_var CADDY_IMAGE)" ]] || die "CADDY_IMAGE absent du .env : la sonde HTTP en a besoin"
	for comp in ${ONLY//,/ }; do
		case "${comp}" in
			odoo | couchdb | caddy) ;;
			wordpress:?*) [[ -f "$(site_env "${comp#wordpress:}")" ]] || die "site WordPress ${comp#wordpress:} absent (${ROOT}/wordpress/${comp#wordpress:}/site.env)" ;;
			*) die "composant inconnu : ${comp} (vérifiables : odoo, couchdb, wordpress:<site>, caddy)" ;;
		esac
	done
	for comp in ${ONLY//,/ }; do
		log "=== vérification de ${comp} ==="
		verify_component "${comp}"
		[[ "${COMP_OK}" -eq 1 ]] || failed=$((failed + 1))
	done
	if [[ "${failed}" -eq 0 ]]; then
		if [[ ",${ONLY}," == *,caddy,* ]]; then
			log "tout est conforme : conteneurs en marche, services qui répondent, Caddy route chaque domaine (certificat non contrôlé, DNS contourné)"
		else
			log "tout est conforme : conteneurs en marche, services qui répondent (Caddy, DNS et certificats non vérifiés)"
		fi
	else
		log "${failed} composant(s) en échec"
		return 1
	fi
}
if [[ "${PHASE}" == "verify" ]]; then
	phase_verify
	exit $?
fi

BLOCKERS=()
WARNINGS=()
blocker() { BLOCKERS+=("$*"); log "BLOQUANT : $*"; }
warning() { WARNINGS+=("$*"); log "attention : $*"; }
ACTIONS=()
action() { ACTIONS+=("$*"); }

log "ensemble ${SET_ID} : ${SET}"
if [[ "${PHASE}" == "plan" ]]; then
	log "cible : ${ROOT} (lecture seule, rien n'est écrit)"
else
	log "cible : ${ROOT}"
fi

# --- 1. Ensemble : empreintes ---
read -ra SHA <<< "$(sha256_tool)"
if (cd "${SET}" && "${SHA[@]}" -c --quiet SHA256SUMS > /dev/null 2>&1); then
	log "empreintes : conformes"
else
	blocker "empreintes invalides : l'ensemble est corrompu ou modifié"
fi

# --- 2. Ensemble : complétude, d'après ce que la sauvegarde a annoncé ---
need_file() {
	[[ -s "${SET}/$1" ]] || blocker "fichier absent ou vide dans l'ensemble : $1"
}
need_file secrets.tar
need_file platform.env

ODOO=0
COUCHDB=0
SITES_IN_SET=()
while read -r component; do
	[[ -n "${component}" ]] || continue
	case "${component}" in
		odoo) ODOO=1 ;;
		couchdb) COUCHDB=1 ;;
		wordpress:*) SITES_IN_SET+=("${component#wordpress:}") ;;
		*) warning "composant annoncé inconnu de ce script : ${component}" ;;
	esac
done < <(sed -n 's/^attendu=//p' "${MANIFEST}")

databases=""
if [[ "${ODOO}" -eq 1 ]]; then
	need_file odoo/globals.sql
	need_file odoo/filestore.tar
	need_file odoo/addons.tar
	databases="$(sed -n 's/^odoo_database=//p' "${MANIFEST}")"
	[[ -n "${databases}" ]] || blocker "Odoo annoncé mais aucune base listée dans le manifeste"
	for db in ${databases}; do
		need_file "odoo/db-${db}.sql"
	done
fi
for site in ${SITES_IN_SET[@]+"${SITES_IN_SET[@]}"}; do
	need_file "wordpress/${site}/db.sql"
	need_file "wordpress/${site}/grants.sql"
	need_file "wordpress/${site}/html.tar"
	need_file "wordpress/${site}/site.env"
done
if [[ "${COUCHDB}" -eq 1 ]]; then
	need_file couchdb/data.tar
	need_file couchdb/local.tar
fi
if [[ "${ODOO}" -eq 0 && "${COUCHDB}" -eq 0 && ${#SITES_IN_SET[@]} -eq 0 ]]; then
	blocker "ensemble vide : ni Odoo, ni CouchDB, ni site WordPress annoncé"
fi
if [[ ! -s "${SET}/caddy/caddy.tar" ]]; then
	warning "pas de sauvegarde Caddy dans l'ensemble : Caddyfile d'exemple conservé, certificats à regénérer"
fi
if [[ "$(get_var "${MANIFEST}" platform_root)" != "${ROOT}" ]]; then
	warning "l'ensemble vient d'une autre racine ($(get_var "${MANIFEST}" platform_root)) : PLATFORM_ROOT sera fixé à ${ROOT}"
fi

# --- 3. Composants : tous ceux de l'ensemble, puis ceux choisis ---
COMP_ALL="socle"
[[ "${COUCHDB}" -eq 0 ]] || COMP_ALL="${COMP_ALL} couchdb"
for site in ${SITES_IN_SET[@]+"${SITES_IN_SET[@]}"}; do
	COMP_ALL="${COMP_ALL} wordpress:${site}"
done
[[ "${ODOO}" -eq 0 ]] || COMP_ALL="${COMP_ALL} odoo"

SELECTED=""
if [[ -n "${ONLY}" ]]; then
	for comp in ${ONLY//,/ }; do
		case " ${COMP_ALL} " in
			*" ${comp} "*) ;;
			*) die "composant inconnu ou absent de l'ensemble : ${comp} (disponibles : ${COMP_ALL})" ;;
		esac
	done
	for comp in ${COMP_ALL}; do
		case ",${ONLY}," in
			*",${comp},"*) SELECTED="${SELECTED:+${SELECTED} }${comp}" ;;
		esac
	done
elif [[ "${PHASE}" == "apply" ]]; then
	die "--only obligatoire avec apply (composants de cet ensemble : ${COMP_ALL} ; disponibles pour l'instant : ${AVAILABLE_APPLY})"
else
	SELECTED="${COMP_ALL}"
fi
if [[ "${PHASE}" == "apply" ]]; then
	for comp in ${SELECTED}; do
		case " ${AVAILABLE_APPLY} " in
			*" ${comp%%:*} "*) ;;
			*) die "apply n'est pas encore disponible pour : ${comp} (disponibles : ${AVAILABLE_APPLY})" ;;
		esac
	done
fi

# Témoin : composant déjà restauré depuis cet ensemble ?
RESTORED_FILE="${ROOT}/backups/.restored"
component_done() {
	[[ -f "${RESTORED_FILE}" ]] || return 1
	awk -F'\t' -v id="${SET_ID}" -v c="$1" '$1 == id && $2 == c { found = 1 } END { exit !found }' "${RESTORED_FILE}"
}
socle_restored() {
	[[ -f "${RESTORED_FILE}" ]] && awk -F'\t' '$2 == "socle" { found = 1 } END { exit !found }' "${RESTORED_FILE}"
}

# --- 4. Docker et état de chaque composant ---
DOCKER_OK=0
if docker info > /dev/null 2>&1; then
	DOCKER_OK=1
else
	warning "moteur Docker injoignable : images et conteneurs non vérifiés"
fi

no_containers() {
	[[ "${DOCKER_OK}" -eq 1 ]] || return 0
	local found
	found="$(docker ps -a --filter "name=^$1" --format '{{.Names}}' | tr '\n' ' ')"
	[[ -z "${found}" ]] || blocker "cible non vierge : conteneurs existants (${found% })"
	return 0
}
# Dossier existant avec du contenu ? Illisible veut dire utilisé par un conteneur.
dir_has_entries() {
	[[ -d "$1" ]] || return 1
	[[ ! -r "$1" ]] && return 0
	[[ -n "$(find "$1" -mindepth 1 -maxdepth 1 2> /dev/null | head -n 1 || true)" ]]
}

check_socle() {
	local used dir
	used="$(find "${ROOT}/secrets" -type f -not -path "${ROOT}/secrets/backup/*" 2> /dev/null | head -n 3 || true)"
	if [[ -n "${used}" ]]; then
		blocker "cible non vierge : secrets déjà présents (ex. $(echo "${used}" | head -n 1))"
	fi
	for dir in caddy/data caddy/config caddy/sites; do
		if dir_has_entries "${ROOT}/${dir}"; then
			blocker "cible non vierge : ${ROOT}/${dir} n'est pas vide"
		fi
	done
	no_containers odoo-vps-caddy-
	action "socle : extraire secrets.tar (sans écraser l'existant, secrets/backup conservé), restaurer Caddy, remplacer .env par platform.env (PLATFORM_ROOT=${ROOT}, ancien .env gardé)"
}
check_couchdb() {
	if couchdb_has_data; then
		blocker "cible non vierge : données CouchDB présentes (${ROOT}/couchdb/data)"
	fi
	if dir_has_entries "${ROOT}/couchdb/local.d"; then
		blocker "cible non vierge : ${ROOT}/couchdb/local.d n'est pas vide"
	fi
	no_containers odoo-vps-couchdb-
	action "CouchDB : extraire données et réglages"
}
MARIA_CHECKED=0
check_wordpress() {
	local site="$1"
	if [[ -f "$(site_env "${site}")" ]]; then
		blocker "cible non vierge : site WordPress ${site} déjà présent"
	fi
	# La MariaDB est commune à tous les sites et n'est pas dans la sauvegarde : apply
	# la reconstruit neuve, une seule fois. Une MariaDB déjà initialisée n'est jamais modifiée.
	if [[ "${MARIA_CHECKED}" -eq 0 ]]; then
		MARIA_CHECKED=1
		if maria_has_data; then
			blocker "MariaDB déjà initialisée (${ROOT}/mariadb/data) : ajouter un site à une plateforme en marche avec scripts/wordpress.sh import"
		fi
	fi
	no_containers "odoo-vps-wp-${site}-"
	action "WordPress ${site} : créer base et utilisateur, importer la base, extraire les fichiers"
}
check_odoo() {
	local dir
	if pg_has_data; then
		blocker "cible non vierge : données PostgreSQL présentes (${ROOT}/odoo/postgres)"
	fi
	for dir in odoo/filestore odoo/addons; do
		if dir_has_entries "${ROOT}/${dir}"; then
			blocker "cible non vierge : ${ROOT}/${dir} n'est pas vide"
		fi
	done
	no_containers odoo-vps-odoo-
	action "Odoo : importer les rôles et la base ${databases//$'\n'/, } dans une PostgreSQL neuve, extraire filestore et addons"
}

IMAGE_VARS=""
add_image_var() {
	case " ${IMAGE_VARS} " in
		*" $1 "*) ;;
		*) IMAGE_VARS="${IMAGE_VARS:+${IMAGE_VARS} }$1" ;;
	esac
}
PENDING=""
for comp in ${SELECTED}; do
	if component_done "${comp}"; then
		log "composant ${comp} : déjà restauré depuis cet ensemble, ignoré"
		continue
	fi
	PENDING="${PENDING:+${PENDING} }${comp}"
	case "${comp}" in
		socle)
			check_socle
			add_image_var CADDY_IMAGE ;;
		couchdb)
			check_couchdb
			add_image_var COUCHDB_IMAGE ;;
		wordpress:*)
			check_wordpress "${comp#wordpress:}"
			add_image_var MARIADB_IMAGE
			add_image_var WORDPRESS_IMAGE
			add_image_var WORDPRESS_CLI_IMAGE
			# Un site peut avoir sa propre image (site.env) : à contrôler aussi.
			site_image="$(get_var "${SET}/wordpress/${comp#wordpress:}/site.env" WORDPRESS_IMAGE)"
			[[ -z "${site_image}" || "${site_image}" == "$(get_var "${SET}/platform.env" WORDPRESS_IMAGE)" ]] \
				|| add_image_var "WORDPRESS_IMAGE:${comp#wordpress:}" ;;
		odoo)
			check_odoo
			add_image_var ODOO_IMAGE
			add_image_var POSTGRES_IMAGE ;;
	esac
done
others=""
if [[ " ${PENDING} " == *" wordpress:"* ]]; then
	for site in ${SITES_IN_SET[@]+"${SITES_IN_SET[@]}"}; do
		[[ " ${PENDING} " == *" wordpress:${site} "* ]] || others="${others:+${others} }${site}"
	done
	[[ -z "${others}" ]] || warning "MariaDB n'est restaurée qu'une fois : les autres sites de l'ensemble (${others}) ne pourront plus l'être par apply, seulement par scripts/wordpress.sh import"
fi
if [[ "${PHASE}" == "apply" && -n "${PENDING}" && " ${PENDING} " != *" socle "* ]] && ! socle_restored; then
	blocker "le socle (secrets, .env) doit être restauré d'abord : --only socle"
fi

# --- 5. Images des composants à restaurer ---
# Une image à ID local est-elle dans S3 (sauvegardée par --images-only) ?
# 0 : oui ; 1 : non ; 2 : S3 non interrogeable (raison dans S3_WHY). Lecture
# seule : une requête restic. RESTIC_IMAGE et la région viennent de l'ensemble
# (la cible neuve n'a pas encore de références d'images dans son .env).
S3_WHY=""
s3_image_state() {
	local restic_ref region out
	restic_ref="$(get_var "${SET}/platform.env" RESTIC_IMAGE)"
	region="$(get_var "${SET}/platform.env" BACKUP_S3_REGION)"
	if ! s3_configured; then
		S3_WHY="S3 non configuré (fournir ${ROOT}/secrets/backup/)"
		return 2
	fi
	if [[ -z "${restic_ref}" ]] || ! image_present "${restic_ref}"; then
		S3_WHY="RESTIC_IMAGE absente (docker pull ${restic_ref:-<RESTIC_IMAGE>}, puis relancer plan)"
		return 2
	fi
	out="$(RESTIC_IMAGE="${restic_ref}" BACKUP_S3_REGION="${region}" platform_compose backup run --rm -T restic \
		snapshots --host odoo-vps --tag "image:$1" --json < /dev/null 2> /dev/null | tr -d ' \r\n')" || {
		S3_WHY="dépôt S3 inaccessible"
		return 2
	}
	[[ -n "${out}" && "${out}" != "[]" ]]
}

# Origine d'une image : present | set | s3 | s3-absent | s3-inconnu | pull | bloquant | inconnu
IMG_KIND=""
image_kind() {
	local var="$1" ref="$2" state=0
	if [[ "${DOCKER_OK}" -eq 0 ]]; then
		IMG_KIND="inconnu"
	elif image_present "${ref}"; then
		IMG_KIND="present"
	elif [[ -s "${SET}/images/${var}.tar" ]]; then
		IMG_KIND="set"
	elif [[ "${ref}" == sha256:* ]]; then
		s3_image_state "${ref}" || state=$?
		case "${state}" in
			0) IMG_KIND="s3" ;;
			1) IMG_KIND="s3-absent" ;;
			*) IMG_KIND="s3-inconnu" ;;
		esac
	elif [[ "${ref}" == *@sha256:* ]]; then
		IMG_KIND="pull"
	else
		IMG_KIND="bloquant"
	fi
}

PULL_VARS=""
IMG_FETCH=0
for var in ${IMAGE_VARS}; do
	# WORDPRESS_IMAGE:<site> : image propre à un site (site.env), sinon platform.env.
	if [[ "${var}" == *:* ]]; then
		ref="$(get_var "${SET}/wordpress/${var#*:}/site.env" "${var%%:*}")"
		label="${var%%:*} (site ${var#*:})"
	else
		ref="$(get_var "${SET}/platform.env" "${var}")"
		label="${var}"
	fi
	if [[ -z "${ref}" ]]; then
		blocker "${label} vide dans l'ensemble"
		continue
	fi
	image_kind "${var}" "${ref}"
	case "${IMG_KIND}" in
		inconnu) log "image ${label} : ${ref} (non vérifiée, Docker injoignable)" ;;
		present) log "image ${label} : présente (${ref})" ;;
		set)
			log "image ${label} : à charger depuis l'ensemble (images/${var}.tar)"
			action "image ${label} : docker image load depuis l'ensemble" ;;
		s3)
			IMG_FETCH=$((IMG_FETCH + 1))
			log "image ${label} : récupérable depuis S3 (image:${ref})"
			action "image ${label} : charger depuis S3 (platform-fetch.sh load-image ${ref})" ;;
		s3-absent) blocker "image ${label} absente (ID local ${ref}), ni dans l'ensemble ni dans S3 : lancer scripts/platform-backup.sh --images-only sur le serveur d'origine" ;;
		s3-inconnu) blocker "image ${label} absente (ID local ${ref}), copie S3 non vérifiable : ${S3_WHY}" ;;
		pull)
			IMG_FETCH=$((IMG_FETCH + 1))
			PULL_VARS="${PULL_VARS} ${var} "
			warning "image ${label} absente : sera téléchargée par digest (${ref}), seulement avec --pull-images"
			action "image ${label} : docker pull ${ref} (--pull-images)" ;;
		*) blocker "image ${label} absente, non téléchargeable (${ref}) et absente de l'ensemble" ;;
	esac
done

# --- 6. Espace disque (estimation : 2 x la taille de l'ensemble) ---
set_kb="$(du -sk "${SET}" | cut -f1)"
free_kb="$(df -Pk "${ROOT}" | awk 'NR==2 {print $4}')"
if [[ -n "${free_kb}" && "${free_kb}" -lt $((set_kb * 2)) ]]; then
	blocker "espace disque insuffisant : $((free_kb / 1024)) Mo libres, $((set_kb * 2 / 1024)) Mo estimés (2 x l'ensemble)"
else
	log "espace disque : $((free_kb / 1024)) Mo libres pour environ $((set_kb * 2 / 1024)) Mo estimés"
fi
# La taille d'une image à télécharger ou à charger depuis S3 n'est pas connue
# avant de l'avoir : elle s'ajoute à l'estimation (plusieurs Go sur un cas réel).
[[ "${IMG_FETCH}" -eq 0 ]] \
	|| log "espace disque : ${IMG_FETCH} image(s) à télécharger ou charger : taille non comptée dans l'estimation ci-dessus"

# --- 7. Versions : ce qui sera restauré ---
for key in postgres_version odoo_version mariadb_version repo_commit; do
	value="$(get_var "${MANIFEST}" "${key}")"
	[[ -z "${value}" ]] || log "manifeste : ${key}=${value}"
done
current="$(git -C "${REPO_DIR}" rev-parse HEAD 2> /dev/null || echo inconnu)"
saved="$(get_var "${MANIFEST}" repo_commit)"
if [[ -n "${saved}" && "${saved}" != "inconnu" && "${current}" != "${saved}" ]]; then
	warning "le dépôt est sur ${current:0:12}, l'ensemble a été fait sur ${saved:0:12} : modèles Compose possiblement différents (reprendre le dépôt de la sauvegarde : git checkout ${saved:0:12})"
fi

# --- Plan et verdict ---
log "--- ce que apply ferait (composants : ${SELECTED}) ---"
for item in ${ACTIONS[@]+"${ACTIONS[@]}"}; do
	log "  - ${item}"
done
log "--- verdict ---"
if [[ ${#BLOCKERS[@]} -gt 0 ]]; then
	log "NON PRÊT : ${#BLOCKERS[@]} point(s) bloquant(s), ${#WARNINGS[@]} avertissement(s)"
	exit 1
fi
log "PRÊT : aucun point bloquant, ${#WARNINGS[@]} avertissement(s)"
if [[ "${PHASE}" == "plan" ]]; then
	available_selected=""
	for comp in ${PENDING}; do
		case " ${AVAILABLE_APPLY} " in
			*" ${comp} "*) available_selected="${available_selected:+${available_selected},}${comp}" ;;
		esac
	done
	# Même argument que celui donné au plan (le dossier peut s'appeler s3-<id>),
	# et --pull-images si une image d'un composant applicable est à télécharger.
	hint_set="${SET_ARG}"
	[[ "${hint_set}" != latest ]] || hint_set="${SET_ID}"
	pull_flag=""
	case ",${available_selected}," in
		*,socle,*) [[ "${PULL_VARS}" != *" CADDY_IMAGE "* ]] || pull_flag=" --pull-images" ;;
	esac
	case ",${available_selected}," in
		*,couchdb,*) [[ "${PULL_VARS}" != *" COUCHDB_IMAGE "* ]] || pull_flag=" --pull-images" ;;
	esac
	[[ -z "${available_selected}" ]] \
		|| log "pour appliquer : scripts/platform-restore.sh \"${ROOT}\" apply $(printf '%q' "${hint_set}") --only ${available_selected} --confirm=${SET_ID}${pull_flag}"
	exit 0
fi

# =====================================================================
# apply : écriture. Tout ce qui précède est en lecture seule.
# =====================================================================
[[ "$(id -u)" -ne 0 ]] || die "ne pas lancer avec sudo ni en root : utiliser l'utilisateur du groupe docker"
[[ "${DOCKER_OK}" -eq 1 ]] || die "moteur Docker injoignable : apply impossible"
[[ "${CONFIRM}" == "${SET_ID}" ]] \
	|| die "confirmation requise : relancer avec --confirm=${SET_ID} (après avoir lu le plan ci-dessus)"
if [[ -z "${PENDING}" ]]; then
	log "rien à faire : tous les composants choisis sont déjà restaurés depuis cet ensemble"
	exit 0
fi

umask 077
TOOL_IMAGE="$(get_var "${SET}/platform.env" CADDY_IMAGE)"
LOCK="${ROOT}/backups/.restore.lock"
STAGE="${ROOT}/backups/.restore-${SET_ID}-$$"
LOCKED=0
CURRENT=""
START=0
PG_NAME=""
MARIA_NAME=""
record() {
	printf '%s\tset=%s\tcomponent=%s\tresult=%s\tduree=%ss\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
		"$(journal_field "${SET_ID}")" "$(journal_field "$1")" "$2" "$(($(date +%s) - START))" >> "${ROOT}/backups/restore-runs.log"
}
cleanup() {
	local status=$?
	if [[ -n "${PG_NAME}" ]]; then
		docker rm -f "${PG_NAME}" > /dev/null 2>&1 || true
	fi
	if [[ -n "${MARIA_NAME}" ]]; then
		docker rm -f "${MARIA_NAME}" > /dev/null 2>&1 || true
	fi
	if [[ -d "${STAGE}" ]]; then
		docker run --rm --pull never --network none -v "${ROOT}/backups:/parent" --entrypoint rm \
			"${TOOL_IMAGE}" -rf "/parent/$(basename "${STAGE}")" > /dev/null 2>&1 || true
	fi
	if [[ "${status}" -ne 0 && -n "${CURRENT}" ]]; then
		record "${CURRENT}" "failed"
	fi
	[[ "${LOCKED}" -eq 0 ]] || rmdir "${LOCK}" 2> /dev/null || true
}
trap cleanup EXIT

mkdir "${LOCK}" 2> /dev/null || die "une restauration est déjà en cours (${LOCK})"
LOCKED=1

# Chemin vu depuis le conteneur : la racine est montée en /platform.
in_platform() { echo "/platform${1#"${ROOT}"}"; }

# Extrait une archive dans un dossier existant, en root : propriétaires et
# modes d'origine rétablis, y compris ceux du dossier lui-même.
root_extract() {
	docker run --rm --pull never --network none -v "$1:/archive:ro" -v "$2:/dest" \
		--entrypoint tar "${TOOL_IMAGE}" -xf /archive -C /dest
}
# Déplace chaque entrée de <source> vers <dest>, sans jamais écraser : un
# dossier existant mais vide est remplacé, un Caddyfile existant est gardé sous
# Caddyfile.avant-restauration, tout autre existant est conservé (affiché).
root_place() {
	docker run --rm --pull never --network none -v "${ROOT}:/platform" --entrypoint sh "${TOOL_IMAGE}" -c '
set -eu
for src in "$1"/* "$1"/.[!.]*; do
	[ -e "$src" ] || continue
	name="${src##*/}"
	dst="$2/$name"
	if [ -e "$dst" ]; then
		if [ -d "$dst" ] && rmdir "$dst" 2> /dev/null; then
			:
		elif [ "$name" = Caddyfile ] && [ -f "$dst" ]; then
			mv "$dst" "$2/Caddyfile.avant-restauration"
		else
			echo "conservé : $name"
			continue
		fi
	fi
	mv "$src" "$dst"
done' sh "$(in_platform "$1")" "$(in_platform "$2")"
}
# Remplace un dossier vide de la cible par le dossier extrait.
root_swap() {
	docker run --rm --pull never --network none -v "${ROOT}:/platform" --entrypoint sh "${TOOL_IMAGE}" -c '
set -eu
if [ -e "$2" ]; then rmdir "$2"; fi
mv "$1" "$2"' sh "$(in_platform "$1")" "$(in_platform "$2")"
}

load_image() {
	local var="$1" ref="$2"
	image_kind "${var}" "${ref}"
	case "${IMG_KIND}" in
		present) log "image ${var} : présente" ;;
		set)
			log "image ${var} : chargement depuis l'ensemble"
			docker image load < "${SET}/images/${var}.tar" > /dev/null
			image_present "${ref}" || die "image chargée mais ${ref} absente ensuite : ce moteur Docker ne conserve pas l'ID" ;;
		s3)
			socle_restored || die "image ${var} : le chargement depuis S3 exige le socle restauré (secrets/backup, .env)"
			"${SCRIPT_DIR}/platform-fetch.sh" "${ROOT}" load-image "${ref}" ;;
		pull)
			[[ "${PULL_IMAGES}" -eq 1 ]] || die "image ${var} absente (${ref}) : relancer avec --pull-images pour la télécharger par digest"
			log "image ${var} : téléchargement ${ref}"
			docker pull -q "${ref}" > /dev/null
			image_present "${ref}" || die "image ${var} : ${ref} absente après le téléchargement" ;;
		*) die "image ${var} : état inattendu (${IMG_KIND})" ;;
	esac
}
load_images_for() {
	local var
	for var in "$@"; do
		if [[ "${var}" == *:* ]]; then
			# WORDPRESS_IMAGE:<site> : image propre à un site (site.env).
			load_image "${var}" "$(get_var "${SET}/wordpress/${var#*:}/site.env" "${var%%:*}")"
		else
			load_image "${var}" "$(get_var "${SET}/platform.env" "${var}")"
		fi
	done
}
mark_restored() {
	printf '%s\t%s\t%s\n' "${SET_ID}" "$1" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "${RESTORED_FILE}"
}

apply_socle() {
	local kept env_new
	mkdir -p "${STAGE}/secrets"
	log "socle : secrets"
	root_extract "${SET}/secrets.tar" "${STAGE}/secrets"
	kept="$(root_place "${STAGE}/secrets" "${ROOT}/secrets")"
	[[ -z "${kept}" ]] || log "socle : $(echo "${kept}" | tr '\n' ';')"
	if [[ -s "${SET}/caddy/caddy.tar" ]]; then
		mkdir -p "${STAGE}/caddy"
		log "socle : Caddy (configuration, certificats)"
		root_extract "${SET}/caddy/caddy.tar" "${STAGE}/caddy"
		kept="$(root_place "${STAGE}/caddy" "${ROOT}/caddy")"
		[[ -z "${kept}" ]] || log "socle : $(echo "${kept}" | tr '\n' ';')"
	fi
	# .env : celui de l'ensemble, PLATFORM_ROOT fixé à cette racine ; l'ancien est gardé.
	env_new="${ROOT}/.env.restauration-$$"
	{
		printf "PLATFORM_ROOT='%s'\n" "${ROOT}"
		sed '/^PLATFORM_ROOT=/d' "${SET}/platform.env"
	} > "${env_new}"
	[[ -e "${ROOT}/.env.avant-restauration" ]] || cp -p "${ROOT}/.env" "${ROOT}/.env.avant-restauration"
	mv "${env_new}" "${ROOT}/.env"
	[[ "$(get_var "${ROOT}/.env" PLATFORM_ROOT)" == "${ROOT}" ]] || die "PLATFORM_ROOT du .env restauré incorrect"
	mark_restored socle
	log "socle : fichiers en place (.env précédent : ${ROOT}/.env.avant-restauration)"
	# Vérifications : configuration Compose (Odoo présent), syntaxe Caddy.
	if [[ "${ODOO}" -eq 1 ]]; then
		"${SCRIPT_DIR}/check-platform.sh" "${ROOT}" || die "socle : check-platform.sh en échec sur la configuration restaurée"
	fi
	if [[ -f "${ROOT}/caddy/Caddyfile" ]]; then
		docker run --rm --pull never --network none \
			-v "${ROOT}/caddy/Caddyfile:/etc/caddy/Caddyfile:ro" -v "${ROOT}/caddy/sites:/etc/caddy/sites:ro" \
			"${TOOL_IMAGE}" caddy validate --config /etc/caddy/Caddyfile > /dev/null 2>&1 \
			|| warning "caddy validate en échec sur le Caddyfile restauré (à revoir avant le démarrage)"
	fi
}

apply_couchdb() {
	mkdir -p "${STAGE}/couchdb-data" "${STAGE}/couchdb-local"
	log "CouchDB : données"
	root_extract "${SET}/couchdb/data.tar" "${STAGE}/couchdb-data"
	log "CouchDB : réglages"
	root_extract "${SET}/couchdb/local.tar" "${STAGE}/couchdb-local"
	root_swap "${STAGE}/couchdb-data" "${ROOT}/couchdb/data"
	root_swap "${STAGE}/couchdb-local" "${ROOT}/couchdb/local.d"
	couchdb_has_data || die "CouchDB : données absentes après la restauration"
	mark_restored couchdb
	log "CouchDB : fichiers en place"
}

# Odoo : un PostgreSQL jetable (sans réseau) travaille sur un dossier de travail ;
# les rôles puis chaque base y sont importés et contrôlés (au moins un module
# installé, chaque fichier joint référencé présent dans le filestore extrait),
# puis le conteneur est supprimé et postgres, filestore et addons sont déplacés
# par renommage. Rien n'arrive dans la racine avant la fin des contrôles.
apply_odoo() {
	local pg_image pg_user pg_db db out errors attempt ready modules result total missing
	pg_image="$(get_var "${SET}/platform.env" POSTGRES_IMAGE)"
	pg_user="$(get_var "${SET}/platform.env" POSTGRES_USER)"
	[[ -n "${pg_user}" ]] || pg_user=odoo
	# Comme platform/odoo/compose.yaml : sans POSTGRES_DB, l'image crée une base du
	# nom de l'utilisateur et l'import d'un dump --create échoue (« already exists »).
	pg_db="$(get_var "${SET}/platform.env" POSTGRES_DB)"
	[[ -n "${pg_db}" ]] || pg_db=postgres
	[[ -s "${ROOT}/secrets/odoo/postgres_password" ]] \
		|| die "Odoo : secrets/odoo/postgres_password absent ou illisible (socle restauré avec un autre UID que le vôtre ?)"
	mkdir -p "${STAGE}/odoo-filestore" "${STAGE}/odoo-addons" "${STAGE}/odoo-postgres"
	log "Odoo : filestore et addons"
	root_extract "${SET}/odoo/filestore.tar" "${STAGE}/odoo-filestore"
	root_extract "${SET}/odoo/addons.tar" "${STAGE}/odoo-addons"

	PG_NAME="odoo-vps-restore-pg-$$"
	log "Odoo : PostgreSQL temporaire, sans réseau"
	docker run -d --pull never --name "${PG_NAME}" --network none \
		-e POSTGRES_USER="${pg_user}" -e POSTGRES_DB="${pg_db}" -e POSTGRES_PASSWORD_FILE=/run/secrets/postgres_password \
		-v "${ROOT}/secrets/odoo/postgres_password:/run/secrets/postgres_password:ro" \
		-v "${STAGE}/odoo-postgres:/var/lib/postgresql/data" \
		"${pg_image}" > /dev/null
	ready=0
	for attempt in $(seq 1 60); do
		if docker exec "${PG_NAME}" pg_isready -U "${pg_user}" -h 127.0.0.1 -q > /dev/null 2>&1; then
			ready=1
			break
		fi
		sleep 1
	done
	[[ "${ready}" -eq 1 ]] || die "Odoo : PostgreSQL temporaire injoignable (docker logs ${PG_NAME})"

	log "Odoo : rôles"
	# Le rôle de POSTGRES_USER existe déjà dans la base neuve : seule erreur tolérée.
	out="$(docker exec -i "${PG_NAME}" psql -U "${pg_user}" -q -d postgres < "${SET}/odoo/globals.sql" 2>&1 || true)"
	errors="$(printf '%s\n' "${out}" | grep -i 'error' | grep -vF "role \"${pg_user}\" already exists" || true)"
	[[ -z "${errors}" ]] || die "Odoo : import des rôles en erreur : ${errors}"
	for db in ${databases}; do
		log "Odoo : base ${db}"
		docker exec -i "${PG_NAME}" psql -U "${pg_user}" -v ON_ERROR_STOP=1 -q -d postgres \
			< "${SET}/odoo/db-${db}.sql" > /dev/null || die "Odoo : import de la base ${db} en erreur"
	done

	for db in ${databases}; do
		modules="$(docker exec "${PG_NAME}" psql -U "${pg_user}" -AtX -d "${db}" \
			-c "SELECT count(*) FROM ir_module_module WHERE state='installed'")"
		[[ "${modules}" =~ ^[0-9]+$ && "${modules}" -gt 0 ]] || die "Odoo ${db} : aucun module installé"
		docker exec "${PG_NAME}" psql -U "${pg_user}" -AtX -d "${db}" \
			-c "SELECT DISTINCT store_fname FROM ir_attachment WHERE store_fname IS NOT NULL" > "${STAGE}/attachments-${db}.txt"
		# Le filestore extrait appartient à d'autres utilisateurs : le contrôle se fait en conteneur root.
		result="$(docker run --rm --pull never --network none \
			-v "${STAGE}/odoo-filestore:/fs:ro" -v "${STAGE}/attachments-${db}.txt:/list:ro" \
			--entrypoint sh "${TOOL_IMAGE}" -c '
total=0; missing=0
while IFS= read -r name; do
	[ -n "$name" ] || continue
	total=$((total + 1))
	[ -f "/fs/filestore/$1/$name" ] || missing=$((missing + 1))
done < /list
echo "$total $missing"' sh "${db}")"
		total="${result% *}"
		missing="${result#* }"
		[[ "${missing}" -eq 0 ]] || die "Odoo ${db} : ${missing}/${total} fichiers joints absents du filestore"
		log "Odoo ${db} : ${modules} modules installés, ${total} fichiers joints tous présents"
	done

	log "Odoo : arrêt du PostgreSQL temporaire"
	docker stop -t 120 "${PG_NAME}" > /dev/null
	docker rm "${PG_NAME}" > /dev/null
	PG_NAME=""
	root_swap "${STAGE}/odoo-postgres" "${ROOT}/odoo/postgres"
	root_swap "${STAGE}/odoo-filestore" "${ROOT}/odoo/filestore"
	root_swap "${STAGE}/odoo-addons" "${ROOT}/odoo/addons"
	pg_has_data || die "Odoo : données PostgreSQL absentes après la restauration"
	mark_restored odoo
	log "Odoo : fichiers et base en place"
}

# WordPress : une seule MariaDB jetable (sans réseau) pour tous les sites choisis,
# car la MariaDB de la plateforme est commune et la sauvegarde n'en contient pas le
# dossier de données. Pour chaque site : base, utilisateur et droits d'origine
# (grants.sql), import avec les seuls droits du site, contrôles (une table au moins,
# option siteurl). Puis le conteneur est supprimé et mariadb/data, le html de chaque
# site et enfin son site.env (témoin « site présent ») sont posés. Rien n'arrive
# dans la racine avant la fin des contrôles.
apply_wordpress() {
	local site src db prefix password tables siteurl attempt ready
	[[ -s "${ROOT}/secrets/mariadb/root_password" ]] \
		|| die "WordPress : secrets/mariadb/root_password absent ou illisible (socle restauré avec un autre UID que le vôtre ?)"
	mkdir -p "${STAGE}/mariadb-data"
	for site in "$@"; do
		[[ -s "${ROOT}/secrets/wordpress/${site}/db_password" ]] \
			|| die "WordPress ${site} : secrets/wordpress/${site}/db_password absent ou illisible"
		mkdir -p "${STAGE}/wordpress-${site}"
		log "WordPress ${site} : fichiers"
		root_extract "${SET}/wordpress/${site}/html.tar" "${STAGE}/wordpress-${site}"
	done

	MARIA_NAME="odoo-vps-restore-maria-$$"
	log "WordPress : MariaDB temporaire, sans réseau"
	docker run -d --pull never --name "${MARIA_NAME}" --network none \
		-e MARIADB_ROOT_PASSWORD_FILE=/run/secrets/mariadb_root_password \
		-v "${ROOT}/secrets/mariadb/root_password:/run/secrets/mariadb_root_password:ro" \
		-v "${STAGE}/mariadb-data:/var/lib/mysql" \
		"$(get_var "${SET}/platform.env" MARIADB_IMAGE)" > /dev/null
	maria_root() {
		docker exec -i "${MARIA_NAME}" sh -c 'MYSQL_PWD="$(cat /run/secrets/mariadb_root_password)" exec mariadb -uroot "$@"' sh "$@"
	}
	# Connexion TCP : le serveur temporaire de l'initialisation n'écoute que sur son socket.
	ready=0
	for attempt in $(seq 1 90); do
		if docker exec "${MARIA_NAME}" sh -c 'MYSQL_PWD="$(cat /run/secrets/mariadb_root_password)" exec mariadb-admin ping -uroot -h 127.0.0.1 --protocol=tcp --silent' > /dev/null 2>&1; then
			ready=1
			break
		fi
		sleep 1
	done
	[[ "${ready}" -eq 1 ]] || die "WordPress : MariaDB temporaire injoignable (docker logs ${MARIA_NAME})"

	for site in "$@"; do
		src="${SET}/wordpress/${site}"
		db="$(get_var "${src}/site.env" WP_DB_NAME)"
		prefix="$(get_var "${src}/site.env" WP_TABLE_PREFIX)"
		[[ -n "${db}" && -n "${prefix}" ]] || die "WordPress ${site} : WP_DB_NAME ou WP_TABLE_PREFIX absent de site.env"
		password="$(cat "${ROOT}/secrets/wordpress/${site}/db_password")"
		log "WordPress ${site} : base ${db}, utilisateur et droits"
		maria_root <<-EOF || die "WordPress ${site} : création de la base en erreur"
			CREATE DATABASE \`${db}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
		EOF
		maria_root < "${src}/grants.sql" || die "WordPress ${site} : utilisateur et droits (grants.sql) en erreur"
		log "WordPress ${site} : import de la base avec les droits du site"
		MYSQL_PWD="${password}" docker exec -i -e MYSQL_PWD "${MARIA_NAME}" mariadb -h 127.0.0.1 -u "${db}" "${db}" \
			< "${src}/db.sql" || die "WordPress ${site} : import SQL en erreur"
		tables="$(maria_root -N -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='${db}'")"
		[[ "${tables}" =~ ^[0-9]+$ && "${tables}" -gt 0 ]] || die "WordPress ${site} : aucune table dans la base ${db}"
		siteurl="$(maria_root -N -e "SELECT option_value FROM \`${db}\`.\`${prefix}options\` WHERE option_name='siteurl'")"
		[[ -n "${siteurl}" ]] || die "WordPress ${site} : option siteurl absente (${prefix}options)"
		log "WordPress ${site} : ${tables} tables, siteurl ${siteurl}"
	done

	log "WordPress : arrêt de la MariaDB temporaire"
	docker stop -t 120 "${MARIA_NAME}" > /dev/null
	docker rm "${MARIA_NAME}" > /dev/null
	MARIA_NAME=""
	root_swap "${STAGE}/mariadb-data" "${ROOT}/mariadb/data"
	maria_has_data || die "WordPress : données MariaDB absentes après la restauration"
	for site in "$@"; do
		mkdir -p "${ROOT}/wordpress/${site}"
		root_swap "${STAGE}/wordpress-${site}" "${ROOT}/wordpress/${site}/html"
		# site.env en dernier : sa présence dit que le site existe.
		cp "${SET}/wordpress/${site}/site.env" "$(site_env "${site}")"
	done
}

mkdir -p "${STAGE}"
WP_SITES=""
WP_DONE=0
for comp in ${PENDING}; do
	[[ "${comp}" != wordpress:* ]] || WP_SITES="${WP_SITES:+${WP_SITES} }${comp#wordpress:}"
done
for comp in ${PENDING}; do
	CURRENT="${comp}"
	START="$(date +%s)"
	log "=== composant ${comp} ==="
	case "${comp}" in
		socle)
			load_images_for CADDY_IMAGE
			apply_socle ;;
		couchdb)
			load_images_for COUCHDB_IMAGE
			apply_couchdb ;;
		odoo)
			load_images_for ODOO_IMAGE POSTGRES_IMAGE
			apply_odoo ;;
		wordpress:*)
			# Une seule MariaDB pour tous les sites choisis : restaurés au premier.
			if [[ "${WP_DONE}" -eq 0 ]]; then
				load_images_for MARIADB_IMAGE WORDPRESS_IMAGE WORDPRESS_CLI_IMAGE
				for site in ${WP_SITES}; do
					site_image="$(get_var "${SET}/wordpress/${site}/site.env" WORDPRESS_IMAGE)"
					[[ -z "${site_image}" || "${site_image}" == "$(get_var "${SET}/platform.env" WORDPRESS_IMAGE)" ]] \
						|| load_images_for "WORDPRESS_IMAGE:${site}"
				done
				# shellcheck disable=SC2086
				apply_wordpress ${WP_SITES}
				WP_DONE=1
			fi
			mark_restored "${comp}" ;;
	esac
	record "${comp}" "ok"
	CURRENT=""
done
log "terminé : fichiers restaurés (${PENDING}). Aucun service démarré : étape suivante, le démarrage."
