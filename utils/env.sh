#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

## locateEnvPath
## Prints the project directory for the working directory: the nearest directory upwards whose
## .env.roll has both a ROLL_ENV_NAME and a ROLL_ENV_TYPE line. When that .env.roll is a symlink, as
## a sub-stack uses to share its parent's file, prints the directory of the link's target, a
## relative target being resolved from the directory that holds the link. The walk itself forks
## nothing: every command calls this, and every nested roll call does again.
function locateEnvPath () {
    local env_path line has_name has_type link_target
    env_path="$(pwd -P)"

    while [[ "${env_path}" != "/" ]]; do
        if [[ -f "${env_path}/.env.roll" ]]; then
            has_name=0
            has_type=0
            while IFS= read -r line || [[ -n "${line}" ]]; do
                case "${line}" in
                    ROLL_ENV_NAME*) has_name=1 ;;
                    ROLL_ENV_TYPE*) has_type=1 ;;
                esac
            done < "${env_path}/.env.roll"
            if [[ ${has_name} -eq 1 && ${has_type} -eq 1 ]]; then
                break
            fi
        fi
        env_path="${env_path%/*}"
        if [[ -z "${env_path}" ]]; then
            env_path="/"
        fi
    done

    if [[ "${env_path}" == "/" ]]; then
        error "Environment config could not be found. Please run \"roll env-init\" and try again!"
        return 1
    fi

    if [[ -L "${env_path}/.env.roll" ]]; then
        link_target="$(readlink "${env_path}/.env.roll")"
        env_path="$(cd "${env_path}" && cd "$(dirname "${link_target}")" >/dev/null && pwd -P)"
    fi

    echo "${env_path}"
}

## loadEnvConfig <project path>
## Load the project's configuration (loadRollConfig in utils/config.sh) and export ROLL_ENV_PATH, so
## docker compose and nested roll calls see the same project.
function loadEnvConfig () {
    local env_path="${1}"

    if ! loadRollConfig "${env_path}"; then
        return 1
    fi

    export ROLL_ENV_PATH="${env_path}"
    return 0
}

function renderEnvNetworkName() {
    echo "${ROLL_ENV_NAME}_default" | tr '[:upper:]' '[:lower:]'
}

## renderEnvType
## Sets ROLL_ENV_TYPE from the .env.roll in ROLL_ENV_PATH, or to empty outside a project, without
## loading the configuration: dispatch needs only the type, to find the environment-type commands,
## and the command loads the configuration itself. The project file always sets the type
## (locateEnvPath requires it), so the global files cannot change it.
function renderEnvType() {
    ROLL_ENV_TYPE=""
    if [[ -n "${ROLL_ENV_PATH:-}" ]]; then
        readConfigFileValue "${ROLL_ENV_PATH}/.env.roll" ROLL_ENV_TYPE
        ROLL_ENV_TYPE="${ROLL_CONFIG_FILE_VALUE}"
    fi
}

## Print the init.env template for ROLL_ENV_TYPE; a user or project template wins over the built-in one.
function fetchEnvInitFile () {
    local env_init_path="" candidate=""

    for candidate in \
        "${ROLL_DIR}/environments/${ROLL_ENV_TYPE}/init.env" \
        "${ROLL_HOME_DIR}/environments/${ROLL_ENV_TYPE}/init.env" \
        "${ROLL_ENV_PATH}/.roll/environments/${ROLL_ENV_TYPE}/init.env"
    do
        if [[ -f "${candidate}" ]]; then
            env_init_path="${candidate}"
        fi
    done

    echo "${env_init_path}"
}

function fetchValidEnvTypes () {
    echo $(
        ls -1 "${ROLL_DIR}/environments/"*/*".base.yml" \
            | sed -E "s#^${ROLL_DIR}/environments/##" \
            | cut -d/ -f1 | sort | grep -v includes | uniq
    )
}

function assertValidEnvType () {
    if [[ ! -f "${ROLL_DIR}/environments/${ROLL_ENV_TYPE}/${ROLL_ENV_TYPE}.base.yml" ]]; then
        error "Invalid environment type \"${ROLL_ENV_TYPE}\" specified."
        return 1
    fi
}

function appendEnvPartialIfExists () {
    local partial_name="${1}"
    local partial_path=""
    local partial_dir=""
    local suffix=""

    local partial_dirs=(
        "${ROLL_DIR}/environments/includes"
        "${ROLL_DIR}/environments/${ROLL_ENV_TYPE}"
        "${ROLL_HOME_DIR}/environments/includes"
        "${ROLL_HOME_DIR}/environments/${ROLL_ENV_TYPE}"
    )

    # WSL2 is Linux, so it also needs the .linux.yml fragments; a future
    # .wsl.yml fragment is layered last so it can override the linux one.
    local suffixes=("base" "${ROLL_ENV_SUBT}")
    if [[ "${ROLL_ENV_SUBT}" == "wsl" ]]; then
        suffixes=("base" "linux" "wsl")
    fi

    for partial_dir in "${partial_dirs[@]}"; do
        for suffix in "${suffixes[@]}"; do
            partial_path="${partial_dir}/${partial_name}.${suffix}.yml"
            if [[ -f "${partial_path}" ]]; then
                DOCKER_COMPOSE_ARGS+=("-f" "${partial_path}")
            fi
        done
    done
}
