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
#     couchdb/data.tar, couchdb/local.tar    CouchDB (Obsidian) : données, réglages
#     caddy/caddy.tar                        Caddyfile, sites, certificats
#     secrets.tar, platform.env              secrets et paramètres communs
#     images/*.tar                           images exactes (option --images)
#     manifest.txt, SHA256SUMS               versions, images, empreintes
#
# Sauvegarde à chaud, sans arrêt des services : dumps cohérents (pg_dump,
# mariadb-dump --single-transaction), fichiers copiés juste après. Pour un
# point de retour de migration, arrêter d'abord les écritures (voir
# platform/README.fr.md). L'ensemble est construit dans <id>.partial puis renommé :
# un ensemble sans .partial est complet.
#
# Si <racine>/secrets/backup/restic_repository existe (avec restic_password et
# aws_credentials, voir platform/backup/compose.yaml), l'ensemble est envoyé dans un
# snapshot restic unique (tag set:<id>), puis rotation et `restic check`. Les
# anciens ensembles locaux ne sont purgés qu'après succès de cet envoi.
#
# Images non téléchargeables (--images-only) : les images référencées par un
# ID local (sha256:..., par exemple Odoo et PostgreSQL) ne se récupèrent pas
# par docker pull. `--images-only` les envoie dans S3, une par snapshot restic
# (tag image:<référence>, jamais le tag platform : la rotation des ensembles n'y
# touche pas), sans fichier temporaire. Une référence est immuable : si son
# snapshot existe, elle est sautée. Aucune purge automatique (un ancien ensemble
# a besoin de son ancienne image). Résultat par image dans
# <racine>/backups/images-status.log (jamais backup-status.log, lu par le
# monitoring). À planifier après la sauvegarde ; sans changement d'image, la
# commande se limite à une requête S3.
#
# Usage : scripts/platform-backup.sh <racine> [--images | --images-only]
# Paramètres (.env commun) : BACKUP_LOCAL_KEEP (ensembles locaux, défaut 3),
# BACKUP_S3_KEEP_DAILY / _WEEKLY / _MONTHLY (défaut 7 / 4 / 12).
# Code de sortie non nul si une étape échoue ; rien n'est alors purgé.

LOG_PREFIX="platform-backup"
# shellcheck source=lib/platform.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/platform.sh"

[[ $# -ge 1 && $# -le 2 ]] || die "usage : scripts/platform-backup.sh <racine> [--images | --images-only]"
platform_init "$1"
WITH_IMAGES=0
IMAGES_ONLY=0
if [[ $# -eq 2 ]]; then
	case "$2" in
		--images) WITH_IMAGES=1 ;;
		--images-only) IMAGES_ONLY=1 ;;
		*) die "option inconnue : $2" ;;
	esac
fi

# --- Mode --images-only : images non téléchargeables vers S3, puis fin ---
if [[ "${IMAGES_ONLY}" -eq 1 ]]; then
	umask 077
	IMG_LOG="${ROOT}/backups/images-status.log"
	IMG_LOCK="${ROOT}/backups/.images.lock"
	IMG_LOCKED=0
	IMG_FAILED=0
	IMG_RECORDED=0
	mkdir -p "${ROOT}/backups"
	img_record() {
		printf '%s\timage=%s\tresultat=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" >> "${IMG_LOG}"
		IMG_RECORDED=1
	}
	# shellcheck disable=SC2329  # appelée par trap
	img_cleanup() {
		local status=$?
		# Un échec général (Docker, S3, verrou) est consigné s'il ne l'a pas déjà été.
		[[ "${status}" -eq 0 || "${IMG_RECORDED}" -eq 1 ]] || img_record "-" "ÉCHEC"
		[[ "${IMG_LOCKED}" -eq 0 ]] || rmdir "${IMG_LOCK}" 2> /dev/null || true
	}
	trap img_cleanup EXIT

	require_docker
	s3_configured || die "S3 non configuré (${ROOT}/secrets/backup/restic_repository absent) : aucune copie d'images possible"
	image_present "$(env_var RESTIC_IMAGE)" || die "image RESTIC_IMAGE absente de ce serveur : $(image_fix_hint "$(env_var RESTIC_IMAGE)")"
	mkdir "${IMG_LOCK}" 2> /dev/null || die "une copie d'images est déjà en cours (${IMG_LOCK})"
	IMG_LOCKED=1

	# Références du .env commun et des sites qui ne se retéléchargent pas.
	local_refs() {
		local var ref site
		{
			for var in ODOO_IMAGE POSTGRES_IMAGE CADDY_IMAGE MARIADB_IMAGE COUCHDB_IMAGE \
				WORDPRESS_IMAGE WORDPRESS_CLI_IMAGE RESTIC_IMAGE; do
				ref="$(env_var "${var}")"
				[[ "${ref}" != sha256:* ]] || echo "${ref}"
			done
			for site in $(all_sites); do
				ref="$(site_image "${site}")"
				[[ "${ref}" != sha256:* ]] || echo "${ref}"
			done
		} | sort -u
	}
	restic() { platform_compose backup run --rm -T restic "$@"; }

	status=0
	error="$(restic cat config 2>&1 > /dev/null)" || status=$?
	if [[ "${status}" -eq 10 ]]; then
		log "S3 : initialisation du dépôt restic"
		restic init > /dev/null
	elif [[ "${status}" -ne 0 ]]; then
		die "S3 : dépôt restic inaccessible (code ${status}) : ${error}"
	fi

	SAVED=0
	REFS="$(local_refs)"
	[[ -n "${REFS}" ]] || log "aucune image non téléchargeable à copier"
	for ref in ${REFS}; do
		found="$(restic snapshots --host odoo-vps --tag "image:${ref}" --json | tr -d ' \r\n')" \
			|| { log "S3 : lecture des snapshots impossible pour ${ref}"; img_record "${ref}" "ÉCHEC"; IMG_FAILED=1; continue; }
		if [[ "${found}" != "[]" && -n "${found}" ]]; then
			log "image ${ref} : déjà dans S3"
			img_record "${ref}" "DÉJÀ PRÉSENT"
			continue
		fi
		if ! image_present "${ref}"; then
			log "image ${ref} : absente de ce serveur, copie impossible"
			img_record "${ref}" "ÉCHEC"
			IMG_FAILED=1
			continue
		fi
		log "image ${ref} : envoi vers S3"
		status=0
		docker image save "${ref}" | restic backup --host odoo-vps --tag "image:${ref}" \
			--stdin --stdin-filename image.tar > /dev/null || status=$?
		if [[ "${status}" -ne 0 ]]; then
			# Snapshot éventuellement partiel : retiré.
			restic forget --host odoo-vps --tag "image:${ref}" > /dev/null 2>&1 || true
			log "image ${ref} : envoi en échec (code ${status})"
			img_record "${ref}" "ÉCHEC"
			IMG_FAILED=1
			continue
		fi
		img_record "${ref}" "SAUVÉ"
		SAVED=$((SAVED + 1))
	done
	if [[ "${SAVED}" -gt 0 ]]; then
		log "S3 : vérification du dépôt"
		restic check > /dev/null || { img_record "-" "ÉCHEC"; IMG_FAILED=1; }
	fi
	[[ "${IMG_FAILED}" -eq 0 ]] || die "au moins une image n'a pas pu être copiée (voir ${IMG_LOG})"
	log "terminé : ${SAVED} image(s) envoyée(s)"
	exit 0
fi

ID="$(date -u +%Y%m%dT%H%M%SZ)"
BACKUPS="${ROOT}/backups"
WORK="${BACKUPS}/${ID}.partial"
LOCK="${BACKUPS}/.backup.lock"
read -ra SHA <<< "$(sha256_tool)"

# Journal de résultat, une ligne par exécution (lu par platform-monitor.sh) :
# date, ensemble, SUCCÈS ou ÉCHEC, étape en cours, état de la copie S3. Un
# échec y est écrit même s'il survient dès les vérifications de départ.
STATUS_LOG="${BACKUPS}/backup-status.log"
STEP="vérifications de départ"
S3_STATE="non configuré"
s3_configured && S3_STATE="non tenté"   # précisé à l'étape S3
LOCKED=0
record() {
	printf '%s\tensemble=%s\tresultat=%s\tetape=%s\ts3=%s\n' \
		"$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${ID}" "$1" "${STEP}" "${S3_STATE}" >> "${STATUS_LOG}"
}

umask 077
cleanup() {
	local status=$?
	if [[ "${status}" -ne 0 ]]; then
		if [[ -n "${WORK}" && -d "${WORK}" ]]; then
			log "échec : ensemble incomplet supprimé (${WORK})"
			rm -rf "${WORK}"
		fi
		record "ÉCHEC"
	fi
	[[ "${LOCKED}" -eq 0 ]] || rmdir "${LOCK}" 2> /dev/null || true
}
trap cleanup EXIT

# Vérifications avant tout travail : moteur Docker, images nécessaires
# (l'outil d'archivage, et restic si la copie S3 est configurée).
require_docker
require_image() {
	local var="$1" ref
	ref="$(env_var "${var}")"
	[[ -n "${ref}" ]] || die "${var} vide dans ${ROOT}/.env"
	image_present "${ref}" \
		|| die "image ${var} absente de ce serveur (${ref}), supprimée par un nettoyage Docker ? $(image_fix_hint "${ref}")"
}
require_image CADDY_IMAGE
if s3_configured; then
	require_image RESTIC_IMAGE
fi

STEP="verrou"
mkdir "${LOCK}" 2> /dev/null || die "une sauvegarde est déjà en cours (${LOCK})"
LOCKED=1
# Restes d'une sauvegarde interrompue brutalement : jamais utilisables.
rm -rf "${BACKUPS}"/*.partial
mkdir -p "${WORK}"

manifest() {
	printf '%s\n' "$*" >> "${WORK}/manifest.txt"
}


manifest "id=${ID}"
manifest "date=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
manifest "platform_root=${ROOT}"
manifest "repo_commit=$(git -C "${REPO_DIR}" rev-parse HEAD 2> /dev/null || echo inconnu)"
manifest "mode=à chaud (dumps cohérents, fichiers copiés après les dumps)"

# Ce que cet ensemble DOIT contenir, relevé sur la plateforme avant de
# commencer : le test de restauration vérifie que rien n'y manque.
EXPECT_ODOO=0
if pg_has_data || is_running odoo postgres; then
	EXPECT_ODOO=1
	manifest "attendu=odoo"
fi
SITES="$(all_sites)"
for site in ${SITES}; do
	manifest "attendu=wordpress:${site}"
done
EXPECT_COUCHDB=0
if couchdb_has_data || is_running couchdb couchdb; then
	EXPECT_COUCHDB=1
	manifest "attendu=couchdb"
fi

# --- Odoo : PostgreSQL, filestore, addons ---
STEP="Odoo"
if [[ "${EXPECT_ODOO}" -eq 1 ]]; then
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
STEP="WordPress"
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

# --- CouchDB (Obsidian LiveSync) ---
# Copie à chaud : les fichiers de CouchDB ne sont qu'ajoutés en fin de fichier,
# une copie interrompue en cours d'écriture se relit au dernier état cohérent.
STEP="CouchDB"
if [[ "${EXPECT_COUCHDB}" -eq 1 ]]; then
	# Jamais de montage d'une source absente : Docker la créerait en root.
	[[ -d "${ROOT}/couchdb/data" && -d "${ROOT}/couchdb/local.d" ]] \
		|| die "CouchDB est utilisé mais ${ROOT}/couchdb/data ou local.d est absent"
	mkdir -p "${WORK}/couchdb"
	log "CouchDB : données"
	root_tar "${ROOT}/couchdb/data" "${WORK}/couchdb/data.tar"
	log "CouchDB : réglages"
	root_tar "${ROOT}/couchdb/local.d" "${WORK}/couchdb/local.tar"
else
	log "CouchDB : non utilisé, ignoré"
fi

# --- Caddy, secrets, paramètres communs ---
STEP="Caddy, secrets, empreintes"
if [[ -f "${ROOT}/caddy/Caddyfile" ]]; then
	log "Caddy : configuration et certificats"
	mkdir -p "${WORK}/caddy"
	root_tar "${ROOT}/caddy" "${WORK}/caddy/caddy.tar"
fi
log "secrets et paramètres communs"
root_tar "${ROOT}/secrets" "${WORK}/secrets.tar"
cp "${ROOT}/.env" "${WORK}/platform.env"

# Images : références du .env et images réellement utilisées par les conteneurs.
for var in ODOO_IMAGE POSTGRES_IMAGE CADDY_IMAGE MARIADB_IMAGE COUCHDB_IMAGE WORDPRESS_IMAGE WORDPRESS_CLI_IMAGE RESTIC_IMAGE; do
	manifest "env_${var}=$(env_var "${var}")"
done
while read -r container; do
	[[ -n "${container}" ]] || continue
	manifest "container ${container} image=$(docker inspect --format '{{.Image}}' "${container}")"
done < <(docker ps --filter "name=^odoo-vps-" --format '{{.Names}}' | sort)

if [[ "${WITH_IMAGES}" -eq 1 ]]; then
	mkdir -p "${WORK}/images"
	for var in ODOO_IMAGE POSTGRES_IMAGE CADDY_IMAGE MARIADB_IMAGE COUCHDB_IMAGE WORDPRESS_IMAGE WORDPRESS_CLI_IMAGE RESTIC_IMAGE; do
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
if s3_configured; then
	STEP="copie S3"
	S3_STATE="échec"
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
	S3_STATE="envoyé"
	log "S3 : ensemble ${ID} envoyé"
else
	log "S3 non configuré (${RESTIC_REPO_FILE} absent) : copie locale uniquement"
fi

# Purge locale, seulement après réussite : garde les N ensembles les plus récents.
STEP="purge locale"
keep="$(env_var BACKUP_LOCAL_KEEP | grep . || echo 3)"
find "${BACKUPS}" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*T[0-9]*Z' | sort -r \
	| tail -n "+$((keep + 1))" | while read -r old; do
		log "purge locale : $(basename "${old}")"
		rm -rf "${old}"
	done
record "SUCCÈS"
log "terminé : ${ID}"
