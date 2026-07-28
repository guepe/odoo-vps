#!/usr/bin/env bash
set -euo pipefail

# Déploie et démarre la stack sur un environnement déjà cloné (VPS ou local) :
# génère .env et config/odoo.conf si absents (secrets aléatoires), corrige les
# permissions de filestore/, démarre Docker Compose, puis initialise la base
# Odoo au tout premier lancement (voir scripts/init-db.sh).
#
# Prérequis : dépôt déjà cloné, Docker + Docker Compose installés (voir
# scripts/bootstrap.sh sur un VPS neuf).
#
# Usage : scripts/deploy.sh
# Idempotent : relançable (après un `git pull`) sans régénérer les secrets ni
# ré-initialiser une base déjà existante.

cd "$(dirname "${BASH_SOURCE[0]}")/.."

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

set -a
# shellcheck disable=SC1091
source .env
set +a

echo "[deploy] préparation de filestore/ (écriture par le conteneur odoo, uid 100)"
mkdir -p filestore
chmod 777 filestore 2>/dev/null || echo "[deploy] permissions de filestore/ non modifiables (probablement déjà correctes, appartient au conteneur) : ignoré"

echo "[deploy] démarrage de la stack (reconstruction de l'image odoo si besoin)"
docker compose up -d --wait --build

DB_EXISTS="$(docker compose exec -T postgres psql -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" -tAc "SELECT 1 FROM pg_database WHERE datname='odoo'")"

if [[ "${DB_EXISTS}" == "1" ]]; then
	echo "[deploy] base 'odoo' déjà initialisée, init-db.sh non relancé"
else
	echo "[deploy] première initialisation de la base"
	scripts/init-db.sh
fi

echo "[deploy] terminé."
