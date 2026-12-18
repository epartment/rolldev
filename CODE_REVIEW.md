# Code Review Report

**Project:** RollDev (`roll` CLI) · **Reviewed:** 2026-12-18 · **Scope:** `bin/roll`, all of `utils/` except a line audit of `utils/images.sh`, `utils/registry.sh`, `utils/interact.sh` and `utils/magento2-init.sh` (structure only), `commands/env.cmd`, `db.cmd`, `install.cmd`, `sign-certificate.cmd`, `root.cmd`, `usage.cmd`, the backup family (`backup.cmd`, `restore.cmd`, `restore-full.cmd`, `duplicate.cmd`, `utils/backup.sh`) and the php-fpm compose fragments. Not reviewed line by line: `magento2-init`, `multistore`, `doctor`, `describe`, `status`, `svc`, `config.cmd` subcommands, `docs/`. Nothing was run against a live environment except where a finding says "reproduced".
**Conventions applied:** `CLAUDE.md` and `README.md` (Conventions): bash 3.2, macOS and Linux both first-class, sourcing guard, `x=$((x + 1))`, schema-registered config, messaging helpers from `utils/core.sh`, binaries inside containers belong in the separate images repository, no secrets in argv (the rule `openInTablePlus` in `utils/core.sh:200-224` already applies).

**Status:** open. When a finding is fixed, delete it here and its row in the README's
[Code review findings](README.md#code-review-findings) index in the same change, and keep the
numbers of the remaining findings. Several findings belong in the same change as a step of README
finding **M13** (`roll` start-up cost) or **M14** (macOS `env up` rebuilding the Mutagen sync): #3 is
a prerequisite for M13 step 2, #4, #5, #12 and #16 touch the code M13 steps 3 to 5 rewrite, and #10
is superseded by M13 and M14. The index says which is which. Only #3 has been re-verified since the
review; reproduce any other finding before changing code for it.

## Overview

RollDev is a Bash CLI that assembles `docker compose` invocations from YAML fragments and wraps backup, restore and duplication of local development environments. The core dispatch and config schema are careful and well commented, and many earlier traps are visibly fixed. The weak spots are the backup/restore family (a forced restore deletes the existing volume before it knows the archive can be extracted, and two of the four advertised compression formats cannot work with the image they run in), a config loader that corrupts pinned versions when it runs twice in one process, and a system-wide trusted root CA with no name constraints on every developer machine.

| Impact | Count |
|--------|-------|
| Critical | 0 |
| High | 2 |
| Medium | 9 |
| Low | 5 |

## Findings

### 1. [High] [Logic] `restore --force` deletes the existing volume before the archive is known to extract

- **Impact:** High
- **Type:** Logic / data loss
- **Effort:** M
- **Suggested model:** Claude Opus 5.5 — ordering and rollback across a multi-step, partially-failing restore needs careful reasoning.
- **Location:** `utils/backup.sh:378-416` (remove, then create), `utils/backup.sh:446` (decrypt pipeline), `commands/restore.cmd:204-235` and `:280-292` (order of steps)

**Code:**
```bash
if ! rm_output="$(docker volume rm "$volume_name" 2>&1)"; then ...   # old data gone
docker volume create "$volume_name" ...
if echo "$RESTORE_DECRYPT" | gpg ... --decrypt "$backup_file" | docker run ... ubuntu bash -c "cd /data && $tar_cmd ..." 2>/dev/null; then
```

**Why it matters (human):**
An existing environment always has its volumes, so `--force` is the normal way to restore. `restoreVolume` removes the current volume first and only then tries to decrypt and extract the archive. A mistyped decryption password, a truncated archive or a full disk therefore leaves an empty or half-filled volume where the working database used to be, and the error output of gpg/tar is discarded (`2>/dev/null`). The password is only checked for being non-empty (`commands/restore.cmd:213-228`), and volumes are restored before configuration, so the database is the first thing at risk. Traced from the code; not reproduced against a live volume.

**Instruction (for an AI to implement):**
In `utils/backup.sh`, `restoreVolume()` (lines 284-519) currently runs `docker volume rm` (line 389) and `docker volume create` (line 413) before extracting into `/data`. Change it so the old volume is only replaced once extraction has succeeded:
1. Extract into a temporary volume named `${volume_name}_restore_$$` (created with the same `com.docker.compose.*` labels), using the existing per-format extraction commands and the `fix_volume_root` snippet.
2. Only when extraction exits 0: remove the old volume (keep the existing holder-container error reporting), create the final volume, and copy the temporary volume's content into it with one `docker run --rm -v tmp:/from -v final:/to ubuntu sh -c 'cp -a /from/. /to/'`; then remove the temporary volume. On any failure remove the temporary volume and leave the original untouched.
3. Before `stopEnvironment` in `performRestore()` (`commands/restore.cmd:176`) and `performFullRestore()`, when the backup is encrypted, verify the passphrase once by decrypting the smallest `.gpg` file in the backup to `/dev/null` (`gpg --batch --passphrase-fd 0 --decrypt ... >/dev/null`); fail with a clear message before anything is stopped or removed.
4. Stop discarding stderr of the extraction containers; capture it and print it through `logMessage ERROR` on failure.
Constraints: bash 3.2, no `((x++))`, keep `--dry-run` side-effect free, keep the `--force` refusal message for an existing volume without `--force`. Verify by restoring an encrypted backup with a wrong password and `--force` into an environment with data: the original volume must still contain its data afterwards; then restore with the correct password and confirm the data is replaced. Run `.github/scripts/smoke.sh bash32` and the ShellCheck command from `CLAUDE.md`.

---

### 2. [High] [Security] The local root CA is trusted system-wide without name constraints, and its private key is not permission-hardened

- **Impact:** High
- **Type:** Security
- **Effort:** M
- **Suggested model:** Claude Opus 5.5 — touches the install/upgrade path on every machine and needs a safe migration for already-trusted CAs.
- **Location:** `commands/install.cmd:6-25` (key and CA creation), `commands/install.cmd:27-52` (trust), `config/openssl/rootca.conf:83-91` (CA extensions)

**Code:**
```bash
openssl genrsa -out "${ROLL_SSL_DIR}/rootca/private/ca.key.pem" 2048
openssl req -new -x509 -days 7300 -sha256 -extensions v3_ca ...
sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain ...
```

**Why it matters (human):**
`roll install` adds its own CA to the operating system trust store for 20 years, and the CA extensions carry no `nameConstraints`, so the CA can sign a certificate for any domain (a bank, a Git host, a package registry) that the machine will accept. Anyone who obtains `ca.key.pem` can intercept that machine's HTTPS traffic. The key file's mode is never set: `private/` is created with the default umask and the key relies on whichever `openssl` binary is on `PATH` to write it 0600. On one developer machine the key was observed at mode 0775. Since the CLI is installed on every developer machine and build server, this is a fleet-wide trust anchor.

**Instruction (for an AI to implement):**
1. In `config/openssl/rootca.conf`, add to the `v3_ca` section (and `v3_intermediate_ca` if used) `nameConstraints = critical, permitted;DNS:.test, permitted;DNS:test` plus `permitted;DNS:localhost` and `permitted;IP:127.0.0.0/255.0.0.0` only if certificates for those are actually signed (check `commands/sign-certificate.cmd` callers and `commands/svc.cmd`). Keep the `ROLL_SERVICE_DOMAIN` default (`roll.test`) inside the permitted set, and document that a custom non-`.test` service domain is no longer supported, or derive the permitted list from config.
2. In `commands/install.cmd`, create `rootca/private` with `chmod 700`, and after key generation (and on every run, to repair existing installs) `chmod 600` the key.
3. Add an upgrade step: if the existing CA certificate lacks `nameConstraints` (`openssl x509 -noout -ext nameConstraints -in ca.cert.pem` prints nothing), warn and offer (interactive) or require a flag (`roll install --regenerate-ca`) to regenerate the CA, remove the old one from the trust store (macOS `security delete-certificate -c "RollDev Proxy Local CA (...)"`, Debian `rm` + `update-ca-certificates --fresh`, Fedora `rm` + `update-ca-trust`), trust the new one and re-sign every certificate in `~/.roll/ssl/certs`. Do not regenerate silently: every environment's certificates change.
Constraints: `CLAUDE.md` "Blast radius" — verify the fresh-install path and the upgrade path separately on macOS and Linux; several steps need `sudo`. Verify with `openssl x509 -noout -text -in ~/.roll/ssl/rootca/certs/ca.cert.pem | grep -A2 "Name Constraints"`, that `https://app.<env>.test` still validates in a browser, and that a certificate signed for `example.com` with this CA is rejected by `curl`.

---

### 3. [Medium] [Logic] A second config load in the same process replaces every pinned version with the legacy default

> **Re-verified 2026-12-18** in a `magento2` project: after a second `loadEnvConfig`,
> `OPENSEARCH_VERSION` went from 2.19 to 2.5 and `RABBITMQ_VERSION` from 3.8 to 3.11. It blocks
> README M13 step 2 (load the configuration once per process). For that step, prefer making a repeat
> load of the same project a no-op over resetting the loader on every call, which keeps each repeat
> load at full cost; a deliberate reload, such as after `restore` rewrote `.env.roll`, resets first.

- **Impact:** Medium
- **Type:** Logic
- **Effort:** S
- **Suggested model:** Claude Sonnet 5.5 — a contained fix in one function with a clear reproduction.
- **Location:** `utils/config.sh:274-276` (early return for an already-loaded file), `utils/config.sh:365-367` (origin arrays reset), `utils/config.sh:778-800` (fallback writes), callers `commands/usage.cmd:8` after `commands/env.cmd:5`, `commands/db.cmd:5`, `commands/redis.cmd:5`, `commands/copytocontainer.cmd:5`

**Code:**
```bash
# loadConfigFromFile
if isFileLoaded "$config_file" && [[ "$validate_only" == "false" ]]; then
    return 0            # project keys are NOT re-recorded ...
# loadRollConfig
ROLL_PROJECT_CONFIG_KEYS=()   # ... but the record of them was just cleared
```

**Why it matters (human):**
`loadRollConfig` clears the list of keys the project pinned, but `loadConfigFromFile` skips files it has already read, so on a second call nothing refills that list. `applyVersionPinFallbacks` then sees every service as unpinned and overwrites the real values: reproduced with a project pinning `PHP_VERSION=8.3`, `DB_DISTRIBUTION_VERSION=11.4`, `ELASTICSEARCH_VERSION=8.11` — after the second load they read 8.1, 10.4 and 7.17. Today this is reachable through `roll env --help` (and `db`, `redis`, `copytocontainer`), which prints an advisory telling the developer to pin the wrong, older versions; any future command that reloads config before running compose would start the wrong images.

**Instruction (for an AI to implement):**
In `utils/config.sh`, make `loadRollConfig()` (line 350) idempotent. Preferred: at its start, reset the whole loader state — `ROLL_CONFIG_CACHE_KEYS`, `ROLL_CONFIG_CACHE_VALUES`, `ROLL_CONFIG_LOADED_FILES` and the three origin arrays — so each call re-reads global and project files from scratch (this also makes a reload after `restore` rewrote `.env.roll` pick up the new file, which the current skip prevents). Exported variables set by an earlier load must not mask the reload: `setConfigDerived`/`setConfigDefault` check the cache, not the environment, so clearing the cache is sufficient. Alternative if a reset is unsafe: in `loadConfigFromFile`, when returning early for an already-loaded file with `source_label` set, still re-append its keys to the matching origin array. Keep bash 3.2 compatibility (indexed arrays only). Add a smoke check to `.github/scripts/smoke.sh`: create a temp project pinning `PHP_VERSION=8.3`, source the utils as described in `CLAUDE.md` ("Loading the config in isolation"), call `loadEnvConfig` twice and assert `PHP_VERSION` is still `8.3` and no advisory was printed. Run `.github/scripts/smoke.sh bash32` and the ShellCheck command.

---

### 4. [Medium] [Logic] A symlinked `.env.roll` is resolved against the working directory, not the link's directory

- **Impact:** Medium
- **Type:** Logic
- **Effort:** S
- **Suggested model:** Claude Haiku 5.5 — a one-function fix with a reproducible test.
- **Location:** `utils/env.sh:21-29`

**Code:**
```bash
ROLL_ENV_PATH="$(
    cd "$(dirname "$( (readlink "${ROLL_ENV_PATH}/.env.roll" || echo ...) )")" >/dev/null && pwd
)"
```

**Why it matters (human):**
Sub-stacks point at a parent stack with a relative symlink such as `sub/.env.roll -> ../.env.roll`. `readlink` returns `../.env.roll`, and `cd ..` is then evaluated relative to the shell's current directory, not to `sub/`. Run from `sub/` it works by coincidence; run from `sub/deeper/` it resolves to `sub/` instead of the parent (reproduced). Compose then gets the wrong `--project-directory`, so the relative bind mount `.${ROLL_WEB_ROOT}/:/var/www/html` and the `.roll/roll-env.yml` overlays point at the wrong tree.

**Instruction (for an AI to implement):**
In `utils/env.sh`, `locateEnvPath()`, resolve the link relative to the directory that contains it: `cd "${ROLL_ENV_PATH}" && cd "$(dirname "$(readlink .env.roll || echo .env.roll)")" && pwd`, inside the existing subshell. Keep `pwd -P` semantics consistent with line 5 and keep it bash 3.2 and BSD-compatible (no `readlink -f`, which BSD `readlink` lacks on older macOS). Add a smoke case to `.github/scripts/smoke.sh`: `parent/.env.roll`, `parent/sub/.env.roll -> ../.env.roll`, assert `locateEnvPath` returns `parent` from `parent/sub` and from `parent/sub/deeper`. Run the smoke suite under `/bin/bash` on macOS and the ShellCheck command.

---

### 5. [Medium] [Logic] Agent forwarding is broken on Linux for any uid other than 1000, and on WSL

- **Impact:** Medium
- **Type:** Logic
- **Effort:** S
- **Suggested model:** Claude Sonnet 5.5 — small change, but it spans config derivation and three compose fragments per platform.
- **Location:** `utils/config.sh:832-835`, `environments/includes/php-fpm.base.yml:26,49`, `environments/includes/php-fpm.linux.yml:1-6`

**Code:**
```bash
if [[ "${ROLL_ENV_SUBT}" == "linux" && "$(id -u)" == "1000" ]]; then
    export SSH_AUTH_SOCK_PATH_ENV="/run/host-services/ssh-auth.sock"
fi
# php-fpm.base.yml:  SSH_AUTH_SOCK=${SSH_AUTH_SOCK_PATH_ENV:-/tmp/ssh-auth.sock}
# php-fpm.linux.yml: ${SSH_AUTH_SOCK:-/dev/null}:/run/host-services/ssh-auth.sock
```

**Why it matters (human):**
On Linux (and on WSL, which also gets the `.linux.yml` fragment) the host agent socket is always mounted at `/run/host-services/ssh-auth.sock`, but `SSH_AUTH_SOCK` inside the container only points there when the host user has uid 1000 and the subtype is exactly `linux`. Every other Linux user — a second account, a build-server user, any WSL user — gets `SSH_AUTH_SOCK=/tmp/ssh-auth.sock`, a path that does not exist, so `git` and `composer` over SSH inside the container fail without the forwarded key. Traced from the fragments and the derivation; not run on Linux.

**Instruction (for an AI to implement):**
In `utils/config.sh` `postProcessConfig()`, set `SSH_AUTH_SOCK_PATH_ENV="/run/host-services/ssh-auth.sock"` whenever `ROLL_ENV_SUBT` is `linux` or `wsl`, dropping the uid check (the mount in `php-fpm.linux.yml` does not depend on uid). Check with `git log -S 'id -u)" == "1000"'` whether the uid gate had a documented reason (for example a socket permission issue for other uids) and, if so, solve that instead — `commands/env.cmd:255-258` already chowns the socket to `www-data`. Verify on a Linux host with a non-1000 user: `roll env up`, then `roll clinotty ssh-add -l` lists the host's keys. Update the Linux row in README "Supported platforms" if it mentions the limitation. Run ShellCheck and the smoke suite.

---

### 6. [Medium] [Logic] `roll duplicate` accepts names the config loader rejects

- **Impact:** Medium
- **Type:** Logic
- **Effort:** S
- **Suggested model:** Claude Haiku 5.5 — align one regex with another.
- **Location:** `commands/duplicate.cmd:112` vs `utils/config.sh:224-225`

**Code:**
```bash
if [[ ! "$name" =~ ^[a-zA-Z0-9_-]+$ ]]; then                       # duplicate.cmd
... ! "$value" =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then fatal "ROLL_ENV_NAME=..."  # config.sh
```

**Why it matters (human):**
`duplicate` allows uppercase letters and a leading `-` or `_`, copies the whole project, writes the name into the copy's `.env.roll` (`commands/duplicate.cmd:575`) and then runs `roll env up` there, which dies with the "ROLL_ENV_NAME is invalid" fatal. The user is left with a half-made sibling directory, and every later `roll` command in it fails until the file is edited by hand.

**Instruction (for an AI to implement):**
In `commands/duplicate.cmd`, `validateDuplicateName()` (line 103), use the same pattern as `validateConfigValue` in `utils/config.sh`: `^[a-z0-9][a-z0-9_-]*$`, and put the regex in one place — add a function `isValidEnvName` to `utils/config.sh` used by both, so they cannot drift again. Make the error message say lowercase is required and why (it becomes the Compose project name). Verify `roll duplicate MyCopy` and `roll duplicate -x` fail before any copying, and `roll duplicate my-copy` still passes validation. Run ShellCheck and the smoke suite.

---

### 7. [Medium] [Logic] `xz` and `lz4` compression cannot work: the helper container has neither tool

- **Impact:** Medium
- **Type:** Logic
- **Effort:** S
- **Suggested model:** Claude Sonnet 5.5 — a few call sites in two files, plus deciding between installing tools and streaming.
- **Location:** `commands/backup.cmd:314-333` (volume backup), `utils/backup.sh:441-444,470-497` (volume restore)

**Code:**
```bash
docker run ... ubuntu bash -c "tar -cf - /data | lz4 -9 > /backup/${service_name}.tar.lz4"
local tar_cmd="tar -c${tar_compression_flag}vf ..."   # J for xz
```

**Why it matters (human):**
Backup and restore run `tar` inside the stock, unpinned `ubuntu` image. That image ships neither `xz` nor `lz4` (probed: `command -v` finds neither; `tar -cJf` exits 2 with "Child returned status 127"). So `--compression=xz` and `--compression=lz4`, both advertised in `docs/backup-restore.md`, fail for every volume, and an archive in either format can never be restored. The failure is reported, so no data is silently lost, but half of the documented options are dead.

**Instruction (for an AI to implement):**
Stop depending on tools inside the helper image for compression: in `commands/backup.cmd` `backupVolume()`, run `tar -cf - /data` in the container (stdout) and compress on the host with `getCompressionCommand` (`gzip -9`, `xz -9`, `lz4 -9`), using `set -o pipefail` in a subshell as `performBackup` already does at `commands/backup.cmd:837-844`; check the host tool exists first (`command -v`) and fail with a clear message naming the missing tool (macOS has no `lz4` by default). Mirror this in `utils/backup.sh` `restoreVolume()`: decompress on the host and pipe the plain tar into `docker run -i ... tar -xf - --strip-components=1`. Also pin the helper image to a specific tag (e.g. `ubuntu:24.04`) in one variable used by backup, restore and the volume-root fix. Keep `--exclude-logs` behaviour. Verify by backing up and restoring an environment with each of `gzip`, `xz`, `lz4`, `none`, comparing a row count in the restored database. Run ShellCheck and the smoke suite.

---

### 8. [Medium] [Security] The backup passphrase is passed on the command line

- **Impact:** Medium
- **Type:** Security
- **Effort:** S
- **Suggested model:** Claude Haiku 5.5 — mechanical switch to `--passphrase-fd`, already used on the restore side.
- **Location:** `commands/backup.cmd:497-500`, `commands/backup.cmd:532-535`; flags `commands/backup.cmd:60-61` (`--encrypt=<pw>`), `commands/restore.cmd:90` (`--decrypt=<pw>`)

**Code:**
```bash
gpg --batch --yes --cipher-algo AES256 --compress-algo 1 \
    --symmetric --passphrase "$passphrase" --output "$encrypted_file" "$file"
```

**Why it matters (human):**
Every `gpg` call during an encrypted backup has the passphrase in its argument list, readable by any process on the host for the duration of each file's encryption. The project already treats this as a defect elsewhere (`openInTablePlus`, `utils/core.sh:200-224`) and the restore side correctly uses `--passphrase-fd 0`. The `--encrypt=<pw>` and `--decrypt=<pw>` flags put it in `roll`'s own argv and shell history too.

**Instruction (for an AI to implement):**
In `commands/backup.cmd` `encryptBackup()`, replace `--passphrase "$passphrase"` with `--passphrase-fd 0` and feed it with `printf '%s' "$passphrase" | gpg ...` in both loops (tar files, config files). Add `--pinentry-mode loopback` if the target GnuPG (2.1+) needs it for `--passphrase-fd` in batch mode — test on macOS (Homebrew gnupg) and Ubuntu. In `commands/backup.help` and `commands/restore.help` (and `docs/backup-restore.md`), recommend the prompting forms `--encrypt` / `--decrypt` and an environment variable (e.g. `ROLL_BACKUP_PASSPHRASE`, read only from the environment, not from `.env.roll`) for unattended use, and mark the `=<pw>` forms as exposing the passphrase. Keep the `=<pw>` forms working for compatibility. Verify an encrypted backup still restores, and that `ps -ww -o args` sampled from a script during the backup shows no passphrase. Run ShellCheck and the smoke suite.

---

### 9. [Medium] [Logic] `duplicate` rewrites every store's base URL to one value and waits with fixed sleeps

- **Impact:** Medium
- **Type:** Logic
- **Effort:** M
- **Suggested model:** Claude Sonnet 5.5 — Magento URL scoping plus a readiness check, contained in one file.
- **Location:** `commands/duplicate.cmd:346` (`sleep 5`), `:372-417` (`updateMagento2Urls`), `:460-478` (Magento 1, WordPress)

**Code:**
```bash
sleep 5
... "UPDATE core_config_data SET value = '${new_url}' WHERE path IN ('web/unsecure/base_url', 'web/secure/base_url');" | roll db import
```

**Why it matters (human):**
The update has no `scope`/`scope_id` filter, so a multi-website or multi-store-view shop ends up with every scope pointing at `https://app.<name>.test/`, breaking store separation in the copy. The database update runs after a fixed `sleep 5` following `env up -d`; on a slow machine or a large database the DB is not accepting connections yet and the duplicate aborts (the command runs under `set -e`). Traced from the code; not run.

**Instruction (for an AI to implement):**
In `commands/duplicate.cmd`:
1. Replace `sleep 5` in `updateDatabaseUrls()` with a bounded readiness loop that runs `"${ROLL_DIR}/bin/roll" db connect -e 'SELECT 1'` (non-interactive) every 2 s for up to 120 s and fails with a clear message on timeout. Replace `sleep 10` in `updateMagento2Urls()` likewise; the existing `php -v` retry loop can stay.
2. Rewrite URLs by replacing the source environment's host inside each value rather than overwriting it: read the old domain from the source `.env.roll` `TRAEFIK_DOMAIN`, and `UPDATE core_config_data SET value = REPLACE(value, '<old domain>', '<new domain>') WHERE path LIKE 'web/%url%'` — this keeps per-scope hosts (e.g. `nl.<old>` → `nl.<new>`) and covers media/static URLs. Escape both values for SQL (`'` doubled) even though the name is validated. Apply the same approach to `wp_options` (`home`, `siteurl`) and the Magento 1 branch. Do the same host replacement in `updateMagentoEnvPhp()` instead of the current regex that sets every `base_url` to one value.
Constraints: bash 3.2; keep `--no-update-urls` and `--dry-run` behaviour. Verify on a two-website Magento 2 copy that `SELECT scope, scope_id, path, value FROM core_config_data WHERE path LIKE 'web/%url%'` shows each scope's own host rewritten. Run ShellCheck and the smoke suite.

---

### 10. [Medium] [Performance] `roll env up` re-invokes `roll` by bare name a dozen times

> **Superseded by README M13 and M14**, which hold measured timings and process counts. The rewrite
> below still applies, with one addition: the connected check at `commands/env.cmd:240` must also
> match Mutagen 0.18's `Connected: Yes` (M14), or `env up` keeps rebuilding a working sync.

- **Impact:** Medium
- **Type:** Performance / maintainability
- **Effort:** M
- **Suggested model:** Claude Opus 5.5 — reshaping control flow in the one file every environment start goes through, with macOS-only Mutagen paths.
- **Location:** `commands/env.cmd:41-42`, `:216-251`, `:256-257`; `commands/db.cmd:20`

**Code:**
```bash
&& [[ $(roll env ps -q php-fpm) ]] \
&& [[ $(docker container inspect $(roll env ps -q php-fpm) --format '{{ .State.Status }}') = "running" ]] \
&& [[ $(roll env ps -q php-fpm) = $(roll sync list | grep -i 'URL: docker' | awk -F'/' '{print $3}') ]]
```

**Why it matters (human):**
Each nested `roll` call reloads the whole CLI and config (measured: about 0.5 s for `roll version`, 0.74 s for a config read). `env up` on macOS can spawn around a dozen of them (`browsersync freeport` ×2, `sync list` ×3, `env ps` ×6, `root` ×2), adding several seconds to every start and to every scripted run of many environments. They are also called as bare `roll`, which resolves through `PATH`: when a contributor runs `./bin/roll env up` from a checkout, the nested calls run the installed Homebrew version instead, mixing two versions of the code in one command. Other call sites in the same file correctly use `"${ROLL_DIR}/bin/roll"`.

**Instruction (for an AI to implement):**
In `commands/env.cmd`: (1) replace every bare `roll` call with `"${ROLL_DIR}/bin/roll"`; grep `commands/` and `utils/` for other bare `roll ` invocations (excluding user-facing message strings) and fix them the same way. (2) In the Mutagen resume/start blocks (lines 227-245), call `docker compose ... ps -q php-fpm` once directly with the already-assembled `DOCKER_COMPOSE_ARGS` (no nested `roll`) and store it in a variable; call `roll sync list` once and parse both the paused status and the URL from the same output. (3) Compute both browsersync ports in one call if `commands/browsersync.cmd` can return two. Keep behaviour identical on Linux (blocks are darwin-only). Verify with `time ./bin/roll env up` before and after on macOS with Mutagen, and that a paused sync still resumes and a missing sync still starts. Run ShellCheck and the smoke suite.

---

### 11. [Medium] [Testing] No automated check covers the config loader's invariants or the backup/restore round trip

- **Impact:** Medium
- **Type:** Testing
- **Effort:** M
- **Suggested model:** Claude Sonnet 5.5 — writing harness cases against well-described behaviour.
- **Location:** `.github/scripts/smoke.sh`, `.github/workflows/shellcheck.yml`

**Why it matters (human):**
Findings 3 and 4 are reproducible in a few lines without Docker, yet nothing in CI exercises `loadRollConfig`/`locateEnvPath` beyond `env-init` + `config validate`. The backup family (over 2 000 lines, deleting and recreating volumes) has no automated round trip at all, so regressions such as finding 7 ship unnoticed.

**Instruction (for an AI to implement):**
Extend `.github/scripts/smoke.sh` with a Docker-free "config" section that sources the utils as described in `CLAUDE.md` ("Loading the config in isolation") and asserts: pinned versions survive two loads; a version set only in the global file is reported as unpinned; `applyEnvTypeDefaults` enables Varnish/search/RabbitMQ for `magento2` without overriding an explicit `0`; `locateEnvPath` through a relative symlink from a nested directory. Add a separate, opt-in CI job on `ubuntu-latest` (Docker is available there) that creates a throwaway `php` environment, writes a marker into a named volume, runs `roll backup` for each compression format, wipes the volume and runs `roll restore --force`, then checks the marker. Keep the existing smoke suite runnable under `/bin/bash` 3.2 on macOS. Run both locally before pushing.

---

### 12. [Low] [Logic] `roll env up` for the `local` type ends with a non-zero exit on macOS

- **Impact:** Low
- **Type:** Logic
- **Effort:** S
- **Suggested model:** Claude Haiku 5.5 — one guard.
- **Location:** `commands/env.cmd:255-258`

**Code:**
```bash
if ([[ "${ROLL_PARAMS[0]}" == "up" ]] || ...) && [[ -n "${SSH_AUTH_SOCK:-}" ]]; then
    roll root chown www-data /run/host-services/ssh-auth.sock
```

**Why it matters (human):**
The `local` type never gets the php-fpm fragment (`commands/env.cmd:35-37`), but the agent-socket fix-up runs for every type whenever `SSH_AUTH_SOCK` is set, which it always is on macOS. `roll root` then targets a container that does not exist, and under `set -e` the command exits non-zero after the environment came up successfully — scripts and CI treat that as a failed start. Traced from the code; not run.

**Instruction (for an AI to implement):**
In `commands/env.cmd`, guard the block at lines 255-258 with `[[ ${ROLL_ENV_TYPE} != local ]]` and with a check that the shell container is running (reuse the php-fpm id if finding 10 introduced a variable). Keep the chown for all other types. Verify `roll env up; echo $?` prints 0 for a `local` env and that `ssh-add -l` still works inside php-fpm for a `magento2` env. Run ShellCheck.

---

### 13. [Low] [Error handling] Restore failures end the CLI without the intended message

- **Impact:** Low
- **Type:** Error handling
- **Effort:** S
- **Suggested model:** Claude Haiku 5.5 — local `set -e`-safe rewrites.
- **Location:** `commands/restore.cmd:204-208`, `utils/backup.sh:675-708`

**Code:**
```bash
backup_path=$(extractBackupArchive "$backup_id")
if [[ $? -ne 0 ]]; then      # never reached: errexit fires on the assignment
...
find "$config_source_dir" -type f | while read -r config_file; do ... return 1 ... done
```

**Why it matters (human):**
Under `bin/roll`'s `set -e`, a failing command substitution in a plain assignment exits immediately, so "Backup not found" is never printed for an unknown ID (the same file already documents and fixes this pattern at lines 603-607). In `restoreConfigurations`, `return 1` inside the piped `while` only leaves the subshell; the pipeline's failure then exits the CLI silently (no ERR trap in functions), after the volumes were already restored.

**Instruction (for an AI to implement):**
In `commands/restore.cmd` `performRestore()`, write `backup_path=$(extractBackupArchive "$backup_id") || { logMessage ERROR "Backup not found: $backup_id"; exit 1; }` and do the same for the `findLatestBackup` call at line 190. In `utils/backup.sh` `restoreConfigurations()`, replace the `find | while` pipeline with `while IFS= read -r -d '' config_file; do ...; done < <(find "$config_source_dir" -type f -print0)` so `return 1` returns from the function, and have callers report "configuration restore failed; volumes were restored" before exiting. Verify `roll restore 0000000000` prints the not-found message and exits 1. Run ShellCheck and the smoke suite.

---

### 14. [Low] [Logic] The `cp` fallback in `duplicate` copies the parent directory on bash 3.2

- **Impact:** Low
- **Type:** Logic
- **Effort:** S
- **Suggested model:** Claude Haiku 5.5 — one-line fix.
- **Location:** `commands/duplicate.cmd:558-559`

**Code:**
```bash
cp -r "$current_dir"/.* "$target_dir/" 2>/dev/null || true
```

**Why it matters (human):**
When `rsync` is absent, `"$current_dir"/.*` matches `.` and `..` in bash 3.2, so `cp -r` copies the parent directory — every sibling project, including the new target — into the target. `rsync` is present on most hosts, so this path is rare, but when taken it can fill the disk; errors are discarded.

**Instruction (for an AI to implement):**
In `commands/duplicate.cmd`, replace both fallback `cp` lines with `(cd "$current_dir" && tar -cf - --exclude=<same excludes as the rsync branch> .) | (cd "$target_dir" && tar -xf -)`, or make `rsync` a hard requirement with a clear error. Honour the same exclude list the rsync branch uses. Verify by temporarily shadowing `rsync` on `PATH` and duplicating a small environment. Run ShellCheck.

---

### 15. [Low] [Logic] Restore signs a second certificate literally named `*.<domain>`

- **Impact:** Low
- **Type:** Logic
- **Effort:** S
- **Suggested model:** Claude Haiku 5.5 — delete a redundant block.
- **Location:** `utils/backup.sh:754-765`, `commands/sign-certificate.cmd:15-21`

**Why it matters (human):**
`sign-certificate <domain>` already adds `*.<domain>` as a SAN. `signEnvironmentCertificate` then calls it again with `*.<domain>`, which writes key/cert files whose names start with `*`, regenerates a key on every restore, and adds a `*.*.<domain>` SAN. Traefik loads every file in the certs directory, so these accumulate.

**Instruction (for an AI to implement):**
In `utils/backup.sh` `signEnvironmentCertificate()`, remove the wildcard signing block (lines 754-765), and skip signing entirely when `${ROLL_SSL_DIR}/certs/${domain}.crt.pem` already exists and is not expiring within 30 days (`openssl x509 -checkend 2592000`). Keep the `svc up traefik` refresh only when a certificate was actually created. Verify a restore leaves exactly one `<domain>.crt.pem`/`.key.pem` pair and the site still serves a valid certificate. Run ShellCheck.

---

### 16. [Low] [Logic] `roll db` evaluates container environment values as shell code

- **Impact:** Low
- **Type:** Logic
- **Effort:** S
- **Suggested model:** Claude Haiku 5.5 — replace `eval` with a read loop.
- **Location:** `commands/db.cmd:25-31`

**Code:**
```bash
eval "$(docker container inspect ${DB_CONTAINER} --format '... {{ index . 0 }}='\''...'\''...' | grep "^MYSQL_")"
```

**Why it matters (human):**
Values are wrapped in single quotes and `eval`ed on the host. A password or database name containing `'` (set in a project's compose overlay) breaks every `roll db` subcommand, and a crafted value would run as host shell code. Low risk in practice because the values come from the project's own config.

**Instruction (for an AI to implement):**
In `commands/db.cmd`, replace the `eval` with a loop over `docker container inspect "$DB_CONTAINER" --format '{{range .Config.Env}}{{println .}}{{end}}'` that, for lines starting with `MYSQL_`, splits on the first `=` (`key="${line%%=*}"; value="${line#*=}"`) and assigns via `printf -v` (bash 3.1+) only for an allowlist: `MYSQL_USER`, `MYSQL_PASSWORD`, `MYSQL_DATABASE`, `MYSQL_ROOT_PASSWORD`. Quote `"${DB_CONTAINER}"`. Verify `roll db connect -e 'SELECT 1'`, `roll db import < file.sql` and `roll db dump` still work, and that a password containing `'` set via `.roll/roll-env.yml` connects. Run ShellCheck.
