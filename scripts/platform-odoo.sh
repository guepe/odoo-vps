#!/usr/bin/env bash
# Commandes passées aux conteneurs entre apostrophes : évaluées dans le conteneur.
# shellcheck disable=SC2016
set -euo pipefail

# Opérations Odoo sur la plateforme /srv/docker, que son Compose ne contient
# volontairement pas (ni build, ni initialisation, ni -u) :
#
#   build  <racine>              construit l'image depuis le Dockerfile du
#                                dépôt ; l'écrit dans ODOO_IMAGE seulement si
#                                elle est vide (nouveau serveur), sinon affiche
#                                son ID sans rien changer
#   init   <racine>              crée la base ODOO_DB (module base, sans démo)
#                                et affiche un mot de passe admin temporaire ;
#                                sans effet si la base existe déjà
#   update <racine> [modules]    met à jour des modules (-u) avec l'image en
#                                service : Odoo arrêté pendant l'opération,
#                                relancé ensuite, même en cas d'échec
#
# Modules par défaut d'update : ODOO_UPDATE_MODULES du .env commun, sinon
# comics_collections,comic_datasource,comic_shop ; « all » pour tous.
# Changer ODOO_IMAGE d'un Odoo en service est une mise à niveau : sauvegarde
# (platform-backup.sh) et test de restauration d'abord.

LOG_PREFIX="platform-odoo"
# shellcheck source=lib/platform.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/platform.sh"

[[ $# -ge 2 ]] || die "usage : scripts/platform-odoo.sh build|init|update <racine> [modules]"
COMMAND="$1"
platform_init "$2"
shift 2
DB="$(env_var ODOO_DB)"
DB="${DB:-odoo}"
PG_USER="$(env_var POSTGRES_USER)"
PG_USER="${PG_USER:-odoo}"

require_postgres() {
	is_running odoo postgres || die "PostgreSQL d'Odoo n'est pas démarré (projet odoo-vps-odoo)"
	wait_healthy odoo postgres || die "PostgreSQL démarré mais pas prêt après 60 s"
}

db_exists() {
	[[ "$(platform_compose odoo exec -T postgres psql -U "${PG_USER}" -d postgres -AtX \
		-c "SELECT 1 FROM pg_database WHERE datname = '${DB}'")" == "1" ]]
}

cmd_build() {
	local version tag image
	version="$(env_var ODOO_VERSION)"
	version="${version:-19.0}"
	tag="odoo-vps-odoo:${version}-$(date -u +%Y%m%dT%H%M%SZ)"
	log "construction de ${tag} (Dockerfile du dépôt, base odoo:${version})"
	docker build -q --build-arg "ODOO_VERSION=${version}" -t "${tag}" "${REPO_DIR}" > /dev/null
	image="$(docker image inspect --format '{{.Id}}' "${tag}")"
	log "image construite : ${image} (${tag})"
	if [[ -z "$(env_var ODOO_IMAGE)" ]]; then
		set_var "${ROOT}/.env" ODOO_IMAGE "${image}"
		log "ODOO_IMAGE était vide : figée sur cette image"
	else
		log "ODOO_IMAGE inchangée ($(env_var ODOO_IMAGE)) : changer d'image est une mise à niveau,"
		log "à décider après sauvegarde et test de restauration (ODOO_IMAGE=${image} dans ${ROOT}/.env)"
	fi
}

cmd_init() {
	require_postgres
	if db_exists; then
		log "la base ${DB} existe déjà : rien à faire (le mot de passe admin n'est jamais réinitialisé)"
		return 0
	fi
	log "création de la base ${DB} (module base, sans démo)"
	platform_compose odoo run --rm --no-deps -T odoo \
		odoo -d "${DB}" -i base --without-demo=True --stop-after-init > /dev/null 2>&1 \
		|| die "initialisation en échec (docker compose logs)"
	local password
	password="$(openssl rand -base64 18)"
	# Mot de passe transmis par l'entrée standard du shell Odoo, jamais en argument.
	printf "env['res.users'].search([('login', '=', 'admin')], limit=1).write({'password': %s})\nenv.cr.commit()\n" \
		"'${password}'" \
		| platform_compose odoo run --rm --no-deps -T odoo odoo shell -d "${DB}" --no-http > /dev/null 2>&1 \
		|| die "définition du mot de passe admin en échec"
	platform_compose odoo up -d --wait odoo > /dev/null 2>&1 || true
	log "base ${DB} créée. Login : admin"
	log "mot de passe TEMPORAIRE (à changer dès la première connexion) : ${password}"
}

cmd_update() {
	require_postgres
	local modules="${1:-$(env_var ODOO_UPDATE_MODULES)}"
	modules="${modules:-comics_collections,comic_datasource,comic_shop}"
	db_exists || die "la base ${DB} n'existe pas (voir : init)"

	# Odoo ignore sans erreur un module inconnu ou non installé : vérifié avant
	# toute coupure, pour qu'une faute de frappe ne passe pas pour un succès.
	if [[ "${modules}" != "all" ]]; then
		local module state
		for module in ${modules//,/ }; do
			[[ "${module}" =~ ^[a-z0-9_]+$ ]] || die "nom de module invalide : '${module}'"
			state="$(platform_compose odoo exec -T postgres psql -U "${PG_USER}" -d "${DB}" -AtX \
				-c "SELECT state FROM ir_module_module WHERE name = '${module}'")"
			[[ "${state}" == "installed" ]] \
				|| die "module ${module} non installé (état : ${state:-inconnu}) : -u ne ferait rien, aucune coupure"
		done
	fi

	# Odoo arrêté : son worker cron pourrait verrouiller une ligne ir_cron et
	# faire échouer la mise à jour. Relancé dans tous les cas.
	log "arrêt d'Odoo (coupure le temps de la mise à jour)"
	platform_compose odoo stop odoo > /dev/null 2>&1
	restart() {
		log "relance d'Odoo"
		platform_compose odoo up -d --wait odoo > /dev/null 2>&1 || log "relance d'Odoo en échec (docker compose logs)"
	}
	trap restart EXIT
	log "mise à jour de ${modules} dans ${DB} (image en service, sans build)"
	platform_compose odoo run --rm --no-deps -T odoo \
		odoo -d "${DB}" -u "${modules}" --stop-after-init --http-port=8070 \
		|| die "mise à jour en échec"
	log "mise à jour terminée"
}

case "${COMMAND}" in
	build) cmd_build ;;
	init) cmd_init ;;
	update) cmd_update "$@" ;;
	*) die "commande inconnue : ${COMMAND}" ;;
esac
