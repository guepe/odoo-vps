#!/usr/bin/env bash
# Commandes passées aux conteneurs entre apostrophes : évaluées dans le conteneur.
# shellcheck disable=SC2016
set -euo pipefail

# Sauvegarde complète de la plateforme /srv/docker en un ensemble identifié :
#   <racine>/backups/<AAAAMMJJTHHMMSSZ>/
#     odoo/globals.sql, odoo/db-<base>.sql   rôles + dump cohérent par base
#     odoo/filestore.tar, odoo/addons.tar    fichiers joints, addons exacts
#     wordpress/<site>/db.sql                dump cohérent de la base du site
#     wordpress/<site>/grants.sql            utilisateur et droits du site
#     wordpress/<site>/html.tar, site.env    site complet, paramètres
#     caddy/caddy.tar                        Caddyfile, sites, certificats
#     secrets.tar, platform.env              secrets et paramètres communs
#     images/*.tar                           images exactes (option --images)
#     manifest.txt, SHA256SUMS               versions, images, empreintes
#
# Sauvegarde à chaud, sans arrêt des services : dumps cohérents (pg_dump,
# mariadb-dump --single-transaction), fichiers copiés juste après. Pour un
# point de retour de migration, arrêter d'abord les écritures (voir
# platform/README.md). L'ensemble est construit dans <id>.partial puis renommé :
# un ensemble sans .partial est complet.
#
# Si <racine>/secrets/backup/restic_repository existe (avec restic_password et
# aws_credentials, voir platform/backup/compose.yaml), l'ensemble est envoyé dans un
# snapshot restic unique (tag set:<id>), puis rotation et `restic check`. Les
# anciens ensembles locaux ne sont purgés qu'après succès de cet envoi.
#
# Usage : scripts/platform-backup.sh <racine> [--images]
# Paramètres (.env commun) : BACKUP_LOCAL_KEEP (ensembles locaux, défaut 3),
# BACKUP_S3_KEEP_DAILY / _WEEKLY / _MONTHLY (défaut 7 / 4 / 12).
# Code de sortie non nul si une étape échoue ; rien n'est alors purgé.

LOG_PREFIX="platform-backup"
# shellcheck source=lib/platform.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/platform.sh"

[[ $# -ge 1 && $# -le 2 ]] || die "usage : scripts/platform-backup.sh <racine> [--images]"
platform_init "$1"
WITH_IMAGES=0
if [[ $# -eq 2 ]]; then
	[[ "$2" == "--images" ]] || die "option inconnue : $2"
	WITH_IMAGES=1
fi

ID="$(date -u +%Y%m%dT%H%M%SZ)"
BACKUPS="${ROOT}/backups"
WORK="${BACKUPS}/${ID}.partial"
LOCK="${BACKUPS}/.backup.lock"
read -ra SHA <<< "$(sha256_tool)"
TOOL_IMAGE="$(env_var CADDY_IMAGE)"
[[ -n "${TOOL_IMAGE}" ]] || die "CADDY_IMAGE vide : nécessaire pour archiver les fichiers"

umask 077
mkdir "${LOCK}" 2> /dev/null || die "une sauvegarde est déjà en cours (${LOCK})"
cleanup() {
	local status=$?
	if [[ "${status}" -ne 0 && -d "${WORK}" ]]; then
		log "échec : ensemble incomplet supprimé (${WORK})"
		rm -rf "${WORK}"
	fi
	rmdir "${LOCK}" 2> /dev/null || true
}
trap cleanup EXIT
# Restes d'une sauvegarde interrompue brutalement : jamais utilisables.
rm -rf "${BACKUPS}"/*.partial
mkdir -p "${WORK}"

manifest() {
	printf '%s\n' "$*" >> "${WORK}/manifest.txt"
}

# Archive tar d'un dossier, créée dans un conteneur root sans réseau : lit
# aussi les fichiers des conteneurs (uid 100, www-data, root) sans sudo.
root_tar() {
	local source="$1" output="$2"
	docker run --rm --pull never --network none --entrypoint tar \
		-v "${source}:/source:ro" "${TOOL_IMAGE}" -cf - -C /source . > "${output}"
}

manifest "id=${ID}"
manifest "date=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
manifest "platform_root=${ROOT}"
manifest "repo_commit=$(git -C "${REPO_DIR}" rev-parse HEAD 2> /dev/null || echo inconnu)"
manifest "mode=à chaud (dumps cohérents, fichiers copiés après les dumps)"

# --- Odoo : PostgreSQL, filestore, addons ---
# Données PostgreSQL présentes ? Le datadir (uid 999, mode 700) est illisible
# pour l'utilisateur : illisible veut dire initialisé, jamais « vide ».
pg_has_data() {
	local dir="${ROOT}/odoo/postgres"
	[[ -f "${dir}/PG_VERSION" ]] || [[ -d "${dir}" && ! -r "${dir}" ]]
}
if pg_has_data || is_running odoo postgres; then
	is_running odoo postgres || die "PostgreSQL d'Odoo a des données mais n'est pas démarré"
	pg_user="$(env_var POSTGRES_USER)"
	pg_user="${pg_user:-odoo}"
	mkdir -p "${WORK}/odoo"
	pg() { platform_compose odoo exec -T postgres "$@"; }

	log "Odoo : rôles PostgreSQL"
	pg pg_dumpall -U "${pg_user}" --globals-only > "${WORK}/odoo/globals.sql"
	databases="$(pg psql -U "${pg_user}" -d postgres -AtX -c \
		"SELECT datname FROM pg_database WHERE NOT datistemplate AND datname <> 'postgres' ORDER BY 1")"
	for db in ${databases}; do
		log "Odoo : base ${db}"
		pg pg_dump -U "${pg_user}" --create --format=plain "${db}" > "${WORK}/odoo/db-${db}.sql"
		manifest "odoo_database=${db}"
	done
	manifest "postgres_version=$(pg psql -U "${pg_user}" -d postgres -AtX -c 'SHOW server_version')"
	if is_running odoo odoo; then
		manifest "odoo_version=$(platform_compose odoo exec -T odoo odoo --version 2> /dev/null | tr -d '\r')"
	fi

	log "Odoo : filestore"
	root_tar "${ROOT}/odoo/filestore" "${WORK}/odoo/filestore.tar"
	log "Odoo : addons"
	root_tar "${ROOT}/odoo/addons" "${WORK}/odoo/addons.tar"
	for addon in "${ROOT}"/odoo/addons/*/; do
		[[ -d "${addon}.git" ]] || continue
		commit="$(git -C "${addon}" rev-parse HEAD 2> /dev/null || echo inconnu)"
		dirty="$(git -C "${addon}" status --porcelain 2> /dev/null | wc -l | tr -d ' ')"
		manifest "odoo_addon=$(basename "${addon}") commit=${commit} modifications_locales=${dirty}"
	done
else
	log "Odoo : aucune donnée PostgreSQL, ignoré"
fi

# --- WordPress : une base et un site complet par site ---
SITES="$(all_sites)"
if [[ -n "${SITES}" ]]; then
	is_running mariadb mariadb || die "des sites WordPress existent mais MariaDB n'est pas démarrée"
	wait_healthy mariadb mariadb || die "MariaDB démarrée mais pas prête après 60 s"
	manifest "mariadb_version=$(mariadb_root -N -e 'SELECT VERSION()')"
	for site in ${SITES}; do
		db="$(db_identifier "${site}")"
		out="${WORK}/wordpress/${site}"
		mkdir -p "${out}"
		log "WordPress ${site} : base ${db}"
		# --single-transaction n'est cohérent que pour InnoDB : sinon verrou.
		others="$(mariadb_root -N -e "SELECT COUNT(*) FROM information_schema.tables \
			WHERE table_schema='${db}' AND table_type='BASE TABLE' AND engine <> 'InnoDB'")"
		consistency=(--single-transaction)
		if [[ "${others}" != "0" ]]; then
			log "WordPress ${site} : ${others} table(s) non InnoDB, dump avec verrouillage des tables"
			consistency=(--lock-tables)
		fi
		platform_compose mariadb exec -T mariadb sh -c \
			'MYSQL_PWD="$(cat /run/secrets/mariadb_root_password)" exec mariadb-dump -uroot "$@"' sh \
			"${consistency[@]}" --quick --routines --events --triggers \
			--default-character-set=utf8mb4 "${db}" > "${out}/db.sql"
		mariadb_root -N -e "SHOW CREATE USER '${db}'@'%'; SHOW GRANTS FOR '${db}'@'%'" \
			| sed 's/$/;/' > "${out}/grants.sql"
		log "WordPress ${site} : fichiers"
		root_tar "${ROOT}/wordpress/${site}/html" "${out}/html.tar"
		cp "$(site_env "${site}")" "${out}/site.env"
		wp_version="$(sed -n "s/^\$wp_version = '\(.*\)';/\1/p" \
			"${ROOT}/wordpress/${site}/html/wp-includes/version.php" 2> /dev/null || true)"
		manifest "wordpress_site=${site} base=${db} wordpress=${wp_version:-inconnue} image=$(site_image "${site}")"
	done
fi

# --- Caddy, secrets, paramètres communs ---
if [[ -f "${ROOT}/caddy/Caddyfile" ]]; then
	log "Caddy : configuration et certificats"
	mkdir -p "${WORK}/caddy"
	root_tar "${ROOT}/caddy" "${WORK}/caddy/caddy.tar"
fi
log "secrets et paramètres communs"
root_tar "${ROOT}/secrets" "${WORK}/secrets.tar"
cp "${ROOT}/.env" "${WORK}/platform.env"

# Images : références du .env et images réellement utilisées par les conteneurs.
for var in ODOO_IMAGE POSTGRES_IMAGE CADDY_IMAGE MARIADB_IMAGE WORDPRESS_IMAGE WORDPRESS_CLI_IMAGE RESTIC_IMAGE; do
	manifest "env_${var}=$(env_var "${var}")"
done
while read -r container; do
	[[ -n "${container}" ]] || continue
	manifest "container ${container} image=$(docker inspect --format '{{.Image}}' "${container}")"
done < <(docker ps --filter "name=^odoo-vps-" --format '{{.Names}}' | sort)

if [[ "${WITH_IMAGES}" -eq 1 ]]; then
	mkdir -p "${WORK}/images"
	for var in ODOO_IMAGE POSTGRES_IMAGE CADDY_IMAGE MARIADB_IMAGE WORDPRESS_IMAGE WORDPRESS_CLI_IMAGE RESTIC_IMAGE; do
		image="$(env_var "${var}")"
		[[ -n "${image}" ]] || continue
		log "image ${var}"
		docker image save "${image}" > "${WORK}/images/${var}.tar"
	done
fi

log "empreintes"
# Écrit à côté puis déplacé : la liste ne peut pas s'inclure elle-même.
(cd "${WORK}" && find . -type f | sort | xargs "${SHA[@]}" > "${WORK}.sums")
mv "${WORK}.sums" "${WORK}/SHA256SUMS"
mv "${WORK}" "${BACKUPS}/${ID}"
WORK=""
log "ensemble local complet : ${BACKUPS}/${ID} ($(du -sh "${BACKUPS}/${ID}" | cut -f1))"

# --- Copie S3 (restic), facultative ---
RESTIC_REPO_FILE="${ROOT}/secrets/backup/restic_repository"
if [[ -s "${RESTIC_REPO_FILE}" ]]; then
	restic() { platform_compose backup run --rm -T restic "$@"; }
	status=0
	error="$(restic cat config 2>&1 > /dev/null)" || status=$?
	if [[ "${status}" -eq 10 ]]; then
		log "S3 : initialisation du dépôt restic"
		restic init > /dev/null
	elif [[ "${status}" -ne 0 ]]; then
		die "S3 : dépôt restic inaccessible (code ${status}) : ${error}"
	fi
	# L'ensemble figé est transmis en tar non compressé (restic compresse et
	# déduplique) : même chemin pour tous les ensembles, aucun montage.
	log "S3 : envoi de l'ensemble ${ID}"
	status=0
	tar -cf - -C "${BACKUPS}" "${ID}" | restic backup --host odoo-vps --tag platform \
		--tag "set:${ID}" --stdin --stdin-filename platform-set.tar > /dev/null || status=$?
	if [[ "${status}" -ne 0 ]]; then
		# restic peut avoir enregistré un snapshot partiel : il est retiré.
		restic forget --host odoo-vps --tag "set:${ID}" > /dev/null 2>&1 || true
		die "S3 : envoi en échec (code ${status}) ; ensemble local conservé, aucune purge"
	fi
	log "S3 : rotation"
	restic forget --host odoo-vps --tag platform --prune \
		--keep-daily "$(env_var BACKUP_S3_KEEP_DAILY | grep . || echo 7)" \
		--keep-weekly "$(env_var BACKUP_S3_KEEP_WEEKLY | grep . || echo 4)" \
		--keep-monthly "$(env_var BACKUP_S3_KEEP_MONTHLY | grep . || echo 12)" > /dev/null
	log "S3 : vérification du dépôt"
	restic check > /dev/null
	log "S3 : ensemble ${ID} envoyé"
else
	log "S3 non configuré (${RESTIC_REPO_FILE} absent) : copie locale uniquement"
fi

# Purge locale, seulement après réussite : garde les N ensembles les plus récents.
keep="$(env_var BACKUP_LOCAL_KEEP | grep . || echo 3)"
find "${BACKUPS}" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*T[0-9]*Z' | sort -r \
	| tail -n "+$((keep + 1))" | while read -r old; do
		log "purge locale : $(basename "${old}")"
		rm -rf "${old}"
	done
log "terminé : ${ID}"
