#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

## restore-full is `roll restore --include-source <archive> <output-dir>`: restore.cmd parses
## ROLL_PARAMS together with "$@", so the flag prepended here reaches its option parser.
ROLL_PARAMS=("--include-source" "${ROLL_PARAMS[@]}")
source "${ROLL_DIR}/commands/restore.cmd"
