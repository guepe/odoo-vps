# Installation sur un nouveau serveur (ancienne installation)

🇫🇷 Français · [🇬🇧 English](INSTALL.md)

Ce guide décrit l'installation Odoo historique. Pour le socle local de la
future plateforme sous `/srv/docker` et les conditions de migration sans
mise à niveau, voir [platform/README.fr.md](../platform/README.fr.md). Aucun déplacement
n'est lancé par cette première étape ; ne pas appliquer ce guide à la cible
comme s'il s'agissait d'une installation neuve.

Guide pas à pas pour installer la plateforme sur une machine neuve, dans deux
cas :

- **Production** : VPS public (Hetzner ou autre) avec un nom de domaine et HTTPS.
- **Test à la maison** : machine du réseau local, accessible par son IP, sans DNS.

Les deux cas suivent les mêmes étapes. Seules l'étape 4 (Caddy) et l'étape 7
(CI/CD) diffèrent. Le fonctionnement détaillé de chaque script est décrit dans
[SCRIPTS.fr.md](SCRIPTS.fr.md), le contexte et les choix techniques dans le
[README](README.fr.md).

## Prérequis

- Une machine **Ubuntu 24.04** neuve, en **VM** (KVM, VPS…). **Pas de
  conteneur LXC** : Docker n'y démarre pas sans bricolage (voir
  [Dépannage](#docker--permission-denied-sur-ip_unprivileged_port_start-lxc)).
- Un accès SSH par clé, soit en `root` (cas d'un VPS neuf), soit avec un
  utilisateur sudo.
- **Production uniquement** : un enregistrement DNS `A` (et `AAAA` si IPv6) du
  domaine vers l'IP du serveur, **avant** le premier déploiement. Sans lui,
  Caddy ne peut pas obtenir de certificat Let's Encrypt.

## 1. Provisionner le serveur

Le script installe les mises à jour, l'utilisateur d'administration (sudo +
groupe docker), Docker + Compose, le firewall UFW (SSH, 80, 443) et Fail2ban. À
lancer une seule fois. Il est idempotent.

**Cas A : accès `root` par clé (VPS neuf)**, depuis ta machine locale :

```bash
ssh root@<ip> 'bash -s' -- odoo < legacy/scripts/bootstrap.sh
```

**Cas B : utilisateur sudo avec mot de passe (machine maison)**. Le script ne
peut pas être envoyé par `stdin`, parce que `sudo` a besoin d'un terminal pour
demander le mot de passe. Il faut le copier puis le lancer avec `ssh -t` :

```bash
scp legacy/scripts/bootstrap.sh <user>@<ip>:/tmp/bootstrap.sh
ssh -t <user>@<ip> 'sudo bash /tmp/bootstrap.sh odoo'
```

> ⚠️ Si `/root/.ssh/authorized_keys` existe sur la machine, le script **écrase**
> `~odoo/.ssh/authorized_keys` avec son contenu. Si l'utilisateur `odoo` existait
> déjà avec ses propres clés, vérifie d'abord :
> `sudo ls -l /root/.ssh/authorized_keys`.

Reconnecte-toi ensuite en tant que `odoo` (`ssh odoo@<ip>`). Le groupe `docker`
n'est appliqué qu'à la nouvelle session.

## 2. Créer les deploy keys GitHub

Les trois dépôts sont privés. Le serveur y accède en lecture seule avec une
clé par dépôt (GitHub interdit d'utiliser la même deploy key sur deux dépôts),
générée sur le serveur. La clé privée ne quitte jamais le serveur.

```bash
ssh-keygen -t ed25519 -f ~/.ssh/odoo-vps -N "" -C "odoo-vps deploy key"
ssh-keygen -t ed25519 -f ~/.ssh/comics-collections -N "" -C "comics-collections deploy key"
ssh-keygen -t ed25519 -f ~/.ssh/comics-collections-pro -N "" -C "comics-collections-pro deploy key"

cat >> ~/.ssh/config <<'EOF'
Host github.com-odoo-vps
  HostName github.com
  IdentityFile ~/.ssh/odoo-vps
  IdentitiesOnly yes

Host github.com-comics-collections
  HostName github.com
  IdentityFile ~/.ssh/comics-collections
  IdentitiesOnly yes

Host github.com-comics-collections-pro
  HostName github.com
  IdentityFile ~/.ssh/comics-collections-pro
  IdentitiesOnly yes
EOF

cat ~/.ssh/odoo-vps.pub
cat ~/.ssh/comics-collections.pub
cat ~/.ssh/comics-collections-pro.pub
```

Ajoute chaque clé publique dans GitHub, dans **Settings → Deploy keys → Add
deploy key**, sans cocher *Allow write access* :

- `odoo-vps.pub` dans `guepe/odoo-vps`
- `comics-collections.pub` dans `guepe/Comics-collections`
- `comics-collections-pro.pub` dans `guepe/Comics-collections-pro`

## 3. Cloner les dépôts

```bash
git clone git@github.com-odoo-vps:guepe/odoo-vps.git ~/apps/odoo-vps
cd ~/apps/odoo-vps
git clone -b 19.0 git@github.com-comics-collections:guepe/Comics-collections.git addons/comics-collections
git clone -b 19.0 git@github.com-comics-collections-pro:guepe/Comics-collections-pro.git addons/comics-collections-pro
```

Clone les addons **avant** le premier déploiement. Chaque dossier de
`addons/` est pris en compte automatiquement (`addons_path =
/mnt/extra-addons/*`). Un dépôt manquant ne bloque pas le démarrage d'Odoo,
mais ses modules restent introuvables.

## 4. Configurer Caddy

**Production** : mets ton domaine dans [caddy/Caddyfile](../caddy/Caddyfile)
(`odoo.example.com` actuellement). Caddy obtient et renouvelle le certificat
tout seul, et redirige `http://` vers `https://`.

```
mon-domaine.example {
	reverse_proxy odoo:8069
}
```

**Test à la maison (IP seule)** : sers Odoo en HTTP simple sur le port 80.

```
:80 {
	reverse_proxy odoo:8069
}
```

Pour avoir du HTTPS avec un certificat auto-signé (avertissement du navigateur
à accepter une fois), utilise plutôt :

```
192.168.0.213 {
	tls internal
	reverse_proxy odoo:8069
}
```

> ⚠️ `caddy/Caddyfile` est versionné et c'est celui de la prod. **Ne commite
> jamais une version de test** : le déploiement automatique l'enverrait sur le
> VPS et `odoo.example.com` perdrait son HTTPS. Sur la machine de test,
> garde la modification en local. Pour mettre à jour le dépôt :
> `git stash && git pull && git stash pop`.

## 5. Déployer

```bash
legacy/scripts/deploy.sh
```

Le script :

1. génère `.env` et `config/odoo.conf` avec des secrets aléatoires (s'ils
   n'existent pas) ;
2. prépare `filestore/` ;
3. construit l'image Odoo et démarre la stack ;
4. au tout premier lancement, crée la base `odoo` et affiche un **mot de passe
   admin temporaire**.

Note ce mot de passe, connecte-toi avec le login `admin`, puis change-le tout
de suite dans **Réglages → Mon profil → Changer le mot de passe**.

Odoo est accessible :

- en production : `https://<domaine>`
- en test : `http://<ip>` (ou `https://<ip>` avec `tls internal`)

`deploy.sh` est idempotent. Si une étape échoue, corrige la cause et relance-le :
il garde les secrets déjà générés et ne réinitialise pas une base existante.

## 6. Installer les modules Comics-collections

```bash
docker compose run --rm odoo odoo -d odoo -i comics_collections,comic_datasource,comic_shop --stop-after-init
docker compose restart odoo
```

`comic_shop` vient du dépôt pro (`Comics-collections-pro`). Pour les modules
IA, installe aussi `comic_ai` (`-i comic_ai`). `comic_ai_shop` s'installe
alors tout seul, puisque `comic_shop` et `comic_ai` sont présents.

Utilise bien `docker compose run --rm`, pas `exec` (voir le README, section
*Comics-collections*).

## 7. Post-installation (production)

Les étapes suivantes ne servent à rien sur une machine de test.

### Monitoring

1. Renseigne `TELEGRAM_BOT_TOKEN` et `TELEGRAM_CHAT_ID` dans `.env` (où les
   obtenir : [README, Obtenir le bot Telegram et le chat ID](README.fr.md#obtenir-le-bot-telegram-et-le-chat-id)),
   ainsi que `MONITOR_PUBLIC_URL` (ex.
   `https://odoo.example.com`) pour contrôler le site via Caddy et HTTPS.
2. Ajoute la tâche cron avec `crontab -e` :

```
*/5 * * * * /home/odoo/apps/odoo-vps/legacy/scripts/monitor.sh >> /home/odoo/.odoo-vps-monitor.log 2>&1
```

### Déploiement automatique (GitHub Actions)

Pour chaque dépôt, génère une clé SSH dédiée à l'Action. Fais-le **sur ta
machine locale**, pas sur le serveur : la clé privée ira dans les secrets
GitHub.

```bash
ssh-keygen -t ed25519 -f ./gha-odoo-vps -N "" -C "gha odoo-vps"
ssh-keygen -t ed25519 -f ./gha-comics -N "" -C "gha comics-collections"
ssh-keygen -t ed25519 -f ./gha-comics-pro -N "" -C "gha comics-collections-pro"
```

Sur le serveur, ajoute les clés publiques dans `~/.ssh/authorized_keys`.
Chacune est restreinte par `command=` à une seule commande :

```
command="cd ~/apps/odoo-vps && git pull && legacy/scripts/deploy.sh",no-pty,no-port-forwarding,no-X11-forwarding,no-agent-forwarding ssh-ed25519 AAAA... gha odoo-vps
command="cd ~/apps/odoo-vps/addons/comics-collections && git pull && cd ~/apps/odoo-vps && legacy/scripts/update-modules.sh",no-pty,no-port-forwarding,no-X11-forwarding,no-agent-forwarding ssh-ed25519 AAAA... gha comics-collections
command="cd ~/apps/odoo-vps/addons/comics-collections-pro && git pull && cd ~/apps/odoo-vps && legacy/scripts/update-modules.sh",no-pty,no-port-forwarding,no-X11-forwarding,no-agent-forwarding ssh-ed25519 AAAA... gha comics-collections-pro
```

Le dépôt `Comics-collections-pro` n'a pas encore de workflow `deploy.yml`.
Pour l'activer, copie celui de `Comics-collections` (déclenché sur la branche
`19.0`), puis renseigne ses secrets.

Dans chaque dépôt GitHub (**Settings → Secrets and variables → Actions**),
renseigne `VPS_HOST` (IP ou domaine), `VPS_USER` (`odoo`) et `VPS_SSH_KEY`
(contenu de la clé **privée** correspondante). Supprime ensuite les fichiers
de clés locaux.

Pour tester : `gh workflow run deploy.yml` dans chaque dépôt.

### Monitoring externe

Ajoute un monitor HTTP(S) sur le domaine dans
[UptimeRobot](https://uptimerobot.com) ou équivalent. Il détecte une panne
complète du serveur, ce que `monitor.sh` ne peut pas voir.

## Migrer les données d'un ancien serveur

Les étapes 1 à 5 créent une instance **vide**. Pour reprendre les données d'un
serveur existant, remplace l'étape 5 par la procédure ci-dessous.

**Sur l'ancien serveur** :

```bash
cd ~/apps/odoo-vps
legacy/scripts/backup.sh          # crée backups/<horodatage>/db.sql.gz + filestore.tar.gz
```

Si l'ancien serveur est perdu mais que la copie S3 était active, récupère la
sauvegarde depuis S3 sur le nouveau serveur à la place : remets l'ancien
`.env` (il contient `RESTIC_PASSWORD` et les accès S3), puis lance
`legacy/scripts/fetch-s3-backup.sh`. Il crée `backups/<horodatage>-s3/` au même
format, et la suite de la procédure est identique.

Copie sur le nouveau serveur, dans `~/apps/odoo-vps/` :

- le dossier `backups/<horodatage>/` ;
- les fichiers `.env` et `config/odoo.conf`.

Reprends l'ancien `.env` : `pg_dumpall` restaure aussi le mot de passe du rôle
PostgreSQL `odoo`. Avec un nouveau `.env`, Odoo ne pourrait plus se connecter
à la base.

**Sur le nouveau serveur**, avant tout `deploy.sh` :

```bash
cd ~/apps/odoo-vps
B=backups/<horodatage>

# filestore
mkdir -p filestore
tar -xzf "$B/filestore.tar.gz" -C filestore
sudo chown -R 100:101 filestore

# base de données (Postgres seul)
docker compose up -d --wait postgres
gunzip -c "$B/db.sql.gz" | docker compose exec -T postgres psql -U odoo -d postgres

# reste de la stack : deploy.sh voit que la base existe et ne la réinitialise pas
legacy/scripts/deploy.sh
```

Pendant la restauration, une erreur `role "odoo" already exists` peut
apparaître. Elle est normale et sans conséquence.

Termine par les étapes 6 et 7. Pour l'étape 6, une mise à jour suffit à la
place de `-i`, puisque les modules sont déjà installés dans la base restaurée :
`legacy/scripts/update-modules.sh`.

## Dépannage

### `sudo: a terminal is required to read the password`

Ce message apparaît quand `bootstrap.sh` est envoyé par `stdin` à un
utilisateur qui doit taper son mot de passe sudo. Utilise le cas B de
l'étape 1 (`scp` puis `ssh -t`).

### Docker : `permission denied` sur `ip_unprivileged_port_start` (LXC)

```
OCI runtime create failed: ... open sysctl net.ipv4.ip_unprivileged_port_start file: reopen fd 8: permission denied
```

La machine est un **conteneur LXC** (vérifie : `systemd-detect-virt` répond
`lxc`). Depuis la mise à jour de sécurité de `runc`/`containerd.io` (fin 2025),
Docker ne démarre plus de conteneurs dans un LXC confiné par AppArmor.

Solutions, de la plus propre à la plus rapide :

1. **Utiliser une VM** au lieu d'un LXC (recommandé). C'est aussi plus fidèle
   à la prod.
2. **Assouplir AppArmor pour ce CT**, sur l'hôte Proxmox, dans
   `/etc/pve/lxc/<ID>.conf`, puis `pct reboot <ID>` :

   ```
   features: keyctl=1,nesting=1
   lxc.apparmor.profile: unconfined
   lxc.mount.entry: /dev/null sys/module/apparmor/parameters/enabled none bind 0 0
   ```

   Le conteneur est alors moins isolé de l'hôte.
3. **Revenir à l'ancienne version de containerd**, dans le LXC. Cette solution
   bloque une mise à jour de sécurité : réserve-la à un dépannage temporaire.

   ```bash
   apt-cache madison containerd.io
   sudo apt install containerd.io=1.7.28-1~ubuntu.24.04~noble
   sudo apt-mark hold containerd.io
   sudo systemctl restart docker
   ```

Relance ensuite `legacy/scripts/deploy.sh`.

### Erreur HTTP 500 juste après l'installation

`filestore/` a été créé par Docker en `root:root`, généralement parce que
`docker compose up` a été lancé avant `deploy.sh`. Corrige les droits :

```bash
sudo chown -R 100:101 filestore
docker compose restart odoo
```

### Caddy n'obtient pas de certificat (production)

- Vérifie que le DNS pointe bien vers le serveur : `dig +short <domaine>`.
- Vérifie que les ports 80 et 443 sont ouverts, y compris dans un éventuel
  firewall chez l'hébergeur.
- Consulte les logs : `docker compose logs caddy`.
