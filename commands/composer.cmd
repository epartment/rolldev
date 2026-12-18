#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

ROLL_ENV_PATH="$(locateEnvPath)" || exit $?
loadEnvConfig "${ROLL_ENV_PATH}" || exit $?
source "${ROLL_DIR}/utils/container.sh"

## --notty is roll's own option, so it is taken off before the rest reaches Composer, which
## rejects options it does not know
COMPOSER_EXEC_FLAGS=()
if [[ "${1:-}" == "--notty" ]]; then
    COMPOSER_EXEC_FLAGS=(-T)
    shift
fi

## allow return codes from sub-process to bubble up normally
trap '' ERR

serviceExec -u "${ROLL_CONTAINER_USER}" "${COMPOSER_EXEC_FLAGS[@]}" "${ROLL_ENV_SHELL_CONTAINER}" \
    composer "${ROLL_PARAMS[@]}" "$@"
