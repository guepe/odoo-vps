# Installation on a new server (legacy installation)

🇫🇷 [Français](INSTALL.md) · 🇬🇧 English

This guide describes the historical Odoo installation. For the local base of the
future platform under `/srv/docker` and the migration conditions without upgrade,
see [platform/README.en.md](../platform/README.en.md). No move is launched by this
first step; do not apply this guide to the target as if it were a fresh
installation.

Step-by-step guide to install the platform on a new machine, in two cases:

- **Production**: public VPS (Hetzner or other) with a domain name and HTTPS.
- **Home test**: machine on the local network, reachable by its IP, without DNS.

Both cases follow the same steps. Only step 4 (Caddy) and step 7 (CI/CD) differ.
The detailed operation of each script is described in
[SCRIPTS.en.md](SCRIPTS.en.md), and the context and technical choices in the
[README](README.en.md).

## Prerequisites

- A fresh **Ubuntu 24.04** machine, as a **VM** (KVM, VPS…). **No LXC container**:
  Docker does not start there without tinkering (see
  [Troubleshooting](#docker-permission-denied-on-ip_unprivileged_port_start-lxc)).
- SSH access with a key, either as `root` (fresh VPS case), or with a sudo user.
- **Production only**: a DNS `A` record (and `AAAA` if IPv6) for the domain pointing
  to the server's IP, **before** the first deployment. Without it, Caddy cannot
  obtain a Let's Encrypt certificate.

## 1. Provision the server

The script installs updates, the administration user (sudo + docker group),
Docker + Compose, the UFW firewall (SSH, 80, 443) and Fail2ban. Run it only once.
It is idempotent.

**Case A: `root` access with a key (fresh VPS)**, from your local machine:

```bash
ssh root@<ip> 'bash -s' -- odoo < legacy/scripts/bootstrap.sh
```

**Case B: sudo user with a password (home machine)**. The script cannot be sent
via `stdin`, because `sudo` needs a terminal to ask for the password. Copy it
first, then run it with `ssh -t`:

```bash
scp legacy/scripts/bootstrap.sh <user>@<ip>:/tmp/bootstrap.sh
ssh -t <user>@<ip> 'sudo bash /tmp/bootstrap.sh odoo'
```

> ⚠️ If `/root/.ssh/authorized_keys` exists on the machine, the script **overwrites**
> `~odoo/.ssh/authorized_keys` with its content. If the `odoo` user already existed
> with its own keys, check first: `sudo ls -l /root/.ssh/authorized_keys`.

Then reconnect as `odoo` (`ssh odoo@<ip>`). The `docker` group only applies to the
new session.

## 2. Create the GitHub deploy keys

The three repositories are private. The server reads them with a read-only key per
repository (GitHub does not allow the same deploy key on two repositories),
generated on the server. The private key never leaves the server.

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

Add each public key to GitHub, under **Settings → Deploy keys → Add deploy key**,
without checking *Allow write access*:

- `odoo-vps.pub` in `guepe/odoo-vps`
- `comics-collections.pub` in `guepe/Comics-collections`
- `comics-collections-pro.pub` in `guepe/Comics-collections-pro`

## 3. Clone the repositories

```bash
git clone git@github.com-odoo-vps:guepe/odoo-vps.git ~/apps/odoo-vps
cd ~/apps/odoo-vps
git clone -b 19.0 git@github.com-comics-collections:guepe/Comics-collections.git addons/comics-collections
git clone -b 19.0 git@github.com-comics-collections-pro:guepe/Comics-collections-pro.git addons/comics-collections-pro
```

Clone the addons **before** the first deployment. Each folder in `addons/` is taken
into account automatically (`addons_path = /mnt/extra-addons/*`). A missing
repository does not block Odoo's startup, but its modules will not be found.

## 4. Configure Caddy

**Production**: put your domain in [caddy/Caddyfile](../caddy/Caddyfile)
(`comics.belspace.net` currently). Caddy obtains and renews the certificate on its
own, and redirects `http://` to `https://`.

```
mon-domaine.example {
	reverse_proxy odoo:8069
}
```

**Home test (IP only)**: serve Odoo over plain HTTP on port 80.

```
:80 {
	reverse_proxy odoo:8069
}
```

To have HTTPS with a self-signed certificate (browser warning to accept once), use
instead:

```
192.168.0.213 {
	tls internal
	reverse_proxy odoo:8069
}
```

> ⚠️ `caddy/Caddyfile` is versioned and is the production one. **Never commit a
> test version**: the automatic deployment would send it to the VPS and
> `comics.belspace.net` would lose its HTTPS. On the test machine, keep the change
> local. To update the repository: `git stash && git pull && git stash pop`.

## 5. Deploy

```bash
legacy/scripts/deploy.sh
```

The script:

1. generates `.env` and `config/odoo.conf` with random secrets (if they do not
   exist);
2. prepares `filestore/`;
3. builds the Odoo image and starts the stack;
4. on the very first launch, creates the `odoo` database and displays a
   **temporary admin password**.

Note this password, log in with the login `admin`, then change it right away in
**Réglages → Mon profil → Changer le mot de passe** (Settings → My Profile → Change Password).

Odoo is accessible:

- in production: `https://<domaine>`
- in test: `http://<ip>` (or `https://<ip>` with `tls internal`)

`deploy.sh` is idempotent. If a step fails, fix the cause and re-run it: it keeps
the secrets already generated and does not reset an existing database.

## 6. Install the Comics-collections modules

```bash
docker compose run --rm odoo odoo -d odoo -i comics_collections,comic_datasource,comic_shop --stop-after-init
docker compose restart odoo
```

`comic_shop` comes from the pro repository (`Comics-collections-pro`). For the AI
modules, also install `comic_ai` (`-i comic_ai`). `comic_ai_shop` then installs
itself automatically, since `comic_shop` and `comic_ai` are present.

Use `docker compose run --rm`, not `exec` (see the README, section
*Comics-collections*).

## 7. Post-installation (production)

The following steps are useless on a test machine.

### Monitoring

1. Set `TELEGRAM_BOT_TOKEN` and `TELEGRAM_CHAT_ID` in `.env` (where to get them:
   [README, Getting the Telegram bot and chat ID](README.en.md#getting-the-telegram-bot-and-chat-id)),
   as well as `MONITOR_PUBLIC_URL` (e.g. `https://comics.belspace.net`) to check the
   site through Caddy and HTTPS.
2. Add the cron job with `crontab -e`:

```
*/5 * * * * /home/odoo/apps/odoo-vps/legacy/scripts/monitor.sh >> /home/odoo/.odoo-vps-monitor.log 2>&1
```

### Automatic deployment (GitHub Actions)

For each repository, generate a dedicated SSH key for the Action. Do this **on your
local machine**, not on the server: the private key will go into the GitHub secrets.

```bash
ssh-keygen -t ed25519 -f ./gha-odoo-vps -N "" -C "gha odoo-vps"
ssh-keygen -t ed25519 -f ./gha-comics -N "" -C "gha comics-collections"
ssh-keygen -t ed25519 -f ./gha-comics-pro -N "" -C "gha comics-collections-pro"
```

On the server, add the public keys to `~/.ssh/authorized_keys`. Each one is
restricted by `command=` to a single command:

```
command="cd ~/apps/odoo-vps && git pull && legacy/scripts/deploy.sh",no-pty,no-port-forwarding,no-X11-forwarding,no-agent-forwarding ssh-ed25519 AAAA... gha odoo-vps
command="cd ~/apps/odoo-vps/addons/comics-collections && git pull && cd ~/apps/odoo-vps && legacy/scripts/update-modules.sh",no-pty,no-port-forwarding,no-X11-forwarding,no-agent-forwarding ssh-ed25519 AAAA... gha comics-collections
command="cd ~/apps/odoo-vps/addons/comics-collections-pro && git pull && cd ~/apps/odoo-vps && legacy/scripts/update-modules.sh",no-pty,no-port-forwarding,no-X11-forwarding,no-agent-forwarding ssh-ed25519 AAAA... gha comics-collections-pro
```

The `Comics-collections-pro` repository does not have a `deploy.yml` workflow yet.
To enable it, copy the one from `Comics-collections` (triggered on branch `19.0`),
then set its secrets.

In each GitHub repository (**Settings → Secrets and variables → Actions**), set
`VPS_HOST` (IP or domain), `VPS_USER` (`odoo`) and `VPS_SSH_KEY` (content of the
corresponding **private** key). Then delete the local key files.

To test: `gh workflow run deploy.yml` in each repository.

### External monitoring

Add an HTTP(S) monitor on the domain in [UptimeRobot](https://uptimerobot.com) or
equivalent. It detects a complete outage of the server, which `monitor.sh` cannot
see.

## Migrating data from an old server

Steps 1 to 5 create an **empty** instance. To take over the data of an existing
server, replace step 5 with the procedure below.

**On the old server**:

```bash
cd ~/apps/odoo-vps
legacy/scripts/backup.sh          # creates backups/<horodatage>/db.sql.gz + filestore.tar.gz
```

If the old server is lost but the S3 copy was active, retrieve the backup from S3
on the new server instead: put back the old `.env` (it contains `RESTIC_PASSWORD`
and the S3 access), then run `legacy/scripts/fetch-s3-backup.sh`. It creates
`backups/<horodatage>-s3/` in the same format, and the rest of the procedure is
identical.

Copy to the new server, in `~/apps/odoo-vps/`:

- the `backups/<horodatage>/` folder;
- the `.env` and `config/odoo.conf` files.

Reuse the old `.env`: `pg_dumpall` also restores the password of the PostgreSQL
role `odoo`. With a new `.env`, Odoo could no longer connect to the database.

**On the new server**, before any `deploy.sh`:

```bash
cd ~/apps/odoo-vps
B=backups/<horodatage>

# filestore
mkdir -p filestore
tar -xzf "$B/filestore.tar.gz" -C filestore
sudo chown -R 100:101 filestore

# database (Postgres only)
docker compose up -d --wait postgres
gunzip -c "$B/db.sql.gz" | docker compose exec -T postgres psql -U odoo -d postgres

# rest of the stack: deploy.sh sees that the database exists and does not reset it
legacy/scripts/deploy.sh
```

During the restore, an error `role "odoo" already exists` may appear. It is normal
and harmless.

Finish with steps 6 and 7. For step 6, an update is enough instead of `-i`, since
the modules are already installed in the restored database:
`legacy/scripts/update-modules.sh`.

## Troubleshooting

### `sudo: a terminal is required to read the password`

This message appears when `bootstrap.sh` is sent via `stdin` to a user who must type
their sudo password. Use case B of step 1 (`scp` then `ssh -t`).

### Docker: `permission denied` on `ip_unprivileged_port_start` (LXC)

```
OCI runtime create failed: ... open sysctl net.ipv4.ip_unprivileged_port_start file: reopen fd 8: permission denied
```

The machine is an **LXC container** (check: `systemd-detect-virt` answers `lxc`).
Since the security update of `runc`/`containerd.io` (end of 2025), Docker no longer
starts containers in an LXC confined by AppArmor.

Solutions, from cleanest to quickest:

1. **Use a VM** instead of an LXC (recommended). It is also closer to production.
2. **Relax AppArmor for this CT**, on the Proxmox host, in
   `/etc/pve/lxc/<ID>.conf`, then `pct reboot <ID>`:

   ```
   features: keyctl=1,nesting=1
   lxc.apparmor.profile: unconfined
   lxc.mount.entry: /dev/null sys/module/apparmor/parameters/enabled none bind 0 0
   ```

   The container is then less isolated from the host.
3. **Go back to the older containerd version**, inside the LXC. This solution blocks
   a security update: reserve it for temporary troubleshooting.

   ```bash
   apt-cache madison containerd.io
   sudo apt install containerd.io=1.7.28-1~ubuntu.24.04~noble
   sudo apt-mark hold containerd.io
   sudo systemctl restart docker
   ```

Then re-run `legacy/scripts/deploy.sh`.

### HTTP 500 error right after installation

`filestore/` was created by Docker as `root:root`, usually because `docker compose
up` was run before `deploy.sh`. Fix the permissions:

```bash
sudo chown -R 100:101 filestore
docker compose restart odoo
```

### Caddy does not get a certificate (production)

- Check that the DNS points to the server: `dig +short <domaine>`.
- Check that ports 80 and 443 are open, including in any firewall at the hosting
  provider.
- Check the logs: `docker compose logs caddy`.
