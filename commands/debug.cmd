#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

ROLL_ENV_PATH="$(locateEnvPath)" || exit $?
loadEnvConfig "${ROLL_ENV_PATH}" || exit $?
source "${ROLL_DIR}/utils/container.sh"

## set defaults for this command which can be overridden either using exports in the user
## profile or setting them in the .env.roll configuration on a per-project basis
ROLL_ENV_DEBUG_COMMAND="${ROLL_ENV_DEBUG_COMMAND:-bash}"
ROLL_ENV_DEBUG_CONTAINER="${ROLL_ENV_DEBUG_CONTAINER:-php-debug}"

requireServiceContainer "${ROLL_ENV_DEBUG_CONTAINER}"

## Xdebug connects back to the host: Docker Desktop (macOS, WSL) names it, on Linux it is the
## gateway of the container's network
if [[ -z "${ROLL_ENV_DEBUG_HOST:-}" ]]; then
    if [[ $OSTYPE =~ ^darwin ]] || grep -sqi microsoft /proc/sys/kernel/osrelease; then
        ROLL_ENV_DEBUG_HOST=host.docker.internal
    else
        ROLL_ENV_DEBUG_HOST="$(docker container inspect "${SERVICE_CONTAINER_ID}" \
            --format '{{range .NetworkSettings.Networks}}{{println .Gateway}}{{end}}' | head -n1)"
    fi
fi

## allow return codes from sub-process to bubble up normally
trap '' ERR

containerExec -u "${ROLL_CONTAINER_USER}" -e "XDEBUG_REMOTE_HOST=${ROLL_ENV_DEBUG_HOST}" \
    "${SERVICE_CONTAINER_ID}" "${ROLL_ENV_DEBUG_COMMAND}" "${ROLL_PARAMS[@]}" "$@"
