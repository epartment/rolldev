# Code Standards Review — Bash conventions & language

**Project:** rolldev (the `roll` CLI) · **Reviewed:** 2026-12-18 · **Commit:** `ebafc7b`
**Updated 2026-12-18 against `4aafd48`:** fixed items removed, line numbers refreshed.
**Scope:** `bin/roll`, every `commands/*.cmd|*.help` and `commands/*/*.cmd|*.help`, `utils/*.sh`,
`.github/scripts/*.sh`, `.github/workflows/*.yml`, every compose fragment under `environments/` and `docker/`,
`environments/*/init.env`, `config/traefik/traefik.yml`. Excluded: `docs/` (Sphinx user documentation),
`.claude/`, `.idea/`, and the Markdown files at the root.
**Baseline:** the repository's own rules, which win wherever they speak: the non-negotiables in `CLAUDE.md`
(Bash 3.2; macOS *and* Linux; the `[[ ! ${ROLL_DIR} ]]` sourcing guard; `x=$((x + 1))`, never `((x++))`;
config registered in `initConfigSchema`; messaging helpers instead of raw `echo`), the README
[Conventions](README.md#conventions) section (gate OS logic on `$OSTYPE`/`${ROLL_ENV_SUBT}`, `sed_inplace` instead
of `sed -i`, `.help` files assign `ROLL_USAGE` and never print it, commands on `ROLL_CMD_ANYARGS` never re-invoke
their own `--help`), and `.shellcheckrc`, whose disabled classes (unquoted expansions SC2086/SC2046, SC2155,
SC2162, SC2004, SC2164 and the rest) are treated as deliberately accepted and are **not** reported. Where the
project is silent: English only; no debug leftovers, commented-out or unreachable code; no unnamed magic values
repeated across files; no secrets in argv; quote user-supplied paths and use `--`; one naming style per file; no
copy-paste duplication; comments describe the code as it is, not its history.
**Method:** an exhaustive pattern scan of 100% of the 137 shell files and 73 YAML/env files, then five parallel
reviewers, one per cluster, that between them read every in-scope file in full. Every severe, surprising or
existence claim was checked against the source before inclusion; the claims that failed that check were corrected or
dropped (see Appendix B). This document **only marks issues** — it contains no fixes and no recommendations
of how to resolve them.

**Status:** open. When you fix an item, delete it here in the same change.

> ⚠️ This review covers how the code is written (conventions, consistency, cleanliness, language), not
> whether it behaves correctly. Where a finding has a behavioural side, only the standards angle is recorded
> here.

## Contents

- [How to read this](#how-to-read-this)
- [Cross-cutting themes](#cross-cutting-themes-the-big-picture)
- [Exhaustive automated results](#exhaustive-automated-results-100-coverage)
- [Security-grade standards items](#security-grade-standards-items-verified-against-source)
- [Findings by section](#findings-by-section)
  - [Core dispatch and configuration](#core-dispatch-and-configuration)
  - [Backup, restore and duplicate](#backup-restore-and-duplicate)
  - [Magento 2 tooling and images](#magento-2-tooling-and-images)
  - [Environment and service commands](#environment-and-service-commands)
  - [Help files](#help-files)
  - [CI scripts and workflows](#ci-scripts-and-workflows)
  - [Compose fragments and init.env](#compose-fragments-and-initenv)
- [Appendix A — Language glossary](#appendix-a--language-glossary)
- [Appendix B — Coverage & limitations](#appendix-b--coverage--limitations)

## How to read this

Findings are tagged:

- **[Language]** — non-English text, misspellings and wrong word forms in identifiers, comments and messages.
- **[Standards]** — a deviation from a rule this repository states (CLAUDE.md, README Conventions) or, where it
  states none, from the fallback rules in the baseline above.
- **[Cleanup]** — dead or unreachable code, duplication, stale comments, formatting drift.

Line references are `L<n>` within the file under the heading, or `path:<n>` across files.

## Cross-cutting themes (the big picture)

1. **The messaging-helper rule is now broken in few places.** 15 lines in 7 files still use raw
   `echo`/`echo -e` or `>&2 echo`, none of them an error path: the usage text printed by `commands/usage.cmd` and
   `commands/multistore.cmd`, blank lines in `utils/interact.sh` and `utils/install.sh`, the report rendering in
   `commands/status.cmd`, and the usage and `FAIL:` lines of the two CI scripts. Colour is still produced by
   several mechanisms: raw `\033[…]` escapes in `printf` calls (the helpers in `utils/core.sh`,
   `commands/status.cmd`, `commands/config.cmd`, `commands/registry.cmd`), `tput` in `box()`, and per-file colour
   variables in `commands/describe.cmd`.
2. **A few shell-side `${VAR:-default}` fallbacks still shadow a schema default** — `commands/restore.cmd:183`
   (`ROLL_DB:-1`) and `utils/config.sh:687` (`ROLL_DRAGONFLY:-0`, `ROLL_VALKEY:-0`). Every key the commands read is
   registered in `initConfigSchema`, and no YAML fragment under `environments/` shadows a schema default any more.
3. **Copy-paste remains mostly in the compose fragments and the three service-toggle ladders.** The per-type
   `db.base.yml`, `*.darwin.yml` and `*.mutagen.yml` fragments are copies differing in one literal; the Traefik label
   block, the `php-fpm`/`php-debug` environment lists, the Elasticsearch/OpenSearch and Redis/Valkey fragments repeat
   across files; the service-toggle ladder is maintained separately in `env.cmd`, `doctor.cmd` and `describe.cmd`;
   `env.cmd` and `svc.cmd` share an orchestration skeleton. In each case the divergences hidden in the copies are
   listed below.
4. **Formatting is uniform for shell, not for YAML.** All 334 shell functions are `function f()`, comments are `##`,
   and there are no whitespace-only lines, trailing whitespace or missing final newlines in shell files. Indentation
   still varies by file: 13 files indent by 2 spaces, 30 by 4, 6 mix both. In YAML, 9 fragments start with a blank
   line and 10 lack a final newline.
5. **Help text drifts from the commands in structure, not in options.** Seven help files still run `docker` or a
   nested `roll` while being sourced, the category metadata groups the same "run a tool in php-fpm" shape under four
   categories, and column alignment mixes tabs and spaces in the two usage files.
6. **Unnamed magic values still repeat across files**: `/var/www/html` (13 uses in 6 files) and `www-data`
   (11 uses in 6 files), plus several `:latest` or untagged images in the compose fragments. The registry
   (`ROLL_IMAGE_REPOSITORY_DEFAULT`), the backups path, the helper image and the tunnel host are named once.
7. **Secrets in argv:** none reaches a process list except the documented, warned `open` fallback of
   `openInTablePlus`: see [Security-grade standards items](#security-grade-standards-items-verified-against-source).
8. **No non-English language was found**, and the misspellings the review reported are corrected.

### Standards summary per area

| Area | Files | Raw-echo messages | Schema-shadowing fallbacks | Notable |
|---|---|---|---|---|
| Core (`bin/roll`, `utils/core|env|config|registry|interact|install.sh`, config/registry/install commands) | 14 | 4 | 1 | one-line `ROLL_CMD_ANYARGS`; 135-line `initConfigSchema`; uncalled `boxinfo`; JSON/CSV emitters duplicated |
| Backup / restore / duplicate | 6 | 0 | 1 | `utils/backup.sh` sourced for every command and reading `RESTORE_*`; `docker compose version` probed twice |
| Magento 2 tooling + images | 18 | 3 | 0 | version matrix as a `case`; 90-line functions in `magento2-init.sh`; guard block ×4 |
| Environment / service commands | 33 | 4 | 0 | toggle ladder ×3, env/svc skeleton, snake_case in `describe.cmd` |
| Help files | 62 | 0 files print | — | 7 help files run commands while sourced; category drift |
| CI scripts / workflows | 10 | 4 (usage and `FAIL:` lines) | — | duplicated `paths:` list and Sphinx steps; `set -u` vs `set -eu` |
| Compose fragments / init.env | 58 | — | 0 | db/darwin/mutagen copies, unpinned images |

## Exhaustive automated results (100% coverage)

Detected by pattern over every in-scope file — complete, not sampled.

| Marker | Result |
|---|---|
| Sourcing guard missing from a `.cmd`/`.help`/util file | **0** (all 132 sourced files carry it) |
| `((x++))` / `((x--))` / `let x++` / compound-assignment statements | **0** |
| Bash 4+ constructs (`declare -A`, `${v^}`/`${v,}`, namerefs, `${v@Q}`, `&>>`, `\|&`, `[[ -v`, negative indices) | **0** |
| `mapfile`/`readarray` | 1, guarded by `command -v mapfile` with a `while read` fallback: `commands/status.cmd:45-46` |
| Raw `sed -i` outside `sed_inplace` | **0** (the two `sed -i` calls are the body of `sed_inplace`, `utils/core.sh:238,241`) |
| OS gated on `uname` instead of `$OSTYPE` | **0** (`commands/magento2/setup-grunt.cmd:61` tests the CPU with `uname -m`) |
| `export readonly` (exports but does not make readonly) | **0** |
| Shebang other than `#!/usr/bin/env bash` | **0** |
| Command re-invoking its own `--help` | **0** |
| `.help` file that prints instead of assigning `ROLL_USAGE` | **0** |
| `TODO`/`FIXME`/`HACK`/`XXX` | **0** |
| Debug leftovers (`set -x`, `echo "DEBUG`, `declare -p`) | **0** |
| Password in argv (`-p"$…"`, `--password=$…`, `--passphrase`) | **0** by pattern (gpg reads its passphrase on fd 0); the one database URI with a password in argv is the `open "${uri}"` fallback at `utils/core.sh:272` |
| `eval` | **0** |
| YAML `${VAR:-default}` on a schema key with a default | **0** in `environments/`. The 7 matching fallbacks in `docker/` (`TRAEFIK_LISTEN` ×2 in `docker-compose.yml:6,7`, `ROLL_RESTART_POLICY` ×5) are **not** shadowed: `roll svc` never applies schema defaults |
| Raw `echo` with ANSI escapes or to stderr | 15 lines in 7 files: `commands/status.cmd` 4, `commands/multistore.cmd` 3, `utils/interact.sh` 2, `.github/scripts/smoke.sh` 2, `.github/scripts/backup-roundtrip.sh` 2, `commands/usage.cmd` 1, `utils/install.sh` 1. None is an error message: usage text, blank lines, the report rendering of `status`, and the CI scripts' usage and `FAIL:` lines |
| Non-English words (Dutch wordlist) | **0** |
| Function declaration style | `function f()` 334 · no other form |
| Comment markers | `##` 1,743 lines · `#` 13 lines (`# shellcheck` directives and text inside heredocs) |
| Test brackets | `[[ ]]` 916 lines · `[ ]` 9 lines |
| Indentation step | 2-space files 13 (`bin/roll`, `browsersync`, `convert`, `copytocontainer`, `env-init`, `install`, `sign-certificate`, `usage`, `vnc` `.cmd`, `multistore.help`, `utils/install.sh`, two CI scripts) · 4-space 30 · mixed 2+4 in one file 6 (`config`, `copyfromcontainer`, `env`, `redis`, `sync` `.cmd`, `utils/core.sh`) · tab-indented lines 26 in 2 files, all `<<-` heredoc bodies (`vnc.cmd` 18, `utils/install.sh` 8) |
| Whitespace-only lines / trailing whitespace / missing final newline (shell) | **0** / **0** / **0** |

## Security-grade standards items (verified against source)

Local-development value, recorded for the standards angle only (a secret in argv); the value is not reproduced
here.

- **[Standards]** Database URI with password in argv: `utils/core.sh:272` — the `open "${uri}"` fallback of
  `openInTablePlus`, taken only when `osascript` fails and announced by a warning (the URI is otherwise passed on
  stdin, from `commands/tableplus.cmd:47`).

## Findings by section

### Core dispatch and configuration

*(coverage: read 14 of 14 files in full — `bin/roll`, `utils/core.sh`, `env.sh`, `config.sh`, `registry.sh`,
`interact.sh`, `install.sh`, `commands/install.cmd`, `config.cmd`, `registry.cmd`, `env-init.cmd`, `usage.cmd`,
`version.cmd`, `has-command.cmd`)*

**Systemic**

- **[Standards]** Messaging stream split: `success`/`info`/`warning`/`error` write to stderr, `box`/`boxsuccess`/
  `boxerror` to stdout — `utils/core.sh:9`, `utils/core.sh:81`.
- **[Standards]** Predicate functions with two contracts: `isOnline` answers on stdout (`"true"`/`"false"`),
  `isInteractive`, `isCommandRegistered`, `isFileLoaded`, `isVersionPinned` by exit status — `utils/core.sh:208`,
  `utils/interact.sh:21`, `utils/registry.sh:276`, `utils/config.sh:65`, `:805`.
- **[Cleanup]** Dead code (verified): `boxinfo` (`utils/core.sh:105`) has no caller in this repository.
- **[Cleanup]** Near-twin blocks — the JSON/CSV emitters (`utils/registry.sh:456-502`).

#### `bin/roll`
- **[Cleanup]** L37 — ~400-character hand-maintained `ROLL_CMD_ANYARGS` list on one line, no grouping.

#### `utils/core.sh`
- **[Cleanup]** L231-249 — `sed_inplace` is indented 4 spaces in a 2-space file.

#### `utils/config.sh`
- **[Cleanup]** L77-211 — `initConfigSchema` is 135 lines of ~80 near-identical two-statement lines.
- **[Cleanup]** L725-746 — legacy default versions as string literals in a `case`, a second table next to the schema.

#### `utils/registry.sh`
- **[Cleanup]** L370-411 — `showRegistryStats` counts categories with a hand-rolled unique-value scan over
  parallel arrays.
- **[Cleanup]** L450-511 — `exportCommands` is a 62-line function with three formats inline.

#### `commands/config.cmd`
- **[Cleanup]** L43-385 — one 343-line `case` with nine inline sub-commands; `version` (L252-381) ~130 lines.
- **[Cleanup]** L99-113 — category regexes re-list key names that live in `initConfigSchema`.

#### `commands/registry.cmd`
- **[Cleanup]** L52-78 — JSON assembly duplicates `exportCommands` (`utils/registry.sh:456-485`) with a different
  field set.

#### Clean files
- `commands/version.cmd`

### Backup, restore and duplicate

*(coverage: read 6 of 6 files in full — `utils/backup.sh`, `commands/backup.cmd`, `restore.cmd`,
`restore-full.cmd`, `duplicate.cmd`, `db.cmd`)*

**Systemic**

- **[Standards]** `utils/backup.sh` is sourced for every command (`bin/roll:21`) but most of it is restore-only and
  reads `RESTORE_*` variables owned by `restore.cmd` (L156, L159, L236, L248, L308, L455, L460, L477, L514, L518,
  L570, L591, L607, L625, L692, L731, L735); `logMessage` (L55, L66) hard-codes the quiet/verbose variables of
  three commands.

#### `utils/backup.sh`
- **[Cleanup]** L376 — `docker compose version` label parse duplicated at `commands/backup.cmd:150`.

### Magento 2 tooling and images

*(coverage: read 17 of 17 files in full — `utils/magento2-init.sh`, `utils/images.sh`, `commands/magento2-init.cmd`,
`multistore.cmd`, `image-cleanup.cmd`, every `commands/magento2/*.cmd`, `commands/wordpress/wp.cmd`)*

**Systemic**

- **[Cleanup]** `fixowns`, `fixperms`, `grunt`, `magento` open with the same guard block — L4-10 of each.

#### `utils/magento2-init.sh`
- **[Standards]** L88-139 — the Magento-to-service-version matrix is 20+ literals in a `case`, no named table.
- **[Standards]** L61-152, L222-274, L484-715 — functions that compute and print, or do several jobs
  (`m2initResolveSoftwareVersions` ~90 lines, `m2initCreateAdminUser` ~90 lines).

#### `commands/magento2-init.cmd`
- **[Standards]** L13-51 — all state in unscoped globals shared implicitly with the util functions.

#### `commands/image-cleanup.cmd`
- **[Cleanup]** L31-39 — hand re-implementation of `loadRollConfig`'s global load order (the comment admits it).

#### `commands/magento2/*.cmd`, `commands/wordpress/wp.cmd`
- **[Standards]** `fixowns.cmd:20,25` — two different path roots (`/var/www` default, `/var/www/html/` prefix for
  arguments).
- **[Cleanup]** `theme.cmd:43` — vendor-specific `*Epartment/boilerplate*` pattern in a generic tool.
- **[Standards]** `cache.cmd:1-7` — no `locateEnvPath`/`loadEnvConfig`/env-type check, unlike siblings.

### Environment and service commands

*(coverage: read 32 of 32 files in full — env, doctor, describe, status, svc, shutdown, sync, browsersync,
convert, copyfromcontainer, copytocontainer, add-php-ext, bash, cli, clinotty, cliq, composer, debug, magerun,
node, npm, redis, restart, root, rootnotty, rootshell, shell, sign-certificate, start, stop, tableplus, vnc)*

**Systemic**

- **[Standards]** Report rendering writes raw colour escapes instead of the helpers — `describe.cmd:39-45` defines
  its own colour variables and `status.cmd:116-147` uses raw `\033[…]` escapes and `echo -e`.
- **[Cleanup]** Service-toggle ladders kept separately — `env.cmd:28-101`, `doctor.cmd:314-393`,
  `describe.cmd:212-285`.
- **[Cleanup]** `env.cmd` and `svc.cmd` share an orchestration skeleton (usage guard, `trap '' ERR`, image
  record/cleanup around pull/up, the "always `up -d`" rewrite) — `env.cmd:8-20,154,178`, `svc.cmd:8-20,84,91`.
- **[Cleanup]** Naming drift in `describe.cmd` — snake_case functions (`get_status_text` L62, `print_status` L94,
  `line_top` L107, `data_row` L143, `service_row` L178) beside camelCase (`hasDescribeService` L82) and
  locals, and a one-letter global `W` (L104).
- **[Cleanup]** Generic globals leak into the shell `env.cmd` sources `describe.cmd`/`doctor.cmd` into (`i`, `out`,
  `services`) — `describe.cmd:10,300,308`, `status.cmd:158,200,201,215`, `shutdown.cmd:81`.

#### `commands/doctor.cmd`, `commands/describe.cmd`, `commands/status.cmd`
- **[Cleanup]** `doctor.cmd:310-312` port and container literals (`checkGlobalPort 80 tcp traefik …`);
  L337-398 `checkSearchEngine` does three jobs; function definitions interleaved with top-level state (L163-194).
- **[Cleanup]** `describe.cmd:104-176` — table geometry repeated as literals; L213-287 `service_row "$(get_status_text X)"` ×18.
- **[Cleanup]** `status.cmd:40` — the project name `roll` named here but literal in `shutdown.cmd:57,92`.

#### `commands/shutdown.cmd`, `commands/sync.cmd`, `commands/convert.cmd`
- **[Cleanup]** `shutdown.cmd:38` — explicit `return 0` masks a failed command inside the helper.
- **[Standards]** `sync.cmd:25-26` — an unprompted `brew install` of a third-party tap.
- **[Cleanup]** `convert.cmd:68` — config load after all file mutations, the reverse of every sibling.

#### `commands/copyfromcontainer.cmd`, `commands/magerun.cmd`
- **[Cleanup]** `copyfromcontainer.cmd:38` reads `$1`, L71-74 `ROLL_PARAMS`.
- **[Cleanup]** `magerun.cmd:15` — binary name `mr` literal.

#### Clean files
- `cli.cmd`, `clinotty.cmd`, `root.cmd`, `rootnotty.cmd`, `shell.cmd`, `rootshell.cmd` carry no defect.

### Help files

*(coverage: read 62 of 62 `.help` files in full; option parsers of the matching `.cmd` files cross-checked)*

- **[Standards]** Help files that run commands while being sourced instead of only assigning `ROLL_USAGE`:
  `composer.help:8`, `node.help:8`, `npm.help:8`, `magento2/magento.help:8`, `wordpress/wp.help:8` (nested
  `roll cli`, failing soft), `env.help:8`, `svc.help:6` (`docker compose "$@"`).
- **[Cleanup]** `magento1/usage.help`, `magento2/usage.help`, `wordpress/usage.help` lack the
  `## @description`/`## @category` header every other help file carries (they assign `ENV_TYPE_USAGE`, not
  `ROLL_USAGE`, so the header may be deliberately absent; recorded as an undocumented difference).
- **[Cleanup]** Column alignment: tabs and spaces mixed in `usage.help:26-70` and `magento2/usage.help:11-16`.
- **[Cleanup]** Layout drift: `has-command.help`, `multistore.help` use other section orders than the rest.
- **[Cleanup]** Category metadata: `add-php-ext` is `services`, `composer`/`node`/`npm` `utility`, `magerun`
  `magento2`, `wp` `wordpress` for the same "run a tool in php-fpm" shape; `mydumper`/`myloader` are `database`
  while their directory siblings are `magento2`.
- Checked and consistent: every `@description` starts with a verb and ends with a full stop; every command with a
  `.cmd` appears in `commands/usage.help`.

#### Clean files
- `shell`, `bash`, `cli`, `clinotty`, `cliq`, `root`, `rootnotty`, `rootshell`, `debug`, `magerun`, `redis`,
  `tableplus`, `sign-certificate`, `convert`, `copyfromcontainer`, `copytocontainer`, `image-cleanup`, `shutdown`,
  `status`, `add-php-ext`, `magento2-init` `.help`; `magento2/{cache,fixowns,fixperms,grunt,setup-autologin,setup-grunt,theme}.help`.

### CI scripts and workflows

*(coverage: read 3 of 3 scripts and 5 of 5 workflows in full)*

- **[Cleanup]** Error mode differs between siblings: `set -eu` (`smoke.sh:16`, `test-syntax.sh:9`,
  `backup-roundtrip.sh:20`) vs `set -u` (`test-interact.sh:6`); `.` (`test-interact.sh:9-10`) vs `source`
  (`smoke.sh:116-119`).
- **[Cleanup]** `test-interact.sh:22` — hard-coded `PATH=/usr/bin:/bin`.
- **[Cleanup]** `shellcheck.yml:3-22` — `paths:` list duplicated for `push` and `pull_request`; the workflow is named
  "ShellCheck", triggers on `environments/**` and also runs the smoke suite; L45 file list is a copy of the command
  in CLAUDE.md/README.
- **[Cleanup]** `build-documentation.yml:17-28` vs `pages.yml:40-51` — identical Python/Sphinx steps and hard-coded
  `python-version`; `build-documentation.yml` has no branch filter while `pages.yml` is `main`-only.

### Compose fragments and init.env

*(coverage: read all 46 YAML files under `environments/` and `docker/`, `config/traefik/traefik.yml`, and all 11
`environments/*/init.env` in full)*

**Systemic**

- **[Cleanup]** Per-type `db.base.yml` copies differ only in the default credential string — `laravel`, `symfony`,
  `wordpress`, `akeneo` (`L4-7` each); `magento1`/`magento2`/`typo3` repeat the same `command:` flags. Hidden
  divergence: `shopware/db.base.yml:7-9` uses map-style `environment:` and no credentials.
- **[Cleanup]** `magento1.darwin.yml`, `magento2.darwin.yml`, `shopware.darwin.yml` (L2-15 each) share one shape,
  differing in the media path and `CHOWN_DIR_LIST`; the three `*.mutagen.yml` differ only in their ignore lists.
- **[Cleanup]** Traefik label block repeated in 11 fragments with order drift (`elasticvue.base.yml:6-10` puts
  `rule` before `tls`; `priority` only on some); `varnish.base.yml:5` re-declares the nginx router priority
  `nginx.base.yml:8` sets; `HostRegexp(…) || Host(…)` written in both.
- **[Cleanup]** Unpinned or `:latest` images while service versions elsewhere come from `*_VERSION` variables —
  `docker/docker-compose.yml:4,22,58,68`, `docker/portainer-service.yml:4`, `docker/startpage-service.yml:4`,
  `includes/allure.base.yml:4`, `includes/redisinsight.base.yml:4`, `includes/elasticvue.base.yml:3`;
  `magento2/magento2.tests.base.yml:4` hard-codes `mysql:5.7`.
- **[Cleanup]** `init.env` files repeat the same pins and a 7-line New Relic comment block in 9 of 11 files;
  `local`/`vuejs` use a different layout.
- **[Cleanup]** Formatting drift — leading blank first line in 9 fragments (e.g. `includes/php-fpm.base.yml:1`,
  `magento2/magento2.base.yml:1`), no final newline in 10 (e.g. `akeneo/db.base.yml`, `includes/php-fpm.darwin.yml`,
  `php/php.base.yml`), `volumes:` + `*volumes` block style vs `{ volumes: *volumes }` flow style, the anchor name
  `&volumes` reused in 9 fragments for unrelated content.

#### Files
- **[Cleanup]** `includes/php-fpm.base.yml:23-39` vs L46-63 — `php-fpm` and `php-debug` environment lists identical
  except `PHP_IDE_CONFIG`, while `volumes`/`extra_hosts` already use anchors; the `extra_hosts` pair is defined
  four more times (`selenium.base.yml:5-7`, `magento2.magepack.base.yml:8-10`, `vuejs.base.yml:2-5`).
- **[Cleanup]** `includes/elasticsearch.base.yml:20-27` = `opensearch.base.yml:20-27` (healthcheck and comment);
  divergences inside the twin: `http.cors.*` only for Elasticsearch, `indices.id_field_data.enabled` in the
  OpenSearch base but in a magento2-specific fragment for Elasticsearch.
- **[Cleanup]** `includes/redis.base.yml:5-10` ≈ `valkey.base.yml:14-19`; `dragonfly.base.yml` has no healthcheck;
  volume names mix `dbdata`/`esdata` with `redis`/`valkey` and hyphenated `allure-results`; `mongodb.base.yml:8`
  `MONGO_VERSION` beside `MONGODB_*` (L10-12).
- **[Cleanup]** `includes/browsersync.base.yml:7-8` = `browsersync.noports.base.yml:4-5`; ports 3000/3001 ×6.
- **[Cleanup]** `includes/allure.base.yml:15-17` — map-style env.
- **[Cleanup]** `includes/selenium.base.yml:3` — `hostname: ${ROLL_ENV_NAME}_selenium`, underscore and unquoted,
  where every other fragment uses `"${ROLL_ENV_NAME}-<service>"`.
- **[Cleanup]** `laravel/laravel.base.yml:7-23` ≈ `vuejs/vuejs.base.yml:12-28`.
- **[Cleanup]** `magento2/magento2.tests.base.yml:2-13` — service `tmp-mysql` with hostname `…-mysql`, repeats the
  `db.base.yml` credentials block; `magento2.magepack.darwin.yml:2-3` duplicates `magento2.darwin.yml:3-4`.
- **[Cleanup]** `local/local.base.yml` contains only comments; `wordpress/wordpress.base.yml` is empty;
  `php/php.base.yml:2` defines a placeholder `sample` service.
- **[Cleanup]** `docker/docker-compose.yml:56-63` — service, router and container named `mailhog` running the
  `axllent/mailpit` image; L31 commented-out `log-queries`; `config/traefik/traefik.yml:8` hard-codes network `roll`.
- **[Cleanup]** `magento2/init.env:18` — commented-out `#OPENSEARCH_VERSION=2.19`; `laravel/init.env:8-14` pins
  `MONGO_VERSION` with `ROLL_MONGODB=0`.

#### Clean files
- `includes/networks.base.yml`, `includes/rabbitmq.base.yml`, `akeneo/akeneo.base.yml`,
  `symfony/symfony.base.yml`, `shopware/shopware.base.yml`, `magento2/elasticsearch.base.yml`.

## Appendix A — Language glossary

No non-English words were found in code, comments, messages or configuration. The misspellings and word-form
errors the review reported have all been corrected: no open items.

> Renaming persisted names (configuration keys such as the `ROLL_*` variables, compose service and volume
> names) is a contract across `.env.roll` files, compose fragments and existing Docker volumes, not a
> find-and-replace; this report marks the scope, not a migration.

## Appendix B — Coverage & limitations

- **Exhaustive (100%):** every marker in the [automated results](#exhaustive-automated-results-100-coverage)
  table, over 137 shell files and 73 YAML/env files.
- **Read in full:** every in-scope file, split across five reviewers (core 14, backup 6, Magento 2/images 17,
  environment commands 32, help/CI/compose 62 + 8 + 58). Nothing was sampled; supporting greps covered callers in
  files outside each reviewer's cluster.
- **Verified against source:** every security-grade item and every dead-code and existence claim, among them the
  uncalled `boxinfo` and the `RESTORE_*` reads in `utils/backup.sh`.
- **Claims dropped after verification:**
  - that `${hostname//./\\.}` in `commands/multistore.cmd` expands differently under Bash 3.2 and 5 — both
    3.2.57 and 5.2 print `a\.b\.c`;
  - that `date -Iseconds` is unavailable on macOS BSD `date` — it works on current macOS.
  - The `sha256sum` finding was narrowed: it is present on current macOS and absent only on older releases.
  - That the three env-type `usage.help` fragments lack the shebang and sourcing guard — they carry both; only
    the metadata header is missing.
  - Seven YAML `${VAR:-default}` fallbacks in `docker/` matched the shadowing pattern but are live, because
    `roll svc` loads the global config without applying schema defaults.
- **Not reported by design:** the ShellCheck classes `.shellcheckrc` disables (unquoted expansions, `local x=$(…)`,
  `read` without `-r`, `cd` without `|| exit`, and the rest).
- **Excluded:** `docs/` (user documentation), `.claude/`, `.idea/`, root Markdown files.
- **Not re-derived:** behavioural correctness. Defects whose only angle is behaviour (wrong results, missing
  error paths, unsafe input handling) were noted by the reviewers but are deliberately not listed here.
