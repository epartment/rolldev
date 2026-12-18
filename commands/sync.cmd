#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  ## Do NOT re-invoke `roll sync --help` here: sync is on roll's ROLL_CMD_ANYARGS list, so roll's
  ## own parser passes --help straight through to this script and a re-invocation forks forever.
  source "${ROLL_DIR}/commands/usage.cmd"
fi

ROLL_ENV_PATH="$(locateEnvPath)" || exit $?
loadEnvConfig "${ROLL_ENV_PATH}" || exit $?
source "${ROLL_DIR}/utils/container.sh"

if (( ${#ROLL_PARAMS[@]} == 0 )); then
  fatal "This command has required params; use --help for details."
fi

## disable sync command on non-darwin environments where it should not be used
if [[ ${ROLL_ENV_SUBT} != "darwin" ]]; then
  fatal "Mutagen sync sessions are not used on \"${ROLL_ENV_SUBT}\" host environments."
fi

## attempt to install mutagen if not already present
if ! command -v mutagen >/dev/null 2>&1; then
  warning "Mutagen could not be found; attempting install via brew."
  brew install havoc-io/mutagen/mutagen
fi

## verify mutagen version constraint; 0.15 is the first release whose `sync list` takes --template,
## which `roll env up` reads the session state through (readMutagenSyncState in utils/container.sh)
MUTAGEN_VERSION="$(mutagen version 2>/dev/null)" || true
MUTAGEN_REQUIRE=0.15.0
if ! test "$(version "${MUTAGEN_VERSION}")" -ge "$(version "${MUTAGEN_REQUIRE}")"; then
  error "Mutagen version ${MUTAGEN_REQUIRE} or greater is required (version ${MUTAGEN_VERSION} is installed)."
  >&2 printf "\nPlease update Mutagen:\n\n  brew upgrade havoc-io/mutagen/mutagen\n\n"
  exit 1
fi

## env.cmd exports the file it resolved when it calls this command
if [[ -z "${MUTAGEN_SYNC_FILE:-}" ]]; then
  resolveMutagenSyncFile
fi

## if no mutagen configuration file exists for the environment type, exit with error
if [[ ! -f "${MUTAGEN_SYNC_FILE}" ]]; then
  fatal "Mutagen configuration does not exist for environment type \"${ROLL_ENV_TYPE}\""
fi

## Waits until the new session has finished its first full scan, showing its status line, and ends
## the command on the first error Mutagen reports.
function waitForInitialSync() {
    local listing="" syncError="" syncStatus="" syncProgress=""

    info "Waiting for initial synchronization to complete"
    while :; do
        listing="$(mutagen sync list --label-selector "roll-sync=${ROLL_ENV_NAME}")"
        grep -qi 'watching for changes' <<< "${listing}" && break

        syncError="$(sed -n 's/.*Last error: \(.*\)/\1/p' <<< "${listing}")"
        if [[ -n "${syncError}" ]]; then
            printf '\n' >&2
            fatal "Mutagen encountered an error during sync: ${syncError}"
        fi

        syncStatus="$(grep 'Status' <<< "${listing}")" || true
        syncProgress="$(grep 'Staging progress' <<< "${listing}")" || true
        printf '\r\033[K[\033[0;31m%s\033[0m] %s' "${syncStatus}" "${syncProgress}"
        sleep 1
    done
    printf '\r\033[K[\033[0;31mDone syncing\033[0m]\n\n'
}

## sub-command execution
case "${ROLL_PARAMS[0]}" in
    start)
        ## the session syncs into the php-fpm container's web root; the appdata volume behind it is
        ## shared with php-debug and nginx (environments/<type>/<type>.darwin.yml)
        requireServiceContainer php-fpm

        ## terminate any existing sessions with matching env label
        mutagen sync terminate --label-selector "roll-sync=${ROLL_ENV_NAME}"

        ## create sync session based on environment type configuration
        mutagen sync create -c "${MUTAGEN_SYNC_FILE}" \
            --default-owner-beta="${ROLL_CONTAINER_USER}" --default-group-beta="${ROLL_CONTAINER_USER}" \
            --label "roll-sync=${ROLL_ENV_NAME}" --ignore "${ROLL_SYNC_IGNORE:-}" \
            "${ROLL_ENV_PATH}${ROLL_WEB_ROOT:-}" "docker://${SERVICE_CONTAINER_ID}${ROLL_CONTAINER_WEB_ROOT}"

        waitForInitialSync
        ;;
    stop)
        mutagen sync terminate --label-selector "roll-sync=${ROLL_ENV_NAME}"
        ;;
    list|flush|monitor|pause|reset|resume)
        mutagen sync "${ROLL_PARAMS[@]}" "${@}" --label-selector "roll-sync=${ROLL_ENV_NAME}"
        ;;
    *)
        fatal "The command \"${ROLL_PARAMS[0]}\" does not exist. Please use --help for usage."
        ;;
esac
