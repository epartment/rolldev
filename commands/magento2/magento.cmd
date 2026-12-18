#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

ROLL_ENV_PATH="$(locateEnvPath)" || exit $?
loadEnvConfig "${ROLL_ENV_PATH}" || exit $?
source "${ROLL_DIR}/utils/container.sh"

if [[ "${ROLL_ENV_TYPE}" != "magento2" && "${ROLL_ENV_TYPE}" != "magento1" ]]; then
    fatal "This command is only working for Magento 2 or Magento 1 projects"
fi

## allow return codes from sub-process to bubble up normally
trap '' ERR

serviceExec -u "${ROLL_CONTAINER_USER}" "${ROLL_ENV_SHELL_CONTAINER}" bin/magento "${ROLL_PARAMS[@]}" "$@"
