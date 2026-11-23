# Platform test on staging

🇫🇷 [Français](STAGING.md) · 🇬🇧 English

Dress rehearsal, on the staging VPS, of everything tested locally: Odoo
migration without upgrade, and rollback; Odoo operations; WordPress; S3
backups and restore test; monitoring. It follows the order of the future
production migration, so that it can be validated end to end. Context and
details of each script: [README.en.md](README.en.md),
[SCRIPTS.en.md](../SCRIPTS.en.md).

Tick each step and note any deviation from the expected result: this is what
will be used to fix the scripts before production.

## Assumptions

- Staging: Ubuntu 24.04, historical installation in `~/apps/odoo-vps`,
  running, with its data, user `odoo` a member of the `docker` group.
- Same commands as the future production, with two differences: no public DNS
  (access by IP or `hosts` file), and a **test S3 bucket**, never the
  production one.
- Commands are run from the platform clone, `/srv/docker/odoo-vps`, with:

```bash
A=~/apps/odoo-vps
R=/srv/docker
cd /srv/docker/odoo-vps
```

## 0. Starting state

```bash
free -h; df -h /; nproc
cd "$A" && docker compose ps && cd -
```

Expected: the historical stack is running (`postgres`, `odoo`, `caddy`). Note
the RAM: the production target is 8 GB minimum; a smaller staging is enough for
these tests, but load measurements will not be representative there. Recommended
free space: at least 3 times the size of `$A/postgres` + `$A/filestore`, plus
about 3 GB for the images.

- [ ] Historical stack running, RAM and disk noted.

## 1. Safety backup of the existing setup

```bash
cd "$A" && legacy/scripts/backup.sh && cd -
```

Expected: `backups/<timestamp>/db.sql.gz` and `filestore.tar.gz` in `$A`.
Safety net independent of the platform, before anything else.

- [ ] Historical backup done.

## 2. Platform code and root

```bash
sudo mkdir -p /srv/docker && sudo chown "$USER": /srv/docker
git clone git@github.com-odoo-vps:guepe/odoo-vps.git /srv/docker/odoo-vps
cd /srv/docker/odoo-vps
python3 -m unittest discover -s tests        # optional, no effect
scripts/prepare-platform.sh "$R"
scripts/platform-networks.sh
```

Expected: `$R/.env`, `$R/secrets/`, `$R/caddy/Caddyfile` (local example) and the
empty data folders; 35 tests OK; three `odoo-vps-*` networks created (a second
run reports them as « conformes » (compliant)).

Caddy uses the exact image of the historical installation:

```bash
echo "CADDY_IMAGE=$(docker inspect --format '{{.Image}}' "$(cd "$A" && docker compose ps -q caddy)")" >> "$R/.env"
```

- [ ] Root prepared, networks created, `CADDY_IMAGE` set.

## 3. Odoo migration

The downtime starts at `freeze-copy`. Still without `sudo` (refused by the
script). If `freeze-copy` fails: the source stays stopped and intact;
`scripts/platform-migrate-odoo.sh reset-copy "$A" "$R"` empties the target, then
re-run `freeze-copy`.

```bash
scripts/platform-migrate-odoo.sh inventory   "$A" "$R"
less "$R/backups/migration/inventory.txt"
scripts/platform-migrate-odoo.sh freeze-copy "$A" "$R"
scripts/platform-migrate-odoo.sh start       "$A" "$R"
```

Expected:

- `inventory`: Odoo 19, PostgreSQL 16, number of modules, addon commits;
  `ODOO_IMAGE` and `POSTGRES_IMAGE` (`sha256:` IDs) in `$R/.env`.
- `freeze-copy`: restore-point dump, one « copié » (copied) line per folder with
  entries and KB, and « Source arrêtée et intacte » (source stopped and intact).
- `start`: « cible conforme à l'inventaire : mêmes images, versions et N
  modules ; /web/health 200 » (target matches the inventory: same images,
  versions and N modules; /web/health 200).

Check by hand:

```bash
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8069/web/login   # 200
diff <(grep -c '^module ' "$R/backups/migration/inventory.txt") \
     <(grep -c '^module ' "$R/backups/migration/inventory-target.txt")
docker compose --env-file "$R/.env" --project-name odoo-vps-odoo \
  --file platform/odoo/compose.yaml logs odoo | grep -iE 'error|upgrad' | head
```

Then, in the browser (`http://<ip-staging>`): log in, open records with
attachments, the Comics modules page, and scheduled actions (Settings →
Technical → Scheduled Actions: next runs consistent).

An error « `comic_shop` n'est pas chargé » (`comic_shop` is not loaded) that
already existed on the source is **not** a migration defect (see step 5).

- [ ] Inventory, copy and start compliant.
- [ ] Manual checks done (login, attachments, modules, crons).

## 4. Rollback, then return to the target

```bash
docker exec "$(docker compose --env-file "$R/.env" --project-name odoo-vps-odoo \
  --file platform/odoo/compose.yaml ps -q postgres)" \
  psql -U odoo -d odoo -c "CREATE TABLE test_rollback(x int)"
scripts/platform-migrate-odoo.sh rollback "$A" "$R"
scripts/platform-migrate-odoo.sh start    "$A" "$R"     # must be refused
cd "$A" && docker compose stop && cd -
scripts/platform-migrate-odoo.sh start    "$A" "$R"
```

Expected: rollback with « source relancée et saine » (source restarted and
healthy); the `test_rollback` table absent from the source; `start` refused
while the source is running; after stopping the source, the target restarts and
the table is present (its data was kept). Then delete the test table.

Measure the downtime (from `freeze-copy` to the end of `start`): it will be used
to announce the production maintenance window.

- [ ] Rollback and return validated, downtime noted.

## 5. Odoo operations and fixing `comic_shop`

`comic_shop` is now in Comics-collections-pro. On the target:

```bash
git clone -b 19.0 git@github.com-comics-collections-pro:guepe/Comics-collections-pro.git \
  "$R/odoo/addons/comics-collections-pro"
git -C "$R/odoo/addons/comics-collections" pull
grep addons_path "$R/secrets/odoo/odoo.conf"
```

If `addons_path` only lists `comics-collections`, replace it with
`/mnt/extra-addons,/mnt/extra-addons/*` (file is read-only: `chmod u+w`, edit,
then `chmod 444`), then:

```bash
docker compose --env-file "$R/.env" --project-name odoo-vps-odoo \
  --file platform/odoo/compose.yaml restart odoo
scripts/platform-odoo.sh update "$R"
scripts/platform-odoo.sh update "$R" module_qui_n_existe_pas    # must be refused
```

Expected: no more `comic_shop` error in the logs; `update` stops Odoo, updates
it, and restarts it; the nonexistent module is refused **without** stopping Odoo.

- [ ] `comic_shop` loaded, `update` validated, refusal validated.

## 6. WordPress

Images (download of an explicit tag, digest written to `$R/.env`), MariaDB root
secret, start of MariaDB:

```bash
scripts/platform-image.sh "$R" MARIADB_IMAGE mariadb:11.4
scripts/platform-image.sh "$R" WORDPRESS_IMAGE wordpress:6.8-php8.3-apache
scripts/platform-image.sh "$R" WORDPRESS_CLI_IMAGE wordpress:cli-php8.3
(umask 077 && openssl rand -hex 32 > "$R/secrets/mariadb/root_password")
chmod 444 "$R/secrets/mariadb/root_password"
docker compose --env-file "$R/.env" --project-name odoo-vps-mariadb \
  --file platform/mariadb/compose.yaml up -d --wait
scripts/check-platform.sh "$R"
```

Test site. Without DNS, declare the site names in two places:
`<ip-staging> wp-test.staging ph-delaval.staging` in the `hosts` file of your
machine (browser), and `127.0.0.1 wp-test.staging ph-delaval.staging` in the
staging server's `/etc/hosts` (the monitoring in step 8 calls the sites from
there):

```bash
scripts/wordpress.sh "$R" add wp-test http://wp-test.staging
```

Expected: « site wp-test prêt » (site wp-test ready); `http://wp-test.staging`
shows the WordPress installation; complete it. Then, if possible, **import one of
your real sites** (SQL export and the host's file archive) into a second site:

```bash
scripts/wordpress.sh "$R" add ph-delaval http://ph-delaval.staging
scripts/wordpress.sh "$R" import ph-delaval export.sql.gz site.tar.gz
scripts/wordpress.sh "$R" wp ph-delaval search-replace 'https://ph-delaval.be' \
  'http://ph-delaval.staging' --skip-columns=guid --dry-run
```

Accepted formats: `.sql` dump, `.sql.gz`, `.sql.bz2` or `.sql.xz`; `.tar`,
`.tar.gz`, `.tar.bz2` or `.tar.xz` archive (a `.zip` is refused with the
conversion command). Expected: table prefix detected, any warnings about
`.user.ini`/`.htaccess` to note; after a real `search-replace`, the site is
navigable (pages, media, permalinks, administration).

- [ ] New site created and installed.
- [ ] Real site imported and navigable; warnings noted.

## 7. Backups, S3 and restore test

**Test** bucket created with the provider, then:

```bash
scripts/platform-image.sh "$R" RESTIC_IMAGE restic/restic:0.18.1
echo "BACKUP_S3_REGION=<région>" >> "$R/.env"
(umask 077
 echo 's3:https://<endpoint>/<bucket-de-test>/staging' > "$R/secrets/backup/restic_repository"
 openssl rand -base64 32 > "$R/secrets/backup/restic_password"
 printf '[default]\naws_access_key_id = <id>\naws_secret_access_key = <clé>\n' > "$R/secrets/backup/aws_credentials")
scripts/check-platform.sh "$R"
time scripts/platform-backup.sh "$R"
ID=$(ls "$R/backups" | grep -E '^[0-9]{8}T[0-9]{6}Z$' | tail -1)
scripts/platform-restore-test.sh "$R" "$ID"
scripts/platform-fetch.sh "$R" list
scripts/platform-fetch.sh "$R" "$ID"
scripts/platform-restore-test.sh "$R" "$R/backups/s3-$ID"
cat "$R/backups/restore-tests.log"
```

Expected: complete local set, then « S3 : ensemble … envoyé » (S3: set … sent);
two restore tests with **SUCCÈS** (SUCCESS) (modules, all attachments present,
HTTP 200 for Odoo and each site); no remaining `odoo-vps-restoretest-*`
container (`docker ps -a`). Note the backup duration and the size of the set.

- [ ] Local and S3 backup, two successful restore tests.

## 8. Monitoring

```bash
scripts/platform-monitor.sh "$R"; echo "code $?"
docker stop odoo-vps-wp-wp-test-wordpress-1
scripts/platform-monitor.sh "$R"
scripts/wordpress.sh "$R" up wp-test
scripts/platform-monitor.sh "$R"
```

Expected: first run « aucun problème » (no problem) (exit code 0); shutdown
detected (🔴 container and HTTP), then « ✅ problème résolu » (problem resolved).
Optional: create `$R/secrets/monitor/telegram_bot_token` and `telegram_chat_id`
to receive alerts, and add the cron line described in SCRIPTS.md.

- [ ] Detection and resolution observed.

## 8 bis. Scheduling

Install the automatic tasks described in
[README.en.md](README.en.md#scheduling--automatic-tasks) (cron and log
rotation), then check the next day: daily report received at 7:30, new set in
`$R/backups/`, `~/platform-backup.log` without errors. `scripts/platform-monitor.sh "$R" --details`
lists at any time what is being monitored.

- [ ] Tasks installed, report and nightly backup verified.

## 9. Return to the historical state (end of test)

To put staging back as it was:

```bash
for site in wp-test ph-delaval; do
  docker compose --env-file "$R/.env" --env-file "$R/wordpress/$site/site.env" \
    --project-name "odoo-vps-wp-$site" --file platform/wordpress/compose.yaml down
done
docker compose --env-file "$R/.env" --project-name odoo-vps-mariadb --file platform/mariadb/compose.yaml down
scripts/platform-migrate-odoo.sh rollback "$A" "$R"
```

Keep `$R` for a new trial, or delete it (`sudo rm -rf /srv/docker`, after
stopping all its projects). Remove the crontab, if any.

- [ ] Staging back to the historical installation (or left on the target, as you prefer).

## To report

For each step: OK, or the deviation observed (exact message, command). Also:
staging RAM and disk, migration downtime, backup duration and size, WordPress
import warnings.
