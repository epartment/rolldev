#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

## Open the current project database in TablePlus.
##
## TablePlus is macOS-only, so this command is too. It is kept rather than hidden on Linux because a
## clear message beats "command not found" when someone follows documentation written on a Mac.

if [[ ! $OSTYPE =~ ^darwin ]]; then
    fatal "roll tableplus needs TablePlus, which is macOS-only. On Linux use \`roll db connect\`, or point your own client at the tunnel on localhost:2222."
fi

ROLL_ENV_PATH="$(locateEnvPath)" || exit $?
loadEnvConfig "${ROLL_ENV_PATH}" || exit $?
source "${ROLL_DIR}/utils/container.sh"

if [[ ${ROLL_DB} -eq 0 ]]; then
    fatal "Database environment is not used (ROLL_DB=0)."
fi

## Locate the app. Setapp installs it somewhere else entirely, which is why this looks in more than one place.
TABLEPLUS_APP=""
TABLEPLUS_APP_DIRS=("/Applications" "/Applications/Setapp" "${HOME}/Applications")
for candidate in "${TABLEPLUS_APP_DIRS[@]/%//TablePlus.app}"; do
    if [[ -d "${candidate}" ]]; then
        TABLEPLUS_APP="${candidate}"
        break
    fi
done

if [[ -z "${TABLEPLUS_APP}" ]]; then
    fatal "TablePlus was not found in any of: ${TABLEPLUS_APP_DIRS[*]}"
fi

## load connection information from the running db container
findServiceContainer db
DB_CONTAINER="${SERVICE_CONTAINER_ID}"
if [[ -z "${DB_CONTAINER}" ]]; then
    fatal "No container found for db service. Is the environment running?"
fi
readContainerEnv "${DB_CONTAINER}" MYSQL_USER MYSQL_PASSWORD MYSQL_DATABASE

MYSQL_HOST="$(docker container inspect "${DB_CONTAINER}" --format='{{.Name}}' | cut -c2-)"

TABLEPLUS_URI="mariadb+ssh://user@${ROLL_TUNNEL_HOST}:${ROLL_TUNNEL_PORT}/${MYSQL_USER}:${MYSQL_PASSWORD}@${MYSQL_HOST}/${MYSQL_DATABASE}?statusColor=686B6F&enviroment=local&name=${ROLL_ENV_NAME}%20DOCKER&tLSMode=0&usePrivateKey=true&safeModeLevel=0&advancedSafeModeLevel=0"

openInTablePlus "${TABLEPLUS_URI}"
