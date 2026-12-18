#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

## Helpers for commands that act on an environment's running containers, sourced by those commands
## after loadEnvConfig (ROLL_ENV_NAME is the Compose project name the lookups filter on).
##
## `roll env exec` costs a whole roll start-up (configuration, registry, `docker compose version`,
## `docker system info`) before `docker compose exec` even runs, and every wrapper such as
## `roll cli` or `roll db` used to pay it a second or third time by calling it. The container a
## service runs in can be found from the labels Compose puts on it with one `docker ps`, and
## `docker exec` on it does the rest.

## The user every "run X in the container" command runs as, and the web root inside the containers
## (both fixed by the images and by environments/includes/php-fpm.base.yml)
ROLL_CONTAINER_USER="www-data"
ROLL_CONTAINER_WEB_ROOT="/var/www/html"

## The SSH tunnel container of the shared services (docker/docker-compose.yml), through which host
## tools such as TablePlus and a VNC client reach an environment's containers
ROLL_TUNNEL_HOST="tunnel.roll.test"
ROLL_TUNNEL_PORT=2222

## findServiceContainer <service> [<container number>]
## Sets SERVICE_CONTAINER_ID to the full id of the running container of <service> in this
## environment, or to an empty string when there is none. With several replicas it picks the given
## container number, or else the lowest, as `docker compose exec` does; one-off
## `docker compose run` containers carry the same service label and are left out. A failing
## `docker ps` ends the command, so that a stopped Docker daemon is not reported as a stopped
## service.
function findServiceContainer() {
    local service="$1" wanted="${2:-}" listing="" number="" id="" lowest=""

    listing="$(docker ps --no-trunc \
        --filter "label=com.docker.compose.project=${ROLL_ENV_NAME}" \
        --filter "label=com.docker.compose.service=${service}" \
        --filter "label=com.docker.compose.oneoff=False" \
        --format '{{.Label "com.docker.compose.container-number"}} {{.ID}}' 2>/dev/null)" \
        || fatal "Docker does not appear to be running. Please start Docker."

    SERVICE_CONTAINER_ID=""
    while read -r number id; do
        [[ -n "${id}" ]] || continue
        if [[ -n "${wanted}" ]]; then
            if [[ "${number}" == "${wanted}" ]]; then
                SERVICE_CONTAINER_ID="${id}"
            fi
        elif [[ -z "${lowest}" ]] || (( number < lowest )); then
            lowest="${number}"
            SERVICE_CONTAINER_ID="${id}"
        fi
    done <<< "${listing}"

    return 0
}

## requireServiceContainer <service>
## As findServiceContainer, but ends the command with the error `docker compose exec` gives when
## the service is not running.
function requireServiceContainer() {
    findServiceContainer "$1"
    if [[ -z "${SERVICE_CONTAINER_ID}" ]]; then
        fatal "service \"$1\" is not running"
    fi

    return 0
}

## containerExec [-u <user>] [-T] [-e <name>[=<value>]]... <container> <command> [<argument>...]
## Runs a command in a container the way `docker compose exec` did for `roll env exec`: the same
## options, the container's own working directory, stdin always attached, and the command's exit
## status as the function's status. A TTY is allocated unless -T is given, and only when both stdin
## and stdout are terminals: Compose drops it when stdout is not a terminal, and `docker exec -t`
## refuses a stdin that is not one. `-e <name>` without a value passes the variable from this
## shell's environment, which keeps a secret out of the process list.
function containerExec() {
    local execFlags=(-i) tty=1

    while (( $# )); do
        case "$1" in
            -u|-e)
                execFlags+=("$1" "$2")
                shift 2
                ;;
            -T)
                tty=0
                shift
                ;;
            *)
                break
                ;;
        esac
    done

    if [[ ${tty} -eq 1 && -t 0 && -t 1 ]]; then
        execFlags+=(-t)
    fi

    docker exec "${execFlags[@]}" "$@"
}

## serviceExec [-u <user>] [-T] [-e <name>[=<value>]]... <service> <command> [<argument>...]
## containerExec on the running container of a service; ends the command when it is not running.
function serviceExec() {
    local options=()

    while (( $# )); do
        case "$1" in
            -u|-e)
                options+=("$1" "$2")
                shift 2
                ;;
            -T)
                options+=("$1")
                shift
                ;;
            *)
                break
                ;;
        esac
    done

    requireServiceContainer "$1"
    shift
    containerExec "${options[@]}" "${SERVICE_CONTAINER_ID}" "$@"
}

## readContainerEnv <container> <name>...
## Copies the named variables from a container's environment into this shell, each as a global.
## Values are read as data, never evaluated, so a value holding a quote or `$(...)` stays a value.
## Variables not named are ignored, and a named one the container does not set is left as it was.
function readContainerEnv() {
    local container="$1" line="" name="" wanted=""
    shift

    while IFS= read -r line; do
        name="${line%%=*}"
        for wanted in "$@"; do
            if [[ "${name}" == "${wanted}" ]]; then
                printf -v "${name}" '%s' "${line#*=}"
                break
            fi
        done
    done < <(docker container inspect "${container}" --format '{{range .Config.Env}}{{println .}}{{end}}')

    return 0
}

## The host port ranges browsersync's web server and UI are published from, first and last
BROWSERSYNC_WEB_PORTS=(3005 3248)
BROWSERSYNC_UI_PORTS=(3250 3499)

## findFreeHostPort <first> <last>
## Prints the first port in <first>..<last> that nothing on the host listens on, or fails when all
## of them are taken. Picks the ports browsersync publishes on the host.
function findFreeHostPort() {
    netstat -aln | awk -v first="$1" -v last="$2" '
        $6 == "LISTEN" {
            if ($4 ~ "[.:][0-9]+$") {
                split($4, a, /[:.]/);
                p[a[length(a)]] = 1
            }
        }
        END {
            for (i = first; i <= last && p[i]; i++) {};
            if (i > last) { exit 1 };
            print i
        }
    '
}

## Sets MUTAGEN_SYNC_FILE to the Mutagen configuration of this environment: the project's own
## .roll/mutagen.yml, or else the one its environment type ships. The file may not exist; only
## some environment types are synced.
function resolveMutagenSyncFile() {
    MUTAGEN_SYNC_FILE="${ROLL_DIR}/environments/${ROLL_ENV_TYPE}/${ROLL_ENV_TYPE}.mutagen.yml"
    if [[ -f "${ROLL_ENV_PATH}/.roll/mutagen.yml" ]]; then
        MUTAGEN_SYNC_FILE="${ROLL_ENV_PATH}/.roll/mutagen.yml"
    fi
    export MUTAGEN_SYNC_FILE

    return 0
}

## readMutagenSyncState
## Reads this environment's sync sessions with one `mutagen sync list` and sets MUTAGEN_SYNC_COUNT,
## and for the first session MUTAGEN_SYNC_PAUSED and MUTAGEN_SYNC_CONNECTED (true or false) and
## MUTAGEN_SYNC_CONTAINER (the id of the container it syncs into). Reads Mutagen's own fields
## through --template (Mutagen 0.15 and later) rather than its human-readable listing, whose wording
## changed in 0.18 ("Connection state: Connected" became "Connected: Yes"). Without Mutagen, or with
## one too old for --template, it reports no session.
function readMutagenSyncState() {
    local listing="" paused="" alphaConnected="" betaConnected="" host=""

    MUTAGEN_SYNC_COUNT=0
    MUTAGEN_SYNC_PAUSED=false
    MUTAGEN_SYNC_CONNECTED=false
    MUTAGEN_SYNC_CONTAINER=""

    listing="$(mutagen sync list --label-selector "roll-sync=${ROLL_ENV_NAME}" \
        --template '{{range .}}{{.Paused}} {{.Alpha.Connected}} {{.Beta.Connected}} {{.Beta.Host}}{{"\n"}}{{end}}' \
        2>/dev/null)" || return 0

    while read -r paused alphaConnected betaConnected host; do
        [[ -n "${paused}" ]] || continue
        MUTAGEN_SYNC_COUNT=$((MUTAGEN_SYNC_COUNT + 1))
        [[ ${MUTAGEN_SYNC_COUNT} -eq 1 ]] || continue
        MUTAGEN_SYNC_PAUSED="${paused}"
        if [[ "${alphaConnected}" == "true" && "${betaConnected}" == "true" ]]; then
            MUTAGEN_SYNC_CONNECTED=true
        fi
        MUTAGEN_SYNC_CONTAINER="${host}"
    done <<< "${listing}"

    return 0
}
