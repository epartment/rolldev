#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

## Shared by `roll mydumper` and `roll myloader`: both run the tool in the shell container against the
## environment's db service as root, with connection details read from the running db container.

## Dump directory used by both commands, relative to the project root (the container's working directory)
MYDUMPER_DEFAULT_DIR="var/mydumper"

## loadMydumperContext
## Refuses projects the commands do not apply to, finds the running db container and reads the
## root password and default database name from its environment.
## Sets: DB_CONTAINER, MYSQL_ROOT_PASSWORD, MYSQL_DATABASE
##
## The values are picked out line by line instead of eval-ing the container's whole environment:
## eval would execute anything a value contains, and splitting on `=` dropped the rest of any value
## that contains one.
function loadMydumperContext() {
    local line=""

    if [[ "${ROLL_ENV_TYPE}" != "magento2" ]]; then
        fatal "This command is only available for Magento 2 projects"
    fi

    if [[ "${ROLL_DB}" == "0" ]]; then
        fatal "Database environment is not used (ROLL_DB=0)."
    fi

    DB_CONTAINER="$("${ROLL_DIR}/bin/roll" env ps -q db)"
    if [[ ! ${DB_CONTAINER} ]]; then
        fatal "No container found for db service. Is the environment running?"
    fi

    MYSQL_ROOT_PASSWORD=""
    MYSQL_DATABASE=""
    while IFS= read -r line; do
        case "${line}" in
            MYSQL_ROOT_PASSWORD=*) MYSQL_ROOT_PASSWORD="${line#*=}" ;;
            MYSQL_DATABASE=*)      MYSQL_DATABASE="${line#*=}" ;;
        esac
    done < <(docker container inspect "${DB_CONTAINER}" --format '{{range .Config.Env}}{{println .}}{{end}}')

    if [[ -z "${MYSQL_ROOT_PASSWORD}" ]]; then
        fatal "The db container does not define MYSQL_ROOT_PASSWORD."
    fi
}

## runMydumperTool <mydumper|myloader> <argument>...
## Run the tool as www-data in the shell container, with a TTY like `roll cli`.
##
## The root password travels as MYSQL_PWD, which mydumper and myloader's MySQL client library reads
## when no --password is given. A `--password=...` argument would be visible to anyone able to list
## processes, on the host (the docker client's command line) and inside the container. `-e MYSQL_PWD`
## without a value makes docker forward the variable from this process's environment, which only
## this one command carries.
function runMydumperTool() {
    local tool="$1"
    shift

    MYSQL_PWD="${MYSQL_ROOT_PASSWORD}" "${ROLL_DIR}/bin/roll" env exec -u www-data -e MYSQL_PWD \
        "${ROLL_ENV_SHELL_CONTAINER}" "${tool}" "$@"
}
