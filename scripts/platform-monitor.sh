#!/usr/bin/env bash
set -euo pipefail

# Surveillance de la plateforme /srv/docker. Alerte Telegram uniquement au
# changement d'état (apparition puis résolution d'un problème), pour éviter le
# spam ; les problèmes en cours sont aussi affichés à chaque exécution.
#
# Contrôles :
#   - disque de la racine, RAM et charge CPU (RAM/CPU : Linux, via /proc) ;
#   - conteneurs de chaque projet en marche et, s'ils ont un healthcheck,
#     sains : Caddy, Odoo + PostgreSQL, MariaDB (s'il y a des sites), chaque
#     site WordPress ;
#   - HTTP : Odoo en direct (/web/health?db_server_status=1), Odoo public
#     (MONITOR_PUBLIC_URL), chaque site WordPress (WP_HEALTH_URL de son
#     site.env, sinon <premier domaine>/wp-login.php) ;
#   - sauvegardes : âge du dernier ensemble complet ; résultat et âge du
#     dernier test de restauration.
#
# Usage : scripts/platform-monitor.sh <racine>      (cron : toutes les 5 min)
# Secrets (facultatifs) : <racine>/secrets/monitor/telegram_bot_token et
# telegram_chat_id. Sans eux, rien n'est envoyé (affichage seulement).
# Paramètres (.env commun), défauts entre parenthèses : MONITOR_DISK_THRESHOLD
# (85), MONITOR_RAM_THRESHOLD (90), MONITOR_HTTP_TIMEOUT (10),
# MONITOR_ODOO_URL (http://127.0.0.1:8069), MONITOR_PUBLIC_URL (vide),
# MONITOR_BACKUP_MAX_AGE_HOURS (26), MONITOR_RESTORE_TEST_MAX_AGE_DAYS (35),
# MONITOR_STATE_FILE (~/.odoo-vps-platform-monitor.state).
# Code de sortie : 0 sans problème, 1 si au moins un problème est en cours.

LOG_PREFIX="platform-monitor"
# shellcheck source=lib/platform.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/platform.sh"

[[ $# -eq 1 ]] || die "usage : scripts/platform-monitor.sh <racine>"
platform_init "$1"

setting() {
	local value
	value="$(env_var "$1")"
	echo "${value:-$2}"
}
DISK_THRESHOLD="$(setting MONITOR_DISK_THRESHOLD 85)"
RAM_THRESHOLD="$(setting MONITOR_RAM_THRESHOLD 90)"
HTTP_TIMEOUT="$(setting MONITOR_HTTP_TIMEOUT 10)"
ODOO_URL="$(setting MONITOR_ODOO_URL http://127.0.0.1:8069)"
PUBLIC_URL="$(setting MONITOR_PUBLIC_URL "")"
BACKUP_MAX_AGE_HOURS="$(setting MONITOR_BACKUP_MAX_AGE_HOURS 26)"
RESTORE_MAX_AGE_DAYS="$(setting MONITOR_RESTORE_TEST_MAX_AGE_DAYS 35)"
STATE_FILE="$(setting MONITOR_STATE_FILE "${HOME}/.odoo-vps-platform-monitor.state")"

TOKEN_FILE="${ROOT}/secrets/monitor/telegram_bot_token"
CHAT_FILE="${ROOT}/secrets/monitor/telegram_chat_id"

touch "${STATE_FILE}"
PREVIOUS="$(cat "${STATE_FILE}")"
CURRENT=""

notify() {
	echo "$1"
	if [[ -s "${TOKEN_FILE}" && -s "${CHAT_FILE}" ]]; then
		# Jeton passé par un fichier de configuration curl (-K) : jamais sur la
		# ligne de commande, donc invisible dans la liste des processus.
		printf 'url = "https://api.telegram.org/bot%s/sendMessage"\n' "$(tr -d '[:space:]' < "${TOKEN_FILE}")" \
			| curl -s -o /dev/null --max-time 10 -K - \
				--data-urlencode "chat_id=$(tr -d '[:space:]' < "${CHAT_FILE}")" \
				--data-urlencode "text=$1" || log "envoi Telegram impossible"
	fi
}

problem() {
	local key="$1" message="$2"
	CURRENT="${CURRENT}${key}"$'\n'
	if grep -qxF "${key}" <<< "${PREVIOUS}"; then
		echo "en cours : ${message}"
	else
		notify "🔴 odoo-vps : ${message}"
	fi
}

# --- Système ---
disk="$(df -P "${ROOT}" | awk 'NR == 2 { gsub("%", "", $5); print $5 }')"
[[ "${disk}" -lt "${DISK_THRESHOLD}" ]] || problem "disk" "disque de ${ROOT} à ${disk}% (seuil ${DISK_THRESHOLD}%)"
if [[ -r /proc/meminfo ]]; then
	ram="$(awk '/^MemTotal:/ {t=$2} /^MemAvailable:/ {a=$2} END {printf "%d", (t-a)*100/t}' /proc/meminfo)"
	[[ "${ram}" -lt "${RAM_THRESHOLD}" ]] || problem "ram" "RAM utilisée à ${ram}% (seuil ${RAM_THRESHOLD}%)"
fi
if [[ -r /proc/loadavg ]]; then
	load="$(cut -d' ' -f1 /proc/loadavg)"
	cpus="$(nproc)"
	if awk -v l="${load}" -v c="${cpus}" 'BEGIN { exit !(l > c) }'; then
		problem "cpu" "charge CPU à ${load} pour ${cpus} cœur(s)"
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
		fi
	done
}
check_services odoo-vps-caddy "Caddy" caddy
check_services odoo-vps-odoo "Odoo" postgres odoo
SITES="$(all_sites)"
if [[ -n "${SITES}" ]]; then
	check_services odoo-vps-mariadb "MariaDB" mariadb
fi
for site in ${SITES}; do
	check_services "odoo-vps-wp-${site}" "WordPress ${site}" wordpress
done

# --- HTTP ---
check_http() {
	local key="$1" label="$2" url="$3"
	local code
	code="$(curl -s -o /dev/null -w '%{http_code}' --max-time "${HTTP_TIMEOUT}" "${url}" || true)"
	[[ "${code}" == "200" ]] || problem "${key}" "${label} ne répond pas correctement (HTTP ${code}, ${url})"
}
check_http "http:odoo" "Odoo (direct)" "${ODOO_URL%/}/web/health?db_server_status=1"
if [[ -n "${PUBLIC_URL}" ]]; then
	check_http "http:odoo-public" "Odoo (public)" "${PUBLIC_URL%/}/web/health"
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
	[[ "${hours}" -le "${BACKUP_MAX_AGE_HOURS}" ]] \
		|| problem "backup:age" "dernière sauvegarde complète il y a ${hours} h (seuil ${BACKUP_MAX_AGE_HOURS} h)"
fi
RESTORE_LOG="${ROOT}/backups/restore-tests.log"
if [[ ! -s "${RESTORE_LOG}" ]]; then
	problem "restore:none" "aucun test de restauration enregistré (scripts/platform-restore-test.sh)"
else
	last="$(tail -n 1 "${RESTORE_LOG}")"
	[[ "${last}" == *$'\tresultat=SUCCÈS\t'* ]] \
		|| problem "restore:failed" "dernier test de restauration en échec (${RESTORE_LOG})"
	tested="$(cut -f1 <<< "${last}" | tr -d ':-')"
	days=$(($(age_hours "${tested:0:15}Z") / 24))
	[[ "${days}" -le "${RESTORE_MAX_AGE_DAYS}" ]] \
		|| problem "restore:age" "dernier test de restauration il y a ${days} jours (seuil ${RESTORE_MAX_AGE_DAYS})"
fi

# --- Résolutions ---
while read -r key; do
	[[ -n "${key}" ]] || continue
	grep -qxF "${key}" <<< "${CURRENT}" || notify "✅ odoo-vps : problème résolu (${key})"
done <<< "${PREVIOUS}"

printf '%s' "${CURRENT}" > "${STATE_FILE}"
if [[ -n "${CURRENT}" ]]; then
	exit 1
fi
echo "aucun problème"
