# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Read the README first

[README.md](README.md) is the authoritative description of this repository and is kept current. It is
not a marketing page — it documents the architecture, the platform contract, the conventions, and the
known defects, with `file:line` citations. **Read the sections relevant to your task before editing**,
rather than re-deriving the same facts from the source:

| Question | README section |
|---|---|
| What is this, what is the stack, what versions | [Stack](README.md#stack) |
| How do I install/run it, which hosts are supported | [Getting started](README.md#getting-started), [Supported platforms](README.md#supported-platforms) |
| How does dispatch, the command registry, or config loading work | [Architecture](README.md#architecture) |
| How is a `docker compose` invocation assembled from YAML fragments | [How a compose invocation is assembled](README.md#how-a-compose-invocation-is-assembled) |
| Which environment types and service toggles exist, and what each actually provides | [Environments](README.md#environments) |
| What are the commands people run | [Common tasks](README.md#common-tasks) |
| What are the rules for editing this codebase | [Conventions](README.md#conventions) |
| Which components are too big, duplicated, or wrongly coupled | [Module boundaries & coupling](README.md#module-boundaries--coupling) |
| Is this behaviour a bug, and is it already known | [Known issues & improvement points](README.md#known-issues--improvement-points), and [Code review findings](README.md#code-review-findings) for the 2026-12-18 review |
| Why is `roll` slow, and what order should the fixes go in | M13 and M14 in [Known issues & improvement points](README.md#known-issues--improvement-points) |
| Was this already investigated and found correct | [Audited and clean](README.md#audited-and-clean) |
| A symptom I am debugging | [Troubleshooting](README.md#troubleshooting) |

Everything below is guidance that belongs to *working on* the repository rather than to the repository
itself, so it is not duplicated in the README.

## Before you start

- **Check the known defects before diagnosing anything.**
  [Known issues & improvement points](README.md#known-issues--improvement-points) documents what is
  still open, with a verified root cause — currently two findings, both about speed: **M13**, the
  start-up cost every `roll` call pays and pays again for each nested `roll`, and **M14**, macOS
  `roll env up` rebuilding a working Mutagen sync because its connected check no longer matches
  Mutagen's output. Do not re-derive them, and do not report them as new discoveries. Its "Where to
  start" paragraph gives the order to fix them in: M13 has a correctness prerequisite (a second
  config load in one process corrupts pinned versions) that must be fixed before its step 2. The
  defects that section used to list (`roll db dump`, `roll registry categories` on macOS, magento2
  coming up without Varnish or a search engine, images never refreshing on Linux) were fixed for
  0.8.0 — see [CHANGELOG.md](CHANGELOG.md) rather than expecting them to still reproduce.
- **Check the review documents before fixing or improving anything.**
  [CODE_REVIEW.md](CODE_REVIEW.md) holds sixteen behaviour findings, each with instructions for the
  fix; [Code review findings](README.md#code-review-findings) indexes them and says which ones belong
  in the same change as an M13 step. Only #3 was re-verified, so reproduce a finding before changing
  code for it. [CODE_STANDARDS_REVIEW.md](CODE_STANDARDS_REVIEW.md) marks style, duplication and
  dead code per file, with no fixes; read the section for a file before editing it, and fix what it
  lists for the lines you touch.
- **Check [Audited and clean](README.md#audited-and-clean) before investigating something that looks
  wrong.** It records what was checked and found correct, including two things that read as bugs and
  are not.

## Non-negotiables when editing

These are the constraints most easily broken by a plausible-looking edit. Each is explained in
[Conventions](README.md#conventions) — this is the checklist, not the explanation.

1. **Bash 3.2.** No associative arrays, no `${var^}`, no bare `mapfile`. macOS ships bash 3.2.57, so
   a bash-4 construct passes CI and fails for most users.
2. **macOS *and* Linux.** Both are required targets and they differ in ways that matter; see the
   difference table in [Supported platforms](README.md#supported-platforms). CI runs Ubuntu only.
3. **Keep the sourcing guard** `[[ ! ${ROLL_DIR} ]] && … exit 1` at the top of every `.cmd` and util
   script.
4. **`x=$((x + 1))`, never `((x++))`.** `bin/roll` runs under `set -e` and sources command bodies into
   that shell, so a statement returning non-zero kills the CLI silently.
5. **Register new config in the schema** (`initConfigSchema` in `utils/config.sh`). Do not rely on a
   `${VAR:-default}` fallback inside a YAML fragment — the exported schema value wins, which is why
   eight such fallbacks in `environments/` are currently dead code.
6. **Use the messaging helpers** from `utils/core.sh`, not raw `echo`.

## Container images are built in a separate repository

The Docker images this CLI runs — `php-fpm` and its `magento1`/`magento2`/`wordpress`/`node` variants,
`mariadb`, `mysql`, `nginx`, `elasticsearch`, `opensearch`, `redis`, `varnish`, `rabbitmq`, `dnsmasq` —
are **not built here**. They live in [github.com/epartment/images](https://github.com/epartment/images)
(Dockerfiles plus a GitHub Actions matrix) and are published to `ghcr.io/epartment/roll`. This
repository only references them by tag.

So any change requiring a binary, package, or PHP extension to exist *inside* a container — adding a
CLI tool, baking in a PHP extension, changing a base image — must be made in the images repository,
not here. Nothing in `commands/` or `environments/` can add a tool to a container.

That repository is not part of this checkout and its local path varies per machine. **If a task needs
it, ask the user for the local directory** rather than guessing; there is no derivable location.

## Verifying a change

There is no unit-test suite. What is available:

- **ShellCheck**, run by CI over every shell file in the repository:

  ```bash
  shellcheck commands/*.cmd commands/*/*.cmd commands/*.help commands/*/*.help utils/*.sh .github/scripts/*.sh
  ```

  It passes on a clean checkout, so **any** finding your change produces is yours to fix. `bin/roll`
  itself is not in the gate.

  **A clean local run is not proof the gate is green.** The Ubuntu runner installs ShellCheck from
  apt (0.9.0 on 24.04) while Homebrew ships 0.11.0, and the older version raises findings the newer
  one dropped — SC2002, SC2015 and SC2236 among them — so the macOS leg can pass while Ubuntu fails
  on code neither of you changed. When in doubt, reproduce the Ubuntu leg in a container:

  ```bash
  docker run --rm -v "$PWD":/src:ro ubuntu:24.04 bash -c 'apt-get update -qq && apt-get install -y -qq shellcheck gettext-base docker.io docker-compose-v2 && cp -r /src /repo && cd /repo && shellcheck commands/*.cmd commands/*/*.cmd commands/*.help commands/*/*.help utils/*.sh .github/scripts/*.sh && .github/scripts/smoke.sh native'
  ```

  That also exercises bash 5, which differs from macOS's 3.2 in the other direction: bash 4.4 and
  later apply `set -u` inside arithmetic contexts, so `((x < 1))` on an unset `x` aborts there while
  3.2 substitutes 0.
- **The smoke suite**, which CI runs on both platforms and which needs no Docker daemon and no
  project checkout:

  ```bash
  .github/scripts/smoke.sh bash32     # exercises /bin/bash 3.2 - use this one on macOS
  .github/scripts/smoke.sh native
  ```

  It covers the Docker-free command set, `env-init` + `config validate` in a temporary directory, a
  parse check that catches the bash 3.2 heredoc trap and any command re-invoking its own help, and a
  prompt-contract harness. Anything touching `roll env` or service containers is still on the author.
- **Running the CLI from source:** `./bin/roll <command>`. On macOS invoke it as
  `/bin/bash ./bin/roll <command>` when checking Bash 3.2 compatibility, so the system bash is
  exercised rather than a newer one from `PATH`.
- **Commands that need no Docker daemon** and are useful smoke tests: `roll version`,
  `roll config schema`, `roll registry validate`, `roll registry paths`, and `roll env-init` into a
  temporary directory followed by `roll config validate`.
- **Loading the config in isolation**, to check what a `.env.roll` actually resolves to: source
  `utils/core.sh`, `utils/config.sh`, `utils/registry.sh`, `utils/env.sh` in that order with
  `ROLL_DIR` and `ROLL_HOME_DIR` set, then call `loadEnvConfig <project-path>` and print the
  variables. This is how the effective-defaults findings in the README were confirmed.

Do not claim a change is verified on the strength of a syntax check alone: most of the defects in the
README's findings list are syntactically valid shell.

## Blast radius

RollDev is distributed via Homebrew (`epartment/roll/roll`) and installs itself into `~/.roll` on
first run, so a released change reaches every installed machine on the next `brew upgrade`, and
`assertRollDevInstall` (`utils/install.sh:43`) re-runs `roll install` whenever `bin/roll` is newer than
`~/.roll/.installed`. When changing anything in `commands/install.cmd`, `utils/install.sh`, or the
`~/.roll` layout, verify the **upgrade** path and the **fresh-install** path separately — "it
self-installs, so it is fine" is not an analysis. Several install steps require `sudo` and touch
host-level state (`/etc/resolver/test`, `/etc/ssh/ssh_config`, the system trust store).

## Keeping documentation in sync

- **[README.md](README.md)** — update it in the same change as the behaviour it describes. When a
  finding in [Known issues & improvement points](README.md#known-issues--improvement-points) is
  fixed, **remove** it rather than marking it done; git history is the record. Note that the section
  above `<!-- include_open_stop -->` is inlined into the published documentation home page by
  `docs/index.md`, so keep that marker in place.
- **`docs/`** — user-facing documentation, built with Sphinx and published to
  [epartment.github.io/rolldev](https://epartment.github.io/rolldev) on push to `main`. Update it for
  any user-visible behaviour change. The README is the contributor-facing document; `docs/` is the
  user-facing one, and they should not contradict each other.
- **[CODE_REVIEW.md](CODE_REVIEW.md) and [CODE_STANDARDS_REVIEW.md](CODE_STANDARDS_REVIEW.md)** —
  when you fix a finding, delete it from its document in the same change, and for CODE_REVIEW.md
  also its row in [Code review findings](README.md#code-review-findings). Keep the numbers of the
  remaining findings as they are; the README index refers to them.
- **New gaps you find but do not fix** go into
  [Known issues & improvement points](README.md#known-issues--improvement-points) with a new id
  (never reuse a retired one) and a `file:line` location.
