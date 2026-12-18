#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

ROLL_ENV_PATH="$(locateEnvPath)" || exit $?
loadEnvConfig "${ROLL_ENV_PATH}" || exit $?
source "${ROLL_DIR}/utils/container.sh"

if [[ ${ROLL_REDIS} -eq 0 && ${ROLL_DRAGONFLY} -eq 0 && ${ROLL_VALKEY} -eq 0 ]]; then
  fatal "None of Redis, Dragonfly or Valkey is used in this environment (ROLL_REDIS=0|ROLL_DRAGONFLY=0|ROLL_VALKEY=0)."
fi

## Bare `roll redis` opens a session, so this cannot key on an empty ROLL_PARAMS the way db/env/svc
## do; --help arrives in "$@" because redis is on ROLL_CMD_ANYARGS, which is why it never used to
## reach this branch at all.
if [[ "${ROLL_PARAMS[0]:-}" == "help" ]] || [[ "${1:-}" == "--help" ]] || [[ "${1:-}" == "-h" ]]; then
  ## Do NOT re-invoke `roll redis --help` here. `redis` is on roll's ROLL_CMD_ANYARGS list, so roll's
  ## own parser stops at --help and passes it through to this script with ROLL_PARAMS empty -
  ## re-invoking roll lands right back on this branch and forks until killed.
  source "${ROLL_DIR}/commands/usage.cmd"
fi

findServiceContainer redis
if [[ -z "${SERVICE_CONTAINER_ID}" ]]; then
    fatal "No container found for redis service."
fi

## Valkey also runs as the `redis` service; its image ships redis-cli only as a compatibility
## symlink, so call its own client by name rather than rely on that link staying.
REDIS_CLI=redis-cli
if [[ ${ROLL_VALKEY} -eq 1 ]]; then
    REDIS_CLI=valkey-cli
fi

containerExec "${SERVICE_CONTAINER_ID}" "${REDIS_CLI}" "${ROLL_PARAMS[@]}" "$@"
