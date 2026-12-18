#!/usr/bin/env bash
##
## Docker-free smoke test for the `roll` CLI.
##
## Exercises commands that need neither a running Docker daemon nor an existing project checkout,
## so platform-specific regressions (bash 3.2 syntax, BSD vs GNU tool differences) surface without
## needing the full Docker-backed environment stack. Run from CI (macos-latest + ubuntu-latest) or
## locally.
##
## Usage: smoke.sh [native|bash32]
##   native (default)  invoke roll via its own #!/usr/bin/env bash shebang, and source the utils
##                     with the first bash on PATH
##   bash32            invoke roll and source the utils under /bin/bash, to exercise bash 3.2.57 on
##                     macOS rather than whatever newer bash happens to be first on PATH

set -eu

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
ROLL_DIR="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"

MODE="${1:-native}"

case "${MODE}" in
  bash32)
    ROLL_BIN=(/bin/bash "${ROLL_DIR}/bin/roll")
    SHELL_BIN=(/bin/bash)
    ;;
  native)
    ROLL_BIN=("${ROLL_DIR}/bin/roll")
    SHELL_BIN=(bash)
    ;;
  *)
    >&2 echo "Usage: $0 [native|bash32]"
    exit 1
    ;;
esac

## The trace lines go to a copy of the original stderr, so they still show for calls whose own
## output is redirected or captured.
exec 3>&2

function fail() {
  >&2 echo "FAIL: $*"
  exit 1
}

function run() {
  >&3 echo "+ roll $*"
  "${ROLL_BIN[@]}" "$@"
}

run version
run config schema >/dev/null
run registry validate
run registry categories >/dev/null
run registry paths >/dev/null

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/roll-smoke.XXXXXX")"
TMP_DIR="$(cd -- "${TMP_DIR}" && pwd -P)"
function cleanup() {
  rm -rf -- "${TMP_DIR}"
}
trap cleanup EXIT

(
  cd -- "${TMP_DIR}"
  run env-init smoketest magento2
  run config validate

  ## The version overview reads the catalog and the project config only, so it needs no network
  run config versions >/dev/null

  ## Setting a version non-interactively must rewrite the pin in place. The registry lookup that
  ## would warn about an unknown tag is best-effort, so this passes with or without network access.
  run config version php 8.2 >/dev/null 2>&1
  grep -q '^PHP_VERSION=8.2$' .env.roll || fail "roll config version did not write PHP_VERSION=8.2"
  [[ "$(grep -c '^PHP_VERSION=' .env.roll)" == "1" ]] \
    || fail "roll config version left more than one PHP_VERSION line"

  ## Same again, so the "nothing to change" path is exercised and stays a success
  run config version php 8.2 >/dev/null 2>&1

  ## A commented pin is replaced rather than duplicated (magento2's init.env ships one)
  run config version opensearch 2.19 >/dev/null 2>&1
  [[ "$(grep -c '^#*[[:space:]]*OPENSEARCH_VERSION=' .env.roll)" == "1" ]] \
    || fail "roll config version duplicated the commented OPENSEARCH_VERSION line"

  ## With no terminal, the service prompt must fail naming the non-interactive form, and write
  ## nothing - this is the contract automation depends on
  if out="$(run config version 2>&1 </dev/null)"; then
    fail "roll config version succeeded with no terminal and no arguments"
  fi
  case "${out}" in
    *"roll config version <service> <version>"*) ;;
    *) fail "roll config version did not name its non-interactive form" ;;
  esac

  if run config version nosuchservice 1.0 >/dev/null 2>&1; then
    fail "roll config version accepted an unknown service"
  fi
)

## Config loader invariants. Each check sources the utils the way bin/roll does, against a project
## and a global config directory under TMP_DIR, and prints what the loader resolved.
CONFIG_HOME="${TMP_DIR}/config-home"
CONFIG_PROJECT="${TMP_DIR}/config-project"
CONFIG_STDERR="${TMP_DIR}/config-stderr"
mkdir -p "${CONFIG_HOME}" "${CONFIG_PROJECT}"

## with_config_utils <shell code> [arg...]
## Runs the code in a fresh shell with the config utils sourced; the args become $1, $2, ...
function with_config_utils() {
  local code="$1"
  shift
  ROLL_DIR="${ROLL_DIR}" ROLL_HOME_DIR="${CONFIG_HOME}" ROLL_ADVISORIES=1 "${SHELL_BIN[@]}" -c '
    source "${ROLL_DIR}/utils/core.sh"
    source "${ROLL_DIR}/utils/config.sh"
    source "${ROLL_DIR}/utils/registry.sh"
    source "${ROLL_DIR}/utils/env.sh"
    '"${code}" config-check "$@"
}

>&3 echo "+ config loader: pins survive a second load, which prints nothing"
cat > "${CONFIG_PROJECT}/.env.roll" <<'EOF'
ROLL_ENV_NAME=configcheck
ROLL_ENV_TYPE=magento2
TRAEFIK_SUBDOMAIN=shop
PHP_VERSION=8.3
DB_DISTRIBUTION_VERSION=11.4
ELASTICSEARCH_VERSION=8.11
EOF
out="$(with_config_utils '
  loadEnvConfig "$1" 2>/dev/null
  loadEnvConfig "$1" 2>"$2"
  echo "${PHP_VERSION} ${DB_DISTRIBUTION_VERSION} ${ELASTICSEARCH_VERSION}"
' "${CONFIG_PROJECT}" "${CONFIG_STDERR}")"
[[ "${out}" == "8.3 11.4 8.11" ]] || fail "a second config load changed the pinned versions to: ${out}"
[[ ! -s "${CONFIG_STDERR}" ]] || fail "a second config load printed: $(cat "${CONFIG_STDERR}")"

>&3 echo "+ config loader: a reset reload picks up a rewritten .env.roll"
out="$(with_config_utils '
  loadEnvConfig "$1" 2>/dev/null
  sed -e "s/^PHP_VERSION=.*/PHP_VERSION=8.2/" -e "/^TRAEFIK_SUBDOMAIN=/d" "$1/.env.roll" > "$1/.env.roll.new"
  cat "$1/.env.roll.new" > "$1/.env.roll"
  loadEnvConfig "$1" 2>/dev/null
  echo "${PHP_VERSION} ${TRAEFIK_SUBDOMAIN:-unset}"
  resetRollConfig
  loadEnvConfig "$1" 2>/dev/null
  echo "${PHP_VERSION} ${TRAEFIK_SUBDOMAIN:-unset}"
' "${CONFIG_PROJECT}")"
[[ "${out}" == "8.3 shop"$'\n'"8.2 unset" ]] \
  || fail "expected \"8.3 shop\" before and \"8.2 unset\" after resetRollConfig, got: ${out}"

>&3 echo "+ config loader: a version set only in the global file is unpinned"
printf 'REDIS_VERSION=7.2\n' > "${CONFIG_HOME}/.env.roll"
printf 'ROLL_ENV_NAME=configcheck\nROLL_ENV_TYPE=magento2\n' > "${CONFIG_PROJECT}/.env.roll"
out="$(with_config_utils '
  loadEnvConfig "$1" 2>/dev/null
  containsElement REDIS_VERSION "${ROLL_MISSING_PINS[@]}" && echo "unpinned ${REDIS_VERSION}"
' "${CONFIG_PROJECT}")" || true
[[ "${out}" == "unpinned 7.2" ]] \
  || fail "REDIS_VERSION from the global file should run 7.2 and count as unpinned, got: ${out}"
rm -f -- "${CONFIG_HOME}/.env.roll"

>&3 echo "+ config loader: magento2 type defaults never override an explicit 0"
out="$(with_config_utils '
  loadEnvConfig "$1" 2>/dev/null
  echo "${ROLL_VARNISH} ${ROLL_ELASTICSEARCH} ${ROLL_RABBITMQ}"
' "${CONFIG_PROJECT}")"
[[ "${out}" == "1 1 1" ]] || fail "magento2 should enable Varnish, Elasticsearch and RabbitMQ, got: ${out}"
printf 'ROLL_VARNISH=0\nROLL_ELASTICSEARCH=0\nROLL_RABBITMQ=0\n' >> "${CONFIG_PROJECT}/.env.roll"
out="$(with_config_utils '
  loadEnvConfig "$1" 2>/dev/null
  echo "${ROLL_VARNISH} ${ROLL_ELASTICSEARCH} ${ROLL_RABBITMQ}"
' "${CONFIG_PROJECT}")"
[[ "${out}" == "0 0 0" ]] || fail "magento2 type defaults overrode an explicit 0: ${out}"

>&3 echo "+ locateEnvPath: a relative .env.roll symlink resolves from the link's directory"
mkdir -p "${TMP_DIR}/stack/sub/deeper"
printf 'ROLL_ENV_NAME=stack\nROLL_ENV_TYPE=magento2\n' > "${TMP_DIR}/stack/.env.roll"
ln -s ../.env.roll "${TMP_DIR}/stack/sub/.env.roll"
for dir in "${TMP_DIR}/stack/sub" "${TMP_DIR}/stack/sub/deeper"; do
  out="$(cd -- "${dir}" && with_config_utils 'locateEnvPath')"
  [[ "${out}" == "${TMP_DIR}/stack" ]] || fail "locateEnvPath from ${dir} returned ${out}, not ${TMP_DIR}/stack"
done

## A 0.x version prints as an integer with a leading zero, which an arithmetic test reads as octal
>&3 echo "+ versionAtLeast compares 0.x versions in base 10"
out="$(with_config_utils 'versionAtLeast 0.18.1 0.15.0 && echo yes; versionAtLeast 0.9.0 0.14.0 || echo no' 2>&1)"
[[ "${out}" == "$(printf 'yes\nno')" ]] || fail "versionAtLeast returned: ${out}"

## Docker-free commands must not touch docker at all, and a Docker command must check it first. A
## docker stub first on PATH records every call and reports no compose version.
>&3 echo "+ Docker checks run only for commands that use Docker"
mkdir -p "${TMP_DIR}/stub-bin"
printf '#!/bin/sh\necho "$*" >> "%s/docker-calls"\nexit 1\n' "${TMP_DIR}" > "${TMP_DIR}/stub-bin/docker"
chmod +x "${TMP_DIR}/stub-bin/docker"
(
  cd -- "${TMP_DIR}"
  export PATH="${TMP_DIR}/stub-bin:${PATH}"
  unset ROLL_DOCKER_COMPOSE_VERIFIED ROLL_DOCKER_RUNNING_VERIFIED
  run version >/dev/null
  run config show >/dev/null
  run registry list >/dev/null
  run has-command env
  [[ ! -e "${TMP_DIR}/docker-calls" ]] || fail "a Docker-free command called docker: $(cat "${TMP_DIR}/docker-calls")"
  if run env config >/dev/null 2>&1; then
    fail "roll env config ran with no usable docker compose"
  fi
  grep -q '^compose version' "${TMP_DIR}/docker-calls" || fail "roll env config did not check docker compose"
)

"${SCRIPT_DIR}/test-syntax.sh"
"${SCRIPT_DIR}/test-interact.sh" < /dev/null

echo "Smoke test passed (${MODE} mode)."
