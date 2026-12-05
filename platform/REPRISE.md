# Recovery on a blank server

[🇫🇷 Français](REPRISE.fr.md) · 🇬🇧 English

Procedure to bring the platform back on a new server from an S3 backup set,
without Komodo and without access to the original server. It describes what was
**actually run** on 2026-12-01 on an Ubuntu 24.04 VM (x86_64, Docker 29.10.1,
Compose 5.8.1), then what remains to be done.

## What is covered, and what is not

| Step | Status |
|---|---|
| Fetch a set from S3 and check its checksums | tested |
| Plan the restore (read-only) | tested |
| Restore the base (secrets, `.env`, Caddy) and CouchDB | tested |
| Load images (pull by digest, reload from S3) | tested |
| Prove the set is restorable (Odoo, WordPress, CouchDB) | tested, throwaway environment |
| Actually restore Odoo into the root | tested (`apply --only odoo`: 92 modules and 786 attachments checked, then moved into place) |
| Actually restore WordPress into the root | tested (`apply --only wordpress:<site>`: 40 tables and `siteurl` checked, then moved into place; a real MariaDB reopens the placed folder) |
| Start the services (MariaDB, WordPress, Odoo, CouchDB) | tested (`start`: healthy containers, Odoo `/web/health` at 200) |
| Check that the services answer (`verify`) | tested (containers healthy, Odoo, WordPress and CouchDB answer, through the Docker network) |
| Start Caddy as a local trial (`--local-tls`) | tested (`start --only caddy --local-tls`: Caddy runs, `local_certs` accepted, no ACME request) |
| Check each Caddy address (`verify --only caddy`) | tested (`:80` → Odoo `/web/login` and `http://<site>` → WordPress `wp-login.php`, 200; certificate not checked, DNS bypassed) |
| Stop what was started (`stop`) | tested (Caddy, CouchDB, Odoo, WordPress then MariaDB stopped in order, data kept; a second `stop` reports "already stopped") |
| Real certificates, DNS cutover | **not done** |

At this point the procedure restores a set, starts the services and tries Caddy
with an internal certificate authority: the services run and answer, but nothing
has been exposed to the public.

**This is not a guarantee of complete recovery.** Each step above was run on one
set, one VM and one site, one at a time. A complete recovery from a blank server to
a public service, timed end to end, has not been done; nor has a real certificate
issuance, a DNS cutover, or a check that Obsidian notes synchronise. Rehearse your
own recovery on a throwaway server before relying on it.

## Keep outside the server

A disaster takes the server and everything on it. Keep elsewhere (password
manager, vault):

- access to the Git repository (the upstream is public and can be cloned without a
  key; keep a read-only SSH **deploy key** if your copy is private);
- the three backup secrets: `restic_repository` (`s3:https://<endpoint>/<bucket>/<folder>`),
  `restic_password` (the restic encryption key) and `aws_credentials` (AWS format,
  `[default]`, `aws_access_key_id`, `aws_secret_access_key`). **A read-only S3 key
  is enough** for everything below;
- the restic image reference: `restic/restic:0.18.1` (see also [STAGING.md](STAGING.md)).
  Without it nothing can be fetched: a new server's `.env` is empty;
- the **UID and GID** of the user who runs the platform (here 1000:1000).

## Precautions

- **Never run `platform-backup.sh` or enable cron on a test server** that shares
  the S3 repository: the restic host name is fixed to `odoo-vps` and pruning
  (`forget --host odoo-vps`) would delete real backups. A read-only key prevents it.
- The restored set contains the **production domains and certificates** (Caddy)
  and the **Telegram credentials** (`secrets/monitor/`). On a test server, do not
  start Caddy (real ACME requests) or `platform-monitor.sh` (real alerts).
- Do not run the scripts as root: `platform-restore.sh apply` refuses it.

## Steps

### 1. The server and the operating user

Ubuntu 24.04, Docker Engine with the Compose plugin, git. Create the operating
user in the `docker` group, **with the same UID and GID as on the original
server**:

```bash
adduser --disabled-password --gecos "" odoo
usermod -aG docker odoo
```

`apply` restores the original file owners. If the operating user has the wrong
UID, it cannot read `secrets/` (mode 700) and `check-platform.sh` used to report
`fichier absent ou vide` although the file exists (it now reports
`fichier illisible (accès refusé à …)`).

If UID 1000 is already taken (user created when the VM was installed),
renumber it first, then align `odoo`. These commands fail while that user has an
open session (`user … is currently used by process`): run them from the VM
console, or from a service (`systemd-run`) that first closes its sessions
(`loginctl terminate-user`).

```bash
usermod -u 1900 <other-user> && groupmod -g 1900 <other-user>
usermod -u 1000 odoo && groupmod -g 1000 odoo
id odoo        # uid=1000(odoo) gid=1000(odoo) groups=…,988(docker)
install -d -o odoo -g odoo /srv/docker
```

Do this **before** anything else. The rest is done as `odoo`.

### 2. The repository

Add the (read-only) deploy key to the GitHub repository, then, as `odoo`:

```bash
mkdir -p ~/.ssh && chmod 700 ~/.ssh
ssh-keygen -t ed25519 -f ~/.ssh/odoo-vps-deploy -N "" -C "odoo-vps-recovery"
cat ~/.ssh/odoo-vps-deploy.pub        # add under Settings > Deploy keys, no write access
cat >> ~/.ssh/config <<'EOF'
Host github.com-odoo-vps
  HostName github.com
  User git
  IdentityFile ~/.ssh/odoo-vps-deploy
  IdentitiesOnly yes
  StrictHostKeyChecking accept-new
EOF
chmod 600 ~/.ssh/config
ssh -T git@github.com-odoo-vps         # "Hi … You've successfully authenticated"
git clone git@github.com-odoo-vps:guepe/odoo-vps.git /srv/docker/odoo-vps
cd /srv/docker/odoo-vps
```

If the key already lives in a vault, copy it instead of running `ssh-keygen`.

### 3. The root

```bash
scripts/prepare-platform.sh /srv/docker
```

**Do not run `check-platform.sh` here**: it fails (`secrets/odoo/postgres_password`),
which is expected, no secret exists yet. It only becomes useful after the base is
restored (step 8).

### 4. Backup secrets and the restic image

Create the three files in `/srv/docker/secrets/backup/` (mode 600), without
passing them through a shared terminal:

```bash
umask 077
nano /srv/docker/secrets/backup/restic_repository
nano /srv/docker/secrets/backup/restic_password
nano /srv/docker/secrets/backup/aws_credentials
```

Then the restic image, pinned by digest in the `.env`:

```bash
scripts/platform-image.sh /srv/docker RESTIC_IMAGE restic/restic:0.18.1
```

### 5. List and fetch a set

```bash
scripts/platform-fetch.sh /srv/docker list
scripts/platform-fetch.sh /srv/docker <set-id>
```

`list` prints the restic snapshots. The identifier to use is in the `Tags`
column, as `set:<set-id>` (for example `set:20261201T023001Z`), **not** the
snapshot ID. `list` creates the Docker network `odoo-vps-backup_default` and an
ephemeral restic container. The second command writes the set to
`/srv/docker/backups/s3-<set-id>/` (357 MB in our case) and checks its checksums.

### 6. The plan

```bash
scripts/platform-restore.sh /srv/docker plan s3-<set-id>
```

The plan is read-only. It checks checksums, completeness, the state of each
component, images and disk space. `odoo` and `wordpress:<site>` can now be applied (step 8).

Observed limits of the plan:

- Until the fix shipped with this procedure, it only checked the **common**
  WordPress image: a site with its own image in its `site.env` looked ready, and
  the step 9 test then failed with `No such image`. The plan now checks each
  site's image (`image WORDPRESS_IMAGE (site <site>)`); with an older script,
  read it by hand:
  ```bash
  grep -r "^WORDPRESS_IMAGE=" /srv/docker/backups/s3-<set-id>/wordpress/
  ```
- The announced disk space (twice the set) does not include images: five images
  (MariaDB, WordPress, WP-CLI, Odoo, PostgreSQL) took about 5.4 GB, against 714 MB
  announced. The plan now says so (`N image(s) à télécharger ou charger : taille
  non comptée`) without giving a figure: allow for it on top.
- Until the next fix, the "to apply" command it printed reused the set
  identifier, not the `s3-<set-id>` folder name created in step 5, and left out
  `--pull-images` (deduced from the code, checked by tests, not on the VM). It
  now reuses the argument given to the plan and adds `--pull-images` when needed;
  with an older script, use the one in step 8.
- It can answer READY (PRÊT) with Docker unreachable (a mere warning).

### 7. Images

The plan lists, per variable, what is missing. Two cases:

```bash
# image with a digest: pull
docker pull <image>@sha256:<digest>
# image without digest (local ID, Odoo and PostgreSQL): reload from S3
scripts/platform-fetch.sh /srv/docker load-image sha256:<ID>
```

Do the same for each site's own image found in step 6. Reloading from S3 works
with the read-only key. Re-run the plan: no image should be missing any more.

### 8. Restore the base, CouchDB, Odoo and WordPress

```bash
scripts/platform-restore.sh /srv/docker apply s3-<set-id> \
  --only socle,couchdb,odoo,wordpress:<site> --confirm=<set-id> [--pull-images]
```

The argument is the **folder name** (`s3-<set-id>`), the confirmation is the
set **identifier**. `--pull-images` is needed if the Caddy image is missing:
`apply` uses it to extract the archives. `apply` restores files: it neither
starts nor stops any service (for Odoo, a throwaway PostgreSQL with no network
imports the databases and then disappears), refuses a non-blank component, and
keeps what exists (`.env.avant-restauration`, `Caddyfile.avant-restauration`). For
Odoo, the databases are checked (installed modules, attachments present) before
being placed: on failure `odoo/` stays blank and it can be run again. For WordPress, the platform's MariaDB is shared by all sites and the backup does not contain its data folder: `apply` builds a new one, throwaway and without network, in which it restores **all the selected sites in a single run** (database, original user and grants, import with the site's own rights only, check of the tables and `siteurl`), then places `mariadb/data`, each site's `html` and its `site.env`. An already initialised MariaDB is refused (pointing to `scripts/wordpress.sh import`): so list every wanted site in the same command. Afterwards:

```bash
ls -ln /srv/docker /srv/docker/secrets    # everything 1000 1000
cat /srv/docker/backups/restore-runs.log  # each component: result=ok
scripts/check-platform.sh /srv/docker     # valid configuration
```

### 9. Prove the set is restorable

```bash
nohup scripts/platform-restore-test.sh /srv/docker /srv/docker/backups/s3-<set-id> \
  > ~/restore-test.out 2>&1 &
sleep 2; tail -f ~/restore-test.out
```

Throwaway environment, internal network, no published port, `/srv/docker`
untouched. Expected result (our set, 65 s): Odoo 92 modules and 786 attachments
present, `/web/health` and `/web/login` at 200; WordPress 40 tables and
`wp-login.php` at 200; CouchDB `/_up` at 200. The result is appended to
`backups/restore-tests.log`. A missing image makes the test fail midway with the
raw Docker error (`No such image`): pull it and run again.

### 10. Start the services

```bash
scripts/platform-restore.sh /srv/docker start s3-<set-id> \
  --only wordpress:<site>,odoo,couchdb --confirm=<set-id>
```

`start` only starts components **already restored from this set** (marker
`backups/.restored`) and refuses any component already running. It creates the
missing Docker networks, then starts in order: MariaDB (if a site is requested and
it is not running), the WordPress sites, Odoo, CouchDB, and Caddy only with
`--only caddy`. Each project is launched with `up -d --wait`: its Compose health
checks are awaited, nothing more. Nothing is downloaded: the images must already be
there (step 7). `backups/restore-runs.log` gets one line per started project
(`start:mariadb`, `start:wp-<site>`, `start:odoo`, `start:couchdb`).

Observed on the VM (our set): five containers started in 30 s, MariaDB, WordPress,
PostgreSQL and CouchDB `healthy`; Odoo has no Compose health check (`--wait` only
waits for it to be running), `/web/health` answers 200; CouchDB `/_up` answers 401,
because the production administrator is restored: it proves anonymous access is
refused, not a failure.

**Caddy**: `--only caddy` requires an explicit choice, after printing the domains of
the `Caddyfile` and `sites/*.caddy`:

- `--local-tls` (trial, test server): Caddy starts with `local_certs`, its internal
  CA, with **no ACME request at all**. The restored Caddyfile is not modified:
  `start` writes `caddy/Caddyfile.local-tls` (the same, with `local_certs` in its
  global options block) and Compose mounts it instead. The domains are the production
  ones, but nothing is requested from Let's Encrypt.
- `--certificats-reels` (real recovery, after the DNS switch): the restored Caddyfile
  with the restored certificates; Caddy may request real certificates.

Without either, or with both, `start` refuses. Run on the VM on 2026-12-03: Caddy starts and no ACME request is made. Note that the
restored Caddyfile of that VM only serves HTTP (`:80` and `http://<site>`), so no TLS is served there.

**Stopping**: `stop` stops, in reverse order, what the recovery started (Caddy, CouchDB,
Odoo, WordPress sites, then MariaDB once no site runs any more).

```bash
scripts/platform-restore.sh /srv/docker stop s3-<identifier> \
  --only caddy,couchdb,odoo,wordpress:<site> --confirm=<identifier>
```

`docker compose down` per project, **without** removing volumes, images or files: the data
stays, `start` can relaunch. `--only` and `--confirm` are mandatory; `stop` refuses a
component not restored from this set (so on a real server with no `backups/.restored`
marker it refuses everything) and reports an already stopped component without error.
MariaDB cannot be named: it stops with the last WordPress site.

### 11. Check that the services answer

```bash
scripts/platform-restore.sh /srv/docker verify s3-<set-id> \
  --only wordpress:<site>,odoo,couchdb
```

`verify` changes nothing (only write: a `verify:<component>` line in
`backups/restore-runs.log`) and does not require `--confirm`. For each component it
checks that its containers run and are neither `unhealthy` nor restarting, then makes
one HTTP request through a probe on the platform's Docker network, **without Caddy or
DNS**: Odoo `/web/health` and `/web/login` at 200, WordPress `wp-login.php` at 200
(with the site's domain as `Host` header), CouchDB `/_up` at 200 or 401. Each request
has up to 15 attempts 2 s apart, since a service has just started; if a component's
containers are not running, its request is skipped. Every component is checked even
after a failure; the exit code is 1 if there is one.

Observed on the VM: everything answers, `tout est conforme`, code 0; with only
WordPress running, `HTTP 500` (database stopped) and `aucun conteneur en marche` for
Odoo, code 1.

**What `verify` does not prove.** CouchDB answers 401 because the production
administrator is restored: the password is hashed, `verify` cannot log in, so it does
not prove that the Obsidian notes synchronise (to try by hand from Obsidian). Without
`caddy` in `--only`, Caddy, DNS and certificates are not checked.

**`verify` with `caddy`** (after `start --only caddy --local-tls`, see step 10):
`--only caddy` checks that Caddy runs, then calls **every address** of the `Caddyfile`
and `sites/*.caddy` with the same probe, connected to the Caddy container's address on
the `odoo-vps-proxy` network (the site name stays the address's: SNI and `Host`). The
scheme follows the address: `http://site` and `:80` over HTTP (a nameless `:80` block is
called on Caddy's own address), a bare name or `https://` over HTTPS. Path depends on the service behind the domain: `/web/login` (Odoo),
`/wp-login.php` (WordPress), `/_up` (CouchDB, 200 or 401), `/` otherwise (any non-error
answer). A 502 or 503 means Caddy is there but cannot reach its service. What this
proves: Caddy starts with the restored Caddyfile and routes each address to the
right service, over the scheme of that address. What it does **not** prove: the probe (BusyBox `wget`) does not check
the certificate and bypasses DNS; nor public resolution, real certificates, or
ports 80/443 open from the Internet.

## What remains
- Real certificates and DNS switch: to be done in a real recovery (`--certificats-reels`).
- A complete timed recovery, up to service restored, has not been performed.
- Obsidian (CouchDB) synchronisation, to be tried by hand from Obsidian.
