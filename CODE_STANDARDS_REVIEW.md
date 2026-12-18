# Code Standards Review — Bash conventions & language

**Project:** rolldev (the `roll` CLI) · **Reviewed:** 2026-12-18 · **Commit:** `ebafc7b`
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
**Method:** an exhaustive pattern scan of 100% of the 134 shell files and 67 YAML/env files, then five parallel
reviewers, one per cluster, that between them read every in-scope file in full. Every severe, surprising or
existence claim was checked against the source before inclusion; the claims that failed that check were corrected or
dropped (see Appendix B). This document **only marks issues** — it contains no fixes and no recommendations
of how to resolve them.

**Status:** open. When you fix an item, delete it here in the same change. The performance-relevant
items (bare `roll` from `PATH` beside `"${ROLL_DIR}/bin/roll"`, repeated `docker ps` calls, help files
that start `roll cli`, nested `roll env ps` lookups) are also part of README finding **M13**, which
holds their measured cost; fix them as part of that work. The `has-command.cmd:16` item is not
redundant at runtime: it is the only registry build in the main shell, because `bin/roll` builds the
first one inside `$(…)` (see M13).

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

1. **The messaging-helper rule is broken widely.** 117 lines in 15 files print user messages with raw
   `echo`/`echo -e "\033[…"` or `>&2 echo`, many on error paths where `error`/`fatal` exist. The worst
   concentration is `utils/magento2-init.sh` (54 lines, errors written to stdout). Three colour mechanisms
   coexist: raw `\033[…]` escapes (~20 call sites), `tput` in `box()`, and per-file colour variables in
   `commands/describe.cmd`. Failure handling has four shapes for the same job — `fatal`, `error` + `exit 1`,
   `warning … && exit 1`, `logMessage ERROR` + `exit 1` — often mixed inside one file.
2. **Config is read outside the schema.** Shell-side `${VAR:-default}` fallbacks on keys that
   `initConfigSchema` already defaults appear in at least 15 command files (e.g. `ROLL_ENV_SHELL_CONTAINER:-php-fpm`
   ×7, `ROLL_IMAGE_REPOSITORY:-…` ×6), and several contradict the schema value (`ROLL_REDIS:-0` against a schema
   default of 1, `ROLL_DRAGONFLY:-1` against 0). Four YAML fallbacks in `environments/` are likewise shadowed by
   schema defaults. Conversely, at least seven keys are read but never registered: `ROLL_ENV_DEBUG_COMMAND`,
   `ROLL_ENV_DEBUG_CONTAINER`, `ROLL_ENV_DEBUG_HOST`, `USE_SHELL`, `ROLL_XDEBUG`, `ROLL_TAG_CACHE_TTL`,
   `ROLL_ENV_INIT_FORCE`.
3. **Copy-paste is the main structural problem.** The thin exec wrappers (`cli`, `clinotty`, `root`, `rootnotty`,
   `shell`, `rootshell`, `debug`) are one template copied with drift; `mydumper`/`myloader` share a verbatim
   ~30-line preamble; the archive-extension probe exists five times and the decompressor map three times across
   the backup cluster; `performRestore`/`performFullRestore` are near-twins; `utils/magento2-init.sh` holds four
   near-identical install-option lists and two near-twin 60-line admin-user scripts; the per-type `db.base.yml`,
   `*.darwin.yml` and `*.mutagen.yml` fragments are copies differing in one literal; the service-toggle ladder is
   maintained separately in `env.cmd`, `doctor.cmd` and `describe.cmd` with different coverage. In each case the
   divergences hidden in the copies are listed below.
4. **Formatting has no single house style.** Function declarations: 190 `function f()`, 16 `f()`, 13
   `function f {`. Comments: 1,064 `##` lines against 605 `#` lines. Indentation: 13 files indent by 2 spaces,
   24 by 4, 12 mix both, 13 contain tab-indented lines. 443 whitespace-only lines in 14 files.
   Self-invocation is split between `"${ROLL_DIR}/bin/roll"` and bare `roll` from `PATH`, sometimes in one file.
5. **Help text drifts from the commands.** Options documented but rejected (`backup --force`, `--dry-run`),
   options accepted but undocumented (`backup --output-id`, `restore --include-source`, four `duplicate`
   options), a help file copied from another command (`magepack.help` = `add-php-ext.help`), one help file that
   prints instead of assigning (`registry.help`), and seven help files that run `docker`/nested `roll` while
   being sourced.
6. **Unnamed magic values repeat across files**: `ghcr.io/epartment/roll` (7 places beyond the schema),
   `$(pwd)/.roll/backups` (7, while the helper `resolveBackupBaseDir` that centralises it has no caller),
   `/var/www/html` and `www-data` (6 each), `tunnel.roll.test:2222`, `roll.test`, the unpinned `ubuntu` helper
   image (9), plus several `:latest` or untagged images in the compose fragments.
7. **Hard-coded credentials and secrets in argv** — local-development values only, but written as literals with
   no name or comment: see [Security-grade standards items](#security-grade-standards-items-verified-against-source).
8. **No non-English language was found.** The codebase is English throughout; the language findings are
   misspellings (`simulair` ×5, `Continously`, `it's` for `its`).

### Standards summary per area

| Area | Files | Raw-echo messages | Schema-shadowing fallbacks | Notable |
|---|---|---|---|---|
| Core (`bin/roll`, `utils/core|env|config|registry|interact|install.sh`, config/registry/install commands) | 14 | ~35 | 3 | `loadEnvConfig` defined twice; 4 dead functions/vars; `export readonly` |
| Backup / restore / duplicate | 6 | ~10 | 2 | 5× archive probe, twin restore paths, 7 unused params |
| Magento 2 tooling + images | 17 | ~70 | 8 | unreachable 2.4.4 block, unreachable `magepack generate`, BSD-only `sed -i ''` |
| Environment / service commands | 32 | ~20 | ~25 | wrapper template ×7, toggle ladder ×3, 7 unregistered keys |
| Help files | 62 | 1 file prints | — | 9 help/command mismatches |
| CI scripts / workflows | 8 | 7 (`FAIL:` lines) | — | mixed `checkout@v3`/`@v4` |
| Compose fragments / init.env | 58 | — | 4 | db/darwin/mutagen copies, unpinned images |

## Exhaustive automated results (100% coverage)

Detected by pattern over every in-scope file — complete, not sampled.

| Marker | Result |
|---|---|
| Sourcing guard missing from a `.cmd`/`.help`/util file | **0** (all 130 sourced files carry it; `commands/magento2/setup-autologin.cmd` has it on L3, after a comment) |
| `((x++))` / `((x--))` / `let x++` | **0**; one compound-assignment statement of the same family: `commands/status.cmd:76` `((prefixLen+=1))` |
| Bash 4+ constructs (`declare -A`, `${v^}`/`${v,}`, namerefs, `${v@Q}`, `&>>`, `\|&`, `[[ -v`, negative indices) | **0** |
| `mapfile`/`readarray` | 1, guarded by `command -v mapfile` with a `while read` fallback: `commands/status.cmd:45-46` |
| Raw `sed -i` outside `sed_inplace` | **26** in 3 files: `utils/magento2-init.sh:223,249-292` (23× `sed -i.bak`), `utils/backup.sh:537,545,560` (`sed -i.warden`, `sed -i.legacy`), `commands/magento2/setup-grunt.cmd:58` (BSD-only `sed -i ''`) |
| OS gated on `uname` instead of `$OSTYPE` | 1: `commands/magento2/setup-grunt.cmd:57` |
| `export readonly` (exports but does not make readonly) | 3: `bin/roll:36,37,38` |
| Shebang other than `#!/usr/bin/env bash` | 2: `commands/magento2/setup-autologin.cmd:1`, `commands/magento2/setup-grunt.cmd:1` (`#!/bin/bash`) |
| Command re-invoking its own `--help` | 3, none on `ROLL_CMD_ANYARGS` (so no fork loop): `commands/config.cmd:5`, `commands/add-php-ext.cmd:12`, `commands/wordpress/wp.cmd:8`; the sibling pattern is `source "${ROLL_DIR}/commands/usage.cmd"` |
| `.help` file that prints instead of assigning `ROLL_USAGE` | 1: `commands/registry.help:6-55` |
| `TODO`/`FIXME`/`HACK`/`XXX` | 1, no ticket reference: `environments/includes/allure.base.yml:11` |
| Debug leftovers (`set -x`, `echo "DEBUG`, `declare -p`) | 0 by pattern; reviewers found three by reading: `commands/browsersync.cmd:67`, `commands/magento2/magepack.cmd:16-18`, `utils/magento2-init.sh:493-495` |
| Password in argv (`-p"$…"`, `--password=$…`) | 5: `commands/db.cmd:60,67,72`, `commands/magento2/mydumper.cmd:48`, `commands/magento2/myloader.cmd:120`; reviewers add `commands/backup.cmd:499,534` (`gpg --passphrase`) |
| YAML `${VAR:-default}` on a schema key with a default | 4 in `environments/`: `includes/db.base.yml:8` (`DB_DISTRIBUTION`), `includes/php-fpm.base.yml:37,61` (`ROLL_NEWRELIC`), `includes/selenium.base.yml:4` (`ROLL_SELENIUM_DEBUG`, fallback empty vs schema `0`). The 8 matching fallbacks in `docker/` are **not** shadowed: `roll svc` never applies schema defaults |
| Raw `echo` with ANSI escapes or to stderr | 117 lines in 15 files: `utils/magento2-init.sh` 54, `utils/interact.sh` 14, `commands/config.cmd` 9, `commands/magento2/setup-autologin.cmd` 7, `.github/scripts/smoke.sh` 7, `commands/registry.cmd` 6, `commands/registry.help` 5, `commands/magento2-init.cmd` 4, `utils/registry.sh` 2, `utils/env.sh` 2, `utils/config.sh` 2, `commands/sign-certificate.cmd` 2, `commands/sync.cmd` 1, `commands/svc.help` 1, `commands/env.help` 1. Not every hit is a violation (schema headers in `config.cmd` are stdout data); plain uncoloured status lines such as `echo "==> …"` are not caught by this pattern and are listed per file below |
| Non-English words (Dutch wordlist) | **0** (the only match, `stores.map`, is English) |
| Function declaration style | `function f()` 190 · `f()` 16 (`describe.cmd` 11, `smoke.sh` 2, `test-interact.sh`, `db.cmd`, `myloader.cmd` 1 each) · `function f {` 13 (`utils/core.sh` 12, `utils/install.sh` 1) |
| Comment markers | `##` 1,064 lines · `#` 605 lines |
| Test brackets | `[[ ]]` 943 lines · `[ ]` 17 lines |
| Indentation step | 2-space files 13 · 4-space 24 · mixed 2+4 in one file 12 (`browsersync`, `config`, `db`, `env`, `install`, `magento2/setup-autologin`, `redis`, `registry`, `sign-certificate`, `svc`, `sync` `.cmd`, `utils/core.sh`) · tab-indented lines in 13 files (`usage.cmd` 19, `svc.cmd` 4, `add-php-ext`, `composer`, `magepack` 2 each, `install`, `fixowns`, `fixperms`, `grunt`, `magento`, `setup-grunt`, `magerun`, `sync` 1 each) |
| Whitespace-only lines | 443 in 14 files (`duplicate.cmd` 101, `backup.cmd` 85, `utils/config.sh` 81, `utils/backup.sh` 53, `restore.cmd` 30, `config.cmd` 28, `utils/registry.sh` 26, `registry.cmd` 24, …); trailing whitespace after code on 17 further lines |

## Security-grade standards items (verified against source)

All are local-development values, recorded for the standards angle only (secret as an unnamed literal, or in
argv); values are not reproduced here.

- **[Standards]** `docker/portainer-service.yml:8` — a bcrypt admin-password hash with a trailing comment that
  states the matching plaintext password. Verified.
- **[Standards]** `commands/magento2/setup-autologin.cmd:29,46` — a literal admin password and a fixed 2FA secret
  shared by every installation, neither named nor commented as deliberate. Verified (L29).
- **[Standards]** `commands/vnc.cmd:32,33,57` — the VNC password literal repeated three times. Verified.
- **[Standards]** Passwords in argv: `commands/db.cmd:60,67,72` (`-p"${MYSQL_PASSWORD}"`),
  `commands/magento2/mydumper.cmd:48`, `commands/magento2/myloader.cmd:120`, `commands/backup.cmd:499,534`
  (`gpg --passphrase`); `commands/duplicate.cmd:169,279` forward `--encrypt=`/`--decrypt=` on a child `roll`
  command line; `utils/core.sh:223` and `commands/tableplus.cmd:51` place a database URI with password in argv.
- **[Standards]** `eval` of text built from `docker container inspect` output (values single-quoted by a Go
  template without escaping): `commands/db.cmd:25-31`, `commands/magento2/mydumper.cmd:22-28`,
  `commands/magento2/myloader.cmd:22-28`, `commands/browsersync.cmd:57-63`, `commands/tableplus.cmd:41-47`.

## Findings by section

### Core dispatch and configuration

*(coverage: read 14 of 14 files in full — `bin/roll`, `utils/core.sh`, `env.sh`, `config.sh`, `registry.sh`,
`interact.sh`, `install.sh`, `commands/install.cmd`, `config.cmd`, `registry.cmd`, `env-init.cmd`, `usage.cmd`,
`version.cmd`, `has-command.cmd`)*

**Systemic**

- **[Standards]** Raw `echo`/`>&2 echo -e "\033[…"` user messages, including error paths — `utils/env.sh:17,85`,
  `utils/core.sh:144,152`, `utils/install.sh:6,24,47`, `commands/install.cmd:15,20,34,42,49,63,75`,
  `commands/config.cmd:307,376,491`, `commands/registry.cmd:186,234`.
- **[Standards]** `error "…"; exit 1` pairs where `fatal` exists, mixed with `fatal` in the same file —
  `commands/config.cmd:14,34,171,425`, `commands/registry.cmd:108` (vs `fatal` at L26),
  `utils/interact.sh:108,143,225`; `utils/interact.sh:117-118` emits `error` then `fatal` for one failure.
- **[Standards]** Messaging stream split: `success`/`info`/`warning`/`error` write to stderr, `box`/`boxsuccess`/
  `boxerror` to stdout — `utils/core.sh:9`, `utils/core.sh:82`.
- **[Standards]** `echo -e` with user-supplied values interpolated (backslash sequences in a filter or command
  name are interpreted) — `commands/registry.cmd:83,98,121,141`.
- **[Standards]** Loop/helper variables not `local`, leaking into the one sourced shell — `utils/core.sh:77` (`l`),
  `:143` (`svc`), `utils/config.sh:28` (`cached_key`), `:42` (`schema_key`), `utils/registry.sh:64`, `:238`,
  `:414` (`existing_category`, declared `local` at L333), `utils/env.sh:62`.
- **[Standards]** The same locate-and-load block is pasted per `config` sub-command with drifting wording and
  severity (`warning` at L18, `error` elsewhere, no else-branch in `get`) — `commands/config.cmd:12,31,66,186,211,230,282,348`.
- **[Standards]** `${ROLL_HOME_DIR:-$HOME/.roll}` re-spelled although `bin/roll:36` guarantees it —
  `utils/registry.sh:31,50`, `commands/usage.cmd:18,33,36`; `~/.roll/tunnel/ssh_key` literal in
  `utils/install.sh:16,34` vs `${ROLL_HOME_DIR}/tunnel/ssh_key` in `commands/install.cmd:74`; `~/.composer` in
  `commands/install.cmd:82-83` vs `ROLL_COMPOSER_DIR`.
- **[Standards]** Minimum-version comparison (`test $(version a) -ge $(version b)` + message) written three times,
  quoted once, unquoted elsewhere — `bin/roll:31`, `utils/interact.sh:62,89`.
- **[Standards]** Predicate functions with two contracts: `isOnline` answers on stdout (`"true"`/`"false"`),
  `isInteractive`, `isCommandRegistered`, `isFileLoaded`, `isVersionPinned` by exit status — `utils/core.sh:159`,
  `utils/interact.sh:21`, `utils/registry.sh:286`, `utils/config.sh:711`.
- **[Cleanup]** Dead or shadowed code (verified): `loadEnvConfig` is defined in `utils/config.sh:1004` and
  `utils/env.sh:35`; `env.sh` is sourced later (`bin/roll:20`) and silently wins, and the two bodies differ.
  `extractCommandMetadata` (`utils/registry.sh:80`), `setConfig` (`utils/config.sh:910`), `boxinfo`
  (`utils/core.sh:100`) and `ROLL_COMMAND_SEARCH_PATHS` (`utils/registry.sh:26`) have no caller or reader.
- **[Cleanup]** Near-twin blocks — six scan loops differing only in a regex (`commands/config.cmd:94-166`), the
  JSON/CSV emitters (`utils/registry.sh:488-530`), the ✅/❌ path loops (`utils/registry.sh:453-475`), the
  `promptInput`/`promptChoose`/`promptPassword` prelude via `eval` (`utils/interact.sh:127,157,209`) and the
  `|| status=$?` / `handleGumCancel` tail ×4 (`utils/interact.sh:137,171,219,230`).

#### `bin/roll`
- **[Standards]** L36-38 — `export readonly` (scanner).
- **[Standards]** L24 — `which docker`; the rest of the code base uses `command -v`.
- **[Standards]** L84 — case pattern `-*|--*=)`; the second alternative is already matched by the first.
- **[Cleanup]** L46 — ~400-character hand-maintained `ROLL_CMD_ANYARGS` list on one line, no grouping or comment.
- **[Cleanup]** L49, L72 — `(( "$#" ))` with quotes inside arithmetic; elsewhere `(( $# ))`.
- **[Cleanup]** L3 — ERR trap uses `error` before `utils/core.sh` defines it (L15), uses `$BASH_SOURCE` without
  `[0]` and splices `$BASH_SOURCE:$LINENO` into a `printf` format string.

#### `utils/core.sh`
- **[Standards]** L144, L152 — "Connecting/Disconnecting … network" via raw `echo`.
- **[Standards]** L160 — registry host `https://ghcr.io/v2/` hard-coded while `ROLL_IMAGE_REPOSITORY` is
  configurable; the comment at L156 claims it probes the registry `svc pull` needs.
- **[Cleanup]** L112-114 — `version` has no description comment, ends with a stray `;`, and shares its name with
  the `roll version` command.
- **[Cleanup]** L99-110 — colour arguments `7`/`2`/`1` are bare numbers.
- **[Cleanup]** L182-199 — `sed_inplace` is indented 4 spaces in a 2-space file, with whitespace-only lines.

#### `utils/env.sh`
- **[Standards]** L17, L85 — raw `>&2 echo -e "\033[31m…"` instead of `error`.
- **[Standards]** L54-55 — `renderEnvType` calls `exit` inside a function; siblings `return`.
- **[Cleanup]** L5, L36, L91-94 — upper-case locals (`ROLL_ENV_PATH`, `PARTIAL_NAME`, `PARTIAL_DIR`, `SUFFIX`)
  that imitate global names; the other util files use lower-case locals.
- **[Cleanup]** L34 — "Legacy function" comment, while `utils/config.sh:1003` carries a second "legacy"
  `loadEnvConfig`.

#### `utils/config.sh`
- **[Standards]** L1003-1007 — duplicate `loadEnvConfig` (see systemic).
- **[Standards]** L224-225 — env-name regex and its prose duplicated in `commands/env-init.cmd:27-32`, with
  different wording and handling (one `fatal`s, the other re-prompts).
- **[Standards]** L765 — `eval "toggle_value=\${${toggle}:-0}"` where `${!toggle}` (Bash 3.2-safe) is used
  elsewhere in the same file (L902).
- **[Standards]** L936 — `=~ ${ROLL_HOME_DIR}` unquoted, so the path is read as a regex.
- **[Standards]** L417 — `export OSTYPE="${OSTYPE}"`.
- **[Cleanup]** L65-185 — `initConfigSchema` is 120 lines of ~90 near-identical two-statement lines.
- **[Cleanup]** L631-657 — legacy default versions as string literals in a `case`, a second table next to the schema.
- **[Cleanup]** L833-834 — UID `1000` and `/run/host-services/ssh-auth.sock` unnamed.
- **[Cleanup]** L1000 — `return $errors` uses a count as an exit status.
- **[Cleanup]** L923-959 — `showConfig` mixes raw `echo -e` colour output with `printf`.

#### `utils/registry.sh`
- **[Cleanup]** L18-19, L74-79 — comments say `extractCommandMetadata` is "only ever called from
  loadRegistryMetadata"; it has no caller (stale).
- **[Cleanup]** L31-54 — tier priorities `1:`…`4:` are bare literals across two functions.
- **[Cleanup]** L397-398, L482-486 — `initializeRegistry` called right before `loadRegistryMetadata`, which calls
  it; same in `commands/registry.cmd:50,95,138,194`.
- **[Cleanup]** L403-429 and L328-342 — two hand-rolled unique-value scans over parallel arrays.
- **[Cleanup]** L479-539 — `exportCommands` is a 60-line function with three formats inline.

#### `utils/interact.sh`
- **[Standards]** L108-109, L143-144, L225-226 — `error` + `exit 1` instead of `fatal`.
- **[Cleanup]** L255-259 — `case` with identity arms (`1`→`1`, `2`→`2`).
- **[Cleanup]** L102, L193 vs L138 — exit status compared as a string (`== "130"`) and numerically (`-ne 0`).
- **[Cleanup]** L26-39 — `gumInstallHint` is 14 consecutive `>&2 echo` lines.

#### `utils/install.sh`
- **[Standards]** L6-8, L24-25, L47, L51 — `echo "==> …"` status output instead of `info`.
- **[Cleanup]** L11-17 vs L29-35 — the same ssh_config stanza (markers, host, port `2222`, key path) written twice
  as literals.
- **[Cleanup]** L47, L51 — `[[ ]] && echo A || echo B` as if/else; L51 re-tests the file tested at L47.
- **[Language]** L57 — "following it's removal" (`its`).

#### `commands/install.cmd`
- **[Standards]** L15, L20, L34, L42, L49, L63, L75 — `echo "==> …"` status lines.
- **[Standards]** L32, L40, L47 — comments placed after a `\` line continuation, before `then`.
- **[Cleanup]** L10, L16, L21, L77 — serial `1000`, key size `2048`, validity `7300` unnamed.
- **[Cleanup]** L95-121 — startpage/portainer defaults written twice (creation heredoc, then append-if-missing).
- **[Cleanup]** L29, L37, L52, L87 use `=~ ^linux`; L45, L61 use `== "darwin"*` for the same gate.
- **[Cleanup]** L1-125 — 125 lines of sequential setup, no functions, six OS-specific branches.

#### `commands/config.cmd`
- **[Standards]** L5 — re-invokes `roll config --help` through `PATH` with `|| exit $? && exit $?` (the
  `&& exit $?` is unreachable); siblings source `commands/usage.cmd`.
- **[Standards]** L262-270 — `fix-pins` appends to `.env.roll` with its own `cp` backup instead of
  `writeEnvRollValue` (`utils/config.sh:482`).
- **[Standards]** L369, L415 — `# shellcheck disable=SC2046` for a class `.shellcheckrc` already disables.
- **[Cleanup]** L9-493 — one 485-line `case` with ten inline sub-commands; `version` (L340-487) ~150 lines, four
  nesting levels.
- **[Cleanup]** L311-337 vs L380-406 — `versions` and `version` duplicate the service-validity check and its error text.
- **[Cleanup]** L113-162 — category regexes re-list key names that live in `initConfigSchema`.
- **[Cleanup]** L417 — `$(printf '%s\n' "${available}")` equals `${available}`.
- **[Cleanup]** L54 — message says "see above" while L51 sends all output to `/dev/null`.

#### `commands/registry.cmd`
- **[Standards]** L60-63 camelCase locals (`cmdCategory`) vs L202-203 snake_case (`cmd_path`, `help_path`).
- **[Cleanup]** L52-78 — JSON assembly duplicates `exportCommands` (`utils/registry.sh:485-513`) with a different
  field set.
- **[Cleanup]** L237 — no trailing newline.

#### `commands/env-init.cmd`
- **[Standards]** L10 — `ROLL_ENV_INIT_FORCE` read with a `:-0` fallback, not registered in the schema.
- **[Cleanup]** L9 — `test -f` where the file otherwise uses `[[ ]]`; L61 no trailing newline.

#### `commands/usage.cmd`, `commands/has-command.cmd`
- **[Standards]** `usage.cmd:5,8` — repeats the env location/config load `bin/roll:51-52` already did.
- **[Cleanup]** `usage.cmd:7-26` — 19 tab-indented lines mixed with 2-space continuations.
- **[Cleanup]** `has-command.cmd:16` — redundant `initializeRegistry`.

#### Clean files
- `commands/version.cmd`

### Backup, restore and duplicate

*(coverage: read 6 of 6 files in full — `utils/backup.sh`, `commands/backup.cmd`, `restore.cmd`,
`restore-full.cmd`, `duplicate.cmd`, `db.cmd`)*

**Systemic**

- **[Cleanup]** Archive discovery copy-pasted: the `for ext in ".tar.gz" ".tar.xz" ".tar.lz4" ".tar"` probe exists
  five times — `utils/backup.sh:146`, `commands/backup.cmd:916`, `commands/duplicate.cmd:244,610`,
  `commands/restore.cmd:363,492` — and the extension-to-decompressor `case` three times
  (`utils/backup.sh:87`, `commands/backup.cmd:934`, `commands/restore.cmd:333`). The copies diverge: some fall
  back to a `*<id>*.tar*` glob, `duplicate.cmd` does not.
- **[Cleanup]** Service-to-volume table in two places (`commands/backup.cmd:193-236` `detectEnabledServices`,
  `utils/backup.sh:261-282` `getVolumeMapping`); the legacy `es`/`os` short-name map twice
  (`utils/backup.sh:250-255`, `:328-332`).
- **[Standards]** `utils/backup.sh` is sourced for every command (`bin/roll:21`) but most of it is restore-only and
  reads `RESTORE_*` variables owned by `restore.cmd` (L191, L357, L368, L380, L522, L600, L744, L809);
  `logMessage` (L30, L41) hard-codes the quiet/verbose variables of three commands, and `BACKUP_VERBOSE` is read
  there but never assigned (verified).
- **[Standards]** Backups path hard-coded as `$(pwd)/.roll/backups` seven times — `commands/backup.cmd:38`,
  `restore.cmd:199,314`, `duplicate.cmd:240,593`, `utils/backup.sh:104,131`; the helper written to centralise it,
  `resolveBackupBaseDir` (`utils/backup.sh:22`), has no caller (verified).
- **[Standards]** Statements whose failure kills the sourced shell under `set -e` followed by a `$?` check that
  cannot run (CLAUDE.md non-negotiable 4) — `commands/restore.cmd:190` (L607 guards the same call with
  `|| true`), `:204-205`, `:452`, `commands/duplicate.cmd:135-139`, `commands/backup.cmd:693,823,827`.
- **[Cleanup]** Near-twin `performRestore` / `performFullRestore` (`commands/restore.cmd:176-309` vs `429-594`):
  password, service selection, cleanup and dry-run tail are copies; only the step order differs. A second pair:
  `extractBackupArchive` (`utils/backup.sh:129`) vs `extractBackupArchiveFile` (`commands/restore.cmd:312`),
  the latter piping through a decompressor, the approach `utils/backup.sh:172-174` documents as unreliable on
  BSD tar.
- **[Standards]** Four error-exit conventions within one command — `fatal`, `error` + `exit 1`,
  `logMessage ERROR` + `exit 1`, `return 1`: `commands/backup.cmd:623-624` vs `687-688` vs `678`;
  `commands/restore.cmd:112` vs `184-185` vs `216`.
- **[Cleanup]** Unused `step`/`total` parameters on seven `duplicate.cmd` functions — L156-157, L224-226 (also
  `original_dir`), L300-301, L324-325, L482-483, L509-510, L589-590; L678 `total_steps=7` passed but unused.
- **[Cleanup]** Unnamed magic values: the unpinned `ubuntu` helper image ×9 (`utils/backup.sh:446,458,472,486,500`,
  `commands/backup.cmd:317,323,338,344`); the 10-digit timestamp pattern ×4 (`utils/backup.sh:111,121`,
  `commands/duplicate.cmd:200`, `commands/backup.cmd:900`); retention `30` twice (`backup.cmd:15,960`); the
  `"PROMPT"` sentinel used in-band as a password value in three commands.
- **[Cleanup]** Oversized functions: `restoreVolume` (~235 lines, `utils/backup.sh:284-519`),
  `restoreConfigurations` (~120 lines, 6-7 nesting levels), `performBackup` (`commands/backup.cmd:667-890`,
  ~225 lines), `performFullRestore` (~165 lines).
- **[Standards]** Loop and scratch variables not `local` — `ext` (`utils/backup.sh:146`, `restore.cmd:363,492`),
  `volume_file` (`utils/backup.sh:236`), `file` (`:613`), `config_file` (`backup.cmd:410`), `service`
  (`restore.cmd:250,281`), `backup_output` (`duplicate.cmd:193`), the `info` sub-command variables
  (`backup.cmd:907-943`).

#### `utils/backup.sh`
- **[Cleanup]** L4-9 — header narrates the file's history ("grew as independent copies", function counts)
  instead of describing it.
- **[Cleanup]** L54-70 — the comment at L68 ("Always end with a newline") contradicts the `\r` redraw above it.
- **[Cleanup]** L111, L118, L158 — `ls | grep | sort | head` file selection, three times.
- **[Cleanup]** L264-270 — `db` sub-branches produce two distinct strings, the default duplicating the first.
- **[Cleanup]** L304-337 — file-discovery `if/elif` ladder enumerates every extension × encrypted combination.
- **[Cleanup]** L446, L457-512 — five `docker run` extraction branches identical except the tar flag.
- **[Cleanup]** L375 — `docker compose version` label parse duplicated at `commands/backup.cmd:265`.
- **[Cleanup]** L521-572 — `performLegacyMigration` holds five unrelated steps, nesting four deep, no description.
- **[Cleanup]** L610-664 vs L672-715 — legacy and new-format branches of `restoreConfigurations` duplicate the
  dry-run / encrypted / copy handling.
- **[Cleanup]** L729-732 — unreachable branch (`domain` is always set at L725).
- **[Cleanup]** L744-777 — three verbose/quiet pairs differing only in `>/dev/null 2>&1`.

#### `commands/backup.cmd`
- **[Cleanup]** L14, L82 — `BACKUP_PARALLEL` set and parsed but never read (verified).
- **[Cleanup]** L243 — `logs` directory created, nothing writes to it.
- **[Standards]** L165-173, L238-246 — function definitions interleaved between the argument parser and the
  dispatch `case`.
- **[Cleanup]** L193-236, L736-795 — `name:type:volume` strings re-split with the same `IFS=':' read` five times;
  L753-804 four near-twin `for … break` blocks differing in one regex.
- **[Cleanup]** L296-302 — `lz4)` arm of `tar_compression_flag` never used.
- **[Cleanup]** L314-349 — `docker run` pairs identical apart from a redirect; `$(getCompressionExtension)`
  re-evaluated ~10 times.
- **[Cleanup]** L377-411 — seven consecutive `if [[ -f … ]]` appends, then each re-tested at L411.
- **[Cleanup]** L454-466 — exclusion list near-copy of `commands/duplicate.cmd:533-546` (duplicate adds `vendor/bin`).
- **[Cleanup]** L480-570 — `encryptBackup` has two near-identical loops diverging in checksum handling.
- **[Cleanup]** L706, L714-719 — `total_steps=2` always overwritten; two arms both set `3`.
- **[Cleanup]** L841-845 — archive pipeline duplicated for `--output-id`.
- **[Standards]** L898, L902, L966 — user messages via raw `echo`.
- **[Cleanup]** L905-957 — `info` sub-command is 50 lines of top-level code re-implementing
  `utils/backup.sh:86-91,144-159`.
- **[Standards]** L255 / `utils/backup.sh:205` and L355, 471, 505, 540, 584 — host-side `sha256sum`, which
  older macOS releases do not ship (present on current macOS); no `shasum` fallback.

#### `commands/restore.cmd`
- **[Cleanup]** L161-175 — fifteen consecutive blank lines (verified).
- **[Cleanup]** L8-14, L51-56 — `--include-source` parsed twice; L143 `ROLL_CMD_VERB` couples this file to
  `restore-full.cmd`.
- **[Cleanup]** L234 — `metadata` assigned, never read.
- **[Standards]** L157 — user-supplied `RESTORE_OUTPUT_DIR` to `mkdir -p`/`cd` without `--`.
- **[Cleanup]** L312-350 — `extractBackupArchiveFile` is a shared-looking primitive defined in a command file.

#### `commands/restore-full.cmd`
- **[Cleanup]** L4-8 — header describes refactoring history; the coupling to `restore.cmd` re-reading
  `ROLL_PARAMS` (`restore.cmd:9`) is not stated in `restore.cmd`.

#### `commands/duplicate.cmd`
- **[Cleanup]** L62-65, L74-77 — `--quiet` does not set `PROGRESS=0` and `--verbose` has no `-v`, unlike the
  sibling commands.
- **[Cleanup]** L182 — placeholder `echo "latest-backup-id"` returned in dry-run.
- **[Cleanup]** L199-208 — the same id validated three times with three patterns.
- **[Cleanup]** L243, L609, L442-457 — comments restating the next line.
- **[Standards]** L268, L309, L337, L495 — functions `cd` the whole sourced shell and never return.
- **[Cleanup]** L346, L392, L397-404 — fixed `sleep 5`/`sleep 10`/`30` retries/`sleep 2`; `[ … -lt … ]` at L397,
  L406 in a `[[ ]]` file.
- **[Standards]** L379-383, L464-465, L474-475 — SQL interpolated into `bash -c "echo \"…\" | ${ROLL_DIR}/bin/roll db import"`,
  three near-twins, `${ROLL_DIR}` unquoted inside the string.
- **[Cleanup]** L118, L513, L592 — target-dir computation written three times.
- **[Standards]** L742 — raw `echo "Example: …"` after `error`.

#### `commands/db.cmd`
- **[Standards]** L20 — bare `roll` while L41, L59, L66, L71 use `"${ROLL_DIR}/bin/roll"`.
- **[Cleanup]** L9-17 2-space, L21 onward 4-space; L71 continuation indented differently from L59/L66.

### Magento 2 tooling and images

*(coverage: read 17 of 17 files in full — `utils/magento2-init.sh`, `utils/images.sh`, `commands/magento2-init.cmd`,
`multistore.cmd`, `image-cleanup.cmd`, every `commands/magento2/*.cmd`, `commands/wordpress/wp.cmd`)*

**Systemic**

- **[Standards]** Raw `echo -e "\033[3xm…"` for user messages including errors (written to stdout) —
  `utils/magento2-init.sh` (54 lines, e.g. L36, L202, L333), `commands/magento2-init.cmd:20-27`,
  `commands/magento2/setup-autologin.cmd:6,7,21,30,42,47`, `commands/magento2/setup-grunt.cmd:15,18,43,47`,
  `commands/magento2/fixowns.cmd:15,27`, `commands/magento2/fixperms.cmd:15,24`.
- **[Standards]** "Wrong environment type" guard written three ways across siblings — `warning … && exit 1`,
  `boxerror … && exit 1`, `fatal` — `commands/magento2/fixowns.cmd:9`, `grunt.cmd:9`, `mydumper.cmd:9`,
  `setup-grunt.cmd:12`, `setup-autologin.cmd:15`.
- **[Standards]** Bare `roll` from `PATH` beside `"${ROLL_DIR}/bin/roll"` in the same files —
  `commands/magento2/mydumper.cmd:17`, `myloader.cmd:17`, `theme.cmd:13`.
- **[Standards]** Schema-key fallbacks — `commands/magento2/theme.cmd:12` (`ROLL_ENV_SHELL_CONTAINER`),
  `mydumper.cmd:12`, `myloader.cmd:12` (`ROLL_DB`), `utils/images.sh:156,170,416` (`ROLL_IMAGE_REPOSITORY`),
  `utils/images.sh:348,358` (`getConfig` defaults for schema keys).
- **[Cleanup]** `mydumper.cmd` and `myloader.cmd` share a verbatim ~30-line preamble (env-type check, `ROLL_DB`
  check, container lookup, `eval` of container env) — `mydumper.cmd:8-28` = `myloader.cmd:8-28`; the
  `var/mydumper` default literal at L34 of both.
- **[Cleanup]** `fixowns`, `fixperms`, `grunt`, `magento` open with the same 10-line guard block, tab-indented
  while their bodies use spaces — L9 of each, `setup-grunt.cmd:12`.

#### `utils/magento2-init.sh`
- **[Cleanup]** L428-454 — the Magento 2.4.4 patch block is unreachable: L48-55 reject every version below 2.4.6
  (verified); the header at L396-397 still advertises it.
- **[Cleanup]** L206-847 and `commands/magento2-init.cmd:27` — step counters run `[1/10]`…`[7/10]`, then
  `[8/12]`…`[12/12]`, include `[8.5/12]`, and label two steps `[11/12]` (L672, L706).
- **[Cleanup]** L493-495 — debug leftover: `# Debug: Show search engine parameters` plus an `echo` of
  `SEARCH_ENGINE_PARAMS` (verified).
- **[Cleanup]** L400, L402 — stale comments ("Drop into shell for setup", "Check if composer global auth is
  configured") describing behaviour the code does not have.
- **[Cleanup]** L7-9 — header compares against an earlier linear script that is no longer in the repository.
- **[Cleanup]** L473-489, L503-532, L535-564, L578-607 — four near-identical install-option lists; the
  Elasticsearch command and `FALLBACK_COMMAND` differ only in the variable name.
- **[Cleanup]** L714-782 vs L785-838 — two near-twin 60-line admin-user/2FA scripts; hidden divergences: the 2.4.8
  branch sets `force_providers` without `--lock-env`, adds `setup:di:compile`/`setup:upgrade` and a closing note.
- **[Cleanup]** L319-335, L352-371, L376-389 — three near-twin readiness loops; timeout `60`/`60`/`30` and
  `sleep 2` repeated as literals.
- **[Cleanup]** L122-132 — two `case` arms assign identical values; `COMPOSER_VERSION="2"` re-assigned in seven
  arms although L92 defaults it.
- **[Standards]** L321, L375 — global named `timeout` (shadows the `timeout` command used at L353, L368);
  `SEARCH_HOST`, `SEARCH_PORT`, `OPENSEARCH_VERSION`, `META_PACKAGE`, `OPENSEARCH_VER`, `SEARCH_ENGINE_PARAMS`,
  `INSTALL_COMMAND`, `FALLBACK_COMMAND` are globals assigned inside functions without `local`.
- **[Standards]** L100-152, L257-265 — `ELASTICSEARCH_VERSION` carries an OpenSearch version for 2.4.8+, then is
  overwritten "as fallback"; one variable, two meanings.
- **[Standards]** L29-59, L203, L334, L370, L388 — helpers call `exit` directly; `m2initShowUsage` is a
  hand-written usage block with raw ANSI next to the `.help`/`usage.cmd` mechanism.
- **[Standards]** L85-158 — the Magento-to-service-version matrix is 20+ literals in a `case`, no named table.
- **[Standards]** L70-180, L240-299, L463-624 — functions that compute and print, or do several jobs (~160 lines
  in `m2initSetupMagento`).

#### `commands/magento2-init.cmd`
- **[Standards]** L9-42 — on `ROLL_CMD_ANYARGS` but only `ROLL_PARAMS` is consumed; `"$@"` (including `--help`)
  is never inspected.
- **[Standards]** L4-42 — all state in unscoped globals shared implicitly with the util functions.

#### `utils/images.sh`
- **[Standards]** L19 — `ROLL_TAG_CACHE_TTL` is a user-facing setting (documented in `docs/`) not registered in
  `initConfigSchema` (verified); its default lives in a `${VAR:-60}` here.
- **[Cleanup]** L156, L170, L416, `commands/image-cleanup.cmd:39` — `ghcr.io/epartment/roll` repeated as a fallback;
  L222, L421, L449 repeat `${ROLL_HOME_DIR:-${HOME}/.roll}`.
- **[Cleanup]** L155-180 — `imageRegistryHost`/`imageRegistryPath` duplicate the host-detection condition.
- **[Standards]** L214-292 — `fetchRegistryTags` (~80 lines) does caching, tool check, token handshake, retry and
  parsing with seven early returns.
- **[Standards]** L241, L260, L272 — `curl -sS … 2>/dev/null` discards the error text `-S` exists to show.

#### `commands/multistore.cmd`
- **[Standards]** L12-167 — snake_case functions (`show_help`, `check_stores_json`, `get_all_hostnames`, …);
  the repo's functions are camelCase.
- **[Standards]** L12-36, L226 — hand-written `show_help` although `commands/multistore.help` exists.
- **[Standards]** L168-171 — "No stores.json found" via raw `echo` while the rest of the function uses helpers.
- **[Cleanup]** L144, L147 — `sed 's/^//'` is a no-op.
- **[Cleanup]** L206-222 — `init`/`refresh` branches duplicate three calls.
- **[Cleanup]** L9-10, L34-35, L140 — `.roll/nginx/stores.map` spelled out three times.

#### `commands/image-cleanup.cmd`
- **[Standards]** L8 vs L43-46 — UPPER_SNAKE and camelCase globals in consecutive blocks; `(( ))` and
  `[[ -eq ]]` mixed for numeric tests.
- **[Cleanup]** L33-39 — hand re-implementation of `loadRollConfig`'s load order (the comment admits it).

#### `commands/magento2/*.cmd`, `commands/wordpress/wp.cmd`
- **[Cleanup]** `magepack.cmd:20-22` — unreachable: `exit 1` at L20 precedes the only line that does the work
  (verified); L16-18 debug-style output before it; L11-13 single-bracket test and tabs; no trailing newline.
- **[Standards]** `magepack.cmd:12` — `"magepack bundle"` passed as one quoted word.
- **[Standards]** `setup-grunt.cmd:57-59` — BSD-only `sed -i ''` gated by `uname -m == arm64` instead of
  `$OSTYPE`/`sed_inplace` (scanner); L52-59 host-side `cp`/`sed` on files in the current directory while the rest
  of the file acts through containers.
- **[Standards]** `setup-grunt.cmd:25` — `! read -r -d '' VAR << EOM` idiom used to sidestep `set -e`, no comment.
- **[Cleanup]** `setup-autologin.cmd:15-16` — second `exit 1` unreachable; L37-50 broken indentation (outer
  `if`/`fi` at column 0, inner at 2/4/6).
- **[Standards]** `setup-autologin.cmd:41-49` — one failure prints "Error:" and continues, the equivalent one at
  L46-49 exits.
- **[Standards]** `fixowns.cmd:18,22` — two different path roots (`/var/www` default, `/var/www/html/` prefix for
  arguments); user paths without `--`. `fixperms.cmd:21` — user arguments to `find` without `--`; L18, L21 stray `;`.
- **[Cleanup]** `myloader.cmd:39` — function defined mid-script; L134-143 three near-twin `elif` branches;
  L129 `trap … EXIT` in a sourced body replaces any parent EXIT trap.
- **[Cleanup]** `theme.cmd:51-72` — the `env exec -u www-data --workdir "${THEME_DIR}" …` prefix repeated seven
  times; `THEME_DIR` recomputed in three functions that read globals instead of arguments; L42 vendor-specific
  `*Epartment/boilerplate*` pattern in a generic tool; L22 vs L24 `-maxdepth` on one search, not the other.
- **[Standards]** `cache.cmd:1-7`, `wp.cmd:1-11` — no `locateEnvPath`/`loadEnvConfig`/env-type check, unlike
  siblings; `wp.cmd:8` `"roll" wp --help || exit $? && exit $?`.

### Environment and service commands

*(coverage: read 32 of 32 files in full — env, doctor, describe, status, svc, shutdown, sync, browsersync,
convert, copyfromcontainer, copytocontainer, add-php-ext, bash, cli, clinotty, cliq, composer, debug, magerun,
node, npm, redis, restart, root, rootnotty, rootshell, shell, sign-certificate, start, stop, tableplus, vnc)*

**Systemic**

- **[Cleanup]** One exec-wrapper template copied seven times — `cli.cmd:4-15`, `clinotty.cmd:4-15`,
  `root.cmd:4-15`, `rootnotty.cmd:4-15`, `shell.cmd:6-18`, `rootshell.cmd:6-18`, `debug.cmd`. Divergences: only the
  user and `-T` differ within each pair; continuation indent is 4 spaces in `cli`/`shell`, 5 in
  `clinotty`/`root`/`rootnotty`; none call `assertDockerRunning`, while `magerun.cmd:6`, `redis.cmd:6`,
  `browsersync.cmd:6` do; `bash.cmd:7` hard-codes `bash` and ignores `ROLL_ENV_SHELL_COMMAND`.
- **[Cleanup]** Second tier of forwarders — `bash.cmd:7`, `node.cmd:7`, `npm.cmd:7` are each
  `roll cli <tool> "${ROLL_PARAMS[@]}" "$@"`; `composer.cmd:7-11` and `magerun.cmd:15` add a branch;
  `cliq.cmd:7` wraps `clinotty`. The pass-through line appears in 13 files.
- **[Standards]** Schema-key fallbacks (rule 5), some contradicting the schema:
  `ROLL_ENV_SHELL_CONTAINER:-php-fpm` in `cli.cmd:9`, `clinotty.cmd:9`, `root.cmd:9`, `rootnotty.cmd:9`,
  `shell.cmd:12`, `rootshell.cmd:12`, `add-php-ext.cmd:16`; `ROLL_ENV_SHELL_COMMAND:-bash` in `shell.cmd:11`,
  `rootshell.cmd:11`; `ROLL_IMAGE_REPOSITORY:-…` in `env.cmd:25`, `svc.cmd:22`; `redis.cmd:8` `ROLL_DRAGONFLY:-1`
  (schema `0`, verified); `ROLL_REDIS:-0` (schema `1`) in `describe.cmd:216` and `backup.cmd:205` (verified);
  further toggle fallbacks in `doctor.cmd:300,371,374,377`, `describe.cmd:209,226,230,234,238,242`,
  `browsersync.cmd:8`, `tableplus.cmd:18`.
- **[Standards]** Keys read but not registered in the schema (verified) — `ROLL_ENV_DEBUG_COMMAND`,
  `ROLL_ENV_DEBUG_CONTAINER`, `ROLL_ENV_DEBUG_HOST` (`debug.cmd:9-11`), `USE_SHELL` (`shell.cmd:11`,
  `rootshell.cmd:11`), `ROLL_XDEBUG` (`describe.cmd:205`).
- **[Standards]** Raw `echo`/`echo -e` user messages — `sync.cmd:18,56`, `sign-certificate.cmd:11,25,28,31,41,56`
  (L11 never resets the colour), `start.cmd:8,14`, `stop.cmd:10`, `vnc.cmd:31-33,57`; `describe.cmd:40-45`
  defines its own colour variables and `status.cmd:97-128` uses raw escapes.
- **[Cleanup]** Literals repeated across files — `/var/www/html` (`copyfromcontainer.cmd:20,75,77`,
  `copytocontainer.cmd:21,37`, `sync.cmd:53`), `www-data` (`sync.cmd:51`, `env.cmd:256`, `cli.cmd:14`,
  `clinotty.cmd:14`, `shell.cmd:17`, `debug.cmd:27`), `tunnel.roll.test:2222` (`tableplus.cmd:51`,
  `vnc.cmd:34,53`), `5900` (`vnc.cmd:29,34`), service names `php-fpm`/`php-debug` bypassing
  `ROLL_ENV_SHELL_CONTAINER`/`ROLL_ENV_DEBUG_CONTAINER` (`browsersync.cmd:52`, `debug.cmd:18`, `sync.cmd:53`,
  both `copy*container.cmd`).
- **[Cleanup]** Service-toggle ladders kept separately — `env.cmd:52-104` (14 lines), `doctor.cmd:300-379`,
  `describe.cmd:200-248`; `describe.cmd` omits dragonfly, mongodb, elasticvue, selenium, allure and browsersync.
- **[Cleanup]** `env.cmd` and `svc.cmd` share an orchestration skeleton (usage guard, `trap '' ERR`, image-repository
  default, image record/cleanup around pull/up, the "always `up -d`" rewrite) — `env.cmd:8-19,156-158,181-185,212-219`,
  `svc.cmd:8-22,79-82,87-101`.
- **[Standards]** Self-invocation split — `"${ROLL_DIR}/bin/roll"` (`svc.cmd:53`, `shutdown.cmd:80,90`,
  `convert.cmd:62,78,79`, `copytocontainer.cmd:23-24,41-42`, the wrappers) vs bare `roll` (`env.cmd:41,42,208,223,229-256`,
  `sync.cmd:53`, `browsersync.cmd:52`, `copyfromcontainer.cmd:20-77`, `redis.cmd:23`, `tableplus.cmd:36`,
  `vnc.cmd:17`, `debug.cmd:18`).
- **[Cleanup]** `which` for tool detection — `sync.cmd:17`, `vnc.cmd:28` (vs `command -v` in `doctor.cmd:279`,
  `convert.cmd:22`, `describe.cmd:287`).
- **[Cleanup]** Naming drift in `describe.cmd` — snake_case functions (`get_status_text`, `print_status`,
  `line_top`, `data_row`, `service_row`) beside camelCase locals, and a one-letter global `W` (L92).
- **[Cleanup]** Generic globals leak into the shell `env.cmd` sources `describe.cmd`/`doctor.cmd` into (`i`, `out`,
  `name`, `state`, `status`, `line`, `info`, `services`) — `describe.cmd:10,260,268`, `status.cmd:145-148,163`,
  `sync.cmd:60` (a variable named `info`, shadowing the helper's name), `shutdown.cmd:45-48,76-77,87`.
- **[Cleanup]** Missing final newline — `env.cmd`, `browsersync.cmd`, `add-php-ext.cmd`.

#### `commands/env.cmd`
- **[Cleanup]** L168-169 — commented-out code (`roll env pull`).
- **[Standards]** L221, L227, L238, L255 — the `up`/`start` test written four times, twice in a `( … )` subshell;
  the darwin + Mutagen-file pair repeated at L205-206, L228, L239, L249.
- **[Cleanup]** L229-242 — `grep | wc -l | awk` counts; `roll sync list` up to 3× and `roll env ps -q php-fpm`
  up to 4× in one condition.
- **[Standards]** L223 — `> /dev/null 2>&1` on `add-php-ext` with no failure path.

#### `commands/doctor.cmd`, `commands/describe.cmd`, `commands/status.cmd`
- **[Cleanup]** `doctor.cmd:271,308` — the same `docker ps --filter … --format '{{.State}}'` probe twice; L306
  container name rebuilt as `…-browsersync-1` (the convention `vnc.cmd:14-16` documents against); L296-298 port
  and container literals; L323-369 `checkSearchEngine` does three jobs; function definitions interleaved with
  top-level state (L163-181).
- **[Cleanup]** `describe.cmd:92-153` — table geometry repeated as literals; L246 a fresh unanchored
  `docker ps -a | grep` where L51-59 cached every state; L200-248 `service_row "$(get_status_text X)"` ×12.
- **[Standards]** `describe.cmd:181` — `${TRAEFIK_SUBDOMAIN:-app}` while `browsersync.cmd:65` and `status.cmd:88`
  use the key unguarded.
- **[Standards]** `status.cmd:76` — `((prefixLen+=1))`, the statement form non-negotiable 4 bans; L155
  `A && B || C` as if/else (SC2015, raised by the Ubuntu CI ShellCheck 0.9.0).
- **[Cleanup]** `status.cmd:46,51` — `--format` and `-q` together; L83-86 four `grep | cut | tr` `.env.roll`
  readers (same shape in `shutdown.cmd:40`); L145-148 four `docker ps` calls per service; L40 the project name
  `roll` named here but literal in `shutdown.cmd:51,88`, `sign-certificate.cmd:54`.

#### `commands/svc.cmd`, `commands/shutdown.cmd`, `commands/start.cmd`, `commands/stop.cmd`, `commands/restart.cmd`
- **[Cleanup]** `svc.cmd:45-48` — tab-indented block in a 4-space `if`; L47 bare `roll`, L53 `"${ROLL_DIR}/bin/roll"`.
- **[Standards]** `svc.cmd:61-76` — `dynamic.yml` generated by appending per certificate inside an unquoted
  `for cert in $(find | sed)` loop; L91 unquoted `cat ${ROLL_DIR}/version`; L105 unquoted `{{.Name}}` template.
- **[Cleanup]** `shutdown.cmd:57,63` — the same remediation sentence and `skipped` increment twice; L22, L33, L42
  explicit `return 0` masks a failed command inside each helper.
- **[Cleanup]** `start`/`stop`/`restart`/`shutdown` — four overlapping lifecycle commands with divergent output:
  raw `echo` with inconsistent capitalisation in `start.cmd:8,14`, `stop.cmd:10`, helpers in `shutdown.cmd`;
  unexplained `sleep 1` in `restart.cmd:8`, `start.cmd:11`; double blank lines at `start.cmd:6-7,15-16`.

#### `commands/sync.cmd`, `commands/browsersync.cmd`, `commands/convert.cmd`
- **[Standards]** `sync.cmd:17-19` — `which`, then an unprompted `brew install` of a third-party tap; L25
  unquoted `test $(version …) -ge $(version …)`.
- **[Cleanup]** `sync.cmd:12` vs L25, L31 — host gate on `ROLL_ENV_SUBT`, then `$OSTYPE =~ ^darwin` re-tested
  twice after the fatal; L31-37 duplicates `env.cmd:196-202`; L57-69 poll loop with five nesting levels and a
  tab-indented L60.
- **[Standards]** `sync.cmd:7-9` — on `ROLL_CMD_ANYARGS` but does not handle `-h`/`--help` itself, unlike
  `env`, `svc`, `doctor`, `describe`, `status`, `redis` and the `copy*container` commands.
- **[Cleanup]** `browsersync.cmd:67` — stray `echo $BROWSERSYNC_PORT_WEB` (debug output, verified).
- **[Cleanup]** `browsersync.cmd:15-28` vs L32-45 — the same 14-line awk free-port scanner pasted twice; L24-42
  magic port ranges; L51 stale comment ("load connection information for the mysql service") copied from
  `tableplus.cmd`; L57-63 the same `eval` env loader as `tableplus.cmd:41-47`.
- **[Cleanup]** `convert.cmd:58` — `grep -q 'ROLL_'` after L30 rewrote every `WARDEN` to `ROLL`, so the guard is
  always taken; L69-71 config load after all file mutations, the reverse of every sibling; L6 vs L69 two names
  for the project directory.

#### `commands/copyfromcontainer.cmd`, `commands/copytocontainer.cmd`
- **[Cleanup]** `copyfromcontainer.cmd:23-39` vs L40-56 — `--cachegrind` and `--traces` blocks are twins
  differing in grep pattern, target dir and wording; the container id resolved eight times via nested `roll`
  (L20-77) while `copytocontainer.cmd:36` resolves it once; L11 reads `$1`, L70-73 `ROLL_PARAMS`.
- **[Cleanup]** `copytocontainer.cmd:12` — comment cites an external review identifier ("RECLU H1") not defined in
  this repository (verified); L22-24 `success` printed before `fixowns`/`fixperms` run.

#### `commands/add-php-ext.cmd`, `debug.cmd`, `redis.cmd`, `magerun.cmd`, `composer.cmd`
- **[Standards]** `add-php-ext.cmd:11` — `[ -z … ]` single-bracket; L12-13 tabs; L12 re-invokes
  `roll add-php-ext --help`.
- **[Cleanup]** `debug.cmd:11` — no-op `ROLL_ENV_DEBUG_HOST=${ROLL_ENV_DEBUG_HOST:-}`; L18 hard-coded `php-debug`
  while `ROLL_ENV_DEBUG_CONTAINER` is defined at L10.
- **[Cleanup]** `redis.cmd:23-26` — `REDIS_CONTAINER` computed only for an emptiness test; L33 hard-codes `redis`.
- **[Cleanup]** `magerun.cmd:9` — `warning … && exit 1`, tab-indented; L15 binary name `mr` literal.
- **[Standards]** `composer.cmd:7` — `==` inside single brackets; L8/L10 tab-indented branches differing only in
  `clinotty` vs `cli`.

#### `commands/sign-certificate.cmd`, `commands/tableplus.cmd`, `commands/vnc.cmd`
- **[Standards]** `sign-certificate.cmd:11` — raw `echo -e` with an unterminated colour sequence to stdout, then
  `exit 1`; L25-56 raw `==>` lines.
- **[Cleanup]** `sign-certificate.cmd:16-20` — `expr` for arithmetic; L32-36 vs L43-47 duplicated process
  substitution; L29, L39, L42 magic `2048`, `365`, subject string; L4 `mkdir -p` before the argument checks.
- **[Standards]** `tableplus.cmd:9` — `!= darwin*` glob where the cluster uses `=~ ^darwin`; L10-11 `error` then
  `fatal` for one condition; L24 vs L32 app-location list written twice.
- **[Standards]** `vnc.cmd:11,17,29` — `ROLL_PARAMS[0]` interpolated unvalidated into a `sed` script and arithmetic.

#### Clean files
- `cli.cmd`, `clinotty.cmd`, `root.cmd`, `rootnotty.cmd`, `shell.cmd`, `rootshell.cmd` carry no defect of their
  own beyond the systemic duplication and fallback entries.

### Help files

*(coverage: read 62 of 62 `.help` files in full; option parsers of the matching `.cmd` files cross-checked)*

- **[Standards]** Help files that run commands while being sourced instead of only assigning `ROLL_USAGE`:
  `composer.help:6`, `node.help:6`, `npm.help:6`, `magento2/magento.help:6`, `wordpress/wp.help:6` (nested
  `roll cli`), `env.help:6`, `svc.help:6` (`docker compose "$@"`).
- **[Standards]** `registry.help:6-55` — prints with one `echo` per line instead of assigning `ROLL_USAGE`
  (verified); `--format` (`registry.cmd:16-24`) undocumented.
- **[Standards]** `magento2/magepack.help:6-9` — usage block is a copy of `add-php-ext.help`
  (`install-php-extensions [php-ext]`), not `magepack` (verified).
- **[Standards]** `backup.help:27-28` documents `-f, --force` and `--dry-run`, which `backup.cmd` rejects as
  unknown options; `--output-id` (`backup.cmd:98`) is undocumented (verified).
- **[Standards]** `restore.help:12-18` — `--include-source` undocumented. `duplicate.help:14-21` — `--no-urls`,
  `--no-magento-commands`, `--verbose`, `--encrypt=` undocumented. `browsersync.help:6` — `freeport [ui]`
  undocumented. `vnc.help:6` — second parameter undocumented.
- **[Standards]** `version.help:23` documents `roll --version`, which `bin/roll` does not handle (verified);
  L38 "See Also: roll env show", a sub-command that does not exist.
- **[Standards]** `start.help:3`, `stop.help:3`, `restart.help:3` describe "the RollDev core services"; the
  commands act on the project environment, as `usage.help` says.
- **[Standards]** `usage.help:58` — `restart` described as `roll env up && roll env down`, the reverse order;
  `magento2/usage.help` has no `magepack` entry; `magerun` listed in both `usage.help:69` and
  `magento2/usage.help:8`.
- **[Standards]** `env-init.help:16-41` — "Environment Types" omits `akeneo`, `php`, `shopware`, `vuejs`.
- **[Language]** "simulair" (similar) ×5 — `usage.help:56-59`, `magento2/usage.help:11`; `sync.help:19`
  "Continously".
- **[Cleanup]** `magento1/usage.help`, `magento2/usage.help`, `wordpress/usage.help` lack the
  `## @description`/`## @category` header every other help file carries (they assign `ENV_TYPE_USAGE`, not
  `ROLL_USAGE`, so the header may be deliberately absent; recorded as an undocumented difference).
- **[Cleanup]** `restore-full.help:1-69` — ~90% verbatim copy of `restore.help`.
- **[Cleanup]** Column alignment: tabs and spaces mixed in `usage.help:24-70` and `magento2/usage.help:10-14`;
  misaligned rows in `backup.help:12-17,28-29`.
- **[Cleanup]** Layout drift: `describe.help`/`doctor.help` show `roll …`-prefixed usage where the others show the
  bare command, and `describe.help` puts `Description:` before `Usage:`; `has-command.help`, `multistore.help`
  use other section orders; `db.help:15` writes an apostrophe as `\047`.
- **[Cleanup]** Product spelling "Typo3"/"Wordpress" (`env-init.help:25-44`, `wordpress/usage.help:5`);
  "pre configured" vs "pre-configured".
- **[Cleanup]** Category metadata: `add-php-ext` is `services`, `composer`/`node`/`npm` `utility`, `magerun`
  `magento2`, `wp` `wordpress` for the same "run a tool in php-fpm" shape; `mydumper`/`myloader` are `database`
  while their directory siblings are `magento2`.
- **[Cleanup]** Trailing whitespace after `) ` closing the heredoc — `duplicate.help:27,35`, `version.help:40`,
  `install.help:52`, `config.help:76`.
- Checked and consistent: every `@description` starts with a verb and ends with a full stop; every command with a
  `.cmd` appears in `commands/usage.help`.

#### Clean files
- `shell`, `bash`, `cli`, `clinotty`, `cliq`, `root`, `rootnotty`, `rootshell`, `debug`, `magerun`, `redis`,
  `tableplus`, `sign-certificate`, `convert`, `copyfromcontainer`, `copytocontainer`, `image-cleanup`, `shutdown`,
  `status`, `add-php-ext`, `magento2-init` `.help`; `magento2/{cache,fixowns,fixperms,grunt,setup-autologin,setup-grunt,theme}.help`.

### CI scripts and workflows

*(coverage: read 3 of 3 scripts and 5 of 5 workflows in full)*

- **[Standards]** `smoke.sh:10,30` — header and usage advertise only `[bash32]`; `native` is valid (L26) and is
  what CI passes.
- **[Cleanup]** `smoke.sh:17` vs L107-108 — `SCRIPT_DIR` computed, then `$(dirname "$0")` recomputed; L35-38 a
  `run()` helper used for one block, hand-written `echo "+ …"` lines for some calls only in the next; seven
  `>&2 echo "FAIL: …"; exit 1` blocks with no helper while `test-interact.sh` has `check()`.
- **[Cleanup]** Error mode differs between siblings: `set -eu` (`smoke.sh:15`, `test-syntax.sh:14`) vs `set -u`
  (`test-interact.sh:6`); `.` vs `source`; `$((pass+1))` vs `$((failed + 1))`.
- **[Cleanup]** `test-interact.sh:24` — `out` assigned, never read; L22 hard-coded `PATH=/usr/bin:/bin`.
- **[Cleanup]** `test-syntax.sh:38` — `sed` over `bin/roll` re-run per `.cmd` file; L24-26 `bash -n` run twice on
  each failing file; L4-12 header records defect history instead of the contract.
- **[Standards]** `shellcheck.yml:34` — `actions/checkout@v3`; the other four workflows use `@v4`.
- **[Cleanup]** `shellcheck.yml:3-22` — `paths:` list duplicated for `push` and `pull_request`; the workflow is named
  "ShellCheck", triggers on `environments/**` and also runs the smoke suite; L45 file list is a copy of the command
  in CLAUDE.md/README.
- **[Cleanup]** `build-documentation.yml:17-28` vs `pages.yml:40-51` — identical Python/Sphinx steps and hard-coded
  `python-version`; `build-documentation.yml` has no branch filter while `pages.yml` is `main`-only.
- **[Standards]** `tag-release.yml:18,28` — unquoted `$VERSION` from a `workflow_dispatch` input used in `echo`
  and `git tag`; L23 `git add ./*`.
- **[Cleanup]** `push-release-to-brew.yml:17-18` — `apt-get install` without `apt-get update`; `curl` without `-f`.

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
- **[Cleanup]** Formatting drift — leading blank first line in 10 files (e.g. `includes/php-fpm.base.yml:1`,
  `magento2/magento2.base.yml:1`), no final newline in 9 (e.g. `akeneo/db.base.yml`, `includes/php-fpm.darwin.yml`,
  `php/php.base.yml`), `volumes:` + `*volumes` block style vs `{ volumes: *volumes }` flow style, the anchor name
  `&volumes` reused in 10 fragments for unrelated content.

#### Files
- **[Cleanup]** `includes/php-fpm.base.yml:23-39` vs L46-63 — `php-fpm` and `php-debug` environment lists identical
  except `PHP_IDE_CONFIG`, while `volumes`/`extra_hosts` already use anchors; the `extra_hosts` pair is defined
  four more times (`selenium.base.yml:6-7`, `magento2.magepack.base.yml:9-10`, `vuejs.base.yml:3-5`).
- **[Cleanup]** `includes/nginx.base.yml:16` — `${XDEBUG_CONNECT_BACK_HOST:-''}` embeds literal quotes in a
  list-style entry; `docker/startpage-service.yml:14` the same with `"in-dev"`.
- **[Cleanup]** `includes/elasticsearch.base.yml:20-27` = `opensearch.base.yml:20-27` (healthcheck and comment);
  divergences inside the twin: `http.cors.*` only for Elasticsearch, `indices.id_field_data.enabled` in the
  OpenSearch base but in a magento2-specific fragment for Elasticsearch.
- **[Cleanup]** `includes/redis.base.yml:7-12` ≈ `valkey.base.yml:16-21`; `dragonfly.base.yml` has no healthcheck
  and does not document that it runs as service `redis` (valkey does, L1-5); volume names mix `dbdata`/`esdata`
  with `redis`/`valkey` and hyphenated `allure-results`; `mongodb.base.yml:8` `MONGO_VERSION` beside `MONGODB_*`.
- **[Cleanup]** `includes/browsersync.base.yml:7-8` = `browsersync.noports.base.yml:4-5`; ports 3000/3001 ×6.
- **[Cleanup]** `includes/allure.base.yml:11-14` — commented-out labels with `# TODO;`; L18-19 map-style env.
- **[Cleanup]** `includes/selenium.base.yml:3` — `hostname: ${ROLL_ENV_NAME}_selenium`, underscore and unquoted,
  where every other fragment uses `"${ROLL_ENV_NAME}-<service>"`.
- **[Cleanup]** `laravel/laravel.base.yml:10-26` ≈ `vuejs/vuejs.base.yml:12-28`; `laravel.base.yml:2-3` re-mounts
  `ssl/certs`, which `php-fpm.base.yml:4` already mounts.
- **[Cleanup]** `magento2/magento2.tests.base.yml:2-13` — service `tmp-mysql` with hostname `…-mysql`, repeats the
  `db.base.yml` credentials block; `magento2.magepack.darwin.yml:2-3` duplicates `magento2.darwin.yml:3-4`;
  `magento2.base.yml:17` magic port `35729`.
- **[Cleanup]** `local/local.base.yml` contains only comments; `wordpress/wordpress.base.yml` is empty;
  `php/php.base.yml:2` defines a placeholder `sample` service.
- **[Cleanup]** `docker/docker-compose.yml:56-62` — service, router and container named `mailhog` running the
  `axllent/mailpit` image; L31 commented-out `log-queries`; `ROLL_SERVICE_DOMAIN:-roll.test` ×7 across the
  `docker/` files, while `config/traefik/traefik.yml:8-9` hard-codes network `roll` and domain `roll.test`.
- **[Language]** `docker/docker-compose.yml:30,33,36` — "dont use hosts nameservers", "prefer 1^4"; `#` without a
  following space. `magento2/init.env:32`, `magento1/init.env:16` — "Set to 1 for enable".
- **[Cleanup]** `magento2/init.env:18` — commented-out `#OPENSEARCH_VERSION=2.19`; `laravel/init.env:9-14` pins
  `MONGO_VERSION` with `ROLL_MONGODB=0`; `akeneo/init.env:19-22` version pins under the "# Web server" heading.

#### Clean files
- `includes/networks.base.yml`, `includes/rabbitmq.base.yml`, `akeneo/akeneo.base.yml`,
  `symfony/symfony.base.yml`, `shopware/shopware.base.yml`, `magento2/elasticsearch.base.yml`.

## Appendix A — Language glossary

No non-English words were found in code, comments, messages or configuration. The language findings are
English misspellings and word-form errors:

| Term (as written) | Intended | Where |
|---|---|---|
| simulair | similar | `commands/usage.help:56-59`, `commands/magento2/usage.help:11` |
| Continously | Continuously | `commands/sync.help:19` |
| it's (possessive) | its | `utils/install.sh:57` |
| dont | don't | `docker/docker-compose.yml:30` |
| Set to 1 for enable | Set to 1 to enable | `environments/magento2/init.env:32`, `environments/magento1/init.env:16` |
| Typo3 / Wordpress | TYPO3 / WordPress | `commands/env-init.help:25-44`, `commands/wordpress/usage.help:5` |

> Renaming persisted names (configuration keys such as the `ROLL_*` variables, compose service and volume
> names) is a contract across `.env.roll` files, compose fragments and existing Docker volumes, not a
> find-and-replace; this report marks the scope, not a migration.

## Appendix B — Coverage & limitations

- **Exhaustive (100%):** every marker in the [automated results](#exhaustive-automated-results-100-coverage)
  table, over 134 shell files and 67 YAML/env files.
- **Read in full:** every in-scope file, split across five reviewers (core 14, backup 6, Magento 2/images 17,
  environment commands 32, help/CI/compose 62 + 8 + 58). Nothing was sampled; supporting greps covered callers in
  files outside each reviewer's cluster.
- **Verified against source:** every security-grade item, every unreachable-code, dead-code and existence claim
  (duplicate `loadEnvConfig`, uncalled `resolveBackupBaseDir`/`extractCommandMetadata`/`setConfig`/`boxinfo`,
  unread `BACKUP_PARALLEL`, unassigned `BACKUP_VERBOSE`, unregistered config keys, the unreachable 2.4.4 and
  `magepack generate` paths), and every help/command mismatch quoted above.
- **Claims dropped after verification:**
  - that `${hostname//./\\.}` in `commands/multistore.cmd:120` expands differently under Bash 3.2 and 5 — both
    3.2.57 and 5.2 print `a\.b\.c`;
  - that `date -Iseconds` (`commands/backup.cmd:255`) is unavailable on macOS BSD `date` — it works on current macOS.
  - The `sha256sum` finding was narrowed: it is present on current macOS and absent only on older releases.
  - That the three env-type `usage.help` fragments lack the shebang and sourcing guard — they carry both; only
    the metadata header is missing.
  - Eight YAML `${VAR:-default}` fallbacks in `docker/` matched the shadowing pattern but are live, because
    `roll svc` loads the global config without applying schema defaults.
- **Not reported by design:** the ShellCheck classes `.shellcheckrc` disables (unquoted expansions, `local x=$(…)`,
  `read` without `-r`, `cd` without `|| exit`, and the rest).
- **Excluded:** `docs/` (user documentation), `.claude/`, `.idea/`, root Markdown files.
- **Not re-derived:** behavioural correctness. Defects whose only angle is behaviour (wrong results, missing
  error paths, unsafe input handling) were noted by the reviewers but are deliberately not listed here.
