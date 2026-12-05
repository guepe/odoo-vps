# Platform quick reference

🇫🇷 [Français](AIDE-MEMOIRE.fr.md) · 🇬🇧 English

Day-to-day commands. Details and full procedures:
[README.md](README.md) and [SCRIPTS.md](../SCRIPTS.md). Always as
the `odoo` user (`docker` group), **never with `sudo`**, from
`/srv/docker/odoo-vps`.

**Do not run `docker compose` by hand in `/srv/docker/odoo-vps` or in
`~/apps/odoo-vps`**: the `compose.yaml` in these folders is the one from the
old installation (floating tags, `pull` possible). Running `docker compose
pull` or `up` there breaks the consistency with the platform's pinned images.
For the platform, use the scripts, or `pc <project> …` below. Same rules for
Komodo: no Stack, Auto Update or Auto Prune on the `odoo-vps-*` projects.
Old installation put on standby: `mv ~/apps/odoo-vps/compose.yaml{,.legacy}`.
**Before a rollback**, restore it: `mv ~/apps/odoo-vps/compose.yaml{.legacy,}`
(the migration script refuses a folder without a `compose.yaml`).

## Setup (once, in `~/.bashrc`)

```bash
R=/srv/docker
# docker compose on a platform project: pc odoo|caddy|mariadb|backup ...
pc() { local p="$1"; shift; docker compose --env-file "$R/.env" --project-name "odoo-vps-$p" \
  --file /srv/docker/odoo-vps/platform/$p/compose.yaml "$@"; }
```

The examples below use `$R` and `pc`.

## Where do we stand?

```bash
docker ps --format 'table {{.Names}}\t{{.Status}}'   # containers and health
scripts/platform-monitor.sh "$R" --details             # everything monitored, ✓ / ✗
scripts/wordpress.sh "$R" list                         # WordPress sites
scripts/check-platform.sh "$R"                         # configuration valid?
df -h /srv/docker; free -h                             # disk, memory
```

## Odoo

```bash
pc odoo logs -f --tail 100 odoo                        # live log (Ctrl-C to exit)
pc odoo restart odoo                                   # restart Odoo
git -C "$R/odoo/addons/comics-collections" pull        # new code for an addons repository…
scripts/platform-odoo.sh update "$R"                   # …then update the default modules
scripts/platform-odoo.sh update "$R" comic_shop,comic_ai   # specific modules (must be installed)
pc odoo exec postgres psql -U odoo -d odoo             # SQL console (\q to exit)
```

## WordPress

```bash
scripts/wordpress.sh "$R" add <site> <domaine> [www.domaine]    # create (or change the domains)
scripts/wordpress.sh "$R" import <site> <dump.sql[.gz|.bz2|.xz]> <fichiers.tar[.gz|.bz2|.xz]>
scripts/wordpress.sh "$R" up [<site>]                  # (re)start one site or all
scripts/wordpress.sh "$R" remove <site>                # remove (backed up first, name must be retyped)
scripts/wordpress.sh "$R" wp <site> plugin list        # WP-CLI: plugins
scripts/wordpress.sh "$R" wp <site> core version       # WordPress version
scripts/wordpress.sh "$R" wp <site> cache flush        # flush the cache
scripts/wordpress.sh "$R" wp <site> search-replace 'https://ancien' 'https://nouveau' --skip-columns=guid --dry-run
docker logs -f --tail 100 odoo-vps-wp-<site>-wordpress-1   # site log
```

Domains: `nom` (automatic HTTPS) or `http://nom` (tests without HTTPS),
**without a trailing slash or path**.

## Caddy (web access, HTTPS)

```bash
pc caddy logs --tail 50 caddy                          # log (certificates, errors)
pc caddy exec caddy caddy reload --config /etc/caddy/Caddyfile   # reload the configuration
cat "$R/caddy/sites/<site>.caddy"                      # rule for a WordPress site
```

## Backups

```bash
scripts/platform-backup.sh "$R"                        # full backup + S3 copy, now
scripts/platform-backup.sh "$R" --images-only          # local-ID images (Odoo, PostgreSQL) to S3
cat "$R/backups/images-status.log"                     # result per image
ls "$R/backups"                                        # local sets (YYYYMMDDTHHMMSSZ)
scripts/platform-restore-test.sh "$R" latest           # test the latest one (isolated environment)
cat "$R/backups/restore-tests.log"                     # test history
scripts/platform-fetch.sh "$R" list                    # sets in S3
scripts/platform-fetch.sh "$R" <identifiant>           # fetch a set from S3
tail -50 ~/platform-backup.log                         # nightly backup log
```

Before any risky operation (image update, module update, import): run a
manual backup first.

## Recovery on a blank server

Full procedure and pitfalls: [REPRISE.md](REPRISE.md). Operator with the
old server's UID, repository cloned, `secrets/backup/` in place, then:

```bash
scripts/platform-image.sh "$R" RESTIC_IMAGE restic/restic:0.18.1   # once: restic image
scripts/platform-fetch.sh "$R" list                    # the identifier is in the set:<identifier> tag
scripts/platform-fetch.sh "$R" <identifier>            # writes backups/s3-<identifier>/
scripts/platform-restore.sh "$R" plan s3-<identifier>  # read-only: checksums, images, space
docker pull <image>@sha256:<digest>                    # image with a digest (listed by the plan)
scripts/platform-fetch.sh "$R" load-image sha256:<ID>  # local-ID image: Odoo, PostgreSQL
scripts/platform-restore.sh "$R" apply s3-<identifier> --only socle,couchdb,odoo,wordpress:<site> --confirm=<identifier> [--pull-images]
scripts/platform-restore.sh "$R" start s3-<identifier> --only wordpress:<site>,odoo,couchdb --confirm=<identifier>   # starts, no Caddy
scripts/platform-restore.sh "$R" stop s3-<identifier> --only caddy,couchdb,odoo,wordpress:<site> --confirm=<identifier>   # stops (data kept)
scripts/platform-restore.sh "$R" verify s3-<identifier> --only wordpress:<site>,odoo,couchdb   # containers + HTTP; add caddy after start --only caddy --local-tls
scripts/check-platform.sh "$R"                         # only after the base is restored
scripts/platform-restore-test.sh "$R" "$R/backups/s3-<identifier>"   # throwaway Odoo, WordPress, CouchDB
```

On a test server: read-only S3 key, no `platform-backup.sh`, no
`platform-monitor.sh`, no real Caddy certificates. `apply` starts no service; `start` starts what is restored, Caddy
only with `--only caddy --local-tls` (trial, no ACME) or `--certificats-reels`.

## Monitoring and scheduled tasks

```bash
scripts/platform-monitor.sh "$R"                       # immediate check (alerts on problems)
tail -50 ~/platform-monitor.log                        # monitoring log
crontab -l                                             # scheduled tasks
```

Telegram report every morning at 7:30: **its absence means the monitoring is
no longer running.**

## Update an image (security fixes)

```bash
scripts/platform-backup.sh "$R"                                      # first
scripts/platform-image.sh "$R" CADDY_IMAGE caddy:2.10                # then the command shown
scripts/platform-image.sh "$R" WORDPRESS_IMAGE wordpress:6.8-php8.4-apache --site <site>
cat "$R/backups/image-changes.log"                                   # previous values (rollback)
```

Odoo and PostgreSQL: refused here (scheduled upgrade, see README).

## Stop everything / start everything

```bash
# Stop (order: web access, sites, databases)
pc caddy stop
for s in $(scripts/wordpress.sh "$R" list | awk '/base:/ {print $1}'); do
  docker stop "odoo-vps-wp-$s-wordpress-1"; done
pc mariadb stop; pc odoo stop

# Start (reverse order)
scripts/platform-networks.sh
pc odoo up -d --wait; pc mariadb up -d --wait
scripts/wordpress.sh "$R" up                           # all sites, then reload Caddy
pc caddy up -d --wait
```

After a server reboot, everything restarts on its own (`restart: unless-stopped`);
a container stopped by hand stays stopped.

## Quick troubleshooting

| Symptom | First command |
|---|---|
| A WordPress site shows Odoo 404 pages | `cat "$R/caddy/sites/<site>.caddy"`: domain without a trailing `/`? Then `scripts/wordpress.sh "$R" up <site>` |
| « injoignable : nom inconnu… » (« unreachable: unknown name… ») in an alert | Is the name in DNS (or in `/etc/hosts` for testing)? `getent hosts <name>` |
| Odoo no longer responds | `pc odoo logs --tail 100 odoo`, then `pc odoo restart odoo` |
| « Error establishing a database connection » on a site | `pc mariadb ps` and `pc mariadb logs --tail 50 mariadb` |
| No Telegram report in the morning | `crontab -l`, `tail ~/platform-monitor.log`, `scripts/platform-monitor.sh "$R" --details` (Telegram line) |
| The nightly backup failed | `tail -3 "$R/backups/backup-status.log"` (`step=` and `s3=` fields), then `tail -50 ~/platform-backup.log` (nothing is purged on failure) |
| « image … absente de ce serveur » (« image … not present on this server ») | `docker pull <repository>@sha256:…` (the reference is in the message). Never run `docker image prune -a` or `docker system prune -a` here. Komodo (or another tool): disable *Auto Prune* on this server |
| Disk almost full | `du -sh "$R"/backups/*`; `removed-*` and `s3-*` are deleted by hand |
