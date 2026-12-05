#!/usr/bin/env bash
set -euo pipefail

# Surveillance de la plateforme /srv/docker. Alerte Telegram uniquement au
# changement d'état (apparition puis résolution d'un problème), pour éviter le
# spam ; les problèmes en cours sont aussi affichés à chaque exécution.
#
# Contrôles :
#   - disque de la racine, RAM et charge CPU (RAM/CPU : Linux, via /proc) ;
#   - conteneurs de chaque projet en marche et, s'ils ont un healthcheck,
#     sains : Caddy, Odoo + PostgreSQL, MariaDB (s'il y a des sites), CouchDB
#     (si COUCHDB_IMAGE est renseigné), chaque site WordPress ;
#   - HTTP : Odoo en direct (/web/health?db_server_status=1), Odoo public
#     (MONITOR_PUBLIC_URL), chaque site WordPress (WP_HEALTH_URL de son
#     site.env, sinon <premier domaine>/wp-login.php) ;
#   - sauvegardes : âge du dernier ensemble complet ; résultat et âge du
#     dernier test de restauration.
#
# Compte rendu quotidien (MONITOR_DAILY_REPORT, heure de MONITOR_TIMEZONE) :
# au premier passage après cette heure, un message résume le nombre de
# contrôles et les problèmes en cours. Son absence signale que le monitoring
# lui-même ne tourne plus.
#
# Usage :
#   scripts/platform-monitor.sh <racine>              (cron : toutes les 5 min)
#   scripts/platform-monitor.sh <racine> --details    liste chaque contrôle
# Secrets (facultatifs) : <racine>/secrets/monitor/telegram_bot_token et
# telegram_chat_id. Sans eux, rien n'est envoyé (affichage seulement).
# Paramètres (.env commun), défauts entre parenthèses : MONITOR_DISK_THRESHOLD
# (85), MONITOR_RAM_THRESHOLD (90), MONITOR_LOAD_FACTOR (1.0 : alerte si la charge
# à 1 min dépasse cœurs × facteur), MONITOR_HTTP_TIMEOUT (10),
# MONITOR_ODOO_URL (http://127.0.0.1:8069), MONITOR_PUBLIC_URL (vide),
# MONITOR_BACKUP_MAX_AGE_HOURS (26), MONITOR_RESTORE_TEST_MAX_AGE_DAYS (35),
# MONITOR_DAILY_REPORT (07:30 ; « off » pour désactiver), MONITOR_TIMEZONE
# (Europe/Brussels), MONITOR_STATE_FILE (~/.odoo-vps-platform-monitor.state).
# Code de sortie : 0 sans problème, 1 si au moins un problème est en cours.

LOG_PREFIX="platform-monitor"
# shellcheck source=lib/platform.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/platform.sh"

[[ $# -ge 1 && $# -le 2 ]] || die "usage : scripts/platform-monitor.sh <racine> [--details]"
platform_init "$1"
DETAILS=0
if [[ $# -eq 2 ]]; then
	[[ "$2" == "--details" ]] || die "option inconnue : $2"
	DETAILS=1
fi

setting() {
	local value
	value="$(env_var "$1")"
	echo "${value:-$2}"
}
DISK_THRESHOLD="$(setting MONITOR_DISK_THRESHOLD 85)"
RAM_THRESHOLD="$(setting MONITOR_RAM_THRESHOLD 90)"
LOAD_FACTOR="$(setting MONITOR_LOAD_FACTOR 1.0)"
HTTP_TIMEOUT="$(setting MONITOR_HTTP_TIMEOUT 10)"
ODOO_URL="$(setting MONITOR_ODOO_URL http://127.0.0.1:8069)"
PUBLIC_URL="$(setting MONITOR_PUBLIC_URL "")"
BACKUP_MAX_AGE_HOURS="$(setting MONITOR_BACKUP_MAX_AGE_HOURS 26)"
RESTORE_MAX_AGE_DAYS="$(setting MONITOR_RESTORE_TEST_MAX_AGE_DAYS 35)"
DAILY_REPORT="$(setting MONITOR_DAILY_REPORT 07:30)"
TIMEZONE="$(setting MONITOR_TIMEZONE Europe/Brussels)"
STATE_FILE="$(setting MONITOR_STATE_FILE "${HOME}/.odoo-vps-platform-monitor.state")"
REPORT_FILE="${STATE_FILE}.report"

TOKEN_FILE="${ROOT}/secrets/monitor/telegram_bot_token"
CHAT_FILE="${ROOT}/secrets/monitor/telegram_chat_id"
TELEGRAM=0
[[ -s "${TOKEN_FILE}" && -s "${CHAT_FILE}" ]] && TELEGRAM=1

touch "${STATE_FILE}"
PREVIOUS="$(cat "${STATE_FILE}")"
CURRENT=""
CHECKS=0
PROBLEMS=""

notify() {
	echo "$1"
	if [[ "${TELEGRAM}" -eq 1 ]]; then
		# Jeton passé par un fichier de configuration curl (-K) : jamais sur la
		# ligne de commande, donc invisible dans la liste des processus.
		printf 'url = "https://api.telegram.org/bot%s/sendMessage"\n' "$(tr -d '[:space:]' < "${TOKEN_FILE}")" \
			| curl -s -o /dev/null --max-time 10 -K - \
				--data-urlencode "chat_id=$(tr -d '[:space:]' < "${CHAT_FILE}")" \
				--data-urlencode "text=$1" || log "envoi Telegram impossible"
	fi
}

ok() {
	CHECKS=$((CHECKS + 1))
	[[ "${DETAILS}" -eq 0 ]] || echo "✓ $1"
}

problem() {
	local key="$1" message="$2"
	CHECKS=$((CHECKS + 1))
	CURRENT="${CURRENT}${key}"$'\n'
	PROBLEMS="${PROBLEMS}- ${message}"$'\n'
	if [[ "${DETAILS}" -eq 1 ]]; then
		echo "✗ ${message}"
	elif grep -qxF "${key}" <<< "${PREVIOUS}"; then
		echo "en cours : ${message}"
	else
		notify "🔴 odoo-vps : ${message}"
	fi
}

# --- Système ---
disk="$(df -P "${ROOT}" | awk 'NR == 2 { gsub("%", "", $5); print $5 }')"
if [[ "${disk}" -lt "${DISK_THRESHOLD}" ]]; then
	ok "disque ${ROOT} : ${disk} % (seuil ${DISK_THRESHOLD} %)"
else
	problem "disk" "disque de ${ROOT} à ${disk}% (seuil ${DISK_THRESHOLD}%)"
fi
if [[ -r /proc/meminfo ]]; then
	ram="$(awk '/^MemTotal:/ {t=$2} /^MemAvailable:/ {a=$2} END {printf "%d", (t-a)*100/t}' /proc/meminfo)"
	if [[ "${ram}" -lt "${RAM_THRESHOLD}" ]]; then
		ok "RAM : ${ram} % (seuil ${RAM_THRESHOLD} %)"
	else
		problem "ram" "RAM utilisée à ${ram}% (seuil ${RAM_THRESHOLD}%)"
	fi
fi
if [[ -r /proc/loadavg ]]; then
	load="$(cut -d' ' -f1 /proc/loadavg)"
	cpus="$(nproc)"
	if awk -v l="${load}" -v c="${cpus}" -v f="${LOAD_FACTOR}" 'BEGIN { exit !(l > c * f) }'; then
		problem "cpu" "charge CPU à ${load} pour ${cpus} cœur(s) (seuil ×${LOAD_FACTOR})"
	else
		ok "charge CPU : ${load} pour ${cpus} cœur(s) (seuil ×${LOAD_FACTOR})"
	fi
fi

# --- Conteneurs ---
# Vérifie chaque service attendu : un conteneur supprimé n'apparaît dans
# aucune liste, il faut donc chercher son absence.
check_services() {
	local project="$1" label="$2"
	shift 2
	local states service line
	states="$(docker ps -a --filter "label=com.docker.compose.project=${project}" \
		--format '{{.Label "com.docker.compose.service"}} {{.State}} {{.Status}}' 2> /dev/null || true)"
	for service in "$@"; do
		line="$(grep "^${service} " <<< "${states}" | head -n 1 || true)"
		if [[ -z "${line}" || "${line}" != "${service} running "* ]]; then
			problem "container:${project}/${service}" "${label} : conteneur ${service} absent ou arrêté"
		elif [[ "${line}" == *"(unhealthy)"* ]]; then
			problem "health:${project}/${service}" "${label} : conteneur ${service} en mauvaise santé"
		elif [[ "${line}" == *"(healthy)"* ]]; then
			ok "${label} : ${service} en marche, sain"
		else
			ok "${label} : ${service} en marche"
		fi
	done
}
# Images : la plateforme ne télécharge jamais rien. Une image supprimée par
# un nettoyage Docker (prune -a) n'empêche pas les services en marche, mais
# casse la tâche suivante qui en a besoin (sauvegarde, WP-CLI, redémarrage).
check_image() {
	local var="$1" ref="$2" label="$3"
	[[ -n "${ref}" ]] || return 0
	if image_present "${ref}"; then
		ok "image ${label} présente"
	else
		problem "image:${label}" "image ${label} absente de ce serveur (${ref}) : $(image_fix_hint "${ref}")"
	fi
}

SITES="$(all_sites)"
if docker info > /dev/null 2>&1; then
	check_services odoo-vps-caddy "Caddy" caddy
	check_services odoo-vps-odoo "Odoo" postgres odoo
	if [[ -n "${SITES}" ]]; then
		check_services odoo-vps-mariadb "MariaDB" mariadb
	fi
	for site in ${SITES}; do
		check_services "odoo-vps-wp-${site}" "WordPress ${site}" wordpress
	done
	if [[ -n "$(env_var COUCHDB_IMAGE)" ]]; then
		check_services odoo-vps-couchdb "CouchDB" couchdb
		check_image COUCHDB_IMAGE "$(env_var COUCHDB_IMAGE)" COUCHDB_IMAGE
	fi

	for var in ODOO_IMAGE POSTGRES_IMAGE CADDY_IMAGE; do
		check_image "${var}" "$(env_var "${var}")" "${var}"
	done
	if [[ -n "${SITES}" ]]; then
		for var in MARIADB_IMAGE WORDPRESS_IMAGE WORDPRESS_CLI_IMAGE; do
			check_image "${var}" "$(env_var "${var}")" "${var}"
		done
		for site in ${SITES}; do
			check_image WORDPRESS_IMAGE "$(get_var "$(site_env "${site}")" WORDPRESS_IMAGE)" "WORDPRESS_IMAGE (site ${site})"
		done
	fi
	if s3_configured; then
		check_image RESTIC_IMAGE "$(env_var RESTIC_IMAGE)" RESTIC_IMAGE
	fi
else
	# Un seul problème plutôt qu'une alerte par conteneur et par image.
	problem "docker" "moteur Docker injoignable : conteneurs et images non vérifiables"
fi

# --- HTTP ---
check_http() {
	local key="$1" label="$2" url="$3"
	local code
	code="$(curl -s -o /dev/null -w '%{http_code}' --max-time "${HTTP_TIMEOUT}" "${url}" || true)"
	if [[ "${code}" == "200" ]]; then
		ok "${label} : HTTP 200 ${url}"
	elif [[ "${code}" == "000" || -z "${code}" ]]; then
		problem "${key}" "${label} injoignable : nom inconnu, connexion refusée, délai dépassé ou certificat invalide (${url})"
	else
		problem "${key}" "${label} ne répond pas correctement (HTTP ${code}, ${url})"
	fi
}
check_http "http:odoo" "Odoo (direct)" "${ODOO_URL%/}/web/health?db_server_status=1"
if [[ -n "${PUBLIC_URL}" ]]; then
	check_http "http:odoo-public" "Odoo (public)" "${PUBLIC_URL%/}/web/health"
elif [[ "${DETAILS}" -eq 1 ]]; then
	echo "· Odoo (public) : non contrôlé (MONITOR_PUBLIC_URL vide)"
fi
for site in ${SITES}; do
	url="$(get_var "$(site_env "${site}")" WP_HEALTH_URL)"
	if [[ -z "${url}" ]]; then
		domain="$(get_var "$(site_env "${site}")" WP_DOMAINS)"
		domain="${domain%% *}"
		[[ "${domain}" == *://* ]] || domain="https://${domain}"
		url="${domain%/}/wp-login.php"
	fi
	check_http "http:wp-${site}" "WordPress ${site}" "${url}"
done

# --- Sauvegardes ---
# Âge en heures d'un identifiant AAAAMMJJTHHMMSSZ (UTC), GNU date ou BSD date.
age_hours() {
	local epoch
	epoch="$(date -u -d "${1:0:4}-${1:4:2}-${1:6:2}T${1:9:2}:${1:11:2}:${1:13:2}Z" +%s 2> /dev/null \
		|| date -u -j -f '%Y%m%dT%H%M%SZ' "$1" +%s 2> /dev/null || echo 0)"
	echo $((($(date -u +%s) - epoch) / 3600))
}
latest_set="$(find "${ROOT}/backups" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*T[0-9]*Z' \
	2> /dev/null | sort | tail -n 1)"
if [[ -z "${latest_set}" ]]; then
	problem "backup:none" "aucune sauvegarde complète dans ${ROOT}/backups"
else
	hours="$(age_hours "$(basename "${latest_set}")")"
	if [[ "${hours}" -le "${BACKUP_MAX_AGE_HOURS}" ]]; then
		ok "sauvegarde : dernière il y a ${hours} h (seuil ${BACKUP_MAX_AGE_HOURS} h)"
	else
		problem "backup:age" "dernière sauvegarde complète il y a ${hours} h (seuil ${BACKUP_MAX_AGE_HOURS} h)"
	fi
fi
# Résultat de la dernière exécution de la sauvegarde, et dernière copie S3
# réussie : une sauvegarde locale récente ne dit pas que la copie hors du
# serveur est partie (cas réel : image restic supprimée, S3 en échec).
STATUS_LOG="${ROOT}/backups/backup-status.log"
# Lecture par champs exacts (tabulations), jamais par sous-chaîne : une ligne
# n'est valide que si ses 5 champs ont la forme
# DATE, set=ID, result=ok|failed, step=<code>, s3=<code>. Tout le reste
# (ancien format, champ en trop ou manquant) est invalide, donc jamais un succès.
# Lignes non vides d'un journal, en ne retirant que le CR final de chaque ligne
# (même lecture que l'interface ; un CR interne rend la ligne invalide).
journal_lines() { awk '{ sub(/\r$/, "") } length' "$1"; }
# shellcheck disable=SC2016  # programme awk : aucune expansion shell voulue
STATUS_VALID='NF == 5 && $2 ~ /^set=[0-9]+T[0-9]+Z$/ \
	&& ($3 == "result=ok" || $3 == "result=failed") \
	&& $4 ~ /^step=(preflight|lock|odoo|wordpress|couchdb|base_files|s3_copy|local_purge)$/ \
	&& $5 ~ /^s3=(sent|failed|not_attempted|not_configured)$/'
if [[ -s "${STATUS_LOG}" ]]; then
	# Dernière ligne non vide (CR ignoré) : « ok », « failed:<étape> » ou rien si invalide.
	last_run="$(journal_lines "${STATUS_LOG}" | tail -n 1 | awk -F'\t' "${STATUS_VALID}"' {
		if ($3 == "result=ok") print "ok"; else print "failed:" substr($4, 6)
	}')"
	if [[ "${last_run}" == "ok" ]]; then
		ok "dernière exécution de la sauvegarde : SUCCÈS"
	else
		step=""
		if [[ "${last_run}" == failed:* ]]; then
			case "${last_run#failed:}" in
				preflight) step="vérifications de départ" ;;
				lock) step="verrou" ;;
				odoo) step="Odoo" ;;
				wordpress) step="WordPress" ;;
				couchdb) step="CouchDB" ;;
				base_files) step="Caddy, secrets, empreintes" ;;
				s3_copy) step="copie S3" ;;
				local_purge) step="purge locale" ;;
			esac
		fi
		problem "backup:failed" "dernière sauvegarde en échec (étape : ${step:-inconnue}) : voir son journal (~/platform-backup.log)"
	fi
fi
if s3_configured; then
	# Dernière copie S3 réussie : dernière ligne VALIDE avec s3=sent, quel que
	# soit son résultat (un échec de purge locale après l'envoi reste une copie réussie).
	s3_id=""
	if [[ -f "${STATUS_LOG}" ]]; then
		s3_id="$(journal_lines "${STATUS_LOG}" | awk -F'\t' "${STATUS_VALID}"' && $5 == "s3=sent" { id = substr($2, 5) } END { print id }')"
	fi
	if [[ -z "${s3_id}" ]]; then
		problem "backup:s3" "copie S3 : aucune réussite enregistrée (${STATUS_LOG})"
	else
		s3_hours="$(age_hours "${s3_id}")"
		if [[ "${s3_hours}" -le "${BACKUP_MAX_AGE_HOURS}" ]]; then
			ok "copie S3 : dernière réussie il y a ${s3_hours} h (seuil ${BACKUP_MAX_AGE_HOURS} h)"
		else
			problem "backup:s3" "copie S3 : dernière réussie il y a ${s3_hours} h (seuil ${BACKUP_MAX_AGE_HOURS} h)"
		fi
	fi
elif [[ "${DETAILS}" -eq 1 ]]; then
	echo "· copie S3 : non configurée (${ROOT}/secrets/backup/restic_repository)"
fi

RESTORE_LOG="${ROOT}/backups/restore-tests.log"
if [[ ! -s "${RESTORE_LOG}" ]]; then
	problem "restore:none" "aucun test de restauration enregistré (scripts/platform-restore-test.sh)"
else
	last="$(journal_lines "${RESTORE_LOG}" | tail -n 1)"
	tested="$(cut -f1 <<< "${last}" | tr -d ':-')"
	days=$(($(age_hours "${tested:0:15}Z") / 24))
	# Valide si : exactement 6 champs, set=<id d'ensemble>, source=, result=ok
	# exact (4e), duree=<n>s (5e). Le détail (6e champ) n'est jamais lu.
	restore_ok="$(awk -F'\t' 'NF == 6 && $2 ~ /^set=[0-9]+T[0-9]+Z$/ \
	&& $3 ~ /^source=/ && $4 == "result=ok" && $5 ~ /^duree=[0-9]+s$/ { print "ok" }' <<< "${last}")"
	if [[ "${restore_ok}" != "ok" ]]; then
		problem "restore:failed" "dernier test de restauration en échec (${RESTORE_LOG})"
	elif [[ "${days}" -gt "${RESTORE_MAX_AGE_DAYS}" ]]; then
		problem "restore:age" "dernier test de restauration il y a ${days} jours (seuil ${RESTORE_MAX_AGE_DAYS})"
	else
		ok "test de restauration : SUCCÈS il y a ${days} j (seuil ${RESTORE_MAX_AGE_DAYS} j)"
	fi
fi

if [[ "${DETAILS}" -eq 1 ]]; then
	if [[ "${TELEGRAM}" -eq 1 ]]; then
		echo "· Telegram : configuré (alertes et compte rendu quotidien envoyés)"
	else
		echo "· Telegram : non configuré (${ROOT}/secrets/monitor/) : affichage seulement"
	fi
	echo "· compte rendu quotidien : ${DAILY_REPORT} (${TIMEZONE})"
	echo "${CHECKS} contrôles, $(grep -c . <<< "${CURRENT}" || true) problème(s)"
	# Consultation seulement : ni alerte, ni état modifié.
	[[ -z "${CURRENT}" ]] || exit 1
	exit 0
fi

# --- Résolutions ---
while read -r key; do
	[[ -n "${key}" ]] || continue
	grep -qxF "${key}" <<< "${CURRENT}" || notify "✅ odoo-vps : problème résolu (${key})"
done <<< "${PREVIOUS}"
printf '%s' "${CURRENT}" > "${STATE_FILE}"

# --- Compte rendu quotidien ---
# Une fois par jour, au premier passage après l'heure prévue (heure locale de
# MONITOR_TIMEZONE, pas celle du serveur, souvent en UTC).
if [[ "${DAILY_REPORT}" =~ ^([0-9]{2}):([0-9]{2})$ ]]; then
	today="$(TZ="${TIMEZONE}" date +%F)"
	now="$(TZ="${TIMEZONE}" date +%H%M)"
	scheduled="${DAILY_REPORT/:/}"
	# 10# : « 0730 » est un nombre décimal, pas octal.
	if [[ "$(cat "${REPORT_FILE}" 2> /dev/null || true)" != "${today}" ]] \
		&& ((10#${now} >= 10#${scheduled})); then
		if [[ -z "${CURRENT}" ]]; then
			notify "✅ odoo-vps : ${CHECKS} contrôles OK (compte rendu quotidien)"
		else
			notify "⚠️ odoo-vps : ${CHECKS} contrôles, problème(s) en cours :"$'\n'"${PROBLEMS%$'\n'}"
		fi
		echo "${today}" > "${REPORT_FILE}"
	fi
elif [[ "${DAILY_REPORT}" != "off" ]]; then
	log "MONITOR_DAILY_REPORT invalide (« ${DAILY_REPORT} », attendu HH:MM ou off) : compte rendu ignoré"
fi

if [[ -n "${CURRENT}" ]]; then
	exit 1
fi
echo "aucun problème"
