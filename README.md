# RollDev

RollDev is a pure-Bash CLI that orchestrates Docker development environments for PHP frameworks and
CMS platforms (Magento 1/2, Laravel, Symfony, TYPO3, Shopware, WordPress, Akeneo, Vue.js, plain PHP).
It contains no application code: every command assembles a `docker compose` invocation from layered
YAML fragments, or runs a command inside one of the resulting containers. A single shared stack
(Traefik, dnsmasq, Mailpit, an SSH tunnel) fronts any number of per-project environments, each
reachable over HTTPS at `https://app.<project>.test/` with a locally trusted certificate.

**macOS and Linux are both first-class, fully supported hosts**, and Windows is supported through
WSL2. Every change has to work on macOS *and* Linux — the two differ in bash version, `sed`/`ping`
flag semantics, file-sync strategy and SSH agent handling, and RollDev runs on developer machines and
on unattended Linux hosts alike.

<!-- include_open_stop -->

## Contents

- [Stack](#stack)
- [Getting started](#getting-started)
- [Architecture](#architecture)
- [Module boundaries & coupling](#module-boundaries--coupling)
- [Environments](#environments)
- [Common tasks](#common-tasks)
- [Machine interface](#machine-interface)
- [Conventions](#conventions)
- [Known issues & improvement points](#known-issues--improvement-points)
- [Audited and clean](#audited-and-clean)
- [Troubleshooting](#troubleshooting)

Release history is in [CHANGELOG.md](CHANGELOG.md).

## Stack

| Concern | Choice | Notes |
|---|---|---|
| Host platforms | **macOS and Linux**, both required; Windows via WSL2 | Enforced at `utils/config.sh:353-369`, which fails on any other `$OSTYPE`. See [Supported platforms](#supported-platforms) |
| Language | Bash, targeting **3.2** | macOS ships bash 3.2.57; no associative arrays anywhere, parallel indexed arrays instead (`utils/config.sh:9-15`, `utils/registry.sh:9-14`) |
| Orchestration | `docker compose` **≥ 2.2.3** | Version gate at `bin/roll:26-30`; v1 (`docker-compose`) is not supported |
| Container images | `ghcr.io/epartment/roll/*` | Built in a **separate repository** (`github.com/epartment/images`); overridable via `ROLL_IMAGE_REPOSITORY` |
| Reverse proxy | Traefik (`traefik:latest`) | File + Docker providers, HTTP→HTTPS redirect (`config/traefik/traefik.yml`) |
| DNS | dnsmasq via `ghcr.io/epartment/roll/dnsmasq` | `address=/.test/127.0.0.1`, upstream Cloudflare (`docker/docker-compose.yml:20-53`) |
| Mail catcher | `axllent/mailpit:latest` | Still named `mailhog` as a service and hostname (`docker/docker-compose.yml:55-63`) |
| DB tunnel | `panubo/sshd:latest` on `127.0.0.1:2222` | TCP forwarding only, key at `~/.roll/tunnel/ssh_key` |
| macOS file sync | Mutagen ≥ 0.11.8 | Only for `magento1`, `magento2`, `shopware` — see [Environments](#environments) |
| Documentation | Sphinx + MyST, published to GitHub Pages | `docs/`, built by `.github/workflows/pages.yml` |
| Distribution | Homebrew tap `epartment/roll/roll` | Release flow in `.github/workflows/tag-release.yml` → `push-release-to-brew.yml` |
| Lint | ShellCheck | `.github/workflows/shellcheck.yml`; the only CI test |

There is no build step, no dependency manifest, and no unit-test suite. `version` holds the version
string (`0.7.2`) and is rewritten by the release workflow.

## Getting started

### Supported platforms

**RollDev must work on both macOS and Linux.** That is a hard requirement, not a best-effort goal:
the tool is installed on developer machines (predominantly macOS) *and* on Linux hosts, including
unattended use where no one is present to work around a platform-specific failure. A change that
works on only one of the two is not finished.

`loadRollConfig` enforces this at runtime: `utils/config.sh:353-369` maps `$OSTYPE` to
`ROLL_ENV_SUBT` and **fails outright on anything else** with
`Unsupported OSTYPE '<value>'`.

| Host | `ROLL_ENV_SUBT` | Status |
|---|---|---|
| macOS (Intel and Apple Silicon) | `darwin` | Fully supported |
| Linux | `linux` | Fully supported |
| Windows via WSL2 | `wsl` | Supported, but no `*.wsl.yml` fragment exists — see finding **M12** |
| Anything else | — | Rejected by `utils/config.sh:366` |

Windows is never a host in its own right; `roll` runs inside the WSL2 Linux distribution. Keep the
code on the WSL filesystem (`~/code/project`), not under `/mnt/c`, or file access is very slow.

Everything below is a real behavioural difference between the two required platforms, not a
cosmetic one. Anything touching these areas needs testing on both:

| Area | macOS (`darwin`) | Linux (`linux`) | Where |
|---|---|---|---|
| Bash version | 3.2.57 (system bash) | usually 5.x | Why the Bash 3.2 constraint exists; use `bash 3.2` compatible syntax only |
| File sync | Mutagen session, named volume for the web root | direct bind mount, no Mutagen | `environments/<type>/<type>.darwin.yml`, `commands/sync.cmd:33-35` (fatals off darwin) |
| `sed -i` | BSD — requires a backup suffix | GNU — suffix optional | Always use `sed_inplace` (`utils/core.sh:167`) |
| Network probe | `ping` (unreliable) | `ping` (unreliable) | `isOnline` probes `https://ghcr.io/v2/` with `curl -m 3` instead, avoiding platform flag differences and ICMP blockage |
| SSH agent socket | fixed host path `/run/host-services/ssh-auth.sock` | `${SSH_AUTH_SOCK}` from the host, and a socat proxy unless UID is 1000 | `environments/includes/php-fpm.darwin.yml` vs `.linux.yml`, `utils/config.sh:445-447` |
| `.test` DNS | automatic via `/etc/resolver/test` | manual — `roll install` only prints a warning | `commands/install.cmd:56-66` |
| Root CA trust | `security add-trusted-cert` | Fedora/CentOS and Debian/Ubuntu paths, with a warning naming the CA file on other distros | `commands/install.cmd:29-58` |
| tunnel key permissions | untouched | `chown root:root` on `ssh_key.pub`, because bind mounts are native | `commands/install.cmd:82-84` |
| Xdebug host | `host.docker.internal` | container gateway address, looked up at runtime | `commands/debug.cmd:13-21` |
| `mapfile` | absent (bash 3.2) | present | `commands/status.cmd:20-28` shows the required fallback |
| CI coverage | `macos-latest`: ShellCheck + Docker-free smoke | `ubuntu-latest`: ShellCheck + Docker-free smoke | `.github/workflows/shellcheck.yml` matrix |

Prerequisites: Docker (Desktop on macOS/Windows, Engine on Linux) with `docker compose` ≥ 2.2.3,
Homebrew, and [gum](https://github.com/charmbracelet/gum) ≥ 0.14.0, which backs every interactive
prompt. The Homebrew formula declares gum as a dependency, so a `brew install` pulls it in; on a
source checkout install it yourself (`brew install gum`, Charm's apt repository, `dnf`/`pacman`, or
a release binary — `roll install` prints the list and warns rather than failing). gum is needed
only for prompts: every one of them is also reachable by flag, environment variable or positional
argument, so scripted and CI use works without it. On macOS, Mutagen is installed automatically on
first `roll sync` if missing.

Install and start the shared services:

```bash
brew install epartment/roll/roll
```

```bash
roll svc up
```

The first `roll svc up` triggers `roll install` (via `assertRollDevInstall`, `utils/install.sh:43`),
which generates a local root CA under `~/.roll/ssl/rootca`, adds it to the system trust store, writes
`/etc/resolver/test` on macOS, generates the tunnel SSH keypair, and appends a `tunnel.roll.test`
block to `/etc/ssh/ssh_config`. Several of those steps need `sudo` and will prompt.

Initialise a project (run from the project root — the directory that will contain `.env.roll`):

```bash
roll env-init myproject magento2
```

```bash
roll env up
```

The project is then served at `https://app.myproject.test/`. Run RollDev from source instead of the
Homebrew copy with `./bin/roll <command>`.

### Running the CLI from source

`bin/roll` resolves its own real path through one level of symlink (`bin/roll:6-14`), which is what
makes the Homebrew symlink install work. Note the consequence: a project brought up by the installed
binary loads its YAML fragments from the Homebrew cellar, not from a checkout. Mixing the two on one
environment can produce a fragment set that does not match either copy.

## Architecture

### Dispatch

`bin/roll` is the single entry point. It sources its libraries in a fixed order — `utils/core.sh`,
`utils/interact.sh`, `utils/config.sh`, `utils/images.sh`, `utils/registry.sh`, `utils/env.sh`,
`utils/backup.sh` — verifies Docker and the compose version, then
resolves the first argument through the command registry and **sources** the matching `.cmd` file
(`bin/roll:98`). Sourcing rather than executing is deliberate: every command runs in the same shell
and can use all globals and helper functions without re-deriving them.

Two consequences follow from `set -e` plus `trap ... ERR` at `bin/roll:2-3` applying to sourced
command bodies:

- A command that lets any statement return non-zero terminates the whole CLI. Commands that shell out
  to Docker therefore clear the trap with `trap '' ERR` before doing so (for example
  `commands/env.cmd:16`).
- Arithmetic idioms that return the arithmetic result as an exit status — `((i++))` evaluating to 0 —
  kill the process. Use `i=$((i + 1))`; the codebase does this consistently.

Argument handling splits into two modes. Commands listed in `ROLL_CMD_ANYARGS` (`bin/roll:43`) pass
every flag through untouched so it reaches `docker compose` or the in-container command; all others
collect positional arguments in `ROLL_PARAMS` and reject unknown flags.

### Command registry

Commands are discovered, never hardcoded. A command is a pair of files: `<name>.cmd` (the script) and
`<name>.help` (usage text, itself a sourced Bash file that sets `ROLL_USAGE`). `initializeRegistry`
(`utils/registry.sh:159`) scans a set of directories with numeric priorities, lower winning, so a user
or a project can override a built-in command by shadowing its name:

| Priority | Directory | Purpose |
|---|---|---|
| 1 | `${ROLL_ENV_PATH}/.roll/commands` | Project-local commands |
| 1 | `~/.roll/commands/<env-type>`, `~/.roll/reclu/<env-type>` | User commands scoped to one environment type |
| 2 | `${ROLL_DIR}/commands/<env-type>` | Built-in commands available only inside that environment type |
| 2 | `~/.roll/commands` | User commands |
| 3 | `~/.roll/reclu` | Third-party command packs |
| 4 | `${ROLL_DIR}/commands` | Built-ins |

`commands/magento2/` and `commands/wordpress/` use the env-type mechanism: `roll magento`,
`roll magepack`, `roll fixowns`, `roll mydumper` and friends simply do not exist outside a `magento2`
project, and `roll wp` only inside `wordpress`.

### Configuration

A project is identified by an `.env.roll` file. `locateEnvPath` (`utils/env.sh:4`) walks up from `pwd`
until it finds one defining both `ROLL_ENV_NAME` and `ROLL_ENV_TYPE`, and resolves the file if it is a
symlink — that is how a sub-stack points at a parent stack.

`utils/config.sh` holds the authoritative schema. `initConfigSchema` (`utils/config.sh:58`) declares
every recognised variable as `type:constraint`, where the constraint is `required`, `optional`, or a
literal default value. Loading proceeds in this order (`loadRollConfig`, `utils/config.sh:311`):

1. `~/.roll/.env.roll`, then legacy `~/.roll/.env` — global settings.
2. `${ROLL_ENV_PATH}/.env.roll` — project settings, overriding global.
3. OS detection sets `ROLL_ENV_SUBT` to `darwin`, `linux`, or `wsl`.
4. `assertValidEnvType` checks that `environments/<type>/<type>.base.yml` exists.
5. `applyEnvTypeDefaults` fills in what the environment type needs — the `magento2` service
   toggles, the non-`local` base services, the DB distribution version — but never overwrites a key
   the project set itself.
6. `setConfigDefault` fills in every schema key that still has no value and carries a literal
   default.
7. `applyVersionPinFallbacks` warns about every enabled service with no version pin and falls back
   to the version the project was already running. "No pin" is judged on the keys step 2 read out of
   the project's own `.env.roll`, not on the resolved value — a version coming from global config
   resolves but pins nothing, since it is absent from the repository a colleague clones.
8. `postProcessConfig` derives image variants (`ROLL_SVC_PHP_VARIANT`, `ROLL_SVC_PHP_NODE`), the
   Xdebug tag, and the nginx template name.

**The order matters.** Env-type defaults have to run before the schema literals, or every
`${VAR:-default}` in step 5 is unreachable — the literal has already given the key a value, and
`:-` only substitutes when unset or empty. Derivations that depend on final input values run last.

Every value is exported, so it reaches `docker compose` both through `--env-file .env.roll` and
through the process environment. Where the two disagree, the exported value wins, so the
`${...:-fallback}` defaults inside the YAML fragments are not the effective defaults; the service
version fallbacks have been removed from the fragments for that reason.

### How a compose invocation is assembled

`commands/env.cmd` is the core of the system. It reads the service toggles and, for each enabled one,
calls `appendEnvPartialIfExists` (`utils/env.sh:90`), which searches a fixed precedence chain and
appends `-f <file>` for **every** match found, so later files layer on top of earlier ones:

```
environments/includes/<name>.base.yml
environments/includes/<name>.<subtype>.yml        # subtype = darwin | linux | wsl
environments/<envtype>/<name>.base.yml
environments/<envtype>/<name>.<subtype>.yml
~/.roll/environments/…                            # same four, user overrides
```

Two further project-level overlays are appended last: `${ROLL_ENV_PATH}/.roll/roll-env.yml` and
`${ROLL_ENV_PATH}/.roll/roll-env.<subtype>.yml` (`commands/env.cmd:173-181`). The final command is:

```bash
docker compose --env-file .env.roll --project-directory <project> -p "$ROLL_ENV_NAME" -f … <params>
```

`ROLL_ENV_NAME` is therefore the Compose project name, which prefixes every container and named
volume. Renaming an environment silently orphans its volumes and brings up an empty database.

`env up` and `env down` also connect and disconnect the peered global services — `traefik`, `tunnel`,
`mailhog` (`utils/core.sh:5`) — into the project's network with `docker network connect`, because they
live in the `roll` Compose project and would otherwise be unreachable. Project networks are labelled
`dev.roll.environment.name`, which is how `roll status` and `roll svc up` enumerate them.

On macOS, `env.cmd` also drives the Mutagen session around the lifecycle: start on `up`, resume if
paused and the `php-fpm` container id is unchanged, pause on `stop`, terminate on `down`
(`commands/env.cmd:239-282`).

### Container exec

Every "run X in the container" command is a thin wrapper that ends in
`roll env exec -u www-data <container> …`, defaulting to `php-fpm` and overridable per project via
`ROLL_ENV_SHELL_CONTAINER`:

| Command | User | TTY | Notes |
|---|---|---|---|
| `roll shell`, `roll bash` | `www-data` | yes | Runs `ROLL_ENV_SHELL_COMMAND` (default `bash`) |
| `roll cli <cmd>` | `www-data` | yes | Arbitrary command |
| `roll clinotty <cmd>` | `www-data` | no (`-T`) | For scripted/piped use |
| `roll cliq <cmd>` | `www-data` | no | As `clinotty`, all output discarded |
| `roll root`, `roll rootnotty`, `roll rootshell` | `root` | per name | Same shape without `-u www-data` |
| `roll debug <cmd>` | `www-data` | yes | Targets `php-debug`, injects `XDEBUG_REMOTE_HOST` |
| `roll composer`, `roll node`, `roll npm`, `roll magerun` | `www-data` | yes | Named binary in the container |
| `roll magento <cmd>` | `www-data` | yes | `magento2` environments only |

### Global services

`roll svc` orchestrates the shared stack: Compose project name is always `roll`, project directory
`~/.roll`, network `roll`. Traefik terminates TLS for `*.test` using certificates from
`~/.roll/ssl/certs`; `svc up` regenerates `~/.roll/etc/traefik/dynamic.yml` from whatever certificates
are present, and signs one for `ROLL_SERVICE_DOMAIN` (default `roll.test`) if absent
(`commands/svc.cmd:54-84`). Portainer and a startpage are optional extra fragments.

## Module boundaries & coupling

RollDev is one Bash package rather than a set of deployable modules, so "component" here means a
directory-level unit with its own responsibility. The verdicts below are about whether that
responsibility is still describable.

| Component | Size | Stated responsibility | Verdict |
|---|---|---|---|
| `bin/roll` | 98 lines | Entry point, dispatch, argument parsing | **Coherent** |
| `utils/core.sh` | 184 lines | Messaging helpers, array/version utilities, network peering | **Coherent** — the three box-drawing functions are one-line wrappers around a shared `box` helper |
| `utils/config.sh` | 946 lines | Config schema, loading, validation, post-processing, `.env.roll` writes | **Coherent**; sole owner of configuration defaults |
| `utils/images.sh` | 655 lines | Service catalog (version key, toggle and image per service), image-tag discovery from the registry, and cleanup of the local images roll runs | **Coherent** |
| `utils/registry.sh` | 461 lines | Command discovery and priority resolution | **Oversized for what it delivers** — ~200 lines serve `roll registry`'s reporting subcommands; the metadata layer they report on is a stub (**M6**) |
| `utils/env.sh` | 108 lines | Env path location, partial precedence, env-type validation | **Coherent** |
| `utils/install.sh` | 63 lines | Host install assertion, SSH config | **Coherent** |
| `commands/env.cmd` | 286 lines | Assemble and run the compose invocation | **Coherent** — the one place that must know everything |
| `commands/backup.cmd`, `restore.cmd`, `restore-full.cmd`, `duplicate.cmd` | 3 929 lines — **57 % of all top-level command code** | Archive, restore, and clone an environment | **Oversized and redundant** — `restore.cmd` and `restore-full.cmd` are ~84 % identical (**M4**) |
| `commands/magento2-init.cmd` | 784 lines | Scaffold a Magento 2 project | **Oversized** — a project generator living in a command file |
| `commands/*.cmd` (wrappers) | 5–25 lines each | One `roll env exec` invocation | **Coherent** |
| `commands/magento2/`, `commands/wordpress/` | 344 lines / 11 lines | Env-type-specific commands | **Coherent**; `commands/magento1/` and both `usage.help`-only directories contain no commands |
| `environments/includes/` | 20 fragments | One service each | **Coherent** |
| `environments/<type>/` | 11 types | Per-type overrides and seeds | **Coherent** — each type has an `init.env` (or documents why it doesn't), and `local` is properly documented |
| `docker/`, `config/` | 290 lines | Shared-services compose and Traefik/OpenSSL config | **Coherent** |
| `docs/` | 3 666 lines / 31 pages | User documentation | **Coherent**, drifting from the code (**M5**) |

### Real coupling map

The declared structure — `bin/roll` sources four libraries, then sources one command — is the easy
part. These are the couplings that are not visible from it:

| A | B | Mechanism | What breaks if separated |
|---|---|---|---|
| `commands/backup.cmd` | `commands/restore.cmd`, `commands/restore-full.cmd` | Undocumented on-disk contract: the staging directory `<cwd>/.roll/backups`, the archive layout, and the metadata JSON. Each file re-derives the path independently (documented in a comment at `commands/backup.cmd:22-35`) | Changing the layout in one file silently breaks the others; `restore-full.cmd` never loads the env config at all, so it resolves paths differently |
| `commands/status.cmd:6` | `docker/docker-compose.yml` | The shared network name is recovered by `grep -A3 'networks:' … \| tail -n1 \| sed`, i.e. by text-parsing YAML | Reordering keys in `docker-compose.yml` breaks `roll status`'s "is RollDev running" check |
| `environments/includes/redis.base.yml` | `environments/includes/dragonfly.base.yml`, `environments/includes/valkey.base.yml` | All three define a service literally named `redis`; Dragonfly and Valkey only swap the image and volume (Valkey adds a `valkey` network alias) | Correct as written — it is what lets `roll redis` and every existing `env.php` work with any of them — but it forces the mutual-exclusion guard at `commands/env.cmd:15-17` (`inMemoryStoreToggleIsUnique` in `utils/config.sh`) |
| `commands/env.cmd:116-120` | `commands/browsersync.cmd` | `env up` shells back out to `roll browsersync freeport` to pick host ports before assembling the compose args | A circular dependency between two commands, evaluated on every `up` with browsersync enabled |
| `docs/index.md:7` | `README.md` | Sphinx `include` with `end-before: <!-- include_open_stop -->` | Keep the marker: anything below it is contributor-facing and stays off the published site |

Two couplings that look wrong but are not: `commands/*.cmd` wrappers re-invoking `${ROLL_DIR}/bin/roll`
as a subprocess is a deliberate choice (a sourced command cannot cleanly re-enter dispatch), and the
`traefik`/`tunnel`/`mailhog` network peering in `utils/core.sh` has to be imperative because the two
Compose projects cannot declare each other's networks.

### Boundary findings

None open. No component has an unclear owner or a circular library dependency. The two that did cost
maintenance time are resolved: the backup family now shares `utils/backup.sh`, and `magento2-init`
is split into re-runnable phases in `utils/magento2-init.sh`.

## Environments

`roll env-init <name> <type>` writes `.env.roll` with five base lines and appends
`environments/<type>/init.env`, expanding `$ROLL_ENV_NAME` and `$GENERATED_APP_KEY` through `envsubst`
(`commands/env-init.cmd:39-53`). The available types and what each actually provides:

| Type | `init.env` | Mutagen (macOS) | Notable defaults from `init.env` |
|---|---|---|---|
| `magento2` | yes | yes | PHP 8.3, Node 22, MariaDB 10.4, ES 8.11, Varnish 7.0, RabbitMQ 3.9, Redis 6.2, `ROLL_INCLUDE_GIT=1` |
| `magento1` | yes | yes | PHP 7.2, Node 12, Composer 1, MariaDB 10.3 |
| `shopware` | yes | yes | PHP 7.4, Node 12, MariaDB 10.4 |
| `laravel` | yes | **no** | PHP 8.3, Node 22, Redis + RedisInsight, seeds `APP_KEY`, `DB_*`, `REDIS_*` |
| `akeneo` | yes | **no** | PHP 7.4, MySQL 8.0, Elasticsearch on |
| `symfony` | yes | **no** | PHP 7.4, Node 12, MariaDB 10.4 |
| `typo3` | yes | **no** | PHP 7.4, Node 12, MariaDB 10.4 |
| `wordpress` | yes | **no** | PHP 7.4, Composer 1, seeds `DB_*`; PHP image variant is `php-fpm-wordpress` |
| `php` | yes | **no** | PHP 8.1, `ROLL_DB=0` |
| `vuejs` | yes | **no** | PHP 8.1, Node 18, MariaDB 10.4; routes `app.` to nginx and `watch.app.` to port 8080 on `php-fpm` |
| `local` | yes | **no** | Network-only; bring your own `.roll/roll-env.yml`. Pins only what its default toggles enable |

Without a Mutagen configuration, macOS falls back to the bind mount from
`environments/includes/php-fpm.base.yml` (`.:/var/www/html:cached`), which works but is markedly
slower for large codebases; `roll sync` refuses to run for those types
(`commands/sync.cmd:40-42`). On Linux and WSL all types bind-mount directly and Mutagen is never used.

For the three synced types, `environments/<type>/<type>.darwin.yml` replaces the bind mount with a
named volume (`appdata:/var/www/html`) and re-mounts only `pub/media` from the host. Two consequences
worth knowing: `var/` and `pub/static/` are excluded from the sync
(`environments/magento2/magento2.mutagen.yml`), so files written there by the host are not visible in
the container; and `ignore.vcs: true` strips `.git` at every depth, which is why `ROLL_INCLUDE_GIT=1`
exists to re-mount the repository root's `.git` explicitly
(`environments/includes/git.base.yml`).

### Service toggles

Registered in `utils/config.sh:77-104`. Each enabled toggle appends the matching fragment from
`environments/includes/`.

| Toggle | Schema default | Service | Exposed at |
|---|---|---|---|
| `ROLL_NGINX` | 1 | nginx | `https://<sub>.<domain>` (priority 2) |
| `ROLL_DB` | 1 | `mariadb` or `mysql` per `DB_DISTRIBUTION` | `db:3306` internally, or via the SSH tunnel |
| `ROLL_REDIS` | 1 | redis | `redis:6379` |
| `ROLL_DRAGONFLY` | 0 | Dragonfly **as the `redis` service** | `redis:6379`; mutually exclusive with `ROLL_REDIS` and `ROLL_VALKEY` |
| `ROLL_VALKEY` | 0 | Valkey **as the `redis` service** (image `valkey:${VALKEY_VERSION}`, volume `valkey`) | `redis:6379`, alias `valkey`; mutually exclusive with `ROLL_REDIS` and `ROLL_DRAGONFLY`. Switching it (or Dragonfly) on derives `ROLL_REDIS=0` when the project does not set it (`applyEnvTypeDefaults`). `magento2-init` picks it for 2.4.8+ |
| `ROLL_VARNISH` | 0 | varnish in front of nginx | takes over the host route (priority 1) and sets `traefik.enable=false` on nginx |
| `ROLL_ELASTICSEARCH` | 0 | elasticsearch | `https://elasticsearch.<domain>` |
| `ROLL_OPENSEARCH` | 0 | opensearch | `https://opensearch.<domain>` |
| `ROLL_ELASTICVUE`, `ROLL_REDISINSIGHT` | 0 | web UIs | own subdomains |
| `ROLL_RABBITMQ` | 0 | rabbitmq | `https://rabbitmq.<domain>` (management UI) |
| `ROLL_MONGODB` | 0 | mongodb | `mongodb:27017` |
| `ROLL_BROWSERSYNC` | 0 | ports published **on `php-fpm`** | the only fragment in `environments/` that publishes host ports |
| `ROLL_SELENIUM`, `ROLL_SELENIUM_DEBUG`, `ROLL_ALLURE` | 0 | test infrastructure | `roll vnc` for the debug VNC session |
| `ROLL_TEST_DB` | 0 | `tmp-mysql` on tmpfs (MySQL 5.7, hardcoded) | Magento integration tests |
| `ROLL_MAGEPACK` | 0 | Magepack bundling | `magento2` only |
| `ROLL_INCLUDE_GIT` | 0 | bind-mounts `.git` into the container | needed on macOS with Mutagen |

For a `magento2` project `ROLL_VARNISH`, `ROLL_ELASTICSEARCH` and `ROLL_RABBITMQ` default to `1`
via `applyEnvTypeDefaults` in `utils/config.sh`, whether or not `init.env` spelled them out. A
value in `.env.roll` still wins.

### Local, test/staging, and production

RollDev is a local-development tool only; nothing here deploys. The one production-shaped concern it
carries is that the images it references are published from a separate repository, so the version of
an image a project gets depends on the tag in `.env.roll` and on what has been pushed to
`ghcr.io/epartment/roll`, not on anything in this checkout.

## Common tasks

Bring up the shared services (needed once per host boot):

```bash
roll svc up
```

Show every running environment and the state of the shared services:

```bash
roll status
```

Show one environment's services, URLs and versions as a table:

```bash
roll env describe
```

Start, stop, and restart the environment in the current project:

```bash
roll env up
```

```bash
roll env down
```

```bash
roll restart
```

Take down every running environment and then the shared services (end of the working day):

```bash
roll shutdown
```

Remove superseded roll images (the untagged previous builds a pull leaves behind) and tagged roll
images no container uses. The superseded half also runs automatically after `svc pull|up` and
`env pull|up` unless `ROLL_IMAGE_AUTO_CLEANUP=0`:

```bash
roll image-cleanup
```

Open a shell in the `php-fpm` container as `www-data`:

```bash
roll shell
```

Run a command in the container without a TTY (for scripts and pipes):

```bash
roll clinotty php bin/magento cache:flush
```

Open a SQL prompt on the project's database:

```bash
roll db connect
```

Import a dump, rewriting `DEFINER` clauses and stripping `GTID_PURGED`/`SQL_LOG_BIN` statements:

```bash
roll db import < dump.sql
```

Add a PHP extension to both the `php-fpm` and `php-debug` containers at runtime:

```bash
roll add-php-ext redis
```

It reloads php-fpm in both containers afterwards, so the site picks the extension up without a
restart. The extension lives in the container layer only and is gone once the containers are
recreated (`roll env down`/`up`, `roll restart`). To have `roll env up` and `roll env start`
re-add it every time, list it (space- or comma-separated) in the project's `.env.roll`:

```bash
ROLL_EXTRA_PHP_EXT=opentelemetry
```

Sign a wildcard certificate for extra hostnames (needed for multi-store setups):

```bash
roll sign-certificate example.test
```

Archive an environment's volumes and configuration:

```bash
roll backup
```

Clone an environment under a new name and domain:

```bash
roll duplicate
```

Inspect the resolved configuration for the current project:

```bash
roll config show
```

See which version this project pins for every service, and whether that service is enabled:

```bash
roll config versions
```

Change one of them, picking from the versions the image actually has:

```bash
roll config version
```

List every command the registry resolved, including user and third-party packs:

```bash
roll registry list
```

Lint the shell sources exactly as CI does:

```bash
shellcheck commands/*.cmd utils/*.sh
```

Build the documentation locally:

```bash
pip install -r docs/requirements.txt
```

```bash
sphinx-build -b html docs docs/_build/html
```

## Machine interface

Everything RollDev does is reachable without a terminal, so it can be driven from CI, a deploy
script, the build server, or an AI assistant. The user-facing guide is
[docs/machine-interface.md](docs/machine-interface.md); this is the contributor summary of what
exists and where it lives.

| Surface | Where |
|---|---|
| `--format json` on `status`, `env describe`, `registry list`, `env doctor` | the respective `.cmd` files; values escaped through `jsonEscape` in `utils/core.sh` |
| `roll has-command <name>` — exit 0/1, no output | `commands/has-command.cmd`, resolves through the registry so add-on commands count |
| `roll env up --wait` | Compose native, made meaningful by the healthchecks in `environments/includes/*.base.yml` |
| `roll env doctor` | `commands/doctor.cmd` |
| `roll config check-pins` / `fix-pins` | `commands/config.cmd` |
| `roll config versions [service]` — pinned versions, or a service's published versions one per line on stdout | `commands/config.cmd`, `utils/images.sh` |
| `roll config version <service> <version>` — set a pin without prompting | `commands/config.cmd` |
| `roll image-cleanup [--dry-run]` — remove (or list) superseded and unused images, never prompts | `commands/image-cleanup.cmd`, `utils/images.sh` |
| Flag-first prompts | `utils/interact.sh` |

Two rules bind anything added here:

1. **Machine-readable output carries no secrets and no ANSI**, and every value goes through
   `jsonEscape` rather than being concatenated raw.
2. **A prompt is never the only route to a value.** Flags and environment variables come first, gum
   runs only on a TTY, and with no terminal the prompt fails naming the flag that would have
   answered it — so an unattended run cannot hang. `.github/scripts/test-interact.sh` asserts this
   and runs in the smoke suite on both platforms.

Note that giving a command a `--flag` means adding it to `ROLL_CMD_ANYARGS` in `bin/roll`, which
changes how `--help` reaches it: roll stops parsing at the first dash and leaves `ROLL_PARAMS`
empty. Such a command must render its own help by sourcing `commands/usage.cmd`, never by
re-invoking `roll <self> --help`, which recurses until killed.
`.github/scripts/test-syntax.sh` enforces this.

## Conventions

These are enforced by review rather than by tooling, except where noted.

- **Every change must work on macOS and Linux.** Both are first-class targets — see
  [Supported platforms](#supported-platforms) for the table of real behavioural differences. CI runs
  a `macos-latest` + `ubuntu-latest` matrix (ShellCheck plus the Docker-free smoke script,
  `.github/scripts/smoke.sh`), but the smoke set only covers commands that need neither a project
  checkout nor a running daemon — anything touching `roll env`/service containers is still on the
  author: run the affected command under `/bin/bash` on macOS before merging. The recurring traps
  are bash 3.2, BSD vs GNU flag semantics (`sed`, `ping`, `stat`), Mutagen-vs-bind-mount file sync,
  and the SSH agent socket path.
- **Bash 3.2 only.** No associative arrays, no `${var^}`/`${var,}` case modification, no `mapfile`
  without a fallback (`commands/status.cmd:20-28` shows the pattern). macOS ships bash 3.2.57 and
  `bin/roll` runs under `#!/usr/bin/env bash`, so a bash-4 construct fails there while passing on
  Linux CI.
- **Every `.cmd` and util script starts with the guard**
  `[[ ! ${ROLL_DIR} ]] && >&2 echo … && exit 1`. All 50 command files currently carry it (verified).
  Scripts are meant to be sourced by `bin/roll`, never run directly.
- **Use the messaging helpers** from `utils/core.sh` — `fatal`, `error`, `warning`, `info`, `success`,
  `boxinfo`, `boxsuccess`, `boxerror` — rather than raw `echo`, so output stays consistent and goes to
  stderr.
- **Gate OS-specific logic on `$OSTYPE`** (`darwin*` vs Linux) and use `sed_inplace`
  (`utils/core.sh:167`) instead of `sed -i`, which differs between BSD and GNU. Prefer
  `${ROLL_ENV_SUBT}` where the config has already been loaded, since it also distinguishes `wsl`.
  When adding an OS-specific YAML fragment, remember that `wsl` gets neither the `.darwin.yml` nor
  the `.linux.yml` variant (finding **M12**).
- **Arithmetic:** `x=$((x + 1))`, never `((x++))` — see [Dispatch](#dispatch).
- **Adding a command:** create `commands/<name>.cmd` + `commands/<name>.help`; the registry picks it
  up with no central list to edit. If it must accept arbitrary pass-through flags, add it to
  `ROLL_CMD_ANYARGS` in `bin/roll:43`. Add it to `commands/usage.help` as well — that file is
  maintained by hand for visibility.
- **Help files define, they do not print.** A `commands/*.help` file only assigns `ROLL_USAGE`;
  `commands/usage.cmd` sources it and does the single `echo -e`. A `.help` file that echoes
  `ROLL_USAGE` itself makes the help render twice.
- **Adding a service:** add the fragment(s) under `environments/includes/` (plus per-type overrides),
  wire a `ROLL_<SERVICE>` toggle into the assembly block in `commands/env.cmd`, and register the
  variable and its default in `initConfigSchema` (`utils/config.sh:58`). Do not rely on a
  `${VAR:-default}` fallback inside the YAML — the schema default is exported and wins.
- **Container images:** anything requiring a binary, package or PHP extension to exist *inside* a
  container belongs in the separate images repository (`github.com/epartment/images`), not here.
- **Documentation:** user-facing docs live in `docs/` and publish to GitHub Pages on push to `main`.
  Update them in the same change as the behaviour they describe.
- **Releases:** run the `Tag Release` workflow with a version; it writes `version`, commits to `main`,
  tags, and opens a draft release. Publishing the release triggers `push-release-to-brew.yml`, which
  regenerates the Homebrew formula in `epartment/homebrew-roll`.
- **Open findings live in three places**, each authoritative for its own scope:
  [Known issues & improvement points](#known-issues--improvement-points) below for defects verified
  against the source or a running environment, [CODE_REVIEW.md](CODE_REVIEW.md) for the behaviour
  findings of the 2026-12-18 review (indexed under
  [Code review findings](#code-review-findings)), and
  [CODE_STANDARDS_REVIEW.md](CODE_STANDARDS_REVIEW.md) for how the code is written (conventions,
  duplication, dead code). Read the matching one before proposing a fix or an improvement. When a
  finding is fixed, delete it from its document, and from the index below, in the same change.

## Known issues & improvement points

Defects found by reading the source, first at version 0.7.2 and since then up to 0.8.7. Items marked
**verified** were reproduced or confirmed against a running container; the rest were read from the
code. Numbering here is independent of the [boundary findings](#boundary-findings) above and of the
numbered findings in [CODE_REVIEW.md](CODE_REVIEW.md), which are indexed under
[Code review findings](#code-review-findings) below.

**Where to start.** M14 is a one-line fix with the largest effect per change. For M13, fix the
config-reload defect it describes under "Before step 2" first, add the smoke checks under "A test net
for step 1", and only then work through its steps in order.

### High

None verified here. [CODE_REVIEW.md](CODE_REVIEW.md) reports two High findings that have not been
re-verified; see [Code review findings](#code-review-findings).

### Medium

**M14. On macOS, every `roll env up` and `roll env start` tears down a working Mutagen sync and
rebuilds it** — `commands/env.cmd:240`. **Verified** (0.8.7, Mutagen 0.18.1, macOS, a `magento2`
project whose sync was already watching for changes).

The block that decides whether to start the sync counts the lines matching
`Connection state: Connected` in `roll sync list` and starts the sync unless there are two. Mutagen
0.18.1 prints `Connected: Yes` for each endpoint instead, so the count is always 0 and the block
always runs `roll sync start`. That terminates the session and creates a new one
(`commands/sync.cmd:48-53`), then waits until the new session has finished its first full scan
(`commands/sync.cmd:57-69`). The paused check in the block above it (`Status: [Paused]`, `env.cmd:229`)
still matches 0.18.1 output.

A warm `roll env up`, with every container already running, took 34.9 s. With only this grep
changed to match both wordings it took 7.6 s, so the needless rebuild costs about 27 s on that
project. A project with more files takes longer, because the full scan is what is being waited on.
The rest of those 7.6 s is mostly M13 (see "Nested calls" below).

*Suggested fix:* match both wordings, `grep -Ei 'Connection state: Connected|Connected: Yes'`. The
minimum Mutagen roll accepts is still 0.11.8 (`commands/sync.cmd:24`); whether that release prints
the old wording was not checked. Stricter still is to read a structured field: Mutagen 0.18 accepts
`mutagen sync list --template`, but which minimum version supports it was not checked either.

**M13. Every `roll` call that runs a command in a container takes 1.6 to 1.9 seconds before that
command starts** — `utils/config.sh:190,200,242,251,309,578`, `utils/registry.sh:168,213`,
`bin/roll:52`, `commands/clinotty.cmd:14`. **Verified** (0.8.7, macOS, bash 3.2, Apple Silicon).

Nobody notices it on one call, but a script pays it every time: a test script with more than 1,200
container calls spent about 40 of its 65 minutes on it, and took 16 to 21 minutes after it switched
to `docker exec`. Most of the time does not go to Docker. One `roll clinotty true` in a `magento2`
project, median of five runs:

| Step | Runs | Total |
|---|---|---|
| Loading the configuration (`loadRollConfig`) | 4 | 970 ms |
| Building the command registry (`initializeRegistry`) | 2 | 415 ms |
| `docker compose version` | 2 | 135 ms |
| `docker compose exec`, the command included | 1 | 100 ms |
| Sourcing the libraries | 2 | 40 ms |
| `docker system info`, the Traefik lookup, choosing the fragments | 1 | 95 ms |
| **Whole call** | | **about 1.77 s** |

Two causes:

- **Lookups that fork.** `findConfigIndex`, `findSchemaIndex`, `getSchema` and `findCommandIndex`
  return their answer with `echo`, so every caller runs them in a `$(…)` subshell: several for each
  of the 73 schema keys and each line of `.env.roll`, on every load. Registering a command forks for
  `basename` and for the index, once per `.cmd` file.
- **The same work several times.** `bin/roll` loads the whole configuration in a subshell only to
  learn `ROLL_ENV_TYPE` (`renderEnvType`), and the command file then loads it again. `roll clinotty`
  starts a second `roll` (`roll env exec`), which repeats all of it, the registry included. `roll cli`
  does the same, and the wrappers around both (`roll magento`, `roll composer`) start a third.

*Nested calls.* Every `roll` started from inside `roll` pays the whole start-up again. Measured on
0.8.7 from source under `/bin/bash`, in a running `magento2` project, median of three runs, with
the processes and checks counted by a copy of roll that logs each one:

| Command | Time | `roll` processes | Config loads | `docker compose version` | `docker system info` | Where the extra processes come from |
|---|---|---|---|---|---|---|
| `roll version` | 0.64 s (0.31 s outside a project) | 1 | 1 | 1 | 0 | none; the config load is `renderEnvType` alone |
| `roll has-command clinotty` | 0.79 s | 1 | 1 | 1 | 0 | none, but the registry is built twice |
| `roll sync list` | 0.88 s | 1 | 2 | 1 | 0 | none; `mutagen sync list` itself takes 9 ms |
| `roll env ps -q php-fpm` | 1.10 s | 1 | 2 | 1 | 1 | none |
| `roll clinotty true` | 1.97 s | 2 | 4 | 2 | 1 | `roll env exec` |
| `roll composer --version` | 2.62 s | 3 | 5 | 3 | 1 | `roll clinotty`, then `roll env exec` |
| `roll magento --version` | 3.08 s | 3 | 6 | 3 | 2 | `roll cli`, then `roll env exec`; `magerun`, `npm`, `node`, `grunt` and `wp` are built the same way |
| `roll redis ping` | 3.13 s | 3 | 6 | 3 | 3 | `roll env ps -q redis` (`commands/redis.cmd:23`), then `roll env exec` (`:33`) |
| `roll db connect -e "SELECT 1"` | 4.24 s | 4 | 8 | 4 | 4 | `roll env ps -q db` (`commands/db.cmd:20`), `roll env exec` to find the client binary (`:41`), `roll env exec` for the client (`:59`); `import` and `dump` are the same |
| `roll env up`, warm, after the M14 fix | 7.6 s | 7 | 14 | 7 | 3 | two `roll sync list` (`commands/env.cmd:229,240`); `roll root chown` and `roll root chmod` for the SSH agent socket (`:256-257`), each starting a `roll env exec` |

The SSH agent step alone takes about 4 s: the same `env up` without `SSH_AUTH_SOCK` took 3.6 s. One
`docker exec -u root` running `chown` and `chmod` together takes 0.04 s.

*Checks that run more often than the command needs them.* Each of these repeats in every nested
`roll` as well:

- `which docker` and `docker compose version` run on every call (`bin/roll:24,30`), including
  `version`, help, `config`, `registry`, `env-init` and `has-command`, which never talk to Docker.
- `renderEnvType` loads the whole configuration (`bin/roll:52`) only to choose the environment-type
  command directories; the command then loads it again. It costs about 0.33 s even for
  `roll version`.
- `locateEnvPath` walks up the directory tree three times per process: from `bin/roll:51`, inside
  `renderEnvType`, and from the command.
- `findCommand` builds the registry inside `$(…)` (`bin/roll:55`), so the result is lost and
  `has-command` (`commands/has-command.cmd:16`) and `registry` build it a second time.
- `assertDockerRunning` (`docker system info`) runs in the wrapper and again in every nested
  `roll env`, four times for one `roll db connect`.
- `env.cmd` looks up the Traefik address (`commands/env.cmd:189`) for every subcommand, `exec` and
  `ps` included. Only the `magepack` and `vuejs` fragments use it, and only when containers are
  created.
- `roll status` runs four `docker ps` per global service (`commands/status.cmd:145-148`), 24 calls
  where one `docker ps` with all four fields would do. It takes 1.75 s.

The nested calls in `commands/env.cmd`, `commands/db.cmd:20`, `commands/redis.cmd:23` and the copy
commands call a bare `roll` from `PATH` rather than `"${ROLL_DIR}/bin/roll"`. When roll runs from a
source checkout, those calls therefore run whichever roll is installed.

Ways to fix it, cheapest first:

1. **Return lookups in a variable instead of `echo`**, and use `${file##*/}` instead of `basename`.
   Tried on a scratch copy, about ten changed lines: 0.73 s instead of 1.77 s, with the same
   `roll env config` output. Not tried on Linux, and not yet with the other environment types.
2. **Load the configuration once per process.** Read only `ROLL_ENV_TYPE` before dispatch, or load in
   the main shell and let the command reuse it. Not tried; after step 1 it should save about 0.15 s.
3. **Let the exec wrappers skip the second `roll`**: find the running container by its Compose labels
   and call `docker exec` directly. That lookup plus `docker exec` takes 0.06 s. It has to keep what
   `roll env exec` gives today: user, TTY, working directory, exit status and the error for a stopped
   environment. The same helper replaces the nested `roll env ps -q <service>` in `db`, `redis`,
   `env up` and the copy commands, and lets `db` run its client-binary probe and the client against
   the container it already found.
4. **Hand finished checks to nested calls.** Export `ROLL_ENV_PATH`, `ROLL_ENV_TYPE` and a marker that
   Docker and Compose were already checked, so a nested `roll` skips `docker compose version`,
   `renderEnvType` and `assertDockerRunning`. Separately, run the Docker checks in `bin/roll` only for
   commands that use Docker. Not tried.
5. **Collapse the repeated calls in `env up` and `status`.** Call `mutagen sync list` once and
   directly in `commands/env.cmd:226-245`, do the SSH socket `chown` and `chmod` in one root exec,
   look up the Traefik address only for `up`, and read all four fields in one `docker ps` in
   `commands/status.cmd`. Not tried, apart from the timings above.

*Before step 2: a second load in one process corrupts pinned versions.* This is a correctness defect
in its own right, and it blocks step 2. `loadRollConfig` clears `ROLL_PROJECT_CONFIG_KEYS`
(`utils/config.sh:367`), but `loadConfigFromFile` returns early for a file it has already read
(`utils/config.sh:274-276`), so the list stays empty. `applyVersionPinFallbacks`
(`utils/config.sh:778`) then treats every service as unpinned and overwrites the pinned versions with
the legacy defaults, and prints the unpinned-versions advisory. **Verified** in a `magento2` project by
sourcing the utils and calling `loadEnvConfig` twice: `OPENSEARCH_VERSION` went from 2.19 to 2.5,
`RABBITMQ_VERSION` from 3.8 to 3.11. Today it is reachable where `commands/usage.cmd:8` loads again
after a command already did (`roll env --help`, and the same for `db`, `redis`, `copytocontainer`). A
step 2 that loads in the main shell and leaves the commands' own `loadEnvConfig` calls in place
would hit it on every command. The fix that serves both is to make a repeat load of the same project
a no-op, and to make a deliberate reload, such as after `restore` rewrites `.env.roll`, reset the
loader's state first. Resetting on every call is also correct, but it keeps every repeat load at full
price.

*A test net for step 1.* Step 1 rewrites the lookups in `utils/config.sh`, and nothing in CI loads
the configuration beyond `env-init` plus `config validate`. Docker-free smoke checks belong in the
same change: pins survive two loads, a version set only in the global file still counts as
unpinned, the `magento2` type defaults switch on Varnish, a search engine and RabbitMQ without
overriding an explicit `0`, and `locateEnvPath` resolves a relative `.env.roll` symlink.

*Code that the same fixes rewrite, with defects of its own.* These were reported by a code review
and traced from the source; none of them was run here (*unverified*):

| Fix | Same code | Defect to fix with it |
|---|---|---|
| Step 3, `db` | `commands/db.cmd:25-31` | The container's `MYSQL_*` values are passed through `eval` on the host, so a value containing `'` breaks every `roll db` subcommand. Read them with a `key=value` loop instead. |
| Step 4, `locateEnvPath` handed to nested calls | `utils/env.sh:21-29` | A relative `.env.roll` symlink is resolved against the working directory instead of the link's directory, so from two levels below a sub-stack it finds the wrong project. |
| Step 5, the SSH agent socket | `commands/env.cmd:255-258` | The block runs for the `local` type too, which has no php-fpm container (`commands/env.cmd:35-37`), so on macOS `env up` would end non-zero after a successful start. |
| Step 5, the SSH agent socket | `utils/config.sh:833-835`, `environments/includes/php-fpm.base.yml:26,49` | On Linux the container only gets the right `SSH_AUTH_SOCK` when the host uid is 1000, and on WSL never. |
| Step 5, the Mutagen block | `commands/env.cmd:226-245` | M14: a rewrite that reads `mutagen sync list` once has to match `Connected: Yes`, or it keeps rebuilding the sync. |

*Smaller repeats, not measured.* `describe.cmd:246` runs a fresh `docker ps -a` although lines 51-59
already read every container's state. `copyfromcontainer.cmd` looks the container up through a
nested `roll env ps` at each of its call sites (lines 20-77) where `copytocontainer.cmd:36` does it
once. `composer.help`, `node.help`, `npm.help`, `magento2/magento.help` and `wordpress/wp.help` start
`roll cli` while their help is being built, to embed the tool's own help: `roll magento --help`
took 3.45 s. That is intended, and only gets faster with M13 itself. `commands/has-command.cmd:16`
looks redundant, but it is the only registry build in the main shell, because the one in `bin/roll`
ran inside `$(…)`; keeping `findCommand` out of a subshell is what removes the second build.

Until then, a script that makes many container calls can do step 3 itself; see
[Troubleshooting](#troubleshooting).

### Low

None open.

### Code review findings

[CODE_REVIEW.md](CODE_REVIEW.md) (2026-12-18, version 0.8.7) holds sixteen behaviour findings, each
with its location, a reproduction or trace, and step-by-step instructions for the fix. It is the
authoritative text for them; this index only says how each relates to the findings above. Apart
from #3, none was re-verified after the review.

| # | Impact | Finding | Relation |
|---|---|---|---|
| 1 | High | `restore --force` deletes the existing volume before the archive is known to extract | Standalone |
| 2 | High | The local root CA is trusted system-wide without name constraints, and its private key is not permission-hardened | Standalone |
| 3 | Medium | A second config load in one process replaces pinned versions with the legacy defaults | **Verified.** Prerequisite for M13 step 2; described under M13 "Before step 2" |
| 4 | Medium | A symlinked `.env.roll` is resolved against the working directory | Fix with M13 step 4 |
| 5 | Medium | SSH agent forwarding is broken on Linux for uids other than 1000, and on WSL | Fix with M13 step 5 |
| 6 | Medium | `roll duplicate` accepts names the config loader rejects | Standalone |
| 7 | Medium | `xz` and `lz4` backup compression cannot work in the helper container | Standalone |
| 8 | Medium | The backup passphrase is passed on the command line | Standalone |
| 9 | Medium | `duplicate` rewrites every store's base URL to one value and waits with fixed sleeps | Standalone |
| 10 | Medium | `roll env up` re-invokes `roll` by bare name a dozen times | Superseded by M13 and M14, which have the measurements; a rewrite must include the M14 grep fix |
| 11 | Medium | No automated check covers the config loader or the backup/restore round trip | The config-loader half is M13's "test net for step 1" |
| 12 | Low | `roll env up` for the `local` type ends with a non-zero exit on macOS | Fix with M13 step 5 |
| 13 | Low | Restore failures end the CLI without the intended message | Standalone |
| 14 | Low | The `cp` fallback in `duplicate` copies the parent directory on bash 3.2 | Standalone |
| 15 | Low | Restore signs a second certificate literally named `*.<domain>` | Standalone |
| 16 | Low | `roll db` evaluates container environment values as shell code | Fix with M13 step 3 |

[CODE_STANDARDS_REVIEW.md](CODE_STANDARDS_REVIEW.md) (same date) only marks where the code departs
from the conventions in this file: style, duplication, dead code, help-text drift. Its
performance-relevant items (bare `roll` from `PATH`, repeated `docker ps`, help files that start
`roll cli`) are already part of M13.

## Audited and clean

Checked during this review and found correct, so the next reader does not re-investigate:

- **The sourcing guard is universal.** All 50 `.cmd` files under `commands/` (including the env-type
  subdirectories) carry the `[[ ! ${ROLL_DIR} ]]` guard. An earlier suspicion that the newer commands
  had skipped it was a measurement error.
- **Cross-platform gating is otherwise applied consistently.** Every OS-specific code path found
  branches on `$OSTYPE` or `${ROLL_ENV_SUBT}` rather than assuming a platform: `sed_inplace`
  (`utils/core.sh:167`) handles the BSD/GNU `sed -i` difference, `commands/sync.cmd:33-35` refuses to
  run off darwin instead of failing obscurely, `commands/debug.cmd:13-21` resolves the Xdebug host
  per platform, `commands/status.cmd:20-28` guards `mapfile`, and `commands/tableplus.cmd` and
  `commands/vnc.cmd` are correctly macOS- and Linux-specific respectively. `isOnline` now probes
  with `curl` instead of `ping`, avoiding platform flag differences. The missing `wsl` fragment
  (**M12**) is handled correctly.
- **Bash 3.2 compliance.** The parallel-indexed-array pattern in `utils/config.sh` and
  `utils/registry.sh` is applied consistently; no associative arrays anywhere. `commands/status.cmd`
  correctly guards its `mapfile` use with a `while read` fallback. Case modification is always done
  via `tr` or the `capitalize` helper function.
- **Arithmetic increments.** No bare `((x++))` remains in `commands/` or `utils/`; the codebase uses
  `x=$((x + 1))`, which is what keeps `set -e` from killing the CLI mid-command.
- **`roll redis` works with Dragonfly and Valkey.** `environments/includes/dragonfly.base.yml` and
  `environments/includes/valkey.base.yml` define the service as `redis` with their own image, so
  `commands/redis.cmd:23`'s lookup of the `redis` service succeeds under every backend (for Valkey
  it runs `valkey-cli`). The mutual-exclusion guard at `commands/env.cmd:15-17` is the necessary
  consequence, not a bug.
- **`roll db connect` and `roll db import` survive MariaDB 11.** The `mysql` client symlink is still
  present in `ghcr.io/epartment/roll/mariadb:11.4` (verified in a running container); only
  `mysqldump` was removed. `roll db` now resolves the client per image (`commands/db.cmd:38`),
  preferring `mariadb`/`mariadb-dump` and falling back to `mysql`/`mysqldump`.
- **`NGINX_TEMPLATE` derivation works.** It is declared `string:optional`, so `setConfigDefault`
  never fills it in and the `${NGINX_TEMPLATE:-…}` chains in `postProcessConfig` resolve as
  written. The apparently redundant trailing `export` lines in the `magento1`/`magento2` blocks are
  harmless because `:-` preserves the value set by the branch above.
- **Compose fragment layering.** `appendEnvPartialIfExists` appends rather than replaces, and Compose
  merges list-valued keys by target path, so `environments/magento2/magento2.darwin.yml`'s
  `appdata:/var/www/html` correctly supersedes the bind mount from
  `environments/includes/php-fpm.base.yml` on macOS. This is the mechanism behind the Mutagen setup,
  not an accident.
- **No secrets in the repository.** The only credentials present are the local development defaults
  (`app`/`app`, `magento`/`magento` in `environments/includes/db.base.yml` and
  `environments/magento2/db.base.yml`) and the documented VNC password in `commands/vnc.cmd`. No
  tokens, keys or customer data. `.gitignore` covers `.idea/`, and no IDE files are tracked.
- **Release plumbing is consistent.** `version` (0.7.2), `commands/version.cmd`, the `Tag Release`
  workflow and the Homebrew formula update form a closed loop with no hardcoded version elsewhere.

Not systematically recorded for this review: the internal logic of `commands/backup.cmd`,
`commands/restore.cmd`, `commands/restore-full.cmd`, `commands/duplicate.cmd`,
`commands/magento2-init.cmd` and `commands/multistore.cmd` beyond their structure and interfaces —
together roughly 4 900 lines. Their boundary problems are recorded above; their internals were not
line-audited, and neither backup nor restore was executed against a live environment.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `Unsupported OSTYPE '…'` | Only macOS and Linux (including WSL2) are supported hosts | See [Supported platforms](#supported-platforms); on Windows run `roll` inside WSL2, never in PowerShell or Git Bash |
| `Environment config could not be found` | No `.env.roll` in the current directory or any parent | Run `roll env-init <name> <type>` from the project root |
| `docker compose version should be 2.2.3 or higher` | Compose v1, or the plugin is missing | Install the Compose v2 plugin; `docker-compose` (hyphenated) is not used |
| `invalid project name "…"` from `roll env up` | `ROLL_ENV_NAME` contains uppercase or an illegal character | Lowercase it in `.env.roll`; note the rename orphans the old volumes |
| A script with many `roll clinotty`, `roll cli` or `roll magento` calls is slow although each command is fast | Every call spends 1.6 to 1.9 seconds starting up (**M13**) | Put several commands in one `roll clinotty sh -c '…'`, or call the container directly: `docker exec -i -u www-data "$(docker ps -q --filter label=com.docker.compose.project=<ROLL_ENV_NAME> --filter label=com.docker.compose.service=php-fpm)" <command>` |
| `roll env up` on macOS prints `Waiting for initial synchronization to complete` although the sync was already running, and takes half a minute or more | The connected check does not match Mutagen 0.18 output, so every `up` rebuilds the sync (**M14**) | The rebuild is slow but ends in a working sync. To skip it, apply the one-line grep change from M14 to `commands/env.cmd:240` in your installed copy |
| Environment comes up on an empty database after a rename | `ROLL_ENV_NAME` is the Compose project name and prefixes every named volume | Bring the environment down, copy `oldname_dbdata` to `newname_dbdata`, bring it up |
| `port is already allocated` on `php-fpm` | `ROLL_BROWSERSYNC=1` publishes fixed host ports on that service — the only fragment that publishes any | Set `ROLL_BROWSERSYNC=0`; verify with `roll env config \| grep published` |
| A command run right after `roll env up` fails to connect to the DB or search engine | No fragment declares a `healthcheck:` and `up` does not pass `--wait`, so it returns when containers *start* | Retry with a wait loop against the service |
| `Mutagen sync sessions are not used on "linux" host environments` | `roll sync` is macOS-only | Expected; Linux and WSL bind-mount directly |
| `Mutagen configuration does not exist for environment type "…"` | Only `magento1`, `magento2` and `shopware` ship a `.mutagen.yml` | Expected; that type uses a bind mount on macOS too |
| `roll db import < dump.sql` exits 0 but no rows change (RollDev 0.8.0–0.8.4) | The client-binary probe in `commands/db.cmd` inherited stdin and drained the dump before the real client ran | Upgrade. On an affected version pipe straight into `roll env exec -T db sh -c 'mariadb -u"$MYSQL_USER" -p"$MYSQL_PASSWORD" "$MYSQL_DATABASE"'` (`mysql` on MySQL images) and check row counts, not the exit code |
| In-container `composer install` reports a missing `.git` in a `vendor/` package | Mutagen's `ignore.vcs: true` strips `.git` at every depth, so source installs have no checkout | Remove the affected `vendor/` directories and re-run `composer install` to force dist installs |
| Files written to `var/` or `pub/static/` on the host are invisible in the container | Both paths are excluded from the Mutagen session | Write through the container (`roll cli`), or `docker cp` into the volume |
| A `roll` subcommand exits 1 printing only its opening `INFO:` lines, on Linux but not macOS | `set -e` plus a statement returning non-zero — classically a bare `((x++))` from 0 — kills the sourced command, and the `ERR` trap is not inherited by functions | Use `x=$((x + 1))`; see [Dispatch](#dispatch) |
| Browser does not trust `*.test` certificates | The root CA was not added, or the browser has its own store | Import `~/.roll/ssl/rootca/certs/ca.cert.pem`; Firefox and Chrome-on-Linux need it added manually |
| `*.test` hostnames do not resolve | dnsmasq is not running, or the resolver is not configured | `roll svc up`; on macOS check `/etc/resolver/test`, on Linux and Windows configure DNS manually — see `docs/configuration/dns-resolver.md` |
| `roll status` says RollDev is not running while containers are up | The shared network name is recovered by text-parsing `docker/docker-compose.yml` | Check that `networks.default.name: roll` is still within three lines of `networks:` in that file |

Full user documentation: [epartment.github.io/rolldev](https://epartment.github.io/rolldev) (sources
in `docs/`). Container images: [github.com/epartment/images](https://github.com/epartment/images).
Issues: [github.com/epartment/rolldev/issues](https://github.com/epartment/rolldev/issues).

## Licence

MIT — see [LICENSE](LICENSE).
