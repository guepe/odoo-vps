#!/usr/bin/env bash
set -euo pipefail

# Initialise la base Odoo unique (module base, sans données de démo) et
# définit le mot de passe de l'utilisateur admin. A lancer une seule fois par
# environnement (local ou VPS), après un premier `docker compose up -d` et
# avec config/odoo.conf déjà en place (list_db = False, dbfilter = ^odoo$).
#
# Usage : legacy/scripts/init-db.sh
#
# Affiche un mot de passe admin temporaire à la fin : à changer immédiatement
# après la première connexion (Réglages > Mon profil > Changer le mot de
# passe).

cd "$(dirname "${BASH_SOURCE[0]}")/../.."

DB_NAME="odoo"
ADMIN_LOGIN="admin"
ADMIN_PASSWORD="$(openssl rand -base64 18)"

echo "[init-db] création + installation de la base '${DB_NAME}' (module base, sans démo)"
docker compose run --rm odoo odoo -d "${DB_NAME}" -i base --without-demo=True --stop-after-init

echo "[init-db] définition du mot de passe admin"
docker compose run --rm -T odoo odoo shell -d "${DB_NAME}" <<PYEOF
user = env['res.users'].search([('login', '=', '${ADMIN_LOGIN}')], limit=1)
user.write({'password': '${ADMIN_PASSWORD}'})
env.cr.commit()
PYEOF

echo "[init-db] redémarrage du service odoo"
docker compose restart odoo

cat <<SUMMARY

[init-db] terminé.
  Base       : ${DB_NAME}
  Login      : ${ADMIN_LOGIN}
  Mot de passe (temporaire, à changer immédiatement après connexion) :
  ${ADMIN_PASSWORD}

SUMMARY
