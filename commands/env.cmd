#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

ROLL_ENV_PATH="$(locateEnvPath)" || exit $?
loadEnvConfig "${ROLL_ENV_PATH}" || exit $?
source "${ROLL_DIR}/utils/container.sh"
assertDockerRunning

if (( ${#ROLL_PARAMS[@]} == 0 )) || [[ "${ROLL_PARAMS[0]}" == "help" ]]; then
  ## Do NOT re-invoke `roll env --help` here. `env` is on roll's ROLL_CMD_ANYARGS list, so roll's
  ## own parser stops at --help and passes it through to this script with ROLL_PARAMS empty -
  ## re-invoking roll lands right back on this branch and forks until killed.
  source "${ROLL_DIR}/commands/usage.cmd"
fi

if ! inMemoryStoreToggleIsUnique "${ROLL_REDIS}" "${ROLL_DRAGONFLY}" "${ROLL_VALKEY}"; then
  fatal "In-memory db distribution collision detected. Redis, Dragonfly and Valkey all provide the redis service, so only one can run: switch the others off (ROLL_REDIS=0|ROLL_DRAGONFLY=0|ROLL_VALKEY=0)."
fi
## allow return codes from sub-process to bubble up normally
trap '' ERR

## Environment-type defaults, derived variables and OS-specific paths all come from
## loadEnvConfig above (utils/config.sh); do not recompute them here.

## configure docker-compose files
DOCKER_COMPOSE_ARGS=()

appendEnvPartialIfExists "networks"

if [[ ${ROLL_ENV_TYPE} != local ]]; then
    appendEnvPartialIfExists "php-fpm"
fi

if [[ ${ROLL_BROWSERSYNC} -eq 1 ]]; then
  BROWSERSYNC_PORT_WEB="$(findFreeHostPort "${BROWSERSYNC_WEB_PORTS[@]}")" \
    || fatal "No free host port for browsersync between ${BROWSERSYNC_WEB_PORTS[0]} and ${BROWSERSYNC_WEB_PORTS[1]}."
  BROWSERSYNC_PORT_UI="$(findFreeHostPort "${BROWSERSYNC_UI_PORTS[@]}")" \
    || fatal "No free host port for the browsersync UI between ${BROWSERSYNC_UI_PORTS[0]} and ${BROWSERSYNC_UI_PORTS[1]}."
  export BROWSERSYNC_PORT_WEB BROWSERSYNC_PORT_UI
  if [[ ${ROLL_PUBLISH_PORTS} -eq 1 ]]; then
    appendEnvPartialIfExists "browsersync"
  else
    ## ROLL_PUBLISH_PORTS=0 skips host port publication entirely - needed to run many
    ## environments unattended on one host without port collisions.
    appendEnvPartialIfExists "browsersync.noports"
  fi
fi

[[ ${ROLL_INCLUDE_GIT} -eq 1 ]] \
    && appendEnvPartialIfExists "git"


[[ ${ROLL_NGINX} -eq 1 ]] \
    && appendEnvPartialIfExists "nginx"

[[ ${ROLL_DB} -eq 1 ]] \
    && appendEnvPartialIfExists "db"

[[ ${ROLL_MONGODB} -eq 1 ]] \
    && appendEnvPartialIfExists "mongodb"

[[ ${ROLL_ELASTICSEARCH} -eq 1 ]] \
    && appendEnvPartialIfExists "elasticsearch"

[[ ${ROLL_ELASTICVUE} -eq 1 ]] \
    && appendEnvPartialIfExists "elasticvue"

[[ ${ROLL_OPENSEARCH} -eq 1 ]] \
    && appendEnvPartialIfExists "opensearch"

[[ ${ROLL_VARNISH} -eq 1 ]] \
    && appendEnvPartialIfExists "varnish"

[[ ${ROLL_RABBITMQ} -eq 1 ]] \
    && appendEnvPartialIfExists "rabbitmq"

[[ ${ROLL_REDIS} -eq 1 ]] \
    && appendEnvPartialIfExists "redis"

[[ ${ROLL_REDISINSIGHT} -eq 1 ]] \
    && appendEnvPartialIfExists "redisinsight"

[[ ${ROLL_DRAGONFLY} -eq 1 ]] \
    && appendEnvPartialIfExists "dragonfly"

[[ ${ROLL_VALKEY} -eq 1 ]] \
    && appendEnvPartialIfExists "valkey"

appendEnvPartialIfExists "${ROLL_ENV_TYPE}"

[[ ${ROLL_TEST_DB} -eq 1 ]] \
    && appendEnvPartialIfExists "${ROLL_ENV_TYPE}.tests"

[[ ${ROLL_ALLURE} -eq 1 ]] \
    && appendEnvPartialIfExists "allure"

[[ ${ROLL_SELENIUM} -eq 1 ]] \
    && appendEnvPartialIfExists "selenium"

[[ ${ROLL_MAGEPACK} -eq 1 ]] \
    && appendEnvPartialIfExists "${ROLL_ENV_TYPE}.magepack"

if [[ -f "${ROLL_ENV_PATH}/.roll/roll-env.yml" ]]; then
    DOCKER_COMPOSE_ARGS+=("-f")
    DOCKER_COMPOSE_ARGS+=("${ROLL_ENV_PATH}/.roll/roll-env.yml")
fi

if [[ -f "${ROLL_ENV_PATH}/.roll/roll-env.${ROLL_ENV_SUBT}.yml" ]]; then
    DOCKER_COMPOSE_ARGS+=("-f")
    DOCKER_COMPOSE_ARGS+=("${ROLL_ENV_PATH}/.roll/roll-env.${ROLL_ENV_SUBT}.yml")
fi

if [[ ${ROLL_SELENIUM_DEBUG} -eq 1 ]]; then
    export ROLL_SELENIUM_DEBUG="-debug"
else
    export ROLL_SELENIUM_DEBUG=
fi

## handle describe subcommand
if [[ "${ROLL_PARAMS[0]}" == "describe" ]]; then
    source "${ROLL_DIR}/commands/describe.cmd"
    exit $?
fi

## handle doctor subcommand
if [[ "${ROLL_PARAMS[0]}" == "doctor" ]]; then
    source "${ROLL_DIR}/commands/doctor.cmd"
    exit $?
fi

## handle sh sugar for shell commands in containers
if [[ "${ROLL_PARAMS[0]}" == "sh" ]]; then
    if (( ${#ROLL_PARAMS[@]} < 3 )); then
        fatal "roll env sh requires a service name and command: roll env sh <service> '<command>'"
    fi
    ## the command must arrive as ONE argument; refusing extra words is deliberate, because
    ## silently running only the first of them is exactly the confusion this subcommand exists
    ## to prevent
    if (( ${#ROLL_PARAMS[@]} > 3 )); then
        fatal "roll env sh takes a single quoted command: roll env sh ${ROLL_PARAMS[1]} '${ROLL_PARAMS[*]:2}'"
    fi
    ## env is in ROLL_CMD_ANYARGS, so roll's parse loop stops at the first dash-prefixed word and
    ## leaves it in "$@" instead of ROLL_PARAMS; catch those here or they reach sh -c as $0
    if (( $# > 0 )); then
        fatal "roll env sh takes a single quoted command: roll env sh ${ROLL_PARAMS[1]} '${ROLL_PARAMS[2]} $*'"
    fi
    ## Transform: sh <service> '<command>' -> exec -T <service> sh -c '<command>'
    ROLL_PARAMS=("exec" "-T" "${ROLL_PARAMS[1]}" "sh" "-c" "${ROLL_PARAMS[2]}")
fi

## put the images this pull may supersede on record while they still carry their name; the
## containerd image store keeps no name on a superseded image (see utils/images.sh)
if [[ "${ROLL_PARAMS[0]}" == "pull" || "${ROLL_PARAMS[0]}" == "up" ]]; then
    recordRollImageIds
fi

## disconnect peered service containers from environment network
if [[ "${ROLL_PARAMS[0]}" == "down" ]]; then
    disconnectPeeredServices "$(renderEnvNetworkName)"
fi

## connect peered service containers to environment network
if [[ "${ROLL_PARAMS[0]}" == "up" ]]; then
    ## create environment network for attachments if it does not already exist
    if [[ -z "$(docker network ls -f "name=^$(renderEnvNetworkName)$" -q)" ]]; then

        docker compose \
            --env-file "${ROLL_ENV_PATH}/.env.roll" --project-directory "${ROLL_ENV_PATH}" -p "${ROLL_ENV_NAME}" \
            "${DOCKER_COMPOSE_ARGS[@]}" up --no-start
    fi

    ## connect globally peered services to the environment network
    connectPeeredServices "$(renderEnvNetworkName)"

    ## always execute env up using --detach mode
    if ! (containsElement "-d" "$@" || containsElement "--detach" "$@"); then
        ROLL_PARAMS=("${ROLL_PARAMS[@]:1}")
        ROLL_PARAMS=(up -d "${ROLL_PARAMS[@]}")
    fi
fi

## Look up the address of the traefik container on the environment network. Only containers being
## created read it (the extra_hosts entries in php-fpm.base.yml and the magepack/vuejs fragments),
## so the other subcommands skip the lookup.
if [[ "${ROLL_PARAMS[0]}" == "up" || "${ROLL_PARAMS[0]}" == "run" || "${ROLL_PARAMS[0]}" == "create" ]]; then
    TRAEFIK_ADDRESS="$(docker container inspect traefik \
        --format '
            {{- $network := index .NetworkSettings.Networks "'"$(renderEnvNetworkName)"'" -}}
            {{- if $network }}{{ $network.IPAddress }}{{ end -}}
        ' 2>/dev/null || true
    )"
    export TRAEFIK_ADDRESS
fi

ENV_STARTING=0
if [[ "${ROLL_PARAMS[0]}" == "up" || "${ROLL_PARAMS[0]}" == "start" ]]; then
    ENV_STARTING=1
fi

## macOS syncs the web root with Mutagen for the environment types that ship a configuration
ENV_MUTAGEN_SYNC=0
if [[ $OSTYPE =~ ^darwin ]]; then
    resolveMutagenSyncFile
    [[ -f "${MUTAGEN_SYNC_FILE}" ]] && ENV_MUTAGEN_SYNC=1
fi

## pause mutagen sync if needed
if [[ "${ROLL_PARAMS[0]}" == "stop" && ${ENV_MUTAGEN_SYNC} -eq 1 ]]; then
    "${ROLL_DIR}/bin/roll" sync pause
fi

## pass orchestration through to docker-compose
docker compose \
    --env-file "${ROLL_ENV_PATH}/.env.roll" --project-directory "${ROLL_ENV_PATH}" -p "${ROLL_ENV_NAME}" \
    "${DOCKER_COMPOSE_ARGS[@]}" "${ROLL_PARAMS[@]}" "$@"

## remove the images this pull (or the up after it) left superseded; see utils/images.sh
if [[ "${ROLL_PARAMS[0]}" == "pull" || "${ROLL_PARAMS[0]}" == "up" ]]; then
    autoCleanupRollImages
fi

if [[ ${ENV_STARTING} -eq 1 && -n "${ROLL_EXTRA_PHP_EXT}" ]]; then
    info "Adding additional PHP extension, This may take a while... (output hidden)"
    if ! "${ROLL_DIR}/bin/roll" add-php-ext "${ROLL_EXTRA_PHP_EXT}" > /dev/null 2>&1; then
        fatal "Adding the PHP extension(s) ${ROLL_EXTRA_PHP_EXT} failed; run \"roll add-php-ext ${ROLL_EXTRA_PHP_EXT}\" to see why."
    fi
fi

## The Mutagen session follows the php-fpm container: a paused session that still points at it is
## resumed, and one that is missing, disconnected or points at an older container is rebuilt.
## A rebuild waits for a full scan of the project, so it only happens when it has to.
if [[ ${ENV_STARTING} -eq 1 && ${ENV_MUTAGEN_SYNC} -eq 1 ]]; then
    findServiceContainer php-fpm
    if [[ -n "${SERVICE_CONTAINER_ID}" ]]; then
        readMutagenSyncState
        if [[ ${MUTAGEN_SYNC_COUNT} -eq 1 && "${MUTAGEN_SYNC_CONTAINER}" == "${SERVICE_CONTAINER_ID}" \
            && "${MUTAGEN_SYNC_PAUSED}" == "true" ]]
        then
            mutagen sync resume --label-selector "roll-sync=${ROLL_ENV_NAME}"
            readMutagenSyncState
        fi
        if [[ ${MUTAGEN_SYNC_COUNT} -ne 1 || "${MUTAGEN_SYNC_CONTAINER}" != "${SERVICE_CONTAINER_ID}" \
            || "${MUTAGEN_SYNC_CONNECTED}" != "true" ]]
        then
            "${ROLL_DIR}/bin/roll" sync start
        fi
    fi
fi

## stop mutagen sync if needed
if [[ "${ROLL_PARAMS[0]}" == "down" && ${ENV_MUTAGEN_SYNC} -eq 1 ]]; then
    "${ROLL_DIR}/bin/roll" sync stop
fi

## Let the container user reach the forwarded SSH agent. Only types with a php-fpm container have
## the socket mounted (the local type has none), and both changes go in one exec.
if [[ ${ENV_STARTING} -eq 1 && -n "${SSH_AUTH_SOCK:-}" && ${ROLL_ENV_TYPE} != local ]]; then
    findServiceContainer "${ROLL_ENV_SHELL_CONTAINER}"
    if [[ -n "${SERVICE_CONTAINER_ID}" ]]; then
        containerExec -u root -T "${SERVICE_CONTAINER_ID}" sh -c \
            'chown "$1" /run/host-services/ssh-auth.sock && chmod 600 /run/host-services/ssh-auth.sock' \
            sh "${ROLL_CONTAINER_USER}"
    fi
fi
