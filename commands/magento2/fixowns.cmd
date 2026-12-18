#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

ROLL_ENV_PATH="$(locateEnvPath)" || exit $?
loadEnvConfig "${ROLL_ENV_PATH}" || exit $?
assertDockerRunning

if [[ "${ROLL_ENV_TYPE}" != "magento2" ]]; then
    fatal "This command is only working for Magento 2 projects"
fi

## allow return codes from sub-process to bubble up normally
trap '' ERR

info "Fixing filesystem ownerships..."

if (( ${#ROLL_PARAMS[@]} == 0 )); then
    ## no arguments: the whole of /var/www, which holds the web root and also www-data's home
    ## (composer and npm caches), so both end up owned by the web user
    "${ROLL_DIR}/bin/roll" rootnotty chown -R www-data:www-data /var/www
else
    ## arguments are paths below the web root, /var/www/html
    FIXOWNS_PATHS=()
    for p in "${ROLL_PARAMS[@]}"; do
        FIXOWNS_PATHS+=("/var/www/html/${p}")
    done
    "${ROLL_DIR}/bin/roll" rootnotty chown -R www-data:www-data -- "${FIXOWNS_PATHS[@]}"
fi

success "Filesystem ownerships fixed."
