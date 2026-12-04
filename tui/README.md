# Platform terminal UI (OpenTUI)

[🇫🇷 Français](README.fr.md) · 🇬🇧 English

A single keyboard-driven screen with seven actions that restore and start
nothing: **Check the configuration**, **List the S3 backups**, **List the saved
images**, **Show a restore plan** (per component), **Check the started services**
(`verify`), **Restore test log** and **Recovery log** (`apply`, `start`, `stop`,
`verify`). The log shows the output and the exit code.

`verify` checks the platform that is already started (the profile's root): its
containers run and answer over HTTP, without Caddy or DNS (checking Caddy,
`verify --only caddy`, stays on the command line). It writes a single line, in
`backups/restore-runs.log`. It takes the same set as the plan (the identifier is
only used for the log); `s` and `o` choose the site and the component (`all` and
`base` check Odoo, CouchDB and the site). `apply`, `start` and `stop` stay on the
command line: see [platform/REPRISE.md](../platform/REPRISE.md).

Two modes, always announced by a banner:

| Mode | Launch | What happens |
|---|---|---|
| **DEMO** (default) | `bun run demo` | Synthetic output. No script run, no Docker, no S3, no server. |
| **REAL** | `bun run start --profile <name>` | Runs the repository's scripts, read-only, on the machine where the interface runs. |

## Install and run

Prerequisite: [Bun](https://bun.sh) ≥ 1.3, only on the machine that runs the
interface. Nothing to install in the containers or on a production server that
does not use the interface.

```bash
cd tui
bun install
bun run demo            # DEMO mode
```

### Language

The language is chosen with the `ODOO_VPS_LANG` environment variable (`fr` or `en`,
case-insensitive), read once at startup. When it is absent or has an unknown
value, the interface is in French, so existing setups do not change. It covers
the interface, labels, verdicts and errors, including the `init` subcommand.

```bash
ODOO_VPS_LANG=en bun run demo
ODOO_VPS_LANG=en bun run start --profile staging
ODOO_VPS_LANG=en ./odoo-vps-tui-linux-x64 --profile staging
```

The interface passes its language to the scripts it launches. The "check", "list"
and "images" actions follow it (`scripts/check-platform.sh` and
`scripts/platform-fetch.sh`; the interface recognises the `wp-<site>` site line in
both languages). "plan" and "verify" do not: `platform-restore.sh` and
`platform-restore-test.sh` still print their own messages in French (only the
common messages of `scripts/lib/platform.sh` are in English), and their output is
shown as is in the log even with `ODOO_VPS_LANG=en`. The DEMO mode imitates that output, so its output lines stay in
French too. The scripts are translated progressively, with the same variable, see
[SCRIPTS.md](../SCRIPTS.md#language).

### Real mode (test VM or staging)

```bash
cd tui
bun run start init --profile staging --racine /srv/odoo-vps --site blog   # creates profiles.json
bun run start --profile staging
```

The `init` subcommand only writes the profiles file (ignored by git), without
opening the interface or running any script. With the compiled binary:
`./odoo-vps-tui-linux-x64 init --profile prod`.

| Option | Role |
|---|---|
| `--profile <name>` | Required: profile to create or update. |
| `--racine <path>` | Platform root. Without it: `/srv/docker` or `/srv/odoo-vps`, if exactly one holds a `.env`; otherwise the command asks for it. |
| `--site <name>` | WordPress site. Without it: the only `<root>/wordpress/*/site.env`; with zero or several, the command lists them and asks. |
| `--racine-plan <path>` | Blank root for the plan (optional). |
| `--profiles <file>` | Another profiles file (default: `profiles.json` next to `build/` or in `tui/`). |
| `--force` | Replace an existing profile whose values differ. |

The command is idempotent: same profile = "already up to date", a different profile
is refused without `--force`, and the file's other profiles are never touched. By
hand it is still possible: `cp profiles.example.json profiles.json`, then adapt.

A profile describes the target:

| Field | Role |
|---|---|
| `racine` | Prepared platform root: check, backups, test log. |
| `racinePlan` | **Blank** root for the plan (default: `racine`). On a root where the site already exists, the plan answers "NOT READY": this is intended. |
| `site` | Default WordPress site. The root's sites (`<root>/wordpress/*/site.env`) are detected at launch; `s` switches. |
| `ensemble` | `latest`, an identifier under `<racinePlan>/backups/`, or the absolute path of an already fetched set. Default: `latest`. |

The plan reads a **local** set: it does not go to S3. Fetch the set by hand first
(`scripts/platform-fetch.sh <racinePlan> <identifier>`), or point to a set that is
already there.

### Standalone binary (no Bun to install on the target machine)

A binary embeds Bun and the interface (100 to 135 MB). The simplest way is to
download it from the [GitHub release](https://github.com/guepe/odoo-vps/releases)
(Linux x86_64 archive with the scripts, `odoo-vps-v<version>-linux-x64.tar.gz`, and its
checksum). To build it yourself, on a machine other than the target, then copy it where
only the repository's scripts are required:

```bash
cd tui
bun install --no-save --os='*' --cpu='*'   # adds the native parts of every platform (does not change bun.lock)
bun run build bun-linux-x64           # produces build/odoo-vps-tui-linux-x64
bun run build                         # binary for the current machine
```

On the target machine (`uname -m` gives `x86_64` for the `bun-linux-x64` target;
for `aarch64`, build `bun-linux-arm64`):

```bash
chmod +x odoo-vps-tui-linux-x64
./odoo-vps-tui-linux-x64 --repo /path/to/repository --profiles /path/profiles.json --profile staging
```

Without `--repo`, the repository is deduced from the binary's location
(`<repository>/tui/build/`). The `build/` folder is ignored by git. The Linux binary
was run and validated on the test VM (Ubuntu 24.04).

## Keyboard

| Key | Effect |
|---|---|
| `↑` / `↓` (or `k` / `j`) | choose an action |
| `Enter` | run the action; on the summary: refresh everything |
| `x` | interrupt the running action (real mode) |
| `s` | next site (check: site state; plan: `wordpress:<site>`) |
| `o` | plan component: all, base, couchdb, odoo, wordpress |
| `c` | success / blocked case (demo mode) |
| `t` | dark (default) / light theme; a click on the banner icon (☾ dark, ☀ light) does the same |
| `b` | fold / unfold the menu (a click on ☰ too) |
| `q` or `Ctrl+C` | quit (interrupts the running action) |

## The screen

> The interface is available in French (default) and English, see
> [Language](#language). The labels quoted in this document are the English ones;
> in French they read differently on screen.

- **Summary**: opening screen (first menu entry, ◈ icon). One line per action with
  its last result of the session (ok, warnings, failure, interrupted, not run) and
  the time, then an **overall verdict**: `✘ TO FIX` if a check fails,
  `○ INCOMPLETE` if one of the five was not run or was interrupted (never green
  while one is missing), `✔ GOOD, WITH WARNINGS`, `✔ ALL GOOD`. Only the five
  checks count (configuration, backups, images, plan, services); the two logs are
  shown but do not count. `Enter` on the summary runs those five checks in a row
  (`x` interrupts the series): read-only actions, never `apply` or `start`
  (`verify` adds its line to the recovery log, as usual). Results are not kept
  between launches; choosing an action shows the log of its last run.
- **Menu** on the left, actions grouped under titles (Configuration, S3 backups,
  Recovery, Logs), each with an icon. Folded (`b` or click on ☰), it keeps only the
  icons and the log takes the space; the site and component then move to the
  bottom bar.
- **Last-state dot**: a ● next to each action that was run (green success, yellow
  success with warnings, red failure), or the icon's colour when the menu is folded.
- **Large verdict** at the bottom of the log: `✔ SUCCESS`, `✔ SUCCESS WITH WARNINGS`,
  `✘ FAILURE`, `■ INTERRUPTED` or `○ NO DATA`, with the action's label. For the two
  logs (restore tests, recovery), it follows the **last operation**: a log read
  without error whose last line is a failure is shown as FAILURE.
- **Dark and light themes**, both checked by a contrast test (4.5 for any text, 3 for
  borders). Icons are common Unicode characters: how they render depends on the
  terminal's font.

## What each action does in real mode

| Action | Command run | Side effects |
|---|---|---|
| Check the configuration | `scripts/check-platform.sh <root>` | None: `docker compose config`, no daemon. Stops at the first error. |
| List the S3 backups | `scripts/platform-fetch.sh <root> list` | Throwaway restic container, **read access to S3**, restic lock. |
| List the saved images | `scripts/platform-fetch.sh <root> list-images` | Same as the list: throwaway restic container, **read access to S3**. |
| Show a restore plan | `scripts/platform-restore.sh <racinePlan> plan <set> [--only <component>]` | No write in the root. `docker ps -a`, `image inspect`, and sometimes a `restic snapshots` (S3 access). Component "all": no `--only`. |
| Check the started services | `scripts/platform-restore.sh <root> verify <set> [--only <component>]` | One HTTP request per component through a throwaway container on the platform's Docker network, and **one line appended** to `<root>/backups/restore-runs.log`. Starts and stops nothing. |
| Restore test log | read of `<root>/backups/restore-tests.log` | No script, no Docker, no S3: reads a file (last 50 lines). The verdict is the last line's (`resultat=SUCCÈS` or not). |
| Recovery log | read of `<root>/backups/restore-runs.log` | No script, no Docker, no S3: reads a file. The verdict is the last line's. |

Reading the results:

- The exit code is the only reliable datum; the log is shown as is.
- "Plan with no blocker reported" (code 0) **is not a recovery guarantee**: the plan
  can succeed with Docker unreachable (warning only) and only checks the common
  WordPress image, not the one of a `site.env`. Even a fully green `verify` proves
  neither a complete timed recovery, nor public certificates, nor the DNS cutover
  (see [platform/REPRISE.md](../platform/REPRISE.md)).
- For the check, "Site <site>: valid configuration (static)" requires the script's
  `wp-<site>` line **and** code 0. It means a valid Compose configuration and
  digest-pinned images, not a started or reachable site. If the script fails after
  validating the site, the screen says so.

## Safeguards

- **Closed registry** (`actions.ts`): seven actions, nothing else; the only file
  reads are those of the test log and the recovery log.
- **Refused arguments**: `apply`, `start`, `stop`, `load-image`, `--confirm`,
  `--pull-images`, checked before any launch (tested).
- **No shell**: absolute script path and argument array; no string is interpreted
  (tested with metacharacters).
- **Validated profile**: absolute paths, restricted site name, no disguised option
  or line break.
- **120 s timeout** and process-group kill on interruption.
- Rights are those of the user who runs the interface: on a VM, a member of the
  `docker` group is equivalent to root.

## Verify

```bash
bun run test        # logic, launcher (fake scripts), keyboard flows
bun run typecheck
```

## Troubleshooting

| Message or symptom | Cause | Remedy |
|---|---|---|
| "DEMO MODE" banner although `--profile` is given | `profiles.json` missing or unknown profile | Create `tui/profiles.json` from the example, check the profile name. |
| `PLATFORM_ROOT de …/.env ne correspond pas à la racine donnée` | The root's `.env` holds a path different from the real one (trailing slash `/srv/x/`, symlink, `.env` copied from another root) | Write the root without a trailing slash, fix `PLATFORM_ROOT` in its `.env`, or prepare it with `scripts/prepare-platform.sh`. |
| `aucun ensemble complet dans <root>/backups` (plan blocked) | No local set: the plan does not read S3 | Fetch the set: `scripts/platform-fetch.sh <racinePlan> list`, then `… <racinePlan> <id>`. In the profile, put `s3-<id>`: `latest` only recognises `YYYYMMDDTHHMMSSZ` folders. |
| `ensemble invalide ou incomplet` | `SHA256SUMS` or `manifest.txt` missing | Fetch the set again. |
| `S3 non configuré` | `<root>/secrets/backup/restic_repository` missing | Add the backup secrets to this root (by hand, they are secrets). |
| `NON PRÊT` on a site already present | `racinePlan` is not blank | Use a blank root: this is intended. |
| Log lines on a light background, or last line cut off | Terminal with limited colours or too short | Check `echo $TERM` (256 colours or more expected) and enlarge the window. |

The script messages quoted above are printed in the language of `ODOO_VPS_LANG`
only when the script is translated: `S3 non configuré` (`S3 not configured: … missing`
in English) comes from `platform-fetch.sh`, and `PLATFORM_ROOT de …/.env…` (`PLATFORM_ROOT
in …/.env does not match the given root`) from the common `platform.sh`. The others
(`aucun ensemble…`, `ensemble invalide ou incomplet`, `NON PRÊT`…) come from
`platform-restore.sh` and stay in French.

## Files

- `actions.ts`: action registry, profile, safeguard, displayed command;
- `runner.ts`: launching a script (no shell, parallel streams, timeout) and reading the log;
- `sites.ts`: detection of a root's WordPress sites;
- `profile.ts`: reading and validating profiles and options;
- `verdict.ts`: colours, labels and verdict level (dot, large verdict), site state;
- `synthese.ts`: the summary's overall verdict (the worst level wins) and time;
- `demo.ts`: synthetic output of the demo mode;
- `app.tsx`, `index.tsx`, `theme.ts`: screen, entry point, palettes and contrast computation;
- `*.test.ts(x)`: tests.
