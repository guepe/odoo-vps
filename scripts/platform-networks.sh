#!/usr/bin/env bash
set -euo pipefail

# Crée les réseaux Docker externes de la plateforme, ou vérifie ceux qui
# existent déjà. Compose ne gère pas leur cycle de vie : ils sont partagés
# entre projets (Caddy, Odoo, MariaDB, sites WordPress).
#
#   odoo-vps-proxy         bridge          Caddy, Odoo, frontaux WordPress
#   odoo-vps-odoo-db       bridge interne  Odoo et PostgreSQL seulement
#   odoo-vps-wordpress-db  bridge interne  MariaDB et sites WordPress seulement
#
# « interne » : pas d'accès extérieur par ce réseau. Les bases n'en ont pas
# d'autre ; Odoo et WordPress gardent l'accès sortant via le réseau proxy.
#
# Usage : scripts/platform-networks.sh
# Idempotent. Un réseau existant n'est jamais modifié ni supprimé : s'il ne
# correspond pas (driver, interne), le script s'arrête en erreur.

ensure_network() {
	local name="$1" internal="$2"
	if docker network inspect "${name}" > /dev/null 2>&1; then
		local actual
		actual="$(docker network inspect --format '{{.Driver}} {{.Internal}}' "${name}")"
		if [[ "${actual}" != "bridge ${internal}" ]]; then
			echo "[platform-networks] ${name} existe mais ne correspond pas : '${actual}', attendu 'bridge ${internal}'" >&2
			exit 1
		fi
		echo "[platform-networks] ${name} : déjà présent, conforme"
	else
		local options=(--driver bridge)
		[[ "${internal}" == "true" ]] && options+=(--internal)
		docker network create "${options[@]}" "${name}" > /dev/null
		echo "[platform-networks] ${name} : créé"
	fi
}

ensure_network odoo-vps-proxy false
ensure_network odoo-vps-odoo-db true
ensure_network odoo-vps-wordpress-db true
