#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

ROLL_ENV_PATH="$(locateEnvPath)" || exit $?
loadEnvConfig "${ROLL_ENV_PATH}" || exit $?
source "${ROLL_DIR}/utils/container.sh"

## USE_SHELL is a per-invocation override from the caller's environment (`USE_SHELL=fish roll shell`,
## see docs/configuration/alternative-shells.md), not a configuration key
ROLL_ENV_SHELL_COMMAND="${USE_SHELL:-${ROLL_ENV_SHELL_COMMAND}}"

## allow return codes from sub-process to bubble up normally
trap '' ERR

serviceExec -u "${ROLL_CONTAINER_USER}" "${ROLL_ENV_SHELL_CONTAINER}" \
    "${ROLL_ENV_SHELL_COMMAND}" "${ROLL_PARAMS[@]}" "$@"
