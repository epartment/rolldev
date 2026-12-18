#!/usr/bin/env bash
##
## Backup/restore round trip against a throwaway `php` environment with a database and Redis.
##
## For each compression format: write a marker into the database and Redis, back up, change the
## marker, restore with --force and check that the backed-up marker is back. Then an encrypted
## backup: a restore with a wrong passphrase must fail and leave the data as it was, the right one
## must restore it. Last, a restore into an environment whose volumes were removed.
##
## Needs a Docker daemon, and gpg, xz and lz4 on the host. Runs from the opt-in backup-roundtrip
## workflow and locally. Locally, restore signs a certificate for <env-name>.test when the roll root
## CA exists, which restarts the shared traefik container once.
##
## Usage: backup-roundtrip.sh [native|bash32] [env-name]
##   native        invoke roll through its own #!/usr/bin/env bash shebang (default)
##   bash32        invoke roll under /bin/bash, to exercise bash 3.2.57 on macOS
##   env-name      name of the throwaway environment (default rollroundtrip); its containers and
##                 volumes are removed at the end, so never pass the name of one you use

set -eu

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
ROLL_DIR="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"

MODE="${1:-native}"
ENV_NAME="${2:-rollroundtrip}"
PASSPHRASE="roundtrip-passphrase"

case "${MODE}" in
  bash32) ROLL_BIN=(/bin/bash "${ROLL_DIR}/bin/roll") ;;
  native) ROLL_BIN=("${ROLL_DIR}/bin/roll") ;;
  *)
    >&2 echo "Usage: $0 [native|bash32] [env-name]"
    exit 1
    ;;
esac

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/roll-roundtrip.XXXXXX")"
PROJECT_DIR="${WORK_DIR}/${ENV_NAME}"

function fail() {
  >&2 echo "FAIL: $*"
  exit 1
}

function roll() {
  (cd -- "${PROJECT_DIR}" && "${ROLL_BIN[@]}" "$@")
}

## The php type's placeholder `sample` service builds with the SSH agent forwarded, and the build
## fails without one (CI runners have none), so start a throwaway agent when none is running.
STARTED_SSH_AGENT=0
if [[ -z "${SSH_AUTH_SOCK:-}" ]]; then
  eval "$(ssh-agent -s)" >/dev/null
  STARTED_SSH_AGENT=1
fi

function cleanup() {
  roll env down -v >/dev/null 2>&1 || true
  rm -rf -- "${WORK_DIR}"
  if [[ ${STARTED_SSH_AGENT} -eq 1 ]]; then
    ssh-agent -k >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

function sql() {
  roll db connect -N -s -e "$1" </dev/null
}

function up() {
  if ! roll env up -d > "${WORK_DIR}/env-up.log" 2>&1; then
    >&2 cat "${WORK_DIR}/env-up.log"
    fail "roll env up failed"
  fi
  local waited=0
  until sql 'SELECT 1' >/dev/null 2>&1; do
    [[ ${waited} -lt 120 ]] || fail "database not ready after 120s"
    sleep 2
    waited=$((waited + 2))
  done
}

function redis() {
  docker exec "$(roll env ps -q redis)" redis-cli "$@"
}

function setMarker() {
  sql "CREATE TABLE IF NOT EXISTS roundtrip (v VARCHAR(64)); DELETE FROM roundtrip; INSERT INTO roundtrip VALUES ('$1');" \
    || fail "could not write the database marker"
  if ! redis set roundtrip "$1" >/dev/null || ! redis save >/dev/null; then
    fail "could not write the Redis marker"
  fi
}

function expectMarker() {
  local db_value="" redis_value=""
  db_value="$(sql 'SELECT GROUP_CONCAT(v) FROM roundtrip')" || fail "$2: could not read the database marker"
  redis_value="$(redis get roundtrip)" || fail "$2: could not read the Redis marker"
  [[ "${db_value}" == "$1" ]] || fail "$2: database holds '${db_value}', expected '$1'"
  [[ "${redis_value}" == "$1" ]] || fail "$2: Redis holds '${redis_value}', expected '$1'"
  echo "ok: $2"
}

function backupId() {
  local backup_id=""
  backup_id="$(roll backup --output-id "$@")" || fail "roll backup $* failed"
  [[ "${backup_id}" =~ ^[0-9]{10}$ ]] || fail "roll backup $* printed '${backup_id}', not a backup id"
  echo "${backup_id}"
}

mkdir -p -- "${PROJECT_DIR}"
roll env-init "${ENV_NAME}" php >/dev/null
## the php type defines a placeholder `sample` service that is built from the project directory
printf 'FROM alpine:3.20\nCMD ["sleep", "infinity"]\n' > "${PROJECT_DIR}/Dockerfile"
grep -v -e '^ROLL_DB=' -e '^ROLL_REDIS=' "${PROJECT_DIR}/.env.roll" > "${WORK_DIR}/env.roll"
printf 'ROLL_DB=1\nROLL_REDIS=1\n' >> "${WORK_DIR}/env.roll"
mv "${WORK_DIR}/env.roll" "${PROJECT_DIR}/.env.roll"

up

for compression in gzip xz lz4 none; do
  setMarker "backed-up-${compression}"
  backup_id="$(backupId "--compression=${compression}")"
  up
  setMarker "changed"
  roll restore --force --quiet "${backup_id}" || fail "restore of the ${compression} backup failed"
  up
  expectMarker "backed-up-${compression}" "${compression} round trip"
done

setMarker "backed-up-encrypted"
backup_id="$(ROLL_BACKUP_PASSPHRASE="${PASSPHRASE}" backupId --encrypt)"
up
setMarker "changed"
if ROLL_BACKUP_PASSPHRASE="wrong-${PASSPHRASE}" roll restore --force --quiet "${backup_id}" 2>/dev/null; then
  fail "a restore with the wrong passphrase succeeded"
fi
up
expectMarker "changed" "wrong passphrase leaves the data"
ROLL_BACKUP_PASSPHRASE="${PASSPHRASE}" roll restore --force --quiet "${backup_id}" || fail "encrypted restore failed"
up
expectMarker "backed-up-encrypted" "encrypted round trip"

roll env down -v >/dev/null 2>&1 || fail "roll env down -v failed"
ROLL_BACKUP_PASSPHRASE="${PASSPHRASE}" roll restore --quiet "${backup_id}" || fail "restore into removed volumes failed"
up
expectMarker "backed-up-encrypted" "restore without existing volumes"

echo "Backup round trip passed (${MODE} mode)."
