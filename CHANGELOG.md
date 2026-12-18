# Changelog

All notable changes to RollDev.

Entries are assembled from the git history, the release tags, and the notes attached to the
[GitHub releases](https://github.com/epartment/rolldev/releases). Where a release carried notes they
are quoted first, as the summary written at the time; the bullets beneath are the commits in that
range. Versions before 0.3.0 predate the GitHub releases and are reconstructed from commits alone.
Merge commits, automated `Tagged <version>` commits and version bumps are omitted, as are bullets
that only restate the release note above them.

## Unreleased

Fixes README findings M13 and M14 and the 2026-12-18 code review (`CODE_REVIEW.md`; finding #5 did
not reproduce), plus the defects found while fixing them.

### Security

- **The local root CA can only issue certificates for `.test`.** `roll install` creates the CA with a
  critical name constraint (`.test`, plus `ROLL_SERVICE_DOMAIN` when it lies outside `.test`, every
  IP address excluded) and keeps its private key at mode 0600 in a 0700 directory, repairing older
  installs on every run. Before, the CA was trusted system-wide for any domain and its key was left
  to the umask, so whoever obtained the key could intercept any HTTPS site on that machine.
  (Code review #2)
- **Existing installs are migrated on the first interactive `roll svc` after the upgrade.** roll
  explains the change, asks for `sudo`, replaces the CA in the system trust store (macOS keychain,
  Debian/Ubuntu, Fedora), re-signs every certificate in `~/.roll/ssl/certs` with the same hostnames
  and keys, and restarts Traefik. On failure or Ctrl-C the old CA and certificates are restored.
  Without a terminal (CI, build servers) roll only warns and offers the migration again later;
  `roll install --regenerate-ca` runs it explicitly. When an existing certificate covers a name the
  new CA could not issue for (a non-`.test` domain or an IP address), roll keeps the old CA, lists
  those certificates and leaves the switch to `--regenerate-ca`, so nothing breaks unannounced. Restart browsers and running environments
  afterwards. An older RollDev CA from an earlier install stays trusted (README M17).
- **Backup passphrases stay off command lines.** gpg reads the passphrase from a file descriptor, and
  `--encrypt`/`--decrypt` take it from the new `ROLL_BACKUP_PASSPHRASE` environment variable (read
  from the environment only, never from `.env.roll`) or a prompt; `roll duplicate` hands it to its
  nested backup and restore the same way. `--encrypt=<pw>` and `--decrypt=<pw>` keep working but
  expose the passphrase in the process list and shell history. (Code review #8)
- **`roll db`, `roll mydumper` and `roll myloader` no longer put the database password on a command
  line**, and no longer `eval` the database container's environment on the host. The values are
  read as data and the password reaches the client through `MYSQL_PWD`, so it does not show in `ps`,
  and a password or database name containing a quote works. The same `eval` is gone from
  `roll tableplus` and `roll browsersync`. (Code review #16)

### Changed

- **`roll` starts in about 50 ms instead of 0.6 to 0.9 s.** The configuration loader and the command
  registry no longer fork a subshell for every lookup, `bin/roll` reads only `ROLL_ENV_TYPE` before
  dispatch instead of loading the whole configuration twice, and the registry is built once. Measured
  on macOS under `/bin/bash` in a `magento2` project: `roll version` 622 → 49 ms,
  `roll has-command clinotty` 889 → 47 ms, `roll config show` 943 → 143 ms. (README M13)
- **Container commands start no second `roll`.** `roll cli`, `clinotty`, `root`, `shell`, `debug`,
  `composer`, `magento`, `db`, `redis`, `mydumper`, `myloader`, the copy commands and the other wrappers find the service's
  container by its Compose labels and run `docker exec` on it, keeping the user, working directory,
  exit status and "service is not running" error. About 1 s per call instead of 2 to 4.5 s: `db
  connect` 4.3 → 1.15 s, `redis ping` 3.2 → 1.1 s. A TTY is allocated only when stdin and stdout are
  both terminals, so `echo … | roll cli <cmd>` now works instead of failing with "cannot attach
  stdin to a TTY-enabled container". (README M13, code review #10)
- **Docker is checked only by commands that use it, and only once.** `version`, `config`, `registry`,
  `env-init` and `has-command` no longer need a `docker` CLI. A nested `roll` inherits the result
  instead of running `docker compose version` and `docker system info` again.
- **`roll sync` and `roll env up` on macOS need Mutagen 0.15.0 or later**, and install and upgrade it
  from the `mutagen-io/mutagen` tap. Version checks (Docker Compose, gum, Mutagen) compare in base 10,
  so a `0.x` version is no longer misread.
- **`roll status`, `roll env describe` and `roll env doctor` read container state in one Docker call
  each.** `roll status` takes 1.3 s instead of 2.0 s and matches the `roll` network exactly instead of
  text-parsing `docker/docker-compose.yml`.
- **`roll config fix-pins` writes through the same code as `roll config set`.** It replaces a
  commented pin the environment template shipped instead of appending a second line for the key, and
  takes one backup and names it.
- **More `.env.roll` keys are recognised:** `ROLL_ENV_DEBUG_CONTAINER` (default `php-debug`),
  `ROLL_ENV_DEBUG_COMMAND` (`bash`), `ROLL_ENV_DEBUG_HOST`, `ROLL_XDEBUG` (`0`),
  `ROLL_EXTRA_PHP_EXT`, and the per-call switches `USE_SHELL`, `ROLL_TAG_CACHE_TTL` and
  `ROLL_ENV_INIT_FORCE`. Setting one no longer prints "Unknown configuration key". The debug
  container and command now come from the project configuration even when a value is passed in the
  environment, as `ROLL_ENV_SHELL_COMMAND` already did.
- **`roll svc` resolves `ROLL_SERVICE_DOMAIN` once** and rejects an invalid value; Traefik's default
  rule follows it instead of a hard-coded `roll.test`. The corrected dnsmasq config comments make the
  next `roll svc up` recreate the dnsmasq container once.
- **`roll sign-certificate` warns for hostnames outside `.test` and `ROLL_SERVICE_DOMAIN`,** which
  browsers now reject, and creates keys readable by the owner only.
- **Backup compression and decompression run on the host**, so `xz` or `lz4` must be installed there
  for those formats; a missing tool is reported before anything is stopped. The helper image is
  pinned to `ubuntu:24.04`.
- **`roll backup` gains `-v/--verbose`, `--output-id` is documented, and `--force` and `--dry-run`,
  which it never accepted, are gone from its help.**
- **`roll magepack` runs `magepack bundle` as intended** (it passed the two words as one) and passes
  any arguments on as a magepack subcommand, for example `roll magepack generate …`. Before, any
  argument printed debug lines and exited 1. *Not run against a magepack service.*
- **`roll magento2-init` progress uses the standard `INFO`/`ERROR` messages** and counts `[1/13]` to
  `[13/13]`. The generated `.env.roll` and the commands run in the containers are unchanged for 2.4.6
  to 2.4.9.
- **Help text matches the commands.** `roll registry --help` is assembled like every other help file
  and documents `--format`; `magepack`, `add-php-ext`, `browsersync freeport`, `vnc`, `env-init`,
  `start`/`stop`/`restart`, `version` and `magento2-init` no longer describe options, versions or
  behaviour the commands do not have. The composer, node, npm, magento and wp help show a one-line
  hint instead of failing when there is no project or the environment is stopped.
- **Release workflows are stricter.** `tag-release.yml` quotes the version and commits only the
  `version` file; `push-release-to-brew.yml` runs `apt-get update` and fails on a failed download;
  `shellcheck.yml` uses `actions/checkout@v4`.
- **Shell sources share one formatting**: `function name() {` declarations and `##` comments.

### Fixed

- **`roll env up` on macOS no longer rebuilds a working Mutagen sync.** The connected check matched
  Mutagen's pre-0.18 wording, so every `up` and `start` terminated the session and waited for a full
  rescan. It now reads the session through `mutagen sync list --template` and rebuilds only a
  missing, disconnected or stale session; a paused one is resumed. A warm `roll env up` on a
  `magento2` project went from 13.4 s to 1.7 s. (README M14)
- **A second configuration load in one process no longer replaces pinned versions with the legacy
  defaults.** `roll env --help` (and the same for `db`, `redis` and `copytocontainer`) printed an
  advisory recommending older versions than the project pins. A repeat load of the same project is
  now a no-op, and a deliberate reload, such as after a restore rewrote `.env.roll`, resets the
  loader first. (Code review #3)
- **A sub-stack's symlinked `.env.roll` resolves from the link's directory.** From two levels below a
  sub-stack, roll found the sub-stack instead of the parent project. (Code review #4)
- **`roll restore --force` no longer empties a volume when the restore fails.** An existing volume is
  restored into a temporary volume and replaced only once its archive has been extracted in full,
  an encrypted backup's passphrase is checked before the environment is stopped, and gpg,
  decompressor and tar errors are shown. A restore needs room for a second copy of the largest
  volume while it runs. (Code review #1)
- **`--compression=xz` and `--compression=lz4` work.** The helper container has neither tool, so every
  volume failed while the backup still reported success. (Code review #7)
- **A volume that fails to back up stops the backup**, which removes the incomplete backup and exits 1
  instead of writing an archive with empty volume files.
- **`roll restore <id>` restores that backup, and `roll restore-full <archive> <dir>` works.** The id
  was ignored and the latest backup restored; the documented `restore-full` form always printed its
  usage error. An unknown id prints "Backup not found". (Code review #13)
- **`.roll/roll-env.yml` is restored to `.roll/`** instead of the project root; older backups are
  mapped the same way.
- **Restore no longer signs a certificate literally named `*.<domain>`**, and signs `<domain>` only
  when its certificate is missing, expires within 30 days or was signed by another CA, so a restore
  no longer restarts Traefik every time. (Code review #15)
- **`roll duplicate` keeps every store's own host.** It replaces the source domain inside each
  `web/%url%` value in every scope (and in `app/etc/env.php`, Magento 1 and WordPress likewise)
  instead of setting every base URL to one value, and waits for the copy's database instead of
  sleeping a fixed 5 seconds. (Code review #9)
- **`roll duplicate` rejects an invalid name before copying anything**, with the same rule as
  `ROLL_ENV_NAME`. (Code review #6)
- **`roll duplicate` without rsync no longer copies the parent directory**; it falls back to tar with
  the same exclusions. (Code review #14)
- **`roll env up` for the `local` type exits 0 on macOS.** The SSH-agent socket fix-up targeted a
  php-fpm container the type does not have. (Code review #12)
- **`roll copytocontainer` no longer fails after the copy outside `magento2`**: it runs `fixowns` and
  `fixperms` only where those commands exist.
- **`roll magento2-init <name> --help` shows the help** instead of creating the project, and its
  summary names the OpenSearch URL for 2.4.8 and later.
- **Image tag lists expire again.** The cached registry tag lists are refreshed after
  `ROLL_TAG_CACHE_TTL` minutes (60 by default).
- **`roll composer --notty` works**; the option was passed on to Composer, which rejected it.
- **Linux projects pass an empty Xdebug connect-back host to nginx** instead of the two-character
  string `''`.
- **`bin/roll` matches only a literal `../` when it resolves its own symlink**, so an install path
  whose top directory has a one-letter name resolves.
- **Smaller fixes:** `roll config validate` shows the conflicts it reports; `roll config` with no
  sub-command no longer starts a second `roll` from `PATH`; `isOnline` probes the registry
  `ROLL_IMAGE_REPOSITORY` points at; `roll registry` prints filters literally; `roll env doctor`
  checks the browsersync ports on php-fpm; `roll env describe` lists dragonfly, mongodb, elasticvue,
  selenium and allure; `roll vnc` rejects a non-numeric index; `roll theme` ignores `node_modules`;
  `roll setup-grunt` works from any subdirectory and on Linux ARM; `roll fixowns` and
  `roll fixperms` treat dash-leading paths as paths; Laravel no longer mounts `ssl/certs` twice.

### Added

- **Docker-free smoke checks for the configuration loader**: pins survive a second load, a reset
  reload picks up a rewritten `.env.roll`, a version set only in the global file counts as unpinned,
  the `magento2` type defaults never override an explicit `0`, and a relative `.env.roll` symlink
  resolves from its directory. (Code review #11)
- **An opt-in backup/restore round trip in CI** (`.github/workflows/backup-roundtrip.yml`,
  `.github/scripts/backup-roundtrip.sh`): every compression format, an encrypted backup with a wrong
  and a right passphrase, and a restore into removed volumes, against a throwaway environment. Runs
  on demand and for pull requests that touch the backup commands. (Code review #11)
- **`roll install --regenerate-ca`**, see Security.

## [0.8.7](https://github.com/epartment/rolldev/releases/tag/0.8.7) — 2026-11-10

### Added

- **Valkey service.** `ROLL_VALKEY=1` with `VALKEY_VERSION` runs
  `ghcr.io/epartment/roll/valkey:${VALKEY_VERSION}` (`environments/includes/valkey.base.yml`). Like
  Dragonfly it runs as the `redis` service, so existing `app/etc/env.php` files keep connecting to
  `redis:6379` and `roll redis` keeps working (it calls `valkey-cli`); `valkey` resolves as a
  network alias. Data lives in its own `valkey` volume. `roll backup valkey`,
  `roll restore --services=valkey`, `roll describe`, `roll config versions valkey` and the version
  pin check all know about it. Adobe lists Valkey instead of Redis from Magento 2.4.8, so
  `roll magento2-init` now configures Valkey 9 for 2.4.9 and Valkey 8 for 2.4.8 (it wrote Redis
  8.0 for both before). It adds the Valkey lines when the project's `init.env` template is a
  custom one from `~/.roll/environments` or `.roll/environments` that predates them, instead of
  switching Redis off and leaving no store running.

### Changed

- **At most one of `ROLL_REDIS`, `ROLL_DRAGONFLY` and `ROLL_VALKEY` may be on.** `roll env` and
  `roll config conflicts` refuse two or more. Switching Dragonfly or Valkey on is now enough by
  itself: when `.env.roll` does not set `ROLL_REDIS`, it derives as 0 instead of the default 1.
  Before, `ROLL_DRAGONFLY=1` without an explicit `ROLL_REDIS=0` made every `roll env` command fail
  with the collision error.

### Fixed

- **`roll restore` and `roll pull` no longer litter the project with `*.backup.<epoch>` files.**
  Before overwriting `.env.roll`, `app/etc/env.php`, `auth.json`, `composer.json` or
  `composer.lock` with the archived copy, the restore saved the old file beside it, so every pull
  whose files differed from the build server's left another copy in the project root and `app/etc`
  (1.3 MB per `composer.lock`, credentials in `env.php` and `auth.json`), usually hidden by the
  project's `.gitignore`. The restore now overwrites without a copy: tracked files come back with
  `git checkout`, and after a pull the archived `env.php` and `auth.json` are the ones wanted.
- **A failed decryption no longer empties `env.php` or `auth.json`.** Encrypted configuration was
  decrypted straight into the target, which the shell truncates before gpg runs, so a wrong
  passphrase or a damaged archive left an empty file. It now decrypts into a temporary file and
  writes the target only on success.
- **RedisInsight's preset connection reaches the store.** It pointed at `<env>-redis`, a container
  hostname only the Redis fragment sets, so it did not resolve when Dragonfly or Valkey ran the
  service; it now uses the service name `redis`.

## [0.8.6](https://github.com/epartment/rolldev/releases/tag/0.8.6) — 2026-10-27

### Fixed

- **`roll restore --force` works on a stopped environment.** The restore only ran `roll env down`
  when one of the environment's containers was running. Docker refuses to remove a volume that any
  container references, stopped ones included, so a stopped environment kept every volume in use
  and the restore died on the first one. `stopEnvironment` in `utils/backup.sh` now takes the
  environment down whenever it has containers, running or stopped, and passes `--remove-orphans`,
  so containers of services the current `.env.roll` no longer enables are removed as well; volumes
  are kept. `roll restore-full` shares the change.
- **A volume `roll restore --force` cannot remove now stops the restore with a reason.** The
  `docker volume rm` result was never checked, so under roll's errexit the restore ended right after
  `Removing existing volume: …` with exit 1 and no error message. It now prints Docker's error and
  the containers still holding the volume, then exits 1 without writing into it. Volumes restored
  earlier in the same run keep their new contents.
- **`roll restore --dry-run` no longer stops the environment.** `stopEnvironment` ran `roll env
  down` before any dry-run check, so a preview of a running environment took it down. It now only
  reports that the environment would be stopped; `roll restore-full --dry-run` shares the change.

## [0.8.5](https://github.com/epartment/rolldev/releases/tag/0.8.5) — 2026-10-07

### Added

- **`roll shutdown` takes down everything for the end of the day.** It runs `roll env down` in
  every environment that has a running container, found through the Compose project labels on the
  containers, and then `roll svc down`. Volumes are kept. An environment whose `.env.roll` no longer
  carries the name it was started under is left running and reported, because `roll env down` in
  that directory would target a different Compose project, and so is one whose project directory or
  `.env.roll` has gone (recognised by its `dev.roll.environment.name` network label); the command
  then exits non-zero, as it does when any step fails.
- **Superseded images are cleaned up, by hand and automatically.** A pull that finds a newer build
  of a tag leaves the previous image behind untagged, and nothing ever removed it, so hosts
  pulling the rebuilt images filled up. `roll image-cleanup` removes those superseded images and
  every tagged image no container uses; an environment that is only down has no containers, so it
  downloads its images again on its next `up`. The superseded half also runs automatically after
  `roll svc pull|up` and `roll env pull|up` (`ROLL_IMAGE_AUTO_CLEANUP=0` turns that off); unused
  images are never removed automatically, so a `roll shutdown` does not cause re-downloads and
  parallel builds cannot delete each other's freshly pulled images. A tag a
  container was created from counts as used even when the tag has since moved to a newer image, so
  a freshly pulled image is not deleted before its environment's next `up`. Only images roll runs
  are touched — `ROLL_IMAGE_REPOSITORY` plus the third-party images named in roll's compose files,
  ignoring any name in a user override that is only an interpolation — and removal never forces, so
  Docker keeps any image a container still uses. On Docker's containerd image store a superseded
  image keeps no name, so roll records its image IDs in `~/.roll/tmp/roll-image-ids` before every
  pull and recognises superseded images from that ledger on either store.

### Fixed

- **`roll db import < dump.sql` executes the dump again.** Since 0.8.0 it exited 0 having run
  nothing. The MariaDB 11 client probe (`resolveDbBinary` in `commands/db.cmd`) ran
  `roll env exec -T db sh -c 'command -v …'` with the caller's stdin, and `exec -T` forwards stdin
  into the container, so the probe drained the dump and the real client read an empty stream. The
  exit code gave no sign of it; only the missing rows did. The probe now reads from `/dev/null`.
  The same drain hit `roll db connect < file.sql` and `echo … | roll db connect`, which are fixed
  by the same change.
- **`roll db connect` no longer requests a TTY when stdin is not one.** It passes `-T` to
  `roll env exec` unless stdin is a terminal, so piped and scripted use no longer depends on
  `docker compose exec` detecting the missing terminal on its own. An interactive session still
  gets a TTY.

## [0.8.4](https://github.com/epartment/rolldev/releases/tag/0.8.4) — 2026-09-17

### Added

- **`ROLL_ADVISORIES=0` silences setup advice for unattended runs.** RollDev's output mixes two
  things: advice about how the host or project is *configured* (an unpinned service version, an
  unrecognised configuration key) and warnings about what *happened* during a run. Only the first
  is now routed through a new `advisory()`, and only the first can be switched off. A build server
  can neither fix that advice nor edit the shared `.env.roll` it concerns, while the developer on
  the same project still sees it in full — and the warnings a report exists to capture, such as a
  database volume written by a different engine or a dump containing no schema files, are never
  suppressed. The key is registered in the config schema as `boolean:optional` so it is not itself
  reported as unknown, and so `setConfigDefault()` cannot export a default over a value the caller
  supplied. Deliberately not usable as a project setting: a committed `.env.roll` must not be able
  to hide this advice from everyone else working on that project.
  See [Unattended operation](docs/configuration/unattended-operation.md).

## [0.8.3](https://github.com/epartment/rolldev/releases/tag/0.8.3) — 2026-09-17

### Changed

- **`pull` joins `ROLL_CMD_ANYARGS`**, so flags reach it instead of being rejected by roll's own
  parser (`roll pull --format json` previously died with `ERROR: Unsupported flag --format`). As
  for every command on that list, roll's parse loop now stops at the first dash-prefixed argument
  and forwards the rest, which means `pull` is responsible for rendering its own `-h`/`--help`.

### Fixed

- **`roll theme all` no longer exits 0 in silence when there is nothing to build.** Both discovery
  lists empty made every loop in `buildAll` a no-op, so the command printed not one line and
  returned success — a project with no Gulp/Yarn theme build was indistinguishable from a
  successful build. It now reports `No themes found - ...` and exits 1, matching what the
  interactive branch already did for the same condition. Unattended builds were the visible cost:
  they recorded an empty `pub/static` with no output explaining why.

## [0.8.2](https://github.com/epartment/rolldev/releases/tag/0.8.2) — 2026-09-16

### Added

- **`roll env doctor --ignore-services=<a,b>`** — skip every check belonging to the named
  compose/roll services, for a host where a check cannot apply rather than to silence a real
  problem. One name covers all of that service's checks, so `elasticsearch` skips both the cluster
  health probe and the write probe. Skipped checks are still listed, as `SKIP` (`"ok": null` in
  `--format json`, so a consumer can tell a pass from something not looked at), and never fail the
  run; the human footer says how many were skipped. A name that matches nothing in the environment
  is not an error, so one fixed invocation works across projects running different services.
  Without it, doctor cannot be used unattended on a headless build host: the search engine is
  probed through traefik on the project domain, which such a host does not run, and nginx fails its
  healthcheck until the application has a page to serve — neither says anything about whether the
  environment is fit to build.

## [0.8.1](https://github.com/epartment/rolldev/releases/tag/0.8.1) — 2026-09-03

### Added

- **`roll config version` — change a service version interactively.** Prompts for the service, then
  for one of the versions that service's image actually has, and writes the pin into `.env.roll`
  after taking a timestamped backup. The version list is read from the registry the environment
  pulls from (`$ROLL_IMAGE_REPOSITORY`, `ghcr.io/epartment/roll` by default) over the Docker
  Registry v2 API and cached for an hour, so it cannot drift from what is publishable. Supplying
  both arguments (`roll config version php 8.3`) skips the prompts, and with no terminal the prompt
  fails naming that form rather than hanging.
- **`roll config versions`** — the version this project pins for every service, with the key that
  holds it and whether the service is enabled. With a service name it lists that service's
  published versions, one per line on stdout, for scripting.

### Changed

- **`roll config set` no longer edits `.env.roll` with `sed`.** Both it and the new version picker
  go through one writer, which rewrites an existing pin in place, replaces a commented-out one
  rather than appending a second line, and passes the value through no pattern expansion — so a
  value containing `/` or `&` is written literally instead of corrupting the line. The reported
  backup path is now the file that was actually created; it was recomputed from a second `date`
  call, so it named a non-existent path whenever the two landed in different seconds.

- **`roll --help` no longer prints the ASCII-art banner.** The usage output now opens on the
  version line.

### Fixed

- **`roll --help` and `roll usage` printed the whole help twice.** `commands/usage.help` echoed
  `ROLL_USAGE` itself and `commands/usage.cmd` echoed it again after sourcing the file. A `.help`
  file only defines `ROLL_USAGE`; rendering belongs to `usage.cmd`. The same stray echo was removed
  from `commands/magento2-init.help`.

## [0.8.0](https://github.com/epartment/rolldev/releases/tag/0.8.0) — 2026-09-03

The 0.8.0 development work. Two changes need reading before upgrading — unpinned service versions
now warn (and become an error in 0.9.0), and gum becomes a dependency. Both are covered in
[RELEASE-NOTES-0.8.0.md](RELEASE-NOTES-0.8.0.md).

### Added

- `roll env doctor` — seventeen checks over Docker, containers, ports, search engine and disk, with
  `--format json` and an exit code you can gate on.
- `--format json` on `roll status`, `roll env describe`, `roll registry list` and `roll env doctor`.
  No ANSI, no credentials, values escaped.
- `roll has-command <name>` — exit 0/1, no output, for feature detection in scripts.
- `roll env up --wait`, backed by new healthchecks for db, redis, elasticsearch, opensearch,
  rabbitmq, varnish and nginx. The search engines are probed through `/_cluster/health` rather than a
  port, because those containers can hold a port open while the cluster inside them is dead.
- `roll env sh <service> '<command>'` — runs through `sh -c` inside the container, so redirects and
  pipes apply there rather than on the host.
- `roll config check-pins` and `roll config fix-pins` for the version-pin migration.
- `roll myloader --normalize-source-ddl` — strips the `ENCRYPTION` table option and remaps
  `utf8mb4_0900_*` collations so a MySQL 8 dump loads into MariaDB. Without the flag, a failed run
  now names the cause instead of reporting `Trace/breakpoint trap`.
- `ROLL_PUBLISH_PORTS=0` runs an environment without publishing host ports, for hosts running many
  environments at once. `ROLL_BROWSERSYNC=1` publishing ports on php-fpm was a known cause of
  "port is already allocated" that no `.roll/roll-env.yml` override could fix.
- `ELASTICSEARCH_JAVA_OPTS` / `OPENSEARCH_JAVA_OPTS` replace the hardcoded 512MB search-engine heap.
- `ROLL_ENV_INIT_FORCE=1` lets `roll env-init` overwrite an existing `.env.roll` non-interactively.
- `copyfromcontainer`, `copytocontainer`, `magento2/theme` and `convert` moved in from the internal
  command pack, each with its outstanding bugs fixed in transit: `copytocontainer --all` was
  unreachable and `copytocontainer <folder>` copied the whole project root into the destination,
  `copyfromcontainer --realpath` tested a container path against the host filesystem and built a
  destination whose parent never existed, theme discovery was relative to the working directory and
  only ever examined the first theme, the Gulp-or-Yarn choice is now made per theme so mixed
  projects build correctly, and `convert` overwrote `ELASTICSEARCH_VERSION` with a hardcoded value
  and wrote a `ROLL_NO_STATIC_CACHING` key no schema defines — it now translates that legacy
  negative-form value into `ROLL_MAGENTO_STATIC_CACHING`.
- `roll registry list` now carries real descriptions and categories, from `@description:` and
  `@category:` headers in the help files.
- Documentation: [driving RollDev from a script](docs/machine-interface.md), service version pins,
  unattended operation, and the `doctor` command.

### Changed

- **Unpinned service versions now warn**, and will be an error in 0.9.0. The fallback is the version
  the project was already running, so nothing changes behaviour today. A version set in global config
  (`~/.roll/.env`) counts as unpinned: it is not in the repository, so a colleague without that line
  still resolves a different image. `fix-pins` writes the inherited value in that case, not
  RollDev's built-in default.
- **gum is a dependency** for interactive prompts. Every prompt is also reachable by flag,
  environment variable or positional argument, so scripted use works without it, and `roll install`
  warns rather than failing when it is missing.
- Every prompt now resolves flag/env first, uses gum only on a terminal, and otherwise fails naming
  the flag that would have answered it — an unattended run can no longer hang on a prompt.
- `roll env-init` validates the environment name against Compose's project-name rules at creation,
  instead of letting it fail later.
- `roll tableplus` is now a RollDev command in its own right, with Setapp-aware discovery and a
  clear message on Linux rather than an obscure failure.
- `dialog` is no longer used anywhere.

### Fixed

- **`magento2` environments came up without Varnish, a search engine or RabbitMQ** unless the
  toggles were spelled out. The environment-type defaults ran after the schema defaults had already
  filled those variables in, so every `${VAR:-1}` deriving them was unreachable.
- **A restored volume came back owned by root, so Elasticsearch could not start.** `roll restore`
  creates each volume with `docker volume create` and then extracts into it as root with
  `--strip-components=1`, which discards the archive's top-level entry — the only one carrying the
  data directory's own ownership. Docker's copy-up did not compensate, because it fires only for an
  empty volume and the restore populates this one before any service mounts it. Services that start
  as root chown their data directory themselves; Elasticsearch and OpenSearch run as uid 1000 and
  died at boot with `AccessDeniedException: .../data/.es_temp_file` while the restore reported
  success. The owner is now derived from the restored content after each extraction.
- `roll db` works against MariaDB 11, which ships only `mariadb-dump`/`mariadb`.
- `roll registry categories` no longer dies on macOS — bash 4 syntax under a bash 3.2 shell.
- `roll backup --help` and `roll status --help` no longer exit 2 on macOS. bash 3.2 mis-parses a lone
  apostrophe inside a heredoc nested in `$( )`; Ubuntu-only CI could not see it.
- `roll db/env/redis/svc/restore/restore-full/duplicate --help` no longer fork until killed. Those
  commands take arbitrary flags, so roll hands `--help` to them directly, and each re-invoked itself.
- `roll redis --help` was unreachable rather than recursive, and now renders.
- `roll restore` with no backups reports it instead of dying on an internal error.
- `roll env up` no longer does a redundant compose pass every time: the network-existence check was
  single-quoted, so the command substitution inside it never ran and the filter never matched.
- `roll env describe` back to ~1s from ~9s, and it no longer builds container names by string
  concatenation, which broke whenever Compose named them differently. Same fix in `roll vnc`.
- `roll fixowns` and `roll fixperms` accept more than one path.
- `isOnline` no longer always reports offline on Linux — `ping -t` is a timeout on BSD and a TTL on
  GNU — so `roll svc up` refreshes images there.
- WSL environments get the `.linux.yml` compose fragments.
- The Portainer and Startpage service defaults are read from configuration rather than from literals
  that disagreed with the schema.
- An unsupported Linux distribution now warns with the CA path instead of silently skipping the
  trust-store step during `roll install`.
- `roll env-init x vuejs` produces a valid project; the `vuejs` and `local` types had no `init.env`.
- `box` no longer aborts under `set -u` on bash 4.4 and later: it declared its width variable
  without initialising it, and those versions apply `set -u` inside arithmetic contexts where bash
  3.2 substitutes 0. Only reachable from a caller that sets `-u`, which is why it surfaced in the
  prompt harness rather than in `roll` itself.

### Security

- The TablePlus connection URI, which carries the database password, is no longer passed as a
  process argument where anything able to read `ps` could see it.
- The ssh-agent socket is `chmod 600` and owned by `www-data`, rather than `chmod 777`, and the
  fixup only runs when there is an agent socket to fix.
- Traefik's docker socket is mounted read-only.
- Six `eval "$(cat ~/.roll/.env …)"` sites are replaced with schema-validated config loading.
- `--format json` output carries no credentials, and values are escaped rather than concatenated.

### Internal

- ShellCheck runs on macOS as well as Ubuntu, over `commands/**`, the help files, `utils/` and the
  CI scripts, and passes on both. The Ubuntu leg had been red for most of the cycle: Ubuntu ships
  ShellCheck 0.9.0, which reports four findings (SC2002, SC2015, SC2236) that the 0.11.0 on macOS
  no longer raises, so a green local run said nothing about CI. Those four are fixed in code rather
  than silenced in `.shellcheckrc`.
- A smoke suite runs on both platforms: the Docker-free command set, a prompt-contract harness, and
  a parse check that catches the bash 3.2 heredoc trap and any command re-invoking its own help.
- New shared libraries: `utils/interact.sh` (prompts and styled output), `utils/backup.sh` (the
  backup/restore/duplicate primitives, replacing eleven byte-identical copies) and
  `utils/magento2-init.sh` (re-runnable install phases). `restore-full` is now `restore
  --include-source` with the old name kept as an alias, so existing scripts keep working; those two
  files drop from 2 087 lines to 625.

### Known issue

- A restored Elasticsearch volume comes back unwritable — the volume root is owned by uid 0 while the
  image runs as uid 1000 — so the service will not start after `roll restore`. The database restores
  correctly. This predates the release; it is newly visible because `env up --wait` and the
  healthchecks now catch it, where `env up` previously returned success.

## [0.7.2](https://github.com/epartment/rolldev/releases/tag/0.7.2) — 2026-08-31

> - Fixes for Linux CMD

- Linux cmd fixes and added feature request list

## [0.7.1](https://github.com/epartment/rolldev/releases/tag/0.7.1) — 2026-08-28

> - Generalized the backup command by adding a directory path argument

- Address review feedback on the backup output flags
- Fix infinite recursion in roll backup --help
- Add --output-dir, --archive-name and --keep-dir to roll backup
- Made some fixes for the restore commands related to the search containers

## [0.7.0.5](https://github.com/epartment/rolldev/releases/tag/0.7.0.5) — 2026-07-02

> - Made changes to how params are passed to myloader in the wrapper command

## [0.7.0.4](https://github.com/epartment/rolldev/releases/tag/0.7.0.4) — 2026-06-26

> - My dumper fixes

- Added epartment-init to allow any argument for mydumper support
- Fixes for my dumper

## [0.7.0.3](https://github.com/epartment/rolldev/releases/tag/0.7.0.3) — 2026-06-04

> - Added support for mydumper and myloader

- Added a CLAUDE.md

## [0.7.0.2](https://github.com/epartment/rolldev/releases/tag/0.7.0.2) — 2026-04-29

> Changed fallback NGINX version to one thats being build

- Updated the default NGINX version to a supported version (1.27)

## [0.7.0.1](https://github.com/epartment/rolldev/releases/tag/0.7.0.1) — 2026-04-21

> Changed an image repo path to epartment repo

## [0.7.0.0](https://github.com/epartment/rolldev/releases/tag/0.7.0.0) — 2026-04-20

> Updated the Epartment roll with the latest changes from dockergiant/rolldev

- Updated README.md
- update: simplify archive extraction for cross-platform compatibility in restore commands
- update: improve logging in restore/restore-full commands for better process visibility
- add: enhance Magento multi-store support with extended docs, `multistore` usage details, and example setups
- update: refine Traefik rules for host matching v3 and add Traefik configuration regeneration in restore commands v3
- add: automated SSL certificate signing for environment domains in restore and restore-full commands
- update: remove Traefik version pinning in docker-compose and fix indentation in svc.cmd for traefik v3
- add: verbose logging support for restore and restore-full commands + fix issue with restoring full backup for first time
- fix: handle help flag to properly support commands with arguments
- add: describe subcommand to env.cmd and enhance multistore documentation with improved clarity and structure
- add: describe command to display RollDev environment details, including service status, URLs, and configurations
- add: multistore command for managing Magento multi-store configurations with automated config generation and SSL support
- update: refine New Relic PHP agent documentation and add environment configuration support
- add: documentation for enabling New Relic monitoring with configuration examples and troubleshooting steps
- remove: Blackfire profiling documentation from roll-docker-stack
- add: New Relic monitoring configuration to all environment init files
- fix: handle empty projectNetworkList in status.cmd to avoid errors
- Update README
- update: switch elasticvue to official image and adjust configuration
- fix: resolve Magento 2.4.8+ 2FA configuration bug in magento2-init
- add comprehensive README to roll-docker-stack with installation steps, feature overview, supported environments, and contribution guide
- add RedisInsight support to roll-docker-stack with configuration, environment updates, and service definition
- add extensive documentation for magento2-init command, including a quick reference guide, usage examples, compatibility matrix, and troubleshooting steps
- add magento2-init command for project initialization with dynamic configuration and compatibility checks
- add magento2-init command, improve usage loading with dynamic paths, and enhance global/environment-specific config handling
- add restore-full command to ROLL_CMD_ANYARGS list
- improve backup ID extraction logic to handle warnings in command output
- use passphrase-fd for gpg decryption to handle password escaping and add support for multiple archive formats
- remove redundant exclude patterns from backup command
- Fix restore-full argument handling
- Require explicit archive path for restore-full
- Fix last network lookup in status command
- Fix status command for macOS compatibility
- Show running services in status
- docs: add decrypt examples for restore-full
- add duplication docs
- fixed issues with backup and restoring + full duplication command working
- Add shellcheck workflow
- Fix comment typo
- Fix mongodb env vars
- docs: fix typo in redis usage
- Fix parsing newline in status and correct install doc url
- Add environment duplication command
- fix in parameters in printf
- fixes in backup / restore commands
- fix encryption for backups
- fix issue with user permissions
- update backup and restore commands docs
- update backup and restore commands
- update to new workflows
- added docs for new registry system
- Added new system for better command registry and auto discovery on many places
- Added help files of version and install commands
- Refactored config loading with more dynamic loading of config files
- Enable manually run build documentation in github actions

## [0.6.3.1](https://github.com/epartment/rolldev/releases/tag/0.6.3.1) — 2026-02-23

> - Fixed a bash error handling issue with the code change

## [0.6.3](https://github.com/epartment/rolldev/releases/tag/0.6.3) — 2026-02-23

> - Added a check to make sure tput is available before setting its values to prevent error when run by cron

## [0.6.2](https://github.com/epartment/rolldev/releases/tag/0.6.2) — 2025-08-14

- remove xdebug mode env
- enable trace and profiler

## [0.6.1](https://github.com/epartment/rolldev/releases/tag/0.6.1) — 2025-07-03

- Updated base versions of the packages

## [0.6.0](https://github.com/epartment/rolldev/releases/tag/0.6.0) — 2025-07-03

- Updated actions
- Version 0.6.0 for moving images to ghcr.io/epartment/roll
- opensearch opts
- Updated default versions of packages for new Magento and Laravel projects

## [0.4.3](https://github.com/epartment/rolldev/releases/tag/0.4.3) — 2024-12-16

- ssh-agent perms and host key mount
- fix compose
- fix: darwin ssh agent

## [0.4.2](https://github.com/epartment/rolldev/releases/tag/0.4.2) — 2024-12-03

- fix compose

## [0.4.1](https://github.com/epartment/rolldev/releases/tag/0.4.1) — 2024-12-02

_No changes recorded beyond the tag itself._

## [0.4.0](https://github.com/epartment/rolldev/releases/tag/0.4.0) — 2024-12-02

> Made improvements in the debug agent and known_host forwarding

- fix: darwin ssh agent
- set correct xdebug modes

## [0.3.0](https://github.com/epartment/rolldev/releases/tag/0.3.0) — 2024-09-19

> Added support for forwarding SSH agents to Roll Shell

- Added support for forwarding SSH agent to roll shell

## [0.2.6.6](https://github.com/epartment/rolldev/releases/tag/0.2.6.6) — 2024-08-26

- Replace dockergiant with epartment
- Update svc.cmd
- Update env.cmd
- Renamed dockergiant references to Epartment

## [0.2.6.5](https://github.com/epartment/rolldev/releases/tag/0.2.6.5) — 2024-05-22  *(tag only, no GitHub release)*

- correct permissions when restoring a build

## [0.2.6.4](https://github.com/epartment/rolldev/releases/tag/0.2.6.4) — 2024-05-06  *(tag only, no GitHub release)*

- Remove version: from docker-compose.yml: https://github.com/docker/compose/issues/11628

## [0.2.6.3](https://github.com/epartment/rolldev/releases/tag/0.2.6.3) — 2024-04-25  *(tag only, no GitHub release)*

- Remove version: from docker-compose.yml: https://github.com/docker/compose/issues/11628
- minor bugfix asking for tty when its not available
- removed unused variables

## [0.2.6.2](https://github.com/epartment/rolldev/releases/tag/0.2.6.2) — 2024-04-18  *(tag only, no GitHub release)*

- set id_field_data to enabled which is disabled by default from Elasticsearch 8

## [0.2.6.1](https://github.com/epartment/rolldev/releases/tag/0.2.6.1) — 2024-04-10  *(tag only, no GitHub release)*

- Refactored the auto login script with checks if 2fa module is installed or not

## [0.2.6](https://github.com/epartment/rolldev/releases/tag/0.2.6) — 2024-04-09  *(tag only, no GitHub release)*

- Fix auto login command
- Added magento 2 auto admin login feature
- Refactor init env for akeneo environment type
- Add Akeneo environment type to docs.
- Fix python TFA SECRET generating in docs

## [0.2.4](https://github.com/epartment/rolldev/releases/tag/0.2.4) — 2024-03-27  *(tag only, no GitHub release)*

- Added MongoDB
- fix magento2 admin user creation script in documentation

## [0.2.3](https://github.com/epartment/rolldev/releases/tag/0.2.3) — 2024-03-06  *(tag only, no GitHub release)*

- add doc for setup varnish cache
- Fix online check command
- Make browsersync command work with ssl in other projects types
- Fix php config mapping in documentation example
- Move browsersync command from magento2 to global comamnds

## [0.2.2](https://github.com/epartment/rolldev/releases/tag/0.2.2) — 2023-10-12  *(tag only, no GitHub release)*

- Fixed issue Unsupported flag on extra parameters on grunt and magento command

## [0.2.1](https://github.com/epartment/rolldev/releases/tag/0.2.1) — 2023-09-12  *(tag only, no GitHub release)*

- Online network events only when active network and custom php ext

## [0.2.0](https://github.com/epartment/rolldev/releases/tag/0.2.0) — 2023-08-31  *(tag only, no GitHub release)*

- change to mailpit

## [0.1.1-beta13](https://github.com/epartment/rolldev/releases/tag/0.1.1-beta13) — 2023-07-18  *(tag only, no GitHub release)*

_No changes recorded beyond the tag itself._

## [0.1.0-beta14](https://github.com/epartment/rolldev/releases/tag/0.1.0-beta14) — 2023-08-29  *(tag only, no GitHub release)*

- change to mailpit
- fix project url in status command

## [0.1.0-beta13](https://github.com/epartment/rolldev/releases/tag/0.1.0-beta13) — 2023-07-18  *(tag only, no GitHub release)*

- Add a status command to view all running projects
- Adding Mailhog SMTP configuration documentation
- Remove unavailable command for public
- fix startpage image

## [0.1.0-beta12](https://github.com/epartment/rolldev/releases/tag/0.1.0-beta12) — 2023-05-24  *(tag only, no GitHub release)*

- Add dragonfly db as drop-in replacement of redis

## [0.1.0-beta11](https://github.com/epartment/rolldev/releases/tag/0.1.0-beta11) — 2023-04-24  *(tag only, no GitHub release)*

- add backup and restore commands
- docs change + url change

## [0.1.0-beta10](https://github.com/epartment/rolldev/releases/tag/0.1.0-beta10) — 2023-03-23  *(tag only, no GitHub release)*

- Update tag-release.yml
- error when downing all containers after upgrade fix.

## [0.1.0-beta9](https://github.com/epartment/rolldev/releases/tag/0.1.0-beta9) — 2023-03-22  *(tag only, no GitHub release)*

- added wordpress cli command + usage
- added reclu env help files usage
- change some non existing files and updated usage files
- add magepack cmd
- Small typo fix
- added magepack environment
- removed split files from adobe commerce
- Change some init values for magento 1 and 2
- Added reclu env type commands
- Changed .env to .env.roll
- Fix naming for images.
- fix typo
- Updated init versions
- Fix check installing ssh config for local user
- Moved env type commands to separate folder
- check for ssh config conflict
- Make Portainer and startpage optional
- moved images + added docs
- Cleanup apt files after build
- replace left over alpine builder with debian
- typo
- trigger php build
- update workflows
- fix mcrypt php8.2
- Bump golang from 1.19-alpine to 1.20-alpine in /images/mailhog
- add akeneo env

## [0.1.0-beta8](https://github.com/epartment/rolldev/releases/tag/0.1.0-beta8) — 2023-01-19  *(tag only, no GitHub release)*

- Bump golang from 1.18-alpine to 1.19-alpine in /images/mailhog
- move repo to github
- release new version
- Temporarily switch buildkit, instability github packages.
- Install extra php ext on env up if ROLL_EXTRA_PHP_EXT is defined
- Add ImageMagick and GraphicsMagick
- Install extra php extensions when configured
- start from port 3005
- fix typo
- Dynamic port allocation
- Added browsersync dynamic port option with cli info tool
- added include git env
- Fix gulp + grunt cli + add chrome-sandbox
- ADD chromium
- add PhantomJs
- add phantom
- Fix xdebug loading
- Add more caching
- Small fixes + xdebug hard path
- Added dnsmasq image to workflow
- Updated profiles
- Upgrade envs + seperated some processes
- fix
- Update some configs and github actions
- Fixed node binaries
- update workflows
- small fix in gitlab actions
- Fix not available packages debian
- Fix in github actions
- Temp disable image loading
- Reworked github actions + build pipeline
- Reworked github actions
- roll out php 7.2
- increase query size + retrigger image build
- set default database charset to utf8 as of requirements for typo3
- small fix for already enabled opcache extension
- redis 6.2 dev add
- use elasticsearch old
- fix images
- rebuild test
- add old mariadb version
- add testing data + images
- restore temp user 1000
- update fpm image with user 1000 fix
- refactor project type specific commands & startpage
- fix missing crucial part of routing nginx traffic
- fix owning uid on linux wrong user uid

## [0.1.0-beta7](https://github.com/epartment/rolldev/releases/tag/0.1.0-beta7) — 2022-11-03  *(tag only, no GitHub release)*

- change .env to .env.roll
- add more verbose logging to ownership when starting container
- add legacy php7.1

## [0.1.0-beta6](https://github.com/epartment/rolldev/releases/tag/0.1.0-beta6) — 2022-10-24  *(tag only, no GitHub release)*

- add placeholder for disabling static content on init
- add no static caching nginx conf magento 1
- make nginx template and public path configurable
- add rick to usage section
- typo wordpress
- update ci new versions
- add wordpress type images
- add wordpress ci
- move yarn npm to main and add wordpress image
- small fix + auto update images
- add vuejs project type + other fixes
- add laravel en vuejs nginx configs
- trigger
- fix fixperms command and add clinotty command for argument whitelist
- change xdebug and typo3 env to local
- add option for disabling static content caching
- change context to Development
- make all certs available in fpm container
- add typo3 configuration
- update all to version 3.9 and fix issue var compare
- fix typo
- add npm and node commands
- change order of command execution
- restore caching on files magento 2 config
- fix new line for status command  mutagen
- change xdebug configuration files
- fix build name
- add small start page for service domain
- add little progress to initial sync
- add grunt commands + fix param whitelist rootshell
- update elasticvue automatic resolver name
- update nginx config
- do not delete the production builded elasticvue files

## [0.1.0-beta5](https://github.com/epartment/rolldev/releases/tag/0.1.0-beta5) — 2022-08-22  *(tag only, no GitHub release)*

- new version
- add timeout for slow network building
- change elastichq to elasticvue

## [0.1.0-beta4](https://github.com/epartment/rolldev/releases/tag/0.1.0-beta4) — 2022-08-22  *(tag only, no GitHub release)*

- new version
- Update images + fix xdebug3
- changes to xdebug3 and magento 2 not working
- fix xdebug images not routing to 9000
- temp disable php8.2 because of xdebug 3 pickle bug
- change php compare function
- remove magerun older than php7.2
- make mhsendmail multiarch
- fix php image and add restart command
- updated images
- refactor images and commands
- remove old elastic version
- update elastic images
- change xdebug images
- add corn
- change docker entry point
- add version
- change builds

## [0.1.0-beta3](https://github.com/epartment/rolldev/releases/tag/0.1.0-beta3) — 2022-07-11  *(tag only, no GitHub release)*

- tag version
- xdebug 2 for 7.4 or lower
- change fpm config path
- change default shell to bash
- change alpine to debian cli images
- change typo

## [0.1.0-beta2](https://github.com/epartment/rolldev/releases/tag/0.1.0-beta2) — 2022-07-10  *(tag only, no GitHub release)*

- change in action triggers
- added multiarch version

## [0.1.0-beta1](https://github.com/epartment/rolldev/releases/tag/0.1.0-beta1) — 2022-07-10  *(tag only, no GitHub release)*

- change version
- update tools
- add build tag to buildx
- trigger build
- initial commit
