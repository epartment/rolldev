#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

## magepack is on ROLL_CMD_ANYARGS so its flags reach the tool; roll's parser then leaves --help in
## "$@". Do NOT re-invoke `roll magepack --help`: that would fork forever.
if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    source "${ROLL_DIR}/commands/usage.cmd"
fi

ROLL_ENV_PATH="$(locateEnvPath)" || exit $?
loadEnvConfig "${ROLL_ENV_PATH}" || exit $?
assertDockerRunning

## allow return codes from sub-process to bubble up normally
trap '' ERR

## `roll magepack` bundles; any arguments name the magepack subcommand to run instead
if (( ${#ROLL_PARAMS[@]} == 0 && $# == 0 )); then
    "${ROLL_DIR}/bin/roll" env exec magepack magepack bundle
else
    "${ROLL_DIR}/bin/roll" env exec magepack magepack "${ROLL_PARAMS[@]}" "$@"
fi
