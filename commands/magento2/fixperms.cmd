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

info "Fixing filesystem permissions..."

if (( ${#ROLL_PARAMS[@]} == 0 )); then
    "${ROLL_DIR}/bin/roll" clinotty find var vendor pub/static pub/media app/etc \( -type f -or -type d \) -exec chmod u+w {} +
    "${ROLL_DIR}/bin/roll" clinotty chmod u+x bin/magento
else
    ## find has no `--` terminator, so a path that starts with a dash is anchored to the working
    ## directory to keep it from being read as an option
    FIXPERMS_PATHS=()
    for p in "${ROLL_PARAMS[@]}"; do
        [[ "${p}" == -* ]] && p="./${p}"
        FIXPERMS_PATHS+=("${p}")
    done
    "${ROLL_DIR}/bin/roll" clinotty find "${FIXPERMS_PATHS[@]}" \( -type f -or -type d \) -exec chmod u+w {} +
fi

success "Filesystem permissions fixed."
