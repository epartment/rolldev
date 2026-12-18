#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

if (( ${#ROLL_PARAMS[@]} == 0 )); then
    source "${ROLL_DIR}/commands/usage.cmd"
fi

ROLL_ENV_PATH="$(locateEnvPath)" || exit $?
loadEnvConfig "${ROLL_ENV_PATH}" || exit $?
source "${ROLL_DIR}/utils/container.sh"

## allow return codes from sub-process to bubble up normally
trap '' ERR

serviceExec -u "${ROLL_CONTAINER_USER}" "${ROLL_ENV_SHELL_CONTAINER}" wp "${ROLL_PARAMS[@]}" "$@"
