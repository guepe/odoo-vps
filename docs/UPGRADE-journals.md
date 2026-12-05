# Upgrading the tab-separated logs (v1 to v2)

🇫🇷 [Français](UPGRADE-journals.fr.md) · 🇬🇧 English

Three tab-separated logs in `backups/` change the **codes they contain**
(the tab-separated layout stays): `backup-status.log`, `restore-tests.log` and
`restore-runs.log`. The monitor and the terminal UI (TUI) read fixed-position
fields and **do not read the old format**. Scripts and TUI must therefore be
updated together, with the old logs archived. This page gives the switch
procedure and the rollback procedure.

Unchanged: `images-status.log`, `image-changes.log`, the manifest, `.restored`,
the profiles and the options. Monitor messages stay in French for now.

Commands below run as the `odoo` operator, with `R=/srv/docker` and the
repository in `/srv/docker/odoo-vps`.

```bash
R=/srv/docker
```

## New formats

```text
backup-status.log   TS<TAB>set=ID<TAB>result=R<TAB>step=S<TAB>s3=X
restore-tests.log   TS<TAB>set=ID<TAB>source=PATH<TAB>result=R<TAB>duree=Ns<TAB>DETAIL
restore-runs.log    TS<TAB>set=ID<TAB>component=C<TAB>result=R[<TAB>duree=Ns]
```

| Field | Values | Read by |
|---|---|---|
| `set=` | set identifier (was `ensemble=`) | monitor, TUI |
| `result=` | `ok` or `failed` (was `resultat=SUCCÈS` or `ÉCHEC`) | monitor, TUI |
| `component=` | component name, unchanged (e.g. `socle`, `start:odoo`); was `composant=` | TUI |
| `step=` (backup-status only) | `preflight`, `lock`, `odoo`, `wordpress`, `couchdb`, `base_files`, `s3_copy`, `local_purge` (were the French labels: checks, lock, Odoo, WordPress, CouchDB, Caddy/secrets/checksums, S3 copy, local purge) | monitor (failure message) |
| `s3=` (backup-status only) | `sent`, `failed`, `not_attempted`, `not_configured` (were `envoyé`, `échec`, `non tenté`, `non configuré`) | monitor |

The fields that are not read (`source=`, `duree=`, the free-text detail) play
no part in the verdict. Fields are read at their exact position, so an
ordinary detail cannot produce a success. Exact limit: a file name containing
forged line breaks, inside an untrusted backup set, could inject a fake line
(known limit, outside this batch: the fields the scripts write are not
modified).

Two notions stay distinct in the monitor:

- **last backup run**: the last line of `backup-status.log`;
- **last successful S3 copy**: the last line with `s3=sent`, even if its
  `result` is `failed` (the failure happened after the upload).

## How to run the blocks

Every step that changes files is a block run under
`bash -euo pipefail`: a failing command **really stops** the block, with a
non-zero exit code. Variables do not survive between blocks, so the useful
paths are written to files (`~/odoo-vps.archive-path`,
`~/odoo-vps.commit-before-journals`) and read back later.

**Rule: if a block ends with an error, do not go to the next one.** Read the
message, fix the cause (the "On failure" note of each step says what), then
rerun the block or roll back. Paste each block as is, on the server, as the
`odoo` operator.

**Why some commands end with `< /dev/null`.** `bash -euo pipefail <<'EOF'`
reads the block from its standard input. A command that also reads standard
input (the platform scripts start `docker compose run`) would swallow the rest
of the block: the remaining commands then never run, and the exit code is
still 0. Redirecting `< /dev/null` prevents it. Keep it on every command that
runs a platform script.

## Switch

Do it in a quiet period, in this order.

**0. Prerequisites.** Nothing must write to the logs during the switch.

```bash
bash -euo pipefail <<'EOF'
if pgrep -fa 'platform-(backup|restore|restore-test|monitor)\.sh'; then
  echo "a platform job is running: wait" >&2; exit 1
fi
echo "ok: nothing running"
EOF
```

- no TUI open (its action "Check the started services" runs `verify`, which
  writes to `restore-runs.log`);
- no manual `platform-backup.sh`, `platform-restore-test.sh` or
  `platform-restore.sh apply|start|stop|verify` running, and none started
  during the switch.

**1. Suspend the scheduled tasks, by hand.** From here until you resume
them (step 5), **the monitor is suspended: it is blind and sends no alert**.
Keep the window short. The procedure touches only the three Odoo VPS lines;
any other line (foreign tasks, wrappers with another name) stays as it is.

First save the current crontab in one file (the block refuses to overwrite an
existing copy and never leaves an empty one):

```bash
bash -euo pipefail <<'EOF'
[ ! -e ~/crontab.before-journals ] || { echo "STOP: ~/crontab.before-journals already exists (earlier attempt): inspect it, rename it to .stale-<date>, never delete it" >&2; exit 1; }
( umask 077; crontab -l > ~/crontab.before-journals ) \
  || { rm -f ~/crontab.before-journals; echo "STOP: crontab -l failed or returned nothing (no crontab to suspend?)" >&2; exit 1; }
[ -s ~/crontab.before-journals ] || { rm -f ~/crontab.before-journals; echo "STOP: crontab -l failed or returned nothing (no crontab to suspend?)" >&2; exit 1; }
cat ~/crontab.before-journals
EOF
```

If the file already exists, a stale copy is not to be deleted: rename it with
`mv ~/crontab.before-journals ~/crontab.before-journals.stale-$(date -u +%Y%m%dT%H%M%SZ)`
and rerun.

Then run `crontab -e` and put a `#` at the start of the lines containing
`platform-backup.sh`, `platform-monitor.sh` and `platform-restore-test.sh`.
Change nothing else. Check:

```bash
crontab -l | grep -n 'platform-'                  # no active line expected: all start with #
diff ~/crontab.before-journals <(crontab -l)      # only your three # additions
```

If a wrapper with another name calls these scripts, comment it too.
Then wait one minute (a job started by cron just before may not be visible
yet) and check that nothing runs:

```bash
sleep 60; pgrep -fa 'platform-(backup|restore|restore-test|monitor)\.sh'   # must print nothing
```

**Do not go further while the `grep` above still shows an active line.** With
the tasks active, the monitor keeps running during the switch: on the
rehearsal VM, a failed step 4 and the archived logs raised the red alerts
`dernière sauvegarde en échec` and `copie S3 : aucune réussite enregistrée`,
then "ongoing" every 5 minutes.

**2. Archive the old logs in a new folder.**

```bash
bash -euo pipefail <<'EOF'
R=/srv/docker
[ ! -e ~/odoo-vps.archive-path ]                  # fails if an earlier attempt left it
A="$R/backups/archive-v1-$(date -u +%Y%m%dT%H%M%SZ)"
( umask 077; mkdir "$A" )                                        # no -p: fails if it already exists
( umask 077; printf '%s\n' "$A" > ~/odoo-vps.archive-path )
for f in backup-status restore-tests restore-runs; do
  if [ -e "$R/backups/$f.log" ]; then
    [ ! -e "$A/$f.log" ]                          # destination must be absent
    mv "$R/backups/$f.log" "$A/$f.log"            # no -n: a failure must be visible
  fi
done
ls -l "$A"
EOF
```

The folder name does not match the `[0-9]*T[0-9]*Z` pattern used by the local
purge, so the archive is never purged.

On failure after `mkdir` succeeded: partial state. The path is in
`~/odoo-vps.archive-path`. Check `ls -l "$(cat ~/odoo-vps.archive-path)"` and
`ls -l /srv/docker/backups/*.log`; put the files already moved back into
`/srv/docker/backups/` one by one (`mv` without `-n`, after checking that the
destination does not exist), delete the empty archive folder and
`~/odoo-vps.archive-path`, then rerun the block. If `mkdir` itself failed,
nothing was changed.

**3. Update scripts and TUI together**, on every machine that uses the TUI.
Record the current commit and keep the old TUI binary **before** anything
changes.

```bash
bash -euo pipefail <<'EOF'
R=/srv/docker
G=/srv/docker/odoo-vps
git -C "$G" diff --quiet || { echo "STOP: the working tree of $G has local changes" >&2; exit 1; }
git -C "$G" diff --cached --quiet || { echo "STOP: the working tree of $G has local changes (index)" >&2; exit 1; }
[ ! -e ~/odoo-vps.commit-before-journals ]
( umask 077; git -C "$G" rev-parse HEAD > ~/odoo-vps.commit-before-journals )
[ -s ~/odoo-vps.commit-before-journals ]
cat ~/odoo-vps.commit-before-journals
if [ -e "$G/tui/build/odoo-vps-tui-linux-x64" ]; then          # if the TUI is used here
  [ ! -e "$G/tui/build/odoo-vps-tui-linux-x64.v1" ]
  cp -p "$G/tui/build/odoo-vps-tui-linux-x64" "$G/tui/build/odoo-vps-tui-linux-x64.v1"
fi
git -C "$G" pull --ff-only
git -C "$G" log -1
"$G/scripts/check-platform.sh" "$R" < /dev/null
EOF
```

On failure: the code may or may not have been updated (`git -C
/srv/docker/odoo-vps log -1` tells). Do not resume the tasks. Fix and rerun
(delete the two files created by the block first, only if the commit they
hold is still the current `HEAD`), or roll back.

Replace the TUI binary (or sources) on each machine that uses it, with the
version from the same commit (see [tui/README.md](../tui/README.md)). If you
did not keep the old binary, the archive of the GitHub release
`odoo-vps-v1.0.0-linux-x64.tar.gz` contains the v1 binary.

**4. Optional but recommended, cron still suspended.** This writes the first
v2 lines.

```bash
bash -euo pipefail <<'EOF'
R=/srv/docker
cd /srv/docker/odoo-vps
scripts/platform-restore-test.sh "$R" latest < /dev/null
scripts/platform-backup.sh "$R" < /dev/null
scripts/platform-monitor.sh "$R" --details < /dev/null        # read-only: no alert, no state change
EOF
```

`--details` exits non-zero if a problem is found; also read its output and
check that no problem is listed. **If the backup, the manual test or the
monitor fails, do NOT resume the tasks**: a `failed` line would trigger an
alert. Fix the cause, or roll back.

**5. Resume the scheduled tasks, by hand.** Show what differs from the saved
copy:

```bash
diff ~/crontab.before-journals <(crontab -l)      # judged by you
```

Either run `crontab -e` and remove the `#` you added (always valid), or, **only
if the diff shows nothing but your three `#` and you changed nothing else since
step 1**, reinstall the copy with `crontab ~/crontab.before-journals`. If the
crontab has changed in any other way, do not reinstall the copy: it would
erase that change. Then check:

```bash
crontab -l | grep -n 'platform-'                  # the three lines are active again
diff ~/crontab.before-journals <(crontab -l)      # empty if nothing else changed
```

Keep `~/crontab.before-journals`; never rewrite or delete it.

## Expected alerts

The monitor runs every 5 minutes, the backup at 02:30, the restore test on
Sunday 04:00. The monitor messages are unchanged; the step shown in the alert
keeps its French label.

| Situation | Alert | Until |
|---|---|---|
| Step 4 skipped, S3 configured | `copie S3 : aucune réussite enregistrée` (red Telegram message once, then "ongoing") | the next backup that uploads to S3 (next night, about 24 h at most) |
| Step 4 skipped | `aucun test de restauration enregistré` (red message once) | the next successful restore test (Sunday 04:00, or run by hand) |
| Step 4 skipped | the green line "last backup run" is simply absent | the first backup |
| Step 4 skipped, S3 not configured | nothing for S3 | |
| Step 4 done (and monitor clean) before resuming | no alert | |
| Archiving forgotten | the old `resultat=SUCCÈS` lines are not understood: `dernière sauvegarde en échec` (unknown step), `copie S3 : aucune réussite` and `dernier test de restauration en échec` (the old `restore-tests.log` line is unreadable) | the first v2 backup, and the next successful restore test; it then corrects itself. Archiving keeps the history readable |

A log edited by hand (tab removed, extra field) is judged invalid, hence never
a success: the monitor alerts.

## Rollback

Same rule: if a block ends with an error, do not go to the next. The
crontab part is manual and reuses `~/crontab.before-journals` (the original
copy made at step 1); no other crontab file is created.

**a. Suspend the tasks again, by hand**: `crontab -e`, put a `#` on the three
`platform-` lines (as in step 1), check with
`crontab -l | grep -n 'platform-'` (no active line), then
`sleep 60; pgrep -fa 'platform-(backup|restore|restore-test|monitor)\.sh'`
must print nothing. If the failure happened at step 3 or 4, the lines are
already commented: just check.

**b. Keep the new logs separately** before putting the old ones back.

```bash
bash -euo pipefail <<'EOF'
R=/srv/docker
[ ! -e ~/odoo-vps.journals-v2-path ] || { echo "STOP: ~/odoo-vps.journals-v2-path already exists (left over from an earlier attempt)" >&2; exit 1; }
N="$R/backups/journals-v2-$(date -u +%Y%m%dT%H%M%SZ)"
( umask 077; mkdir "$N" )
( umask 077; printf '%s\n' "$N" > ~/odoo-vps.journals-v2-path )
for f in backup-status restore-tests restore-runs; do
  if [ -e "$R/backups/$f.log" ]; then
    [ ! -e "$N/$f.log" ]
    mv "$R/backups/$f.log" "$N/$f.log"
  fi
done
ls -l "$N"
EOF
```

On failure: same as step 2 (partial state; the path is in
`~/odoo-vps.journals-v2-path`; put back what was moved, then rerun).

**c. Go back to the previous code and the old TUI binary.**

```bash
bash -euo pipefail <<'EOF'
G=/srv/docker/odoo-vps
git -C "$G" checkout "$(cat ~/odoo-vps.commit-before-journals)"
git -C "$G" log -1
if [ -e "$G/tui/build/odoo-vps-tui-linux-x64.v1" ]; then       # if the TUI is used here
  cp -p "$G/tui/build/odoo-vps-tui-linux-x64.v1" "$G/tui/build/odoo-vps-tui-linux-x64"
fi
EOF
```

The checkout leaves a detached HEAD. Without the `.v1` copy of step 3, take
the binary from the release archive `odoo-vps-v1.0.0-linux-x64.tar.gz`.

**Do not run `git switch -` (or switch back to the branch) while you are rolled
back.** The branch still holds the new code, since the `pull` of step 3 moved
it: going back to it would put the new scripts on top of the old logs.

**d. Put the old logs back.**

```bash
bash -euo pipefail <<'EOF'
R=/srv/docker
A="$(cat ~/odoo-vps.archive-path)"
[ -d "$A" ]
for f in backup-status restore-tests restore-runs; do
  if [ -e "$A/$f.log" ]; then
    [ ! -e "$R/backups/$f.log" ]                  # destination must be absent
    mv "$A/$f.log" "$R/backups/$f.log"
  fi
done
ls -l "$R/backups"/*.log
EOF
```

On failure: partial state; compare `ls -l "$A"` and `ls -l /srv/docker/backups/*.log`,
move the remaining files by hand, one by one, after checking the destination.

**e. Resume the tasks, by hand**, exactly as in step 5 (`crontab -e` and remove the `#`, or reinstall `~/crontab.before-journals` only if nothing else changed in the crontab; judge with `diff`).

Consequences:

- the lines written in v2 stay in the folder noted in
  `~/odoo-vps.journals-v2-path`; a v1 monitor does not understand them;
- after the rollback the monitor judges on the last lines of the old log. If
  the archive is older than 26 h (`MONITOR_BACKUP_MAX_AGE_HOURS`), an alert
  "copie S3 : dernière réussie il y a N h" appears until the next successful
  v1 backup; likewise for the restore test beyond 35 days
  (`MONITOR_RESTORE_TEST_MAX_AGE_DAYS`).

## Redoing the switch after a rollback

Steps 1, 2 and 3 and rollback b refuse to overwrite the files left by the
previous attempt (`~/crontab.before-journals`, `~/odoo-vps.archive-path`,
`~/odoo-vps.commit-before-journals`, `~/odoo-vps.journals-v2-path`, and the
`.v1` copy of the TUI binary). Rename each with a suffix (`mv -n FILE FILE.run1`),
never delete them. Then put the local branch back on the old commit, otherwise
step 3 would record the new commit as "before" and its `pull` would do nothing.
With `main` as the branch (replace it if yours differs):

```bash
G=/srv/docker/odoo-vps
git -C "$G" branch -f main "$(cat ~/odoo-vps.commit-before-journals.run1)"
git -C "$G" switch main
git -C "$G" status -sb | head -1          # main must be behind origin/main
```

Only then start again at step 0.

## Rehearsal before going live

The switch **and** the rollback must be rehearsed in an isolated environment
before touching the real server: a test VM (or a throwaway root), never
production, with a test crontab. Checklist:

- [ ] test VM or throwaway root, test crontab with the three Odoo VPS tasks and at least one foreign task
- [ ] the old version installed and a few v1 log lines present
- [ ] checksum of the three original logs (`sha256sum backups/*.log`) and copy of the crontab noted
- [ ] steps 0 to 5 run as written, each block exiting with code 0
- [ ] after the switch: `scripts/platform-monitor.sh <root> --details` lists no problem
- [ ] a deliberate failure (for example a `mkdir` that fails) really stops the block
- [ ] rollback a to e run as written
- [ ] failure at step 4 (make the backup fail on purpose, for example by creating `backups/.backup.lock` first and removing it afterwards): the tasks are not resumed; rollback a only checks, rollback e resumes them
- [ ] after step 5 and after rollback e: the three `platform-` lines are active, the foreign task is untouched
- [ ] after the rollback: the original logs have the same checksums, and `crontab -l` is identical to `~/crontab.before-journals`

Success criterion: after the switch, the monitor in `--details` mode reports
no problem; after the rollback, the original logs are identical (checksum)
and the crontab is identical to the original copy.

Repeat the rehearsal on an isolated VM whenever this guide changes materially,
and always before the first use in production.

## What is tested

The code's behaviour is covered by the project tests.

The procedure was rehearsed on an isolated Ubuntu 24.04 VM (test S3 bucket,
fictitious data, no Telegram), in December 2026: switch steps 0 to 5; a real
backup, restore test, `apply` to a blank root, and `verify` (success and
failure); a deliberate backup failure at step 4; rollback a to e, once after a
complete switch and once after the failed step 4. After each rollback the three
original logs had the same checksums and the crontab was identical to the saved
copy. The rehearsal found the standard-input problem and the branch problem
described above, now fixed in this guide.

Not covered: Telegram alerts, the display of the new logs in the TUI on the VM,
and the production cron and environment. The production switch must follow the
rehearsal checklist above (see also
[platform/STAGING.md](../platform/STAGING.md) for a staging VPS).
