#!/usr/bin/env bash
set -euo pipefail

# Déploie et démarre la stack sur un environnement déjà cloné (VPS ou local) :
# génère .env et config/odoo.conf si absents (secrets aléatoires), corrige les
# permissions de filestore/, démarre Docker Compose, puis initialise la base
# Odoo au tout premier lancement (voir legacy/scripts/init-db.sh).
#
# Prérequis : dépôt déjà cloné, Docker + Docker Compose installés (voir
# legacy/scripts/bootstrap.sh sur un VPS neuf).
#
# Usage : legacy/scripts/deploy.sh
# Idempotent : relançable (après un `git pull`) sans régénérer les secrets ni
# ré-initialiser une base déjà existante.

cd "$(dirname "${BASH_SOURCE[0]}")/../.."

if [[ -f .env ]]; then
	echo "[deploy] .env déjà présent, conservé tel quel"
else
	echo "[deploy] génération de .env"
	cp .env.example .env
	PW="$(openssl rand -base64 24)"
	sed -i.bak "s#^POSTGRES_PASSWORD=.*#POSTGRES_PASSWORD=${PW}#" .env
	rm -f .env.bak
	unset PW
fi

if [[ -f config/odoo.conf ]]; then
	echo "[deploy] config/odoo.conf déjà présent, conservé tel quel"
else
	echo "[deploy] génération de config/odoo.conf"
	cp config/odoo.conf.example config/odoo.conf
	MASTER_PW="$(openssl rand -base64 24)"
	sed -i.bak "s#^; admin_passwd.*#admin_passwd = ${MASTER_PW}#" config/odoo.conf
	rm -f config/odoo.conf.bak
	unset MASTER_PW
fi

# Migration d'un odoo.conf généré avant le support de plusieurs dépôts
# d'addons : remplace l'ancienne valeur par défaut d'addons_path (un seul
# dépôt listé) par le joker qui prend tous les dépôts de addons/. Une valeur
# personnalisée est laissée telle quelle. Idempotent. odoo.conf n'étant lu
# qu'au démarrage, le service odoo est redémarré plus bas si besoin.
OLD_ADDONS_PATH="addons_path = /mnt/extra-addons,/mnt/extra-addons/comics-collections"
NEW_ADDONS_PATH="addons_path = /mnt/extra-addons,/mnt/extra-addons/*"
RESTART_ODOO=0
if grep -qxF "${OLD_ADDONS_PATH}" config/odoo.conf; then
	echo "[deploy] config/odoo.conf : addons_path étendu à tous les dépôts de addons/"
	sed -i.bak "s#^${OLD_ADDONS_PATH}\$#${NEW_ADDONS_PATH}#" config/odoo.conf
	rm -f config/odoo.conf.bak
	RESTART_ODOO=1
fi

set -a
# shellcheck disable=SC1091
source .env
set +a

echo "[deploy] préparation de filestore/ (écriture par le conteneur odoo, uid 100)"
mkdir -p filestore
chmod 777 filestore 2>/dev/null || echo "[deploy] permissions de filestore/ non modifiables (probablement déjà correctes, appartient au conteneur) : ignoré"

echo "[deploy] démarrage de la stack (reconstruction de l'image odoo si besoin)"
docker compose up -d --wait --build

if [[ "${RESTART_ODOO}" -eq 1 ]]; then
	echo "[deploy] redémarrage du service odoo (nouvelle configuration)"
	docker compose restart odoo
fi

DB_EXISTS="$(docker compose exec -T postgres psql -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" -tAc "SELECT 1 FROM pg_database WHERE datname='odoo'")"

if [[ "${DB_EXISTS}" == "1" ]]; then
	echo "[deploy] base 'odoo' déjà initialisée, init-db.sh non relancé"
else
	echo "[deploy] première initialisation de la base"
	legacy/scripts/init-db.sh
fi

echo "[deploy] terminé."
