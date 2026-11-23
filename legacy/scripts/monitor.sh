#!/usr/bin/env bash
set -euo pipefail

# Surveillance légère du VPS : disque, RAM, charge CPU, état des conteneurs
# Docker, réponse HTTP d'Odoo (en direct et via Caddy). Alerte via Telegram
# uniquement au changement d'état (apparition ou résolution d'un problème) —
# pas à chaque exécution, pour éviter le spam.
#
# Linux/VPS uniquement (utilise df --output, /proc/loadavg). Prévu pour
# tourner via cron toutes les 5 minutes.
#
# Usage : legacy/scripts/monitor.sh
# Variables (.env) : TELEGRAM_BOT_TOKEN, TELEGRAM_CHAT_ID (obligatoires).
# Optionnelles : MONITOR_DISK_THRESHOLD (défaut 85), MONITOR_RAM_THRESHOLD
# (défaut 90), MONITOR_LOAD_FACTOR (défaut 1.0 : alerte si la charge à 1 min
# dépasse nb de coeurs × facteur), MONITOR_STATE_FILE (défaut ~/.odoo-vps-monitor.state),
# MONITOR_PUBLIC_URL (ex. https://comics.belspace.net ; vide = pas de
# contrôle via Caddy), MONITOR_HTTP_TIMEOUT (secondes, défaut 10).

cd "$(dirname "${BASH_SOURCE[0]}")/../.."

set -a
# shellcheck disable=SC1091
source .env
set +a

STATE_FILE="${MONITOR_STATE_FILE:-$HOME/.odoo-vps-monitor.state}"
DISK_THRESHOLD="${MONITOR_DISK_THRESHOLD:-85}"
RAM_THRESHOLD="${MONITOR_RAM_THRESHOLD:-90}"
LOAD_FACTOR="${MONITOR_LOAD_FACTOR:-1.0}"
HTTP_TIMEOUT="${MONITOR_HTTP_TIMEOUT:-10}"

touch "${STATE_FILE}"
PREVIOUS_PROBLEMS="$(cat "${STATE_FILE}")"
CURRENT_PROBLEMS=""

send_telegram() {
	local message="$1"
	curl -s -X POST "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
		--data-urlencode "chat_id=${TELEGRAM_CHAT_ID}" \
		--data-urlencode "text=${message}" \
		> /dev/null
}

add_problem() {
	local key="$1"
	local message="$2"
	CURRENT_PROBLEMS="${CURRENT_PROBLEMS}${key}"$'\n'
	if ! grep -qxF "${key}" <<< "${PREVIOUS_PROBLEMS}"; then
		send_telegram "🔴 odoo-vps : ${message}"
	fi
}

# --- Disque (partition racine) ---
DISK_USAGE="$(df --output=pcent / | tail -1 | tr -dc '0-9')"
if [[ "${DISK_USAGE}" -ge "${DISK_THRESHOLD}" ]]; then
	add_problem "disk" "disque à ${DISK_USAGE}% (seuil ${DISK_THRESHOLD}%)"
fi

# --- RAM ---
RAM_USAGE="$(free | awk '/^Mem:/ {printf "%d", $3/$2*100}')"
if [[ "${RAM_USAGE}" -ge "${RAM_THRESHOLD}" ]]; then
	add_problem "ram" "RAM utilisée à ${RAM_USAGE}% (seuil ${RAM_THRESHOLD}%)"
fi

# --- Charge CPU (load average 1 min vs nombre de coeurs) ---
CPU_COUNT="$(nproc)"
LOAD1="$(cut -d' ' -f1 /proc/loadavg)"
if awk -v l="${LOAD1}" -v c="${CPU_COUNT}" -v f="${LOAD_FACTOR}" 'BEGIN { exit !(l > c * f) }'; then
	add_problem "cpu" "charge CPU à ${LOAD1} pour ${CPU_COUNT} coeur(s) (seuil ×${LOAD_FACTOR})"
fi

# --- Conteneurs Docker Compose ---
# Vérifie explicitement chaque service attendu : un service dont le
# conteneur a été supprimé (ex. `docker compose down`) n'apparaît dans
# aucune sortie de `docker compose ps`, il faut donc chercher son absence,
# pas seulement l'état de ce qui est listé.
EXPECTED_SERVICES=(postgres odoo caddy)
RUNNING_SERVICES="$(docker compose ps --format '{{.Service}} {{.State}}' | awk '$2 == "running" {print $1}')"
for service in "${EXPECTED_SERVICES[@]}"; do
	if ! grep -qxF "${service}" <<< "${RUNNING_SERVICES}"; then
		add_problem "container:${service}" "conteneur '${service}' absent ou non démarré"
	fi
done

# --- Réponses HTTP ---
# /web/health?db_server_status=1 (Odoo 16+) : 200 seulement si Odoo répond
# ET atteint PostgreSQL. Un conteneur « running » peut être bloqué ou en
# erreur : seul un vrai appel HTTP le révèle. curl renvoie le code 000 en cas
# d'échec réseau, de délai dépassé ou de certificat TLS invalide/expiré.
check_http() {
	local key="$1"
	local label="$2"
	local url="$3"
	local code
	code="$(curl -s -o /dev/null -w '%{http_code}' --max-time "${HTTP_TIMEOUT}" "${url}" || true)"
	if [[ "${code}" != "200" ]]; then
		add_problem "${key}" "${label} ne répond pas correctement (HTTP ${code}, ${url})"
	fi
}

# Odoo en direct (port publié sur 127.0.0.1 uniquement, voir compose.yaml).
check_http "http:odoo" "Odoo (direct)" "http://127.0.0.1:8069/web/health?db_server_status=1"

# Chaîne complète vue de l'extérieur : DNS, Caddy, HTTPS, Odoo.
if [[ -n "${MONITOR_PUBLIC_URL:-}" ]]; then
	check_http "http:public" "Site public (Caddy)" "${MONITOR_PUBLIC_URL%/}/web/health"
fi

# --- Résolutions (problèmes précédents disparus) ---
while read -r key; do
	[[ -z "${key}" ]] && continue
	if ! grep -qxF "${key}" <<< "${CURRENT_PROBLEMS}"; then
		send_telegram "✅ odoo-vps : problème résolu (${key})"
	fi
done <<< "${PREVIOUS_PROBLEMS}"

printf '%s' "${CURRENT_PROBLEMS}" > "${STATE_FILE}"
