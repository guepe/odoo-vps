#!/usr/bin/env bash
set -euo pipefail

# Reconstruction de la plateforme /srv/docker sur un serveur VIERGE à partir
# d'un ensemble de sauvegarde (scripts/platform-backup.sh, récupéré depuis S3
# par scripts/platform-fetch.sh). Fonctionne sans Komodo, sans MiniSh, sans
# accès au serveur d'origine.
#
# Phases (une seule disponible pour l'instant) :
#   plan   LECTURE SEULE. Vérifie l'ensemble (empreintes, complétude), l'état
#          de la cible (doit être vierge), les images, l'espace disque, puis
#          affiche ce que la restauration ferait. Code de sortie 0 si la
#          restauration est possible, 1 sinon. N'écrit rien, ne démarre rien.
#
# Usage : scripts/platform-restore.sh <racine> plan <latest | identifiant | chemin>
#   latest      : dernier ensemble local complet
#   identifiant : ensemble local <racine>/backups/<id>
#   chemin      : ensemble récupéré par scripts/platform-fetch.sh
#
# <racine> : racine préparée par scripts/prepare-platform.sh sur le serveur
# neuf. La cible est « vierge » si elle ne contient ni données PostgreSQL ou
# CouchDB, ni site WordPress, ni secret (hors secrets/backup, nécessaire pour
# récupérer l'ensemble), et si aucun conteneur odoo-vps-* n'existe.

LOG_PREFIX="platform-restore"
# shellcheck source=lib/platform.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/platform.sh"

[[ $# -eq 3 ]] || die "usage : scripts/platform-restore.sh <racine> plan <latest|identifiant|chemin>"
platform_init "$1"
PHASE="$2"
[[ "${PHASE}" == "plan" ]] || die "phase inconnue : '${PHASE}' (disponible : plan)"

if [[ "$3" == "latest" ]]; then
	SET="$(find "${ROOT}/backups" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*T[0-9]*Z' \
		| grep -E '/[0-9]{8}T[0-9]{6}Z$' | sort | tail -n 1 || true)"
	[[ -n "${SET}" ]] || die "aucun ensemble complet dans ${ROOT}/backups"
elif [[ "$3" == /* ]]; then
	SET="$3"
else
	SET="${ROOT}/backups/$3"
fi
[[ -f "${SET}/SHA256SUMS" && -f "${SET}/manifest.txt" ]] || die "ensemble invalide ou incomplet : ${SET}"
SET="$(cd "${SET}" && pwd -P)"
MANIFEST="${SET}/manifest.txt"
SET_ID="$(get_var "${MANIFEST}" id)"

BLOCKERS=()
WARNINGS=()
blocker() { BLOCKERS+=("$*"); log "BLOQUANT : $*"; }
warning() { WARNINGS+=("$*"); log "attention : $*"; }
ACTIONS=()
action() { ACTIONS+=("$*"); }

log "ensemble ${SET_ID} : ${SET}"
log "cible : ${ROOT} (lecture seule, rien n'est écrit)"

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

if [[ "${ODOO}" -eq 1 ]]; then
	need_file odoo/globals.sql
	need_file odoo/filestore.tar
	need_file odoo/addons.tar
	databases="$(sed -n 's/^odoo_database=//p' "${MANIFEST}")"
	[[ -n "${databases}" ]] || blocker "Odoo annoncé mais aucune base listée dans le manifeste"
	for db in ${databases}; do
		need_file "odoo/db-${db}.sql"
	done
	action "Odoo : importer les rôles et la base ${databases//$'\n'/, } dans une PostgreSQL neuve, extraire filestore et addons"
fi
for site in ${SITES_IN_SET[@]+"${SITES_IN_SET[@]}"}; do
	need_file "wordpress/${site}/db.sql"
	need_file "wordpress/${site}/grants.sql"
	need_file "wordpress/${site}/html.tar"
	need_file "wordpress/${site}/site.env"
	action "WordPress ${site} : créer base et utilisateur, importer la base, extraire les fichiers"
done
if [[ "${COUCHDB}" -eq 1 ]]; then
	need_file couchdb/data.tar
	need_file couchdb/local.tar
	action "CouchDB : extraire données et réglages"
fi
if [[ "${ODOO}" -eq 0 && "${COUCHDB}" -eq 0 && ${#SITES_IN_SET[@]} -eq 0 ]]; then
	blocker "ensemble vide : ni Odoo, ni CouchDB, ni site WordPress annoncé"
fi
if [[ -s "${SET}/caddy/caddy.tar" ]]; then
	action "Caddy : restaurer la configuration et les certificats"
else
	warning "pas de sauvegarde Caddy dans l'ensemble : Caddyfile d'exemple conservé, certificats à regénérer"
fi
action "secrets et paramètres communs : extraire secrets.tar, reprendre platform.env en fixant PLATFORM_ROOT=${ROOT}"

# --- 3. Cible : doit être vierge ---
if pg_has_data; then
	blocker "cible non vierge : données PostgreSQL présentes (${ROOT}/odoo/postgres)"
fi
if couchdb_has_data; then
	blocker "cible non vierge : données CouchDB présentes (${ROOT}/couchdb/data)"
fi
existing_sites="$(all_sites | tr '\n' ' ')"
if [[ -n "${existing_sites}" ]]; then
	blocker "cible non vierge : sites WordPress présents (${existing_sites% })"
fi
# Secrets déjà posés (hors secrets/backup, utile pour récupérer l'ensemble).
used_secrets="$(find "${ROOT}/secrets" -type f -not -path "${ROOT}/secrets/backup/*" 2> /dev/null | head -n 3 || true)"
if [[ -n "${used_secrets}" ]]; then
	blocker "cible non vierge : secrets déjà présents (ex. $(echo "${used_secrets}" | head -n 1))"
fi
if [[ "$(get_var "${MANIFEST}" platform_root)" != "${ROOT}" ]]; then
	warning "l'ensemble vient d'une autre racine ($(get_var "${MANIFEST}" platform_root)) : PLATFORM_ROOT sera fixé à ${ROOT}"
fi

# --- 4. Docker, conteneurs existants, images ---
DOCKER_OK=0
if docker info > /dev/null 2>&1; then
	DOCKER_OK=1
	existing="$(docker ps -a --filter "name=^odoo-vps-" --format '{{.Names}}' | tr '\n' ' ')"
	if [[ -n "${existing}" ]]; then
		blocker "cible non vierge : conteneurs existants (${existing% })"
	fi
else
	warning "moteur Docker injoignable : images et conteneurs non vérifiés"
fi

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

# Images nécessaires, d'après les références figées dans l'ensemble.
required_images=(CADDY_IMAGE)
[[ "${ODOO}" -eq 1 ]] && required_images+=(ODOO_IMAGE POSTGRES_IMAGE)
[[ ${#SITES_IN_SET[@]} -gt 0 ]] && required_images+=(MARIADB_IMAGE WORDPRESS_IMAGE WORDPRESS_CLI_IMAGE)
[[ "${COUCHDB}" -eq 1 ]] && required_images+=(COUCHDB_IMAGE)
for var in "${required_images[@]}"; do
	ref="$(get_var "${SET}/platform.env" "${var}")"
	if [[ -z "${ref}" ]]; then
		blocker "${var} vide dans platform.env de l'ensemble"
	elif [[ "${DOCKER_OK}" -eq 0 ]]; then
		log "image ${var} : ${ref} (non vérifiée, Docker injoignable)"
	elif image_present "${ref}"; then
		log "image ${var} : présente (${ref})"
	elif [[ -s "${SET}/images/${var}.tar" ]]; then
		log "image ${var} : à charger depuis l'ensemble (images/${var}.tar)"
		action "image ${var} : docker image load depuis l'ensemble"
	elif [[ "${ref}" == sha256:* ]]; then
		state=0
		s3_image_state "${ref}" || state=$?
		case "${state}" in
			0)
				log "image ${var} : récupérable depuis S3 (image:${ref})"
				action "image ${var} : charger depuis S3 (platform-fetch.sh load-image ${ref})" ;;
			1) blocker "image ${var} absente (ID local ${ref}), ni dans l'ensemble ni dans S3 : lancer scripts/platform-backup.sh --images-only sur le serveur d'origine" ;;
			*) blocker "image ${var} absente (ID local ${ref}), copie S3 non vérifiable : ${S3_WHY}" ;;
		esac
	elif [[ "${ref}" == *@sha256:* ]]; then
		warning "image ${var} absente : sera téléchargée par digest (${ref}), seulement avec l'option explicite de la phase apply"
		action "image ${var} : docker pull ${ref} (option explicite)"
	else
		blocker "image ${var} absente, non téléchargeable (${ref}) et absente de l'ensemble"
	fi
done

# --- 5. Espace disque (estimation : 2 x la taille de l'ensemble) ---
set_kb="$(du -sk "${SET}" | cut -f1)"
free_kb="$(df -Pk "${ROOT}" | awk 'NR==2 {print $4}')"
if [[ -n "${free_kb}" && "${free_kb}" -lt $((set_kb * 2)) ]]; then
	blocker "espace disque insuffisant : $((free_kb / 1024)) Mo libres, $((set_kb * 2 / 1024)) Mo estimés (2 x l'ensemble)"
else
	log "espace disque : $((free_kb / 1024)) Mo libres pour environ $((set_kb * 2 / 1024)) Mo estimés"
fi

# --- 6. Versions : ce qui sera restauré ---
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
log "--- ce que la phase apply ferait ---"
for item in ${ACTIONS[@]+"${ACTIONS[@]}"}; do
	log "  - ${item}"
done
log "--- verdict ---"
if [[ ${#BLOCKERS[@]} -gt 0 ]]; then
	log "NON PRÊT : ${#BLOCKERS[@]} point(s) bloquant(s), ${#WARNINGS[@]} avertissement(s)"
	exit 1
fi
log "PRÊT : aucun point bloquant, ${#WARNINGS[@]} avertissement(s)"
