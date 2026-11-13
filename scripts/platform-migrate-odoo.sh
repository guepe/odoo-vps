#!/usr/bin/env bash
# Commandes passées aux conteneurs entre apostrophes : évaluées dans le conteneur.
# shellcheck disable=SC2016
set -euo pipefail

# Déplacement d'Odoo de l'installation historique (ex. ~/apps/odoo-vps) vers
# la plateforme /srv/docker, SANS mise à niveau : mêmes images (par ID), mêmes
# données copiées à l'identique, aucun build, pull, -i ou -u. La source n'est
# jamais modifiée (copie, pas déplacement) : elle reste le point de retour.
#
# Phases, à lancer dans l'ordre (voir platform/README.md, « Déplacement Odoo ») :
#   inventory   <ancien> <racine>  source en marche : relève images, versions,
#                                  modules installés ; fige ODOO_IMAGE et
#                                  POSTGRES_IMAGE (IDs exacts) dans la cible
#   freeze-copy <ancien> <racine>  arrête Odoo et Caddy de la source, dump de
#                                  point de retour, arrête PostgreSQL, copie
#                                  données, addons, secrets, Caddy vers la cible
#   start       <ancien> <racine>  source arrêtée : démarre la cible et vérifie
#                                  images, versions et modules = inventaire
#   rollback    <ancien> <racine>  arrête la cible (données conservées) et
#                                  relance la source sur ses données intactes
#
# <ancien> : dossier de l'installation historique (son compose.yaml, .env,
# config/odoo.conf, postgres/, filestore/, addons/, caddy/).
# <racine> : racine préparée (scripts/prepare-platform.sh), dossiers de
# données Odoo vides. Fichiers produits : <racine>/backups/migration/.

LOG_PREFIX="migrate-odoo"
# shellcheck source=lib/platform.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/platform.sh"

[[ $# -eq 3 ]] || die "usage : scripts/platform-migrate-odoo.sh inventory|freeze-copy|start|rollback <ancien> <racine>"
PHASE="$1"
[[ "$2" == /* && -f "$2/compose.yaml" && -f "$2/.env" ]] || die "ancien dossier invalide : '$2' (compose.yaml et .env attendus)"
OLD="$(cd "$2" && pwd -P)"
platform_init "$3"
MIG="${ROOT}/backups/migration"
INVENTORY="${MIG}/inventory.txt"
(umask 077 && mkdir -p "${MIG}")

old_compose() { (cd "${OLD}" && docker compose "$@"); }
OLD_PROJECT="$(old_compose config 2> /dev/null | sed -n 's/^name: //p' | head -n 1)"
[[ -n "${OLD_PROJECT}" ]] || die "projet Compose de ${OLD} illisible"
OLD_USER="$(get_var "${OLD}/.env" POSTGRES_USER)"
OLD_USER="${OLD_USER:-odoo}"
ODOO_DB_NAME="$(env_var ODOO_DB)"
ODOO_DB_NAME="${ODOO_DB_NAME:-odoo}"

require_docker() {
	docker info > /dev/null 2>&1 || die "moteur Docker injoignable"
}

old_container() {
	docker ps -q --filter "label=com.docker.compose.project=${OLD_PROJECT}" \
		--filter "label=com.docker.compose.service=$1" | head -n 1
}
old_running() {
	docker ps -q --filter "label=com.docker.compose.project=${OLD_PROJECT}" | grep -q .
}

# Versions et modules, depuis un PostgreSQL et un Odoo donnés (conteneurs).
facts() {
	local pg="$1" odoo="$2" user="$3"
	echo "postgres_server_version=$(docker exec "${pg}" psql -U "${user}" -d postgres -AtX -c 'SHOW server_version')"
	echo "postgres_data_version=$(docker exec "${pg}" cat /var/lib/postgresql/data/PG_VERSION)"
	echo "odoo_version=$(docker exec "${odoo}" odoo --version | tr -d '\r')"
	docker exec "${pg}" psql -U "${user}" -d "${ODOO_DB_NAME}" -AtX -F ' ' \
		-c "SELECT 'module ' || name, latest_version FROM ir_module_module WHERE state = 'installed' ORDER BY name"
}

# Copie d'un dossier par un conteneur root sans réseau : propriétaires, modes
# et liens conservés (datadir PostgreSQL uid 999, filestore uid 100...).
root_copy() {
	local source="$1" target="$2"
	[[ -d "${source}" ]] || { log "absent côté source, ignoré : ${source}"; return 0; }
	mkdir -p "${target}"
	[[ -z "$(ls -A "${target}")" ]] || die "destination non vide, jamais écrasée : ${target}"
	local output counts
	output="$(docker run --rm --pull never --network none --entrypoint sh \
		-v "${source}:/source:ro" -v "${target}:/target" "$(env_var POSTGRES_IMAGE)" \
		-c 'cp -a /source/. /target/ && echo "$(find /source | wc -l) $(du -sk /source | cut -f1)" && echo "$(find /target | wc -l) $(du -sk /target | cut -f1)"' 2>&1)" \
		|| die "copie de ${source} en échec : ${output}
    Source toujours arrêtée et intacte. Vider les dossiers de données de la cible
    (${ROOT}/odoo/*, ${ROOT}/caddy/data, ${ROOT}/caddy/config), puis relancer freeze-copy."
	# Contrôle : même nombre d'entrées et même volume des deux côtés.
	counts="$(tail -n 2 <<< "${output}" | sort -u | wc -l | tr -d ' ')"
	[[ "${counts}" == "1" ]] || die "copie incomplète de ${source} (fichiers et Ko, source puis cible) : $(tail -n 2 <<< "${output}" | tr '\n' ' ')"
	log "copié : ${source} -> ${target} ($(tail -n 1 <<< "${output}" | awk '{print $1 " entrées, " $2 " Ko"}'))"
}

phase_inventory() {
	require_docker
	local pg odoo caddy
	pg="$(old_container postgres)"
	odoo="$(old_container odoo)"
	caddy="$(old_container caddy)"
	[[ -n "${pg}" && -n "${odoo}" ]] || die "la source doit être démarrée (projet ${OLD_PROJECT} : postgres et odoo)"
	local odoo_image postgres_image
	odoo_image="$(docker inspect --format '{{.Image}}' "${odoo}")"
	postgres_image="$(docker inspect --format '{{.Image}}' "${pg}")"
	{
		echo "date=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
		echo "source_dir=${OLD}"
		echo "source_project=${OLD_PROJECT}"
		echo "source_compose_files=$(cd "${OLD}" && find . -maxdepth 1 -name 'compose*.y*ml' | sort | tr '\n' ' ')"
		echo "odoo_image=${odoo_image}"
		echo "postgres_image=${postgres_image}"
		[[ -z "${caddy}" ]] || echo "caddy_image=$(docker inspect --format '{{.Image}}' "${caddy}")"
		echo "odoo_mounts=$(docker inspect --format '{{range .Mounts}}{{.Source}}:{{.Destination}} {{end}}' "${odoo}")"
		facts "${pg}" "${odoo}" "${OLD_USER}"
		local addon
		for addon in "${OLD}"/addons/*/; do
			[[ -d "${addon}.git" ]] || continue
			echo "addon $(basename "${addon}") commit=$(git -C "${addon}" rev-parse HEAD 2> /dev/null || echo inconnu) modifications_locales=$(git -C "${addon}" status --porcelain 2> /dev/null | wc -l | tr -d ' ')"
		done
	} > "${INVENTORY}"
	grep -q '^odoo_version=Odoo Server 19\.' "${INVENTORY}" || die "Odoo 19 attendu (voir ${INVENTORY})"
	grep -q '^postgres_data_version=16$' "${INVENTORY}" || die "PostgreSQL 16 attendu (voir ${INVENTORY})"

	# Images de la cible = images exactes de la source (jamais un tag).
	local var value current
	for var in ODOO_IMAGE POSTGRES_IMAGE; do
		value="$(get_var "${INVENTORY}" "$(echo "${var}" | tr '[:upper:]' '[:lower:]')")"
		current="$(env_var "${var}")"
		if [[ -z "${current}" ]]; then
			set_var "${ROOT}/.env" "${var}" "${value}"
		elif [[ "${current}" != "${value}" ]]; then
			die "${var} de la cible (${current}) diffère de l'image de la source (${value})"
		fi
	done
	set_var "${ROOT}/.env" POSTGRES_USER "${OLD_USER}"
	set_var "${ROOT}/.env" POSTGRES_DB "$(get_var "${OLD}/.env" POSTGRES_DB | grep . || echo postgres)"
	log "inventaire : ${INVENTORY}"
	grep -E '^(odoo_version|postgres_server_version|odoo_image|postgres_image)=' "${INVENTORY}" | sed 's/^/    /' >&2
	log "$(grep -c '^module ' "${INVENTORY}") modules installés relevés ; images figées dans ${ROOT}/.env"
}

phase_freeze_copy() {
	[[ -s "${INVENTORY}" ]] || die "lancer d'abord la phase inventory"
	require_docker
	local pg
	pg="$(old_container postgres)"
	if [[ -z "${pg}" ]]; then
		# Reprise après un échec : PostgreSQL seul, le temps du dump.
		log "PostgreSQL de la source arrêté : redémarrage de PostgreSQL seul pour le dump"
		old_compose up -d --wait --no-build postgres > /dev/null 2>&1 || die "PostgreSQL de la source ne démarre pas"
		pg="$(old_container postgres)"
	fi

	log "gel : arrêt d'Odoo et de Caddy de la source (PostgreSQL reste actif pour le dump)"
	old_compose stop odoo > /dev/null 2>&1
	old_compose stop caddy > /dev/null 2>&1 || true
	log "point de retour : dump complet de la source"
	(umask 077 && docker exec "${pg}" pg_dumpall -U "${OLD_USER}" > "${MIG}/source-pg_dumpall.sql")
	(umask 077 && cp "${OLD}/.env" "${MIG}/source.env")
	[[ ! -f "${OLD}/config/odoo.conf" ]] || (umask 077 && cp "${OLD}/config/odoo.conf" "${MIG}/source-odoo.conf")
	log "arrêt propre de PostgreSQL de la source"
	old_compose stop postgres > /dev/null 2>&1
	! old_running || die "des conteneurs de la source tournent encore : copie refusée"

	root_copy "${OLD}/postgres" "${ROOT}/odoo/postgres"
	root_copy "${OLD}/filestore" "${ROOT}/odoo/filestore"
	root_copy "${OLD}/addons" "${ROOT}/odoo/addons"
	root_copy "${OLD}/caddy/data" "${ROOT}/caddy/data"
	root_copy "${OLD}/caddy/config" "${ROOT}/caddy/config"

	# Secrets : mot de passe PostgreSQL et odoo.conf existants, jamais régénérés.
	local password
	password="$(get_var "${OLD}/.env" POSTGRES_PASSWORD)"
	[[ -n "${password}" ]] || die "POSTGRES_PASSWORD absent de ${OLD}/.env"
	(umask 077 && printf '%s' "${password}" > "${ROOT}/secrets/odoo/postgres_password")
	(umask 077 && cp "${OLD}/config/odoo.conf" "${ROOT}/secrets/odoo/odoo.conf")
	# Lisibles par Odoo (uid 100) et PostgreSQL dans les conteneurs ; protégés
	# sur l'hôte par secrets/ en mode 700.
	chmod 444 "${ROOT}/secrets/odoo/postgres_password" "${ROOT}/secrets/odoo/odoo.conf"

	# Caddyfile : même configuration, Odoo atteint par son alias réseau, sites
	# WordPress importés. L'ancien fichier est gardé à côté pour comparaison.
	if [[ -f "${OLD}/caddy/Caddyfile" ]]; then
		[[ ! -f "${ROOT}/caddy/Caddyfile" ]] || mv "${ROOT}/caddy/Caddyfile" "${MIG}/Caddyfile.avant-migration"
		{
			sed 's#reverse_proxy odoo:8069#reverse_proxy odoo-app:8069#' "${OLD}/caddy/Caddyfile"
			printf '\n# Sites WordPress : un fichier par site, écrit par scripts/wordpress.sh.\nimport /etc/caddy/sites/*.caddy\n'
		} > "${ROOT}/caddy/Caddyfile"
		log "Caddyfile repris (odoo:8069 -> odoo-app:8069, import des sites ajouté)"
	fi
	log "copie terminée. Source arrêtée et intacte. Suite : phase start"
}

phase_start() {
	[[ -s "${INVENTORY}" && -s "${ROOT}/odoo/postgres/PG_VERSION" ]] || die "lancer d'abord inventory et freeze-copy"
	require_docker
	! old_running || die "la source tourne : les deux installations ne doivent jamais tourner ensemble"
	"$(dirname "${BASH_SOURCE[0]}")/platform-networks.sh" > /dev/null
	log "démarrage d'Odoo sur la plateforme (mêmes images, sans build ni pull)"
	platform_compose odoo up -d --wait > /dev/null 2>&1 || die "démarrage d'Odoo en échec (docker compose logs)"
	if [[ -n "$(env_var CADDY_IMAGE)" && -f "${ROOT}/caddy/Caddyfile" ]]; then
		platform_compose caddy up -d --wait > /dev/null 2>&1 || die "démarrage de Caddy en échec"
	fi

	local pg odoo
	pg="$(platform_compose odoo ps -q postgres)"
	odoo="$(platform_compose odoo ps -q odoo)"
	{
		echo "odoo_image=$(docker inspect --format '{{.Image}}' "${odoo}")"
		echo "postgres_image=$(docker inspect --format '{{.Image}}' "${pg}")"
		facts "${pg}" "${odoo}" "$(env_var POSTGRES_USER)"
	} > "${MIG}/inventory-target.txt"

	# Aucune mise à niveau : images, versions et modules strictement identiques.
	local differences
	differences="$(diff <(grep -E '^(odoo_image|postgres_image|postgres_server_version|postgres_data_version|odoo_version|module )' "${INVENTORY}") \
		"${MIG}/inventory-target.txt" || true)"
	if [[ -n "${differences}" ]]; then
		echo "${differences}" >&2
		die "la cible diffère de l'inventaire : ne pas rouvrir, voir ${MIG}/inventory-target.txt (rollback possible)"
	fi
	local code
	code="$(docker exec "${odoo}" python3 -c "import urllib.request as u; print(u.urlopen('http://127.0.0.1:8069/web/health?db_server_status=1').status)" 2> /dev/null || true)"
	[[ "${code}" == "200" ]] || die "Odoo ne répond pas sur /web/health (code ${code:-aucun})"
	log "cible conforme à l'inventaire : mêmes images, versions et $(grep -c '^module ' "${MIG}/inventory-target.txt") modules ; /web/health 200"
	log "tester ensuite connexion, pièces jointes, tâches planifiées et HTTPS avant de rouvrir"
}

phase_rollback() {
	require_docker
	log "rollback : arrêt de la cible (données conservées, rien n'est supprimé)"
	platform_compose caddy stop > /dev/null 2>&1 || true
	platform_compose odoo stop > /dev/null 2>&1 || true
	log "ATTENTION : les écritures faites sur la cible depuis sa réouverture ne sont pas reprises"
	log "relance de la source sur ses données intactes (sans build)"
	old_compose up -d --wait --no-build > /dev/null 2>&1 || die "relance de la source en échec (cd ${OLD} && docker compose logs)"
	local odoo code
	odoo="$(old_container odoo)"
	code="$(docker exec "${odoo}" python3 -c "import urllib.request as u; print(u.urlopen('http://127.0.0.1:8069/web/health?db_server_status=1').status)" 2> /dev/null || true)"
	[[ "${code}" == "200" ]] || die "la source ne répond pas sur /web/health (code ${code:-aucun})"
	log "source relancée et saine (/web/health 200). Rétablir DNS/routage vers la source si besoin."
}

case "${PHASE}" in
	inventory) phase_inventory ;;
	freeze-copy) phase_freeze_copy ;;
	start) phase_start ;;
	rollback) phase_rollback ;;
	*) die "phase inconnue : ${PHASE}" ;;
esac
