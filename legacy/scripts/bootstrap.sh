#!/usr/bin/env bash
set -euo pipefail

# Provisioning initial d'un VPS Ubuntu 24.04 pour héberger Odoo via Docker
# Compose : mise à jour système, utilisateur d'administration, Docker +
# Docker Compose, firewall (UFW), Fail2ban.
#
# A exécuter en root sur une VPS neuve. Idempotent : peut être relancé sans
# effet de bord si une étape a déjà été faite.
#
# Usage (depuis la machine locale, sans copier le script sur le VPS) :
#   ssh root@<ip> 'bash -s' -- <nom_utilisateur> < legacy/scripts/bootstrap.sh
#
# Usage (script déjà copié sur le VPS) :
#   sudo legacy/scripts/bootstrap.sh <nom_utilisateur>

ADMIN_USER="${1:-odoo}"

if [[ "$(id -u)" -ne 0 ]]; then
	echo "Ce script doit être exécuté en root (ou via sudo)." >&2
	exit 1
fi

echo "[bootstrap] mise à jour du système"
apt-get update -y
apt-get upgrade -y

echo "[bootstrap] paquets de base"
apt-get install -y ca-certificates curl gnupg ufw fail2ban

echo "[bootstrap] utilisateur d'administration : ${ADMIN_USER}"
if ! id "${ADMIN_USER}" &>/dev/null; then
	adduser --disabled-password --gecos "" "${ADMIN_USER}"
	usermod -aG sudo "${ADMIN_USER}"
fi

if [[ -f /root/.ssh/authorized_keys ]]; then
	mkdir -p "/home/${ADMIN_USER}/.ssh"
	cp /root/.ssh/authorized_keys "/home/${ADMIN_USER}/.ssh/authorized_keys"
	chown -R "${ADMIN_USER}:${ADMIN_USER}" "/home/${ADMIN_USER}/.ssh"
	chmod 700 "/home/${ADMIN_USER}/.ssh"
	chmod 600 "/home/${ADMIN_USER}/.ssh/authorized_keys"
fi

echo "[bootstrap] installation Docker + Docker Compose"
if ! command -v docker &>/dev/null; then
	install -m 0755 -d /etc/apt/keyrings
	curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
	chmod a+r /etc/apt/keyrings/docker.asc
	# shellcheck disable=SC1091
	. /etc/os-release
	echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${VERSION_CODENAME} stable" \
		> /etc/apt/sources.list.d/docker.list
	apt-get update -y
	apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi
usermod -aG docker "${ADMIN_USER}"

echo "[bootstrap] firewall (UFW)"
ufw allow OpenSSH
ufw allow 80/tcp
ufw allow 443/tcp
ufw --force enable

echo "[bootstrap] fail2ban (protection SSH)"
cat > /etc/fail2ban/jail.local <<'EOF'
[sshd]
enabled = true
EOF
systemctl enable --now fail2ban
systemctl restart fail2ban

echo "[bootstrap] terminé."
echo "[bootstrap] se reconnecter en tant que '${ADMIN_USER}' pour utiliser docker sans sudo (groupe appliqué à la prochaine session)."
