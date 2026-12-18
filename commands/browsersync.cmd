#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

ROLL_ENV_PATH="$(locateEnvPath)" || exit $?
loadEnvConfig "${ROLL_ENV_PATH}" || exit $?
source "${ROLL_DIR}/utils/container.sh"

if [[ ${ROLL_BROWSERSYNC} -eq 0 ]]; then
  fatal "Browsersync is not used (set ROLL_BROWSERSYNC=1 in .env.roll to enable)."
fi

## `freeport [web|ui]` prints the first free host port of that range
if [[ "${ROLL_PARAMS[0]}" == "freeport" ]]; then
  if [[ "${ROLL_PARAMS[1]:-}" == "ui" ]]; then
    findFreeHostPort "${BROWSERSYNC_UI_PORTS[@]}"
  else
    findFreeHostPort "${BROWSERSYNC_WEB_PORTS[@]}"
  fi
  exit 0
fi

## read the ports `roll env up` published; the browsersync fragments set them on php-fpm itself
requireServiceContainer php-fpm
readContainerEnv "${SERVICE_CONTAINER_ID}" BROWSERSYNC_PORT_WEB BROWSERSYNC_PORT_UI

BROWSERSYNC_URL="https://${TRAEFIK_SUBDOMAIN:-app}.${TRAEFIK_DOMAIN}"

if [[ -n "${BROWSERSYNC_PORT_WEB}" && -n "${BROWSERSYNC_PORT_UI}" ]]; then
  boxsuccess "Browsersync info:" \
  "" \
  "Web Url: ${BROWSERSYNC_URL}:${BROWSERSYNC_PORT_WEB} " \
  "UI Url: ${BROWSERSYNC_URL}:${BROWSERSYNC_PORT_UI}"
else
  boxerror "Browsersync port or Browsersync UI port is not available"
fi
