#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

ROLL_ENV_PATH="$(locateEnvPath)" || exit $?
loadEnvConfig "${ROLL_ENV_PATH}" || exit $?
source "${ROLL_DIR}/utils/container.sh"

## allow return codes from sub-processes (docker cp, etc.) to bubble up normally
trap '' ERR

## copyDebugArtifact <kind> <name pattern> <host folder under tmp/> <file or empty> <option>
## Copies a file xdebug wrote to /tmp in the debug container into the project's tmp folder,
## offering a choice of the files matching <name pattern> when no file was named.
function copyDebugArtifact() {
    local kind="$1" pattern="$2" folder="$3" file="$4" option="$5" line=""
    local files=()

    requireServiceContainer "${ROLL_ENV_SHELL_DEBUG_CONTAINER}"

    if [[ -z "${file}" ]]; then
        if ! isInteractive; then
            fatalNoTty "a ${kind} file" "roll copyfromcontainer ${option} <file>"
        fi
        while IFS= read -r line; do
            [[ -n "${line}" ]] && files+=("${line}")
        done < <(docker exec "${SERVICE_CONTAINER_ID}" ls /tmp | grep "${pattern}")
        if (( ${#files[@]} == 0 )); then
            fatal "No ${kind} files found in /tmp inside ${ROLL_ENV_SHELL_DEBUG_CONTAINER}."
        fi
        promptChoose file "roll copyfromcontainer ${option} <file>" "Select a ${kind} file to copy to host:" "${files[@]}"
    fi

    mkdir -p "${ROLL_ENV_PATH}/tmp/${folder}"
    docker cp "${SERVICE_CONTAINER_ID}:/tmp/${file}" "${ROLL_ENV_PATH}/tmp/${folder}/"
    success "Completed copying /tmp/${file} from container to host tmp/${folder} folder."
}

case "$1" in
  -h|--help)
    ## Do NOT re-invoke `roll copyfromcontainer --help` here. copyfromcontainer is on roll's
    ## ROLL_CMD_ANYARGS list, so roll's own parser stops at --help and passes it straight through
    ## to this script - re-invoking roll lands right back on this branch and recurses forever.
    ## usage.cmd renders ROLL_CMD_HELP (copyfromcontainer.help) and exits on its own.
    source "${ROLL_DIR}/commands/usage.cmd"
    ;;
  --all)
    requireServiceContainer "${ROLL_ENV_SHELL_CONTAINER}"
    docker cp "${SERVICE_CONTAINER_ID}:${ROLL_CONTAINER_WEB_ROOT}/./" "${ROLL_ENV_PATH}/"
    success "Completed copying all files from container to host."
    ;;
  --cachegrind)
    copyDebugArtifact cachegrind cachegrind profiles "${2:-}" --cachegrind
    ;;
  --traces)
    copyDebugArtifact trace trace traces "${2:-}" --traces
    ;;
  --realpath)
    REALPATH_FILE="${2:-}"
    [[ -z "${REALPATH_FILE}" ]] && fatal "roll copyfromcontainer --realpath requires a file path."
    ## REALPATH_FILE is a path inside the container, so it must not be tested against the host
    ## filesystem: for the normal case (a file that only exists in the container) every host test
    ## fails, and mirroring the container path under tmp/ would need a parent directory that was
    ## never created. Everything lands flat in the project tmp folder, whose only guaranteed
    ## parent is tmp/ itself - matching how --cachegrind and --traces already work.
    requireServiceContainer "${ROLL_ENV_SHELL_CONTAINER}"
    mkdir -p "${ROLL_ENV_PATH}/tmp"
    docker cp "${SERVICE_CONTAINER_ID}:${REALPATH_FILE}" "${ROLL_ENV_PATH}/tmp/"
    success "Completed copying ${REALPATH_FILE} from container to host tmp folder: ${ROLL_ENV_PATH}/tmp/$(basename -- "${REALPATH_FILE}")"
    ;;
  *)
    if (( ${#ROLL_PARAMS[@]} == 0 )) || [[ "${ROLL_PARAMS[0]}" == "help" ]]; then
      source "${ROLL_DIR}/commands/usage.cmd"
    fi
    FILE_OR_FOLDER="${ROLL_PARAMS[0]}"
    requireServiceContainer "${ROLL_ENV_SHELL_CONTAINER}"
    if [[ -f "${FILE_OR_FOLDER}" ]]; then
      docker cp "${SERVICE_CONTAINER_ID}:${ROLL_CONTAINER_WEB_ROOT}/${FILE_OR_FOLDER}" "${ROLL_ENV_PATH}/${FILE_OR_FOLDER}"
    else
      docker cp "${SERVICE_CONTAINER_ID}:${ROLL_CONTAINER_WEB_ROOT}/${FILE_OR_FOLDER}" "${ROLL_ENV_PATH}/$(dirname -- "${FILE_OR_FOLDER}")"
    fi
    success "Completed copying ${FILE_OR_FOLDER} from container to host."
    ;;
esac
