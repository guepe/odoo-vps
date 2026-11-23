#!/usr/bin/env bash
set -euo pipefail

# Met à jour des modules Odoo (-u) dans la base puis redémarre le service
# odoo pour qu'il recharge le code et les données à jour.
#
# Le service odoo est ARRÊTÉ pendant la mise à jour : sinon son worker cron
# peut être en train d'exécuter une tâche planifiée (ligne ir_cron verrouillée)
# et le chargement du XML de ce cron échoue avec « This cron task is currently
# being executed and may not be modified ». Arrêter odoo coupe sa connexion
# Postgres et libère le verrou. Coupure de service : durée de la mise à jour.
# Odoo est redémarré dans tous les cas (trap), même si la mise à jour échoue.
#
# S'appuie sur le service `odoo-update` de compose.yaml (profil "update") :
# conteneur ponctuel `docker compose run --rm`, qui passe par l'entrypoint de
# l'image (connexion Postgres via HOST/USER/PASSWORD). Ne pas utiliser
# `docker exec` sur le conteneur odoo : l'entrypoint est contourné.
#
# Usage :
#   legacy/scripts/update-modules.sh                  # modules par défaut (Comics-collections)
#   legacy/scripts/update-modules.sh mod_a,mod_b      # liste explicite
#   legacy/scripts/update-modules.sh all              # tous les modules installés
#
# Défauts surchargeables via .env : ODOO_DB (odoo), ODOO_UPDATE_MODULES.
# Idempotent : relancer une mise à jour déjà appliquée ne change rien.

cd "$(dirname "${BASH_SOURCE[0]}")/../.."

if [[ $# -gt 0 ]]; then
	export ODOO_UPDATE_MODULES="$1"
fi

restart_odoo() {
	echo "[update-modules] redémarrage du service odoo"
	docker compose start odoo
}

echo "[update-modules] arrêt du service odoo (libère les crons en cours)"
docker compose stop odoo
trap restart_odoo EXIT

echo "[update-modules] mise à jour : ${ODOO_UPDATE_MODULES:-défaut de compose.yaml}"
docker compose --profile update run --rm odoo-update

trap - EXIT
restart_odoo
echo "[update-modules] terminé."
