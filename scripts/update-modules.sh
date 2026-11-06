#!/usr/bin/env bash
set -euo pipefail

# Met à jour des modules Odoo (-u) dans la base puis redémarre le service
# odoo pour qu'il recharge le code et les données à jour.
#
# S'appuie sur le service `odoo-update` de compose.yaml (profil "update") :
# conteneur ponctuel `docker compose run --rm`, qui passe par l'entrypoint de
# l'image (connexion Postgres via HOST/USER/PASSWORD). Ne pas utiliser
# `docker exec` sur le conteneur odoo : l'entrypoint est contourné.
#
# Usage :
#   scripts/update-modules.sh                  # modules par défaut (Comics-collections)
#   scripts/update-modules.sh mod_a,mod_b      # liste explicite
#   scripts/update-modules.sh all              # tous les modules installés
#
# Défauts surchargeables via .env : ODOO_DB (odoo), ODOO_UPDATE_MODULES.
# Idempotent : relancer une mise à jour déjà appliquée ne change rien.

cd "$(dirname "${BASH_SOURCE[0]}")/.."

if [[ $# -gt 0 ]]; then
	export ODOO_UPDATE_MODULES="$1"
fi

echo "[update-modules] mise à jour : ${ODOO_UPDATE_MODULES:-défaut de compose.yaml}"
docker compose --profile update run --rm odoo-update

echo "[update-modules] redémarrage du service odoo"
docker compose restart odoo

echo "[update-modules] terminé."
