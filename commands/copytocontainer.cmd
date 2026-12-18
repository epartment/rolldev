#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

ROLL_ENV_PATH="$(locateEnvPath)" || exit $?
loadEnvConfig "${ROLL_ENV_PATH}" || exit $?
source "${ROLL_DIR}/utils/container.sh"

## allow return codes from sub-processes (docker cp, etc.) to bubble up normally
trap '' ERR

## fixowns and fixperms exist only in the environment types that ship them (magento2); elsewhere
## the copied files keep the ownership docker cp gave them
function fixCopiedOwnership() {
  if "${ROLL_DIR}/bin/roll" has-command fixowns; then
    "${ROLL_DIR}/bin/roll" fixowns "$@"
  fi
  if "${ROLL_DIR}/bin/roll" has-command fixperms; then
    "${ROLL_DIR}/bin/roll" fixperms "$@"
  fi
}

## Flags are matched on "$1" before the ROLL_PARAMS check below: this command is on
## ROLL_CMD_ANYARGS, so roll's parser leaves a leading --all in "$@" with ROLL_PARAMS empty, and a
## ROLL_PARAMS-first test would show the help instead.
case "$1" in
  -h|--help)
    ## Do NOT re-invoke `roll copytocontainer --help` here - see copyfromcontainer.cmd for why.
    source "${ROLL_DIR}/commands/usage.cmd"
    ;;
  --all)
    requireServiceContainer "${ROLL_ENV_SHELL_CONTAINER}"
    docker cp "${ROLL_ENV_PATH}/./" "${SERVICE_CONTAINER_ID}:${ROLL_CONTAINER_WEB_ROOT}/"
    fixCopiedOwnership
    success "Completed copying all files from host to container."
    ;;
  *)
    if (( ${#ROLL_PARAMS[@]} == 0 )) || [[ "${ROLL_PARAMS[0]}" == "help" ]]; then
      source "${ROLL_DIR}/commands/usage.cmd"
    fi
    FILE_OR_FOLDER="${ROLL_PARAMS[0]}"
    ## dirname belongs on the DESTINATION, not on the source: `docker cp <src> <dst>/` places <src>
    ## inside <dst>, so naming the source's parent as the source copied the entire project root
    ## into /var/www/html/<folder>. One expression covers both a file and a directory. The
    ## destination parent has to exist inside the container - docker cp does not create it - which
    ## it need not for a path the container has never seen.
    requireServiceContainer "${ROLL_ENV_SHELL_CONTAINER}"
    DEST_PARENT="${ROLL_CONTAINER_WEB_ROOT}/$(dirname -- "${FILE_OR_FOLDER}")"
    docker exec "${SERVICE_CONTAINER_ID}" mkdir -p -- "${DEST_PARENT}"
    docker cp "${ROLL_ENV_PATH}/${FILE_OR_FOLDER}" "${SERVICE_CONTAINER_ID}:${DEST_PARENT}/"
    fixCopiedOwnership "${FILE_OR_FOLDER}"
    success "Completed copying ${FILE_OR_FOLDER} from host to container."
    ;;
esac
